#!/usr/bin/env bash
# verify-all.sh - run `just test accept-all` in the acceptance container, as the
# CI verify-all job does (#1097). The checkout is mounted at the same
# absolute path inside and outside, so the Docker gates it starts through
# the host daemon see the same code; a linked worktree also gets its
# common Git directory mounted read-only (lib/git_common_dir.sh).
# shellcheck source-path=SCRIPTDIR/../../lib
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
# shellcheck source=log.sh
source "${REPO_ROOT}/lib/log.sh"
# shellcheck source=git_common_dir.sh
source "${REPO_ROOT}/lib/git_common_dir.sh"
HELP=0
for ARG in "$@"; do
    case "${ARG}" in
        --help|-h) HELP=1 ;;
        *) printf "verify-all.sh: unknown option '%s' (see --help)\n" "${ARG}" >&2; exit 2 ;;
    esac
done
if [[ "${HELP}" == 1 ]]; then
    printf 'Usage: just test verify-all [--help]\n'
    printf 'Run "just test accept-all" in a temporary acceptance image as the CI verify-all job does\n'
    printf '(built on demand). Works from a plain\n'
    printf 'clone and from a linked worktree (common Git directory mounted read-only).\n'
    exit 0
fi
GIT_MOUNT=()
if ! GIT_SPEC="$(git_common_dir_mount "${REPO_ROOT}")"; then
    log_error "verify-all.sh: cannot resolve the common Git directory of ${REPO_ROOT}"
    exit 1
fi
if [[ -n "${GIT_SPEC}" ]]; then
    GIT_MOUNT=(-v "${GIT_SPEC}")
fi
cd "$REPO_ROOT"
# shellcheck source=docker_run.sh
source "${REPO_ROOT}/lib/docker_run.sh"
# shellcheck source=docker_verify.sh
source "${REPO_ROOT}/lib/docker_verify.sh"
docker_verify_prepare
if [[ ${SYSTEM_REAL_IMAGE_PREBUILT:-} != 1 && ${SYSTEM_REAL_IMAGE:-worktool-system-real:local} == worktool-system-real:local ]]; then
    SYSTEM_REAL_IMAGE="worktool-system-real:$WT_TAG"
    WT_IMAGES+=("$SYSTEM_REAL_IMAGE")
    docker_client build --builder "$WT_BUILDER" --load --build-arg "APT_MIRROR=${WORKTOOL_APT_MIRROR:-}" \
        -t "$SYSTEM_REAL_IMAGE" -f dockerfile/Dockerfile.system-real .
fi
SOCKET=${DOCKER_HOST:-unix:///var/run/docker.sock}
# Socket-launched runners outlive the acceptance container if it is killed.
cleanup_verify_all() {
    trap '' INT TERM HUP
    local ids id
    if ids=$(docker 9>&- ps -q --filter "label=worktool.parent=$WT_TAG"); then
        while read -r id; do
            [[ -n "$id" ]] || continue
            docker 9>&- container stop -t 5 "$id" >&2 || log_warn "cannot stop child $id"
        done <<<"$ids"
    else
        log_warn "cannot list verification children for $WT_TAG"
    fi
    rm -rf -- "$VERIFY_CONTEXT"
    docker_run_cleanup
}
trap cleanup_verify_all EXIT
docker_client run --rm -e "WORKTOOL_VERIFY_PARENT=$WT_TAG" -e TEST_IMAGE_PREBUILT=1 -e "TEST_IMAGE=$TEST_IMAGE" \
    -e GHOSTTY_IMAGE_PREBUILT=1 -e "GHOSTTY_IMAGE=$GHOSTTY_IMAGE" \
    -e SYSTEM_REAL_IMAGE_PREBUILT=1 -e "SYSTEM_REAL_IMAGE=${SYSTEM_REAL_IMAGE:-worktool-system-real:local}" \
    -e GH_TOKEN -e CI \
    -e WORKTOOL_VERIFY_GATE_RUN -e WORKTOOL_VERIFY_GATE_SHA -e WORKTOOL_VERIFY_GATE_REPO \
    -v "${SOCKET#unix://}:/var/run/docker.sock" \
    -v "${REPO_ROOT}:${REPO_ROOT}" "${GIT_MOUNT[@]}" -w "${REPO_ROOT}" \
    "$VERIFY_IMAGE" -c 'just test accept-all'
