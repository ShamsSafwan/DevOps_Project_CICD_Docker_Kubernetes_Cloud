#!/usr/bin/env bash
#
# deploy.sh - deploy a container image, smoke-test /health, roll back on failure.
# Runs on the EC2 instance (CI invokes it through SSM) or on any host with Docker.
#
# Exit codes: 0 deployed, 1 smoke test failed and the previous image was restored,
#             2 failed and nothing could be restored, 3 usage error.

set -Eeuo pipefail

NAME="devops-task"
PORT=8080
PULL=1
LOG_DRIVER="awslogs"
RETRIES=15
ENVIRONMENT="${ENVIRONMENT:-staging}"
AWS_REGION="${AWS_REGION:-us-east-1}"
LOG_GROUP="${LOG_GROUP:-/devops-task-${ENVIRONMENT}}"

usage() {
  cat <<USAGE
Usage: ${0##*/} [options] IMAGE

  --name NAME         container name              (default: ${NAME})
  --port PORT         host port mapped to 8080    (default: ${PORT})
  --no-pull           do not docker pull (image already present)
  --log-driver NAME   docker log driver           (default: ${LOG_DRIVER})
  --retries N         health checks, 2s apart     (default: ${RETRIES})
  -h, --help          show this help

Environment: ENVIRONMENT, AWS_REGION, LOG_GROUP (used by the awslogs driver).
USAGE
}

log() { printf '%s deploy: %s\n' "$(date -u +%H:%M:%S)" "$*"; }

IMAGE=""
while (( $# )); do
  case "$1" in
    --name)       NAME=$2; shift 2 ;;
    --port)       PORT=$2; shift 2 ;;
    --no-pull)    PULL=0; shift ;;
    --log-driver) LOG_DRIVER=$2; shift 2 ;;
    --retries)    RETRIES=$2; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    -*)           echo "unknown option: $1" >&2; usage >&2; exit 3 ;;
    *)            IMAGE=$1; shift ;;
  esac
done
[[ -n $IMAGE ]] || { usage >&2; exit 3; }

run_container() {  # run_container <image>
  local image=$1 opts=()
  if [[ $LOG_DRIVER == "awslogs" ]]; then
    opts=(--log-driver awslogs --log-opt "awslogs-region=${AWS_REGION}"
          --log-opt "awslogs-group=${LOG_GROUP}" --log-opt awslogs-stream=app)
  else
    opts=(--log-driver "$LOG_DRIVER")
  fi
  docker run -d --name "$NAME" --restart unless-stopped -p "${PORT}:8080" \
    -e "ENVIRONMENT=${ENVIRONMENT}" -e "APP_VERSION=${image##*:}" "${opts[@]}" "$image" >/dev/null
}

smoke_test() {
  local i
  for (( i = 1; i <= RETRIES; i++ )); do
    if curl -fsS --max-time 2 "http://127.0.0.1:${PORT}/health" 2>/dev/null | grep -q '"status":"ok"'; then
      return 0
    fi
    sleep 2
  done
  return 1
}

previous=$(docker inspect --format '{{.Config.Image}}' "$NAME" 2>/dev/null || true)
log "current image: ${previous:-none}; deploying: ${IMAGE}"

if (( PULL )); then docker pull "$IMAGE" >/dev/null; fi
docker rm -f "$NAME" >/dev/null 2>&1 || true
run_container "$IMAGE"

if smoke_test; then
  log "smoke test passed; ${IMAGE} is live"
  exit 0
fi

log "smoke test FAILED for ${IMAGE}"
docker logs --tail 20 "$NAME" 2>&1 | sed 's/^/  | /' || true
docker rm -f "$NAME" >/dev/null 2>&1 || true

if [[ -z $previous ]]; then
  log "no previous image to roll back to"
  exit 2
fi
log "rolling back to ${previous}"
run_container "$previous"
if smoke_test; then
  log "rollback succeeded; ${previous} is live"
  exit 1
fi
log "rollback FAILED too"
exit 2