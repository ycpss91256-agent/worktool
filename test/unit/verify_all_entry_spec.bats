#!/usr/bin/env bats
# test/unit/verify_all_entry_spec.bats - script/test/verify-all.sh (#1097)
#
# WHAT THIS PROVES
#   `just test verify-all` runs the CI verify-all container from a plain
#   clone and from a linked worktree alike: a linked worktree's common Git
#   directory is mounted read-only at the same path, a plain clone gets no
#   extra mount.
#
# HOW
#   A per-case Git fixture carries the REAL script/ and lib/ trees. A fake
#   `docker` first on PATH writes each argument on its own line, so the
#   assertions read the exact docker command line. No container starts.

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    FIXTURE_ROOT="${BATS_TEST_TMPDIR}/plain repo"
    mkdir -p "${FIXTURE_ROOT}"
    cp -R "${REPO_ROOT}/script" "${REPO_ROOT}/lib" "${REPO_ROOT}/dockerfile" "${FIXTURE_ROOT}/"
    git -C "${FIXTURE_ROOT}" init -q
    git -C "${FIXTURE_ROOT}" add .
    git -C "${FIXTURE_ROOT}" -c user.name=Fixture \
        -c user.email=1+fixture@users.noreply.github.com commit -qm fixture
    local bin="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${bin}"
    cat >"${bin}/docker" <<'EOF'
#!/usr/bin/env bash
[[ "$*" == *accept-all* ]] || exit 0
printf '%s\n' "$@" >"${FAKE_DOCKER_ARGS}"
EOF
    chmod +x "${bin}/docker"
    export PATH="${bin}:${PATH}"
    export FAKE_DOCKER_ARGS="${BATS_TEST_TMPDIR}/docker.args"
}

@test "verify-all mounts a linked worktree's common Git directory read-only, a plain clone gets none" {
    local linked="${BATS_TEST_TMPDIR}/linked repo"
    git -C "${FIXTURE_ROOT}" worktree add -q -b linked "${linked}"
    run "${linked}/script/test/verify-all.sh"
    assert_success
    run cat "${FAKE_DOCKER_ARGS}"
    assert_line "${linked}:${linked}"
    assert_line "${FIXTURE_ROOT}/.git:${FIXTURE_ROOT}/.git:ro"
    assert_line --regexp "^worktool-verify:run-"
    assert_line "TEST_IMAGE_PREBUILT=1"
    assert_line "SYSTEM_REAL_IMAGE_PREBUILT=1"
    assert_line "GHOSTTY_IMAGE_PREBUILT=1"
    assert_line --regexp "^GHOSTTY_IMAGE=worktool-ghostty:run-"
    assert_line --regexp "^SYSTEM_REAL_IMAGE=worktool-system-real:run-"
    assert_line 'just test accept-all'
    assert_line '/var/run/docker.sock:/var/run/docker.sock'
    local name
    for name in GH_TOKEN CI WORKTOOL_VERIFY_GATE_RUN \
        WORKTOOL_VERIFY_GATE_SHA WORKTOOL_VERIFY_GATE_REPO; do
        assert_line "${name}"
    done
    run "${FIXTURE_ROOT}/script/test/verify-all.sh"
    assert_success
    run cat "${FAKE_DOCKER_ARGS}"
    assert_line "${FIXTURE_ROOT}:${FIXTURE_ROOT}"
    refute_output --partial ':ro'
}

@test "verify-all fails with a reason and starts no container when the common Git directory cannot be resolved" {
    local linked="${BATS_TEST_TMPDIR}/linked repo"
    git -C "${FIXTURE_ROOT}" worktree add -q -b linked "${linked}"
    printf 'gitdir: %s\n' "${BATS_TEST_TMPDIR}/missing gitdir" >"${linked}/.git"
    run "${linked}/script/test/verify-all.sh"
    assert_failure 1
    assert_output --partial 'verify-all.sh: cannot resolve the common Git directory of'
    assert [ ! -e "${FAKE_DOCKER_ARGS}" ]
}

@test "just test verify-all parses all options before help and rejects unknown options" {
    run just -f "${REPO_ROOT}/justfile" test verify-all --help --invalid
    assert_failure 2
    assert_output --partial "verify-all.sh: unknown option '--invalid' (see --help)"
    run just -f "${REPO_ROOT}/justfile" test verify-all --help
    assert_success
    assert_output --partial 'Usage: just test verify-all'
    assert [ ! -e "${FAKE_DOCKER_ARGS}" ]
}
