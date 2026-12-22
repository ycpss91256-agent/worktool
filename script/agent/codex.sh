#!/usr/bin/env bash
# Launch Codex inside a docker container (issues #242, #1163, #1164). The
# caller's gh config and tokens never reach it; only the token of Codex's own
# pull-only account (WORKTOOL_CODEX_GH_USER, default ycpss91256-agent) is
# injected, as a 0600 hosts.yml in a scratch GH_CONFIG_DIR. The host needs
# docker, git, just and gh (gh only to read that token): the container
# (dockerfile/Dockerfile.agent) carries bash, jq, git, gh, just, the docker
# CLI and a pinned Codex.
set -euo pipefail

# global: the EXIT trap runs after main returns
_scratch=""

main() {
    local _help=0 _info _ghuser _token _root _rc=0 _image _codex_home _sock _docker_host _common _user _gid _workdir
    local -a _args=() _mounts=() _tty=() _group=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help) _help=1; shift ;;
            --) shift; _args=("$@"); break ;;
            *) printf "codex.sh: unknown option '%s' (see --help)\n" "$1" >&2; return 2 ;;
        esac
    done
    if [[ "${_help}" -eq 1 ]]; then
        printf 'Usage: just dev agent codex [--help] -- <codex arguments...>\n'
        printf 'Run Codex in a docker container (dockerfile/Dockerfile.agent). The\n'
        printf 'caller gh config and tokens are never forwarded; only the token of the\n'
        printf 'account WORKTOOL_CODEX_GH_USER (default ycpss91256-agent, from gh auth\n'
        printf 'token --user) is injected, or exit 1 when it is missing.\n'
        printf 'The worktree is mounted at the same path, the caller uid:gid is used, the host docker socket and\n'
        printf 'CODEX_HOME are mounted. The host needs docker, git, just and gh.\n'
        printf 'codex always starts with --no-daemon (no pid-managed app-server in the\n'
        printf 'container), -s danger-full-access (bwrap cannot run in the container, so\n'
        printf 'the container is the sandbox) and -a on-request (the supervisor still\n'
        printf 'approves commands). The mounted docker socket equals host docker rights.\n'
        return 0
    fi
    command -v docker >/dev/null 2>&1 \
        || { printf 'codex.sh: docker not found on host - required (codex runs in a container)\n' >&2; return 1; }
    _ghuser="${WORKTOOL_CODEX_GH_USER:-ycpss91256-agent}"
    command -v gh >/dev/null 2>&1 \
        || { printf 'codex.sh: gh not found on host - needed to read the token of %s\n' "${_ghuser}" >&2; return 1; }
    if ! _token="$(gh auth token --user "${_ghuser}" 2>/dev/null)" || [[ -z "${_token}" ]]; then
        printf 'codex.sh: no gh token for account %s; run: gh auth login (as that account)\n' "${_ghuser}" >&2
        return 1
    fi
    _root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
    _image="${WORKTOOL_AGENT_IMAGE:-worktool-agent:local}"
    _codex_home="${CODEX_HOME:-${HOME}/.codex}"
    mkdir -p "${_codex_home}"
    _docker_host="${DOCKER_HOST:-unix:///var/run/docker.sock}"
    case "${_docker_host}" in
        unix://*) _sock="${_docker_host#unix://}" ;;
        *) printf 'codex.sh: DOCKER_HOST must be a unix:// socket, got %s\n' "${_docker_host}" >&2; return 1 ;;
    esac
    # Never let docker create the mount source: a missing path would become a
    # directory on the host (#1170).
    if [[ ! -e "${_sock}" ]]; then
        printf 'codex.sh: docker socket %s does not exist (set DOCKER_HOST to a running engine socket)\n' "${_sock}" >&2
        return 1
    fi
    if [[ ! -S "${_sock}" ]]; then
        printf 'codex.sh: docker socket path %s is not a socket\n' "${_sock}" >&2
        return 1
    fi
    # shellcheck source-path=SCRIPTDIR/../../lib
    # shellcheck source=log.sh
    source "${_root}/lib/log.sh"
    # shellcheck source-path=SCRIPTDIR/../../lib
    # shellcheck source=docker_run.sh
    source "${_root}/lib/docker_run.sh"
    docker_session "$_root"
    if [[ "$_image" == worktool-agent:local ]]; then
        docker_shared_image "$_image" "${_root}/dockerfile/Dockerfile.agent" "${_root}/dockerfile" \
        || { printf 'codex.sh: docker build of the agent image failed\n' >&2; return 1; }
        docker_run_cleanup
    fi
    mkdir -p "${_root}/.agents/state"
    _scratch="$(mktemp -d "${_root}/.agents/state/codex-no-gh.XXXXXX")"
    trap 'rm -rf -- "${_scratch:-}"' EXIT
    _mounts=(-v "${_root}:${_root}" -v "${_codex_home}:${_codex_home}" -v "${_sock}:${_sock}")
    # A linked worktree keeps its git data in the main clone: mount it at the
    # same path too so git inside the container resolves the same repository.
    if ! _common="$(git -c "safe.directory=${_root}" -C "${_root}" rev-parse --path-format=absolute --git-common-dir)"; then
        printf 'codex.sh: cannot resolve the git dir of %s (git rev-parse failed)\n' "${_root}" >&2
        return 1
    fi
    if [[ -d "${_common}" && "${_common}" != "${_root}"/* ]]; then
        _mounts+=(-v "${_common}:${_common}")
    fi
    # codex drops env vars whose name contains TOKEN from its commands, so the
    # token goes into a gh hosts.yml (never argv or env) that gh reads itself.
    mkdir -p "${_scratch}/gh"
    (umask 077 && printf 'github.com:\n    user: %s\n    oauth_token: %s\n    git_protocol: https\n    users:\n        %s:\n            oauth_token: %s\n' \
        "${_ghuser}" "${_token}" "${_ghuser}" "${_token}" >"${_scratch}/gh/hosts.yml")
    [[ -t 0 && -t 1 ]] && _tty=(-t)
    # Rootless engine: the caller maps to container root, so 0:0 is what makes
    # created files belong to the caller on the host. Rootful: use uid:gid.
    _user="$(id -u):$(id -g)"
    # Capture first: piping into grep -q under pipefail lets docker take a
    # SIGPIPE and the engine would be misread as rootful (#1170).
    if ! _info="$(docker info --format '{{.SecurityOptions}}' 2>&1)"; then
        printf 'codex.sh: docker info failed (is the engine running?): %s\n' "${_info}" >&2
        return 1
    fi
    if [[ "${_info}" == *name=rootless* ]]; then
        _user="0:0"
    else
        # Rootful: the socket is group-owned (e.g. docker); the caller uid:gid
        # needs that group inside the container to reach the daemon.
        if ! _gid="$(stat -c %g -- "${_sock}")"; then
            printf 'codex.sh: cannot stat the docker socket %s\n' "${_sock}" >&2
            return 1
        fi
        _group=(--group-add "${_gid}")
    fi
    # -w must be a mounted path: the caller PWD only when it is under the root.
    _workdir="${_root}"
    if [[ "${PWD}" == "${_root}" || "${PWD}" == "${_root}"/* ]]; then
        _workdir="${PWD}"
    fi
    docker_client run --rm -i "${_tty[@]}" \
        --user "${_user}" "${_group[@]}" \
        "${_mounts[@]}" -w "${_workdir}" \
        -e "HOME=${_scratch}" -e "CODEX_HOME=${_codex_home}" -e "DOCKER_HOST=unix://${_sock}" \
        -e "GH_CONFIG_DIR=${_scratch}/gh" -e "XDG_CONFIG_HOME=${_scratch}/config" \
        -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=credential.https://github.com.helper \
        -e 'GIT_CONFIG_VALUE_0=!gh auth git-credential' \
        "${_image}" codex --no-daemon -s danger-full-access -a on-request "${_args[@]}" || _rc=$?
    rm -rf -- "${_scratch}"
    trap - EXIT
    return "${_rc}"
}

main "$@"
