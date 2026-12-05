#!/usr/bin/env bash
# Bring up each compose stack, check it works, and tear it down again.
#   ./tests/compose.sh [stack...]      (stacks: directories under compose/)
#
# Stacks run under a separate project name ("smoke-<stack>") and on
# non-default ports, so they do not touch stacks you are running yourself.
# Their volumes are removed afterwards.
#
# Environment: COMPOSE (command, auto-detected), RUNTIME
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2
# shellcheck source=tests/lib.sh
source tests/lib.sh

if [[ -z ${COMPOSE:-} ]]; then
    if docker compose version >/dev/null 2>&1; then COMPOSE="docker compose"
    elif command -v docker-compose >/dev/null 2>&1; then COMPOSE="docker-compose"
    elif podman compose version >/dev/null 2>&1; then COMPOSE="podman compose"
    else echo "compose.sh: no compose command found" >&2; exit 2
    fi
fi
read -r -a compose_cmd <<<"$COMPOSE"

# Ports used by the smoke projects (defaults + 20000).
export BIND_ADDR=127.0.0.1
export POSTGRES_PORT=25432 VALKEY_PORT=26379 MAILPIT_SMTP_PORT=21025 MAILPIT_UI_PORT=28025
export PROMETHEUS_PORT=29090 LOKI_PORT=23100 GRAFANA_PORT=23000
export REGISTRY_PORT=25000
export S3_PORT=28333

stack=""
dc() { "${compose_cmd[@]}" -p "smoke-$stack" --project-directory "compose/$stack" -f "compose/$stack/compose.yaml" "$@"; }
http() { curl -fsS -m 5 "$@"; }

pg_ok()     { [[ $(dc exec -T postgres psql -U dev -d dev -tAc 'select 1') == 1 ]]; }
valkey_ok() { [[ $(dc exec -T valkey valkey-cli ping) == PONG ]]; }

c_devstack() {
    check "devstack up (healthy)" dc up -d --wait
    check "devstack postgres query" pg_ok
    check "devstack valkey ping" valkey_ok
    check "devstack mailpit api" wait_for http "http://127.0.0.1:$MAILPIT_UI_PORT/api/v1/info"
}

c_observability() {
    check "observability up" dc up -d --wait
    check "prometheus ready" wait_for -t 60 http "http://127.0.0.1:$PROMETHEUS_PORT/-/ready"
    check "grafana healthy" wait_for -t 90 http "http://127.0.0.1:$GRAFANA_PORT/api/health"
    check "grafana has Prometheus and Loki datasources" bash -c \
        "curl -fsS http://127.0.0.1:$GRAFANA_PORT/api/datasources | grep -q '\"uid\":\"prometheus\"' && curl -fsS http://127.0.0.1:$GRAFANA_PORT/api/datasources | grep -q '\"uid\":\"loki\"'"
    check "loki ready" wait_for -t 90 http "http://127.0.0.1:$LOKI_PORT/ready"
    local now; now=$(date +%s%N)
    check "loki accepts a pushed log line" http -X POST -H 'Content-Type: application/json' \
        --data "{\"streams\":[{\"stream\":{\"job\":\"smoke\"},\"values\":[[\"$now\",\"hello smoke\"]]}]}" \
        "http://127.0.0.1:$LOKI_PORT/loki/api/v1/push"
    check "loki returns the pushed line" wait_for -t 30 bash -c \
        "curl -fsS -G --data-urlencode 'query={job=\"smoke\"}' http://127.0.0.1:$LOKI_PORT/loki/api/v1/query_range | grep -q 'hello smoke'"
    check "prometheus scrapes loki and grafana" wait_for -t 60 bash -c \
        "[ \$(curl -fsS http://127.0.0.1:$PROMETHEUS_PORT/api/v1/targets | grep -o '\"health\":\"up\"' | wc -l) -ge 3 ]"
}

c_registry() {
    check "registry up" dc up -d --wait
    check "registry api" wait_for http "http://127.0.0.1:$REGISTRY_PORT/v2/"
    local ref="127.0.0.1:$REGISTRY_PORT/smoke/alp-loop:test"
    local push=(push)
    is_podman && push+=(--tls-verify=false)
    if rt image inspect "$PREFIX/alp-loop:$TAG" >/dev/null 2>&1 || make --no-print-directory alp-loop >/dev/null 2>&1; then
        rt tag "$PREFIX/alp-loop:$TAG" "$ref"
        check "registry accepts a push" rt "${push[@]}" "$ref"
        check "registry lists the pushed repo" bash -c \
            "curl -fsS http://127.0.0.1:$REGISTRY_PORT/v2/_catalog | grep -q smoke/alp-loop"
        rt rmi "$ref" >/dev/null 2>&1 || true
    else
        ng "registry: could not build alp-loop for push test"
    fi
}

c_s3() {
    check "s3 up" dc up -d --wait
    # Development-only credentials from compose/s3/s3.json.
    local key=devaccesskey secret=devsecretkey-change-me
    local s3=(curl -fsS -m 10 --aws-sigv4 "aws:amz:us-east-1:s3" --user "$key:$secret")
    local base="http://127.0.0.1:$S3_PORT"
    check "s3 create bucket" wait_for -t 60 "${s3[@]}" -X PUT "$base/smoke-bucket"
    check "s3 put object" bash -c "echo hello-s3 | $(printf '%q ' "${s3[@]}") -X PUT --data-binary @- $base/smoke-bucket/hello.txt"
    check "s3 get object" bash -c "$(printf '%q ' "${s3[@]}") $base/smoke-bucket/hello.txt | grep -qx hello-s3"
    check "s3 rejects bad credentials" bash -c \
        "! curl -fsS -m 10 --aws-sigv4 aws:amz:us-east-1:s3 --user '$key:not-$secret' $base/smoke-bucket/hello.txt" # gitleaks:allow (dummy value)
}

mapfile -t all < <(find compose -mindepth 2 -maxdepth 2 -name compose.yaml -printf '%h\n' | sed 's|^compose/||' | sort)
targets=("${@:-${all[@]}}")

for stack in "${targets[@]}"; do
    echo "== compose/$stack"
    if ! declare -F "c_$stack" >/dev/null; then ng "compose/$stack has no test"; continue; fi
    check "compose/$stack config valid" dc config -q
    "c_$stack"
    dc down -v --remove-orphans >/dev/null 2>&1 || ng "compose/$stack down"
done

summary
