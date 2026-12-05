#!/usr/bin/env bash
# Smoke tests: build (unless SKIP_BUILD=1) and exercise each image briefly.
#   ./tests/smoke.sh [image...]
set -euo pipefail

cd "$(dirname "$0")/.."

RUNTIME=${RUNTIME:-$(command -v docker >/dev/null 2>&1 && echo docker || echo podman)}
PREFIX=${PREFIX:-local}
TAG=${TAG:-latest}
TMP=tests/.tmp
mkdir -p "$TMP"

pass=0
fail=0
failed=()

img() { echo "$PREFIX/$1:$TAG"; }
rt() { "$RUNTIME" "$@"; }
cname() { echo "smoke-$1-$$"; }

ok()   { echo "  ok   $*"; pass=$((pass + 1)); }
ng()   { echo "  FAIL $*" >&2; fail=$((fail + 1)); failed+=("$*"); }
check() { local desc=$1; shift; if "$@" >/dev/null 2>&1; then ok "$desc"; else ng "$desc"; fi; }

cleanup() { rt rm -f "$@" >/dev/null 2>&1 || true; }

# Wait until a command succeeds (max ~15s).
wait_for() { local _; for _ in $(seq 1 30); do "$@" >/dev/null 2>&1 && return 0; sleep 0.5; done; return 1; }

# Stop must finish well before the runtime's 10s SIGKILL fallback.
stops_fast() {
    local start end
    start=$(date +%s)
    rt stop -t 10 "$1" >/dev/null
    end=$(date +%s)
    (( end - start < 5 ))
}

build() {
    [[ ${SKIP_BUILD:-0} == 1 ]] && return 0
    if [[ $1 == builder ]]; then
        make --no-print-directory builder-base RUNTIME="$RUNTIME" PREFIX="$PREFIX" TAG="$TAG" >"$TMP/build-$1.log" 2>&1
    else
        make --no-print-directory "$1" RUNTIME="$RUNTIME" PREFIX="$PREFIX" TAG="$TAG" >"$TMP/build-$1.log" 2>&1
    fi
}

t_alp-loop() {
    local c; c=$(cname alp-loop)
    rt run -d --name "$c" "$(img alp-loop)" >/dev/null
    check "alp-loop stays running" rt exec "$c" true
    cleanup "$c"
}

t_deb-loop() {
    local c; c=$(cname deb-loop)
    rt run -d --name "$c" "$(img deb-loop)" >/dev/null
    check "deb-loop exec curl" rt exec "$c" curl --version
    check "deb-loop stops quickly (tini)" stops_fast "$c"
    cleanup "$c"
}

t_builder() {
    local src="$TMP/hello"
    mkdir -p "$src"
    cat > "$src/hello.c" <<'C'
#include <stdio.h>
int main(void) { puts("hello from builder"); return 0; }
C
    cat > "$src/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.16)
project(hello C)
add_executable(hello hello.c)
CMAKE
    # bin/drun maps the host user into the container (keep-id / --user).
    check "builder cmake+ninja build via drun" \
        env -C "$src" RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img builder)" \
        bash -c 'cmake -S . -B build -G Ninja && cmake --build build && ./build/hello | grep -q "hello from builder"'
    check "builder runs as non-root" \
        bash -c "[ \"\$($RUNTIME run --rm $(img builder) id -u)\" != 0 ]"
}

t_toolbox_drun_home() {
    local dir; dir=$(mktemp -d "$TMP/drun.XXXXXX")
    check "drun keeps dotfiles out of \$PWD" bash -c \
        "cd '$dir' && RUNTIME=$RUNTIME '$PWD/bin/drun' $(img toolbox) sh -c 'touch ~/.probe && git config --global user.name x' && [ -z \"\$(ls -A)\" ]"
}

t_nettools() {
    check "nettools has dig/tcpdump/nmap/mtr" \
        rt run --rm "$(img nettools)" sh -c 'command -v dig && command -v tcpdump && command -v nmap && command -v mtr && command -v iperf3'
}

t_toolbox() {
    check "toolbox has rg/fd/jq/yq/fzf/bat" \
        rt run --rm "$(img toolbox)" sh -c 'rg --version && fd --version && jq --version && yq --version && fzf --version && bat --version'
    t_toolbox_drun_home
}

t_dbclients() {
    check "dbclients has psql/mariadb/redis-cli/sqlite3" \
        rt run --rm "$(img dbclients)" sh -c 'psql --version && mariadb --version && redis-cli --version && sqlite3 --version'
}

t_http-serve() {
    local c; c=$(cname http-serve)
    local root="$TMP/www"
    mkdir -p "$root"
    echo "smoke-ok" > "$root/index.html"
    chmod -R a+rX "$root"
    rt run -d --name "$c" -v "$PWD/$root:/srv:ro" --security-opt label=disable "$(img http-serve)" >/dev/null
    check "http-serve serves /srv" wait_for rt exec "$c" sh -c 'wget -qO- http://127.0.0.1:8080/ | grep -q smoke-ok'
    check "http-serve stops quickly" stops_fast "$c"
    cleanup "$c"
}

t_http-echo() {
    local c; c=$(cname http-echo)
    rt run -d --name "$c" "$(img http-echo)" >/dev/null
    check "http-echo /healthz" wait_for rt exec "$c" wget -qO- http://127.0.0.1:8080/healthz
    check "http-echo echoes headers" rt exec "$c" sh -c \
        'wget -qO- --header "X-Smoke: yes" "http://127.0.0.1:8080/a?b=1" | grep -q "\"X-Smoke\": \"yes\""'
    check "http-echo /status/418" rt exec "$c" python -c \
        'import urllib.request as u, urllib.error as e
try: u.urlopen("http://127.0.0.1:8080/status/418")
except e.HTTPError as x: raise SystemExit(0 if x.code == 418 else 1)
raise SystemExit(1)'
    check "http-echo rejects bad Content-Length with 400" rt exec "$c" python -c \
        'import http.client as h
c = h.HTTPConnection("127.0.0.1", 8080); c.putrequest("POST", "/")
c.putheader("Content-Length", "abc"); c.endheaders()
raise SystemExit(0 if c.getresponse().status == 400 else 1)'
    check "http-echo /status/204 has no body" rt exec "$c" python -c \
        'import http.client as h
c = h.HTTPConnection("127.0.0.1", 8080); c.request("GET", "/status/204"); r = c.getresponse()
raise SystemExit(0 if r.status == 204 and r.getheader("Content-Length") is None and r.read() == b"" else 1)'
    check "http-echo stops quickly" stops_fast "$c"
    cleanup "$c"
}

t_sshd() {
    local c; c=$(cname sshd)
    local keydir; keydir=$(mktemp -d "$TMP/sshkey.XXXXXX")
    ssh-keygen -q -t ed25519 -N '' -f "$keydir/id_ed25519"
    rt run -d --name "$c" -e AUTHORIZED_KEYS="$(cat "$keydir/id_ed25519.pub")" "$(img sshd)" >/dev/null
    # Log in from a client inside the container's own network namespace.
    rt cp "$keydir/id_ed25519" "$c:/tmp/key" >/dev/null
    rt exec "$c" chmod 600 /tmp/key
    check "sshd pubkey login" wait_for rt exec "$c" \
        ssh -i /tmp/key -o StrictHostKeyChecking=no -o BatchMode=yes user@127.0.0.1 'sudo -n true && echo ok'
    check "sshd rejects password auth" bash -c \
        "! $RUNTIME exec $c ssh -o StrictHostKeyChecking=no -o BatchMode=yes -o PubkeyAuthentication=no user@127.0.0.1 true"
    cleanup "$c"
}

mapfile -t all < <(find . -mindepth 2 -maxdepth 2 -name Dockerfile -printf '%h\n' | sed 's|^\./||' | sort)
targets=("${@:-${all[@]}}")

for name in "${targets[@]}"; do
    echo "== $name"
    if ! build "$name"; then ng "$name build"; continue; fi
    if declare -F "t_$name" >/dev/null; then
        "t_$name"
    else
        ng "$name has no smoke test"
    fi
done

echo
echo "passed: $pass, failed: $fail"
if (( fail > 0 )); then
    printf '  - %s\n' "${failed[@]}" >&2
    exit 1
fi
