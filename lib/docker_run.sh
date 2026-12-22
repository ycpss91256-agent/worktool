#!/usr/bin/env bash
# One docker-container builder per invocation. Removing it also drops its
# state volume, without garbage-collecting any other builder's records.
docker_run_begin() {
    [[ -z "${WT_BUILDER:-}" ]] || return 0
    local uuid
    read -r uuid </proc/sys/kernel/random/uuid || return 1
    WT_TAG="run-${uuid}"
    WT_BUILDER="worktool-${WT_TAG}"
    WT_IMAGES=()
    trap docker_run_cleanup EXIT
    trap "exit 130" INT
    trap "exit 143" TERM
    docker buildx create --driver docker-container --name "$WT_BUILDER" >/dev/null
}

docker_run_cleanup() {
    local image
    for image in "${WT_IMAGES[@]}"; do
        docker image rm "$image" >&2 || log_warn "cannot remove $image"
    done
    docker buildx rm "$WT_BUILDER" >&2 || log_warn "cannot remove $WT_BUILDER"
}
