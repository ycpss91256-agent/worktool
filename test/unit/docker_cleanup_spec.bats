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
        INT|TERM|HUP) kill -s "$OUTCOME" "$PPID" ;;
        *) exit "$OUTCOME" ;;
    esac
fi
if [[ "$1 $2" == "image rm" ]]; then exit 7; fi
SH
    chmod +x "${BATS_TEST_TMPDIR}/docker"
    cd "${REPO_ROOT}" || return 1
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

@test "clean docker lists first, skips live runs and unrelated resources, and reserves local tags for --all" {
    _cleanup_checkout
    cat >"${BATS_TEST_TMPDIR}/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
case "$1 $2" in
    'container ls')
        echo 'running worktool-run-abc running worktool-agent:local'
        echo 'old worktool-run-eee exited worktool-verify:legacy'
        echo 'foreign other exited other:local'
        echo 'building buildx_buildkit_worktool-run-abc0 running moby/buildkit:buildx-stable-1'
        ;;
    'image ls')
        if [[ "$*" == *dangling=true* ]]; then echo sha256:dead; else
            printf '%s\n' worktool-agent:local worktool-test:local worktool-verify:legacy \
                worktool-system-real:run-abc worktool-ghostty:legacy other:local worktool-foobar:local
        fi ;;
    'volume ls')
        printf '%s\n' buildx_buildkit_worktool-run-abc0_state buildx_buildkit_worktool-run-def0_state other ;;
    'image rm'|'container rm'|'volume rm') echo "removed $3" ;;
esac
SH
    local flag
    for flag in '' --all; do
        : >"$CALLS"
        run just clean docker ${flag:+"$flag"}
        assert_success
        assert_output --partial 'skip'
        assert_output --partial 'worktool-system-real:run-abc'
        assert_output --regexp 'worktool-ghostty:legacy.*removed old'
        run grep ' rm ' "$CALLS"
        assert_line 'container rm old'
        assert_line 'image rm worktool-ghostty:legacy'
        assert_line 'image rm worktool-verify:legacy'
        refute_line 'volume rm buildx_buildkit_worktool-run-def0_state'
        assert_line 'image rm sha256:dead'
        refute_output --regexp 'other|foobar|running|abc|agent:local|foreign|building'
        if [[ -n "$flag" ]]; then
            assert_line 'image rm worktool-test:local'
        else
            refute_line 'image rm worktool-test:local'
        fi
    done
}

@test "a Docker client forwarding TERM cannot delay container stop until the workload exits" {
    cat >"${BATS_TEST_TMPDIR}/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
if [[ "$1" == run ]]; then
    trap '' TERM
    kill -TERM "$PPID"
    for ((n=0; n<30; n++)); do
        [[ ! -e "$CALLS.stopped" ]] || exit 0
        sleep 0.05
    done
    echo exhausted >>"$CALLS"
elif [[ "$1 $2" == 'container stop' ]]; then
    touch "$CALLS.stopped"
fi
SH
    run env TEST_IMAGE_PREBUILT=1 ./script/test/test.sh --unit
    assert_failure 143
    run cat "$CALLS"
    refute_line exhausted
    assert_line --regexp '^container stop .*worktool-run-'
}

@test "explicit external image overrides are consumed without building or deleting them" {
    run env TEST_IMAGE=other:test GHOSTTY_IMAGE=other:ghostty SYSTEM_REAL_IMAGE=other:runner \
        ./script/test/test.sh --integration --system-real
    assert_success
    run cat "$CALLS"
    assert_line --partial 'other:test '
    assert_line --partial 'other:ghostty '
    assert_line --partial 'other:runner '
    refute_line --regexp '^build|^image rm'
}

@test "verify-all forwards external runners without claiming their tags" {
    run env TEST_IMAGE=outside:test GHOSTTY_IMAGE=outside:ghostty GHOSTTY_IMAGE_PREBUILT=1 \
        SYSTEM_REAL_IMAGE=outside:real just test verify-all
    assert_success
    run grep 'just test accept-all' "$CALLS"
    assert_output --partial 'TEST_IMAGE=outside:test'
    assert_output --partial 'GHOSTTY_IMAGE=outside:ghostty'
    assert_output --partial 'SYSTEM_REAL_IMAGE=outside:real'
    run cat "$CALLS"
    refute_line --regexp '^image rm (outside|worktool-ghostty|worktool-system-real)'
}

@test "TERM during builder creation removes the newly registered builder" {
    cat >"${BATS_TEST_TMPDIR}/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
if [[ "$1 $2" == 'buildx create' ]]; then
    kill -TERM "$PPID"
fi
SH
    run ./script/test/test.sh --system-real
    assert_failure 143
    local builder
    builder=$(awk '/^buildx create / {print $NF}' "$CALLS")
    assert [ -n "$builder" ]
    run cat "$CALLS"
    assert_line "buildx rm $builder"
    refute_line --regexp '^build '
}

@test "interrupted verify-all stops socket-launched children by the outer UUID before image cleanup" {
    cat >"${BATS_TEST_TMPDIR}/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
if [[ "$*" == *'just test accept-all'* ]]; then
    for arg in "$@"; do
        if [[ "$arg" == WORKTOOL_VERIFY_PARENT=* ]]; then
            export "${arg}" TEST_IMAGE_PREBUILT=1
            ./script/test/test.sh --unit
        fi
    done
    kill -TERM "$PPID"
elif [[ "$1" == ps && "$*" == *label=worktool.parent=run-* ]]; then
    echo abc123
fi
SH
    run env TEST_IMAGE_PREBUILT=1 ./script/test/verify-all.sh
    assert_failure 143
    local tag
    tag=$(sed -nE 's/.*WORKTOOL_VERIFY_PARENT=(run-[a-f0-9-]+).*/\1/p' "$CALLS")
    assert [ -n "$tag" ]
    run cat "$CALLS"
    assert_line --partial "--label worktool.parent=$tag"
    assert_line --partial "--filter label=worktool.parent=$tag"
    assert_output --regexp 'container stop .*abc123.*image rm worktool-verify'
}

@test "signals during image removal cannot abandon the remaining images or builder" {
    cat >"$BATS_TEST_TMPDIR/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
if [[ "$1 $2" == "image rm" ]]; then
    kill -TERM "$PPID"
    kill -INT "$PPID"
    kill -INT "$PPID"
fi
SH
    run env --default-signal=INT TEST_IMAGE_PREBUILT=1 ./script/test/verify-env.sh
    run cat "$CALLS"
    assert_line --regexp '^image rm worktool-ghostty:run-'
    assert_line --regexp '^buildx rm worktool-run-'
    : >"$CALLS"
    run env --default-signal=INT ./script/test/test.sh --system-real
    run cat "$CALLS"
    assert_line --regexp '^buildx rm worktool-run-'
}

@test "HUP stops the current runner before cleanup and returns 129" {
    run env --default-signal=HUP OUTCOME=HUP ./script/test/test.sh --system-real
    assert_failure 129
    run cat "$CALLS"
    assert_output --regexp 'container stop .*worktool-run-.*image rm worktool-system-real:run-.*buildx rm worktool-run-'
}

_slow_verify() {
    cat >"$BATS_TEST_TMPDIR/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
case "$1 $2" in
    'run --rm')
        if [[ "$MODE" == signal ]]; then kill -TERM "$SUPERVISOR"; fi
        exec sleep 45 ;;
    'container stop') sleep 2 ;;
esac
SH
    cat >"$BATS_TEST_TMPDIR/supervisor" <<'SH'
    source lib/log.sh
    source lib/verify_run.sh
    export SUPERVISOR=$BASHPID
    trap "exit 143" TERM
    verify_run "$1" just test system-real
SH
    run env MODE="$1" timeout 30 bash "$BATS_TEST_TMPDIR/supervisor" "$2"
    assert_failure "$3"
    run cat "$CALLS"
    assert_line --regexp '^container stop '
    assert_line --regexp '^image rm worktool-system-real:run-'
    assert_line --regexp '^buildx rm worktool-run-'
}

@test "verify deadline allows Docker cleanup after a slow stop" {
    _slow_verify deadline 2 124
}

@test "verify interruption allows Docker cleanup after a slow stop" {
    _slow_verify signal 20 143
}

@test "a builder owner holds the run lock exclusively and Docker children inherit no lock" {
    cat >"$BATS_TEST_TMPDIR/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
if [[ "$1 $2" == "buildx create" || "$1" == build || "$1" == run || "$1 $2" == "buildx rm" ]]; then
    if [[ "$1 $2" == "buildx create" ]]; then
        echo ".agents/state/${!#}.lock" >"$CALLS.path"
    fi
    read -r lock <"$CALLS.path"
    [[ -f "$lock" ]] || exit 5
    for fd in /proc/self/fd/*; do
        if [[ "$fd" -ef "$lock" ]]; then exit 6; fi
    done
    if flock -n "$lock" true; then exit 7; fi
    echo checked >>"$CALLS"
fi
SH
    run ./script/test/test.sh --system-real
    assert_success
    run grep -c '^checked$' "$CALLS"
    assert_output 4
    local lock
    read -r lock <"$CALLS.path"
    assert [ ! -e "$lock" ]
}

_cleanup_checkout() {
    mkdir -p "$BATS_TEST_TMPDIR/repo/.agents/state"
    cp justfile "$BATS_TEST_TMPDIR/repo/"
    cp -R script lib "$BATS_TEST_TMPDIR/repo/"
    cd "$BATS_TEST_TMPDIR/repo" || return 1
}

_orphan_fixture() {
    _cleanup_checkout
    cat >"$BATS_TEST_TMPDIR/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
case "$1 $2" in
    'container ls')
        for id in aaa bbb ccc; do
            echo "$id buildx_buildkit_worktool-run-${id}0 running moby/buildkit:buildx-stable-1"
        done ;;
    'image ls')
        if [[ "$*" != *dangling=true* ]]; then
            printf '%s\n' worktool-ghostty:run-aaa worktool-verify:run-bbb worktool-system-real:run-ccc
        fi ;;
    'volume ls')
        printf '%s\n' buildx_buildkit_worktool-run-{aaa,bbb,ccc}0_state ;;
    'buildx rm') exit "${BUILDX_RC:-0}" ;;
esac
SH
    touch .agents/state/worktool-run-aaa.lock
    exec 8>.agents/state/worktool-run-bbb.lock
    flock -n 8
}

@test "manual cleanup reclaims an unlocked running builder and protects live and unknown owners" {
    _orphan_fixture
    run just clean docker --all
    assert_success
    assert_output --partial 'docker buildx rm worktool-run-ccc'
    run cat "$CALLS"
    assert_line 'buildx rm worktool-run-aaa'
    assert_line 'image rm worktool-ghostty:run-aaa'
    refute_line --regexp '(rm|stop) .*(bbb|ccc)'
    refute_line --regexp '^volume rm .*aaa'
    assert [ ! -e .agents/state/worktool-run-aaa.lock ]
    assert [ -f .agents/state/worktool-run-bbb.lock ]
}

@test "missing Buildx metadata falls back to the orphan container and volume only" {
    _orphan_fixture
    run env BUILDX_RC=1 just clean docker
    assert_success
    run cat "$CALLS"
    assert_line 'buildx rm worktool-run-aaa'
    assert_line 'container stop aaa'
    assert_line 'container rm aaa'
    assert_line 'volume rm buildx_buildkit_worktool-run-aaa0_state'
    refute_line --regexp '(rm|stop) .*(bbb|ccc)'
    assert [ ! -e .agents/state/worktool-run-aaa.lock ]
}

@test "only --all removes unused rootless home images" {
    _cleanup_checkout
    cat >"$BATS_TEST_TMPDIR/docker" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
case "$1 $2" in
    'image ls') printf '%s\n' worktool-rootless-home:old worktool-rootless-home:live ;;
    'container ls') echo 'id running-home running worktool-rootless-home:live' ;;
esac
SH
    run just clean docker
    assert_success
    run cat "$CALLS"
    refute_line --regexp '^image rm'
    run just clean docker --all
    assert_success
    run cat "$CALLS"
    assert_line 'image rm worktool-rootless-home:old'
    refute_line 'image rm worktool-rootless-home:live'
}

@test "verify interruption keeps the short grace when just test has no Docker session" {
    cat >"$BATS_TEST_TMPDIR/just" <<'SH'
#!/usr/bin/env bash
trap '' TERM
kill -TERM "$SUPERVISOR"
sleep 3
touch "$CALLS.late"
SH
    chmod +x "$BATS_TEST_TMPDIR/just"
    cat >"$BATS_TEST_TMPDIR/supervisor" <<'SH'
source lib/log.sh
source lib/verify_run.sh
export SUPERVISOR=$BASHPID
trap "exit 143" TERM
verify_run 20 just test
SH
    run timeout 30 bash "$BATS_TEST_TMPDIR/supervisor"
    assert_failure 143
    assert [ ! -e "$CALLS.late" ]
}
