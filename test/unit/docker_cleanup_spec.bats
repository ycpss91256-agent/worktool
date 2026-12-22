#!/usr/bin/env bats
load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    export PATH="${BATS_TEST_TMPDIR}:${PATH}" CALLS="${BATS_TEST_TMPDIR}/calls"
    cat >"${BATS_TEST_TMPDIR}/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
if [[ "$1" == run && "${OUTCOME:-}" == live ]]; then
    kill -TERM "$PPID"
    sleep 3
    echo leaked >>"$CALLS"
    exit 0
fi
if [[ "$1 $2" == "image inspect" ]]; then echo "${OLD:-}"; fi
if [[ "$1 $2" == "image ls" && "$*" == *dangling=true* ]]; then echo "sha256:abc"; fi
if [[ "$1" == run && -n "${OUTCOME:-}" ]]; then
    case "$OUTCOME" in
        INT|TERM) kill -s "$OUTCOME" "$PPID" ;;
        *) exit "$OUTCOME" ;;
    esac
fi
if [[ "$1 $2" == "image rm" ]]; then exit 7; fi
SH
    chmod +x "${BATS_TEST_TMPDIR}/docker"
    cd "${REPO_ROOT}"
}

@test "system-real releases only its own run tag and isolated builder" {
    run just test system-real
    assert_success
    local tag builder
    tag=$(grep -oE 'worktool-system-real:run-[a-z0-9-]+' "$CALLS" | head -1)
    assert [ -n "$tag" ]
    builder="worktool-${tag#*:}"
    run cat "$CALLS"
    assert_line "image rm $tag"
    assert_line --partial "--builder $builder --load"
    assert_line "buildx rm $builder"
    refute_output --partial prune
    refute_output --partial 'rm -f'
}

@test "a signal or runner failure keeps its status even if cleanup fails" {
    local outcome expected
    for outcome in INT TERM 19; do
        case "$outcome" in
            INT) expected=130 ;;
            TERM) expected=143 ;;
            *) expected=19 ;;
        esac
        : >"$CALLS"
        run env --default-signal=INT OUTCOME="$outcome" ./script/test/test.sh --system-real
        assert_failure "$expected"
        run cat "$CALLS"
        assert_line --regexp '^image rm worktool-system-real:run-'
        assert_line --regexp '^buildx rm worktool-run-'
    done
}

@test "a shared test build replaces only a previously labeled dangling ID and reuses identical inputs" {
    local digest
    digest=$(sha256sum dockerfile/Dockerfile.test | cut -d' ' -f1)
    export OLD="sha256:abc old"
    run just test build
    assert_success
    run cat "$CALLS"
    assert_line --partial "--label worktool.input=$digest"
    assert_line --partial '--builder worktool-run-'
    assert_line 'image rm sha256:abc'
    refute_output --partial 'rm worktool-test:local'
    : >"$CALLS"
    run env OLD="sha256:def $digest" just test build
    assert_success
    run cat "$CALLS"
    refute_line --regexp '^build'
    refute_output --partial ' rm '
}

@test "parallel integration invocations dispose of distinct ghostty tags and leave prebuilt images alone" {
    export TEST_IMAGE_PREBUILT=1 TEST_IMAGE=other:external
    ./script/test/test.sh --integration &
    local first=$!
    ./script/test/test.sh --integration
    wait "$first"
    run grep '^image rm worktool-ghostty:run-' "$CALLS"
    assert_success
    assert_equal "${#lines[@]}" 2
    assert [ "${lines[0]}" != "${lines[1]}" ]
    run cat "$CALLS"
    refute_output --partial 'rm other:external'
}

@test "TERM to the script stops its live prebuilt container without removing its image" {
    run env OUTCOME=live TEST_IMAGE_PREBUILT=1 ./script/test/test.sh --unit
    assert_failure 143
    run cat "$CALLS"
    refute_line leaked
    assert_line --regexp '^container stop .*worktool-run-'
    refute_output --partial 'image rm'
}

@test "verify-env cleans the checkout before dropping its own verify and ghostty images" {
    run env TEST_IMAGE_PREBUILT=1 just test verify-env
    assert_success
    run cat "$CALLS"
    assert_line --regexp '^image rm worktool-verify:run-'
    assert_line --regexp '^image rm worktool-ghostty:run-'
    assert_line --partial 'find /checkout -mindepth 1 -delete'
    assert_line --regexp '^buildx rm worktool-run-'
    refute_output --partial 'rm worktool-test'
}

@test "nested verification uses the outer run images and only the outer run disposes of them" {
    run env TEST_IMAGE_PREBUILT=1 just test verify-all
    assert_success
    local role tag
    for role in system-real ghostty verify; do
        tag=$(grep -oE "worktool-$role:run-[a-z0-9-]+" "$CALLS" | head -1)
        assert [ -n "$tag" ]
        run grep 'just test accept-all' "$CALLS"
        assert_output --partial "$tag"
        run grep -c "^image rm $tag$" "$CALLS"
        assert_output 1
    done
}
