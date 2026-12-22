#!/usr/bin/env bats
# test/unit/test_changed_spec.bats - changed-file test selection (issue #299)

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    TEMP_REPO="${BATS_TEST_TMPDIR}/repo"
    FAKE_BIN="${BATS_TEST_TMPDIR}/bin"
    export FAKE_DOCKER_CALLS="${BATS_TEST_TMPDIR}/docker.calls"
    mkdir -p "${TEMP_REPO}/script/test" "${TEMP_REPO}/test/unit" "${FAKE_BIN}"
    cp "${REPO_ROOT}/script/test/test.sh" "${TEMP_REPO}/script/test/test.sh"
    mkdir -p "${TEMP_REPO}/lib"
    cp "${REPO_ROOT}/lib/docker_run.sh" "${REPO_ROOT}/lib/log.sh" "${TEMP_REPO}/lib/"
    chmod +x "${TEMP_REPO}/script/test/test.sh"
    cat >"${FAKE_BIN}/docker" <<'EOF'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"${FAKE_DOCKER_CALLS}"
EOF
    chmod +x "${FAKE_BIN}/docker"
    export PATH="${FAKE_BIN}:${PATH}"
    export TEST_IMAGE_PREBUILT=1
    git -C "${TEMP_REPO}" init -q
    git -C "${TEMP_REPO}" config user.name Test
    git -C "${TEMP_REPO}" config user.email test@example.invalid
}

_commit_baseline() {
    git -C "${TEMP_REPO}" add .
    git -C "${TEMP_REPO}" commit -qm baseline
    git -C "${TEMP_REPO}" branch -M main
}

_dispatched() {
    sed -nE \
        -e 's/^docker run .* (--ci-[a-z-]+)( .*)?$/\1\2/p' \
        -e 's/^docker run .*(system-real-entry\.sh)$/\1/p' \
        "${FAKE_DOCKER_CALLS}"
}

_remove_exact_row() {
    local file="$1" row="$2" count rc=0 tmp="${BATS_TEST_TMPDIR}/mapping-row"
    count="$(grep -Fxc -- "${row}" "${file}")" || rc=$?
    [[ "${rc}" -le 1 && "${count}" == 1 ]] || return 1
    ROW="${row}" awk '$0 != ENVIRON["ROW"]' "${file}" >"${tmp}" || return 1
    cat "${tmp}" >"${file}" || return 1
    rc=0
    grep -Fxq -- "${row}" "${file}" || rc=$?
    [[ "${rc}" == 1 ]]
}

@test "mapping mutation removes exactly one literal row and preserves other rows" {
    local file="${BATS_TEST_TMPDIR}/rows" row='.agents/a#@.sh|test/unit/a[1].bats'
    printf '%s\n' before "${row}" after >"${file}"
    _remove_exact_row "${file}" "${row}"
    assert_equal "$(cat "${file}")" "$(printf '%s\n' before after)"
}

@test "mapping mutation refuses missing or duplicate rows without changing the file" {
    local file="${BATS_TEST_TMPDIR}/rows" original
    printf '%s\n' other >"${file}"
    original="$(cat "${file}")"
    run _remove_exact_row "${file}" missing
    assert_failure
    assert_equal "$(cat "${file}")" "${original}"
    printf '%s\n' row row >"${file}"
    original="$(cat "${file}")"
    run _remove_exact_row "${file}" row
    assert_failure
    assert_equal "$(cat "${file}")" "${original}"
}

@test "changed documentation consistently leaves unknown impact verification to CI" {
    run just --justfile "${REPO_ROOT}/script/test/justfile.test" --list
    assert_success
    assert_line --regexp 'changed .*unknown impact.*CI'
    refute_output --partial 'fails open'

    run sed -n '/^| `just test changed /p' "${REPO_ROOT}/doc/structure.md"
    assert_success
    assert_output --regexp '無法判定.*交由 CI'
    refute_output --partial '完整 unit'

    run sed -n '/^6\. /p' "${REPO_ROOT}/doc/adr/0014-local-tests-changed-only.md"
    assert_success
    assert_output --regexp '無法判定.*交由 CI'
    assert_output --partial '#376'
    refute_output --partial 'fail open'
}

@test "test.sh --changed runs a changed spec itself after lint" {
    printf '@test "example" { true; }\n' >"${TEMP_REPO}/test/unit/example_spec.bats"
    _commit_baseline
    git -C "${TEMP_REPO}" update-ref refs/remotes/origin/main HEAD
    printf '\n# changed\n' >>"${TEMP_REPO}/test/unit/example_spec.bats"
    git -C "${TEMP_REPO}" add test/unit/example_spec.bats
    git -C "${TEMP_REPO}" commit -qm changed

    run bash -c 'cd "$1" && ./script/test/test.sh --changed' _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' \
        --ci-lint '--ci-unit test/unit/example_spec.bats')"
}

@test "test.sh --changed defers rootless changes to their dedicated runner and still runs unit specs" {
    local rootless_dir=test/system/rootless
    mkdir -p "${TEMP_REPO}/${rootless_dir}"
    : >"${TEMP_REPO}/${rootless_dir}/example_spec.bats"
    : >"${TEMP_REPO}/test/unit/example_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/${rootless_dir}/example_spec.bats"
    printf '# helper\n' >"${TEMP_REPO}/${rootless_dir}/helper.bash"
    printf '# changed\n' >>"${TEMP_REPO}/test/unit/example_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_output --partial "由 rootless 專用入口／CI 驗證：${rootless_dir}/example_spec.bats"
    assert_output --partial "由 rootless 專用入口／CI 驗證：${rootless_dir}/helper.bash"
    refute_output --partial '由 CI 的 system 驗證'
    assert_equal "$(_dispatched)" "$(printf '%s\n' \
        --ci-lint '--ci-unit test/unit/example_spec.bats')"
}

@test "test.sh --changed runs a changed matrix spec itself after lint" {
    mkdir -p "${TEMP_REPO}/test/matrix"
    printf '@test "matrix" { true; }\n' \
        >"${TEMP_REPO}/test/matrix/example_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/test/matrix/example_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' \
        --ci-lint '--ci-matrix test/matrix/example_spec.bats')"
}

@test "test.sh --changed runs a changed matrix spec during fallback" {
    mkdir -p "${TEMP_REPO}/test/helper" "${TEMP_REPO}/test/matrix"
    printf '# helper\n' >"${TEMP_REPO}/test/helper/common.bash"
    printf '@test "matrix" { true; }\n' \
        >"${TEMP_REPO}/test/matrix/example_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/test/helper/common.bash"
    printf '\n# changed\n' >>"${TEMP_REPO}/test/matrix/example_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' \
        --ci-lint \
        '--ci-matrix test/matrix/example_spec.bats')"
}

@test "test.sh --changed skips a deleted spec" {
    printf '@test "deleted" { true; }\n' >"${TEMP_REPO}/test/unit/deleted_spec.bats"
    _commit_baseline
    git -C "${TEMP_REPO}" rm -q test/unit/deleted_spec.bats

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
}

@test "test.sh --changed leaves a changed integration spec to CI" {
    mkdir -p "${TEMP_REPO}/test/integration"
    printf '@test "integration" { true; }\n' \
        >"${TEMP_REPO}/test/integration/example_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/test/integration/example_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 integration 驗證"
}

@test "test.sh --changed leaves a changed system spec to CI" {
    mkdir -p "${TEMP_REPO}/test/system"
    printf '@test "system" { true; }\n' \
        >"${TEMP_REPO}/test/system/example_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/test/system/example_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 system 驗證"
}

@test "test.sh --changed leaves a changed acceptance spec to CI" {
    mkdir -p "${TEMP_REPO}/test/acceptance"
    printf '@test "acceptance" { true; }\n' \
        >"${TEMP_REPO}/test/acceptance/example_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/test/acceptance/example_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 acceptance 驗證"
}

@test "test.sh --changed leaves the real-engine spec to CI" {
    mkdir -p "${TEMP_REPO}/test/system"
    printf '@test "real engine" { true; }\n' \
        >"${TEMP_REPO}/test/system/real_engine_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/test/system/real_engine_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 system-real 驗證"
}

@test "test.sh --changed leaves Dockerfile.ghostty verification to CI" {
    mkdir -p "${TEMP_REPO}/dockerfile"
    printf 'FROM scratch\n' >"${TEMP_REPO}/dockerfile/Dockerfile.ghostty"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/dockerfile/Dockerfile.ghostty"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 integration 驗證"
}

@test "test.sh --changed leaves Dockerfile.system-real verification to CI" {
    mkdir -p "${TEMP_REPO}/dockerfile"
    printf 'FROM scratch\n' >"${TEMP_REPO}/dockerfile/Dockerfile.system-real"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/dockerfile/Dockerfile.system-real"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 system-real 驗證"
}

@test "test.sh --changed leaves the system-real entry verification to CI" {
    mkdir -p "${TEMP_REPO}/script/test"
    printf '# entry\n' >"${TEMP_REPO}/script/test/system-real-entry.sh"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/script/test/system-real-entry.sh"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 system-real 驗證"
}

@test "test.sh --changed maps a changed library to its spec" {
    mkdir -p "${TEMP_REPO}/lib"
    printf '# log library\n' >"${TEMP_REPO}/lib/log.sh"
    printf '@test "log" { true; }\n' >"${TEMP_REPO}/test/unit/log_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/lib/log.sh"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' \
        --ci-lint '--ci-unit test/unit/log_spec.bats')"
}

@test "changed dispatches direct config and enter consumers once" {
    mkdir -p "${TEMP_REPO}/lib"
    local path spec dispatched
    for path in lib/config.sh lib/enter.sh lib/unrelated.sh; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    for spec in config config_mutation box_herdr_env managed_block setup config_backup enter verify_realbox; do
        printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/${spec}_spec.bats"
    done
    _commit_baseline

    printf '# changed\n' >>"${TEMP_REPO}/lib/config.sh"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    dispatched="$(_dispatched)"
    [[ "${dispatched}" == *test/unit/config_spec.bats* ]]
    [[ "${dispatched}" == *test/unit/config_mutation_spec.bats* ]]
    [[ "${dispatched}" != *test/unit/managed_block_spec.bats* ]]
    [[ "${dispatched}" != *test/unit/verify_realbox_spec.bats* ]]
    git -C "${TEMP_REPO}" checkout -- lib/config.sh

    printf '# changed\n' >>"${TEMP_REPO}/lib/enter.sh"
    printf '# changed\n' >>"${TEMP_REPO}/test/unit/setup_spec.bats"
    : >"${FAKE_DOCKER_CALLS}"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    dispatched="$(_dispatched)"
    for spec in box_herdr_env managed_block setup config_backup enter verify_realbox; do
        [[ "$(tr ' ' '\n' <<<"${dispatched}" | grep -cxF "test/unit/${spec}_spec.bats")" == 1 ]]
    done
    [[ "${dispatched}" != *test/unit/config_spec.bats* ]]
    git -C "${TEMP_REPO}" checkout -- lib/enter.sh test/unit/setup_spec.bats

    printf '# changed\n' >>"${TEMP_REPO}/lib/unrelated.sh"
    : >"${FAKE_DOCKER_CALLS}"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_output --partial "lib/unrelated.sh"
    dispatched="$(_dispatched)"
    [[ "${dispatched}" != *test/unit/config_spec.bats* ]]
    [[ "${dispatched}" != *test/unit/managed_block_spec.bats* ]]
}

@test "test.sh --changed maps backup dependencies to their affected specs" {
    mkdir -p "${TEMP_REPO}/lib" "${TEMP_REPO}/script/verify"
    local path spec expected
    for path in lib/guard.sh lib/config_backup.sh script/verify/config_backup_paths.sh; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    for spec in guard config_backup config_backup_dangling config_backup_security verify_config_backup_cache verify_diagram verify_evidence verify_ui; do
        printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/${spec}_spec.bats"
    done
    _commit_baseline
    for path in lib/guard.sh lib/config_backup.sh script/verify/config_backup_paths.sh; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        expected="$(_dispatched)"
        for spec in config_backup config_backup_dangling verify_config_backup_cache; do
            [[ "${expected}" == *"test/unit/${spec}_spec.bats"* ]]
        done
        if [[ "${path}" == lib/guard.sh ]]; then
            [[ "${expected}" == *test/unit/guard_spec.bats* ]]
            [[ "${expected}" == *test/unit/verify_diagram_spec.bats* ]]
            [[ "${expected}" == *test/unit/verify_evidence_spec.bats* ]]
            [[ "${expected}" == *test/unit/verify_ui_spec.bats* ]]
        fi
        if [[ "${path}" != script/verify/config_backup_paths.sh ]]; then
            [[ "${expected}" == *test/unit/config_backup_security_spec.bats* ]]
        fi
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "test.sh --changed maps UI dependencies to its spec" {
    mkdir -p "${TEMP_REPO}/script/verify" "${TEMP_REPO}/lib"
    local path expected
    for path in script/verify/ui.sh lib/verify_run.sh; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "ui" { true; }\n' >"${TEMP_REPO}/test/unit/verify_ui_spec.bats"
    _commit_baseline
    for path in script/verify/ui.sh lib/verify_run.sh; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        expected="$(_dispatched)"
        [[ "${expected}" == *test/unit/verify_ui_spec.bats* ]]
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "test.sh --changed maps evidence sources to their affected specs" {
    mkdir -p "${TEMP_REPO}/script/verify" "${TEMP_REPO}/doc/evidence/negative"
    local path spec expected
    for path in script/verify/evidence.sh doc/evidence/tdd.sh doc/evidence/tdd.awk doc/evidence/negative/wrong-order.md; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    for spec in verify_evidence evidence_tdd; do
        printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/${spec}_spec.bats"
    done
    _commit_baseline
    for path in script/verify/evidence.sh doc/evidence/tdd.sh doc/evidence/tdd.awk doc/evidence/negative/wrong-order.md; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        expected="$(_dispatched)"
        if [[ "${path}" == script/verify/evidence.sh ]]; then
            [[ "${expected}" == *test/unit/verify_evidence_spec.bats* ]]
        else
            [[ "${expected}" == *test/unit/evidence_tdd_spec.bats* ]]
        fi
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

_stress_spec_dispatch() {
    local path="$1" selected
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    selected="$(_dispatched)"
    [[ "$(tr ' ' '\n' <<<"${selected}" | grep -cxF "${path}")" == 1 ]]
    [[ "$(tr ' ' '\n' <<<"${selected}" | grep -cxF test/unit/verify_stress_spec.bats)" == 1 ]]
}

@test "changed CPU repro specs select themselves and the stress consumer" {
    local path
    for path in verify_run_signal verify_realbox verify_stress; do
        printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/${path}_spec.bats"
    done
    _commit_baseline
    for path in test/unit/verify_run_signal_spec.bats test/unit/verify_realbox_spec.bats; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        _stress_spec_dispatch "${path}"
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "stress consumer dispatch fails its check when either source mapping is removed" {
    local path
    for path in verify_run_signal verify_realbox verify_stress; do
        printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/${path}_spec.bats"
    done
    _commit_baseline
    for path in test/unit/verify_run_signal_spec.bats test/unit/verify_realbox_spec.bats; do
        cp "${REPO_ROOT}/script/test/test.sh" "${TEMP_REPO}/script/test/test.sh"
    mkdir -p "${TEMP_REPO}/lib"
    cp "${REPO_ROOT}/lib/docker_run.sh" "${REPO_ROOT}/lib/log.sh" "${TEMP_REPO}/lib/"
        _remove_exact_row "${TEMP_REPO}/script/test/test.sh" "${path}|test/unit/verify_stress_spec.bats"
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run _stress_spec_dispatch "${path}"
        assert_failure
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "test.sh --changed selects stress harness for interrupt load helper alone" {
    mkdir -p "${TEMP_REPO}/test/helper"
    printf '# helper\n' >"${TEMP_REPO}/test/helper/interrupt_load.bash"
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/verify_stress_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/test/helper/interrupt_load.bash"
    : >"${FAKE_DOCKER_CALLS}"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    [[ "$(_dispatched)" == *test/unit/verify_stress_spec.bats* ]]
}

@test "acceptance tool guard maps each document and helper even without the common guard" {
    local path
    mkdir -p "${TEMP_REPO}/doc" "${TEMP_REPO}/test/helper"
    for path in doc/acceptance.md test/helper/graph.bash test/helper/verify_tools.bash; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/acceptance_tools_spec.bats"
    sed -i 's/ acceptance_tools; do/; do/' "${TEMP_REPO}/script/test/test.sh"
    run grep -F ' acceptance_tools; do' "${TEMP_REPO}/script/test/test.sh"
    assert_failure 1
    _commit_baseline
    for path in doc/acceptance.md test/helper/graph.bash test/helper/verify_tools.bash; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" == *test/unit/acceptance_tools_spec.bats* ]] || fail "missing mapping for ${path}"
        local row="${path}|test/unit/acceptance_tools_spec.bats" runner="${TEMP_REPO}/script/test/test.sh"
        run grep -Fxc "${row}" "${runner}"
        assert_success
        assert_output 1
        awk -v row="${row}" '$0 != row' "${runner}" >"${runner}.tmp"
        mv "${runner}.tmp" "${runner}"
        chmod +x "${runner}"
        run grep -Fx "${row}" "${runner}"
        assert_failure 1
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" != *test/unit/acceptance_tools_spec.bats* ]] || fail "mapping removal did not remove dispatch for ${path}"
        git -C "${TEMP_REPO}" checkout -- "${path}" script/test/test.sh
    done
}

@test "acceptance tool guard is required and selects representative source changes" {
    local path
    run bash -c 'source "$1/script/test/test.sh"; _required_specs unit' _ "${REPO_ROOT}"
    assert_success
    assert_line 'unit/acceptance_tools_spec.bats'
    sed -i '/^[[:space:]]*unit\/acceptance_tools_spec\.bats/d' "${TEMP_REPO}/script/test/test.sh"
    run bash -c 'source "$1/script/test/test.sh"; _required_specs unit' _ "${TEMP_REPO}"
    assert_success
    refute_line 'unit/acceptance_tools_spec.bats'
    cp "${REPO_ROOT}/script/test/test.sh" "${TEMP_REPO}/script/test/test.sh"
    mkdir -p "${TEMP_REPO}/lib"
    cp "${REPO_ROOT}/lib/docker_run.sh" "${REPO_ROOT}/lib/log.sh" "${TEMP_REPO}/lib/"
    mkdir -p "${TEMP_REPO}/script/verify" "${TEMP_REPO}/lib"
    for path in script/verify/setup.sh lib/guard.sh; do printf '# source\n' >"${TEMP_REPO}/${path}"; done
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/acceptance_tools_spec.bats"
    _commit_baseline
    for path in script/verify/setup.sh lib/guard.sh; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" == *test/unit/acceptance_tools_spec.bats* ]] || fail "missing common guard for ${path}"
        sed -i 's/ acceptance_tools; do/; do/' "${TEMP_REPO}/script/test/test.sh"
        run grep -F ' acceptance_tools; do' "${TEMP_REPO}/script/test/test.sh"
        assert_failure 1
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" != *test/unit/acceptance_tools_spec.bats* ]] || fail "guard removal did not remove dispatch for ${path}"
        git -C "${TEMP_REPO}" checkout -- "${path}" script/test/test.sh
    done
}

@test "test.sh --changed selects the evidence documentation guard for each document source" {
    mkdir -p "${TEMP_REPO}/doc/evidence"
    local path
    for path in doc/acceptance.md doc/evidence/README.md doc/evidence/tdd.sh; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/evidence_doc_spec.bats"
    _commit_baseline
    for path in doc/acceptance.md doc/evidence/README.md doc/evidence/tdd.sh; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" == *test/unit/evidence_doc_spec.bats* ]]
        git -C "${TEMP_REPO}" checkout -- "${path}"

    done
}

@test "test.sh --changed selects both realbox specs for each dedicated dependency" {
    mkdir -p "${TEMP_REPO}/lib" "${TEMP_REPO}/script/verify" "${TEMP_REPO}/test/helper" "${TEMP_REPO}/test/system"
    local path expected
    local -a paths=(lib/realbox_interrupt.sh script/verify/realbox.sh
        test/helper/interrupt_load.bash test/helper/realbox_window.bash)
    for path in "${paths[@]}"; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    for path in verify_realbox verify_realbox_matrix realbox_52_doc; do
        printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/${path}_spec.bats"
    done
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/system/real_assemble_spec.bats"
    _commit_baseline
    for path in "${paths[@]}"; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        expected="$(_dispatched)"
        [[ "${expected}" == *test/unit/verify_realbox_spec.bats* ]]
        [[ "${expected}" == *test/unit/verify_realbox_matrix_spec.bats* ]]
        if [[ "${path}" == script/verify/realbox.sh || "${path}" == test/helper/realbox_window.bash ]]; then
            [[ "${expected}" == *test/unit/realbox_52_doc_spec.bats* ]]
        fi
        if [[ "${path}" == script/verify/realbox.sh ]]; then
            assert_output --partial "此改動由 CI 的 system 驗證"
        fi
        if [[ "${path}" == test/helper/* ]]; then
            assert_output --partial "測試基礎設施變更"
        else
            refute_output --partial "測試基礎設施變更"
        fi
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "changed test justfile selects the manifest matrix documentation guard" {
    local row='script/test/justfile.test|test/unit/manifest_doc_spec.bats'
    printf '# fixture\n' >"${TEMP_REPO}/script/test/justfile.test"
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/manifest_doc_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/script/test/justfile.test"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    [[ "$(_dispatched)" == *test/unit/manifest_doc_spec.bats* ]]
    git -C "${TEMP_REPO}" checkout -- script/test/justfile.test
    _remove_exact_row "${TEMP_REPO}/script/test/test.sh" "${row}"
    _commit_baseline
    printf '# changed again\n' >>"${TEMP_REPO}/script/test/justfile.test"
    : >"${FAKE_DOCKER_CALLS}"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    [[ "$(_dispatched)" != *test/unit/manifest_doc_spec.bats* ]]
}

@test "test.sh --changed selects the 5.2 document guard for product libraries" {
    local path expected
    for path in lib/enter.sh lib/config.sh; do
        mkdir -p "${TEMP_REPO}/lib"
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/realbox_52_doc_spec.bats"
    _commit_baseline
    for path in lib/enter.sh lib/config.sh; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        expected="$(_dispatched)"
        [[ "${expected}" == *test/unit/realbox_52_doc_spec.bats* ]]
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "test.sh --changed selects the 5.2 document guard for transitive inputs" {
    local path expected
    local -a paths=(lib/log.sh lib/manifest.sh lib/home.sh lib/link.sh)
    mkdir -p "${TEMP_REPO}/lib"
    for path in "${paths[@]}"; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/realbox_52_doc_spec.bats"
    _commit_baseline
    for path in "${paths[@]}"; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        expected="$(_dispatched)"
        [[ "${expected}" == *test/unit/realbox_52_doc_spec.bats* ]]
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "5.2 dispatch check rejects each missing transitive mapping" {
    local path row mapping="${TEMP_REPO}/script/test/test.sh"
    local -a paths=(lib/log.sh lib/manifest.sh lib/home.sh lib/link.sh)
    mkdir -p "${TEMP_REPO}/lib"
    for path in "${paths[@]}"; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/realbox_52_doc_spec.bats"
    _commit_baseline
    for path in "${paths[@]}"; do
        git -C "${TEMP_REPO}" checkout -- script/test/test.sh
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" == *test/unit/realbox_52_doc_spec.bats* ]]
        row="${path}|test/unit/realbox_52_doc_spec.bats"
        _remove_exact_row "${mapping}" "${row}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" != *test/unit/realbox_52_doc_spec.bats* ]]
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "test.sh --changed dispatches the namespace rules consumer" {
    mkdir -p "${TEMP_REPO}/test/helper" "${TEMP_REPO}/test/unit"
    printf '# helper\n' >"${TEMP_REPO}/test/helper/namespace_rules.jq"
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/justfile_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/test/helper/namespace_rules.jq"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    [[ "$(_dispatched)" == *test/unit/justfile_spec.bats* ]]
    local row='test/helper/namespace_rules.jq|test/unit/justfile_spec.bats'
    git -C "${TEMP_REPO}" checkout -- test/helper/namespace_rules.jq
    _remove_exact_row "${TEMP_REPO}/script/test/test.sh" "${row}"
    _commit_baseline
    printf '# changed again\n' >>"${TEMP_REPO}/test/helper/namespace_rules.jq"
    : >"${FAKE_DOCKER_CALLS}"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    [[ "$(_dispatched)" != *test/unit/justfile_spec.bats* ]]
}

@test "test.sh --changed selects exactly the cold PTY consumers" {
    mkdir -p "${TEMP_REPO}/test/helper"
    printf '# helper\n' >"${TEMP_REPO}/test/helper/cold_pty.bash"
    local spec expected
    for spec in cold_group_control cold_pty_probe enter; do
        printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/${spec}_spec.bats"
    done
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/test/helper/cold_pty.bash"
    expected="$(printf '%s\n' --ci-lint '--ci-unit test/unit/cold_group_control_spec.bats test/unit/cold_pty_probe_spec.bats test/unit/enter_spec.bats')"
    : >"${FAKE_DOCKER_CALLS}"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_output --partial '測試基礎設施變更'
    assert_equal "$(_dispatched)" "${expected}"
    for spec in cold_group_control cold_pty_probe enter; do
        _remove_exact_row "${TEMP_REPO}/script/test/test.sh" \
            "test/helper/cold_pty.bash|test/unit/${spec}_spec.bats"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        assert_output --partial '測試基礎設施變更'
        [[ "$(_dispatched)" != "${expected}" ]]
        git -C "${TEMP_REPO}" checkout -- script/test/test.sh
    done
}

@test "test.sh --changed maps the diagram check to its spec" {
    mkdir -p "${TEMP_REPO}/script/verify"
    printf '# diagram check\n' >"${TEMP_REPO}/script/verify/diagram.sh"
    printf '@test "diagram" { true; }\n' >"${TEMP_REPO}/test/unit/verify_diagram_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/script/verify/diagram.sh"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint '--ci-unit test/unit/verify_diagram_spec.bats')"
}

@test "test.sh --changed maps the setup check to its spec" {
    mkdir -p "${TEMP_REPO}/script/verify"
    printf '# setup check\n' >"${TEMP_REPO}/script/verify/setup.sh"
    printf '@test "setup" { true; }\n' >"${TEMP_REPO}/test/unit/verify_setup_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/script/verify/setup.sh"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint '--ci-unit test/unit/verify_setup_spec.bats')"
}

@test "test.sh --changed maps the setup fixture to its spec" {
    mkdir -p "${TEMP_REPO}/test/unit/fixture"
    printf '# fixture\n' >"${TEMP_REPO}/test/unit/fixture/verify_setup_just.sh"
    printf '@test "setup" { true; }\n' >"${TEMP_REPO}/test/unit/verify_setup_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/test/unit/fixture/verify_setup_just.sh"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint '--ci-unit test/unit/verify_setup_spec.bats')"
}

@test "test.sh --changed maps the gate check to its spec" {
    mkdir -p "${TEMP_REPO}/script/verify"
    printf '# gate check\n' >"${TEMP_REPO}/script/verify/gate.sh"
    printf '@test "gate" { true; }\n' >"${TEMP_REPO}/test/unit/verify_gate_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/script/verify/gate.sh"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint '--ci-unit test/unit/verify_gate_spec.bats')"
}

@test "test.sh --changed maps the all check to its spec" {
    mkdir -p "${TEMP_REPO}/script/verify"
    printf '# all check\n' >"${TEMP_REPO}/script/verify/all.sh"
    printf '@test "all" { true; }\n' >"${TEMP_REPO}/test/unit/verify_all_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/script/verify/all.sh"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint '--ci-unit test/unit/verify_all_spec.bats')"
}

@test "test.sh --changed maps a source file to specs across tiers" {
    mkdir -p "${TEMP_REPO}/script/box" "${TEMP_REPO}/test/integration"
    printf '# setup script\n' >"${TEMP_REPO}/script/box/setup.sh"
    printf '@test "unit setup" { true; }\n' \
        >"${TEMP_REPO}/test/unit/setup_spec.bats"
    printf '@test "integration setup" { true; }\n' \
        >"${TEMP_REPO}/test/integration/setup_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/script/box/setup.sh"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' \
        --ci-lint '--ci-unit test/unit/setup_spec.bats')"
    assert_output --partial "此改動由 CI 的 integration 驗證"
}

@test "test.sh --changed leaves missing mapped specs to CI and names the source" {
    mkdir -p "${TEMP_REPO}/lib"
    printf '# log library\n' >"${TEMP_REPO}/lib/log.sh"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/lib/log.sh"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 unit 驗證"
    assert_output --partial "lib/log.sh"
    assert_output --partial "test/unit/log_spec.bats"
    assert_output --partial "對應 spec 不存在"
}

@test "changed path map points only to existing specs" {
    run bash -c '
        source "$1/script/test/test.sh"
        missing=0
        while IFS="|" read -r _ spec; do
            if [[ ! -f "$1/$spec" ]]; then
                printf "missing mapped spec: %s\n" "$spec"
                missing=1
            fi
        done < <(_changed_path_map)
        exit "$missing"
    ' _ "${REPO_ROOT}"

    assert_success
}

@test "test.sh --changed leaves unmapped files to CI and names each file" {
    _commit_baseline
    mkdir -p "${TEMP_REPO}/lib"
    printf '# library\n' >"${TEMP_REPO}/lib/unmapped.sh"
    mkdir -p "${TEMP_REPO}/doc/research"
    printf '# notes\n' >"${TEMP_REPO}/doc/research/notes.md"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "此改動由 CI 的 unit 驗證"
    assert_output --partial "lib/unmapped.sh"
    assert_output --partial "doc/research/notes.md"
    assert_output --partial "沒有對應 spec"
}

@test "test.sh --changed leaves test infrastructure to CI with filenames and reasons" {
    local -a _paths=(test/helper/common.bash script/test/test.sh
        dockerfile/Dockerfile.test Dockerfile justfile script/test/justfile.test)
    local _path
    for _path in "${_paths[@]}"; do
        mkdir -p "${TEMP_REPO}/$(dirname "${_path}")"
        touch "${TEMP_REPO}/${_path}"
    done
    printf '@test "example" { true; }\n' >"${TEMP_REPO}/test/unit/example_spec.bats"
    _commit_baseline
    for _path in "${_paths[@]}"; do
        printf '\n# changed\n' >>"${TEMP_REPO}/${_path}"
    done
    printf '\n# changed\n' >>"${TEMP_REPO}/test/unit/example_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' \
        --ci-lint '--ci-unit test/unit/example_spec.bats')"
    for tier in unit matrix integration system system-real acceptance; do
        assert_output --partial "此改動由 CI 的 ${tier} 驗證"
    done
    for _path in "${_paths[@]}"; do
        assert_output --partial "${_path}"
    done
    assert_output --partial "測試基礎設施變更"
}

@test "test.sh --changed leaves an unreadable base diff to CI" {
    _commit_baseline

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base missing-ref' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" --ci-lint
    assert_output --partial "changed-file diff unreadable; verification left to CI"
    refute_output --partial "running the unit tier"
    for tier in unit matrix integration system system-real acceptance; do
        assert_output --partial "此改動由 CI 的 ${tier} 驗證"
    done
}

@test "test.sh --changed selects a mapped unit spec once in first-seen order" {
    mkdir -p "${TEMP_REPO}/lib"
    printf '# home library\n' >"${TEMP_REPO}/lib/home.sh"
    for spec in assemble setup status; do
        printf '@test "example" { true; }\n' \
            >"${TEMP_REPO}/test/unit/${spec}_spec.bats"
    done
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/lib/home.sh"
    printf '\n# changed\n' >>"${TEMP_REPO}/test/unit/setup_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint \
        '--ci-unit test/unit/assemble_spec.bats test/unit/setup_spec.bats test/unit/status_spec.bats')"
}

@test "test.sh --changed selects a mapped matrix spec once in first-seen order" {
    mkdir -p "${TEMP_REPO}/.agents/hook" "${TEMP_REPO}/test/matrix" \
        "${TEMP_REPO}/test/unit/hook"
    printf '# hook\n' >"${TEMP_REPO}/.agents/hook/enforce_local_test_scope.sh"
    printf '@test "unit" { true; }\n' \
        >"${TEMP_REPO}/test/unit/hook/enforce_local_test_scope_spec.bats"
    printf '@test "matrix" { true; }\n' \
        >"${TEMP_REPO}/test/matrix/enforce_local_test_scope_spec.bats"
    printf '@test "another" { true; }\n' >"${TEMP_REPO}/test/matrix/another_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/.agents/hook/enforce_local_test_scope.sh"
    printf '\n# changed\n' >>"${TEMP_REPO}/test/matrix/enforce_local_test_scope_spec.bats"
    printf '\n# changed\n' >>"${TEMP_REPO}/test/matrix/another_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint \
        '--ci-unit test/unit/hook/enforce_local_test_scope_spec.bats' \
        '--ci-matrix test/matrix/enforce_local_test_scope_spec.bats test/matrix/another_spec.bats')"
}

@test "test.sh --changed dispatches readiness evidence hook spec" {
    mkdir -p "${TEMP_REPO}/.agents/hook/lib" "${TEMP_REPO}/test/unit/hook"
    printf '# readiness policy\n' >"${TEMP_REPO}/.agents/hook/lib/ready_evidence.sh"
    printf '@test "readiness evidence" { true; }\n' \
        >"${TEMP_REPO}/test/unit/hook/enforce_milestone_ready_evidence_spec.bats"
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/.agents/hook/lib/ready_evidence.sh"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"

    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' \
        --ci-lint '--ci-unit test/unit/hook/enforce_milestone_ready_evidence_spec.bats')"
}

_prepare_document_change() {
    local _path="$1"
    shift
    mkdir -p "${TEMP_REPO}/$(dirname "${_path}")"
    printf '# document\n' >"${TEMP_REPO}/${_path}"
    local _spec
    for _spec in "$@"; do
        mkdir -p "${TEMP_REPO}/$(dirname "${_spec}")"
        printf '@test "guard" { true; }\n' >"${TEMP_REPO}/${_spec}"
    done
    _commit_baseline
    printf '\n# changed\n' >>"${TEMP_REPO}/${_path}"
}

_run_changed_successfully() {
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
}

_document_change() {
    _prepare_document_change "$@"
    shift
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
        _ "${TEMP_REPO}"
    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint "--ci-unit $*")"
}

@test "test.sh --changed maps root documentation to existing documentation guards" {
    _document_change doc/structure.md test/unit/structure_tree_spec.bats test/unit/contract_spec.bats \
        test/unit/diagram_spec.bats test/unit/justfile_spec.bats test/unit/adr/0007_spec.bats
}

@test "test.sh --changed selects the realbox window documentation guard" {
    _document_change doc/acceptance.md test/unit/realbox_window_doc_spec.bats \
        test/unit/contract_spec.bats test/unit/diagram_spec.bats test/unit/justfile_spec.bats
}

@test "test.sh --changed selects all acceptance documentation guards together" {
    _document_change doc/acceptance.md test/unit/acceptance_tools_spec.bats \
        test/unit/evidence_doc_spec.bats \
        test/unit/realbox_52_doc_spec.bats test/unit/realbox_window_doc_spec.bats \
        test/unit/acceptance_output_types_spec.bats test/unit/setup_acceptance_doc_spec.bats \
        test/unit/gate_acceptance_doc_spec.bats test/unit/ownership_acceptance_doc_spec.bats \
        test/unit/acceptance_doc_spec.bats test/unit/contract_spec.bats \
        test/unit/diagram_spec.bats test/unit/justfile_spec.bats \
        test/unit/m2_acceptance_warning_spec.bats test/unit/acceptance_51_doc_spec.bats test/unit/backup_acceptance_doc_spec.bats \
        test/unit/verify_gate_spec.bats
}

@test "test.sh --changed maps realbox to the 5.1 output guard" {
    _document_change script/verify/realbox.sh test/unit/verify_realbox_spec.bats \
        test/unit/acceptance_51_doc_spec.bats test/unit/verify_realbox_matrix_spec.bats
}

@test "test.sh --changed maps bench to the 5.1 output guard" {
    _document_change script/box/bench.sh test/unit/bench_spec.bats \
        test/unit/acceptance_51_doc_spec.bats
}

@test "test.sh --changed maps the realbox fixture to the 5.1 output guard" {
    _document_change test/unit/fixture/realbox_tool.sh test/unit/verify_realbox_spec.bats \
        test/unit/acceptance_51_doc_spec.bats test/unit/verify_realbox_matrix_spec.bats
}

@test "test.sh --changed maps each 5.1 output dependency to its documentation guard" {
    local path
    local -a paths=(lib/log.sh lib/enter.sh lib/config.sh lib/guard.sh lib/verify_run.sh
        lib/manifest.sh lib/distrobox_manager.sh lib/realbox_interrupt.sh lib/config_backup.sh
        script/verify/config_backup_paths.sh script/test/justfile.test box/dev.ini)
    for path in "${paths[@]}"; do
        mkdir -p "${TEMP_REPO}/$(dirname "${path}")"
        printf '# dependency\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "guard" { true; }\n' >"${TEMP_REPO}/test/unit/acceptance_51_doc_spec.bats"
    _commit_baseline
    for path in "${paths[@]}"; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        rm -f "${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint '--ci-unit test/unit/acceptance_51_doc_spec.bats')"
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "test.sh --changed selects backup acceptance guard for acceptance documentation" {
    _document_change doc/acceptance.md test/unit/contract_spec.bats \
        test/unit/diagram_spec.bats test/unit/justfile_spec.bats \
        test/unit/backup_acceptance_doc_spec.bats
}

@test "failed changed runner cannot satisfy a missing selection check" {
    printf '#!/usr/bin/env bash\nexit 42\n' >"${TEMP_REPO}/script/test/test.sh"
    run _run_changed_successfully
    assert_failure
}

@test "acceptance dispatch check rejects a missing backup guard mapping" {
    _prepare_document_change doc/acceptance.md test/unit/contract_spec.bats \
        test/unit/diagram_spec.bats test/unit/justfile_spec.bats \
        test/unit/backup_acceptance_doc_spec.bats
    _remove_exact_row "${TEMP_REPO}/script/test/test.sh" \
        'doc/acceptance.md|test/unit/backup_acceptance_doc_spec.bats'
    _run_changed_successfully
    [[ "$(_dispatched)" != *test/unit/backup_acceptance_doc_spec.bats* ]]
}

@test "test.sh --changed selects the setup acceptance documentation guard" {
    _document_change doc/acceptance.md test/unit/setup_acceptance_doc_spec.bats \
        test/unit/contract_spec.bats test/unit/diagram_spec.bats test/unit/justfile_spec.bats
}

@test "test.sh --changed selects the setup document guard for its verifier" {
    _document_change script/verify/setup.sh test/unit/setup_acceptance_doc_spec.bats
}

@test "test.sh --changed selects the gate acceptance documentation guard" {
    _document_change doc/acceptance.md test/unit/gate_acceptance_doc_spec.bats \
        test/unit/contract_spec.bats test/unit/diagram_spec.bats test/unit/justfile_spec.bats
}

@test "test.sh --changed selects the gate document guard for its verifier" {
    _document_change script/verify/gate.sh test/unit/gate_acceptance_doc_spec.bats
}

@test "test.sh --changed selects the ownership acceptance documentation guard" {
    _document_change doc/acceptance.md test/unit/ownership_acceptance_doc_spec.bats \
        test/unit/contract_spec.bats test/unit/diagram_spec.bats test/unit/justfile_spec.bats
}

@test "test.sh --changed selects the ownership document guard for realbox" {
    _document_change script/verify/realbox.sh test/unit/ownership_acceptance_doc_spec.bats
}

@test "test.sh --changed selects skip documentation guard for each source" {
    local path
    local -a paths=(doc/acceptance.md doc/structure.md doc/adr/0016-ci-unit-shards-union-verdict.md lib/test_shard.sh)
    for path in "${paths[@]}"; do
        mkdir -p "${TEMP_REPO}/$(dirname "${path}")"
        printf '# input\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "guard" { true; }\n' >"${TEMP_REPO}/test/unit/acceptance_doc_spec.bats"
    _commit_baseline
    for path in "${paths[@]}"; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" == *test/unit/acceptance_doc_spec.bats* ]]
        git -C "${TEMP_REPO}" checkout -- "${path}"
    done
}

@test "test.sh --changed maps acceptance output classification guard" {
    _document_change doc/acceptance.md test/unit/acceptance_output_types_spec.bats \
        test/unit/contract_spec.bats test/unit/diagram_spec.bats test/unit/justfile_spec.bats
}

@test "test.sh --changed maps ADR documents to shared and individual guards" {
    local -a _specs=(test/unit/adr_spec.bats)
    local _number
    for _number in 0004 0005 0006 0007 0008 0009 0010 0011 0012 0013; do
        _specs+=("test/unit/adr/${_number}_spec.bats")
    done
    _document_change doc/adr/0004-invariant-user-content.md "${_specs[@]}"
}

@test "test.sh --changed maps the contract to its invariant index guards" {
    _document_change doc/contract.md test/unit/contract_spec.bats \
        test/unit/diagram_spec.bats test/unit/justfile_spec.bats \
        test/unit/adr/0004_spec.bats test/unit/adr/0007_spec.bats \
        test/unit/adr/0009_spec.bats
}

@test "test.sh --changed maps diagrams to the diagram guard" {
    _document_change doc/diagram/flow.drawio.svg test/unit/diagram_spec.bats
}

@test "test.sh --changed maps README to diagram and command documentation guards" {
    _document_change README.md test/unit/diagram_spec.bats test/unit/justfile_spec.bats
}

@test "test.sh --changed includes specialized guards for interface and workflow docs" {
    local _path
    local -a _extra
    for _path in doc/manifest.md doc/enter.md doc/design.md doc/workflow.md; do
        case "${_path}" in
            doc/manifest.md) _extra=(test/unit/manifest_doc_spec.bats test/unit/bench_spec.bats test/unit/adr/0007_spec.bats) ;;
            doc/enter.md) _extra=(test/unit/adr/0007_spec.bats) ;;
            doc/design.md) _extra=(test/unit/adr/0008_spec.bats) ;;
            doc/workflow.md) _extra=(test/unit/workflow_spec.bats) ;;
        esac
        : >"${FAKE_DOCKER_CALLS}"
        _document_change "${_path}" test/unit/contract_spec.bats \
            test/unit/diagram_spec.bats test/unit/justfile_spec.bats "${_extra[@]}"
    done
}

@test "test.sh --changed names dedicated runner infrastructure left to CI" {
    local _path _tier
    for _path in dockerfile/Dockerfile.ghostty dockerfile/Dockerfile.system-real \
        script/test/system-real-entry.sh; do
        mkdir -p "${TEMP_REPO}/$(dirname "${_path}")"
        printf '# runner\n' >"${TEMP_REPO}/${_path}"
        _commit_baseline
        printf '\n# changed\n' >>"${TEMP_REPO}/${_path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' \
            _ "${TEMP_REPO}"
        assert_success
        assert_equal "$(_dispatched)" --ci-lint
        _tier=system-real
        [[ "${_path}" != dockerfile/Dockerfile.ghostty ]] || _tier=integration
        assert_output --partial "此改動由 CI 的 ${_tier} 驗證：${_path}"
        assert_output --partial "測試基礎設施變更"
    done
}

@test "test.sh --changed adds all guards when only bench changes" {
    mkdir -p "${TEMP_REPO}/script/box"
    printf '# bench\n' >"${TEMP_REPO}/script/box/bench.sh"
    local _spec
    for _spec in config_owner config_mutation config_validate config_graph; do
        printf '@test "guard" { true; }\n' >"${TEMP_REPO}/test/unit/${_spec}_spec.bats"
    done
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/script/box/bench.sh"

    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"

    assert_success
    for _spec in config_owner config_mutation config_validate config_graph; do
        [[ "$(_dispatched)" == *"test/unit/${_spec}_spec.bats"* ]] \
            || fail "missing guard: ${_spec}"
    done
}

@test "just test guards forwards the shared guard selection and validates before help" {
    printf '@test "guard" { true; }\n' >"${TEMP_REPO}/test/unit/config_owner_spec.bats"
    mkdir -p "${TEMP_REPO}/test/unit/adr"
    printf '@test "adr" { true; }\n' >"${TEMP_REPO}/test/unit/adr/0005_spec.bats"
    cp "${REPO_ROOT}/script/test/justfile.test" "${TEMP_REPO}/script/test/justfile.test"

    run just --justfile "${TEMP_REPO}/script/test/justfile.test" guards

    assert_success
    assert_equal "$(_dispatched)" '--ci-unit test/unit/config_owner_spec.bats test/unit/adr/0005_spec.bats'
    run just --justfile "${TEMP_REPO}/script/test/justfile.test" guards --help --bogus
    assert_failure 2
    assert_output --partial "unknown option '--bogus' (see --help)"
}

@test "test.sh --guards rejects an unlisted repository-scanning spec" {
    run bash -c 'cd "$1" && ./script/test/test.sh --guards' _ "${REPO_ROOT}"
    assert_success
    [[ -s "${FAKE_DOCKER_CALLS}" ]] || fail 'did not dispatch listed guards'
    : >"${FAKE_DOCKER_CALLS}"

    printf '@test "guard" { true; }\n' >"${TEMP_REPO}/test/unit/config_owner_spec.bats"
    printf '@test "scan" { git ls-files; }\n' >"${TEMP_REPO}/test/unit/unlisted_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --guards' _ "${TEMP_REPO}"

    assert_failure
    assert_output --partial 'repository-scanning spec missing from guard list: test/unit/unlisted_spec.bats'
    [[ ! -s "${FAKE_DOCKER_CALLS}" ]] || fail 'dispatched before validation'
}

@test "guard coverage catches source-directory scans in all tiers including untracked specs" {
    local _scanner _index=0
    for _scanner in 'find script/ lib/ -name "*.sh"' \
        "grep -r pattern \"\${REPO_ROOT}/script\"" \
        "for file in \"\${REPO_ROOT}\"/lib/*.sh; do :; done"; do
        mkdir -p "${TEMP_REPO}/test/integration"
        printf '@test "scan" {\n%s\n}\n' "${_scanner}" \
            >"${TEMP_REPO}/test/integration/unlisted_spec.bats"
        run bash -c 'cd "$1" && ./script/test/test.sh --guards' _ "${TEMP_REPO}"
        assert_failure
        assert_output --partial 'repository-scanning spec missing from guard list: test/integration/unlisted_spec.bats'
        [[ ! -s "${FAKE_DOCKER_CALLS}" ]] || fail 'dispatched before validation'
        _index=$((_index + 1))
    done
    assert_equal "${_index}" 3
}

@test "guard coverage reads large specs completely under pipefail" {
    printf '@test "scan" { git ls-files; }\n' >"${TEMP_REPO}/test/unit/unlisted_spec.bats"
    awk 'BEGIN { for (i = 0; i < 50000; i++) print "# padding" }' \
        >>"${TEMP_REPO}/test/unit/unlisted_spec.bats"

    run bash -c 'cd "$1" && ./script/test/test.sh --guards' _ "${TEMP_REPO}"

    assert_failure
    assert_output --partial 'repository-scanning spec missing from guard list: test/unit/unlisted_spec.bats'
    [[ ! -s "${FAKE_DOCKER_CALLS}" ]] || fail 'dispatched before validation'
}

@test "changed shared job runner selects its script spec" {
    mkdir -p "${TEMP_REPO}/.agents/script" "${TEMP_REPO}/test/unit/script"
    printf '# job\n' > "${TEMP_REPO}/.agents/script/job.sh"
    printf '@test "job" { true; }\n' > "${TEMP_REPO}/test/unit/script/job_spec.bats"
    _commit_baseline
    printf '# changed\n' >> "${TEMP_REPO}/.agents/script/job.sh"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint '--ci-unit test/unit/script/job_spec.bats')"
}

@test "changed DNS wrapper dispatches its spec only when changed" {
    mkdir -p "${TEMP_REPO}/.agents/script/network" "${TEMP_REPO}/test/unit/script"
    printf '# wrapper\n' >"${TEMP_REPO}/.agents/script/network/wait-ubuntu-dns.sh"
    printf '@test "dns" { true; }\n' >"${TEMP_REPO}/test/unit/script/wait_ubuntu_dns_spec.bats"
    _commit_baseline
    printf '# changed\n' >>"${TEMP_REPO}/.agents/script/network/wait-ubuntu-dns.sh"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    assert_equal "$(_dispatched)" "$(printf '%s\n' --ci-lint '--ci-unit test/unit/script/wait_ubuntu_dns_spec.bats')"
    : >"${FAKE_DOCKER_CALLS}"
    local mapping='.agents/script/network/wait-ubuntu-dns.sh|test/unit/script/wait_ubuntu_dns_spec.bats'
    _remove_exact_row "${TEMP_REPO}/script/test/test.sh" "${mapping}"
    run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
    assert_success
    [[ "$(_dispatched)" != *wait_ubuntu_dns_spec.bats* ]]
}

@test "changed dispatches verify list guard for each direct source" {
    local path row
    local -a paths=(justfile script/test/justfile.test script/verify/ui.sh
        script/verify/gate.sh script/verify/setup.sh script/verify/diagram.sh
        script/verify/realbox.sh script/verify/evidence.sh)
    mkdir -p "${TEMP_REPO}/script/verify"
    for path in "${paths[@]}"; do
        printf '# source\n' >"${TEMP_REPO}/${path}"
    done
    printf '@test "fixture" { true; }\n' >"${TEMP_REPO}/test/unit/verify_list_spec.bats"
    _commit_baseline
    for path in "${paths[@]}"; do
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" == *test/unit/verify_list_spec.bats* ]]
        git -C "${TEMP_REPO}" checkout -- "${path}"
        row="${path}|test/unit/verify_list_spec.bats"
        _remove_exact_row "${TEMP_REPO}/script/test/test.sh" "${row}"
        git -C "${TEMP_REPO}" add script/test/test.sh
        git -C "${TEMP_REPO}" commit -qm mutant
        printf '# changed\n' >>"${TEMP_REPO}/${path}"
        : >"${FAKE_DOCKER_CALLS}"
        run bash -c 'cd "$1" && ./script/test/test.sh --changed --base main' _ "${TEMP_REPO}"
        assert_success
        [[ "$(_dispatched)" != *test/unit/verify_list_spec.bats* ]]
        git -C "${TEMP_REPO}" reset --hard HEAD^ >/dev/null
    done
}
