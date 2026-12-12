# syntax=docker/dockerfile:1.7

# ---- Stage 1: build dependencies --------------------------------------------
# Debian 12 + Python 3.11 so the wheels match the distroless runtime below.
FROM python:3.11.11-slim-bookworm@sha256:081075da77b2b55c23c088251026fb69a7b2bf92471e491ff5fd75c192fd38e5 AS builder

ENV PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /build
COPY requirements.txt .
# Install into an isolated dir we can copy wholesale into the final image.
RUN pip install --no-compile --target=/deps -r requirements.txt

# ---- Stage 2: runtime ---------------------------------------------------------
FROM gcr.io/distroless/python3-debian12:nonroot@sha256:7d1042ce588ab97019fe95c24ffca7bc5a82ccdac572511d5e09bda4435c89c5

ARG APP_VERSION=dev
ARG GIT_SHA=unknown
ARG BUILD_DATE=unknown

LABEL org.opencontainers.image.title="devops-task" \
      org.opencontainers.image.description="Small FastAPI service for the DevOps assessment" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.source="https://github.com/ShamsSafwan/DevOps_Project_CICD_Docker_Kubernetes_Cloud"

ENV PYTHONPATH=/deps \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PORT=8080 \
    LOG_LEVEL=INFO \
    ENVIRONMENT=production \
    APP_VERSION=${APP_VERSION}

WORKDIR /srv
COPY --from=builder /deps /deps
COPY app ./app

# 'nonroot' in distroless = uid/gid 65532
USER 65532:65532
EXPOSE 8080

# No shell/curl in distroless, so the probe is a tiny Python module.
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD ["/usr/bin/python3", "-m", "app.healthcheck"]

ENTRYPOINT ["/usr/bin/python3", "-m", "app"]