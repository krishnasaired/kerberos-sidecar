#!/bin/sh
# krb-lib.sh - shared functions for the generic Kerberos sidecar image.
# Sourced by entrypoint.sh and healthcheck.sh; not meant to be executed directly.
#
# Security notes:
#   * Never enable `set -x` here: variables may hold principal names.
#   * The keytab is only ever passed by path; its content is never read or printed.
#   * All user-supplied values are validated against strict allow-lists before use.

KRB_LOG_PREFIX=${KRB_LOG_PREFIX:-kerberos-sidecar}
CURRENT_TMP=""
SLEEP_PID=""

log() {
    printf '%s %s: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$KRB_LOG_PREFIX" "$*"
}

log_err() {
    log "$@" >&2
}

die() {
    log_err "ERROR: $*"
    exit 1
}

# is_posint VALUE -> 0 if VALUE is a positive decimal integer of at most 9 digits.
is_posint() {
    case $1 in
        '' | *[!0-9]*) return 1 ;;
    esac
    [ "${#1}" -le 9 ] && [ "$1" -gt 0 ]
}

require_posint() {
    # require_posint NAME VALUE
    is_posint "$2" || die "$1 must be a positive integer (got '$2')"
}

# Parses KRB5CCNAME. Only FILE caches are supported because atomic replacement
# relies on rename(2). Sets CC_PATH and CC_DIR and exports a normalised KRB5CCNAME.
load_cache_config() {
    KRB5CCNAME=${KRB5CCNAME:-FILE:/var/run/kerberos/krb5cc}
    case $KRB5CCNAME in
        FILE:*) CC_PATH=${KRB5CCNAME#FILE:} ;;
        /*) CC_PATH=$KRB5CCNAME ;;
        *) die "KRB5CCNAME must be a FILE: cache or an absolute path (got '$KRB5CCNAME')" ;;
    esac
    case $CC_PATH in
        /*) ;;
        *) die "credential cache path must be absolute" ;;
    esac
    case $CC_PATH in
        *[!A-Za-z0-9._/-]* | *..* | */) die "credential cache path contains unsupported characters" ;;
    esac
    CC_DIR=$(dirname "$CC_PATH")
    KRB5CCNAME="FILE:$CC_PATH"
    export KRB5CCNAME
}

# Full configuration for init and renew modes.
load_config() {
    load_cache_config

    KRB5_KEYTAB=${KRB5_KEYTAB:-/etc/kerberos/krb5.keytab}
    KRB5_RENEW_INTERVAL_SECONDS=${KRB5_RENEW_INTERVAL_SECONDS:-14400}
    KRB5_RETRY_INTERVAL_SECONDS=${KRB5_RETRY_INTERVAL_SECONDS:-900}
    KRB5_MAX_FAILURES=${KRB5_MAX_FAILURES:-3}
    KRB5_SUSPENDED_SLEEP_SECONDS=${KRB5_SUSPENDED_SLEEP_SECONDS:-3600}
    KRB5_KINIT_TIMEOUT_SECONDS=${KRB5_KINIT_TIMEOUT_SECONDS:-60}
    KRB5_CACHE_MODE=${KRB5_CACHE_MODE:-0600}

    [ -n "${KRB5_PRINCIPAL:-}" ] || die "KRB5_PRINCIPAL is required"

    # Allow-list: letters, digits and . _ / - @ only. A leading '-' (option
    # injection) and more than one '@' are rejected. Using `case` globbing
    # also rejects embedded newlines.
    case $KRB5_PRINCIPAL in
        *[!A-Za-z0-9._/@-]*) die "KRB5_PRINCIPAL contains unsupported characters" ;;
        -*) die "KRB5_PRINCIPAL must not start with '-'" ;;
        *@*@*) die "KRB5_PRINCIPAL must contain at most one '@'" ;;
        @* | *@) die "KRB5_PRINCIPAL is malformed" ;;
    esac

    KRB5_PRINCIPAL_FULL=$KRB5_PRINCIPAL
    case $KRB5_PRINCIPAL in
        *@*) ;;
        *)
            if [ -n "${KRB5_REALM:-}" ]; then
                case $KRB5_REALM in
                    *[!A-Za-z0-9._-]* | -*) die "KRB5_REALM contains unsupported characters" ;;
                esac
                KRB5_PRINCIPAL_FULL="$KRB5_PRINCIPAL@$KRB5_REALM"
            fi
            ;;
    esac

    case $KRB5_KEYTAB in
        /*) ;;
        *) die "KRB5_KEYTAB must be an absolute path" ;;
    esac
    case $KRB5_KEYTAB in
        *[!A-Za-z0-9._/-]*) die "KRB5_KEYTAB contains unsupported characters" ;;
    esac

    require_posint KRB5_RENEW_INTERVAL_SECONDS "$KRB5_RENEW_INTERVAL_SECONDS"
    require_posint KRB5_RETRY_INTERVAL_SECONDS "$KRB5_RETRY_INTERVAL_SECONDS"
    require_posint KRB5_MAX_FAILURES "$KRB5_MAX_FAILURES"
    require_posint KRB5_SUSPENDED_SLEEP_SECONDS "$KRB5_SUSPENDED_SLEEP_SECONDS"
    require_posint KRB5_KINIT_TIMEOUT_SECONDS "$KRB5_KINIT_TIMEOUT_SECONDS"

    # Never allow world access to the ticket cache. 0640/0660 exist for pods whose
    # containers run under different UIDs but share a group (fsGroup).
    case $KRB5_CACHE_MODE in
        0600 | 0640 | 0660) ;;
        *) die "KRB5_CACHE_MODE must be one of 0600, 0640, 0660" ;;
    esac

    [ -f "$KRB5_KEYTAB" ] || die "keytab not found at $KRB5_KEYTAB (mount it from an OpenShift Secret)"
    [ -r "$KRB5_KEYTAB" ] || die "keytab at $KRB5_KEYTAB is not readable by uid $(id -u) (check Secret defaultMode and fsGroup)"
    [ -s "$KRB5_KEYTAB" ] || die "keytab at $KRB5_KEYTAB is empty"
    [ -d "$CC_DIR" ] || die "credential cache directory $CC_DIR does not exist (mount a shared emptyDir)"
    [ -w "$CC_DIR" ] || die "credential cache directory $CC_DIR is not writable by uid $(id -u)"
}

cleanup() {
    if [ -n "$CURRENT_TMP" ]; then
        rm -f "$CURRENT_TMP"
        CURRENT_TMP=""
    fi
}

# Sleep that can be interrupted by SIGTERM/SIGINT (a foreground `sleep` would
# delay trap handlers until it finishes).
isleep() {
    sleep "$1" &
    SLEEP_PID=$!
    wait "$SLEEP_PID" || true
    SLEEP_PID=""
}

on_signal() {
    log "signal received, shutting down"
    if [ -n "$SLEEP_PID" ]; then
        kill "$SLEEP_PID" 2>/dev/null || true
    fi
    cleanup
    exit 0
}

# Fresh keytab-based kinit into a temp cache in the same directory as the live
# cache, validate it, fix permissions, then atomically rename over the live cache.
# On any failure the existing live cache is left untouched.
refresh_cache() {
    CURRENT_TMP=$(mktemp "$CC_DIR/.krb5cc.XXXXXX") || return 1
    if timeout "$KRB5_KINIT_TIMEOUT_SECONDS" \
        kinit -c "FILE:$CURRENT_TMP" -kt "$KRB5_KEYTAB" "$KRB5_PRINCIPAL_FULL" &&
        klist -s -c "FILE:$CURRENT_TMP" &&
        chmod "$KRB5_CACHE_MODE" "$CURRENT_TMP" &&
        mv -f "$CURRENT_TMP" "$CC_PATH"; then
        CURRENT_TMP=""
        return 0
    fi
    cleanup
    return 1
}
