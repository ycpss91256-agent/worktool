#!/usr/bin/env bats
load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    export PATH="${BATS_TEST_TMPDIR}:${PATH}" CALLS="${BATS_TEST_TMPDIR}/calls"
    cat >"${BATS_TEST_TMPDIR}/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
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
