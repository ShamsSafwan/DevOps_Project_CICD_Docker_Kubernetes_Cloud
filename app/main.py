import logging
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

from .config import load_settings
from .logging_config import configure_logging
from .metrics import ERRORS, LATENCY, REQUESTS

settings = load_settings()
configure_logging(settings.log_level, settings.environment, settings.version)
log = logging.getLogger("app")

# Probe/scrape endpoints are logged at DEBUG so they don't drown real traffic.
QUIET_PATHS = {"/health", "/metrics"}


@asynccontextmanager
async def lifespan(_: FastAPI):
    log.info("service starting", extra={"fields": {"port": settings.port}})
    yield
    log.info("service shutting down (SIGTERM received, in-flight requests drained)")


app = FastAPI(title="devops-task", version=settings.version, lifespan=lifespan)


def _route_path(request: Request) -> str:
    route = request.scope.get("route")
    return route.path if route is not None else "unmatched"


@app.middleware("http")
async def observe(request: Request, call_next):
    start = time.perf_counter()
    status = 500
    try:
        response = await call_next(request)
        status = response.status_code
        return response
    finally:
        duration = time.perf_counter() - start
        path, method = _route_path(request), request.method
        REQUESTS.labels(method, path, str(status)).inc()
        LATENCY.labels(method, path).observe(duration)
        if status >= 500:
            ERRORS.labels(method, path).inc()
        level = logging.DEBUG if request.url.path in QUIET_PATHS else logging.INFO
        if status >= 500:
            level = logging.ERROR
        log.log(
            level,
            "request completed",
            extra={
                "fields": {
                    "method": method,
                    "path": path,
                    "status": status,
                    "duration_ms": round(duration * 1000, 2),
                }
            },
        )


@app.get("/")
def root():
    return {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": settings.version,
    }


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.get("/debug/error", include_in_schema=False)
def debug_error():
    """Deliberate 500 to demo alerts and incident investigation. Disabled unless opted in."""
    if not settings.fault_injection:
        raise HTTPException(status_code=404)
    raise RuntimeError("fault injection: deliberate error")