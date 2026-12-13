"""Configuration, read exclusively from environment variables."""
import os
from dataclasses import dataclass

_VALID_LEVELS = {"DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL"}


@dataclass(frozen=True)
class Settings:
    port: int
    log_level: str
    environment: str
    version: str
    fault_injection: bool


def load_settings() -> Settings:
    log_level = os.environ.get("LOG_LEVEL", "INFO").upper()
    if log_level not in _VALID_LEVELS:
        raise ValueError(f"LOG_LEVEL must be one of {sorted(_VALID_LEVELS)}, got {log_level!r}")
    return Settings(
        port=int(os.environ.get("PORT", "8000")),
        log_level=log_level,
        environment=os.environ.get("ENVIRONMENT", "local"),
        version=os.environ.get("APP_VERSION", "dev"),
        fault_injection=os.environ.get("ENABLE_FAULT_INJECTION", "false").lower()
        in {"1", "true", "yes"},
    )