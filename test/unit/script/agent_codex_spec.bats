#!/usr/bin/env bats
# just dev agent codex runs Codex inside a docker container (#1163): host needs only
# docker, git and just. docker is a PATH stub that records every call.
load "${BATS_TEST_DIRNAME}/../../helper/common"

DOCKERFILE="${REPO_ROOT}/dockerfile/Dockerfile.agent"

# A real unix socket file (codex.sh checks -S): node binds it, then is killed
# so the socket inode stays behind without a listener.
_mk_sock() {
    bash -c 'node -e "require(\"net\").createServer().listen(process.argv[1], () => process.kill(process.pid, \"SIGKILL\"))" "$1"' _ "$1" 2>/dev/null || true
    [ -S "$1" ]
}

setup() {
    BIN="${BATS_TEST_TMPDIR}/bin"
    LOG="${BATS_TEST_TMPDIR}/docker.log"
    mkdir -p "${BIN}"
    cat >"${BIN}/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "CALL $1" >>"${DOCKER_LOG}"
printf '%s\n' "$@" >>"${DOCKER_LOG}"
[[ "$1" == info ]] && printf '%s\n' "${DOCKER_INFO_OUT:-[name=seccomp,profile=builtin]}"
exit 0
STUB
    chmod +x "${BIN}/docker"
    # gh is only asked for the codex account token (#1164): `gh auth token --user X`
    cat >"${BIN}/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_LOG}"
[[ -n "${GH_STUB_FAIL:-}" ]] && { echo 'no account' >&2; exit 1; }
printf '%s\n' "${GH_STUB_TOKEN-codex-acct-sentinel}"
STUB
    chmod +x "${BIN}/gh"
    export GH_LOG="${BATS_TEST_TMPDIR}/gh.log"
    export DOCKER_LOG="${LOG}"
    # the launcher requires the docker socket to exist and be a socket (#1170)
    _mk_sock "${BATS_TEST_TMPDIR}/default.sock"
    export DOCKER_HOST="unix://${BATS_TEST_TMPDIR}/default.sock"
}

_run_agent() {
    run env "$@" PATH="${BIN}:${PATH}" \
        just -f "${REPO_ROOT}/justfile" dev agent codex -- exec hello
}

@test "just dev agent codex builds the agent image from dockerfile/Dockerfile.agent" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx 'CALL build' "${LOG}"
    assert_success
    run grep -Fx "${REPO_ROOT}/dockerfile/Dockerfile.agent" "${LOG}"
    assert_success
}

@test "just dev agent codex needs no codex binary on the host and runs it in docker run" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx 'CALL run' "${LOG}"
    assert_success
    # codex and its arguments come last, after the image name
    run tail -n 8 "${LOG}"
    assert_output $'codex\n--no-daemon\n-s\ndanger-full-access\n-a\non-request\nexec\nhello'
}

@test "codex runs with --no-daemon, the container as sandbox and on-request approval (#1176)" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    # the launcher's defaults come before the caller arguments
    run grep -Fx -e '--no-daemon' -e 'danger-full-access' -e 'on-request' "${LOG}"
    assert_success
    assert_line --index 0 -- '--no-daemon'
    run grep -Fx -e 'workspace-write' -e 'read-only' -e 'untrusted' -e 'never' "${LOG}"
    assert_failure
}

@test "the container mounts the repo root at the same path and runs as the caller uid:gid" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx "${REPO_ROOT}:${REPO_ROOT}" "${LOG}"
    assert_success
    run grep -Fx "$(id -u):$(id -g)" "${LOG}"
    assert_success
    run grep -Fx -- '--user' "${LOG}"
    assert_success
}

@test "a rootless docker engine runs the container as 0:0 so files map to the caller on the host" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" DOCKER_INFO_OUT='[name=seccomp,profile=builtin name=rootless name=cgroupns]'
    assert_success
    run grep -Fx '0:0' "${LOG}"
    assert_success
    run grep -Fx 'CALL info' "${LOG}"
    assert_success
}

@test "a rootful docker engine runs the container as the caller uid:gid" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx "$(id -u):$(id -g)" "${LOG}"
    assert_success
}

@test "the container mounts CODEX_HOME at the same path and passes it through" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx "${BATS_TEST_TMPDIR}/ch:${BATS_TEST_TMPDIR}/ch" "${LOG}"
    assert_success
    run grep -Fx "CODEX_HOME=${BATS_TEST_TMPDIR}/ch" "${LOG}"
    assert_success
}

@test "CODEX_HOME defaults to ~/.codex" {
    _run_agent -u CODEX_HOME HOME="${BATS_TEST_TMPDIR}/home"
    assert_success
    run grep -Fx "${BATS_TEST_TMPDIR}/home/.codex:${BATS_TEST_TMPDIR}/home/.codex" "${LOG}"
    assert_success
}

@test "the host docker socket from DOCKER_HOST is mounted and exported (docker-outside-of-docker)" {
    local _sock="${BATS_TEST_TMPDIR}/rootless.sock"
    _mk_sock "${_sock}"
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" DOCKER_HOST="unix://${_sock}" \
        DOCKER_INFO_OUT='[name=rootless]'
    assert_success
    run grep -Fx "${_sock}:${_sock}" "${LOG}"
    assert_success
    run grep -Fx "DOCKER_HOST=unix://${_sock}" "${LOG}"
    assert_success
}

@test "without DOCKER_HOST the default /var/run/docker.sock is mounted" {
    _run_agent -u DOCKER_HOST CODEX_HOME="${BATS_TEST_TMPDIR}/ch" DOCKER_INFO_OUT='[name=rootless]'
    # the default path is only mounted when it is a socket on this machine;
    # otherwise the launcher names that exact path in its error (#1170)
    if [[ -S /var/run/docker.sock ]]; then
        assert_success
        run grep -Fx '/var/run/docker.sock:/var/run/docker.sock' "${LOG}"
        assert_success
    else
        assert_failure 1
        assert_output --partial '/var/run/docker.sock'
    fi
}

@test "GitHub credentials of the caller never reach the container" {
    # the codex account token itself is injected, but never as an env var or argument (#1164)
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" GH_TOKEN=sentinel GITHUB_TOKEN=sentinel \
        GH_ENTERPRISE_TOKEN=sentinel GITHUB_ENTERPRISE_TOKEN=sentinel
    assert_success
    run grep -E 'sentinel|codex-acct-sentinel|GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN' "${LOG}"
    assert_failure
    run grep -E '^GH_CONFIG_DIR=' "${LOG}"
    assert_success
}

@test "a scratch HOME under .agents/state is used and removed on exit" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -E "^HOME=${REPO_ROOT}/.agents/state/codex-no-gh\." "${LOG}"
    assert_success
    local _home="${output#HOME=}"
    [ ! -e "${_home}" ]
}

@test "the docker exit status of codex is propagated" {
    cat >"${BIN}/docker" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == run ]] && exit 7
exit 0
STUB
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_failure 7
}

@test "a failed image build stops before docker run" {
    cat >"${BIN}/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "CALL $1" >>"${DOCKER_LOG}"
[[ "$1" == build ]] && exit 1
exit 0
STUB
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_failure
    run grep -Fx 'CALL run' "${LOG}"
    assert_failure
}

@test "missing docker on the host stops with a clear message" {
    mkdir -p "${BATS_TEST_TMPDIR}/empty"
    run env PATH="${BATS_TEST_TMPDIR}/empty" "$(command -v bash)" "${REPO_ROOT}/script/agent/codex.sh" -- exec x
    assert_failure
    assert_output --partial 'docker not found'
}

@test "codex.sh --help documents the container launch" {
    run just -f "${REPO_ROOT}/justfile" dev agent codex --help
    assert_success
    assert_output --partial 'docker'
}

@test "codex.sh --help documents the defaults and the docker socket risk (#1176)" {
    run "${REPO_ROOT}/script/agent/codex.sh" --help
    assert_success
    assert_output --partial '--no-daemon'
    assert_output --partial 'danger-full-access'
    assert_output --partial 'on-request'
}

@test "Dockerfile.agent carries the hook tools, docker CLI and a pinned codex" {
    [ -f "${DOCKERFILE}" ]
    run grep -E '\bjq\b' "${DOCKERFILE}";    assert_success
    run grep -E '\bbash\b' "${DOCKERFILE}";   assert_success
    run grep -E '\bgit\b' "${DOCKERFILE}";    assert_success
    run grep -E '\bjust\b' "${DOCKERFILE}";   assert_success
    run grep -Ei 'docker(-cli|\.io|-ce-cli)' "${DOCKERFILE}"; assert_success
    run grep -E '^ARG CODEX_VERSION=[0-9]+\.[0-9]+\.[0-9]+' "${DOCKERFILE}"
    assert_success
    run grep -Ei '@openai/codex@\$\{CODEX_VERSION\}' "${DOCKERFILE}"
    assert_success
    run grep -Ei ':latest|@latest' "${DOCKERFILE}"
    assert_failure
}

@test "doc/structure.md and doc/contract.md describe the container launch" {
    run grep -F 'Dockerfile.agent' "${REPO_ROOT}/doc/structure.md"
    assert_success
    run grep -F 'docker 容器' "${REPO_ROOT}/doc/structure.md"
    assert_success
    run grep -F 'Dockerfile.agent' "${REPO_ROOT}/doc/contract.md"
    assert_success
}

# A copy of codex.sh inside a throwaway repo, so its own root decides the mounts.
_fake_repo() {
    FAKE="${BATS_TEST_TMPDIR}/fake"
    mkdir -p "${FAKE}/script/agent" "${FAKE}/dockerfile"
    cp "${REPO_ROOT}/script/agent/codex.sh" "${FAKE}/script/agent/codex.sh"
    cp -R "${REPO_ROOT}/lib" "${FAKE}/lib"
    : >"${FAKE}/dockerfile/Dockerfile.agent"
}

_run_fake() {
    run env CODEX_HOME="${BATS_TEST_TMPDIR}/ch" PATH="${BIN}:${PATH}" \
        bash "${FAKE}/script/agent/codex.sh" -- exec hello
}

@test "a linked worktree also mounts the main clone git dir at the same path" {
    _fake_repo
    local _main="${BATS_TEST_TMPDIR}/main" _git=(git -c user.name=t -c user.email=t@example.com)
    mkdir -p "${_main}"
    git -C "${_main}" init -q
    "${_git[@]}" -C "${_main}" commit -q --allow-empty -m init
    rm -rf "${FAKE}"
    git -C "${_main}" worktree add -q "${BATS_TEST_TMPDIR}/fake" -b wt
    _fake_repo
    _run_fake
    assert_success
    run grep -Fx "${_main}/.git:${_main}/.git" "${LOG}"
    assert_success
}

@test "a git failure resolving the git dir stops with a clear error instead of skipping the mount" {
    _fake_repo
    printf 'gitdir: /nonexistent/nowhere\n' >"${FAKE}/.git"
    _run_fake
    assert_failure 1
    assert_output --partial 'codex.sh:'
    run grep -Fx 'CALL run' "${LOG}"
    assert_failure
}

@test "a rootful engine adds the docker socket group so the container can use the socket" {
    local _sock="${BATS_TEST_TMPDIR}/docker.sock"
    _mk_sock "${_sock}"
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" DOCKER_HOST="unix://${_sock}"
    assert_success
    run grep -A1 -Fx -- '--group-add' "${LOG}"
    assert_success
    assert_output --partial "$(stat -c %g "${_sock}")"
}

@test "a rootless engine does not add a socket group" {
    local _sock="${BATS_TEST_TMPDIR}/docker.sock"
    _mk_sock "${_sock}"
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" DOCKER_HOST="unix://${_sock}" \
        DOCKER_INFO_OUT='[name=seccomp,profile=builtin name=rootless]'
    assert_success
    run grep -Fx -- '--group-add' "${LOG}"
    assert_failure
}

@test "a rootful engine with an unreadable socket path stops with a clear error" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" DOCKER_HOST="unix://${BATS_TEST_TMPDIR}/missing.sock"
    assert_failure 1
    assert_output --partial 'docker socket'
    run grep -Fx 'CALL run' "${LOG}"
    assert_failure
}

@test "a rootless engine with a missing socket stops with exit 1 and creates nothing at that path" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" DOCKER_HOST="unix://${BATS_TEST_TMPDIR}/absent.sock" \
        DOCKER_INFO_OUT='[name=seccomp,profile=builtin name=rootless]'
    assert_failure 1
    assert_output --partial 'docker socket'
    [ ! -e "${BATS_TEST_TMPDIR}/absent.sock" ]
    run grep -Fx 'CALL run' "${LOG}"
    assert_failure
}

@test "a docker socket path that is a regular file or a directory stops with exit 1 before docker run" {
    : >"${BATS_TEST_TMPDIR}/plain.sock"
    mkdir "${BATS_TEST_TMPDIR}/dir.sock"
    local _p
    for _p in plain.sock dir.sock; do
        : >"${LOG}"
        _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" DOCKER_HOST="unix://${BATS_TEST_TMPDIR}/${_p}" \
            DOCKER_INFO_OUT='[name=rootless]'
        assert_failure 1
        assert_output --partial 'not a socket'
        run grep -Fx 'CALL run' "${LOG}"
        assert_failure
    done
}

@test "a failing docker info stops with exit 1 and a clear message before docker run" {
    cat >"${BIN}/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "CALL $1" >>"${DOCKER_LOG}"
[[ "$1" == info ]] && { echo 'daemon down' >&2; exit 1; }
exit 0
STUB
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_failure 1
    assert_output --partial 'docker info failed'
    run grep -Fx 'CALL run' "${LOG}"
    assert_failure
}

@test "rootless detection survives a long docker info output (no SIGPIPE misread as rootful)" {
    cat >"${BIN}/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "CALL $1" >>"${DOCKER_LOG}"
printf '%s\n' "$@" >>"${DOCKER_LOG}"
if [[ "$1" == info ]]; then
    printf '%s\n' '[name=seccomp name=rootless]'
    head -c 2000000 /dev/zero | tr '\0' 'x'
    printf '\n'
fi
exit 0
STUB
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx '0:0' "${LOG}"
    assert_success
    run grep -Fx -- '--group-add' "${LOG}"
    assert_failure
}

@test "doc/contract.md documents the socket group and host-equivalent docker access" {
    run grep -F -- '--group-add' "${REPO_ROOT}/doc/contract.md"
    assert_success
    run grep -F '等同 host 的 docker 權限' "${REPO_ROOT}/doc/contract.md"
    assert_success
}

@test "Dockerfile.agent installs just 1.59.0 from the upstream release with a sha256 per arch" {
    run grep -F 'github.com/casey/just/releases/download/' "${DOCKERFILE}"
    assert_success
    run grep -E '^ARG JUST_VERSION=1\.59\.0$' "${DOCKERFILE}"
    assert_success
    run grep -F 'unknown-linux-musl' "${DOCKERFILE}"
    assert_success
    run grep -F TARGETARCH "${DOCKERFILE}"
    assert_success
    run grep -F '409044617b6f06517c1035e55ca38c8c856ff8b650e41bc2aa1ef82d5903a23e' "${DOCKERFILE}"
    assert_success
    run grep -F '23871b1702bfd550fb5f901778fd4290ecf2ee034a45a889fbe96d89b188086d' "${DOCKERFILE}"
    assert_success
    run grep -F 'sha256sum -c' "${DOCKERFILE}"
    assert_success
    run grep -F 'edge' "${DOCKERFILE}"
    assert_failure
}

@test "the image build uses the dockerfile directory as its context, not the repo root" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx "${REPO_ROOT}/dockerfile" "${LOG}"
    assert_success
    run sed -n '/^CALL build/,/^CALL run/p' "${LOG}"
    refute_output --partial "${REPO_ROOT}"$'\n'
}

@test "a failed image build shows the docker build error to the user" {
    cat >"${BIN}/docker" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == build ]]; then
    echo 'BUILD-ERR-SENTINEL' >&2
    exit 1
fi
exit 0
STUB
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_failure
    assert_output --partial 'BUILD-ERR-SENTINEL'
}

@test "the working directory is the repo root when the caller PWD is outside it" {
    run env CODEX_HOME="${BATS_TEST_TMPDIR}/ch" PATH="${BIN}:${PATH}" bash -c \
        "cd '${BATS_TEST_TMPDIR}' && bash '${REPO_ROOT}/script/agent/codex.sh' -- exec x"
    assert_success
    run grep -A1 -Fx -- '-w' "${LOG}"
    assert_output "-w"$'\n'"${REPO_ROOT}"
}

@test "the working directory is the caller PWD when it is under the repo root" {
    run env CODEX_HOME="${BATS_TEST_TMPDIR}/ch" PATH="${BIN}:${PATH}" bash -c \
        "cd '${REPO_ROOT}/script' && bash '${REPO_ROOT}/script/agent/codex.sh' -- exec x"
    assert_success
    run grep -A1 -Fx -- '-w' "${LOG}"
    assert_output "-w"$'\n'"${REPO_ROOT}/script"
}

@test "a repo owned by another uid still resolves the git dir without a global git config" {
    [[ "$(id -u)" -eq 0 ]] || skip "needs root to create a foreign-owned repo"
    _fake_repo
    git init -q "${FAKE}"
    chown -R 12345:12345 "${FAKE}"
    run env -u HOME GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null CODEX_HOME="${BATS_TEST_TMPDIR}/ch" \
        PATH="${BIN}:${PATH}" bash "${FAKE}/script/agent/codex.sh" -- exec hello
    assert_success
    refute_output --partial 'dubious ownership'
}

@test "an early failure after the scratch dir exists neither trips nounset nor leaves the dir behind" {
    _fake_repo
    printf 'gitdir: /nonexistent/nowhere\n' >"${FAKE}/.git"
    _run_fake
    assert_failure 1
    refute_output --partial 'unbound variable'
    run find "${FAKE}/.agents/state" -maxdepth 1 -name 'codex-no-gh.*'
    assert_output ''
}

@test "the codex account token is read on the host with gh auth token --user ycpss91256-agent" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx 'auth token --user ycpss91256-agent' "${GH_LOG}"
    assert_success
}

@test "WORKTOOL_CODEX_GH_USER selects another codex account" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" WORKTOOL_CODEX_GH_USER=other-bot
    assert_success
    run grep -Fx 'auth token --user other-bot' "${GH_LOG}"
    assert_success
    run grep -F ycpss91256-agent "${GH_LOG}"
    assert_failure
}

@test "no token for the codex account stops with exit 1 before docker run" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" GH_STUB_FAIL=1
    assert_failure 1
    assert_output --partial 'ycpss91256-agent'
    assert_output --partial 'gh auth login'
    run grep -Fx 'CALL run' "${LOG}"
    assert_failure
}

@test "an empty token stops with exit 1 before docker run" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" GH_STUB_TOKEN=
    assert_failure 1
    assert_output --partial 'ycpss91256-agent'
    run grep -Fx 'CALL run' "${LOG}"
    assert_failure
}

@test "gh missing on the host stops with exit 1 and a clear message" {
    rm -f "${BIN}/gh"
    # PATH holds only the stub dir, so no real gh can be found; bash by absolute path
    run env CODEX_HOME="${BATS_TEST_TMPDIR}/ch" PATH="${BIN}" \
        "$(command -v bash)" "${REPO_ROOT}/script/agent/codex.sh" -- exec hello
    assert_failure 1
    assert_output --partial 'gh not found on host'
    run grep -Fx 'CALL run' "${LOG}"
    assert_failure
}

@test "the token reaches gh in the container through a 0600 hosts.yml, not an env var named TOKEN" {
    cat >"${BIN}/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "CALL $1" >>"${DOCKER_LOG}"
printf '%s\n' "$@" >>"${DOCKER_LOG}"
if [[ "$1" == run ]]; then
    for a in "$@"; do
        [[ "$a" == GH_CONFIG_DIR=* ]] || continue
        cp "${a#GH_CONFIG_DIR=}/hosts.yml" "${CAPTURED}"
        stat -c %a "${a#GH_CONFIG_DIR=}/hosts.yml" >"${CAPTURED}.mode"
    done
fi
[[ "$1" == info ]] && printf '%s\n' '[name=seccomp]'
exit 0
STUB
    export CAPTURED="${BATS_TEST_TMPDIR}/hosts.captured"
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch" CAPTURED="${CAPTURED}"
    assert_success
    run grep -F 'oauth_token: codex-acct-sentinel' "${CAPTURED}"
    assert_success
    run grep -F 'user: ycpss91256-agent' "${CAPTURED}"
    assert_success
    run cat "${CAPTURED}.mode"
    assert_output 600
    run grep -Ei '^[A-Z_]*TOKEN[A-Z_]*=' "${LOG}"
    assert_failure
}

@test "git inside the container authenticates through gh auth git-credential" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -Fx 'GIT_CONFIG_KEY_0=credential.https://github.com.helper' "${LOG}"
    assert_success
    run grep -F 'GIT_CONFIG_VALUE_0=!gh auth git-credential' "${LOG}"
    assert_success
    run grep -Fx 'GIT_CONFIG_COUNT=1' "${LOG}"
    assert_success
}

@test "Dockerfile.agent installs the GitHub CLI" {
    run grep -E '\bgithub-cli\b' "${DOCKERFILE}"
    assert_success
}

@test "docs describe the codex account, the missing-token failure and the fork push" {
    run grep -F 'WORKTOOL_CODEX_GH_USER' "${REPO_ROOT}/doc/contract.md"
    assert_success
    run grep -F 'ycpss91256-agent' "${REPO_ROOT}/doc/contract.md"
    assert_success
    run grep -F 'exit 1' "${REPO_ROOT}/doc/contract.md"
    assert_success
    run grep -F 'hosts.yml' "${REPO_ROOT}/doc/contract.md"
    assert_success
    run grep -F 'https://github.com/ycpss91256-agent/worktool.git' "${REPO_ROOT}/doc/structure.md"
    assert_success
}

@test "AGENTS.md says each agent uses its own account instead of the maintainer token" {
    run grep -F '維護者的 token 發留言' "${REPO_ROOT}/AGENTS.md"
    assert_failure
    run grep -F '各用自己的 GitHub 帳號' "${REPO_ROOT}/AGENTS.md"
    assert_success
}

@test "Dockerfile.agent installs a pinned docker buildx plugin with a sha256 per arch (#1175)" {
    run grep -E '^ARG BUILDX_VERSION=[0-9]+\.[0-9]+\.[0-9]+$' "${DOCKERFILE}"
    assert_success
    run grep -F 'github.com/docker/buildx/releases/download/' "${DOCKERFILE}"
    assert_success
    run grep -F '/usr/libexec/docker/cli-plugins/docker-buildx' "${DOCKERFILE}"
    assert_success
    run grep -F 'e25d5cd675092bb5d1d03632fdc46cdf3fede7b514dc5f023a105e00d3ce5ad4' "${DOCKERFILE}"
    assert_success
    run grep -F '3b83b3731916ba433feccaaa689fe5bcdc81c641d92c8e6c2ea865dfa141c97a' "${DOCKERFILE}"
    assert_success
    run grep -F 'docker buildx version' "${DOCKERFILE}"
    assert_success
}

@test "agent builds with the shared input label and releases its builder before launching Codex" {
    _run_agent CODEX_HOME="${BATS_TEST_TMPDIR}/ch"
    assert_success
    run grep -E '^worktool.input=|^rm$|^CALL run$' "$LOG"
    assert_line --index 0 --regexp '^worktool\.input=[a-f0-9]{64}$'
    assert_line --index 1 rm
    assert_line --index 2 'CALL run'
}
