"""Container HEALTHCHECK. Distroless has no curl/shell, so we use Python itself."""
import os
import sys
import urllib.request

try:
    port = os.environ.get("PORT", "8000")
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2) as r:  # noqa: S310
        sys.exit(0 if r.status == 200 else 1)
except Exception:
    sys.exit(1)