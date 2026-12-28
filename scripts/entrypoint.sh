#!/bin/sh
# Generic Kerberos sidecar entrypoint.
#
# Usage: entrypoint.sh {init|renew|check}
#   init   one-shot kinit from the keytab; exit 0 on success (init container)
#   renew  loop: fresh keytab kinit every KRB5_RENEW_INTERVAL_SECONDS (sidecar)
#   check  exit 0 if the shared cache holds a valid ticket (readiness probe)
#
# See README.md for the full list of environment variables.

set -eu
umask 077

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=krb-lib.sh
. "$SCRIPT_DIR/krb-lib.sh"

usage() {
    echo "usage: entrypoint.sh {init|renew|check}" >&2
    exit 64
}

run_init() {
    load_config
    log "initial authentication for $KRB5_PRINCIPAL_FULL (cache $KRB5CCNAME)"
    if ! refresh_cache; then
        die "initial Kerberos authentication failed"
    fi
    log "initial Kerberos authentication successful"
}

run_renew() {
    load_config
    log "renewal started: principal=$KRB5_PRINCIPAL_FULL cache=$KRB5CCNAME interval=${KRB5_RENEW_INTERVAL_SECONDS}s retry=${KRB5_RETRY_INTERVAL_SECONDS}s max_failures=$KRB5_MAX_FAILURES"
    failures=0
    while :; do
        if refresh_cache; then
            failures=0
            log "Kerberos ticket refreshed successfully; next refresh in ${KRB5_RENEW_INTERVAL_SECONDS}s"
            isleep "$KRB5_RENEW_INTERVAL_SECONDS"
        else
            failures=$((failures + 1))
            log_err "Kerberos refresh failed ($failures/$KRB5_MAX_FAILURES)"
            if [ "$failures" -ge "$KRB5_MAX_FAILURES" ]; then
                log_err "Refresh suspended after $KRB5_MAX_FAILURES consecutive failures; administrator intervention required"
                # Stay alive (parity with previous behaviour). The readiness probe
                # reports not-ready once the last good ticket expires.
                while :; do
                    isleep "$KRB5_SUSPENDED_SLEEP_SECONDS"
                done
            fi
            log_err "Retrying in ${KRB5_RETRY_INTERVAL_SECONDS}s"
            isleep "$KRB5_RETRY_INTERVAL_SECONDS"
        fi
    done
}

run_check() {
    load_cache_config
    [ -r "$CC_PATH" ] || {
        log_err "credential cache $CC_PATH missing or unreadable"
        exit 1
    }
    klist -s -c "$KRB5CCNAME" || {
        log_err "no valid Kerberos ticket in $KRB5CCNAME"
        exit 1
    }
}

trap on_signal TERM INT
trap cleanup EXIT

[ $# -eq 1 ] || usage
case $1 in
    init) run_init ;;
    renew) run_renew ;;
    check) run_check ;;
    *) usage ;;
esac
