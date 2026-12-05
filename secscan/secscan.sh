#!/usr/bin/env bash
# Run a set of scanners against a directory and summarize the results.
#
#   secscan [options] [path]        (path defaults to the current directory)
#
# Scanners:
#   * gitleaks    secrets in git history (or in files when not a git repo)
#   * trivy       vulnerable dependencies, secrets and IaC misconfigurations
#   * semgrep     static analysis (needs network to fetch rules)
#   * hadolint    Dockerfile lint
#   * shellcheck  shell script lint
#
# Options:
#   --only a,b    run only these scanners
#   --skip a,b    skip these scanners
#   --offline     skip scanners that need the network (semgrep, trivy DB update)
#   -h, --help    show this help
#
# Environment:
#   SEMGREP_CONFIG         semgrep ruleset (default: p/default)
#   SEMGREP_EXCLUDE_RULES  comma-separated semgrep rule ids to ignore
#   TRIVY_SEVERITY         severities that fail the run (default: HIGH,CRITICAL)
#   HADOLINT_FAILURE_THRESHOLD  hadolint level that fails the run (default: warning)
#
# In a git work tree, paths ignored by .gitignore are not scanned (gitleaks
# scans the history). Per-repo suppressions use each tool's native files:
# .gitleaksignore, .trivyignore, .semgrepignore, .hadolint.yaml, .shellcheckrc
#
# Exit status: 0 when every scanner passed, 1 when any reported findings,
# 2 on usage errors.
# run_* functions are dispatched dynamically ("run_$name").
# shellcheck disable=SC2329
set -uo pipefail

ALL=(gitleaks trivy semgrep hadolint shellcheck)
only=""
skip=""
offline=0
target="."

usage() { sed -n '2,/^# run_\*/{/^# run_\*/d;s/^# \{0,1\}//;p}' "$0"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --only|--skip)
            if [[ $# -lt 2 || -z $2 || $2 == -* ]]; then
                echo "secscan: $1 needs a comma-separated list of scanners" >&2
                exit 2
            fi
            [[ $1 == --only ]] && only=$2 || skip=$2
            shift 2 ;;
        --only=*) only=${1#*=}; shift ;;
        --skip=*) skip=${1#*=}; shift ;;
        --offline) offline=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "secscan: unknown option: $1" >&2; exit 2 ;;
        *) target=$1; shift ;;
    esac
done

if [[ ! -d $target ]]; then
    echo "secscan: not a directory: $target" >&2
    exit 2
fi
cd "$target" || exit 2

for name in ${only//,/ } ${skip//,/ }; do
    if [[ " ${ALL[*]} " != *" $name "* ]]; then
        echo "secscan: unknown scanner: $name (choose from: ${ALL[*]})" >&2
        exit 2
    fi
done

enabled() {
    local name=$1
    if [[ -n $only && ",$only," != *",$name,"* ]]; then return 1; fi
    if [[ ",$skip," == *",$name,"* ]]; then return 1; fi
    return 0
}

in_git() { git rev-parse --is-inside-work-tree >/dev/null 2>&1; }

# All candidate files, NUL-separated. Honors .gitignore inside a git work tree.
list_files() {
    if in_git; then
        git ls-files -z --cached --others --exclude-standard
    else
        find . \( -name .git -o -name node_modules -o -name vendor -o -name .venv \) -prune \
            -o -type f -print0
    fi
}

run_gitleaks() {
    if in_git; then
        gitleaks git --no-banner --redact --verbose .
    else
        gitleaks dir --no-banner --redact --verbose .
    fi
}

run_trivy() {
    local extra=() scanners=vuln,secret,misconfig
    if (( offline )); then
        extra+=(--skip-db-update --skip-check-update --offline-scan)
        # Without a cached vulnerability DB only the bundled checks can run.
        if [[ ! -s ${TRIVY_CACHE_DIR:-$HOME/.cache/trivy}/db/trivy.db ]]; then
            echo "no cached vulnerability DB; running secret/misconfig checks only"
            scanners=secret,misconfig
        fi
    fi
    if in_git; then
        local p
        while IFS= read -r -d '' p; do
            if [[ $p == */ ]]; then extra+=(--skip-dirs "${p%/}"); else extra+=(--skip-files "$p"); fi
        done < <(git ls-files -z --others --ignored --exclude-standard --directory)
    fi
    trivy fs --quiet --exit-code 1 \
        --scanners "$scanners" \
        --severity "${TRIVY_SEVERITY:-HIGH,CRITICAL}" \
        "${extra[@]}" .
}

run_semgrep() {
    if (( offline )); then
        echo "skipped (--offline)"
        return 0
    fi
    local extra=() rule
    for rule in ${SEMGREP_EXCLUDE_RULES//,/ }; do extra+=(--exclude-rule "$rule"); done
    semgrep scan --quiet --error --metrics=off --config "${SEMGREP_CONFIG:-p/default}" "${extra[@]}" .
}

run_hadolint() {
    local files=() f
    while IFS= read -r -d '' f; do
        [[ -f $f ]] || continue
        case ${f##*/} in
            Dockerfile|Dockerfile.*|*.Dockerfile|Containerfile) files+=("$f") ;;
        esac
    done < <(list_files)
    if [[ ${#files[@]} -eq 0 ]]; then echo "no Dockerfiles"; return 0; fi
    # Info-level notes are shown but do not fail the run.
    HADOLINT_FAILURE_THRESHOLD=${HADOLINT_FAILURE_THRESHOLD:-warning} hadolint "${files[@]}"
}

run_shellcheck() {
    local files=() f
    local shebang_re='^#!.*[/[:space:]](ba|da|k)?sh([[:space:]]|$)'
    while IFS= read -r -d '' f; do
        [[ -f $f ]] || continue
        case $f in
            *.sh|*.bash) files+=("$f") ;;
            *) [[ -x $f && $(head -n 1 "$f" 2>/dev/null) =~ $shebang_re ]] && files+=("$f") ;;
        esac
    done < <(list_files)
    if [[ ${#files[@]} -eq 0 ]]; then echo "no shell scripts"; return 0; fi
    shellcheck "${files[@]}"
}

if [[ -t 1 ]]; then bold=$'\033[1m' reset=$'\033[0m'; else bold="" reset=""; fi

declare -A result
failed=0
for name in "${ALL[@]}"; do
    enabled "$name" || continue
    printf '\n%s== %s%s\n' "$bold" "$name" "$reset"
    if "run_$name"; then
        result[$name]=ok
    else
        result[$name]=FAIL
        failed=1
    fi
done

printf '\n%s== summary%s\n' "$bold" "$reset"
for name in "${ALL[@]}"; do
    [[ -n ${result[$name]:-} ]] && printf '  %-11s %s\n' "$name" "${result[$name]}"
done
exit "$failed"
