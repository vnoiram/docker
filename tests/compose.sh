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

pg_ok() {
    local sql='CREATE TEMP TABLE smoke (value text);
        INSERT INTO smoke VALUES ('"'"'hello postgres'"'"');
        SELECT value FROM smoke;'
    [[ $(dc exec -T postgres psql -U dev -d dev -qAtv ON_ERROR_STOP=1 -c "$sql") == "hello postgres" ]]
}

valkey_ok() {
    [[ $(dc exec -T valkey valkey-cli SET smoke:key "hello valkey" EX 60) == OK ]] &&
        [[ $(dc exec -T valkey valkey-cli GET smoke:key) == "hello valkey" ]]
}

send_smoke_mail() {
    printf 'From: sender@example.com\r\nTo: recipient@example.com\r\nSubject: Compose smoke\r\n\r\nhello\r\n' |
        curl -fsS -m 10 --mail-from sender@example.com --mail-rcpt recipient@example.com \
            --upload-file - "smtp://127.0.0.1:$MAILPIT_SMTP_PORT"
}

mailpit_received() {
    http "http://127.0.0.1:$MAILPIT_UI_PORT/api/v1/messages" |
        python3 -c 'import json, sys
messages = json.load(sys.stdin)["messages"]
sys.exit(not any(message["Subject"] == "Compose smoke" for message in messages))'
}

c_devstack() {
    check "devstack writes and reads PostgreSQL data" pg_ok
    check "devstack writes and reads a Valkey key" valkey_ok
    check "devstack delivers SMTP mail" wait_for send_smoke_mail
    check "devstack lists the delivered mail in Mailpit" wait_for mailpit_received
}

scrapes_up() {
    http "http://127.0.0.1:$PROMETHEUS_PORT/api/v1/targets" |
        python3 -c 'import json, sys
targets = json.load(sys.stdin)["data"]["activeTargets"]
up_jobs = {target["labels"]["job"] for target in targets if target["health"] == "up"}
sys.exit(not {"prometheus", "grafana", "loki"} <= up_jobs)'
}

c_observability() {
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
    check "prometheus scrapes all three configured jobs" wait_for -t 60 scrapes_up
}

c_registry() {
    check "registry api" wait_for http "http://127.0.0.1:$REGISTRY_PORT/v2/"
    local ref="127.0.0.1:$REGISTRY_PORT/smoke/alp-loop:test"
    local transport=()
    is_podman && transport+=(--tls-verify=false)
    if rt image inspect "$PREFIX/alp-loop:$TAG" >/dev/null 2>&1 || make --no-print-directory alp-loop >/dev/null 2>&1; then
        rt tag "$PREFIX/alp-loop:$TAG" "$ref"
        check "registry accepts a push" rt push "${transport[@]}" "$ref"
        check "registry lists the pushed repo" bash -c \
            "curl -fsS http://127.0.0.1:$REGISTRY_PORT/v2/_catalog | grep -q smoke/alp-loop"
        check "registry tag can be removed locally" rt rmi "$ref"
        check "registry serves the pushed manifest and layers" rt pull "${transport[@]}" "$ref"
        rt rmi "$ref" >/dev/null 2>&1 || true
    else
        ng "registry: could not build alp-loop for push test"
    fi
}

http_status_is() {
    local expected=$1
    shift
    [[ $(curl -sS -m 10 -o /dev/null -w '%{http_code}' "$@") == "$expected" ]]
}

c_s3() {
    # Development-only credentials from compose/s3/s3.json.
    local key=devaccesskey secret=devsecretkey-change-me
    local auth=(--aws-sigv4 aws:amz:us-east-1:s3 --user "$key:$secret")
    local bucket="http://127.0.0.1:$S3_PORT/smoke-bucket"
    local file="$TMP/s3-object"
    printf 'hello-s3\n' > "$file"
    check "s3 create bucket" wait_for -t 60 http -X PUT "${auth[@]}" "$bucket"
    # SeaweedFS can initialize a volume on the first write. Repeating this PUT
    # uses the same key and bytes, and curl bounds the retries.
    check "s3 put object" curl -fsS -m 20 --retry 2 --retry-all-errors --retry-max-time 40 \
        -X PUT --data-binary "@$file" "${auth[@]}" "$bucket/hello.txt"
    check "s3 get object" http -o "$file.download" "${auth[@]}" "$bucket/hello.txt"
    check "s3 returned the uploaded bytes" cmp "$file" "$file.download"
    check "s3 rejects bad credentials with 403" http_status_is 403 \
        --aws-sigv4 aws:amz:us-east-1:s3 --user "$key:not-$secret" "$bucket/hello.txt" # gitleaks:allow (dummy value)
    check "s3 deletes the object" http_status_is 204 -X DELETE "${auth[@]}" "$bucket/hello.txt"
    check "s3 returns 404 for the deleted object" http_status_is 404 "${auth[@]}" "$bucket/hello.txt"
}

mapfile -t all < <(find compose -mindepth 2 -maxdepth 2 -name compose.yaml -printf '%h\n' | sed 's|^compose/||' | sort)
targets=("${@:-${all[@]}}")

for stack in "${targets[@]}"; do
    echo "== compose/$stack"
    if ! declare -F "c_$stack" >/dev/null; then ng "compose/$stack has no test"; continue; fi
    if dc config -q && dc up -d --wait >"$LOGS/compose-$stack.log" 2>&1; then
        ok "compose/$stack config valid and services ready"
        "c_$stack"
    else
        ng "compose/$stack could not start"
        if [[ -f $LOGS/compose-$stack.log ]]; then tail -n 30 "$LOGS/compose-$stack.log" >&2; fi
    fi
    dc down -v --remove-orphans >/dev/null 2>&1 || ng "compose/$stack down"
done

summary
