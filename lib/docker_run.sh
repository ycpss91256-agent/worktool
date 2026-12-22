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

# Both shared Dockerfiles use only remote inputs and COPY --from stages.
# Add any future local COPY/ADD sources to the digest as well.
docker_shared_image() {
    local image=$1 file=$2 context=$3 digest prior id label
    digest=$(sha256sum <"$file") || return 1
    digest=${digest%% *}
    prior=$(docker image inspect --format '{{.Id}} {{with index .Config.Labels "worktool.input"}}{{.}}{{end}}' "$image" 2>/dev/null) || prior=""
    read -r id label <<<"$prior"
    [[ "$label" != "$digest" ]] || return 0
    docker_run_begin || return 1
    docker build --builder "$WT_BUILDER" --load --label "worktool.input=$digest" \
        -t "$image" -f "$file" "$context" >&2 || return 1
    if [[ -n "$label" && "$id" == sha256:* ]] &&
        docker image ls --no-trunc -q --filter dangling=true --filter label=worktool.input | grep -Fx "$id" >/dev/null; then
        docker image rm "$id" >&2 || log_warn "cannot retire $id"
    fi
}
