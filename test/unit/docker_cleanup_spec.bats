#!/usr/bin/env bats
load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    export PATH="${BATS_TEST_TMPDIR}:${PATH}" CALLS="${BATS_TEST_TMPDIR}/calls"
    cat >"${BATS_TEST_TMPDIR}/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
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
