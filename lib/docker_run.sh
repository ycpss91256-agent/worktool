#!/usr/bin/env bash
# One docker-container builder per invocation. Removing it also drops its
# state volume, without garbage-collecting any other builder's records.
docker_session() {
    local uuid
    read -r uuid </proc/sys/kernel/random/uuid || return 1
    WT_STATE="$1/.agents/state"
    WT_LOCK=""
    WT_TAG="run-${uuid}"
    WT_BUILDER=""
    WT_CONTAINER=""
    WT_PID=""
    WT_IMAGES=()
    trap 'trap "" INT TERM HUP; docker_run_cleanup' EXIT
    trap 'docker_interrupt 130' INT
    trap 'docker_interrupt 143' TERM
    trap 'docker_interrupt 129' HUP
}

docker_interrupt() {
    trap '' INT TERM HUP
    if [[ -n "$WT_PID" ]]; then
        if ! kill -TERM "$WT_PID" 2>/dev/null; then log_info "Docker client already exited"; fi
    fi
    if [[ -n "$WT_CONTAINER" ]]; then
        docker 9>&- container stop -t 5 "$WT_CONTAINER" >&2 || log_warn "cannot stop $WT_CONTAINER"
    fi
    if [[ -n "$WT_PID" ]]; then
        local client_rc=0
        wait "$WT_PID" || client_rc=$?
        log_info "interrupted Docker client exited with $client_rc"
    fi
    exit "$1"
}

# Bash defers traps during foreground commands. wait is interruptible even
# when only the launcher receives TERM. Preserve stdin for interactive Codex.
docker_client() {
    local rc=0
    if [[ "$1" == run ]]; then
        WT_CONTAINER="worktool-${WT_TAG}"
        shift 2 # run --rm
        set -- run --rm --name "$WT_CONTAINER" "$@"
    fi
    docker "$@" 9>&- <&0 &
    WT_PID=$!
    wait "$WT_PID" || rc=$?
    WT_PID=""
    WT_CONTAINER=""
    return "$rc"
}

docker_run_begin() {
    [[ -z "$WT_BUILDER" ]] || return 0
    # FD 9 belongs to this launcher only. In particular, a surviving Docker
    # client must not keep the worktree lock held after a launcher SIGKILL.
    if command -v flock >/dev/null; then
        mkdir -p "$WT_STATE" || return 1
        WT_LOCK="$WT_STATE/worktool-$WT_TAG.lock"
        exec 9>"$WT_LOCK" || return 1
        flock -n 9 || return 1
    else
        log_warn "flock unavailable; manual cleanup cannot prove run ownership"
    fi
    # A pending signal runs before Bash executes the next assignment.
    WT_BUILDER="worktool-$WT_TAG"
    if ! docker 9>&- buildx create --driver docker-container --name "$WT_BUILDER" >/dev/null; then
        WT_BUILDER=""
        return 1
    fi
}

docker_run_cleanup() {
    local image
    for image in "${WT_IMAGES[@]}"; do
        docker 9>&- image rm "$image" >&2 || log_warn "cannot remove $image"
    done
    if [[ -n "$WT_BUILDER" ]] && ! docker 9>&- buildx rm "$WT_BUILDER" >&2; then
        log_warn "cannot remove $WT_BUILDER"
    elif [[ -n "$WT_LOCK" ]]; then
        rm -f -- "$WT_LOCK" 9>&- || log_warn "cannot remove $WT_LOCK"
    fi
    if [[ -n "$WT_LOCK" ]]; then
        exec 9>&-
        WT_LOCK=""
    fi
    WT_BUILDER=""
}

# Both shared Dockerfiles use only remote inputs and COPY --from stages.
# Add any future local COPY/ADD sources to the digest as well.
docker_shared_image() {
    local image=$1 file=$2 context=$3 digest prior id label
    digest=$(sha256sum <"$file") || return 1
    digest=${digest%% *}
    prior=$(docker 9>&- image inspect --format '{{.Id}} {{with index .Config.Labels "worktool.input"}}{{.}}{{end}}' "$image" 2>/dev/null) || prior=""
    read -r id label <<<"$prior"
    [[ "$label" != "$digest" ]] || return 0
    docker_run_begin || return 1
    docker_client build --builder "$WT_BUILDER" --load --label "worktool.input=$digest" \
        -t "$image" -f "$file" "$context" >&2 || return 1
    if [[ -n "$label" && "$id" == sha256:* ]] &&
        docker 9>&- image ls --no-trunc -q --filter dangling=true --filter label=worktool.input | grep -Fx "$id" >/dev/null; then
        docker 9>&- image rm "$id" >&2 || log_warn "cannot retire $id"
    fi
}
