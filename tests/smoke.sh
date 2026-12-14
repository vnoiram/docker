#!/usr/bin/env bash
# Smoke tests: build (unless SKIP_BUILD=1) and exercise each image briefly.
#   ./tests/smoke.sh [image...]
# Container-side snippets are single-quoted on purpose.
# shellcheck disable=SC2016
set -euo pipefail

cd "$(dirname "$0")/.." || exit 2

# shellcheck source=tests/lib.sh
source tests/lib.sh

img() { echo "$PREFIX/$1:${2:-$TAG}"; }
cname() { echo "smoke-$1-$$"; }

cleanup() { rt rm -f "$@" >/dev/null 2>&1 || true; }

# On any exit (including an aborted run) remove this run's containers/network.
cleanup_run() {
    local ids=()
    mapfile -t ids < <(rt ps -aq --filter "name=^smoke-.*-$$\$" 2>/dev/null)
    (( ${#ids[@]} )) && rt rm -f "${ids[@]}" >/dev/null 2>&1
    rt network rm -f "smoke-net-$$" >/dev/null 2>&1 || true
    cleanup_tmp
}
trap cleanup_run EXIT

# Stop must finish well before the runtime's 10s SIGKILL fallback.
stops_fast() {
    local start end
    start=$(date +%s)
    rt stop -t 10 "$1" >/dev/null || return
    end=$(date +%s)
    (( end - start < 5 ))
}

build() {
    [[ ${SKIP_BUILD:-0} == 1 ]] && return 0
    make --no-print-directory "$1" RUNTIME="$RUNTIME" PREFIX="$PREFIX" TAG="$TAG" >"$LOGS/build-$1.log" 2>&1
}

# Run a command in a throwaway user network; the network name is passed as $NET.
with_net() {
    local NET="smoke-net-$$"
    rt network create "$NET" >/dev/null
    "$@"
    local rc=$?
    rt network rm -f "$NET" >/dev/null 2>&1 || true
    return $rc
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
    check "builder builds when the host user is root (UID/GID 0 -> 1000)" bash -c \
        "make --no-print-directory builder-base RUNTIME=$RUNTIME PREFIX=smoke-uid0-$$ UID=0 GID=0 >'$LOGS/build-builder-uid0.log' 2>&1 \
         && [ \"\$($RUNTIME run --rm smoke-uid0-$$/builder:$TAG id -u)\" = 1000 ]"
    rt rmi "smoke-uid0-$$/builder:$TAG" >/dev/null 2>&1 || true
    check "builder runs as non-root" \
        bash -c "[ \"\$($RUNTIME run --rm $(img builder) id -u)\" != 0 ]"
}

t_drun_never_pulls() {
    check "drun never pulls an unbuilt local/<name> image" bash -c \
        "out=\$(RUNTIME=$RUNTIME timeout 60 '$PWD/bin/drun' smoke-not-built-$$ true 2>&1); rc=\$?; [ \$rc -ne 0 ] && ! grep -qiE 'trying to pull|pulling from' <<<\"\$out\""
}

t_drun_args_no_glob() {
    local dir; dir=$(mktemp -d "$TMP/drunargs.XXXXXX")
    touch "$dir/X=globbed"
    check "drun does not glob-expand DRUN_ARGS" bash -c \
        "cd '$dir' && [ \"\$(DRUN_ARGS='-e X=*' RUNTIME=$RUNTIME '$PWD/bin/drun' $(img toolbox) printenv X)\" = '*' ]"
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
    t_drun_never_pulls
    t_drun_args_no_glob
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
    mkdir -p "$root/.git" "$root/sub"
    echo DOTSECRET > "$root/.env"
    echo DOTSECRET > "$root/.git/config"
    echo DOTSECRET > "$root/sub/.env"
    echo visible > "$root/sub/visible.txt"
    chmod -R a+rX "$root"
    rt run -d --name "$c" -v "$PWD/$root:/srv:ro" --security-opt label=disable "$(img http-serve)" >/dev/null
    check "http-serve serves /srv" wait_for rt exec "$c" sh -c 'wget -qO- http://127.0.0.1:8080/ | grep -q smoke-ok'
    check "http-serve hides dotfiles (incl. encoded / nested paths)" rt exec "$c" sh -c '
        for p in /.env /.git/config /%2eenv /%2Egit/config /sub/.env /sub/%2eenv /sub//.env; do
            wget -qO- "http://127.0.0.1:8080$p" 2>/dev/null | grep -q DOTSECRET && { echo "leak: $p"; exit 1; }
        done
        wget -qO- http://127.0.0.1:8080/sub/ | grep -q visible.txt || exit 1
        ! wget -qO- http://127.0.0.1:8080/sub/ | grep -q "\.env"'
    check "http-serve runs as non-root" bash -c "[ \"\$($RUNTIME exec $c id -u)\" != 0 ]"
    check "http-serve stops quickly" stops_fast "$c"
    cleanup "$c"
}

t_http-echo() {
    local c; c=$(cname http-echo)
    rt run -d --name "$c" "$(img http-echo)" >/dev/null
    check "http-echo /healthz" wait_for rt exec "$c" wget -qO- http://127.0.0.1:8080/healthz
    if rt exec -i -w /app "$c" python - < tests/http_echo.py; then
        ok "http-echo HTTP and process behavior"
    else
        ng "http-echo HTTP and process behavior"
    fi
    check "http-echo stops quickly" stops_fast "$c"
    local exit_code
    if exit_code=$(rt inspect --format '{{.State.ExitCode}}' "$c") && [[ $exit_code == 0 ]]; then
        ok "http-echo exits successfully after SIGTERM"
    else
        ng "http-echo exits successfully after SIGTERM (exit code: ${exit_code:-unknown})"
    fi
    cleanup "$c"
}

sshd_login() {
    local c=$1
    shift
    rt exec "$c" ssh -o StrictHostKeyChecking=no -o BatchMode=yes \
        "$@" user@127.0.0.1 'sudo -n true'
}

sshd_refuses() {
    local output
    output=$(sshd_login "$@" 2>&1) && return 1
    [[ $output == *"Permission denied (publickey)."* ]]
}

t_sshd() {
    local c keydir
    c=$(cname sshd)
    keydir=$(mktemp -d "$TMP/sshkey.XXXXXX")
    ssh-keygen -q -t ed25519 -N '' -f "$keydir/id_ed25519"
    rt run -d --name "$c" -e AUTHORIZED_KEYS="$(cat "$keydir/id_ed25519.pub")" "$(img sshd)" >/dev/null
    # Log in from a client inside the container's own network namespace.
    rt cp "$keydir/id_ed25519" "$c:/tmp/key" >/dev/null
    rt exec "$c" chmod 600 /tmp/key
    check "sshd accepts a key from the environment" wait_for sshd_login "$c" -i /tmp/key
    check "sshd rejects login without public-key authentication" sshd_refuses "$c" -o PubkeyAuthentication=no
    cleanup "$c"

    # sshd requires the mounted key to be owned by root or the login user.
    # Create the fixture as container root so it works with any runner UID.
    rt run --rm --name "$(cname sshd-key-file)" -v "$PWD/$keydir:/keys" \
        --security-opt label=disable --entrypoint /bin/sh "$(img sshd)" \
        -c 'install -m 0644 /keys/id_ed25519.pub /keys/mounted.pub'
    c=$(cname sshd-mounted)
    rt run -d --name "$c" -v "$PWD/$keydir/mounted.pub:/etc/ssh/authorized_keys.d/user:ro" \
        --security-opt label=disable "$(img sshd)" >/dev/null
    rt cp "$keydir/id_ed25519" "$c:/tmp/key" >/dev/null
    rt exec "$c" chmod 600 /tmp/key
    if wait_for sshd_login "$c" -i /tmp/key; then
        ok "sshd accepts a mounted authorized key"
    else
        rt logs "$c" >&2 || true
        ng "sshd accepts a mounted authorized key"
    fi
    cleanup "$c"

    c=$(cname sshd-no-key)
    rt run -d --name "$c" "$(img sshd)" >/dev/null
    check "sshd refuses login when no key is configured" wait_for sshd_refuses "$c"
    check "sshd warns when no key is configured" bash -o pipefail -c \
        '"$1" logs "$2" 2>&1 | grep -F "warning: no authorized key configured"' _ "$RUNTIME" "$c"
    cleanup "$c"
}

check_builder_go() {
    check "builder:$1 compiles and runs Go as a non-root user" \
        rt run --rm "$(img builder "$1")" sh -ec '
            test "$(id -u)" -ne 0
            mkdir -p "$(go env GOPATH)"
            cd "$(mktemp -d)"
            printf "%s\n" "package main" "func main() { println(\"go ok\") }" > main.go
            go build -o hello main.go
            test "$(./hello 2>&1)" = "go ok"'
}

check_builder_rust() {
    check "builder:$1 compiles and runs Rust as a non-root user" \
        rt run --rm "$(img builder "$1")" sh -ec '
            test "$(id -u)" -ne 0
            cargo --version
            cargo clippy --version
            rustfmt --version
            cd "$(mktemp -d)"
            printf "%s\n" "fn main() { println!(\"rust ok\"); }" > main.rs
            rustc main.rs -o hello
            test "$(./hello)" = "rust ok"'
}

check_builder_node() {
    check "builder:$1 runs Node.js, npm and Corepack as a non-root user" \
        rt run --rm "$(img builder "$1")" sh -ec '
            test "$(id -u)" -ne 0
            test "$(node -p "20 + 22")" = 42
            npm --version
            corepack --version
            test -w "$(npm config get cache)"'
}

t_builder-go() { check_builder_go go; }
t_builder-rust() { check_builder_rust rust; }
t_builder-node() { check_builder_node node; }
t_builder-full() {
    check_builder_go full
    check_builder_rust full
    check_builder_node full
}

t_builder-win() {
    local src="$TMP/win"
    mkdir -p "$src"
    cat > "$src/main.cpp" <<'CPP'
#include <iostream>
#include <thread>
int main() { std::thread t([] { std::cout << "hello from windows\n"; }); t.join(); }
CPP
    cat > "$src/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.21)
project(hello CXX)
add_executable(hello main.cpp)
CMAKE
    check "builder-win cross-compiles a static PE32+ exe (std::thread)" \
        env -C "$src" RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img builder win)" bash -c \
        'cmake -S . -B build -G Ninja && cmake --build build && file build/hello.exe | grep -q "PE32+ executable" \
         && ! x86_64-w64-mingw32-objdump -p build/hello.exe | grep -qiE "DLL Name: (libstdc|libgcc|libwinpthread)"'
}

t_secscan() {
    local clean dirty
    clean=$(mktemp -d "$TMP/secscan-clean.XXXXXX")
    dirty=$(mktemp -d "$TMP/secscan-dirty.XXXXXX")
    printf '#!/bin/sh\necho "hello"\n' > "$clean/ok.sh"
    printf 'FROM alpine:3.25\nUSER nobody\nCMD ["true"]\n' > "$clean/Dockerfile"
    # Built at runtime so this repository itself never contains a token-like string.
    printf 'token = "ghp_%s"\n' "$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 36)" > "$dirty/config.py"
    printf '#!/bin/sh\nrm -rf $1/tmp\n' > "$dirty/bad.sh"
    git -C "$dirty" init -q && git -C "$dirty" add -A \
        && git -C "$dirty" -c user.name=t -c user.email=t@example.com commit -qm init
    local run=(env RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img secscan)")
    check "secscan --help" "${run[@]}" --help
    check "secscan passes a clean dir (offline)" \
        env -C "$clean" "${run[@]}" --offline --skip trivy
    # Exit status 1 means "findings"; anything else (125/127, ...) is a broken run.
    check "secscan gitleaks finds a token in git history" \
        bash -c "env -C '$dirty' ${run[*]} --only gitleaks; [ \$? -eq 1 ]"
    check "secscan shellcheck flags a bad script" \
        bash -c "env -C '$dirty' ${run[*]} --only shellcheck; [ \$? -eq 1 ]"
    check "secscan rejects unknown scanner" \
        bash -c "env -C '$clean' ${run[*]} --only nope; [ \$? -eq 2 ]"
    check "secscan --only without a value exits 2 (no hang)" \
        bash -c "env -C '$clean' timeout 60 ${run[*]} --only; [ \$? -eq 2 ]"
    check "secscan --offline trivy works without a cached DB" \
        env -C "$clean" "${run[@]}" --offline --only trivy
    check "secscan bundles trivy/semgrep/hadolint" \
        rt run --rm --entrypoint sh "$(img secscan)" -c 'trivy --version && semgrep --version && hadolint --version && gitleaks version'
}

t_sandbox() {
    local in out
    in=$(mktemp -d "$TMP/sandbox-in.XXXXXX")
    out=$(mktemp -d "$TMP/sandbox-out.XXXXXX")
    echo "payload" > "$in/sample.txt"
    local sb=(env RUNTIME="$RUNTIME" "$PWD/bin/dsandbox" -o "$out" "$in")
    check "sandbox reads input" "${sb[@]}" sh -c 'grep -q payload /input/sample.txt'
    check "sandbox has no network" "${sb[@]}" python3 -c '
import socket
try: socket.create_connection(("1.1.1.1", 53), 2)
except OSError: raise SystemExit(0)
raise SystemExit(1)'
    check "sandbox root fs is read-only" "${sb[@]}" sh -c '! touch /probe'
    check "sandbox input is read-only" "${sb[@]}" sh -c '! touch /input/probe'
    check "sandbox /tmp is noexec" "${sb[@]}" sh -c 'cp /bin/busybox /tmp/x && ! /tmp/x true'
    check "sandbox runs non-root with no capabilities" "${sb[@]}" sh -c \
        '[ "$(id -u)" != 0 ] && grep -q "^CapEff:[[:space:]]*0*$" /proc/self/status'
    check "sandbox can write extracted files to /out" "${sb[@]}" sh -c 'echo x > /out/extracted'
    check "sandbox /out file owned by host user" test -O "$out/extracted"
    check "sandbox single-file target" \
        env RUNTIME="$RUNTIME" "$PWD/bin/dsandbox" "$in/sample.txt" sh -c 'file /input/sample.txt | grep -q text'
}

t_media() {
    local dir; dir=$(mktemp -d "$TMP/media.XXXXXX")
    check "media ffmpeg encodes + ffprobe reads" env -C "$dir" RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img media)" sh -c \
        'ffmpeg -loglevel error -f lavfi -i testsrc=duration=1:size=320x240:rate=10 -pix_fmt yuv420p out.mp4 \
         && ffprobe -v error -show_entries stream=codec_name -of csv=p=0 out.mp4 | grep -q h264'
    check "media imagemagick png->webp/jpeg + exiftool" env -C "$dir" RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img media)" sh -c \
        'magick -size 64x64 xc:red a.png && magick a.png a.webp && magick a.png a.jpg \
         && exiftool -s3 -FileType a.webp | grep -q WEBP && mediainfo out.mp4 | grep -q AVC'
}

t_docs() {
    local dir; dir=$(mktemp -d "$TMP/docs.XXXXXX")
    printf '# 見出し\n\n日本語の本文です。`code` と **強調**。\n\n| a | b |\n|---|---|\n| 1 | 2 |\n' > "$dir/doc.md"
    check "docs md2pdf renders Japanese with Noto CJK" env -C "$dir" RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img docs)" sh -c \
        'md2pdf doc.md && pdffonts doc.pdf | grep -q NotoSerifCJK && pdftotext doc.pdf - | grep -q 日本語の本文'
    mkdir -p "$dir/v1.2" && cp "$dir/doc.md" "$dir/v1.2/notes"
    check "docs md2pdf keeps output next to an extension-less input" env -C "$dir" RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img docs)" sh -c \
        'md2pdf v1.2/notes && test -s v1.2/notes.pdf && test ! -e v1.pdf'
    check "docs pandoc md->docx" env -C "$dir" RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img docs)" pandoc doc.md -o doc.docx
}

t_docs-full() {
    local dir; dir=$(mktemp -d "$TMP/docs-full.XXXXXX")
    printf 'graph LR\n  A[開始] --> B[終了]\n' > "$dir/a.mmd"
    check "docs-full mmdc renders mermaid to svg" env -C "$dir" RUNTIME="$RUNTIME" "$PWD/bin/drun" "$(img docs full)" sh -c \
        'mmdc -i a.mmd -o a.svg && grep -q "<svg" a.svg'
}

_toxiproxy() {
    local echo_c="smoke-toxi-echo-$$" c="smoke-toxi-$$"
    rt run -d --name "$echo_c" --network "$NET" --network-alias upstream "$(img http-echo)" >/dev/null
    rt run -d --name "$c" --network "$NET" "$(img toxiproxy)" >/dev/null
    local cli=(rt exec "$c" toxiproxy-cli)
    check "toxiproxy api up" wait_for "${cli[@]}" list
    check "toxiproxy create proxy" "${cli[@]}" create -l 0.0.0.0:9000 -u upstream:8080 echo
    check "toxiproxy passes traffic" wait_for rt exec "$c" wget -qO- http://127.0.0.1:9000/healthz
    "${cli[@]}" toxic add -t latency -a latency=1500 echo >/dev/null 2>&1
    check "toxiproxy latency toxic delays responses" rt exec "$c" sh -c \
        's=$(date +%s); wget -qO- http://127.0.0.1:9000/healthz >/dev/null; [ $(( $(date +%s) - s )) -ge 1 ]'
    check "toxiproxy stops quickly" stops_fast "$c"
    cleanup "$c" "$echo_c"
}
t_toxiproxy() { build http-echo && with_net _toxiproxy; }

_https-proxy() {
    local echo_c="smoke-https-echo-$$" c="smoke-https-$$"
    rt run -d --name "$echo_c" --network "$NET" --network-alias upstream "$(img http-echo)" >/dev/null
    rt run -d --name "$c" --network "$NET" --network-alias app.test \
        -e SITE_ADDRESS=app.test -e UPSTREAM=http://upstream:8080 "$(img https-proxy)" >/dev/null
    local ca; ca=$(mktemp -d "$TMP/https.XXXXXX")
    check "https-proxy issues local CA" wait_for rt cp "$c:/data/caddy/pki/authorities/local/root.crt" "$ca/root.crt"
    chmod a+r "$ca/root.crt" 2>/dev/null || true
    check "https-proxy serves HTTPS trusted by its CA, forwards proto" wait_for \
        rt run --rm --network "$NET" -v "$PWD/$ca:/ca:ro" --security-opt label=disable "$(img nettools)" \
        sh -c 'curl -fsS --cacert /ca/root.crt https://app.test:8443/x | grep -q "\"X-Forwarded-Proto\": \"https\""'
    check "https-proxy redirects HTTP to HTTPS" \
        rt run --rm --network "$NET" "$(img nettools)" \
        sh -c 'curl -s -o /dev/null -w "%{http_code} %{redirect_url}" http://app.test:8080/ | grep -q "^308 https://app.test"'
    check "https-proxy runs as non-root" bash -c "[ \"\$($RUNTIME exec $c id -u)\" != 0 ]"
    check "https-proxy stops quickly" stops_fast "$c"
    cleanup "$c" "$echo_c"
}
t_https-proxy() { build http-echo && build nettools && with_net _https-proxy; }

mapfile -t all < <(find . -mindepth 2 -maxdepth 2 -name Dockerfile -printf '%h\n' | sed 's|^\./||' | sort)
# Extra stages can be given explicitly: ./tests/smoke.sh docs-full.
# builder-win is also included in the default suite.
all+=(builder-win)
targets=("${@:-${all[@]}}")

for name in "${targets[@]}"; do
    echo "== $name"
    if ! declare -F "t_$name" >/dev/null; then ng "$name has no smoke test"; continue; fi
    if ! build "$name"; then ng "$name build (see $LOGS/build-$name.log)"; continue; fi
    "t_$name"
done

summary
