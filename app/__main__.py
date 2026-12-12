"""Entrypoint: `python -m app`. uvicorn traps SIGTERM/SIGINT and drains in-flight requests."""
import uvicorn

from .main import app, settings

if __name__ == "__main__":
    uvicorn.run(
        app,
        host="0.0.0.0",  # noqa: S104 - container workload; exposure is controlled by the platform
        port=settings.port,
        log_config=None,  # keep our JSON logging
        access_log=False,  # we emit our own structured request log
        timeout_graceful_shutdown=10,
    )