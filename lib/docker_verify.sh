#!/usr/bin/env bash
# The private builder cannot resolve daemon-local FROM tags. Extend the
# same Ghostty stage and import the pinned distrobox scripts as a tar.
docker_verify_prepare() {
    docker_session "$REPO_ROOT"
    VERIFY_CONTEXT=$(mktemp -d)
    trap 'trap "" INT TERM HUP; rm -rf -- "$VERIFY_CONTEXT"; docker_run_cleanup' EXIT
    TEST_IMAGE=${TEST_IMAGE:-worktool-test:local}
    if [[ ${TEST_IMAGE_PREBUILT:-} != 1 && "$TEST_IMAGE" == worktool-test:local ]]; then
        docker_shared_image "$TEST_IMAGE" dockerfile/Dockerfile.test .
    fi
    docker_client run --rm "$TEST_IMAGE" -c 'cd /usr/local/bin && tar cf - distrobox*' >"$VERIFY_CONTEXT/distrobox.tar"
    docker_run_begin
    GHOSTTY_IMAGE=${GHOSTTY_IMAGE:-worktool-ghostty:local}
    VERIFY_IMAGE="worktool-verify:$WT_TAG"
    WT_IMAGES+=("$VERIFY_IMAGE")
    local mirror="APT_MIRROR=${WORKTOOL_APT_MIRROR:-}"
    if [[ ${GHOSTTY_IMAGE_PREBUILT:-} != 1 && "$GHOSTTY_IMAGE" == worktool-ghostty:local ]]; then
        GHOSTTY_IMAGE="worktool-ghostty:$WT_TAG"
        WT_IMAGES+=("$GHOSTTY_IMAGE")
        docker_client build --build-arg "$mirror" --builder "$WT_BUILDER" --load \
            -t "$GHOSTTY_IMAGE" -f dockerfile/Dockerfile.ghostty .
    fi
    mkdir -p "$VERIFY_CONTEXT/script/test"
    cp script/test/apt-mirror.sh "$VERIFY_CONTEXT/script/test/"
    cat dockerfile/Dockerfile.ghostty dockerfile/Dockerfile.verify >"$VERIFY_CONTEXT/Dockerfile"
    docker_client build --build-arg "$mirror" --builder "$WT_BUILDER" --load \
        -t "$VERIFY_IMAGE" "$VERIFY_CONTEXT"
}
