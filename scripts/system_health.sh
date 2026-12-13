#!/usr/bin/env bash
#
# system_health.sh - collect basic host health metrics and flag threshold breaches.
#
# Exit codes: 0 = healthy, 1 = warning, 2 = critical, 3 = usage or internal error.

set -Eeuo pipefail
export LC_ALL=C

trap 'echo "system_health.sh: internal error at line ${LINENO}" >&2; exit 3' ERR

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- defaults (override with flags) -----------------------------------------
CPU_WARN=90
MEM_WARN=85
DISK_WARN=80
LOAD_WARN=1.0          # 1-minute load average per CPU core
CRIT=95                # percent; at or above this a metric is CRITICAL
SAMPLE_SECONDS=1       # CPU is measured over this interval
LOG_FILE="${SCRIPT_DIR}/health_log.txt"
MAX_SIZE_KB=1024       # rotate the log when it reaches this size
KEEP=5                 # number of rotated files to keep
JSON=0
WRITE_LOG=1

usage() {
  cat <<USAGE
Usage: ${0##*/} [options]

Collects CPU, memory, disk (all mounted filesystems), load average and the top 5
processes by memory, appends a timestamped entry to a log file and prints it.

Thresholds (a metric at or above its value is reported):
  --cpu N          CPU usage warning, percent        (default: ${CPU_WARN})
  --mem N          memory usage warning, percent     (default: ${MEM_WARN})
  --disk N         disk usage warning, percent       (default: ${DISK_WARN})
  --load N         1-min load per core warning       (default: ${LOAD_WARN})
  --critical N     percent at or above which cpu/mem/disk are CRITICAL
                   (default: ${CRIT}; must be >= each warning threshold)

Output and logging:
  --json           print and log one JSON object per run instead of text
  --log-file PATH  log file                          (default: ${SCRIPT_DIR}/health_log.txt)
  --max-size KB    rotate the log at this size       (default: ${MAX_SIZE_KB})
  --keep N         rotated files to keep             (default: ${KEEP})
  --no-log         do not write the log file
  -h, --help       show this help

Exit codes: 0 healthy, 1 warning, 2 critical, 3 usage or internal error.
In --json mode stdout is only the JSON object; [WARNING]/[CRITICAL] lines go to stderr.
USAGE
}

die_usage() {
  echo "system_health.sh: $1" >&2
  echo "Try '${0##*/} --help'." >&2
  exit 3
}

is_int()   { [[ $1 =~ ^[0-9]+$ ]]; }
is_float() { [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]]; }
# ge A B -> true when A >= B (floating point)
ge() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a >= b) }'; }

json_escape() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\t'/ }
  printf '%s' "$s"
}

# ---- argument parsing -------------------------------------------------------
need_value() { [[ $# -ge 2 ]] || die_usage "option $1 needs a value"; }

while (( $# )); do
  case "$1" in
    --cpu)       need_value "$@"; CPU_WARN=$2;     shift 2 ;;
    --mem)       need_value "$@"; MEM_WARN=$2;     shift 2 ;;
    --disk)      need_value "$@"; DISK_WARN=$2;    shift 2 ;;
    --load)      need_value "$@"; LOAD_WARN=$2;    shift 2 ;;
    --critical)  need_value "$@"; CRIT=$2;         shift 2 ;;
    --log-file)  need_value "$@"; LOG_FILE=$2;     shift 2 ;;
    --max-size)  need_value "$@"; MAX_SIZE_KB=$2;  shift 2 ;;
    --keep)      need_value "$@"; KEEP=$2;         shift 2 ;;
    --json)      JSON=1;      shift ;;
    --no-log)    WRITE_LOG=0; shift ;;
    -h|--help)   usage; exit 0 ;;
    *)           die_usage "unknown option: $1" ;;
  esac
done

flag_name() {
  case $1 in
    CPU_WARN)    echo "--cpu" ;;
    MEM_WARN)    echo "--mem" ;;
    DISK_WARN)   echo "--disk" ;;
    CRIT)        echo "--critical" ;;
    MAX_SIZE_KB) echo "--max-size" ;;
    KEEP)        echo "--keep" ;;
  esac
}

for opt in CPU_WARN MEM_WARN DISK_WARN CRIT MAX_SIZE_KB KEEP; do
  is_int "${!opt}" || die_usage "$(flag_name "$opt") must be a whole number, got '${!opt}'"
done
is_float "$LOAD_WARN" || die_usage "--load must be a number, got '${LOAD_WARN}'"
(( KEEP >= 1 )) || die_usage "--keep must be at least 1"
for opt in CPU_WARN MEM_WARN DISK_WARN; do
  (( ${!opt} <= CRIT )) || die_usage "$(flag_name "$opt") (${!opt}) must not exceed --critical (${CRIT})"
done

# ---- collectors -------------------------------------------------------------
cpu_usage() {
  local _ u1 n1 s1 i1 w1 q1 sq1 st1 u2 n2 s2 i2 w2 q2 sq2 st2
  read -r _ u1 n1 s1 i1 w1 q1 sq1 st1 _ < /proc/stat
  sleep "$SAMPLE_SECONDS"
  read -r _ u2 n2 s2 i2 w2 q2 sq2 st2 _ < /proc/stat
  local idle=$(( (i2 + w2) - (i1 + w1) ))
  local total=$(( (u2 + n2 + s2 + i2 + w2 + q2 + sq2 + st2) - (u1 + n1 + s1 + i1 + w1 + q1 + sq1 + st1) ))
  awk -v t="$total" -v i="$idle" 'BEGIN { if (t <= 0) print "0.0"; else printf "%.1f", (t - i) * 100 / t }'
}

collect_memory() {
  local total_kb avail_kb
  total_kb=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)
  avail_kb=$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo)
  MEM_TOTAL_MB=$(( total_kb / 1024 ))
  MEM_USED_MB=$(( (total_kb - avail_kb) / 1024 ))
  MEM_PCT=$(awk -v t="$total_kb" -v a="$avail_kb" 'BEGIN { printf "%.1f", (t - a) * 100 / t }')
}

collect_load() {
  read -r LOAD1 LOAD5 LOAD15 _ < /proc/loadavg
  CORES=$(nproc)
  LOAD_PER_CORE=$(awk -v l="$LOAD1" -v c="$CORES" 'BEGIN { printf "%.2f", l / c }')
}

collect_disks() {
  DISKS=()
  local pct target
  while read -r pct target; do
    DISKS+=("${pct%\%}|${target}")
  done < <(df --output=pcent,target -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs | tail -n +2)
}

collect_processes() {
  PROCS=()
  local pid pmem rss comm
  while read -r pid pmem rss comm; do
    PROCS+=("${pid}|${pmem}|$(( rss / 1024 ))|${comm}")
  done < <(ps -eo pid=,pmem=,rss=,comm= --sort=-pmem | awk 'NR <= 5')
}

# ---- evaluation -------------------------------------------------------------
STATUS=0
MESSAGES=()

raise() {  # raise <1|2> <message>
  local level=$1 msg=$2 tag="WARNING"
  (( level == 2 )) && tag="CRITICAL"
  MESSAGES+=("[${tag}] ${msg}")
  (( level > STATUS )) && STATUS=$level
  return 0
}

check_percent() {  # check_percent <label> <value> <warn>
  local label=$1 value=$2 warn=$3
  if ge "$value" "$CRIT"; then
    raise 2 "${label} is ${value}% (critical threshold ${CRIT}%)"
  elif ge "$value" "$warn"; then
    raise 1 "${label} is ${value}% (threshold ${warn}%)"
  fi
}

evaluate() {
  check_percent "CPU usage" "$CPU" "$CPU_WARN"
  check_percent "Memory usage" "$MEM_PCT" "$MEM_WARN"
  local entry
  for entry in "${DISKS[@]}"; do
    check_percent "Disk usage on ${entry#*|}" "${entry%%|*}" "$DISK_WARN"
  done
  if ge "$LOAD_PER_CORE" "$LOAD_WARN"; then
    raise 1 "Load average is ${LOAD_PER_CORE} per core (threshold ${LOAD_WARN}; load1=${LOAD1}, ${CORES} cores)"
  fi
  return 0
}

status_name() {
  case $STATUS in
    0) echo "ok" ;;
    1) echo "warning" ;;
    *) echo "critical" ;;
  esac
}

# ---- rendering --------------------------------------------------------------
render_text() {
  local entry pid pmem rss comm
  printf '=== System health: %s @ %s ===\n' "$HOST" "$TIMESTAMP"
  printf 'CPU usage     : %s%%\n' "$CPU"
  printf 'Memory usage  : %s%% (%s / %s MB)\n' "$MEM_PCT" "$MEM_USED_MB" "$MEM_TOTAL_MB"
  printf 'Load average  : %s %s %s (%s cores, %s per core)\n' "$LOAD1" "$LOAD5" "$LOAD15" "$CORES" "$LOAD_PER_CORE"
  printf 'Disk usage:\n'
  for entry in "${DISKS[@]}"; do
    printf '  %-28s %s%%\n' "${entry#*|}" "${entry%%|*}"
  done
  printf 'Top 5 processes by memory:\n'
  printf '  %-8s %-6s %-9s %s\n' "PID" "%MEM" "RSS(MB)" "COMMAND"
  for entry in "${PROCS[@]}"; do
    IFS='|' read -r pid pmem rss comm <<< "$entry"
    printf '  %-8s %-6s %-9s %s\n' "$pid" "$pmem" "$rss" "$comm"
  done
  for entry in "${MESSAGES[@]}"; do
    printf '%s\n' "$entry"
  done
  printf 'Status: %s (exit %s)\n' "$(status_name | tr '[:lower:]' '[:upper:]')" "$STATUS"
}

render_json() {
  local disks="" procs="" msgs="" entry pid pmem rss comm
  for entry in "${DISKS[@]}"; do
    disks+="${disks:+,}{\"mount\":\"$(json_escape "${entry#*|}")\",\"used_percent\":${entry%%|*}}"
  done
  for entry in "${PROCS[@]}"; do
    IFS='|' read -r pid pmem rss comm <<< "$entry"
    procs+="${procs:+,}{\"pid\":${pid},\"command\":\"$(json_escape "$comm")\",\"mem_percent\":${pmem},\"rss_mb\":${rss}}"
  done
  for entry in "${MESSAGES[@]}"; do
    msgs+="${msgs:+,}\"$(json_escape "$entry")\""
  done
  printf '{"timestamp":"%s","hostname":"%s","status":"%s","exit_code":%s,' \
    "$TIMESTAMP" "$(json_escape "$HOST")" "$(status_name)" "$STATUS"
  printf '"cpu_percent":%s,"memory":{"used_percent":%s,"used_mb":%s,"total_mb":%s},' \
    "$CPU" "$MEM_PCT" "$MEM_USED_MB" "$MEM_TOTAL_MB"
  printf '"load":{"load1":%s,"load5":%s,"load15":%s,"cores":%s,"load1_per_core":%s},' \
    "$LOAD1" "$LOAD5" "$LOAD15" "$CORES" "$LOAD_PER_CORE"
  printf '"disks":[%s],"top_processes":[%s],"warnings":[%s]}\n' "$disks" "$procs" "$msgs"
}

# ---- log rotation and writing -------------------------------------------------
rotate_log() {
  [[ -f $LOG_FILE ]] || return 0
  local size i
  size=$(stat -c %s "$LOG_FILE")
  (( size >= MAX_SIZE_KB * 1024 )) || return 0
  for (( i = KEEP - 1; i >= 1; i-- )); do
    if [[ -f "${LOG_FILE}.${i}" ]]; then
      mv -f "${LOG_FILE}.${i}" "${LOG_FILE}.$(( i + 1 ))"
    fi
  done
  mv -f "$LOG_FILE" "${LOG_FILE}.1"
}

write_log() {  # reads the entry from stdin
  mkdir -p "$(dirname "$LOG_FILE")"
  rotate_log
  cat >> "$LOG_FILE"
}

# ---- main -------------------------------------------------------------------
main() {
  HOST=$(hostname)
  TIMESTAMP=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  CPU=$(cpu_usage)
  collect_memory
  collect_load
  collect_disks
  collect_processes
  evaluate

  local output
  if (( JSON )); then
    output=$(render_json)
    printf '%s\n' "$output"
    local m
    for m in "${MESSAGES[@]}"; do printf '%s\n' "$m" >&2; done
  else
    output=$(render_text)
    printf '%s\n' "$output"
  fi

  if (( WRITE_LOG )); then
    if ! printf '%s\n' "$output" | write_log 2>/dev/null; then
      echo "system_health.sh: could not write log file ${LOG_FILE}" >&2
    fi
  fi

  exit "$STATUS"
}

main