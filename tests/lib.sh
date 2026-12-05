# Shared helpers for tests/*.sh (sourced, not executed).
# shellcheck shell=bash

RUNTIME=${RUNTIME:-$(command -v docker >/dev/null 2>&1 && echo docker || echo podman)}
PREFIX=${PREFIX:-local}
TAG=${TAG:-latest}
# Per-run scratch space, removed on exit unless KEEP_TMP=1.
# Build logs go to $LOGS and are kept (CI prints them on failure).
LOGS=tests/.tmp/logs
mkdir -p "$LOGS"
TMP=$(mktemp -d tests/.tmp/run.XXXXXX)
cleanup_tmp() {
    if [[ ${KEEP_TMP:-0} == 1 ]]; then
        echo "kept scratch files in $TMP"
    elif [[ $TMP == tests/.tmp/run.* ]]; then
        rm -rf -- "$TMP" 2>/dev/null || echo "note: could not fully remove $TMP" >&2
    fi
}
trap cleanup_tmp EXIT

pass=0
fail=0
failed=()

rt() { "$RUNTIME" "$@"; }
is_podman() { [[ $("$RUNTIME" --version 2>/dev/null) == *[Pp]odman* ]]; }

ok()   { echo "  ok   $*"; pass=$((pass + 1)); }
ng()   { echo "  FAIL $*" >&2; fail=$((fail + 1)); failed+=("$*"); }
check() { local desc=$1; shift; if "$@" >/dev/null 2>&1; then ok "$desc"; else ng "$desc"; fi; }

# Wait until a command succeeds: wait_for [-t seconds] cmd...
wait_for() {
    local secs=15 _
    if [[ $1 == -t ]]; then secs=$2; shift 2; fi
    for _ in $(seq 1 $((secs * 2))); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.5
    done
    return 1
}

summary() {
    echo
    echo "passed: $pass, failed: $fail"
    if (( fail > 0 )); then
        printf '  - %s\n' "${failed[@]}" >&2
        return 1
    fi
}
