#!/bin/sh
# Readiness/liveness probe helper: exits 0 when the shared credential cache
# holds a valid (unexpired) Kerberos ticket. Equivalent to `entrypoint.sh check`.
set -eu
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
exec "$SCRIPT_DIR/entrypoint.sh" check
