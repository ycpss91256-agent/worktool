#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
HELP=0
for ARG in "$@"; do
    case "${ARG}" in
        --help|-h) HELP=1 ;;
        *) printf "verify-env.sh: unknown option '%s' (see --help)\n" "${ARG}" >&2; exit 2 ;;
    esac
done
if [[ "${HELP}" == 1 ]]; then
    printf 'Usage: just test verify-env [--help]\nBuild and test the real acceptance environment against a uid-1001 checkout.\n'
    exit 0
fi
cd "${REPO_ROOT}"
# shellcheck source-path=SCRIPTDIR/../../lib
# shellcheck source=log.sh
source "${REPO_ROOT}/lib/log.sh"
# shellcheck source-path=SCRIPTDIR/../../lib
# shellcheck source=docker_run.sh
source "${REPO_ROOT}/lib/docker_run.sh"
# shellcheck source-path=SCRIPTDIR/../../lib
# shellcheck source=docker_verify.sh
source "${REPO_ROOT}/lib/docker_verify.sh"
docker_verify_prepare
mkdir -p .agents/state
FIXTURE="$(mktemp -d "${REPO_ROOT}/.agents/state/verify-env.XXXXXX")"
cleanup() {
    trap '' INT TERM HUP
    docker 9>&- run --rm -v "${FIXTURE}:/checkout" "$VERIFY_IMAGE" -c \
        'find /checkout -mindepth 1 -delete' || log_warn 'cannot clear verify checkout'
    rmdir "${FIXTURE}" || log_warn "cannot remove $FIXTURE"
    rm -rf -- "$VERIFY_CONTEXT"
    docker_run_cleanup
}
trap cleanup EXIT
# A standalone Git checkout models actions/checkout without depending on
# linked-worktree metadata outside the bind mount. Match the runner's uid.
docker_client run --rm -v "${FIXTURE}:/checkout" "$VERIFY_IMAGE" -c \
    'chown 0:0 /checkout && git init -q /checkout && printf "tracked\n" > /checkout/tracked &&
     git -C /checkout add tracked && chown -R 1001:1001 /checkout'
docker_client run --rm -v "${FIXTURE}:/checkout" -v "${REPO_ROOT}:/source:ro" \
    -w /checkout "$VERIFY_IMAGE" -c 'bats /source/test/verify-env/checkout.bats'
