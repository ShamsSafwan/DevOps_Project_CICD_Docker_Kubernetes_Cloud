# DevOps Project: CI/CD, Docker, Kubernetes, Terraform and Observability

A small FastAPI service taken from source code to a containerised, scanned, observable and
deployable state: Docker, GitHub Actions CI/CD, Terraform (AWS, tested on LocalStack),
Kubernetes manifests, and a Prometheus/Grafana/Loki monitoring stack.

## Architecture

### Delivery: code to running service

```mermaid
flowchart LR
  dev["Developer"] -->|"push / pull request"| gh["GitHub"]
  gh -->|"pull request"| pr["PR checks: ruff, pytest, hadolint, shellcheck, promtool, Trivy"]
  gh -->|"merge to main"| rel["Release: multi-arch build, semver and sha tags"]
  rel --> ghcr[("GHCR image")]
  ghcr -->|"SSM runs deploy.sh: smoke test, rollback"| ec2["EC2 (Terraform: staging and production)"]
  ghcr -.->|"image imported into nodes"| k8s["Kubernetes: Deployment, Service, HPA"]
```

### Observability: how metrics and logs reach Grafana

```mermaid
flowchart LR
  app["app: /metrics"] --> prom["Prometheus"]
  nodeexp["Node Exporter: host metrics"] --> prom
  cadv["cAdvisor: container metrics"] --> prom
  docker["Docker API: container logs"] --> alloy["Grafana Alloy"] --> loki["Loki"]
  prom --> rules["Alert rules"]
  prom --> grafana["Grafana"]
  loki --> grafana
  grafana --> user["Browser: localhost:3000"]
```

Only Grafana is published to the host (`127.0.0.1:3000`). Prometheus, Loki, Alloy, Node Exporter
and cAdvisor sit on an internal Docker network.

## Repository layout

| Path | Contents |
|---|---|
| `app/`, `tests/` | FastAPI service and its unit tests |
| `Dockerfile`, `docker-compose.yml` | Distroless multi-stage image; app plus the monitoring stack |
| `monitoring/` | Prometheus config and alert rules (with unit tests), Loki, Alloy, Grafana provisioning and dashboards |
| `k8s/` | Kubernetes manifests (Kustomize) |
| `terraform/` | AWS infrastructure (EC2, IAM, CloudWatch, S3 state) and LocalStack setup |
| `scripts/` | `system_health.sh`, `deploy.sh`, systemd timer and cron entry |
| `.github/workflows/` | `pr.yml` (checks) and `release.yml` (build, push, deploy) |
| `docs/` | Captured outputs (Terraform, rollout, deploy and rollback demos) |

## Run it locally

Prerequisites: Docker with Compose v2, and Python 3.11+ for the tests.

```bash
git clone https://github.com/ShamsSafwan/DevOps_Project_CICD_Docker_Kubernetes_Cloud.git
cd DevOps_Project_CICD_Docker_Kubernetes_Cloud

cp .env.example .env          # then set GRAFANA_ADMIN_PASSWORD in .env
docker compose up -d --build  # app + Prometheus, Loki, Alloy, Grafana, exporters
docker compose ps             # everything should be running / healthy
```

| What | Where |
|---|---|
| App | http://localhost:8080 (`/`, `/health`, `/metrics`) |
| Grafana | http://localhost:3000, log in with `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD` from `.env` |
| Dashboards | Grafana, Dashboards, folder **DevOps Task**: Application, Host, Containers |

Datasources and dashboards are provisioned from files in `monitoring/grafana/`, so nothing is
configured by hand in the UI.

### Run the tests

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
ruff check . && pytest
```

### Trigger a demo error spike

The app has an opt-in endpoint that returns 500 on purpose. It is off by default.

```bash
# in .env: ENABLE_FAULT_INJECTION=true
docker compose up -d app
for i in $(seq 1 200); do curl -s -o /dev/null localhost:8080/debug/error; sleep 0.5; done
```

## Health script

`scripts/system_health.sh` collects CPU, memory, disk (every mounted filesystem), load average and
the top 5 processes by memory, appends a timestamped entry to a log file, and warns when a threshold
is exceeded. It passes `shellcheck` and uses `set -euo pipefail`.

```bash
scripts/system_health.sh --help
scripts/system_health.sh                          # text report, appended to scripts/health_log.txt
scripts/system_health.sh --json --no-log          # one JSON object on stdout
scripts/system_health.sh --cpu 90 --mem 85 --disk 80
echo $?                                           # 0 healthy, 1 warning, 2 critical, 3 usage error
```

The log rotates at 1 MB and keeps 5 old files. To run it every 5 minutes, use either a systemd
timer or the cron entry:

```bash
sudo install -m 0755 scripts/system_health.sh /usr/local/bin/system_health.sh
sudo cp scripts/systemd/system-health.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now system-health.timer
# or: sudo cp scripts/cron/system-health /etc/cron.d/system-health
```

## Terraform

The code in `terraform/` provisions one EC2 instance (default VPC) with a security group exposing
only port 8080, an instance profile limited to writing one CloudWatch log group and the SSM agent
permissions, user data that installs Docker and runs the container, a CloudWatch log group with a
retention period, and a GitHub OIDC deploy role. State lives in S3 with native locking. One code
base serves both environments: `environments/staging.tfvars` and `environments/production.tfvars`,
each with its own state key.

It was tested against [LocalStack](https://github.com/localstack/localstack) (pinned to the last
release that needs no account), so no AWS account is required. Prerequisites: Docker and
Terraform 1.10 or newer.

```bash
docker compose -f terraform/localstack/docker-compose.yml up -d
curl -s -X PUT localhost:4566/devops-task-tfstate        # create the state bucket

cd terraform
terraform init -backend-config=backend-localstack.hcl -backend-config="key=staging/terraform.tfstate"
terraform plan  -var-file=environments/staging.tfvars
terraform apply -var-file=environments/staging.tfvars
terraform output
terraform destroy -var-file=environments/staging.tfvars
```

For production, re-run `init -reconfigure` with `key=production/terraform.tfstate` and use
`production.tfvars`. Apply staging first: it creates the account-wide OIDC provider that production
looks up. LocalStack keeps data in memory, so after a restart recreate the bucket and re-apply.

On real AWS, drop `use_localstack` and `ami_id` from the tfvars (the code then looks up the latest
Amazon Linux 2023) and point the backend config at a real bucket.

Evidence: `docs/terraform-staging-*.txt`, `docs/terraform-production-*.txt` (plan, apply, destroy)
and `docs/terraform-oidc-*.txt`.

## Kubernetes

Manifests are in `k8s/` (Kustomize): namespace, ConfigMap, Deployment (2 replicas, rolling update
with `maxUnavailable: 0`, liveness and readiness probes on `/health`, CPU and memory requests and
limits, non-root user, read-only root filesystem, dropped capabilities), Service and a CPU-based
HorizontalPodAutoscaler. Access is by port-forward. The cluster used is a 4-node kubeadm cluster.

```bash
# the image must exist on every node (local build shown; see the note below for GHCR)
docker save --platform linux/amd64 devops-task:0.1.0 -o /tmp/devops-task-0.1.0.tar
sudo ctr -n k8s.io images import /tmp/devops-task-0.1.0.tar          # on each node

kubectl apply -k k8s/
kubectl -n devops-task rollout status deployment/devops-task
kubectl -n devops-task port-forward svc/devops-task 8081:80          # then: curl localhost:8081/
```

To use the published image instead of importing one, run
`kubectl -n devops-task set image deployment/devops-task app=ghcr.io/shamssafwan/devops-task:0.1.1`
after the apply.

The HPA needs metrics-server (with `--kubelet-insecure-tls` on a kubeadm cluster).

**Secrets.** The Deployment reads an optional Secret, `devops-task-secrets`. No secret value is in
the repository: `k8s/secret.example.yaml` is a template that is not part of the kustomization, and
the real Secret is created at deploy time:

```bash
kubectl -n devops-task create secret generic devops-task-secrets --from-literal=API_TOKEN="$(openssl rand -hex 16)"
```

The app has no real secrets yet, so this shows the mechanism rather than carrying sensitive data.

**Rolling update and rollback** (commands and output in `docs/k8s-rollout-demo.txt`):

```bash
kubectl -n devops-task set image deployment/devops-task app=devops-task:0.2.0
kubectl -n devops-task rollout status deployment/devops-task
kubectl -n devops-task rollout undo deployment/devops-task
```

A request loop inside the cluster ran during both and returned no failures. A `preStop` sleep keeps
a terminating pod serving while endpoints update.

## CI/CD

| Workflow | Trigger | What it does |
|---|---|---|
| `pr.yml` | pull request to `main` | `ruff`, `pytest` with an 80% coverage gate, hadolint, shellcheck, `promtool` rule lint and tests, image build and Trivy scan that **fails on CRITICAL** |
| `release.yml` | push to `main` | multi-arch build (amd64 and arm64) with layer caching, tags `0.1.<run>` and `sha-<short>`, push to GHCR, then deploy |

All third-party actions are pinned to a full commit SHA.

The release image is `ghcr.io/shamssafwan/devops-task` (public package). Check run:
`docs/release-image-check.txt`. Workflow runs: see the repository's
[Actions tab](https://github.com/ShamsSafwan/DevOps_Project_CICD_Docker_Kubernetes_Cloud/actions).

**Secrets and variables.** No secret is stored. Pushing to GHCR uses the built-in `GITHUB_TOKEN`.
The deploy job assumes an AWS role through GitHub OIDC (short-lived credentials) and runs only
when these repository variables exist:

| Variable | Value |
|---|---|
| `DEPLOY_ENABLED` | `true` |
| `AWS_ROLE_ARN` | the `github_deploy_role_arn` Terraform output |
| `AWS_REGION` | for example `us-east-1` |

The job uses the GitHub environment `staging`; the role only trusts tokens from this repository and
that environment.

**Deploy and rollback.** The deploy job sends `scripts/deploy.sh` to the instance through SSM. The
script pulls the image, starts it, smoke-tests `/health`, and restores the previous image if the
test fails (exit code 1). The deploy job is written but was not run against real AWS, because the
infrastructure was applied to LocalStack, which does not run instances. The script itself was run
on real Docker, with a good update and a deliberately bad release that rolled back:
`docs/deploy-rollback-demo.txt`.

## Observability

| Component | Version | Role | Retention / notes |
|---|---|---|---|
| Prometheus | v2.55.1 | scrapes the app, Node Exporter, cAdvisor every 15s; evaluates alert rules | 7 days or 2 GB, whichever comes first |
| Loki | 3.3.2 | log store | 7 days, enforced by the compactor |
| Grafana Alloy | v1.5.1 | discovers containers through the Docker API, parses JSON logs, ships to Loki | read positions kept in a volume |
| Grafana | 11.4.0 | dashboards on Prometheus and Loki | datasources and dashboards provisioned from files |
| Node Exporter | v1.8.2 | host CPU, memory, disk, network, load | |
| cAdvisor | v0.55.1 | per-container CPU and memory | |

All images are pinned to exact versions. Loki's `retention_period` does nothing on its own: the
compactor (`retention_enabled: true`) is what deletes old data.

### Metrics

The app exposes `http_requests_total` (method, path, status), `http_request_errors_total` (5xx only)
and the `http_request_duration_seconds` histogram. The `path` label is the **route template**, not
the raw URL, and unknown URLs collapse into `unmatched`, so a scanner hitting random paths cannot
create unlimited time series. This is covered by a unit test.

### Logs and label choices

The app writes one JSON object per line to stdout. Alloy parses it and keeps the **index labels
low-cardinality**:

| Field | Stored as | Why |
|---|---|---|
| `service`, `container` | label | a handful of values |
| `level` | label | 5 possible values, and the first thing filtered during an incident |
| `path`, `method`, `status` | structured metadata | still filterable (`\| path="/"`, `\| status >= 500`) but does not multiply streams; any new route would otherwise add a stream |

### Dashboards (provisioned from `monitoring/grafana/dashboards/`)

- **Application**: request rate by path, error ratio and rate, latency p50/p95/p99, instances up. The
  error-rate chart sits next to a Loki panel of error logs, and a full-width logs panel has a
  log-level filter, so a spike can be investigated in one view.
- **Host**: CPU (by mode), memory, disk usage per mount point, disk I/O, network, load per core.
- **Containers**: per-container CPU and memory, and memory **relative to the configured limit**.

### Alerts and thresholds

Six rules in `monitoring/prometheus/rules/alerts.yml`, each covered by a `promtool` unit test
(`monitoring/prometheus/tests/alerts_test.yml`, run in CI):

| Alert | Fires when | `for` | Reasoning |
|---|---|---|---|
| AppDown | `up == 0` | 1m | scrapes run every 15s, so 1m is four misses in a row: long enough to ignore a restart, short for a single-instance service |
| AppHighErrorRate | 5xx above 5% of requests, with at least 0.05 req/s | 5m | the traffic floor stops one failed request out of three from paging; 5m means the problem is sustained |
| AppHighLatencyP95 | p95 above 500 ms | 10m | the app answers in a few ms, so 500 ms is clearly abnormal; a warning with a longer `for` because latency spikes are often transient |
| HostDiskUsageHigh | disk above 80% | 15m | disks fill slowly; 15m ignores short-lived temp files and leaves time to react |
| ContainerMemoryNearLimit | memory working set above 85% of the limit | 5m | the kernel OOM-kills at 100%; 85% leaves time to act and matches the red line on the dashboard |
| MonitoringTargetDown | Node Exporter or cAdvisor `up == 0` | 2m | if an exporter dies the other alerts go silently blind |

Alerts were exercised for real: stopping the app took `AppDown` through `pending` to `firing`, and a
fault-injected error spike fired `AppHighErrorRate`. Alertmanager routing is not set up, so alerts
are visible in Prometheus and Grafana only.

### Network exposure, privileges and hygiene

- Only Grafana is published to the host, and only on `127.0.0.1:3000`. Everything else is on an
  internal Docker network with no route out (`docker ps` shows no published ports for them).
- The Grafana admin password comes from `.env` (`GRAFANA_ADMIN_PASSWORD`); compose refuses to start
  if it is unset. `.env` is git-ignored.
- **Node Exporter** has `pid: host` and a read-only mount of `/` (to read host process and filesystem
  data). It has no extra capabilities and a read-only root filesystem. It is not on the host network,
  so the network panel shows the exporter container's interface, not the host's NICs: a deliberate
  trade-off, because host networking would publish its port.
- **cAdvisor** has read-only mounts of `/`, `/var/run`, `/sys`, `/var/lib/docker` and `/dev/disk`
  (cgroup and Docker data) plus the `/dev/kmsg` device. It is not privileged.
- **Alloy** mounts the Docker socket read-only to discover containers and tail logs. A read-only
  mount does not make the Docker API read-only: anything with socket access is effectively root on
  the host. In production, put a socket proxy in front of it or use a node-level agent.

### Investigating an error spike

1. **Application dashboard:** the *Error ratio* stat turns red and the *Error rate* chart jumps. Note
   when it started and zoom the time range to it. The *Instances up* stat shows whether the app is
   alive at all.
2. **Which endpoint?** *Request rate by path* shows which route carries the traffic, and the logs
   below carry `path` and `status`.
3. **What failed?** The *Error logs* panel next to the chart follows the same time range. Each failed
   request has two lines: a `request completed` line (path, status, duration) and an
   `Exception in ASGI application` line with the **full traceback**; the cause (file, line,
   exception) is at the bottom of it.
4. **Narrow it down in Loki** with Explore, for example
   `{service="app", level="error"} | path="/debug/error"` or `{service="app"} | status >= 500`.
5. **Rule out the platform:** is latency also up (p95 panel)? In the **Containers** dashboard, is the
   app near its memory limit (OOM kills) or CPU-throttled? In the **Host** dashboard, is the machine
   short of CPU, memory or disk? A restart shows as a dip in *Instances up*.
6. **Alert:** `AppHighErrorRate` fires once the ratio stays above 5% for 5 minutes.

This was reproduced with the opt-in fault-injection endpoint (see "Trigger a demo error spike").

### Known issue: cAdvisor and Docker 29

On Docker 29 with the containerd image store, cAdvisor v0.49.1 saw no named containers
(`failed to identify the read-write layer ID` in its logs). This was fixed in later cAdvisor
releases, so the stack uses v0.55.1.

### Run the alert rule tests

```bash
docker run --rm --entrypoint promtool -v "$PWD/monitoring/prometheus:/p:ro" \
  quay.io/prometheus/prometheus:v2.55.1 test rules /p/tests/alerts_test.yml
```


## Design decisions

| Decision | Choice | Trade-off |
|---|---|---|
| Base image | **Distroless** (`python3-debian12:nonroot`), pinned by digest, multi-stage build | No shell or package manager, so a smaller attack surface and fewer CVEs; the cost is that you cannot `docker exec` a shell, which is why the healthcheck is a small Python module. Alpine would be smaller on paper but uses musl, which can break Python wheels |
| Image size | **95.5 MB on disk, 23 MB compressed** | Runtime plus FastAPI, uvicorn and prometheus-client; build tools stay in the builder stage |
| Where it runs | **EC2** for the cloud target | One small service does not justify an orchestrator. ECS/Fargate would remove host management; EKS costs about $73 a month for the control plane alone. Kubernetes is demonstrated on a local cluster instead |
| Deploying to EC2 | **SSM, not SSH** | No inbound port 22 and no SSH keys; the deploy role can only run one command on one instance |
| Image tags | `0.1.<run number>` (major.minor from the `VERSION` file) and `sha-<commit>` | Every image is traceable to a commit and nothing relies on `latest`; deploys use the immutable version tag |
| Secrets | No static credentials anywhere | GHCR uses the built-in `GITHUB_TOKEN`, AWS uses GitHub OIDC, Grafana's password comes from `.env`, the Kubernetes Secret is created out-of-band |
| Terraform state | S3 with native locking (`use_lockfile`), one state key per environment | No DynamoDB table to manage; staging and production share code and differ only in tfvars |
| Log labels | `service`, `container`, `level` only | See "Logs and label choices": low cardinality keeps Loki fast |
| Debug endpoint | `/debug/error` returns 500, **disabled unless `ENABLE_FAULT_INJECTION=true`** | Makes alerts and the incident walkthrough reproducible without a fake-crash route in normal operation |
| Metrics label `path` | Route template, not the raw URL | Bounded cardinality |

## Deployment and rollback strategy

1. **Before merge:** every pull request must pass lint, tests (80% coverage gate), hadolint,
   shellcheck, the alert-rule tests and a Trivy scan that fails on CRITICAL findings. Making these
   required status checks with branch protection is the recommended repository setting.
2. **On merge to `main`:** the release workflow builds a multi-arch image once, tags it with a
   version and a commit SHA, and pushes it to GHCR. The same immutable image is what gets deployed.
3. **Deploy:** the `deploy` job (GitHub environment `staging`) assumes the AWS role through OIDC and
   runs `scripts/deploy.sh` on the instance through SSM. The script starts the new image, smoke-tests
   `/health`, and **restores the previous image automatically** if the check fails. The job then
   fails, so a rolled-back release is visible in the pipeline.
4. **Manual rollback:** run `deploy.sh` with the previous version tag (any earlier tag is still in
   GHCR), or re-run an earlier workflow run. On Kubernetes, `kubectl rollout undo` restores the
   previous ReplicaSet.
5. **Promotion to production:** the same image would be promoted through a `production` GitHub
   environment with required reviewers. The workflow currently deploys only to `staging`.

Limits: on a single EC2 instance the container is replaced in place, so there is a short gap during a
deploy. The Kubernetes path has no gap (`maxUnavailable: 0`, readiness probes, `preStop` sleep).

## Security considerations

- **Secrets.** Nothing sensitive is committed. Short-lived credentials only: OIDC for AWS, the
  workflow token for GHCR. Application secrets would go through the Kubernetes Secret or AWS Secrets
  Manager (see the EKS notes).
- **Image scanning.** Trivy runs on every pull request and fails the build on fixable CRITICAL
  vulnerabilities. Unfixed findings are ignored on purpose, because they cannot be acted on.
- **Supply chain.** Third-party actions are pinned to full commit SHAs (a tag can be moved, and a
  popular scanner action was compromised this way in 2026), and base images are pinned by digest.
- **IAM.** The instance role can only write to its own log group and talk to SSM. The GitHub deploy
  role can only run one SSM document on one instance, and trusts only this repository's
  environment-scoped OIDC token. No static access keys exist.
- **Network exposure.** The security group allows only port 8080, with no SSH. IMDSv2 is required and
  the root volume is encrypted. Locally, only Grafana is published, on localhost.
- **Container hardening.** Non-root user, read-only root filesystem, all capabilities dropped,
  no privilege escalation, default seccomp profile (Kubernetes), no service-account token mounted.
- **Known gaps.** The security group's CIDR defaults to `0.0.0.0/0` (the `allowed_cidr` variable
  restricts it); there is no TLS or authentication in front of the app; Alloy mounts the Docker
  socket; images are not signed and no SBOM is produced.

## Production on EKS

The local Kubernetes setup would change like this:

- **Ingress:** the AWS Load Balancer Controller provisions an ALB with an ACM certificate (TLS),
  replacing the port-forward.
- **Secrets:** External Secrets Operator or the Secrets Store CSI driver sync values from AWS Secrets
  Manager, so no secret passes through manifests or CI.
- **Node autoscaling:** Karpenter or the Cluster Autoscaler adds nodes when pods cannot be
  scheduled; the HPA keeps scaling pods on CPU.
- **IAM:** IAM Roles for Service Accounts (or EKS Pod Identity) give each workload its own
  least-privilege role instead of node-wide permissions.
- **Images and platform:** images come from ECR or GHCR; Terraform provisions the VPC and cluster
  across three availability zones; add PodDisruptionBudgets and topology spread constraints.
- **Delivery and monitoring:** a GitOps tool (Argo CD) applies the manifests, and the
  kube-prometheus-stack chart or Amazon Managed Prometheus and Grafana replace the compose stack.

## Rough monthly AWS cost (production, one instance, us-east-1, on-demand)

| Item | Approx. per month | Basis |
|---|---|---|
| EC2 `t3.small` | $15.18 | AWS price list, $0.0208 per hour |
| Public IPv4 address | about $3.65 | $0.005 per hour |
| EBS gp3, 8 GB | about $0.65 | $0.08 per GB-month |
| CloudWatch Logs | under $1 | about $0.50 per GB ingested; 30-day retention on small logs |
| S3 state, IAM, SSM, OIDC | about $0 | negligible at this scale |
| **Total** | **about $20** | |

Staging on a `t3.micro` ($7.59) comes to roughly $12. Not included: a load balancer (about $16 to
$22 more), a second instance for high availability, and data transfer beyond the monthly free
allowance. EKS would add about $73 a month for the control plane plus the worker nodes. Only the
EC2 rates were checked against AWS's price list; the other figures are approximate. Use the AWS
Pricing Calculator for a quote.

## What I would improve with more time

- Run the deploy job against a real AWS account and keep the workflow logs as evidence.
- Alertmanager routing to Slack or Discord, and alerts from `system_health.sh` to a webhook.
- Sign images (Cosign) and publish an SBOM from the pipeline.
- Dependabot or Renovate for pinned actions, base-image digests and a dependency lock file
  (`pip-tools` or `uv`) for fully reproducible builds.
- Terraform checks in CI (`fmt`, `validate`, `tflint`, `checkov`) and a `plan` comment on pull requests.
- High availability: two instances behind an ALB in an Auto Scaling Group, with rolling or
  blue/green deploys and no gap.
- TLS and authentication in front of the app, and a restricted `allowed_cidr`.
- Replace the `@app.middleware("http")` metrics middleware with a pure ASGI one, which also gives
  much shorter error tracebacks.
- Validate Kubernetes manifests in CI (`kubeconform`), package them as a Helm chart with staging and
  production values, and run the monitoring stack on the cluster.
- Distributed tracing with OpenTelemetry and Tempo.

## How I used AI tools

I used Claude (Anthropic) as a step-by-step pairing assistant. It proposed designs and drafted the
code and configuration; I created every file by hand, ran everything on my own machine, and committed
in small steps on feature branches. Several things only worked after I debugged real failures with
it: cAdvisor not seeing containers on Docker 29, LocalStack rejecting a made-up AMI and a root volume
without a size, a Prometheus query that returned no data, and the image not found on the cluster
nodes.


## Dashboard screenshots

**Application**, during a fault-injected error spike, and the error logs with the traceback:

![Application dashboard during an error spike](docs/screenshots/application-error-spike.png)
![Error logs with traceback](docs/screenshots/application-error-logs.png)

**Host:**

![Host dashboard](docs/screenshots/host.png)

**Containers**, with memory relative to the limit:

![Containers dashboard](docs/screenshots/containers.png)

**System resource usage**
![Resource dashboard](docs/screenshots/disk_and_network.png)