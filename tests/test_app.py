import dataclasses
import json
import logging

import pytest
from fastapi.testclient import TestClient

from app import main as app_main
from app.logging_config import JsonFormatter
from app.main import app
from app.metrics import ERRORS

client = TestClient(app, raise_server_exceptions=False)


def _set_fault_injection(monkeypatch, enabled):
    patched = dataclasses.replace(app_main.settings, fault_injection=enabled)
    monkeypatch.setattr(app_main, "settings", patched)


def test_root_returns_expected_payload():
    r = client.get("/")
    assert r.status_code == 200
    body = r.json()
    assert body["message"] == "Hello from DevOps Task!"
    assert body["status"] == "running"
    assert "version" in body


def test_health_ok():
    r = client.get("/health")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_metrics_exposes_required_series():
    client.get("/")
    text = client.get("/metrics").text
    assert "http_requests_total" in text
    assert "http_request_errors_total" in text
    assert "http_request_duration_seconds_bucket" in text
    assert 'path="/"' in text


def test_fault_injection_is_off_by_default(monkeypatch):
    _set_fault_injection(monkeypatch, False)
    assert client.get("/debug/error").status_code == 404


def test_error_counter_increments_on_5xx(monkeypatch):
    _set_fault_injection(monkeypatch, True)
    before = ERRORS.labels("GET", "/debug/error")._value.get()
    assert client.get("/debug/error").status_code == 500
    assert ERRORS.labels("GET", "/debug/error")._value.get() == before + 1


def test_unknown_path_does_not_create_unbounded_labels():
    client.get("/does-not-exist-123")
    text = client.get("/metrics").text
    assert "does-not-exist-123" not in text
    assert 'path="unmatched"' in text


def test_request_log_is_structured_json(caplog):
    with caplog.at_level(logging.INFO, logger="app"):
        client.get("/")
    rec = next(r for r in caplog.records if r.getMessage() == "request completed")
    out = json.loads(JsonFormatter("test", "x").format(rec))
    assert out["level"] == "info"
    assert out["path"] == "/"
    assert out["status"] == 200


def test_invalid_log_level_rejected(monkeypatch):
    from app.config import load_settings

    monkeypatch.setenv("LOG_LEVEL", "LOUD")
    with pytest.raises(ValueError):
        load_settings()