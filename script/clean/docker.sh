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
builder state. Skip active runs and builders with unknown ownership.
Only an unlocked worktree lock proves that a builder was abandoned.
By default, keep worktool-test:local, worktool-agent:local and all
worktool-rootless-home:* images. Use --all to remove unused images in this list.
HELP
    exit 0
fi

# Snapshot every inventory before deleting anything. Buildx metadata is
# per HOME, but the builder containers and state volumes are daemon-wide.
containers=$(docker container ls -a --no-trunc --format '{{.ID}} {{.Names}} {{.State}} {{.Image}}')
images=$(docker image ls --format '{{.Repository}}:{{.Tag}}')
dangling=$(docker image ls --no-trunc -q --filter dangling=true --filter label=worktool.input)
volumes=$(docker volume ls -q)
declare -A busy=() builders=()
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
    if [[ "$name" =~ ^buildx_buildkit_worktool-(run-[a-f0-9-]+)0$ ]]; then
        builders[${BASH_REMATCH[1]}]=$id
        continue
    fi
    case "$state" in exited|dead) continue ;; esac
    busy[$image]=1
    if [[ "$name" =~ ^worktool-(run-[a-f0-9-]+)$ ]]; then
        busy[${BASH_REMATCH[1]}]=1
        log_info "skip active container $name"
    fi
done <<<"$containers"
while read -r volume; do
    [[ "$volume" =~ ^buildx_buildkit_worktool-(run-[a-f0-9-]+)0_state$ ]] || continue
    tag=${BASH_REMATCH[1]}
    builders[$tag]=${builders[$tag]:-}
done <<<"$volumes"

# A stopped launcher can also leave just a Buildx instance in this HOME.
state_dir="$REPO_ROOT/.agents/state"
for lock in "$state_dir"/worktool-run-*.lock; do
    [[ -f "$lock" && "${lock##*/}" =~ ^worktool-(run-[a-f0-9-]+)\.lock$ ]] || continue
    tag=${BASH_REMATCH[1]}
    builders[$tag]=${builders[$tag]:-}
done

# Keep acquired descriptors open until the entire removal plan has finished.
for tag in "${!builders[@]}"; do
    lock="$state_dir/worktool-$tag.lock"
    if [[ ! -f "$lock" || -L "$lock" ]] || ! command -v flock >/dev/null ||
        ! exec {fd}<"$lock"; then
        busy[$tag]=1
        log_info "skip unknown owner; after checking the owning worktree: docker buildx rm worktool-$tag"
    elif ! flock -n "$fd" || [[ ! "$lock" -ef "/proc/self/fd/$fd" ]]; then
        busy[$tag]=1
        log_info "skip active builder worktool-$tag"
    else
        plan buildx "worktool-$tag" "$tag"
    fi
done

while read -r id name state image; do
    [[ "$state" == exited || "$state" == dead ]] || continue
    if [[ "$name" =~ ^worktool-(run-[a-f0-9-]+)$ ]]; then
        plan container "$id" "${BASH_REMATCH[1]}"
    fi
done <<<"$containers"
while read -r image; do
    [[ "$image" =~ ^worktool-(test|agent|verify|ghostty|system-real|rootless-home):[[:alnum:]_][[:alnum:]_.-]*$ ]] || continue
    if (( ! all )) && [[ "$image" == worktool-test:local || "$image" == worktool-rootless-home:* || "$image" == worktool-agent:local ]]; then
        log_info "skip shared $image"
        continue
    fi
    plan image "$image" "${image#*:}"
done <<<"$images"
while read -r id; do
    [[ "$id" == sha256:* ]] || continue
    plan image "$id"
done <<<"$dangling"

# A different HOME cannot see the instance. Only touch daemon objects
# from the exact UUID inventory whose local worktree lock we hold.
remove_builder() {
    local builder=$1 tag=${1#worktool-} id volume
    if ! docker buildx rm "$builder"; then
        id=${builders[$tag]}
        volume="buildx_buildkit_${builder}0_state"
        if [[ -n "$id" ]]; then
            docker container stop "$id" || return 1
            docker container rm "$id" || return 1
        fi
        if grep -Fx "$volume" <<<"$volumes" >/dev/null; then
            docker volume rm "$volume" || return 1
        fi
    fi
    rm -f -- "$state_dir/$builder.lock"
}

rc=0
for target in "${targets[@]}"; do
    read -r kind name <<<"$target"
    if [[ "$kind" == buildx ]]; then
        remove_builder "$name" || rc=1
    else
        docker "$kind" rm "$name" || rc=1
    fi
done
exit "$rc"
