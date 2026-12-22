#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
# shellcheck source-path=SCRIPTDIR/../../lib
# shellcheck source=log.sh
source "${REPO_ROOT}/lib/log.sh"

all=0 help=0
for arg in "$@"; do
    case "$arg" in
        -h|--help) help=1 ;;
        --all) all=1 ;;
        *) printf "docker.sh: unknown option '%s' (see --help)\n" "$arg" >&2; exit 2 ;;
    esac
done
if (( help )); then
    cat <<'HELP'
Usage: just clean docker [--all]
List before removing stopped worktool runners, temporary images and private
builder state. List and skip active runs. Keep worktool-test:local and
worktool-agent:local unless --all is given and they are unused.
HELP
    exit 0
fi

# Snapshot every inventory before deleting anything. Buildx metadata is
# per HOME, but the builder containers and state volumes are daemon-wide.
containers=$(docker container ls -a --no-trunc --format '{{.ID}} {{.Names}} {{.State}} {{.Image}}')
images=$(docker image ls --format '{{.Repository}}:{{.Tag}}')
dangling=$(docker image ls --no-trunc -q --filter dangling=true --filter label=worktool.input)
volumes=$(docker volume ls -q)
declare -A busy=()
targets=()
plan() {
    if [[ -n "${busy[$2]:-}" || -n "${busy[${3:-none}]:-}" ]]; then
        log_info "skip active $1 $2"
    else
        log_info "remove $1 $2"
        targets+=("$1 $2")
    fi
}

while read -r id name state image; do
    [[ -n "$id" ]] || continue
    case "$state" in exited|dead) continue ;; esac
    busy[$image]=1
    if [[ "$name" =~ ^buildx_buildkit_worktool-(run-[a-f0-9-]+)0$ || "$name" =~ ^worktool-(run-[a-f0-9-]+)$ ]]; then
        busy[${BASH_REMATCH[1]}]=1
        log_info "skip active container $name"
    fi
done <<<"$containers"
while read -r id name state image; do
    [[ "$state" == exited || "$state" == dead ]] || continue
    if [[ "$name" =~ ^buildx_buildkit_worktool-(run-[a-f0-9-]+)0$ || "$name" =~ ^worktool-(run-[a-f0-9-]+)$ ]]; then
        plan container "$id" "${BASH_REMATCH[1]}"
    fi
done <<<"$containers"
while read -r image; do
    [[ "$image" =~ ^worktool-(test|agent|verify|ghostty|system-real):[[:alnum:]_][[:alnum:]_.-]*$ ]] || continue
    if (( ! all )) && [[ "$image" == worktool-test:local || "$image" == worktool-agent:local ]]; then
        log_info "skip shared $image"
        continue
    fi
    plan image "$image" "${image#*:}"
done <<<"$images"
while read -r id; do
    [[ "$id" == sha256:* ]] || continue
    plan image "$id"
done <<<"$dangling"
while read -r volume; do
    [[ "$volume" =~ ^buildx_buildkit_worktool-(run-[a-f0-9-]+)0_state$ ]] || continue
    plan volume "$volume" "${BASH_REMATCH[1]}"
done <<<"$volumes"

rc=0
for target in "${targets[@]}"; do
    read -r kind name <<<"$target"
    docker "$kind" rm "$name" || rc=1
done
exit "$rc"
