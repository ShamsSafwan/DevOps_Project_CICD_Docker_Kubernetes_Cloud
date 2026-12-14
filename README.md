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