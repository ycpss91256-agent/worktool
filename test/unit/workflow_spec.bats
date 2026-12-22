#!/usr/bin/env bats
# test/unit/workflow_spec.bats
#
# WHY
#   .claude/workflows/pr-loop.js and milestone-fanout.js are the reusable
#   orchestration templates (issue #158): one sub-issue -> one PR driven to
#   "CI green + codex 可合併", and a fan-out over independent sub-issues.
#   They are JavaScript run by the Claude Code Workflow tool, so bats cannot
#   execute or parse them (no JS engine in the test image). This spec is a
#   TEXTUAL guard: it pins the lines that encode the contract so a careless
#   edit trips a test; it does not prove control flow. Behaviour is proven
#   by running the templates (dogfooding on real sub-issues). What it pins:
#   - the file STARTS with the `export const meta = {...}` literal (the
#     Workflow loader requires it first) and the literal is pure (no calls,
#     no spread, no interpolation);
#   - meta.phases names exactly the phases the script uses, whatever quote
#     style is used;
#   - the governance rules are encoded (one issue per PR, structured PR
#     lookup, CI is a gate, codex verdict is structured, codex=off never
#     fakes a [codex] line, bounded fix rounds, the issue's result contract,
#     no merge of any kind inside a template);
#   - the fan-out validates its items and delegates to pr-loop;
#   - research-verify (issue #220: agy researches, claude and codex verify)
#     keeps its four phases, validates its args, never substitutes another
#     model's answer when agy fails, and never writes a [codex] line itself.
#     Unlike the other two templates it is also EXECUTED: the test image
#     carries node, and test/unit/fixture/workflow_run.mjs runs the template
#     with stand-in agents, so arg rejection, shell quoting of repoDir /
#     repo (every shell step is really run against a hostile path) and the
#     fail-closed Verify / Synthesize / Record flow are proven, not grepped.
#     The stand-in agent fails closed (a failing shell step returns null,
#     never the canned reply), and a matrix of failing stages x failure
#     kinds (non-zero exit, empty, malformed) proves nothing is recorded
#     (issue #225).
#     Issue #223: the Record carries only codex's final answer (a matrix of
#     real transcript shapes) and no local absolute path in any form.
#   This spec is a REQUIRED unit spec of test.sh, so it cannot be deleted
#   silently.

load ../helper/common

setup() {
    export WORKFLOW_JOB_REPLIES='1'
    WF_DIR="${REPO_ROOT}/.claude/workflows"
    PR_LOOP="${WF_DIR}/pr-loop.js"
    FANOUT="${WF_DIR}/milestone-fanout.js"
    RESEARCH="${WF_DIR}/research-verify.js"
    WORK="${BATS_TEST_TMPDIR}/work"
}

# Textual guard for the templates' literal agent options. Fail closed if
# a call no longer ends with the expected options object.
_workflow_agent_types() {
    awk '
        FNR == 1 {
            if (start) {
                printf "%s:%d: missing explicit agentType\n", file, start
                failed = 1
                start = 0
            }
            file = FILENAME
        }
        /(^|[^[:alnum:]_$])agent[[:space:]]*\(/ {
            if (start) {
                printf "%s:%d: missing explicit agentType\n", FILENAME, start
                failed = 1
            }
            start = FNR
            call = ""
        }
        start { call = call " " $0 }
        start && /\}\)[[:space:]]*$/ {
            options = call
            if (!sub(/^.*,[[:space:]]*\{[[:space:]]*label:/, "label:", options) ||
                options !~ /agentType:[[:space:]]*['\''"]general-purpose['\''"]/) {
                printf "%s:%d: missing explicit agentType\n", FILENAME, start
                failed = 1
            }
            start = 0
        }
        END {
            if (start) {
                printf "%s:%d: missing explicit agentType\n", FILENAME, start
                failed = 1
            }
            exit failed
        }
    ' "$@"
}

@test "every workflow agent call specifies general-purpose agentType (#355)" {
    local fixture="${BATS_TEST_TMPDIR}/missing-single-line.js"
    printf '%s\n' "await agent('fixture', prompt, { label: 'fixture' })" > "${fixture}"
    run _workflow_agent_types "${fixture}"
    assert_failure
    assert_output "${fixture}:1: missing explicit agentType"

    fixture="${BATS_TEST_TMPDIR}/missing-multi-line.js"
    cat > "${fixture}" <<'JS'
// The diagnostic points to the call, not its options or closing line.

await agent('fixture', prompt, {
    label: 'fixture',
    phase: 'Fixture'
})
JS
    run _workflow_agent_types "${fixture}"
    assert_failure
    assert_output "${fixture}:3: missing explicit agentType"

    fixture="${BATS_TEST_TMPDIR}/explicit-type.js"
    printf '%s\n' "await agent('fixture', prompt, { label: 'fixture', agentType: 'general-purpose' })" > "${fixture}"
    run _workflow_agent_types "${fixture}"
    assert_success
    assert_output ""

    fixture="${BATS_TEST_TMPDIR}/non-label-options.js"
    printf '%s\n' "await agent('fixture', prompt, { agentType: 'general-purpose' })" > "${fixture}"
    run _workflow_agent_types "${fixture}"
    assert_failure
    assert_output "${fixture}:1: missing explicit agentType"

    fixture="${BATS_TEST_TMPDIR}/variable-options.js"
    printf '%s\n' "const options = { label: 'fixture', agentType: 'general-purpose' }" \
        "await agent('fixture', prompt, options)" > "${fixture}"
    run _workflow_agent_types "${fixture}"
    assert_failure
    assert_output "${fixture}:2: missing explicit agentType"

    run _workflow_agent_types "${WF_DIR}"/*.js
    assert_success
    assert_output ""
}

@test "workflows keep worktrees and scratch outside the repo checkout" {
    run _pl_run
    assert_success
    run jq -cr '[
        (.calls[] | select(.role | startswith("implement:")) | .prompt | contains("/.worktree/n")),
        (.calls[] | select(.role | startswith("implement:")) | .prompt | contains("/.worktree/.scratch/n"))
    ]' <<<"${output}"
    assert_output '[true,true]'

    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    assert_success
    run jq -cr '[
        (.calls[] | select(.role | startswith("agy:")) | .prompt | contains("/.worktree/.scratch/research-7-0123456789abcdef")),
        (.calls[] | select(.role | startswith("agy:")) | .prompt | contains("[ -z \"$before\" ] && mkdir -p")),
        (.calls[-1].prompt | contains("git -C '\''/w'\'' status --porcelain --untracked-files=all -- .")),
        (.calls[-1].prompt | contains(":(exclude)") | not)
    ]' <<<"${output}"
    assert_output '[true,true,true,true]'
}

# Issue #1098: codex-cli rejects a non-normalized -C/-o path, so every path
# derived from repoDir is normalized whatever spelling repoDir arrives in.
_wf_repo_dir_spellings() { printf '%s\n' /a/b/src /a/b/src/ /a/./b/src /a//b/src /a/b/x/../src; }

@test "pr-loop (node): any repoDir spelling yields normalized worktree, scratch and codex paths (#1098)" {
    local dir json
    while IFS= read -r dir; do
        run _pl_run "$(jq -cn --arg d "${dir}" '{repoDir:$d}')"
        assert_success
        json="${output}"
        run jq -cr '.calls[] | select(.role | startswith("implement:")) | .prompt | [
            contains("cd /a/b/src && if [ ! -e '\''/a/b/.worktree/n'\'' ]; then git fetch origin && git worktree add -b b /a/b/.worktree/n origin/main"),
            contains("codex exec --skip-git-repo-check -C '\''/a/b/.worktree/n'\'' -o '\''/a/b/.worktree/.scratch/n/implement.md'\''"),
            contains("codex exec resume --skip-git-repo-check -o '\''/a/b/.worktree/.scratch/n/implement.md'\''"),
            (contains("/../") or contains("/./") or contains("/a//") or contains("src//") | not)]' <<<"${json}"
        assert_output '[true,true,true,true]'
    done < <(_wf_repo_dir_spellings)
}

# The meta block of $1: from the first line to its closing "}" line.
_meta_block() {
    sed -n '1,/^}$/p' "$1"
}

# Phase titles named in meta.phases of $1 (single or double quoted).
_meta_phases() {
    _meta_block "$1" | grep -oE "title: *['\"][^'\"]*['\"]" | sed -E "s/title: *['\"]//; s/['\"]$//"
}

# Phase titles used by phase() calls or {phase: ...} options in $1, any
# quote style; a template literal or a variable there is reported as
# DYNAMIC so the diff fails loudly instead of hiding a phase.
_used_phases() {
    {
        grep -oE "phase\(['\"][^'\"]*['\"]\)" "$1" | sed -E "s/phase\(['\"]//; s/['\"]\)//"
        grep -oE "phase: *['\"][^'\"]*['\"]" "$1" | sed -E "s/phase: *['\"]//; s/['\"]$//"
        grep -oE "phase\([^'\"]" "$1" | sed 's/.*/DYNAMIC/'
        grep -oE "phase: *[^'\" ]" "$1" | sed 's/.*/DYNAMIC/'
    } | sort -u
}

@test "both workflow templates exist under .claude/workflows/" {
    [[ -f "${PR_LOOP}" ]]
    [[ -f "${FANOUT}" ]]
}

@test "each template STARTS with the export const meta literal (loader contract), nothing before it" {
    for f in "${PR_LOOP}" "${FANOUT}"; do
        run head -n1 "$f"
        assert_output "export const meta = {"
    done
}

# The meta block with every quoted string literal blanked out, so that only
# structural characters remain (a "(" left over is a call, "..." a spread).
_meta_skeleton() {
    _meta_block "$1" | sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g"
}

@test "the meta literal is pure: name, description, phases present; no calls, spread, or interpolation inside" {
    for f in "${PR_LOOP}" "${FANOUT}"; do
        run _meta_block "$f"
        assert_output --partial "name: '"
        assert_output --partial "description: '"
        assert_output --partial "phases: ["
        run _meta_skeleton "$f"
        refute_output --partial "("
        refute_output --partial "..."
        refute_output --partial "\${"
        refute_output --partial "\`"
    done
}

@test "pr-loop: phases used == phases declared in meta (any quote style; dynamic phase names fail)" {
    run bash -c "diff <($(declare -f _meta_block _meta_phases); _meta_phases '${PR_LOOP}' | sort -u) <($(declare -f _used_phases); _used_phases '${PR_LOOP}')"
    assert_success
    assert_output ""
}

@test "milestone-fanout: phases used == phases declared in meta" {
    run bash -c "diff <($(declare -f _meta_block _meta_phases); _meta_phases '${FANOUT}' | sort -u) <($(declare -f _used_phases); _used_phases '${FANOUT}')"
    assert_success
    assert_output ""
}

@test "pr-loop requires repo, repoDir, issue, branch, name and task; codex only on|off; maxRounds a non-negative integer" {
    run grep -c "for (const k of \['repo', 'repoDir', 'issue', 'branch', 'name', 'task'\])" "${PR_LOOP}"
    assert_output "1"
    run grep -c "codexArg !== 'on' && codexArg !== 'off'" "${PR_LOOP}"
    assert_output "1"
    run grep -c "Number.isInteger(MAX) || MAX < 0" "${PR_LOOP}"
    assert_output "1"
}

@test "pr-loop closes exactly one issue and locates the PR by branch with a structured schema, not by parsing prose" {
    local mode
    for mode in full light; do
        run _pl_run "{\"mode\":\"${mode}\"}"
        assert_success
        run jq -cr '[(.calls | map(select(.role | startswith("locate:"))) | length), (.calls[] | select(.role | startswith("locate:")) | .schema.required), ([.calls[].prompt | scan("Closes #283")] | length)]' <<<"${output}"
        assert_output '[1,["pr","sha"],1]'
    done
}

# Run through the workflow, not its wording: ciState comes from ciAt, so a
# red CI reports red for the head CI judged (#815).
@test "pr-loop treats CI as a gate: a red result returns ciState red before codex and after every fix" {
    run grep -c "ci.state !== 'green'" "${PR_LOOP}"
    assert_output "2"
    run _pl_804_run '{}' '{"ci:":{"state":"red","sha":"abc","detail":"red"}}'
    assert_success
    run jq -e '.error == null and .result.sha == "abc" and .result.ciState == "red" and .result.codexVerdict == "skipped"' <<<"${output}"
    assert_success
    run _pl_769_defect_run '{"implementer":"claude","maxRounds":1}' \
        '{"ci:":[{"state":"green","sha":"abc","detail":""},{"state":"red","sha":"def","detail":"red"}]}'
    assert_success
    run jq -e '.error == null and .result.sha == "def" and .result.ciState == "red" and .result.codexVerdict == "blocked"' <<<"${output}"
    assert_success
}

@test "pr-loop (node): explicit full preserves the default structured review contract (#310)" {
    local default
    default="$(_pl_run '{}' | jq -c 'walk(if type == "string" then gsub("-[0-9]{13}-"; "-CLOCK-") else . end)')"
    local full
    full="$(_pl_run '{"mode":"full"}')"
    run jq -c 'walk(if type == "string" then gsub("-[0-9]{13}-"; "-CLOCK-") else . end)' <<<"${full}"
    assert_success
    assert_output "${default}"
    output="${full}"
    run jq -cr '[.error, .result.reviewVerdict, (.calls[] | select(.role | startswith("review:")) | .schema.properties.verdict.enum)]' <<<"${output}"
    assert_output '[null,"mergeable",["mergeable","blocked","no-output"]]'
}

@test "pr-loop (node): full stops without fixes when review returns no-output (#310)" {
    local mode implementer
    for mode in '{}' '{"mode":"full"}'; do
        for implementer in codex claude; do
            run _pl_run "$(jq -cn --argjson mode "${mode}" --arg i "${implementer}" '$mode + {implementer:$i}')" \
                '{"verdict":"no-output","defects":[],"limitations":[],"answer":"","suggestions":[]}'
            assert_success
            run jq -cr '[.error, (.result.codexVerdict != "mergeable"), (.result.blockingLeft | length > 0), ([.calls[] | select(.role | test("^(fix:|codex-fix:)"))] | length), .result.rounds]' <<<"${output}"
            assert_output '[null,true,true,0,0]'
        done
    done
}

@test "pr-loop (node): full stops without fixes when review returns null (#310)" {
    local mode implementer
    for mode in '{}' '{"mode":"full"}'; do
        for implementer in codex claude; do
            run _pl_run "$(jq -cn --argjson mode "${mode}" --arg i "${implementer}" '$mode + {implementer:$i}')" 'null'
            assert_success
            run jq -cr '[.error, (.result.codexVerdict != "mergeable"), (.result.blockingLeft | length > 0), ([.calls[] | select(.role | test("^(fix:|codex-fix:)"))] | length), .result.rounds]' <<<"${output}"
            assert_output '[null,true,true,0,0]'
        done
    done
}

@test "pr-loop codex=off path posts the quota note and never fabricates a [codex] line" {
    run grep -c 'codex 暫停中(配額)' "${PR_LOOP}"
    assert [ "${output}" -ge 1 ]
    run grep -c 'Never write a "\[codex\]" line yourself' "${PR_LOOP}"
    assert_output "1"
}

@test "pr-loop bounds Fix rounds by maxRounds and feeds the prior verdict back to codex" {
    run grep -c "if (fixes >= MAX) break" "${PR_LOOP}"
    assert_output "1"
    run grep -c '你上一輪的判定逐字如下' "${PR_LOOP}"
    assert_output "1"
}

@test "pr-loop codex step pastes the issue's ## 範圍 section verbatim and blocks only on in-scope problems (issue #238)" {
    # the section is cut from the issue body by the shell, not retyped by the agent
    run grep -c "awk '/^## 範圍/{f=1;print;next} f&&/^## /{exit} f' > scope-r" "${PR_LOOP}"
    assert_output "1"
    # an issue without the section says so explicitly in the prompt
    run grep -c "issue 未定範圍" "${PR_LOOP}"
    assert [ "${output}" -ge 1 ]
    # the placeholder is written into the prompt and replaced by the file verbatim
    run grep -cF '逐字如下:\n@@SCOPE@@\n' "${PR_LOOP}"
    assert_output "1"
    run grep -cF "'\$0 == \"@@SCOPE@@\" { while ((getline l < f) > 0) print l; next } 1' draft-r" "${PR_LOOP}"
    assert_output "1"
    run grep -c '只有落在上述範圍內的具體問題才可列為阻擋項' "${PR_LOOP}"
    assert_output "1"
}

# Run pr-loop under node with every shell step played (exec) in a fresh
# work dir, up to the first codex round; gh is a stub that prints
# ${BATS_TEST_TMPDIR}/body.md for `issue view --json body` and fails that
# call when ${BATS_TEST_TMPDIR}/gh.fail exists. The work dir is WORK.
_pl_codex_round() {
    local stub="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${stub}" "${WORK}" "${BATS_TEST_TMPDIR}/repo" "${BATS_TEST_TMPDIR}/.worktree/n"
    cat > "${stub}/gh" <<SH
#!/bin/sh
case " \$* " in
    *" issue view "*" --json body "*)
        [ -e "${BATS_TEST_TMPDIR}/gh.fail" ] && exit 1
        cat "${BATS_TEST_TMPDIR}/body.md" ;;
    *" pr view "*" --json body,headRefOid,baseRefOid "*)
        printf '%s\n' '{"body":"fixture","headRefOid":"abc","baseRefOid":"def"}' ;;
    *" pr view "*) echo abc ;;
esac
exit 0
SH
    cat > "${stub}/git" <<'SH'
#!/bin/sh
case "$1" in
    rev-parse) echo abc ;;
    ls-remote) printf 'abc\trefs/heads/b\n' ;;
esac
SH
    printf '#!/bin/sh\nexit 0\n' > "${stub}/just"
    chmod +x "${stub}/just"
    chmod +x "${stub}/gh" "${stub}/git"
    local replies='{"implement:": {"status":"ready","reason":""}, "stage-check:Implement": {"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"}, "stage-check:Fix": {"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"}, "locate:": {"pr": 7, "sha": "abc"}, "ci:": {"state": "green", "sha": "abc", "detail": ""}}'
    (cd "${WORK}" && PATH="${stub}:${PATH}" node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${BATS_TEST_TMPDIR}/repo" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:238,branch:"b",name:"n",task:"t",implementer:"claude"}')" \
        "${replies}" exec)
}

# rc of the played step that writes scope-r1.md.
_pl_scope_rc() { jq -r '[.ran[] | select(.cmd | contains("> scope-r1.md")) | .rc] | first' <<<"$1"; }

_pl_run() {
    local extra="${1:-}"
    [[ -n "${extra}" ]] || extra='{}'
    local replies='{"implement:": {"status":"ready"}, "stage-check:Implement": {"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"}, "locate:": {"pr": 7, "sha": "abc"}, "ci:": {"state": "green", "sha": "abc", "detail": ""}, "review:": {"verdict":"mergeable","defects":[],"limitations":[],"answer":"可合併","suggestions":[]}}'
    if [[ $# -ge 2 ]]; then
        replies="$(jq -c --argjson review "$2" '.["review:"] = $review' <<<"${replies}")"
    fi
    if [[ $# -ge 3 ]]; then
        replies="$(jq -c --argjson record "$3" '.["red-record:"] = $record' <<<"${replies}")"
    fi
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --argjson extra "${extra}" '{runTag:"test-run",repo:"o/r",repoDir:"/work",issue:283,branch:"b",name:"n",task:"t"} + $extra')" \
        "${replies}" "${4:-}"
}

_pl_job_results() {
    local root="${BATS_TEST_TMPDIR}/jobs" args
    mkdir -p "${root}/src" "${root}/.worktree/n" "${root}/bin"
    cat > "${root}/bin/just" <<'SH'
#!/bin/sh
[ "$1" = dev ] && [ "$2" = job ] || exit 1
case "$3" in
    start) exit "${PL_JOB_START_RC:-0}" ;;
    wait) exit "${PL_JOB_WAIT_RC:-0}" ;;
    *) exit 1 ;;
esac
SH
    printf '#!/bin/sh\nprintf "failed run log\\n"\n' > "${root}/bin/gh"
    chmod +x "${root}/bin/just" "${root}/bin/gh"
    args="$(jq -cn --arg d "${root}/src" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:566,branch:"b",name:"n",task:"t",pr:7,codex:"off",implementer:"claude"}')"
    # The post-CI resume check reads the head CI judged: repaired after a repair, else abc.
    local head="${PL_RESUME_HEAD:-repaired}" replies
    replies="$(jq -cn --arg head "${head}" '{"prepare:":{state:"resume"},
        "stage-check:Resume":[{evidence:({status:"",localHead:"abc",remoteHead:"abc",prHead:"abc",errors:""} | tojson)},
            {evidence:({status:"",localHead:$head,remoteHead:$head,prHead:$head,errors:""} | tojson)}],
        "ci:#7repair":{state:"green",sha:"repaired",detail:"repair completed"},"ci:":{state:"green",sha:"abc",detail:"checks passed"}}')"
    PATH="${root}/bin:${PATH}" node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" "${args}" \
        "${replies}" exec-job-results
}

@test "pr-loop CI check job rc 1 reads the failed log and enters repair (#566)" {
    export PL_JOB_WAIT_RC=1
    run _pl_job_results
    assert_success
    printf '# job result: %s\n' "$(jq -c '{result,error,ran}' <<<"${output}")" >&3
    run jq -e '.error == null and .result.ciState == "green" and .result.sha == "repaired" and
        ([.ran[] | select(.cmd | startswith("gh run view 42 "))] | length == 1)' <<<"${output}"
    assert_success
    assert_output "true"

    local rc
    for rc in 2 124; do
        export PL_JOB_WAIT_RC="${rc}"
        run _pl_job_results
        assert_success
        run jq -e --argjson rc "${rc}" '.error == null and .result.ciState == "red" and
            ([.ran[] | select(.cmd | startswith("gh run view "))] | length == 0) and
            ([.ran[] | select(.cmd | contains("just dev job wait"))] | length == (if $rc == 124 then 6 else 1 end))' <<<"${output}"
        assert_success
    done

    export PL_JOB_START_RC=1 PL_JOB_WAIT_RC=0
    run _pl_job_results
    assert_success
    run jq -e '.result.ciState == "red" and (.ran | length == 1)' <<<"${output}"
    assert_success

    export PL_JOB_START_RC=0 PL_RESUME_HEAD=abc
    run _pl_job_results
    assert_success
    run jq -e '.result.ciState == "green" and .result.sha == "abc" and (.ran | length == 2)' <<<"${output}"
    assert_success

    export PL_JOB_KIND=local PL_JOB_WAIT_RC=1 PL_RESUME_HEAD=repaired
    run _pl_job_results
    assert_success
    run jq -e '.result.ciState == "red" and (.ran | length == 2) and .ran[1].rc == 1' <<<"${output}"
    assert_success
}

_pl_blocked_run() {
    local implementer="$1"
    local replies='{"implement:": {"status":"ready","reason":""}, "stage-check:Implement": {"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"}, "stage-check:Fix": {"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"}, "locate:": {"pr": 7, "sha": "abc"}, "ci:": {"state": "green", "sha": "abc", "detail": ""}, "review:": {"verdict":"blocked","defects":["broken"],"limitations":[],"answer":"不可合併","suggestions":[]}}'
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg implementer "${implementer}" '{runTag:"test-run",repo:"o/r",repoDir:"/work",issue:283,branch:"b",name:"n",task:"t",maxRounds:1,implementer:$implementer}')" \
        "${replies}"
}

@test "pr-loop (node): neither implementer path produces attribution instructions" {
    local implementer
    for implementer in codex claude; do
        run _pl_run "{\"implementer\":\"${implementer}\",\"sessionUrl\":\"https://example.invalid/session\"}"
        assert_success
        run jq -e '[.calls[].prompt | test("Co-Authored-By|Claude-Session|Generated with")] | any | not' <<<"${output}"
        assert_success
        assert_output "true"
    done
}

@test "pr-loop (node): codex is the default implementer and Claude reviews with shared guardrails" {
    run _pl_run
    assert_success
    run jq -cr '[.error, (.calls[] | select(.role | startswith("implement:")) | .prompt | contains("codex exec --skip-git-repo-check -C \u0027/.worktree/n\u0027 -o \u0027/.worktree/.scratch/n/implement.md\u0027 - < \u0027/.worktree/.scratch/n/implement-prompt.md\u0027")), (.calls[] | select(.role | startswith("implement:")) | .prompt | contains("Work ONLY inside /.worktree/n")), (.calls[] | select(.role | startswith("review:")) | .prompt | contains("Run ONE codex re-verification") | not)]' <<<"${output}"
    assert_output '[null,true,true,true]'
}

@test "pr-loop (node): codex wrapper creates the worktree before exec and omits setup from the brief" {
    run _pl_run
    assert_success
    run jq -cr '(.calls[] | select(.role | startswith("implement:")) | .prompt) as $p | (($p | index("git worktree add -b b /.worktree/n origin/main")) < ($p | index("codex exec --skip-git-repo-check -C \u0027/.worktree/n\u0027"))) and (($p | split("brief:\n")[1]) | contains("git worktree add") | not)' <<<"${output}"
    assert_output 'true'
}

@test "pr-loop (node): implementer claude keeps the existing Claude implement and codex review tracks" {
    run _pl_run '{"implementer":"claude"}'
    assert_success
    run jq -cr '[.error, (.calls[] | select(.role | startswith("implement:")) | .prompt | contains("codex exec --skip-git-repo-check -C") | not), (.calls[] | select(.role | startswith("implement:")) | .prompt | contains("Setup: cd /work && if")), (.calls[] | select(.role | startswith("review:")) | .prompt | contains("Run ONE codex re-verification"))]' <<<"${output}"
    assert_output '[null,true,true,true]'
}

@test "pr-loop (node): Fix rounds return to the selected implementer" {
    run _pl_blocked_run codex
    assert_success
    run jq -r '.calls[] | select(.role | startswith("fix:")) | .prompt | contains("codex exec --skip-git-repo-check -C \u0027/.worktree/n\u0027")' <<<"${output}"
    assert_output 'true'

    run _pl_blocked_run claude
    assert_success
    run jq -r '.calls[] | select(.role | startswith("fix:")) | .prompt | contains("codex exec --skip-git-repo-check -C")' <<<"${output}"
    assert_output 'false'
}

@test "pr-loop (node): each implementer loads its TDD instructions for Implement and Fix" {
    run _pl_run
    assert_success
    run jq -cr '.calls[] | select(.role | startswith("implement:")) | (.prompt | split("brief:\n")[1]) | [contains("read .agents/skills/tdd/SKILL.md first and follow it"), contains("issue 驗收 section as the approved behaviour list"), contains("do not ask the maintainer"), contains("each behaviour one test+implementation commit, or an adjacent RED commit then GREEN commit"), contains("Never put a batch of tests in one commit")]' <<<"${output}"
    assert_output '[true,true,true,true,true]'

    run _pl_blocked_run codex
    assert_success
    run jq -cr '.calls[] | select(.role | startswith("fix:")) | (.prompt | split("brief:\n")[1]) | [contains("read .agents/skills/tdd/SKILL.md first and follow it"), contains("issue 驗收 section as the approved behaviour list"), contains("do not ask the maintainer"), contains("each behaviour one test+implementation commit, or an adjacent RED commit then GREEN commit"), contains("Never put a batch of tests in one commit")]' <<<"${output}"
    assert_output '[true,true,true,true,true]'

    run _pl_run '{"implementer":"claude"}'
    assert_success
    run jq -cr '.calls[] | select(.role | startswith("implement:")) | .prompt | [contains("use the Skill tool to load the tdd skill first and follow it"), contains("issue 驗收 section as the approved behaviour list"), contains("do not ask the maintainer"), contains("each behaviour one test+implementation commit, or an adjacent RED commit then GREEN commit"), contains("Never put a batch of tests in one commit")]' <<<"${output}"
    assert_output '[true,true,true,true,true]'

    run _pl_blocked_run claude
    assert_success
    run jq -cr '.calls[] | select(.role | startswith("fix:")) | .prompt | [contains("use the Skill tool to load the tdd skill first and follow it"), contains("issue 驗收 section as the approved behaviour list"), contains("do not ask the maintainer"), contains("each behaviour one test+implementation commit, or an adjacent RED commit then GREEN commit"), contains("Never put a batch of tests in one commit")]' <<<"${output}"
    assert_output '[true,true,true,true,true]'
}

@test "pr-loop (node): Implement and Fix run only slice specs locally, then lint and touched specs before push (#756)" {
    local implementer
    for implementer in codex claude; do
        run _pl_run "{\"implementer\":\"${implementer}\"}"
        assert_success
        run jq -e '[.calls[] | select(.role | startswith("implement:")) | .prompt |
            contains("just test <tier> <spec> [--filter]"),
            (if contains("WORKTOOL_AGENT_ROLE=pr-loop") then contains("Run only slice specs and just test lint") else contains("before pushing run lint and only the touched specs") end),
            contains("a whole tier locally; CI runs every tier"),
            (contains("just test unit, just test integration") | not)] | all' <<<"${output}"
        assert_success
        assert_output "true"

        run _pl_blocked_run "${implementer}"
        assert_success
        run jq -e '[.calls[] | select(.role | startswith("fix:")) | .prompt |
            contains("just test <tier> <spec> [--filter]"),
            (if contains("WORKTOOL_AGENT_ROLE=pr-loop") then contains("Run only slice specs and just test lint") else contains("before pushing run lint and only the touched specs") end),
            contains("a whole tier locally; CI runs every tier"),
            (contains("just test unit, just test integration") | not)] | all' <<<"${output}"
        assert_success
        assert_output "true"
    done
}

@test "doc/workflow.md documents gates as a complete replacement with explicit lint responsibility (#385)" {
    run grep "^| \`gates\` |" "${REPO_ROOT}/doc/workflow.md"
    assert_success
    assert_output --partial '完整取代預設推送前 gate'
    assert_output --partial "呼叫者須自行包含 \`just test lint\`"
    assert_output --partial '僅省略時採用預設'
    assert_output --partial "full 與 light 都是 \`just test lint\` 與改到的 spec"
    refute_output --partial '額外 gate'
}

@test "workflows: custom gates are the only pre-push gate in every role (#385)" {
    local template mode implementer args json
    local gate='just test unit test/unit/workflow_spec.bats'
    local replies='{"implement:":{"status":"ready"},"stage-check:":{"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"},"locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc"},"review:#385:light":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"},"review:":{"verdict":"blocked","defects":["broken"],"limitations":[],"suggestions":[],"answer":"ok"}}'
    for template in "${PR_LOOP}" "${FANOUT}"; do
        for mode in full light; do
            for implementer in codex claude; do
                args="$(jq -cn --arg m "${mode}" --arg i "${implementer}" --arg g "${gate}" --arg d "${REPO_ROOT}" \
                    '{runTag:"test-run",repo:"o/r",repoDir:$d,mode:$m,implementer:$i,maxRounds:1} +
                    {issue:385,branch:"b",name:"n",task:"t",gates:$g}')"
                if [[ "${template}" == "${FANOUT}" ]]; then
                    args="$(jq -c '. + {items:[{issue,branch,name,task,gates}]} | del(.issue,.branch,.name,.task,.gates)' <<<"${args}")"
                fi
                run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${template}" "${args}" "${replies}"
                assert_success
                json="${output}"
                run jq -e --arg g "${gate}" --arg m "${mode}" '
                    .error == null and
                    ([.calls[].prompt | contains("just test changed") or
                        contains("Locally run only just test lint") or
                        contains("before pushing run lint and only the touched specs")] | any | not) and
                    ([.calls[] | select(.role | test("^(implement|fix):")) |
                        .prompt | if contains("WORKTOOL_AGENT_ROLE=pr-loop") then contains("Run only slice specs and just test lint") else contains("before pushing run " + $g) end] | all) and
                    (.calls[] | select(.role | startswith("ci:")) | .prompt | contains($g)) and
                    (if $m == "full" then
                        ([.calls[].role | startswith("fix:")] | any)
                    else ([.calls[].role | startswith("publish:")] | any) end)
                ' <<<"${json}"
                assert_success
            done
        done
    done
}

@test "pr-loop (node): Implement and Fix preserve pushed history except for the commit-email remedy" {
    local implementer
    for implementer in codex claude; do
        run _pl_run "{\"implementer\":\"${implementer}\"}"
        assert_success
        run jq -e '[.calls[] | select(.role | startswith("implement:")) | .prompt |
            contains("Never rewrite pushed commits: no rebase, amend, reset, or force push of pushed history"),
            contains("The only exception is the commit-email remedy from #234: rewrite pushed commits only to fix a non-noreply author, then push with --force-with-lease"),
            contains("Only add new commits; sync with main by merging")] | all' <<<"${output}"
        assert_success
        assert_output "true"

        run _pl_blocked_run "${implementer}"
        assert_success
        run jq -e '[.calls[] | select(.role | startswith("fix:")) | .prompt |
            contains("Never rewrite pushed commits: no rebase, amend, reset, or force push of pushed history"),
            contains("The only exception is the commit-email remedy from #234: rewrite pushed commits only to fix a non-noreply author, then push with --force-with-lease"),
            contains("Only add new commits; sync with main by merging")] | all' <<<"${output}"
        assert_success
        assert_output "true"
    done
}

@test "pr-loop (node): both editors require issue footers in Implement and Fix (#312)" {
    local implementer
    for implementer in codex claude; do
        run _pl_run "{\"implementer\":\"${implementer}\"}"
        assert_success
        run jq -e '[.calls[] | select(.role | startswith("implement:")) | .prompt |
            contains("End the final paragraph of every commit message with Refs: #283"),
            contains("For multiple issues, use one Refs: #<issue> line per issue")] | all' <<<"${output}"
        assert_success
        assert_output 'true'
        run _pl_blocked_run "${implementer}"
        assert_success
        run jq -e '[.calls[] | select(.role | startswith("fix:")) | .prompt |
            contains("End the final paragraph of every commit message with Refs: #283"),
            contains("For multiple issues, use one Refs: #<issue> line per issue"),
            (contains("with no trailer lines") | not)] | all' <<<"${output}"
        assert_success
        assert_output 'true'
    done
}

@test "pr-loop (node): both reviewers block horizontal history and non-behaviour tests" {
    local implementer
    for implementer in codex claude; do
        run _pl_run "{\"implementer\":\"${implementer}\"}"
        assert_success
        run jq -cr '.calls[] | select(.role | startswith("review:")) | .prompt | [contains("commit history is vertical slices"), contains("tests verify behaviour through the public interface"), contains("Structure- or implementation-detail tests are blocking")]' <<<"${output}"
        assert_output '[true,true,true]'
    done
}

# _pl_launch_checks <stem> <role> <run-json> - checks on a codex implement/fix prompt:
# the pinned first launch and same-session continuation (#453), both one
# bounded foreground call with literal quoted paths, and no detaching.
_pl_launch_checks() {
    local s="/.worktree/.scratch/n/$1" wt="/.worktree/n"
    local first="rc=0; WORKTOOL_AGENT_ROLE=pr-loop timeout 570 codex exec --skip-git-repo-check -C '${wt}' -o '${s}.md' - < '${s}-prompt.md' > '${s}.md.log' 2>&1 || rc=\$?; echo \"\$rc\" > '${s}.rc'"
    local again="rc=0; cd '${wt}' && WORKTOOL_AGENT_ROLE=pr-loop timeout 570 codex exec resume --skip-git-repo-check -o '${s}.md' <session-id> - < '${s}-continue.md' >> '${s}.md.log' 2>&1 || rc=\$?; echo \"\$rc\" > '${s}.rc'"
    local role="$2" json="$3"
    jq -c --arg role "${role}" --arg first "${first}" --arg again "${again}" '.calls[] | select(.role | startswith($role)) | .prompt |
        [contains($first), contains($again), contains("Bash tool timeout at its maximum (600000 ms)"),
         (contains("setsid") and contains("nohup") and contains("disown") and contains("trailing &") and
          contains("run_in_background") and contains("bash -c wrapper") and contains("run script")),
         (contains("setsid nohup bash -c") or contains("until [ -s") or contains("<暫存檔>") | not),
         contains("at most 25"), (test("docker ps --filter volume=.*docker stop.*just clean docker") and contains("Never create per-issue tags")), contains("tail -n 80")]' <<<"${json}"
}

@test "pr-loop (node): codex implement and fix run bounded foreground calls that resume the same session (#453)" {
    run _pl_run
    assert_success
    run _pl_launch_checks implement implement: "${output}"
    assert_output '[true,true,true,true,true,true,true,true]'

    run _pl_blocked_run codex
    assert_success
    run _pl_launch_checks fix-r1 fix: "${output}"
    assert_output '[true,true,true,true,true,true,true,true]'
}

@test "pr-loop (node): the codex review launch stays one pinned foreground call and forbids detaching (#453)" {
    run _pl_run '{"implementer":"claude"}'
    assert_success
    run jq -c '.calls[] | select(.role | startswith("review:")) | .prompt |
        [contains("timeout 420 codex exec --skip-git-repo-check \"$(cat prompt-r1.txt)\" > out-r1.txt 2>&1"),
         contains("ONE foreground Bash call with the Bash tool timeout at its maximum (600000 ms)"),
         (contains("setsid") and contains("nohup") and contains("disown") and contains("trailing &") and
          contains("run_in_background") and contains("bash -c wrapper") and contains("run script"))]' <<<"${output}"
    assert_output '[true,true,true]'
}

@test "pr-loop (node): codex implement and fix prompts forbid attribution" {
    run _pl_run
    assert_success
    run jq -cr '.calls[] | select(.role | startswith("implement:")) | [(.prompt | contains("Co-Authored-By") | not), (.prompt | contains("Generated with") | not), (.prompt | contains("[claude] 採納") | not), (.prompt | contains("beyond the task") | not), (.prompt | contains("[codex]"))]' <<<"${output}"
    assert_output '[true,true,true,true,true]'

    run _pl_blocked_run codex
    assert_success
    run jq -cr '.calls[] | select(.role | startswith("fix:")) | [(.prompt | contains("Co-Authored-By") | not), (.prompt | contains("Generated with") | not), (.prompt | contains("beyond the task") | not)]' <<<"${output}"
    assert_output '[true,true,true]'
}

# The codex implementer only works when the repo PreToolUse hooks really fire (#553).
_pl_probe_run() {
    local probe="$1" extra="${2:-{\}}"
    local replies
    replies="$(jq -cn --argjson probe "${probe}" '{"hook-probe:": $probe, "implement:": {"status":"ready","reason":""}, "stage-check:Implement": {"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"}, "stage-check:Fix": {"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"}, "locate:": {"pr": 7, "sha": "abc"}, "ci:": {"state": "green", "sha": "abc", "detail": ""}, "review:": {"verdict":"blocked","defects":["broken"],"limitations":[],"answer":"x","suggestions":[]}}')"
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --argjson extra "${extra}" '{runTag:"test-run",repo:"o/r",repoDir:"/work",issue:283,branch:"b",name:"n",task:"t",implementer:"codex"} + $extra')" \
        "${replies}"
}

@test "pr-loop (node): a refused hook probe lets the codex implementer proceed, probing once before it (#553)" {
    run _pl_probe_run '{"state":"refused","detail":"blocked by hook"}' '{"maxRounds":1}'
    assert_success
    run jq -cr '[.calls[].role | select(startswith("hook-probe:") or startswith("implement:") or startswith("fix:"))] | map(split(":")[0])' <<<"${output}"
    assert_output '["hook-probe","implement","fix"]'
}

@test "pr-loop (node): the hook probe runs a hook-blocked sleep under the pr-loop role, bounded and in the worktree (#553)" {
    run _pl_probe_run '{"state":"refused","detail":"blocked by hook"}'
    assert_success
    run jq -r '.calls[] | select(.role | startswith("hook-probe:")) | .prompt | [contains("WORKTOOL_AGENT_ROLE=pr-loop"), contains("timeout 120 codex exec"), contains("/.worktree/n"), contains("sleep 6"), contains("delegate long gates and all waits to the workflow job stage")] | all' <<<"${output}"
    assert_output 'true'
}

@test "pr-loop (node): a probe the hooks did not refuse fails closed before any codex implement and says to trust the hooks (#553)" {
    run _pl_probe_run '{"state":"passed","detail":"sleep ran"}'
    assert_success
    run jq -cr '[.error, ([.calls[].role | select(startswith("implement:"))] | length), .result.codexVerdict, (.result.blockingLeft | join(" ") | contains("/hooks") and contains("main checkout"))]' <<<"${output}"
    assert_output '[null,0,"blocked",true]'
}

@test "pr-loop (node): a probe error or missing probe result fails closed before any codex implement (#553)" {
    local probe
    for probe in '{"state":"error","detail":"codex failed"}' 'null'; do
        run _pl_probe_run "${probe}"
        assert_success
        run jq -cr '[.error, ([.calls[].role | select(startswith("implement:"))] | length), .result.codexVerdict, (.result.blockingLeft | join(" ") | contains("hook"))]' <<<"${output}"
        assert_output '[null,0,"blocked",true]'
    done
}

@test "pr-loop (node): claude implementer never runs the hook probe (#553)" {
    run _pl_probe_run '{"state":"passed","detail":"x"}' '{"implementer":"claude"}'
    assert_success
    run jq -cr '[.calls[].role | select(startswith("hook-probe:"))] | length' <<<"${output}"
    assert_output '0'
}

@test "pr-loop (node): an invalid implementer value throws a clear error" {
    run _pl_run '{"implementer":"other"}'
    assert_success
    run jq -r '.error' <<<"${output}"
    assert_output 'pr-loop: args.implementer must be "codex" or "claude", got "other"'
}

@test "pr-loop (node): codex quota off rejects codex implementation and does not gate Claude review" {
    run _pl_run '{"implementer":"codex","codex":"off"}'
    assert_success
    run jq -r '.error' <<<"${output}"
    assert_output 'pr-loop: args.codex "off" cannot use implementer "codex"; use implementer: "claude"'

    run _pl_run '{"implementer":"codex","codex":"on"}'
    assert_success
    run jq -cr '[.error, (.calls[] | select(.role | startswith("review:")) | .prompt | contains("Review PR #7") and (contains("Run ONE codex re-verification") | not)), ([.calls[] | select(.role | startswith("nocodex:"))] | length)]' <<<"${output}"
    assert_output '[null,true,0]'
}

@test "pr-loop (node): the scope step cuts the issue's ## 範圍 section out verbatim (issue #238)" {
    printf '## 背景\n\nx\n\n## 範圍\n\n- 擋:a\n- 不擋:b\n\n## Acceptance criteria\n\n- z\n' > "${BATS_TEST_TMPDIR}/body.md"
    run _pl_codex_round
    assert_success
    assert_equal "$(_pl_scope_rc "${output}")" "0"
    run cat "${WORK}/scope-r1.md"
    assert_output "$(printf '## 範圍\n\n- 擋:a\n- 不擋:b\n')"
}

@test "pr-loop (node): an issue without ## 範圍 gets the explicit 'issue 未定範圍' note (issue #238)" {
    printf '## 背景\n\nx\n' > "${BATS_TEST_TMPDIR}/body.md"
    run _pl_codex_round
    assert_success
    assert_equal "$(_pl_scope_rc "${output}")" "0"
    run cat "${WORK}/scope-r1.md"
    assert_output --partial "issue 未定範圍"
}

@test "pr-loop (node): a failed gh issue view fails the scope step and never becomes 'issue 未定範圍' (issue #238)" {
    printf '## 範圍\n\n- 擋:a\n' > "${BATS_TEST_TMPDIR}/body.md"
    touch "${BATS_TEST_TMPDIR}/gh.fail"
    run _pl_codex_round
    assert_success
    refute [ "$(_pl_scope_rc "${output}")" = "0" ]
    refute [ -s "${WORK}/scope-r1.md" ]
    # the prompt tells the agent to stop the round instead of reviewing without the scope
    run jq -r '.calls[] | select(.role | startswith("review:")) | .prompt' <<<"${output}"
    assert_output --partial "讀取 issue #238 失敗,本輪未完成"
}

@test "pr-loop returns the issue #158 result contract: pr, sha, ciState, codexVerdict, rounds" {
    run grep -c "ciState: ciAt(sha), codexVerdict: verdict, rounds: fixes" "${PR_LOOP}"
    assert_output "1"
    run grep -cE "return result\(\{ pr, sha" "${PR_LOOP}"
    assert [ "${output}" -ge 2 ]
}

@test "no template contains a known merge command (gh pr merge, REST/GraphQL merge, push to main, auto-merge)" {
    run grep -nE 'gh pr merge|/merge|mergePullRequest|HEAD:main|git push[^\n]* main|--auto' "${PR_LOOP}" "${FANOUT}"
    assert_failure
    run grep -c 'Never merge a PR' "${PR_LOOP}"
    assert_output "1"
}

@test "no template hardcodes a machine path, a session scratchpad or a session URL; repoDir is required" {
    run grep -nE '/tmp/claude-|/home/[a-z]+/|claude.ai/code/session_' "${PR_LOOP}" "${FANOUT}" "${REPO_ROOT}/doc/workflow.md"
    assert_failure
    run grep -cF "const WORKTREE_ROOT = normPath(\`\${REPO_DIR}/../.worktree\`)" "${PR_LOOP}"
    assert_output "1"
    run grep -c "const REPO_DIR = \(normPath(A.repoDir)\|A.repoDir\)$" "${PR_LOOP}" "${FANOUT}"
    assert_output --partial "pr-loop.js:1"
    assert_output --partial "milestone-fanout.js:1"
    run grep -n 'sessionUrl' "${PR_LOOP}" "${FANOUT}" "${REPO_ROOT}/doc/workflow.md"
    assert_failure 1
    assert_output ""
}

@test "milestone-fanout (node): neither implementer path forwards sessionUrl or produces attribution instructions" {
    local implementer replies
    replies='{"implement:": {"status":"ready","reason":""}, "locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"answer":"可合併","suggestions":[]}}'
    for implementer in codex claude; do
        run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${FANOUT}" \
            "{\"runTag\":\"test-run\",\"repo\":\"o/r\",\"repoDir\":\"${REPO_ROOT}\",\"implementer\":\"${implementer}\",\"sessionUrl\":\"legacy\",\"items\":[{\"issue\":269,\"branch\":\"b\",\"name\":\"n\",\"task\":\"t\"}]}" "${replies}"
        assert_success
        run jq -e '.error == null and (.workflowCalls | length == 1) and (.workflowCalls[0].args | has("sessionUrl") | not) and ([.calls[].prompt | test("Co-Authored-By|Claude-Session|Generated with")] | any | not)' <<<"${output}"
        assert_success
        assert_output "true"
    done
}

@test "milestone-fanout requires repoDir, validates every item, delegates to pr-loop, and logs each result" {
    run grep -c "!A.repo || !A.repoDir" "${FANOUT}"
    assert_output "1"
    run grep -c "for (const k of \['issue', 'branch', 'name', 'task'\])" "${FANOUT}"
    assert_output "1"
    run grep -c "workflow({ scriptPath: SCRIPT }" "${FANOUT}"
    assert_output "1"
    run grep -c 'REPO_DIR}/.claude/workflows/pr-loop.js' "${FANOUT}"
    assert_output "1"
    run grep -c 'item.issue} done:' "${FANOUT}"
    assert_output "1"
}

# Execute the fanout template at the Workflow tool seam, recording child batches.
_fanout_batches() {
    node --input-type=module - "${FANOUT}" "$1" <<'JS'
import { readFileSync } from 'node:fs'
const [path, options] = process.argv.slice(2)
const items = Array.from({ length: 23 }, (_, i) => ({ issue: i + 1, branch: `b${i}`, name: `n${i}`, task: 't' }))
const args = { runTag: 'test-run', repo: 'o/r', repoDir: '/work', items, ...JSON.parse(options) }
const batches = [], children = [], logs = []
const parallel = async fns => {
  batches.push(fns.length)
  return Promise.all(fns.map(fn => fn()))
}
const workflow = async (options, args) => {
  children.push({ options, args })
  await Promise.resolve()
  return { issue: args.issue, pr: args.issue, ciState: 'green', codexVerdict: 'not-run', reviewer: 'claude', reviewVerdict: 'mergeable', reviews: 1, rounds: 0 }
}
const body = readFileSync(path, 'utf8').replace(/^export const meta/m, 'const meta')
const run = new (async () => {}).constructor('args', 'parallel', 'workflow', 'phase', 'log', body)
try {
  const result = await run(args, parallel, workflow, () => {}, message => logs.push(message))
  console.log(JSON.stringify({ result, batches, children, logs, error: null }))
} catch (error) {
  console.log(JSON.stringify({ error: error.message, batches, children }))
}
JS
}

@test "milestone-fanout (node): defaults to ten children per batch and returns every result" {
    run _fanout_batches '{}'
    assert_success
    run jq -e '.error == null and .batches == [10,10,3] and [.result[].issue] == [range(1;24)] and (.children | length == 23) and ([.children[].args.implementer] | all(. == "codex")) and ([.logs[] | select(contains(" done:"))] | length == 23)' <<<"${output}"
    assert_success
    assert_output "true"
}

@test "milestone-fanout (node): honors custom positive concurrency and forwards implementer" {
    local config expected
    for config in 1 4 30; do
        expected=$(jq -cn --argjson n "${config}" '[range(0;23;$n) | [($n), (23 - .)] | min]')
        run _fanout_batches "{\"concurrency\":${config},\"implementer\":\"claude\"}"
        assert_success
        run jq -e --argjson expected "${expected}" '.error == null and .batches == $expected and [.result[].issue] == [range(1;24)] and ([.children[].args.implementer] | all(. == "claude"))' <<<"${output}"
        assert_success
        assert_output "true"
    done
}

@test "milestone-fanout (node): rejects invalid concurrency before starting children" {
    local value
    for value in 1.5 0 -1 '"4"' null true false '[]' '{}' '1e400'; do
        run _fanout_batches "{\"concurrency\":${value}}"
        assert_success
        run jq -e '.error == "milestone-fanout: args.concurrency must be a positive integer" and .batches == [] and .children == []' <<<"${output}"
        assert_success
        assert_output "true"
    done
}

@test "milestone-fanout (node): forwards configured gates and leaves omitted gates unset" {
    local replies
    replies='{"implement:": {"status":"ready","reason":""}, "locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"answer":"可合併","suggestions":[]}}'
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${FANOUT}" \
        "{\"runTag\":\"test-run\",\"repo\":\"o/r\",\"repoDir\":\"${REPO_ROOT}\",\"items\":[{\"issue\":300,\"branch\":\"with-gates\",\"name\":\"with\",\"task\":\"t\",\"gates\":\"just test lint\"},{\"issue\":301,\"branch\":\"without-gates\",\"name\":\"without\",\"task\":\"t\"}]}" "${replies}"
    assert_success
    run jq -e '.error == null and (.workflowCalls | length == 2) and .workflowCalls[0].args.gates == "just test lint" and (.workflowCalls[1].args | has("gates") | not)' <<<"${output}"
    assert_success
    assert_output "true"
}

# Run research-verify under node (test/unit/fixture/workflow_run.mjs) with
# args $1 and agent replies $2; $3 = exec plays each agent's shell steps.
_rv_run() {
    if [[ "${3:-}" == exec ]]; then
        _rv_model_fixture "$1"
    fi
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${RESEARCH}" "$1" "$2" ${3:+"$3"}
}

# Install the real resolver in a throwaway checkout and let old agy stubs
# keep modelling research, while discovery has its own configurable output.
_rv_model_fixture() {
    local dir stub="${BATS_TEST_TMPDIR}/bin"
    dir="$(jq -r '.repoDir' <<<"$1")"
    [[ "${dir}" == "${BATS_TEST_TMPDIR}/"* && -d "${dir}/.git" ]] || return 1
    mkdir -p "${dir}/.agents/script/research" "${dir}/lib"
    cp "${REPO_ROOT}/.agents/script/research/agy-model.sh" "${dir}/.agents/script/research/"
    cp "${REPO_ROOT}/lib/log.sh" "${dir}/lib/"
    printf '\n/.agents/\n/lib/\n' >> "${dir}/.git/info/exclude"
    [[ -f "${stub}/agy" ]] || return 0
    if grep -qF 'RV_MODEL_LIST' "${stub}/agy"; then
        return 0
    fi
    mv "${stub}/agy" "${stub}/agy-research"
    cat > "${stub}/agy" <<'SH'
#!/bin/sh
if [ "$1" = models ]; then
    if [ -n "${RV_MODEL_LIST:-}" ]; then
        cat "$RV_MODEL_LIST"
        exit "${RV_MODELS_RC:-0}"
    fi
    printf 'gemini-3.10-flash-high\tGemini 3.10 Flash (High)\n'
    exit 0
fi
exec "$(dirname "$0")/agy-research" "$@"
SH
    chmod +x "${stub}/agy"
}

@test "research-verify (node): any repoDir spelling yields a normalized scratch for agy and codex (#1098)" {
    local dir
    while IFS= read -r dir; do
        run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)"
        assert_success
        run jq -cr '[(.calls[] | select(.role | test("^(agy|codex-verify):")) | .prompt | [
            contains("cd '\''/a/b/.worktree/.scratch/research-7-0123456789abcdef'\''"),
            (contains("/../") or contains("/./") or contains("/a//") or contains("src//") | not)])]' <<<"${output}"
        assert_output '[[true,true],[true,true]]'
    done < <(_wf_repo_dir_spellings)
    run _wf_same_norm_path "${RESEARCH}"
    assert_success
}

@test "research-verify resolves a fresh model before each agy research call" {
    local dir="${BATS_TEST_TMPDIR}/repo" json cmd
    local newest_list="${BATS_TEST_TMPDIR}/models"
    _rv_stubs
    _rv_stub agy 'printf "%s\n" "$@" > agy.args; echo "1. claim [official https://x]"'
    git init -q "${dir}"
    printf 'gemini-3.10-flash-high\tGemini 3.10 Flash (High)\n' > "${newest_list}"
    RV_MODEL_LIST="${newest_list}" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    json="${output}"
    run jq -r '.result.status' <<<"${json}"
    assert_output recorded
    run grep -A1 -x -- --model "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/agy.args"
    assert_output "$(printf '%s\n' --model gemini-3.10-flash-high)"
    printf 'gemini-3.11-flash-high\tGemini 3.11 Flash (High)\n' > "${newest_list}"
    cmd="$(jq -r '.ran[].cmd | select(contains("timeout 960 agy"))' <<<"${json}")"
    RV_MODEL_LIST="${newest_list}" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run bash -c "${cmd}"
    assert_success
    run grep -A1 -x -- --model "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/agy.args"
    assert_output "$(printf '%s\n' --model gemini-3.11-flash-high)"
}

@test "research-verify reports discovery failure without invoking agy research" {
    local dir="${BATS_TEST_TMPDIR}/repo"
    local failed_list="${BATS_TEST_TMPDIR}/models"
    _rv_stubs
    _rv_stub agy 'echo called > agy-called; echo "1. claim [official https://x]"'
    git init -q "${dir}"
    printf 'gemini-3.10-flash-high\tGemini 3.10 Flash (High)\n' > "${failed_list}"
    RV_MODEL_LIST="${failed_list}" RV_MODELS_RC=7 PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    run jq -r '.result.status, (.calls | length)' <<<"${output}"
    assert_output "$(printf '%s\n' agy-failed 2)"
    assert [ ! -e "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/agy-called" ]
    assert [ ! -e "${BATS_TEST_TMPDIR}/gh.calls" ]
}

@test "research-verify records the resolved model in the research comment" {
    local dir="${BATS_TEST_TMPDIR}/repo"
    _rv_stubs
    git init -q "${dir}"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    run jq -r '.result.status' <<<"${output}"
    assert_output recorded
    run grep -A1 -x 'agy 實際使用模型:' "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/body-1.md"
    assert_output "$(printf '%s\n' 'agy 實際使用模型:' gemini-3.10-flash-high)"
}

# Agent replies of a run where every step succeeds.
_rv_ok_replies() {
    cat <<'JSON'
{"nonce:": {"nonce": "0123456789abcdef"},
 "agy:": {"status": "ok", "attempts": 1, "detail": "agy.md 10 bytes"},
 "claude-verify:": {"claims": [{"claim": "c1", "verdict": "supported", "basis": "b1"}]},
 "codex-verify:": {"status": "ok", "detail": "codex.md 9 bytes"},
 "synthesize:": {"verified": ["v1"], "refuted": [], "disagreements": [], "needsExperiment": [], "recommendation": "r1", "parameters": []},
 "record:": {"url": "https://github.com/o/r/issues/7#issuecomment-1"},
 "repo-check:": {"extra": []}}
JSON
}

# $1 with the reply of label prefix $2 replaced by JSON $3.
_rv_with() {
    jq -c --arg k "$2" --argjson v "$3" '.[$k] = $v' <<<"$1"
}

@test "research-verify #311: agy brief prioritizes Ubuntu Canonical and ROS precedents" {
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    assert_success
    run jq -r '.calls[] | select(.role | startswith("agy:")) | .prompt' <<<"${output}"
    assert_output --partial '前例優先順序:先找 Ubuntu／Canonical 與 ROS 生態系，其他大型 repo 僅作補充'
}

@test "research-verify #311: codex opens every source and preserves its verification verbatim" {
    local dir="${BATS_TEST_TMPDIR}/repo" scratch json
    scratch="${dir}/../.worktree/.scratch/research-7-0123456789abcdef"
    _rv_stubs
    _rv_stub codex 'cat > codex-input.txt; printf "codex\n[codex] 1. 來源支持主張 [官方文件 https://example.org/one]\n2. 來源不可讀，無法確認 [原始碼 https://example.org/two]\ntokens used\n5\n"'
    git init -q "${dir}"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    json="${output}"
    run jq -r '.result.status' <<<"${json}"
    assert_output recorded
    run cat "${scratch}/codex-prompt.txt"
    assert_output --partial '逐條開啟每個主張所引用的一手來源'
    assert_output --partial '每條記錄來源是否支持主張'
    assert_output --partial '來源不可讀或無法判定時標「無法確認」'
    run _rv_codex_section "${scratch}/body-1.md"
    assert_output "$(printf '%s\n' '[codex] 1. 來源支持主張 [官方文件 https://example.org/one]' '2. 來源不可讀，無法確認 [原始碼 https://example.org/two]')"
}

@test "research-verify #311: claude samples sources after codex verification" {
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    assert_success
    local json="${output}"
    run jq -r '[.calls[].role | select(startswith("codex-verify:") or startswith("claude-verify:"))] | .[]' <<<"${json}"
    assert_output "$(printf '%s\n' 'codex-verify:#7' 'claude-verify:#7')"
    run jq -r '.calls[] | select(.role | startswith("claude-verify:")) | .prompt' <<<"${json}"
    assert_output --partial 'Read codex'
    assert_output --partial 'Sample a subset of cited primary sources'
    assert_output --partial 'at least one'
    refute_output --partial 'For EVERY numbered claim'
}

@test "research-verify #311: unresolved disagreements record both bases without choosing a side" {
    local dir="${BATS_TEST_TMPDIR}/repo" replies json
    _rv_stubs
    git init -q "${dir}"
    replies="$(_rv_with "$(_rv_ok_replies)" 'synthesize:' '{"verified":[],"refuted":[],"disagreements":[{"claim":"c1 無法由來源判定","codexBasis":"codex: 官方文件未說明 https://example.org/one","claudeBasis":"claude: 原始碼不足以判定 https://example.org/two"}],"needsExperiment":[],"recommendation":"保留分歧，等待可判定的一手來源","parameters":[]}')"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "${replies}" exec
    assert_success
    json="${output}"
    run jq -r '.result.status' <<<"${json}"
    assert_output recorded
    run jq -r '.calls[] | select(.role | startswith("synthesize:")) | .prompt' <<<"${json}"
    assert_output --partial 'disagreements'
    assert_output --partial 'Never choose a side'
    refute_output --partial 'a claim any verifier refutes goes to'
    run cat "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/body-1.md"
    assert_output --partial '### 分歧（不選邊）'
    assert_output --partial 'c1 無法由來源判定'
    assert_output --partial 'codex: 官方文件未說明 https://example.org/one'
    assert_output --partial 'claude: 原始碼不足以判定 https://example.org/two'
}

@test "research-verify exists, STARTS with the meta literal, and the literal is pure" {
    [[ -f "${RESEARCH}" ]]
    run head -n1 "${RESEARCH}"
    assert_output "export const meta = {"
    run _meta_block "${RESEARCH}"
    assert_output --partial "name: 'research-verify'"
    assert_output --partial "description: '"
    assert_output --partial "phases: ["
    run _meta_skeleton "${RESEARCH}"
    refute_output --partial "("
    refute_output --partial "..."
    refute_output --partial "\${"
    refute_output --partial "\`"
}

@test "research-verify declares exactly Research, Verify, Synthesize, Record and uses exactly those" {
    run _meta_phases "${RESEARCH}"
    assert_output "$(printf '%s\n' Research Verify Synthesize Record)"
    run bash -c "diff <($(declare -f _meta_block _meta_phases); _meta_phases '${RESEARCH}' | sort -u) <($(declare -f _used_phases); _used_phases '${RESEARCH}')"
    assert_success
    assert_output ""
}

@test "research-verify requires repo, repoDir, issue, question; validates issue, timeoutMin and sources" {
    run grep -c "for (const k of \['repo', 'repoDir', 'issue', 'question'\])" "${RESEARCH}"
    assert_output "1"
    run grep -c "throw new Error(\`research-verify: args.\\\${k} is required\`)" "${RESEARCH}"
    assert_output "1"
    run grep -c "Number.isInteger(A.issue) || A.issue <= 0" "${RESEARCH}"
    assert_output "1"
    run grep -c "Number.isInteger(TMIN) || TMIN <= 0" "${RESEARCH}"
    assert_output "1"
    # one fail-closed validator per free-form input
    local fn
    for fn in checkQuestion checkContext checkSources checkCommentUrl; do
        run grep -c "^const ${fn} = " "${RESEARCH}"
        assert_output "1"
    done
}

# Run research-verify with the base args plus jq assignment $1; print .error.
_rv_err() {
    _rv_run "$(jq -cn "{repo:\"o/r\",repoDir:\"/w\",issue:7,question:\"q\"} | ${1}")" "$(_rv_ok_replies)" | jq -r '.error'
}

@test "research-verify (node): question must be a non-blank string (missing, object, array, number, empty, whitespace)" {
    local set
    for set in 'del(.question)' '.question = ""'; do
        run _rv_err "${set}"
        assert_output "research-verify: args.question is required"
    done
    for set in '.question = {"a":1}' '.question = ["q"]' '.question = 5' '.question = " \t\n"'; do
        run _rv_err "${set}"
        assert_output --partial "research-verify: args.question must be a non-blank string"
    done
    run _rv_err '.question = "why?"'
    assert_output "null"
}

@test "research-verify (node): context, when given, must be a non-blank string" {
    local set
    for set in '.context = {"a":1}' '.context = ["c"]' '.context = 5' '.context = ""' '.context = "  "' '.context = null'; do
        run _rv_err "${set}"
        assert_output --partial "research-verify: args.context must be a non-blank string when given"
    done
    run _rv_err '.'
    assert_output "null"
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q","context":"ctx-9"}' "$(_rv_ok_replies)"
    run jq -r '.error, ((.calls[] | select(.role | startswith("agy:")) | .prompt) | contains("背景:ctx-9"))' <<<"${output}"
    assert_output "$(printf '%s\n' null true)"
}

@test "research-verify (node): sources must be an array of safe absolute paths (type, empty, relative, control chars)" {
    local set
    for set in '.sources = "/a"' '.sources = {"a":1}' '.sources = 5' '.sources = null'; do
        run _rv_err "${set}"
        assert_output --partial "research-verify: args.sources must be an array of absolute paths"
    done
    for set in '.sources = [5]' '.sources = [""]' '.sources = ["  "]' '.sources = ["rel/x"]' \
               '.sources = ["/ok", "./x"]' '.sources = ["/a\nb"]' '.sources = ["/a`b"]'; do
        run _rv_err "${set}"
        assert_output --partial "must be an absolute path without control characters or backticks"
    done
    run _rv_err '.sources = ["/ok", "./x"]'
    assert_output --partial "research-verify: args.sources[1] "
    run _rv_err '.sources = []'
    assert_output "null"
    run _rv_err '.sources = ["/abs/path with space"]'
    assert_output "null"
}

# The source check command the Research prompt tells the agent to run first.
_rv_src_check() {
    _rv_run "$(jq -cn --args '{repo:"o/r",repoDir:"/w",issue:7,question:"q",sources:$ARGS.positional}' "$@")" "$(_rv_ok_replies)" \
        | jq -r '.calls[] | select(.role | startswith("agy:")) | .prompt' | grep -o 'cd / && for f in [^`]*'
}

@test "research-verify (node): Research checks every source exists and is readable before agy, and says bad-source" {
    local d="${BATS_TEST_TMPDIR}/src" cmd
    mkdir -p "${d}/a dir"
    printf 'x\n' > "${d}/f 1"
    cmd="$(_rv_src_check "${d}/f 1" "${d}/a dir")"
    run bash -c "${cmd}"
    assert_success
    cmd="$(_rv_src_check "${d}/f 1" "${d}/missing")"
    run bash -c "${cmd}"
    assert_failure 3
    assert_output "research-verify: args.sources: not readable: ${d}/missing"
    run _rv_run "$(jq -cn --arg s "${d}/f 1" '{repo:"o/r",repoDir:"/w",issue:7,question:"q",sources:[$s]}')" "$(_rv_ok_replies)"
    run jq -r '.calls[] | select(.role | startswith("agy:")) | .prompt' <<<"${output}"
    assert_output --partial 'return status "bad-source"'
    # no sources: no check step
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    run jq -r '.calls[] | select(.role | startswith("agy:")) | .prompt | contains("cd / && for f in")' <<<"${output}"
    assert_output "false"
}

@test "research-verify (node): an unreadable source fails the source check (checked as an unprivileged user)" {
    local d cmd
    d="$(mktemp -d /tmp/rv-src.XXXXXX)"
    chmod 755 "${d}"
    printf 'x\n' > "${d}/ok"
    printf 'x\n' > "${d}/locked"
    chmod 644 "${d}/ok"
    chmod 000 "${d}/locked"
    local -a as_user=(bash -c)
    if [[ "$(id -u)" -eq 0 ]]; then as_user=(su nobody -s /bin/bash -c); fi
    cmd="$(_rv_src_check "${d}/ok")"
    run "${as_user[@]}" "${cmd}"
    assert_success
    cmd="$(_rv_src_check "${d}/ok" "${d}/locked")"
    run "${as_user[@]}" "${cmd}"
    rm -rf "${d}"
    assert_failure 3
    assert_output --partial "not readable: ${d}/locked"
}

@test "research-verify (node): a bad-source reply stops before agy output is used, with sources-invalid" {
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q","sources":["/x"]}' \
        "$(_rv_with "$(_rv_ok_replies)" 'agy:' '{"status":"bad-source","attempts":0,"detail":"not readable: /x"}')"
    assert_success
    run jq -r '.result.status, .result.detail, (.calls | length)' <<<"${output}"
    assert_output "$(printf '%s\n' sources-invalid 'not readable: /x' 2)"
}

@test "research-verify (node): rejects a repo that is not owner/name and a repoDir that is not a safe absolute path" {
    local bad
    for bad in '"o/r; touch x"' '"o r/x"' '"o/r/x"' '"-o/r"' '42' '"o/r\n"'; do
        run _rv_run "{\"repo\":${bad},\"repoDir\":\"/w\",\"issue\":7,\"question\":\"q\"}" '{}'
        assert_success
        run jq -r '.error' <<<"${output}"
        assert_output --partial "research-verify: args.repo"
    done
    for bad in '"rel/dir"' '"/w\nx"' '"/w\u0060x"' '123'; do
        run _rv_run "{\"repo\":\"o/r\",\"repoDir\":${bad},\"issue\":7,\"question\":\"q\"}" '{}'
        assert_success
        run jq -r '.error' <<<"${output}"
        assert_output --partial "research-verify: args.repoDir"
    done
}

@test "research-verify runs agy headless with a hard timeout and retries once" {
    run grep -cF "timeout \${TMIN * 60 + 60} agy --sandbox --dangerously-skip-permissions -p" "${RESEARCH}"
    assert_output "1"
    run grep -cF -- "--print-timeout \${TMIN}m" "${RESEARCH}"
    assert_output "1"
    run grep -c 'retry ONCE' "${RESEARCH}"
    assert_output "1"
    run grep -c 'UNVERIFIED' "${RESEARCH}"
    assert [ "${output}" -ge 1 ]
}

@test "research-verify: an agy failure returns a structured failure before Verify and never substitutes another answer" {
    run grep -c "schema: AGY_SCHEMA" "${RESEARCH}"
    assert_output "1"
    run grep -c "enum: \['ok', 'failed', 'bad-source'\]" "${RESEARCH}"
    assert_output "1"
    run grep -c "if (!agyOk(res)) return" "${RESEARCH}"
    assert_output "1"
    run grep -c "status: 'agy-failed'" "${RESEARCH}"
    assert_output "1"
    run grep -c 'Never answer the question yourself' "${RESEARCH}"
    assert_output "1"
    # the failure return comes before the first Verify agent
    fail_line="$(grep -n "if (!agyOk(res)) return" "${RESEARCH}" | cut -d: -f1)"
    verify_line="$(grep -n "^phase('Verify')" "${RESEARCH}" | cut -d: -f1)"
    assert [ "${fail_line}" -lt "${verify_line}" ]
}

@test "research-verify verifies with claude samples and codex exec, codex fed the agy text on stdin" {
    run grep -c "schema: CLAIMS_SCHEMA" "${RESEARCH}"
    assert_output "1"
    run grep -c "enum: \['supported', 'refuted', 'unverifiable'\]" "${RESEARCH}"
    assert_output "1"
    run grep -c 'codex exec --skip-git-repo-check' "${RESEARCH}"
    assert_output "1"
    run grep -cE 'cat agy\.md[^|]*\| *timeout [0-9]+ codex exec' "${RESEARCH}"
    assert_output "1"
}

@test "research-verify never writes a [codex] line itself: codex text is copied from its file by the shell" {
    run grep -c 'Never write a "\[codex\]" line yourself' "${RESEARCH}"
    assert [ "${output}" -ge 2 ]
}

@test "research-verify synthesizes a structured conclusion and records comments via --body-file" {
    run grep -c "schema: SYNTH_SCHEMA" "${RESEARCH}"
    assert_output "1"
    for k in verified refuted needsExperiment recommendation parameters; do
        run grep -c "${k}: {" "${RESEARCH}"
        assert_output "1"
    done
    run grep -c 'gh issue comment ' "${RESEARCH}"
    assert [ "${output}" -ge 1 ]
    run grep -c 'COMMENT_LIMIT = 60000' "${RESEARCH}"
    assert_output "1"
}

@test "research-verify keeps its files outside repoDir, hardcodes no machine path, and never merges or pushes" {
    run grep -nE '/tmp/claude-|/home/[a-z]+/|claude.ai/code/session_' "${RESEARCH}"
    assert_failure
    run grep -c "const REPO_DIR = normPath(A.repoDir)$" "${RESEARCH}"
    assert_output "1"
    run grep -cF "const WORKTREE_ROOT = normPath(\`\${REPO_DIR}/../.worktree\`)" "${RESEARCH}"
    assert_output "1"
    run grep -nE 'gh pr merge|/merge|mergePullRequest|HEAD:main|git push|--auto' "${RESEARCH}"
    assert_failure
}

@test "research-verify (node): a repoDir with spaces and shell metacharacters is quoted, never executed, and every step runs" {
    local stub="${BATS_TEST_TMPDIR}/bin" dir scratch
    mkdir -p "${stub}"
    printf '#!/bin/sh\necho "1. agy-claim [官方文件 https://x]"\n' > "${stub}/agy"
    printf '#!/bin/sh\ncat >/dev/null\nprintf "banner\\ncodex\\ncodex-verdict-line\\ntokens used\\n5\\n"\n' > "${stub}/codex"
    cat > "${stub}/gh" <<'SH'
#!/bin/sh
[ "$1 $2" = "issue view" ] && { echo '{"comments":[]}'; exit; }
printf '%s\n' "$@" > "${BATS_TEST_TMPDIR}/gh.args"
echo "https://github.com/o/r/issues/7#issuecomment-1"
SH
    chmod +x "${stub}"/*
    dir="${BATS_TEST_TMPDIR}/dir with space/\$(touch ${BATS_TEST_TMPDIR}/pwned);x'q"
    scratch="${dir}/../.worktree/.scratch/research-7-0123456789abcdef"
    git init -q "${dir}"
    PATH="${stub}:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    local json="${output}"
    run jq -r '.error, .result.status' <<<"${json}"
    assert_output "$(printf '%s\n' null recorded)"
    # repo status before + mkdir (one step), agy, codex run, codex extraction,
    # body build, gh, repo status after: every one ran and passed
    run jq -r '[.ran[].rc] | map(tostring) | join(" ")' <<<"${json}"
    assert_output "0 0 0 0 0 0 0 0"
    [[ -f "${scratch}/status-before.txt" ]]
    [[ -f "${scratch}/repo-extra.txt" && ! -s "${scratch}/repo-extra.txt" ]]
    [[ ! -e "${BATS_TEST_TMPDIR}/pwned" ]]
    [[ -s "${scratch}/agy.md" ]]
    run cat "${scratch}/codex.md"
    assert_output "codex-verdict-line"
    run grep -c '^\[claude\] codex 逐條驗證(原文)$' "${scratch}/body-1.md"
    assert_output "1"
    run cat "${BATS_TEST_TMPDIR}/gh.args"
    assert_output "$(printf '%s\n' issue comment 7 --repo o/r --body-file body-1.md)"
}

# The [codex] section of the Record body $1: the lines between the
# codex header and the agy header, blank edges dropped.
_rv_codex_section() {
    awk '/^\[claude\] codex /{f=1;next} /^\[claude\] agy /{f=0} f' "$1" | sed '/./,$!d; s/^> //'
}

# Run research-verify with every step played (exec) under repoDir $1 and
# args $2 (merged into the base args); codex is a stub that prints
# ${SHAPE}/raw (stdout + stderr of a real run) and, when ${SHAPE}/last
# exists, writes it to the -o (--output-last-message) file. A dir in
# ${RV_OVERRIDE} comes before these stubs in PATH. Leaves the scratch dir
# of issue 7 under $1.
_rv_run_shape() {
    local stub="${BATS_TEST_TMPDIR}/bin"
    git init -q "$1"
    mkdir -p "${stub}"
    printf '#!/bin/sh\necho "1. agy-claim [原始碼 %s/agy-src]"\n' "$1" > "${stub}/agy"
    cat > "${stub}/codex" <<'SH'
#!/bin/sh
cat >/dev/null
o=
while [ $# -gt 0 ]; do [ "$1" = -o ] && o=$2; shift; done
[ -f "${SHAPE}/last" ] && [ -n "${o}" ] && cp "${SHAPE}/last" "${o}"
cat "${SHAPE}/raw"
SH
    cat > "${stub}/gh" <<'SH'
#!/bin/sh
[ "$1 $2" = "issue view" ] && { echo '{"comments":[]}'; exit; }
echo https://github.com/o/r/issues/7#issuecomment-1
SH
    chmod +x "${stub}"/*
    PATH="${RV_OVERRIDE:+${RV_OVERRIDE}:}${stub}:${PATH}" _rv_run "$(jq -cn --arg d "$1" --argjson a "$2" '{repo:"o/r",repoDir:$d,issue:7,question:"q"} + $a')" "$(_rv_ok_replies)" exec
}

@test "research-verify (node): the Record keeps only codex's final answer, whatever shape codex printed" {
    local dir="${BATS_TEST_TMPDIR}/w" name expected
    SHAPE="${BATS_TEST_TMPDIR}/shape"
    export SHAPE
    # name | raw output (printf format) | -o file ('-' = codex wrote none) | expected answer
    while IFS='|' read -r name raw last expected; do
        echo "shape: ${name}"   # names the failing row in the bats report
        rm -rf "${SHAPE}" "${dir}"
        mkdir -p "${SHAPE}" "${dir}/../.worktree/.scratch/research-7-0123456789abcdef"
        # a stale -o file of an earlier run must never be reused
        echo STALE > "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/codex-last.md"
        printf '%b' "${raw}" > "${SHAPE}/raw"
        [[ "${last}" == - ]] || printf '%b' "${last}" > "${SHAPE}/last"
        run _rv_run_shape "${dir}" '{}'
        assert_success
        run jq -r '.result.status' <<<"${output}"
        assert_output recorded
        run _rv_codex_section "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/body-1.md"
        assert_output "$(printf '%b' "${expected}")"
    done <<'EOF'
single|banner\ncodex\nA1\ntokens used\n5\n|-|A1
duplicated|codex\nA1\nA2\ntokens used\n5\nA1\nA2\n|-|A1\nA2
transcript|OpenAI Codex v0\nuser\nthe prompt\ncodex\ncommentary line\nexec\n/usr/bin/bash -lc pwd in /x\n succeeded in 0ms:\n/x\n\ncodex\nA1\nA2\ntokens used\n1,716\nA1\nA2\n|-|A1\nA2
answer first|A1\nReading additional input from stdin...\nuser\np\ncodex\nA1\ntokens used\n9\n|-|A1
tool logs|thinking\nplan\ncodex\nnote\nexec\nls in /x\n succeeded in 0ms:\nf\nexec\ncat f in /x\n exited 1 in 1ms:\nerr\ncodex\nA1\ntokens used\n9\n|-|A1
last message file|codex\njunk\nexec\nls\ncodex\nnot this\ntokens used\n9\nnot this\n|L1\nL2\n|L1\nL2
prose about tokens|codex\nA1\ntokens used by the build\nA2\ntokens used\n9\n|-|A1\ntokens used by the build\nA2
EOF
}

@test "research-verify (node): a codex run with no final answer records nothing (fail closed)" {
    local dir="${BATS_TEST_TMPDIR}/w" name raw scratch
    SHAPE="${BATS_TEST_TMPDIR}/shape"
    export SHAPE
    scratch="${dir}/../.worktree/.scratch/research-7-0123456789abcdef"
    # name | raw output (printf format); codex writes no -o file in any row
    while IFS='|' read -r name raw; do
        echo "shape: ${name}"   # names the failing row in the bats report
        rm -rf "${SHAPE}" "${dir}"
        mkdir -p "${SHAPE}" "${scratch}"
        echo STALE > "${scratch}/codex-last.md"
        printf '%b' "${raw}" > "${SHAPE}/raw"
        run _rv_run_shape "${dir}" '{}'
        assert_success
        # codex.md stays empty, so the body is never built
        [[ -e "${scratch}/codex.md" && ! -s "${scratch}/codex.md" ]]
        [[ ! -e "${scratch}/body.md" ]]
    done <<'EOF'
commentary at EOF|user\np\ncodex\nI will read the files first\n
aborted in a tool call|codex\nlet me check\nexec\nls in /x\n succeeded in 0ms:\nf\n
aborted with an error|codex\nnote\nERROR: stream disconnected before completion\n
boundary after a tool log|codex\nlet me check\nexec\nls in /x\n succeeded in 0ms:\nf\ntokens used\n9\n
answer then aborted commentary|codex\nA1\ntokens used\n9\ncodex\nmore commentary\n
fake boundary in commentary|codex\nnote\ntokens used by the build are listed below\n
fake boundary with a count|codex\nnote\ntokens used: see below\nmore\n
EOF
}

@test "research-verify (node): a failing Record producer or filter leaves no body to post (fail closed)" {
    local dir="${BATS_TEST_TMPDIR}/w" fail="${BATS_TEST_TMPDIR}/fail" name scratch
    local cat_fail scrub_mode raw inputs posted="${BATS_TEST_TMPDIR}/posted"
    SHAPE="${BATS_TEST_TMPDIR}/shape"
    export SHAPE
    scratch="${dir}/../.worktree/.scratch/research-7-0123456789abcdef"
    mkdir -p "${fail}"
    # cat fails on the file named by FAIL_CAT; awk run as the path filter
    # (RV_N set) then misbehaves per SCRUB_MODE: fail = full output, exit 1;
    # empty = no output, exit 0; truncate = first line only, exit 0
    REAL_CAT="$(command -v cat)" REAL_AWK="$(command -v awk)" REAL_HEAD="$(command -v head)"
    export REAL_CAT REAL_AWK REAL_HEAD
    cat > "${fail}/cat" <<'SH'
#!/bin/sh
for a; do [ "$a" = "${FAIL_CAT}" ] && exit 1; done
exec "${REAL_CAT}" "$@"
SH
    cat > "${fail}/awk" <<'SH'
#!/bin/sh
[ -n "${RV_N}" ] || exec "${REAL_AWK}" "$@"
case "${SCRUB_MODE}" in
    fail) "${REAL_AWK}" "$@"; exit 1 ;;
    empty) "${REAL_CAT}" >/dev/null; exit 0 ;;
    truncate) "${REAL_AWK}" "$@" | "${REAL_HEAD}" -n 1; exit 0 ;;
esac
exec "${REAL_AWK}" "$@"
SH
    # codex runs in the scratch dir after the Research reset: it leaves the
    # body.md of an earlier successful build there, as a Record retry in the
    # same scratch dir would find it, then plays the recorded shape
    cat > "${fail}/codex" <<SH
#!/bin/sh
echo STALE-BODY > body.md
touch "${BATS_TEST_TMPDIR}/stale-placed"
exec "${BATS_TEST_TMPDIR}/bin/codex" "\$@"
SH
    # gh posts (records) the --body-file only when that file exists
    cat > "${fail}/gh" <<SH
#!/bin/sh
f=
while [ \$# -gt 0 ]; do [ "\$1" = --body-file ] && f=\$2; shift; done
[ -f "\${f}" ] || exit 1
"${REAL_CAT}" "\${f}" > "${posted}"
echo https://example.invalid/c/1
SH
    chmod +x "${fail}"/*
    # name | FAIL_CAT | SCRUB_MODE | codex raw output (printf format) | inputs all there
    while IFS='|' read -r name cat_fail scrub_mode raw inputs; do
        echo "failure: ${name}"   # names the failing row in the bats report
        rm -rf "${SHAPE}" "${dir}" "${posted}" "${BATS_TEST_TMPDIR}/stale-placed"
        mkdir -p "${SHAPE}" "${scratch}"
        printf '%b' "${raw}" > "${SHAPE}/raw"
        FAIL_CAT="${cat_fail}" SCRUB_MODE="${scrub_mode}" RV_OVERRIDE="${fail}" run _rv_run_shape "${dir}" '{}'
        assert_success
        # the stale body really was there before the Record
        [[ -e "${BATS_TEST_TMPDIR}/stale-placed" ]]
        # either every input was there (only the producer or the filter
        # failed) or codex left no final answer
        if [[ "${inputs}" == y ]]; then
            [[ -s "${scratch}/agy.md" && -s "${scratch}/codex.md" && -s "${scratch}/claude.md" ]]
        else
            [[ ! -s "${scratch}/codex.md" ]]
        fi
        # The body build fails even though the later repo-check may still run.
        run jq -r '[.ran[].rc] | any(. != 0)' <<<"${output}"
        assert_output "true"
        # ... leaves no body.md, stale or partial, for gh to post ...
        [[ ! -e "${scratch}/body.md" ]]
        # ... and gh posts nothing
        [[ ! -e "${posted}" ]]
    done <<'EOF'
path filter fails (non-zero exit)|-|fail|codex\nA1\ntokens used\n9\n|y
path filter prints nothing (empty output)|-|empty|codex\nA1\ntokens used\n9\n|y
codex printed nothing (empty output)|-||\n|n
path filter truncates the body (malformed output)|-|truncate|codex\nA1\ntokens used\n9\n|y
codex stopped before its answer (malformed output)|-||codex\nI will read the files first\n|n
EOF
}

@test "research-verify (node): no local absolute path reaches the Record, in any form" {
    local dir="${BATS_TEST_TMPDIR}/w" src="${BATS_TEST_TMPDIR}/pinned src/distrobox-1.8" ref="${BATS_TEST_TMPDIR}/ref/" body
    SHAPE="${BATS_TEST_TMPDIR}/shape"
    export SHAPE
    mkdir -p "${SHAPE}" "${dir}" "${src}" "${ref}"
    printf 'codex\nignored\ntokens used\n1\n' > "${SHAPE}/raw"
    {
        printf 'repo file %s/script/x.sh:3\n' "${dir}"
        printf 'repo root %s\n' "${dir}"
        printf 'not the repo %s2/k\n' "${dir}"
        printf 'source %s/lib/a.c:10\n' "${src}"
        printf 'slash-ended source %sb.md\n' "${ref}"
        printf 'home /home/alice/.config/x\n'
        printf 'other home /home/bob/proj/y and /Users/carol/z\n'
        printf 'uri file:///home/dave/w\n'
        printf 'session /tmp/claude-1000/-home-eve-ws/scratchpad/q.txt end\n'
        printf 'system /usr/bin/distrobox and /etc/passwd and /dev/null\n'
        printf 'no scheme location:/root/private and host:/srv/x and C:/Temp/y\n'
        printf 'unc \\\\server\\share\\c.txt and \\\\?\\D:\\e\n'
        printf 'mac /private/tmp/x and /var/folders/ab/T/y\n'
        printf 'root /root/.codex/log and ws /workspace/proj\n'
        printf 'wsl /mnt/c/Users/frank/a.txt\n'
        printf 'win C:\\Users\\gina\\b.txt\n'
        printf 'opt [原始碼 /opt/tool/x.c] and uri file:///srv/h\n'
        printf 'kept https://example.com/a/b and a/b and ./c and 1/2 and /\n'
    } > "${SHAPE}/last"
    HOME=/home/alice run _rv_run_shape "${dir}" "$(jq -cn --arg s "${src}" --arg r "${ref}" '{sources:[$s,$r]}')"
    assert_success
    body="${dir}/../.worktree/.scratch/research-7-0123456789abcdef/body-1.md"
    run _rv_codex_section "${body}"
    assert_output "$(printf '%s\n' \
        'repo file script/x.sh:3' \
        'repo root .' \
        'not the repo <path>' \
        'source distrobox-1.8/lib/a.c:10' \
        'slash-ended source ref/b.md' \
        'home ~/.config/x' \
        'other home ~/proj/y and ~/z' \
        'uri file://~/w' \
        'session <tmp> end' \
        'system <path> and <path> and <path>' \
        'no scheme location:<path> and host:<path> and C:<path>' \
        'unc <path> and <path>' \
        'mac <path> and <path>' \
        'root <path> and ws <path>' \
        'wsl <path>' \
        'win <path>' \
        'opt [原始碼 <path>] and uri file://<path>' \
        'kept https://example.com/a/b and a/b and ./c and 1/2 and /')"
    # agy's original is scrubbed the same way
    run grep -c '^1\. agy-claim \[原始碼 \./agy-src\]$' "${body}"
    assert_output "1"
    run grep -cE "/home/|/Users/|/tmp/|/private/|/var/|/root/|/workspace|/mnt/|/opt/|/srv/|/usr/|/etc/|/dev/|server|\\\\Users|${src}|${ref}" "${body}"
    assert_output "0"
    run grep -c 'comment:1/1 -->$' "${body}"
    assert_output "1"
    run grep -c '^\[claude\] agy 原文$' "${body}"
    assert_output "1"
}

@test "research-verify (node): the claude verifier's schema demands at least one claim" {
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    assert_success
    run jq -r '.calls[] | select(.role | startswith("claude-verify:")) | .schema.properties.claims.minItems' <<<"${output}"
    assert_output "1"
}

@test "research-verify (node): an agy failure stops before Verify with agy-failed" {
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_with "$(_rv_ok_replies)" 'agy:' '{"status":"failed","attempts":2,"detail":"d"}')"
    assert_success
    run jq -r '.result.status, (.calls | length)' <<<"${output}"
    assert_output "$(printf '%s\n' agy-failed 2)"
}

@test "research-verify (node): a missing or empty verification fails closed, nothing is synthesized or posted" {
    local ok key val key_val
    ok="$(_rv_ok_replies)"
    for key_val in 'claude-verify:=null' 'claude-verify:={"claims":[]}' 'claude-verify:={}' \
                   'codex-verify:=null' 'codex-verify:={"status":"no-output","detail":"quota"}'; do
        key="${key_val%%=*}"
        val="${key_val#*=}"
        run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_with "${ok}" "${key}" "${val}")"
        assert_success
        run jq -r '.result.status, .result.comment, ([.calls[].role | select(startswith("synthesize:") or startswith("record:"))] | length)' <<<"${output}"
        assert_output "$(printf '%s\n' verify-failed '' 0)"
    done
}

@test "research-verify (node): a failed or malformed synthesis fails closed, nothing is posted" {
    local ok val
    ok="$(_rv_ok_replies)"
    for val in '{"verified":[],"refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[],"disagreements":[{"claim":"c","codexBasis":"b","claudeBasis":"b","extra":"x"}]}' \
               '{"verified":[],"refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[],"disagreements":[{"claim":"c","codexBasis":"b"}]}' \
               '{"verified":[],"refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[],"disagreements":[{"claim":"c","codexBasis":"b","claudeBasis":" "}]}' \
               '{"verified":[],"refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[],"disagreements":[{"claim":"c","claudeBasis":"b"}]}' \
               '{"verified":[],"refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[],"disagreements":[{"claim":"c","codexBasis":"","claudeBasis":"b"}]}' \
               '{"verified":[],"refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[],"disagreements":{}}' \
               'null' '{"verified":[],"refuted":[],"needsExperiment":[],"parameters":[]}' \
               '{"verified":[],"refuted":[],"needsExperiment":[],"recommendation":"","parameters":[]}' \
               '{"verified":"x","refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[]}' \
               '{"verified":[],"refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[]}'; do
        run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_with "${ok}" 'synthesize:' "${val}")"
        assert_success
        run jq -r '.result.status, .result.comment, ([.calls[].role | select(startswith("record:"))] | length)' <<<"${output}"
        assert_output "$(printf '%s\n' synthesize-failed '' 0)"
    done
}

@test "research-verify (node): recorded only with a comment URL, record-failed otherwise" {
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    run jq -r '.result.status, .result.comment' <<<"${output}"
    assert_output "$(printf '%s\n' recorded 'https://github.com/o/r/issues/7#issuecomment-1')"
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_with "$(_rv_ok_replies)" 'record:' '{"url":""}')"
    run jq -r '.result.status' <<<"${output}"
    assert_output "record-failed"
}

# --- codex output: local paths rewritten before posting (#233) ----------------

# Raw codex output citing the repo through every local prefix a run sees:
# $1 = repoDir, $2 = the template's scratch dir, $3 = the worktree (or '').
_codex_raw_with_paths() {
    printf 'banner\ncodex\n'
    printf -- '- %s/tree/lib/log.sh:12\n' "$2"
    [[ -n "$3" ]] && printf -- '- %s/script/x.sh:3\n' "$3"
    printf -- '- %s/doc/a.md:1\n' "$1"
    printf -- '- %s/prompt.txt\n' "$2"
    printf -- '- /elsewhere/scratchpad/tree/lib/y.sh:4\n'
    printf '可合併\ntokens used\n5\n'
}

# The answer _codex_raw_with_paths should become: repo-relative paths.
_codex_rel_answer() {
    printf -- '- lib/log.sh:12\n'
    [[ -n "$1" ]] && printf -- '- script/x.sh:3\n'
    printf -- '- doc/a.md:1\n- <scratch>/prompt.txt\n- lib/y.sh:4\n可合併\n'
}

@test "pr-loop (node): the codex answer is extracted with local paths rewritten repo-relative, and that file is posted" {
    local dir="${BATS_TEST_TMPDIR}/repo dir/\$(touch ${BATS_TEST_TMPDIR}/pwned);x'q" span
    local scratch="${dir%/*}/.worktree/.scratch/n1" wt="${dir%/*}/.worktree/n1"
    local replies='{"implement:": {"status":"ready","reason":""}, "stage-check:Implement": {"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"}, "locate:": {"pr": 9, "sha": "abc"}, "ci:": {"state": "green", "sha": "abc", "detail": ""},
        "review:": {"verdict":"mergeable","defects":[],"limitations":[],"answer":"","suggestions":[]}}'
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${dir}" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:7,branch:"b",name:"n1",task:"t",implementer:"claude"}')" "${replies}"
    assert_success
    local prompt
    prompt="$(jq -r '.calls[] | select(.role | startswith("review:")) | .prompt' <<<"${output}")"
    span="$(jq -rn --arg p "${prompt}" '$p | [match("`(cd [^`]*> answer-r1\\.md)`").captures[0].string][0]')"
    assert [ -n "${span}" ]
    mkdir -p "${scratch}"
    _codex_raw_with_paths "${dir}" "${scratch}" "${wt}" > "${scratch}/out-r1.txt"
    run bash -c "${span}"
    assert_success
    [[ ! -e "${BATS_TEST_TMPDIR}/pwned" ]]
    run cat "${scratch}/answer-r1.md"
    assert_output "$(_codex_rel_answer wt)"
    # The comment posts that file, never the raw output.
    run grep -c 'cat answer-r1.md' <<<"${prompt}"
    assert_output "1"
}

@test "research-verify (node): codex.md has local paths rewritten repo-relative before it is posted" {
    local stub="${BATS_TEST_TMPDIR}/bin" dir scratch
    mkdir -p "${stub}"
    dir="${BATS_TEST_TMPDIR}/dir with space/\$(touch ${BATS_TEST_TMPDIR}/pwned);x'q"
    scratch="${dir%/*}/.worktree/.scratch/research-7-0123456789abcdef"
    git init -q "${dir}"
    mkdir -p "${BATS_TEST_TMPDIR}/raw"
    _codex_raw_with_paths "${dir}" "${scratch}" '' > "${BATS_TEST_TMPDIR}/raw/codex.txt"
    printf '#!/bin/sh\necho "1. agy-claim"\n' > "${stub}/agy"
    printf '#!/bin/sh\ncat >/dev/null\ncat "%s/raw/codex.txt"\n' "${BATS_TEST_TMPDIR}" > "${stub}/codex"
    printf '#!/bin/sh\necho https://example.invalid/c/1\n' > "${stub}/gh"
    chmod +x "${stub}"/*
    PATH="${stub}:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    [[ ! -e "${BATS_TEST_TMPDIR}/pwned" ]]
    run cat "${scratch}/codex.md"
    assert_output "$(_codex_rel_answer '')"
    run grep -c -- "- lib/log.sh:12" "${scratch}/body-1.md"
    assert_output "1"
}

# Write stand-in $1 into the stub bin with shell body $2.
_rv_stub() {
    mkdir -p "${BATS_TEST_TMPDIR}/bin"
    printf '#!/bin/sh\n%s\n' "$2" > "${BATS_TEST_TMPDIR}/bin/$1"
    chmod +x "${BATS_TEST_TMPDIR}/bin/$1"
    [[ "$1" != gh ]] || _gh_builtin_jq "${BATS_TEST_TMPDIR}/bin"
}

# Stand-in agy / codex / gh that succeed; gh logs its args to gh.args and
# appends one line per call to gh.calls, so a repeated call is visible.
_rv_stubs() {
    _rv_stub agy 'echo "1. agy-claim [官方文件 https://x]"'
    _rv_stub codex 'cat >/dev/null; printf "banner\ncodex\ncodex-verdict-line\ntokens used\n5\n"'
    _rv_stub gh "[ \"\$1 \$2\" = 'issue view' ] && { echo '{\"comments\":[]}'; exit; }; printf '%s\n' \"\$*\" >> '${BATS_TEST_TMPDIR}/gh.calls'; printf '%s\n' \"\$@\" > '${BATS_TEST_TMPDIR}/gh.args'; echo 'https://github.com/o/r/issues/7#issuecomment-1'"
}

# Run research-verify (exec, stub tools) with args question $3 (default q),
# where stage $1 fails as kind $2: nonzero = its tool exits non-zero (a
# stage without a tool: the agent itself fails), empty = no output,
# malformed = output of the wrong shape. The record agent returns what gh
# printed. Every other stage succeeds.
_rv_fail_case() {
    local replies dir="${BATS_TEST_TMPDIR}/$1-$2"
    _rv_stubs
    git init -q "${dir}"
    rm -f "${BATS_TEST_TMPDIR}/gh.args" "${BATS_TEST_TMPDIR}/gh.calls"
    replies="$(_rv_with "$(_rv_with "$(_rv_ok_replies)" 'record:' '{"url":"<stdout>"}')" 'nonce:' '{"nonce":"<stdout>"}')"
    case "$1:$2" in
        research:nonzero) _rv_stub agy 'echo "1. c"; exit 3' ;;
        research:empty) _rv_stub agy 'true' ;;
        research:malformed) replies="$(_rv_with "${replies}" 'agy:' '{"status":"ok"}')" ;;
        claude-verify:nonzero) replies="$(_rv_with "${replies}" 'claude-verify:' 'null')" ;;
        claude-verify:empty) replies="$(_rv_with "${replies}" 'claude-verify:' '{"claims":[]}')" ;;
        claude-verify:malformed) replies="$(_rv_with "${replies}" 'claude-verify:' '{"claims":[{"claim":"c1"}]}')" ;;
        codex-verify:nonzero) _rv_stub codex 'cat >/dev/null; printf "codex\nv\n"; exit 1' ;;
        codex-verify:empty) _rv_stub codex 'cat >/dev/null' ;;
        codex-verify:malformed) _rv_stub codex 'cat >/dev/null; echo "no answer marker"' ;;
        synthesize:nonzero) replies="$(_rv_with "${replies}" 'synthesize:' 'null')" ;;
        synthesize:empty) replies="$(_rv_with "${replies}" 'synthesize:' '{}')" ;;
        synthesize:malformed) replies="$(_rv_with "${replies}" 'synthesize:' '{"verified":"x","refuted":[],"needsExperiment":[],"recommendation":"r","parameters":[]}')" ;;
        record:nonzero) _rv_stub gh "printf x > '${BATS_TEST_TMPDIR}/gh.args'; exit 1" ;;
        record:empty) _rv_stub gh "printf x > '${BATS_TEST_TMPDIR}/gh.args'" ;;
        record:malformed) _rv_stub gh "printf x > '${BATS_TEST_TMPDIR}/gh.args'; echo 'unexpected output'" ;;
        ok:ok) ;;
        *) return 99 ;;
    esac
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" _rv_run "$(jq -cn --arg d "${dir}" --arg q "${3:-q}" '{repo:"o/r",repoDir:$d,issue:7,question:$q}')" "${replies}" exec
}

# Stage $1 failing as each kind ends in status $2 with nothing recorded:
# no comment, and gh never runs before the Record stage.
_rv_assert_fails_closed() {
    local kind json
    for kind in nonzero empty malformed; do
        echo "case: $1/${kind}"
        json="$(_rv_fail_case "$1" "${kind}")"
        run jq -r '.error, .result.status, .result.comment' <<<"${json}"
        assert_output "$(printf '%s\n' null "$2" '')"
        if [[ "$1" != record ]]; then
            assert [ ! -e "${BATS_TEST_TMPDIR}/gh.args" ]
        fi
    done
}

@test "research-verify (node, exec): a small research records exactly one unnumbered comment" {
    local body nonce
    run _rv_fail_case ok ok
    assert_success
    nonce="$(jq -r '[.calls[].prompt | scan("research-7-([0-9a-f]{16})") | .[0]][0]' <<<"${output}")"
    body="${BATS_TEST_TMPDIR}/ok-ok/../.worktree/.scratch/research-7-${nonce}/body-1.md"
    run jq -r '.error, .result.status, .result.comment' <<<"${output}"
    assert_output "$(printf '%s\n' null recorded 'https://github.com/o/r/issues/7#issuecomment-1')"
    run grep -c '^issue comment 7 ' "${BATS_TEST_TMPDIR}/gh.calls"
    assert_output "1"
    run wc -l < "${BATS_TEST_TMPDIR}/gh.calls"
    assert_output "1"
    run grep -c '^第 [0-9].*則$' "${body}"
    assert_output "0"
    run grep -c 'comment:1/1 -->$' "${body}"
    assert_output "1"
}

@test "research-verify (node, exec): an over-limit research records bounded comments in conclusion, claims, codex, agy order" {
    local dir="${BATS_TEST_TMPDIR}/long-record" replies json comments
    comments="${BATS_TEST_TMPDIR}/comments"
    _rv_stubs
    _rv_stub agy 'awk '\''BEGIN { printf "1. "; for (i = 0; i < 70000; i++) printf "a"; print " [official https://x]" }'\'''
    _rv_stub codex 'cat >/dev/null; awk '\''BEGIN { print "codex"; for (i = 0; i < 70000; i++) printf "c"; print ""; print "tokens used"; print "5" }'\'''
    _rv_stub gh "if [ \"\$1 \$2\" = 'issue view' ]; then mkdir -p '${comments}'; for f in '${comments}'/*; do [ -f \"\$f\" ] || continue; n=\${f##*/}; jq -Rs --arg url 'https://github.com/o/r/issues/7#issuecomment-'\"\$n\" '{body:.,url:\$url}' < \"\$f\"; done | jq -s '{comments:.}'; exit; fi; mkdir -p '${comments}'; n=\$(find '${comments}' -type f | wc -l); cp \"\$7\" '${comments}/'\$((n + 1)); echo 'https://github.com/o/r/issues/7#issuecomment-'\$((n + 1))"
    git init -q "${dir}"
    replies="$(_rv_with "$(_rv_ok_replies)" 'record:' '{"url":"<stdout>"}')"
    replies="$(_rv_with "${replies}" 'claude-verify:' "$(jq -cn --arg basis "$(printf '%070000d' 0)" '{claims:[{claim:"c1",verdict:"supported",basis:$basis}]}')")"

    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "${replies}" exec
    assert_success
    json="${output}"
    run jq -r '.error, .result.status' <<<"${json}"
    assert_output "$(printf '%s\n' null recorded)"
    run bash -c 'find "$1" -type f | wc -l' _ "${comments}"
    assert_output "4"
    run bash -c 'for f in "$1"/*; do [ "$(wc -c < "$f")" -lt 65536 ] || exit 1; done' _ "${comments}"
    assert_success
    run bash -c 'for f in "$1"/*; do case "$(head -n 1 "$f")" in "[claude]"*) ;; *) exit 1 ;; esac; done' _ "${comments}"
    assert_success
    run bash -c 'head -n 1 "$1/1"; grep -m1 "第 1／4 則" "$1/1"; grep -m1 "claude 來源抽查" "$1/2"; grep -m1 "codex 逐條驗證" "$1/3"; grep -m1 "agy 原文" "$1/4"' _ "${comments}"
    assert_output "$(printf '%s\n' '[claude] 研究結論(research-verify:agy 查資料,claude 與 codex 驗證)' '第 1／4 則' '[claude] claude 來源抽查' '[claude] codex 逐條驗證(原文)' '[claude] agy 原文')"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "${replies}" exec
    assert_success
    run bash -c 'find "$1" -type f | wc -l' _ "${comments}"
    assert_output "4"
}

@test "research-verify (node, exec): a Record retry skips existing parts and posts only the remaining parts in order" {
    local dir="${BATS_TEST_TMPDIR}/partial-retry" replies existing posted
    existing="${BATS_TEST_TMPDIR}/existing.json"
    posted="${BATS_TEST_TMPDIR}/posted"
    _rv_stubs
    _rv_stub agy 'awk '\''BEGIN { printf "1. "; for (i = 0; i < 70000; i++) printf "a"; print " [official https://x]" }'\'''
    _rv_stub codex 'cat >/dev/null; awk '\''BEGIN { print "codex"; for (i = 0; i < 70000; i++) printf "c"; print ""; print "tokens used"; print "5" }'\'''
    jq -cn '{comments:[
        {body:"<!-- research-verify:0123456789abcdef:comment:1/4 -->",url:"https://github.com/o/r/issues/7#issuecomment-1"},
        {body:"<!-- research-verify:0123456789abcdef:comment:2/4 -->",url:"https://github.com/o/r/issues/7#issuecomment-2"}
    ]}' > "${existing}"
    _rv_stub gh "if [ \"\$1 \$2\" = 'issue view' ]; then cat '${existing}'; exit; fi; mkdir -p '${posted}'; n=\$(find '${posted}' -type f | wc -l); cp \"\$7\" '${posted}/'\$((n + 1)); echo 'https://github.com/o/r/issues/7#issuecomment-'\$((n + 3))"
    git init -q "${dir}"
    replies="$(_rv_with "$(_rv_ok_replies)" 'record:' '{"url":"<stdout>"}')"
    replies="$(_rv_with "${replies}" 'claude-verify:' "$(jq -cn --arg basis "$(printf '%070000d' 0)" '{claims:[{claim:"c1",verdict:"supported",basis:$basis}]}')")"

    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "${replies}" exec
    assert_success
    run bash -c 'for f in "$1"/*; do grep -m1 "<!-- research-verify:" "$f"; done' _ "${posted}"
    assert_output "$(printf '%s\n' \
        '<!-- research-verify:0123456789abcdef:comment:3/4 -->' \
        '<!-- research-verify:0123456789abcdef:comment:4/4 -->')"
    run bash -c 'find "$1" -type f | wc -l' _ "${posted}"
    assert_output "2"
}

@test "research-verify (node, exec): the Record retry finds existing parts without host jq (#1104)" {
    local dir="${BATS_TEST_TMPDIR}/no-jq-retry" replies existing posted args nojq
    existing="${BATS_TEST_TMPDIR}/existing.json"
    posted="${BATS_TEST_TMPDIR}/posted"
    _rv_stubs
    _rv_stub agy 'awk '\''BEGIN { printf "1. "; for (i = 0; i < 70000; i++) printf "a"; print " [official https://x]" }'\'''
    _rv_stub codex 'cat >/dev/null; awk '\''BEGIN { print "codex"; for (i = 0; i < 70000; i++) printf "c"; print ""; print "tokens used"; print "5" }'\'''
    jq -cn '{comments:[
        {body:"part one\n<!-- research-verify:0123456789abcdef:comment:1/4 -->\n",url:"https://github.com/o/r/issues/7#issuecomment-1"},
        {body:"unrelated",url:"https://github.com/o/r/issues/7#issuecomment-9"},
        {body:"<!-- research-verify:0123456789abcdef:comment:2/4 -->",url:"https://github.com/o/r/issues/7#issuecomment-2"}
    ]}' > "${existing}"
    _rv_stub gh "if [ \"\$1 \$2\" = 'issue view' ]; then cat '${existing}'; exit; fi; mkdir -p '${posted}'; n=\$(find '${posted}' -type f | wc -l); cp \"\$7\" '${posted}/'\$((n + 1)); echo 'https://github.com/o/r/issues/7#issuecomment-'\$((n + 3))"
    git init -q "${dir}"
    replies="$(_rv_with "$(_rv_ok_replies)" 'record:' '{"url":"<stdout>"}')"
    replies="$(_rv_with "${replies}" 'claude-verify:' "$(jq -cn --arg basis "$(printf '%070000d' 0)" '{claims:[{claim:"c1",verdict:"supported",basis:$basis}]}')")"
    args="$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')"
    _rv_model_fixture "${args}"
    nojq="$(_path_without_jq)"

    PATH="${BATS_TEST_TMPDIR}/bin:${nojq}" run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${RESEARCH}" "${args}" "${replies}" exec
    assert_success
    run jq -r '.error, .result.status, .result.comment' <<<"${output}"
    assert_output "$(printf '%s\n' null recorded 'https://github.com/o/r/issues/7#issuecomment-4')"
    run bash -c 'for f in "$1"/*; do grep -m1 "<!-- research-verify:" "$f"; done' _ "${posted}"
    assert_output "$(printf '%s\n' \
        '<!-- research-verify:0123456789abcdef:comment:3/4 -->' \
        '<!-- research-verify:0123456789abcdef:comment:4/4 -->')"
}

@test "research-verify (node, exec): recorded comments contain no attribution lines" {
    local dir="${BATS_TEST_TMPDIR}/no-attribution" replies posted="${BATS_TEST_TMPDIR}/posted"
    _rv_stubs
    _rv_stub agy 'printf "1. claim [official https://x]\nGenerated with Claude Code\n"'
    _rv_stub codex 'cat >/dev/null; printf "codex\nverdict\nCo-Authored-By: Claude <bot@example.test>\ntokens used\n5\n"'
    _rv_stub gh "[ \"\$1 \$2\" = 'issue view' ] && { echo '{\"comments\":[]}'; exit; }; cp \"\$7\" '${posted}'; echo 'https://github.com/o/r/issues/7#issuecomment-1'"
    git init -q "${dir}"
    replies="$(_rv_with "$(_rv_ok_replies)" 'record:' '{"url":"<stdout>"}')"
    replies="$(_rv_with "${replies}" 'claude-verify:' '{"claims":[{"claim":"c1","verdict":"supported","basis":"Claude-Session: secret"}]}')"

    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "${replies}" exec
    assert_success
    run grep -E '^(Co-Authored-By:|Claude-Session:|Generated with Claude Code)' "${posted}"
    assert_failure
}

@test "research-verify (node, exec): an over-limit conclusion paragraph is truncated with a note" {
    local dir="${BATS_TEST_TMPDIR}/long-conclusion" replies posted="${BATS_TEST_TMPDIR}/posted"
    _rv_stubs
    _rv_stub gh "[ \"\$1 \$2\" = 'issue view' ] && { echo '{\"comments\":[]}'; exit; }; mkdir -p '${posted}'; n=\$(find '${posted}' -type f | wc -l); cp \"\$7\" '${posted}/'\$((n + 1)); echo 'https://github.com/o/r/issues/7#issuecomment-1'"
    git init -q "${dir}"
    replies="$(_rv_with "$(_rv_ok_replies)" 'record:' '{"url":"<stdout>"}')"
    replies="$(_rv_with "${replies}" 'synthesize:' "$(jq -cn --arg recommendation "$(printf '%070000d' 0)" '{verified:[],refuted:[],disagreements:[],needsExperiment:[],recommendation:$recommendation,parameters:[]}')")"

    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "${replies}" exec
    assert_success
    run bash -c '[ "$(wc -c < "$1/1")" -lt 65536 ] && grep -q "\[內容過長，已截斷\]" "$1/1"' _ "${posted}"
    assert_success
}

@test "research-verify (node, exec): a failing Research records nothing (non-zero exit, empty, malformed)" {
    _rv_assert_fails_closed research agy-failed
}

@test "research-verify (node, exec): a failing claude verifier records nothing (non-zero exit, empty, malformed)" {
    _rv_assert_fails_closed claude-verify verify-failed
}

@test "research-verify (node, exec): a failing codex verifier records nothing (non-zero exit, empty, malformed)" {
    _rv_assert_fails_closed codex-verify verify-failed
}

@test "research-verify (node, exec): a failing Synthesize records nothing (non-zero exit, empty, malformed)" {
    _rv_assert_fails_closed synthesize synthesize-failed
}

@test "research-verify (node, exec): a failing Record is record-failed, never recorded (non-zero exit, empty, malformed)" {
    _rv_assert_fails_closed record record-failed
}

@test "research-verify (node, exec): block markers never collide with the text they fence" {
    local q scratch nonce
    q='q ===END=== ===BEGIN-1=== ===END-1=== ===END-2=== end'
    run _rv_fail_case ok ok "${q}"
    assert_success
    nonce="$(jq -r '[.calls[].prompt | scan("research-7-([0-9a-f]{16})") | .[0]][0]' <<<"${output}")"
    scratch="${BATS_TEST_TMPDIR}/ok-ok/../.worktree/.scratch/research-7-${nonce}"
    run jq -r '.error, .result.status' <<<"${output}"
    assert_output "$(printf '%s\n' null recorded)"
    run grep -cF "${q}" "${scratch}/agy-prompt.txt" "${scratch}/codex-prompt.txt" "${scratch}/claude.md"
    assert_output "$(printf '%s\n' "${scratch}/agy-prompt.txt:1" "${scratch}/codex-prompt.txt:1" "${scratch}/claude.md:1")"
}

@test "research-verify (node, exec): every fenced block in a run gets its own marker" {
    run _rv_fail_case ok ok
    assert_success
    run jq -r '[.calls[].prompt | scan("===BEGIN-([^=]+)===") | .[0]] | (length | tostring) + " " + (unique | length | tostring)' <<<"${output}"
    assert_output "3 3"
}

@test "research-verify (node, exec): two runs with the same args never share a block marker (issue #225)" {
    local first second
    first="$(_rv_fail_case ok ok)"
    second="$(_rv_fail_case ok ok)"
    run jq -rn --argjson a "${first}" --argjson b "${second}" \
        '[$a, $b] | map([.calls[].prompt | scan("===BEGIN-([^=]+)===") | .[0]]) | "\(.[0] | length) \(.[1] | length) \(add | unique | length)"'
    assert_output "3 3 6"
    run jq -rn --argjson a "${first}" --argjson b "${second}" '$a.result.status, $b.result.status'
    assert_output "$(printf '%s\n' recorded recorded)"
}

@test "research-verify (node): a missing or malformed run nonce stops before Research with setup-failed" {
    local val
    for val in null '{}' '{"nonce":""}' '{"nonce":"12"}' '{"nonce":"0123456789abcdeg"}' '{"nonce":"===END-1==="}'; do
        echo "nonce reply: ${val}"
        run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_with "$(_rv_ok_replies)" 'nonce:' "${val}")"
        assert_success
        run jq -r '.result.status, .result.comment, (.calls | length)' <<<"${output}"
        assert_output "$(printf '%s\n' setup-failed '' 1)"
    done
}

@test "research-verify (node): only a comment URL on THIS repo's issue counts as recorded" {
    local val
    for val in 'null' '{}' '{"url":5}' '{"url":""}' '{"url":"not a url"}' \
               '{"url":"https://example.invalid/c/1"}' \
               '{"url":"https://github.com/o/x/issues/7#issuecomment-1"}' \
               '{"url":"https://github.com/o/r/issues/8#issuecomment-1"}' \
               '{"url":"https://github.com/o/r/issues/7"}' \
               '{"url":"https://github.com/o/r/issues/7#issuecomment-"}' \
               '{"url":"https://github.com/o/r/issues/7#issuecomment-1 extra"}' \
               '{"url":"https://github.com/oxr/issues/7#issuecomment-1"}' \
               '{"url":"https://github.com/o/r/issues/71#issuecomment-1"}'; do
        run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_with "$(_rv_ok_replies)" 'record:' "${val}")"
        assert_success
        run jq -r '.result.status, .result.comment, (.result.detail | test("record URL is not a comment on o/r#7"))' <<<"${output}"
        assert_output "$(printf '%s\n' record-failed '' true)"
    done
    run _rv_run '{"repo":"O/R","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    run jq -r '.result.status' <<<"${output}"
    assert_output "recorded"
}

@test "research-verify: every phase prompt confines intermediate files to the run's scratch dir (#243)" {
    run grep -c '^const SCRATCH_ONLY = ' "${RESEARCH}"
    assert_output "1"
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    assert_success
    local json="${output}"
    run jq -r '[.calls[] | select(.role | startswith("nonce:") | not) | .role | sub(":.*"; ":")] | join(" ")' <<<"${json}"
    assert_output "agy: codex-verify: claude-verify: synthesize: record: repo-check:"
    run jq -r '[.calls[] | select(.role | startswith("nonce:") | not) | select(.prompt | contains("Intermediate files (notes, drafts, logs) go ONLY under \"/.worktree/.scratch/research-7-0123456789abcdef/\"") | not) | .role] | length' <<<"${json}"
    assert_output "0"
    run jq -r '[.calls[] | select(.role | startswith("nonce:") | not) | select(.prompt | contains("never create, edit or delete any other path under \"/w\"") | not) | .role] | length' <<<"${json}"
    assert_output "0"
}

@test "research-verify: requires a clean repo before Research and checks it after Record (#243)" {
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_ok_replies)"
    assert_success
    local json="${output}"
    # The first shell step captures the status BEFORE any write (mkdir, rm,
    # redirect): nothing but a cd precedes the git status call.
    run jq -r '.calls[1].prompt | [match("`([^`]*)`"; "g").captures[0].string][0]' <<<"${json}"
    assert_output --regexp "^cd '/w' && before=\\\$\\(git -C '/w' status --porcelain --untracked-files=all -- \\.\\) && \\[ -z \"\\\$before\" \\] && mkdir -p "
    assert_output --partial '> status-before.txt'
    run jq -r '.calls[-1].role, .calls[-1].prompt' <<<"${json}"
    assert_output --partial "repo-check:#7"
    assert_output --partial "git -C '/w' status --porcelain --untracked-files=all -- . > status-after.txt"
    run grep -c "schema: REPO_CHECK_SCHEMA" "${RESEARCH}"
    assert_output "1"
}

@test "research-verify (node): extra repo paths after Record fail the run with repo-dirty and list the paths (#243)" {
    local ok
    ok="$(_rv_ok_replies)"
    run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_with "${ok}" 'repo-check:' '{"extra":["?? doc/research/x.md"," M README.md"]}')"
    assert_success
    run jq -r '.result.status, .result.comment, .result.detail' <<<"${output}"
    assert_output --partial "repo-dirty"
    assert_output --partial "https://github.com/o/r/issues/7#issuecomment-1"
    assert_output --partial "?? doc/research/x.md"
    assert_output --partial " M README.md"
    for val in 'null' '{}' '{"extra":"x"}'; do
        run _rv_run '{"repo":"o/r","repoDir":"/w","issue":7,"question":"q"}' "$(_rv_with "${ok}" 'repo-check:' "${val}")"
        run jq -r '.result.status' <<<"${output}"
        assert_output "repo-dirty"
    done
}

@test "research-verify (node): the repo-check shell step really lists a path a phase left in repoDir (#243)" {
    local stub="${BATS_TEST_TMPDIR}/bin" dir="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${stub}"
    # agy misbehaves: leaves a note in the checkout (scratch is outside repoDir)
    printf '#!/bin/sh\ntouch "%s/stray-note.md"\necho "1. claim [x]"\n' "${dir}" > "${stub}/agy"
    printf '#!/bin/sh\ncat >/dev/null\nprintf "codex\\nok\\ntokens used\\n1\\n"\n' > "${stub}/codex"
    printf '#!/bin/sh\necho https://example.invalid/c/1\n' > "${stub}/gh"
    chmod +x "${stub}"/*
    git init -q "${dir}"
    PATH="${stub}:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    [[ -e "${dir}/stray-note.md" ]]
    run cat "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/repo-extra.txt"
    assert_output "+ ?? stray-note.md"
}

@test "research-verify (node): a dirty repo stops before scratch creation and research (#301)" {
    local dir="${BATS_TEST_TMPDIR}/dirty/repo"
    git init -q "${dir}"
    touch "${dir}/old-note.md"
    run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    run jq -r '.result.status, (.ran | length)' <<<"${output}"
    assert_output "$(printf '%s\n' agy-failed 2)"
}

@test "research-verify (node): the repo-check shell step fails closed when grep errors, e.g. an unreadable status-before.txt (#243)" {
    local stub="${BATS_TEST_TMPDIR}/bin" dir="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${stub}"
    # agy misbehaves: removes the pre-run capture from the scratch dir (its cwd)
    printf '#!/bin/sh\nrm -f status-before.txt\necho "1. claim [x]"\n' > "${stub}/agy"
    printf '#!/bin/sh\ncat >/dev/null\nprintf "codex\\nok\\ntokens used\\n1\\n"\n' > "${stub}/codex"
    printf '#!/bin/sh\necho https://example.invalid/c/1\n' > "${stub}/gh"
    chmod +x "${stub}"/*
    git init -q "${dir}"
    PATH="${stub}:${PATH}" run _rv_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:7,question:"q"}')" "$(_rv_ok_replies)" exec
    assert_success
    run jq -r '.ran[-1].rc' <<<"${output}"
    refute_output "0"
    run cat "${dir}/../.worktree/.scratch/research-7-0123456789abcdef/repo-extra.txt"
    assert_output --partial "repo-check failed"
}

@test "doc/workflow.md documents research-verify and its args" {
    run grep -c '^## research-verify' "${REPO_ROOT}/doc/workflow.md"
    assert_output "1"
    run grep -c 'repo, repoDir, issue, question, context?, sources?, timeoutMin?' "${REPO_ROOT}/doc/workflow.md"
    assert_output "1"
    run grep -c 'repo-dirty' "${REPO_ROOT}/doc/workflow.md"
    assert [ "${output}" -ge 1 ]
    run grep -c 'git -C <repoDir> status --porcelain' "${REPO_ROOT}/doc/workflow.md"
    assert [ "${output}" -ge 1 ]
}

@test "this spec is a required unit spec of test.sh" {
    run bash -c 'source "$1" && _required_specs unit' _ "${REPO_ROOT}/script/test/test.sh"
    assert_success
    assert_line "unit/$(basename -- "${BATS_TEST_FILENAME}")"
}

@test "pr-loop (node): invalid mode fails before any agent (#310)" {
    run _pl_run '{"mode":"other"}'
    assert_success
    run jq -cr '[(.error | contains("args.mode")), (.calls | length)]' <<<"${output}"
    assert_output '[true,0]'
}

@test "pr-loop (node): light uses separate Claude editors and reviewers without codex (#310)" {
    run _pl_run '{"mode":"light","codex":"off"}'
    assert_success
    run jq -cr '[.error, [.calls[].role], ([.calls[].prompt | contains("codex exec")] | any)]' <<<"${output}"
    assert_output '[null,["prepare:b","implement:#283","review:#283:light","gates:Light","publish:#283","locate:b","stage-check:Implement:#7","auto-body:#7:pending","ci:#7","auto-body:#7:green"],false]'
}

@test "milestone-fanout (node): forwards light mode to each child (#310)" {
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${FANOUT}" \
        "{\"runTag\":\"test-run\",\"repo\":\"o/r\",\"repoDir\":\"${REPO_ROOT}\",\"mode\":\"light\",\"items\":[{\"issue\":310,\"branch\":\"b\",\"name\":\"n\",\"task\":\"t\"}]}" '{}'
    assert_success
    run jq -cr '[.error, .workflowCalls[0].args.mode]' <<<"${output}"
    assert_output '[null,"light"]'
}

# Stage checks execute against a real repository and bare remote in Docker.
_pl_stage_setup() {
    local root="${BATS_TEST_TMPDIR}"
    mkdir -p "${root}/.worktree/n" "${root}/src" "${root}/bin"
    git init -q --bare "${root}/remote"
    git init -q "${root}/.worktree/n"
    git -C "${root}/.worktree/n" config user.name Tester
    git -C "${root}/.worktree/n" config user.email '1+tester@users.noreply.github.com'
    git -C "${root}/.worktree/n" commit -qm initial --allow-empty
    git -C "${root}/.worktree/n" branch -M b
    git -C "${root}/.worktree/n" remote add origin "${root}/remote"
    git -C "${root}/.worktree/n" push -q origin b
    PL_BEFORE="$(git -C "${root}/.worktree/n" rev-parse HEAD)"
    cat > "${root}/bin/gh" <<SH
#!/bin/sh
exec git --git-dir='${root}/remote' rev-parse refs/heads/b
SH
    cat > "${root}/bin/just" <<SH
#!/bin/sh
[ "\$(git --git-dir='${root}/remote' rev-parse refs/heads/b)" = '${PL_BEFORE}' ] || exit 1
printf '%s\\n' "\$*" >> '${root}/gates'
SH
    chmod +x "${root}/bin/gh" "${root}/bin/just"
}

_pl_stage_run() {
    local implementer="$1" action="${2:-dirty}" root="${BATS_TEST_TMPDIR}"
    # The first review creates the requested Fix result, before the check runs.
    local replies
    replies="$(jq -cn --arg sha "${PL_BEFORE}" '{"implement:": {"status":"ready","reason":""}, "locate:":{pr:7,sha:$sha},"ci:":{state:"green",sha:$sha,detail:""},
        "review:":{verdict:"blocked",defects:["broken"],limitations:[],suggestions:[],answer:"blocked"},
        "stage-check:":{evidence:"<stdout>"},"push-check:":{status:"pushed"}}')"
    # Simulate a Fix after Implement has passed its check.
    PL_ACTION="${action}" PATH="${root}/bin:${PATH}" node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${root}/src" --arg impl "${implementer}" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:331,branch:"b",name:"n",task:"t",implementer:$impl,maxRounds:1}')" \
        "${replies}" exec-stage-checks
}

@test "pr-loop (node): Fix rejects uncommitted changes before CI or another review (#331)" {
    local impl
    for impl in codex claude; do
        _pl_stage_setup
        run _pl_stage_run "${impl}"
        assert_success
        local json="${output}"
        run jq -cr '[.result.codexVerdict, .result.rounds, ([.calls[].role | select(startswith("review:"))] | length), ([.calls[].role | select(startswith("ci:"))] | length)]' <<<"${json}"
        assert_output '["blocked",1,1,1]'
        run jq -r '.result.blockingLeft | join("\n")' <<<"${json}"
        assert_output --partial 'git status: ?? pending.txt'
        assert_output --partial "local HEAD: ${PL_BEFORE}"
        rm -rf "${BATS_TEST_TMPDIR}/.worktree/n" "${BATS_TEST_TMPDIR}/remote"
    done
}

@test "pr-loop (node): Fix gates and pushes a committed but unpushed HEAD (#396)" {
    local impl
    for impl in codex claude; do
        _pl_stage_setup
        run _pl_stage_run "${impl}" unpushed
        assert_success
        local json="${output}"
        run jq -cr '[.error, .result.ciState,
            ([.calls[].role | select(startswith("review:"))] | length),
            ([.calls[].role | select(startswith("ci:"))] | length)]' <<<"${json}"
        assert_output '[null,"green",2,2]'
        run git --git-dir="${BATS_TEST_TMPDIR}/remote" rev-parse refs/heads/b
        local remote="${output}"
        run git -C "${BATS_TEST_TMPDIR}/.worktree/n" rev-parse HEAD
        assert_output "${remote}"
        refute_output "${PL_BEFORE}"
        # Gates run in their own job stage; the push script runs none (#755).
        run jq -e '[.calls[].role] | index("gates:Fix-push") < index("push-check:Fix:#7")' <<<"${json}"
        assert_success
        assert [ ! -e "${BATS_TEST_TMPDIR}/gates" ]
        rm -rf "${BATS_TEST_TMPDIR}/.worktree/n" "${BATS_TEST_TMPDIR}/remote"
    done
}

@test "pr-loop (node): Fix rejects an unchanged PR head (#331)" {
    local impl
    for impl in codex claude; do
        _pl_stage_setup
        run _pl_stage_run "${impl}" unchanged
        assert_success
        local json="${output}"
        run jq -cr '[.result.codexVerdict, ([.calls[].role | select(startswith("review:"))] | length), ([.calls[].role | select(startswith("ci:"))] | length)]' <<<"${json}"
        assert_output '["blocked",1,1]'
        run jq -r '.result.blockingLeft | join("\n")' <<<"${json}"
        assert_output --partial "PR head: ${PL_BEFORE}; before: ${PL_BEFORE}"
        rm -rf "${BATS_TEST_TMPDIR}/.worktree/n" "${BATS_TEST_TMPDIR}/remote"
    done
}

@test "pr-loop (node): Implement checks cleanliness and pushed PR before CI (#331)" {
    local impl
    for impl in codex claude light; do
        _pl_stage_setup
        local root="${BATS_TEST_TMPDIR}" replies json
        replies="$(jq -cn --arg sha "${PL_BEFORE}" '{"implement:":{status:"ready",reason:""},"locate:":{pr:7,sha:$sha},
            "review:":{verdict:"mergeable",defects:[],limitations:[],suggestions:[],answer:"ok"},
            "ci:":{state:"green",sha:$sha,detail:""},"stage-check:":{evidence:"<stdout>"},"push-check:":{status:"pushed"}}')"
        PL_STAGE=Implement PL_ACTION=dirty PATH="${root}/bin:${PATH}" run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
            "$(jq -cn --arg d "${root}/src" --arg impl "${impl}" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:331,branch:"b",name:"n",task:"t"} + (if $impl == "light" then {mode:"light"} else {implementer:$impl} end)')" \
            "${replies}" exec-stage-checks
        assert_success
        json="${output}"
        run jq -cr '[.result.ciState, ([.calls[].role | select(startswith("ci:"))] | length)]' <<<"${json}"
        assert_output '["none",0]'
        run jq -r '.result.blockingLeft | join("\n")' <<<"${json}"
        assert_output --partial 'Implement check failed:'
        assert_output --partial 'git status: ?? pending.txt'
        rm -rf "${root}/.worktree/n" "${root}/remote"
    done
}

@test "pr-loop (node): invalid stage evidence fails closed with a reason (#331)" {
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":331,"branch":"b","name":"n","task":"t"}' \
        '{"implement:": {"status":"ready","reason":""}, "locate:":{"pr":7,"sha":"abc"},"stage-check:":{"evidence":"null"}}'
    assert_success
    run jq -cr '[.error, .result.codexVerdict, .result.blockingLeft]' <<<"${output}"
    assert_output '[null,"blocked",["Implement check failed: no valid script evidence; git status and HEAD comparison unavailable"]]'
}

@test "pr-loop (node): clean pushed fixes resume CI and review (#331)" {
    local impl
    for impl in codex claude; do
        _pl_stage_setup
        run _pl_stage_run "${impl}" pushed
        assert_success
        run jq -cr '[.error, .result.ciState, .result.rounds, .result.blockingLeft,
            ([.calls[].role | select(startswith("review:"))] | length),
            ([.calls[].role | select(startswith("ci:"))] | length), [.ran[].rc]]' <<<"${output}"
        assert_output '[null,"green",1,["broken"],2,2,[0,0]]'
        rm -rf "${BATS_TEST_TMPDIR}/.worktree/n" "${BATS_TEST_TMPDIR}/remote"
    done
}

# Mirror every PATH command except jq into one directory: a run under it
# proves agent tooling needs no host jq (#1104, ADR-0011).
_path_without_jq() {
    local dir="${BATS_TEST_TMPDIR}/no-jq" entry tool
    local -a entries
    mkdir -p "${dir}"
    IFS=: read -ra entries <<<"${PATH}"
    for entry in "${entries[@]}"; do
        for tool in "${entry}"/*; do
            [[ -f "${tool}" && -x "${tool}" && "${tool##*/}" != jq ]] || continue
            [[ -e "${dir}/${tool##*/}" ]] || ln -s "${tool}" "${dir}/${tool##*/}"
        done
    done
    printf '%s\n' "${dir}"
}

@test "pr-loop (node): stage-check evidence needs no host jq and escapes git status (#1104)" {
    _pl_stage_setup
    local root="${BATS_TEST_TMPDIR}" replies args nojq
    printf 'x\n' > "${root}/.worktree/n/a\"b\\c"
    replies="$(jq -cn --arg sha "${PL_BEFORE}" '{"implement:":{status:"ready",reason:""},"locate:":{pr:7,sha:$sha},
        "review:":{verdict:"mergeable",defects:[],limitations:[],suggestions:[],answer:"ok"},
        "ci:":{state:"green",sha:$sha,detail:""},"stage-check:":{evidence:"<stdout>"},"push-check:":{status:"pushed"}}')"
    args="$(jq -cn --arg d "${root}/src" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:1104,branch:"b",name:"n",task:"t",implementer:"claude"}')"
    nojq="$(_path_without_jq)"
    PL_STAGE=Implement PL_ACTION=dirty PATH="${root}/bin:${nojq}" run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "${args}" "${replies}" exec-stage-checks
    assert_success
    run jq -r '.result.blockingLeft | join("\n")' <<<"${output}"
    assert_output --partial 'Implement check failed: git status: ?? "a\"b\\c"'
    assert_output --partial '?? pending.txt'
    assert_output --partial "local HEAD: ${PL_BEFORE}; remote HEAD: ${PL_BEFORE}; PR head: ${PL_BEFORE}"
}

@test "pr-loop (node): stage-check evidence keeps control characters as JSON escapes (#1104)" {
    _pl_stage_setup
    local root="${BATS_TEST_TMPDIR}" replies args nojq
    printf '#!/bin/sh\nprintf "bad\\001head\\n"\n' > "${root}/bin/gh"
    replies="$(jq -cn --arg sha "${PL_BEFORE}" '{"implement:":{status:"ready",reason:""},"locate:":{pr:7,sha:$sha},
        "review:":{verdict:"mergeable",defects:[],limitations:[],suggestions:[],answer:"ok"},
        "ci:":{state:"green",sha:$sha,detail:""},"stage-check:":{evidence:"<stdout>"},"push-check:":{status:"pushed"}}')"
    args="$(jq -cn --arg d "${root}/src" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:1104,branch:"b",name:"n",task:"t",implementer:"claude"}')"
    nojq="$(_path_without_jq)"
    PL_STAGE=Implement PL_ACTION=pushed PATH="${root}/bin:${nojq}" run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "${args}" "${replies}" exec-stage-checks
    assert_success
    run jq -e '.result.blockingLeft | join("\n") | contains("PR head: bad\u0001head")' <<<"${output}"
    assert_success
}

@test "pr-loop (node): a missing worktree stops the stage script (#331)" {
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${BATS_TEST_TMPDIR}/missing" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:331,branch:"b",name:"n",task:"t"}')" \
        '{"implement:": {"status":"ready","reason":""}, "locate:":{"pr":7,"sha":"abc"},"stage-check:":{"evidence":"<stdout>"}}' exec-stage-checks
    assert_success
    run jq -cr '[.error, .result.codexVerdict, (.ran[0].rc != 0), .result.blockingLeft]' <<<"${output}"
    assert_output '[null,"blocked",true,["Implement check failed: no valid script evidence; git status and HEAD comparison unavailable"]]'
}

@test "pr-loop (node): light failed editing includes the step and reason (#331)" {
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":331,"branch":"b","name":"n","task":"t","mode":"light"}' \
        '{"implement:":{"status":"failed","reason":"commit: noreply identity is missing"}}'
    assert_success
    run jq -cr '[.result.blockingLeft, [.calls[].role | select(startswith("prepare:") | not)], (.calls[] | select(.role | startswith("implement:")) | .schema.required | index("reason") != null)]' <<<"${output}"
    assert_output '[["light editing did not complete: commit: noreply identity is missing"],["implement:#331"],true]'
}

@test "pr-loop (node): light stops before review when editing fails (#310)" {
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":310,"branch":"b","name":"n","task":"t","mode":"light"}' '{}'
    assert_success
    run jq -cr '[.error, [.calls[].role | select(startswith("prepare:") | not)], .result.pr, (.result.blockingLeft | length)]' <<<"${output}"
    assert_output '[null,["implement:#310"],0,1]'
}

_discuss_run() {
    local replies="${1}" mode="${2:-}"
    local workflow_args='{"repo":"o/r","repoDir":"/w","issue":309,"question":"Choose a design","context":"Approved premise"}'
    workflow_args="${DISCUSS_ARGS:-${workflow_args}}"
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${WF_DIR}/discuss.js" \
        "${workflow_args}" "${replies}" "${mode}"
    assert_success
}

_discuss_replies() {
    jq -cn '{"nonce:":{nonce:"0123456789abcdef"},"claude:":{answer:"Claude private answer",reasons:["doc/contract.md:1"],notes:[],risks:[]},
        "codex:":{answer:"Codex private answer",reasons:["https://github.com/o/r/issues/1"],notes:[],risks:[]},
        "compare:":{status:"agreed",conclusion:"Use A",basis:["doc/contract.md:1"],disagreements:[],question:""},
        "record:":{url:"https://github.com/o/r/issues/309#issuecomment-1"}}'
}

# Each template carries pr-loop's normPath helper unchanged (#1098):
# workflow scripts cannot import each other.
_wf_same_norm_path() {
    local want
    want="$(grep -x 'const normPath = .*' "${PR_LOOP}")"
    [[ -n "${want}" ]] && [[ "$(grep -x 'const normPath = .*' "$1")" == "${want}" ]]
}

@test "discuss (node): any repoDir spelling yields a normalized codex -C/-o and scratch (#1098)" {
    local dir
    while IFS= read -r dir; do
        DISCUSS_ARGS="$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:309,question:"q"}')" \
            _discuss_run "$(_discuss_replies)"
        run jq -cr '.calls[] | select(.role | startswith("codex:")) | .prompt | [
            contains("codex exec --skip-git-repo-check -C /a/b/src -o /a/b/.worktree/.scratch/discuss-309-0123456789abcdef/codex-r1.md "),
            (contains("/../") or contains("/./") or contains("/a//") or contains("src//") | not)]' <<<"${output}"
        assert_output '[true,true]'
    done < <(_wf_repo_dir_spellings)
    run _wf_same_norm_path "${WF_DIR}/discuss.js"
    assert_success
}

@test "discuss: first answers are independent and receive the approved context" {
    _discuss_run "$(_discuss_replies)"
    local json="${output}"
    run jq -cr '[.error, [.calls[] | select(.role | test("^(claude|codex):")) |
        [(.prompt | contains("Approved premise")), (.prompt | contains("private answer"))]]]' <<<"${json}"
    assert_output '[null,[[true,false],[true,false]]]'
}

@test "discuss: agreement stops after one round" {
    _discuss_run "$(_discuss_replies)"
    run jq -cr '[.result.status, .result.rounds, ([.calls[] | select(.role | startswith("compare:"))] | length)]' <<<"${output}"
    assert_output '["agreed",1,1]'
}

@test "discuss: accepts the dev box answer citing local issues and PR shorthand (#335)" {
    local replies
    replies="$(_discuss_replies | jq '."codex:".reasons=["Codex cited #212 and #319 to say this is only a summary of existing usage"] |
        ."claude:".reasons=["The existing workflow is documented in doc/workflow.md:224"] |
        ."compare:".basis=["Existing usage follows #212, #319 and PR #311"]')"
    _discuss_run "${replies}"
    run jq -cr '[.error,.result.status,.result.rounds,.result.comment,
        ([.calls[] | select(.role == "record:")] | length)]' <<<"${output}"
    assert_output '[null,"agreed",1,"https://github.com/o/r/issues/309#issuecomment-1",1]'
}

@test "discuss: accepts the real parenthesized dev box search basis (#342)" {
    local replies
    replies="$(_discuss_replies | jq '."compare:".basis=["grep:dev 盒 in doc/（不含 *.svg）-> 30 筆"]')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,.result.comment]' <<<"${output}"
    assert_output '["agreed","https://github.com/o/r/issues/309#issuecomment-1"]'
}

@test "discuss: accepts the real managed block either-or question without repair (#348)" {
    local question replies
    question='「受管區塊」的定義要不要寫成「只由 worktool 寫入與移除」，明示區塊內容只歸 worktool？這等於先決定 ADR 0004 待補項的歸屬。還是寫成「由 worktool 寫入與移除」，讓那個待補項維持未決？'
    replies="$(_discuss_replies | jq --arg q "${question}" '."compare:".status="diverged" | ."compare:".question=$q')"
    _discuss_run "${replies}"
    run jq -ce --arg q "${question}" '[.result.status, .result.ask_maintainer == [$q],
        .result.comment, ([.calls[] | select(.role | startswith("repair:"))] | length)]' <<<"${output}"
    assert_output '["diverged",true,"https://github.com/o/r/issues/309#issuecomment-1",0]'
}

@test "discuss: repairs multiline or unrelated maintainer questions before recording (#348)" {
    local question replies
    for question in $'Choose A?\nOr B?' 'Choose storage? Choose latency?'; do
        replies="$(_discuss_replies | jq --arg q "${question}" '
            ."compare:".status="diverged" | ."compare:".question="Choose A or B?" |
            {"repair:compare:": ."compare:"} + . | ."compare:".question=$q')"
        _discuss_run "${replies}"
        run jq -cr --arg q "${question}" '[.result.status, .result.ask_maintainer,
            ([.calls[] | select(.role == "record:")] | length),
            [.calls[] | select(.role | startswith("repair:compare:")) |
                [(.prompt | contains($q | tojson)), (.prompt | contains("question")),
                 (.prompt | contains("single line")), (.prompt | contains("one decision"))]]]' <<<"${output}"
        assert_output '["diverged",["Choose A or B?"],1,[[true,true,true,true],[true,true,true,true],[true,true,true,true]]]'
    done
}

@test "discuss: reports the question field after one unsuccessful repair without recording (#348)" {
    local question replies
    for question in '' $'Choose A?\nOr B?' 'Choose storage? Choose latency?'; do
        replies="$(_discuss_replies | jq --arg q "${question}" '
            ."compare:".status="diverged" | ."compare:".question="Initial storage? Initial latency?" |
            {"repair:compare:": ."compare:"} + . | ."repair:compare:".question=$q')"
        _discuss_run "${replies}"
        run jq -cr --arg q "${question}" '[.result.status, .result.rounds, .result.failed_basis,
            [.result.failed_question[] | [.field, .value == $q, (.rule | contains("single line")),
                (.rule | contains("one decision"))]],
            ([.calls[] | select(.role | startswith("repair:compare:"))] | length),
            ([.calls[] | select(.role == "record:")] | length)]' <<<"${output}"
        assert_output '["compare-failed",1,[],[["question",true,true,true]],1,0]'
    done
}

@test "discuss: repairs an uncited answer with its original author before recording (#342)" {
    local replies
    replies="$(_discuss_replies | jq '{"repair:codex:": ."codex:"} + . |
        ."codex:".reasons=["Avoid 清單是自己的建議，不是文件規則"]')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,.result.comment,
        [.calls[] | select(.role | startswith("repair:")) | [.role,
            (.prompt | contains("Avoid 清單是自己的建議，不是文件規則")),
            (.prompt | contains("grep:<pattern> in <path> -> N 筆")),
            (.prompt | contains("Only correct the format")),
            (.prompt | contains("Run codex; never answer for it"))]]]' <<<"${output}"
    assert_output '["agreed","https://github.com/o/r/issues/309#issuecomment-1",[["repair:codex:r1:1",true,true,true,true]]]'
}

@test "discuss: repairs an uncited comparison before recording (#342)" {
    local replies
    replies="$(_discuss_replies | jq '{"repair:compare:": ."compare:"} + . |
        ."compare:".basis=["Trust this conclusion"]')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,.result.comment,
        [.calls[] | select(.role | startswith("repair:")) | [.role,
            (.prompt | contains("Trust this conclusion")),
            (.prompt | contains("grep:<pattern> in <path> -> N 筆")),
            (.prompt | contains("Only correct the format"))]]]' <<<"${output}"
    assert_output '["agreed","https://github.com/o/r/issues/309#issuecomment-1",[["repair:compare:r1:1",true,true,true]]]'
}

@test "discuss: stops after one failed repair and reports the remaining original entries (#342)" {
    local replies
    replies="$(_discuss_replies | jq '{"repair:claude:": ."claude:"} + . |
        ."claude:".reasons=["Initial unsupported judgment"] |
        ."repair:claude:".reasons=["Still unsupported judgment"]')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,.result.failed_reasons,
        ([.calls[] | select(.role | startswith("repair:"))] | length),
        ([.calls[] | select(.role | test("^(compare|record):"))] | length)]' <<<"${output}"
    assert_output '["answer-failed",[{"agent":"claude","reason_index":1,"reason":"Still unsupported judgment"}],1,0]'
    replies="$(_discuss_replies | jq '{"repair:compare:": ."compare:"} + . |
        ."compare:".basis=["Initial unsupported basis"] |
        ."repair:compare:".basis=["doc/contract.md:1", "Still unsupported basis"]')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,.result.failed_basis,
        ([.calls[] | select(.role | startswith("repair:"))] | length),
        ([.calls[] | select(.role == "record:")] | length)]' <<<"${output}"
    assert_output '["compare-failed",[{"basis_index":2,"basis":"Still unsupported basis"}],1,0]'
}

@test "discuss: real dev box notes need no citations and both answer prompts separate them (#340)" {
    local replies json
    replies="$(_discuss_replies | jq '."claude:".notes=["`開發盒`、`dev 容器` 目前找不到用法（grep 無結果）"] |
        ."codex:".notes=["Avoid 清單是自己的建議，不是文件規則", "rc=0、輸出檔路徑、沒有要停的容器"]')"
    _discuss_run "${replies}"
    json="${output}"
    run jq -cr '[.result.status, .result.claude.notes, .result.codex.notes,
        ([.calls[] | select(.role | test("^(claude|codex):")) |
            (.schema.required | index("notes") != null) and (.schema.properties.notes.items.type == "string") and
            (.prompt | contains("Put judgments in reasons with evidence; put explanations and execution records in notes"))] | all)]' <<<"${json}"
    assert_output "[\"agreed\",[\"\`開發盒\`、\`dev 容器\` 目前找不到用法（grep 無結果）\"],[\"Avoid 清單是自己的建議，不是文件規則\",\"rc=0、輸出檔路徑、沒有要停的容器\"],true]"
}

@test "discuss: real notes stay out of comparison and appear in separate comment sections (#340)" {
    local replies
    replies="$(_discuss_replies | jq '."claude:".notes=["`開發盒`、`dev 容器` 目前找不到用法（grep 無結果）"] |
        ."codex:".notes=["Avoid 清單是自己的建議，不是文件規則", "rc=0、輸出檔路徑、沒有要停的容器"] |
        ."compare:"={status:"diverged",conclusion:"A versus B",basis:["doc/contract.md:1"],disagreements:["Choose storage"],question:"Choose A or B?"}')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,
        ([.calls[] | select(.role | test("^(compare|claude|codex):")) |
            (.prompt | test("grep 無結果|Avoid 清單|rc=0、輸出檔路徑") | not)] | all),
        (.calls[] | select(.role == "record:") | .prompt |
            contains("## Claude 說明與執行紀錄\n- `開發盒`、`dev 容器` 目前找不到用法（grep 無結果）") and
            contains("## codex 說明與執行紀錄\n- Avoid 清單是自己的建議，不是文件規則\n- rc=0、輸出檔路徑、沒有要停的容器"))]' <<<"${output}"
    assert_output '["diverged",true,true]'
}

@test "discuss: search records cite negative evidence while uncited judgments still fail (#340)" {
    local replies
    replies="$(_discuss_replies | jq '."claude:".reasons=["`開發盒`、`dev 容器` 目前找不到用法（grep 無結果）；grep:開發盒|dev 容器 in doc/ -> 0 筆"] |
        ."codex:".reasons=["grep:dev box in doc/ -> 2 筆"] |
        ."compare:".basis=["grep:開發盒|dev 容器 in doc/ -> 0 筆"]')"
    _discuss_run "${replies}"
    local json="${output}"
    run jq -cr '[.result.status, .result.failed_reasons,
        ([.calls[] | select(.role | test("^(claude|codex|compare):")) |
            (.prompt | contains("grep:<pattern> in <path> -> N 筆"))] | all)]' <<<"${json}"
    assert_output '["agreed",null,true]'
    _discuss_run "$(jq '."codex:".reasons=["Avoid 清單是自己的建議，不是文件規則"] |
        ."codex:".notes=["rc=0、輸出檔路徑、沒有要停的容器"]' <<<"${replies}")"
    run jq -cr '[.result.status, .result.failed_reasons,
        ([.calls[] | select(.role | test("^(compare|record):"))] | length)]' <<<"${output}"
    assert_output '["answer-failed",[{"agent":"codex","reason_index":1,"reason":"Avoid 清單是自己的建議，不是文件規則"}],0]'
}

@test "discuss: uncited reasons fail with the side, one-based position and original text (#335)" {
    local replies
    replies="$(_discuss_replies | jq '."claude:".reasons += ["Trust Claude"] |
        ."codex:".reasons += ["Trust Codex", "No supporting evidence"]')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,.result.rounds,.result.failed_reasons,
        ([.calls[] | select(.role | test("^(compare|record):"))] | length)]' <<<"${output}"
    assert_output '["answer-failed",1,[{"agent":"claude","reason_index":2,"reason":"Trust Claude"},{"agent":"codex","reason_index":2,"reason":"Trust Codex"},{"agent":"codex","reason_index":3,"reason":"No supporting evidence"}],0]'
}

@test "discuss: disagreement feeds back to both sides and stops at three rounds" {
    local replies
    replies="$(_discuss_replies | jq '."compare:"={status:"diverged",conclusion:"A versus B",basis:["doc/contract.md:1"],disagreements:["Choose storage"],question:"Choose A or B?"}')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,.result.rounds,([.calls[] | select(.role | test("^(claude|codex):"))] | length),
        ([.calls[] | select(.role | test("^(claude|codex):r[23]")) | (.prompt | contains("Choose storage"))] | all)]' <<<"${output}"
    assert_output '["diverged",3,6,true]'
}

@test "discuss: unresolved disagreement exposes exactly one maintainer question" {
    local replies
    replies="$(_discuss_replies | jq '."compare:"={status:"diverged",conclusion:"A versus B",basis:["doc/contract.md:1"],disagreements:["storage","latency"],question:"Choose A or B?"}')"
    _discuss_run "${replies}"
    run jq -cr '[.result.ask_maintainer, .result.conclusion]' <<<"${output}"
    assert_output '[["Choose A or B?"],"A versus B"]'
}

@test "discuss: records conclusion and cited basis with shell copied codex text" {
    local dir="${BATS_TEST_TMPDIR}/record/repo" scratch posted="${BATS_TEST_TMPDIR}/posted"
    scratch="${dir}/../.worktree/.scratch/discuss-309-0123456789abcdef"
    mkdir -p "${scratch}" "${BATS_TEST_TMPDIR}/bin" "${dir}"
    printf 'Unique codex text\ndoc/contract.md:9\n/home/private/secret\nCo-Authored-By: Claude\n' > "${scratch}/codex-r1.md"
    printf "#!/bin/sh\ncp \"\$7\" \"%s\"\necho https://github.com/o/r/issues/309#issuecomment-1\n" "${posted}" > "${BATS_TEST_TMPDIR}/bin/gh"
    chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
    DISCUSS_ARGS="$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:309,question:"q"}')"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" _discuss_run "$(_discuss_replies | jq '."nonce:"={nonce:"0123456789abcdef"} | ."record:".url="<stdout>"')" exec
    run jq -cr '[.result.status,.result.comment]' <<<"${output}"
    assert_output '["agreed","https://github.com/o/r/issues/309#issuecomment-1"]'
    run cat "${posted}"
    assert_output --partial '[claude]'
    assert_output --partial '一致（定案）'
    assert_output --partial '依據'
    assert_output --partial 'doc/contract.md:1'
    assert_output --partial '> Unique codex text'
    refute_output --partial 'Codex private answer'
    refute_output --partial '/home/private'
    refute_output --partial 'Co-Authored-By:'
}

@test "discuss: Record builds before a separate hook checked publication and removes stale bodies" {
    local dir="${BATS_TEST_TMPDIR}/record/repo" scratch posted="${BATS_TEST_TMPDIR}/posted" json replies
    scratch="${BATS_TEST_TMPDIR}/record/.worktree/.scratch/discuss-309-0123456789abcdef"
    mkdir -p "${scratch}" "${BATS_TEST_TMPDIR}/bin" "${dir}"
    printf 'Unique codex text\ndoc/contract.md:9\n' > "${scratch}/codex-r1.md"
    printf "#!/bin/sh\ncp \"\$7\" \"%s\"\necho https://github.com/o/r/issues/309#issuecomment-1\n" "${posted}" > "${BATS_TEST_TMPDIR}/bin/gh"
    chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
    DISCUSS_ARGS="$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,issue:309,question:"q"}')"
    replies="$(_discuss_replies | jq '."record:".url="<stdout>"')"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" _discuss_run "${replies}" exec-hooks
    json="${output}"
    run jq -cr '[.result.status,.result.comment]' <<<"${json}"
    assert_output '["agreed","https://github.com/o/r/issues/309#issuecomment-1"]'
    run jq -cr --arg body "${scratch}/body.md" '[
        (.ran | length == 2), (.ran[0].rc == 0), (.ran[1].rc == 0),
        (.ran[0].cmd | contains("gh issue comment") | not),
        (.ran[1].cmd == ("gh issue comment 309 --repo '\''o/r'\'' --body-file '\''" + $body + "'\''"))
    ]' <<<"${json}"
    assert_output '[true,true,true,true,true]'
    run cat "${posted}"
    assert_output --partial '> Unique codex text'
    # A failed rebuild must delete the old body and never attempt publication.
    rm "${scratch}/codex-r1.md" "${posted}"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" _discuss_run "${replies}" exec-hooks
    run jq -cr '[.result.status, (.ran | length), (.ran[0].rc != 0)]' <<<"${output}"
    assert_output '["record-failed",1,true]'
    [ ! -e "${scratch}/body.md" ]
    [ ! -e "${posted}" ]
}

@test "discuss: deriving a decision requires cited evidence and records no maintainer question" {
    local replies
    replies="$(_discuss_replies | jq '."compare:".status="derived"')"
    _discuss_run "${replies}"
    run jq -cr '[.result.status,.result.rounds,.result.ask_maintainer]' <<<"${output}"
    assert_output '["derived",1,[]]'
    _discuss_run "$(jq '."compare:".basis=["Trust me"]' <<<"${replies}")"
    run jq -cr '[.result.status,([.calls[] | select(.role == "record:")] | length)]' <<<"${output}"
    assert_output '["compare-failed",0]'
}

@test "pr-loop CI fixes explicitly run only lint and touched specs locally (#326, #756)" {
    run _pl_run
    assert_success
    run jq -r '.calls[] | select(.role == "ci:#7") | .prompt' <<<"${output}"
    assert_output --partial 'Locally run only just test lint and touched specs'
    assert_output --partial 'Never run just test changed or a whole tier locally; CI runs every tier'
}


# Start two workflow fixtures together, with separate nonce replies and model files.
_scratch_parallel_run() {
    local template="$1" issue="$2" replies="$3" dir="${BATS_TEST_TMPDIR}/repo"
    local nonce scratch args pid first_pid
    mkdir -p "${dir}" "${BATS_TEST_TMPDIR}/bin"
    cat > "${BATS_TEST_TMPDIR}/bin/gh" <<'SH'
#!/bin/sh
if [ "$1 $2" = 'issue view' ]; then echo '{"comments":[]}'; exit 0; fi
cp "$7" "$(dirname "$7")/posted.md"
printf 'https://github.com/o/r/issues/%s#issuecomment-1\n' "$3"
SH
    chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
    for nonce in 0123456789abcdef fedcba9876543210; do
        scratch="${dir}/../.worktree/.scratch/${template%%-verify}-${issue}-${nonce}"
        mkdir -p "${scratch}"
        printf 'Only model output %s\n' "${nonce}" > "${scratch}/codex-r1.md"
        cp "${scratch}/codex-r1.md" "${scratch}/codex.md"
        printf 'Only research output %s\n' "${nonce}" > "${scratch}/agy.md"
        echo gemini-test > "${scratch}/agy-models.txt"
        args="$(jq -cn --arg d "${dir}" --argjson i "${issue}" '{repo:"o/r",repoDir:$d,issue:$i,question:"q"}')"
        PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs"             "${WF_DIR}/${template}.js" "${args}"             "$(jq --arg n "${nonce}" '."nonce:".nonce=$n | ."record:".url="<stdout>"' <<<"${replies}")"             exec-record > "${BATS_TEST_TMPDIR}/${nonce}.json" &
        pid=$!
        if [ -z "${first_pid:-}" ]; then first_pid="${pid}"; fi
    done
    wait "${first_pid}"
    wait "${pid}"
}

_scratch_assert_isolated() {
    local template="$1" issue="$2" expected_status="$3" nonce other scratch
    for nonce in 0123456789abcdef fedcba9876543210; do
        other=0123456789abcdef
        if [ "${nonce}" = "${other}" ]; then other=fedcba9876543210; fi
        scratch="${BATS_TEST_TMPDIR}/.worktree/.scratch/${template%%-verify}-${issue}-${nonce}"
        run jq -cr --arg s "${scratch}" --arg other "${other}" '[.error,.result.status,
            ([.calls[] | select(.role | startswith("nonce:") | not) |
                (.prompt | contains($s)) and (.prompt | contains($other) | not)] | all)]'             "${BATS_TEST_TMPDIR}/${nonce}.json"
        assert_output "[null,\"${expected_status}\",true]"
        run cat "${scratch}/posted.md"
        assert_success
        assert_output --partial "Only model output ${nonce}"
        refute_output --partial "${other}"
    done
}

@test "discuss: concurrent same-issue runs read and publish only their own scratch files (#345)" {
    run _scratch_parallel_run discuss 309 "$(_discuss_replies)"
    assert_success
    _scratch_assert_isolated discuss 309 agreed
}

@test "research-verify: concurrent same-issue runs read and publish only their own scratch files (#345)" {
    run _scratch_parallel_run research-verify 7 "$(_rv_ok_replies)"
    assert_success
    _scratch_assert_isolated research-verify 7 recorded
}

@test "run identifier: pr-loop logs the issue first and prefixes every agent label (#313)" {
    local extra json
    for extra in '{"issue":313}' '{"issue":319,"mode":"light"}' '{"issue":129,"codex":"off","implementer":"claude"}'; do
        run _pl_run "${extra}"
        assert_success
        json="${output}"
        run jq -e --arg id "pr-loop #$(jq -r '.issue' <<<"${extra}")" '
            .error == null and .logs[0] == $id and (.calls | length > 0)
            and ([.calls[].label | startswith($id + " ")] | all)' <<<"${json}"
        assert_success
    done
    for extra in codex claude; do
        run _pl_blocked_run "${extra}"
        assert_success
        run jq -e '.error == null and .logs[0] == "pr-loop #283"
            and ([.calls[].label | startswith("pr-loop #283 ")] | all)
            and ([.calls[].role | startswith("fix:")] | any)' <<<"${output}"
        assert_success
    done
}

@test "run identifier: fanout logs the issue list before its child workflows (#313)" {
    local issues json
    for issues in '[215,264]' '[319]'; do
        run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${FANOUT}" \
            "$(jq -cn --arg dir "${REPO_ROOT}" --argjson issues "${issues}" \
                '{runTag:"test-run",repo:"o/r",repoDir:$dir,items:[$issues[] | {issue:.,branch:"b",name:"n",task:"t"}]}')" '{}'
        assert_success
        json="${output}"
        run jq -e --argjson issues "${issues}" '
            .error == null and .logs[0] == ("fanout " + ($issues | map(tostring) | join("+")))
            and [.workflowCalls[].args.issue] == $issues
            and ([.calls[].label | test("^pr-loop #[0-9]+ ")] | all)' <<<"${json}"
        assert_success
    done
}

@test "run identifier: research logs the issue first and prefixes every agent label (#313)" {
    local issue json
    for issue in 129 313; do
        run _rv_run "{\"repo\":\"o/r\",\"repoDir\":\"/w\",\"issue\":${issue},\"question\":\"q\"}" \
            "$(_rv_ok_replies | jq --arg url "https://github.com/o/r/issues/${issue}#issuecomment-1" '.["record:"].url = $url')"
        assert_success
        json="${output}"
        run jq -e --arg id "research #${issue}" '
            .error == null and .result.status == "recorded" and .logs[0] == $id
            and (.calls | length > 0) and ([.calls[].label | startswith($id + " ")] | all)' <<<"${json}"
        assert_success
    done
}

@test "run identifier: discuss logs the issue first and prefixes normal and repair agent labels (#313)" {
    local issue replies json
    for issue in 319 313; do
        replies="$(_discuss_replies | jq --arg url "https://github.com/o/r/issues/${issue}#issuecomment-1" '
            .["record:"].url = $url | .["repair:codex:"] = .["codex:"]
            | .["repair:compare:"] = .["compare:"]
            | .["codex:"].reasons = ["uncited"] | .["compare:"].basis = ["uncited"]')"
        DISCUSS_ARGS="{\"repo\":\"o/r\",\"repoDir\":\"/w\",\"issue\":${issue},\"question\":\"q\"}" \
            _discuss_run "${replies}"
        json="${output}"
        run jq -e --arg id "discuss #${issue}" '
            .error == null and .result.status == "agreed" and .logs[0] == $id
            and ([.calls[].label | startswith($id + " ")] | all)
            and ([.calls[].role | startswith("repair:codex:")] | any)
            and ([.calls[].role | startswith("repair:compare:")] | any)' <<<"${json}"
        assert_success
    done
}

@test "doc/workflow.md requires milestone acceptance hand-off evidence from real user entries" {
    run sed -n '/^## milestone 驗收 PR 交出前檢查清單$/,/^## /p' "${REPO_ROOT}/doc/workflow.md"
    assert_success
    assert_output --partial 'milestone-gate'
    assert_output --partial 'verify-all'
    assert_output --partial 'just test accept-all'
    assert_output --partial '全部成功'
    assert_output --partial '[交出 milestone 驗收 PR](#交出-milestone-驗收-pr) 的範本'
    assert_output --partial '每個目標'
    assert_output --partial '第 5 節'
    assert_output --partial '--allow-real-box'
    assert_output --partial '備份與還原'
    assert_output --partial '貼出輸出'
    assert_output --partial '無法安全執行'
    assert_output --partial '維護者'
}

@test "CI acceptance tracking keeps issue 363 open until fixed-head evidence exists" {
    run sed -n '/^### CI job 驗收追蹤(#363)$/,/^## /p' "${REPO_ROOT}/doc/workflow.md"
    assert_success
    assert_output --partial 'Refs #363'
    assert_output --partial '#363 保持開啟'
    assert_output --partial '#157'
    assert_output --partial 'F1'
    assert_output --partial "固定 head 實跑，附上同一次 CI run 中兩種架構的 \`verify-all\` 成功證據及必要驗收結果"
    assert_output --partial '沒有取得 F1 的 CI RED'
    assert_output --partial '歷史上實際取得的是缺少 Ghostty 與舊版'
    assert_output --partial 'RED'
    assert_output --partial '成功證據'
    assert_output --partial 'skipped'
}

@test "pr-loop: branches and opens PRs against the selected base in every mode (#364)" {
    local base mode implementer extra json
    for base in main m3/5-acceptance; do
        for mode in full light; do
            for implementer in codex claude; do
                extra="$(jq -cn --arg b "${base}" --arg m "${mode}" --arg i "${implementer}" \
                    '{mode:$m,implementer:$i} + (if $b == "main" then {} else {base:$b} end)')"
                run _pl_run "${extra}"
                assert_success
                json="${output}"
                run jq -e --arg b "${base}" '
                    .error == null and .result.ciState == "green" and
                    (.calls[] | select(.role | startswith("implement:")) | .prompt |
                        contains("git worktree add -b b /.worktree/n origin/" + $b)) and
                    (.calls[] | select(.role | test("^(implement|publish):")) | .prompt |
                        select(contains("gh pr create")) | contains("--base " + $b + " --head b")) and
                    ([.calls[].prompt | test("gh pr merge|mergePullRequest|HEAD:main")] | any | not)
                ' <<<"${json}"
                assert_success
            done
        done
    done
}

@test "pr-loop: CI and independent review use the selected base (#364)" {
    local mode implementer json
    for mode in full light; do
        for implementer in codex claude; do
            run _pl_run "$(jq -cn --arg m "${mode}" --arg i "${implementer}" \
                '{mode:$m,implementer:$i,base:"m3/5-acceptance"}')"
            assert_success
            json="${output}"
            run jq -e '
                .error == null and .result.ciState == "green" and
                (.calls[] | select(.role | startswith("locate:")) | .prompt |
                    contains("--base m3/5-acceptance")) and
                (.calls[] | select(.role | startswith("ci:")) | .prompt |
                    contains("base m3/5-acceptance") and contains("baseRefName") and
                    contains("mismatch") and contains("return state \"red\"")) and
                (.calls[] | select(.role | startswith("review:")) | .prompt |
                    contains("origin/m3/5-acceptance...HEAD")) and
                ([.calls[].prompt | contains("origin/main") or contains("sync with main by merging")] | any | not) and
                ([.calls[].prompt | select(contains("--diff-filter=ACMR"))] | length > 0 and
                    all(test("git diff --name-only --diff-filter=ACMR [^ ]*origin/m3/5-acceptance[^ ]*[.][.][.]HEAD")))
            ' <<<"${json}"
            assert_success
        done
    done
}

@test "milestone-fanout: forwards its selected base to every child, defaulting to main (#364)" {
    local base mode extra json
    for base in main m3/5-acceptance; do
        for mode in full light; do
            extra="$(jq -cn --arg b "${base}" --arg m "${mode}" \
                '{mode:$m} + (if $b == "main" then {} else {base:$b} end)')"
            run _fanout_batches "${extra}"
            assert_success
            json="${output}"
            run jq -e --arg b "${base}" '
                .error == null and (.result | length == 23) and
                ([.children[].args.base == $b] | all)
            ' <<<"${json}"
            assert_success
        done
    done
}

# Resume probes run against real branches/worktrees; CI/review are agent stand-ins.
_pl_resume_job_fixture() {
    local src="$1" body="$2"
    mkdir -p "${src}/.agents/script"
    printf "mod dev '.agents/script/justfile.dev'\n" >"${src}/justfile"
    printf "mod job 'justfile.job'\n" >"${src}/.agents/script/justfile.dev"
    printf 'help:\n    @%s\n' "$body" >"${src}/.agents/script/justfile.job"
}

_pl_resume_setup() {
    local root="${BATS_TEST_TMPDIR}"
    git init -q --bare "${root}/remote"
    git init -q "${root}/src"
    git -C "${root}/src" config user.name Tester
    git -C "${root}/src" config user.email '1+tester@users.noreply.github.com'
    if [[ "${1:-}" == legacy ]]; then
        mkdir -p "${root}/src/.agents/script"
        printf "mod job '.agents/script/justfile.job'\n" >"${root}/src/justfile"
        printf 'help:\n    @printf "job help\\n"\n' >"${root}/src/.agents/script/justfile.job"
    else
        _pl_resume_job_fixture "${root}/src" 'printf "job help\n"'
    fi
    git -C "${root}/src" add justfile .agents/script/
    git -C "${root}/src" commit -qm initial --allow-empty
    git -C "${root}/src" branch -M main
    git -C "${root}/src" remote add origin "${root}/remote"
    git -C "${root}/src" push -q origin main
    git -C "${root}/src" update-ref refs/remotes/origin/acceptance HEAD
    git -C "${root}/src" worktree add -qb b "${root}/.worktree/n"
    mkdir -p "${root}/src/.claude/workflows"
    cp "${PR_LOOP}" "${root}/src/.claude/workflows/pr-loop.js"
}

# Only codex's detached wrapper writes completion artifacts.
_pl_resume_codex_complete() {
    local root="${BATS_TEST_TMPDIR}"
    mkdir -p "${root}/.worktree/.scratch/n"
    printf '0\n' > "${root}/.worktree/.scratch/n/implement.rc"
    printf 'finished\n' > "${root}/.worktree/.scratch/n/implement.md"
}

_pl_resume_run() {
    local extra="$1" template="${2:-${PR_LOOP}}" root="${BATS_TEST_TMPDIR}" replies
    replies='{"implement:":{"status":"ready","reason":""},"publish:":{"pr":7,"sha":"abc"},"stage-check:":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},"prepare:":{"state":"<stdout>"},"locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"answer":"可合併","suggestions":[]}}'
    if [[ $# -ge 3 ]]; then
        replies="$(jq -c --argjson review "$3" '.["review:"] = $review' <<<"${replies}")"
    fi
    local args
    args="$(jq -cn --arg d "${root}/src" --argjson a "${extra}" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:386,branch:"b",name:"n",task:"t"} + $a')"
    PATH="${PL_NODE_PATH:-${PATH}}" node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${template}" \
        "${args}" "${replies}" exec-resume
}

# Wrap the gh stub in bin dir $1 so --jq filters its output, as gh's
# built-in jq does; jq stays out of the PATH the tooling runs with (#1104).
_gh_builtin_jq() {
    local bin="$1" jq_bin
    jq_bin="$(command -v jq)"
    mv "${bin}/gh" "${bin}/gh-raw"
    cat > "${bin}/gh" <<SH
#!/usr/bin/env bash
args=() expr=''
while [[ \$# -gt 0 ]]; do
    if [[ "\$1" == --jq ]]; then expr="\$2"; shift 2; continue; fi
    args+=("\$1"); shift
done
[[ -n "\${expr}" ]] || exec '${bin}/gh-raw' "\${args[@]}"
out="\$('${bin}/gh-raw' "\${args[@]}")" || exit
printf '%s\\n' "\${out}" | '${jq_bin}' -r "\${expr}" || exit 1
SH
    chmod +x "${bin}/gh"
}

@test "pr-loop resume: an empty branch without a PR enters implementation in its worktree (#403)" {
    _pl_resume_setup
    local root="${BATS_TEST_TMPDIR}" extra json before
    before="$(git -C "${root}/.worktree/n" rev-parse HEAD)"
    mkdir -p "${root}/bin"
    printf '#!/bin/sh\nprintf "[]\\n"\n' > "${root}/bin/gh"
    chmod +x "${root}/bin/gh"
    _gh_builtin_jq "${root}/bin"
    for extra in '{"implementer":"codex"}' '{"implementer":"claude"}' '{"mode":"light"}'; do
        PATH="${root}/bin:${PATH}" run _pl_resume_run "${extra}"
        assert_success
        json="${output}"
        run jq -e '.error == null and .result.pr == 7 and .result.ciState == "green" and
            ([.calls[].role | startswith("implement:")] | map(select(.)) | length) == 1 and
            (.calls[] | select(.role | startswith("implement:")) | .prompt |
                contains("existing worktree") and contains("/.worktree/n") and
                (contains("git worktree add") | not)) and
            ([.calls[].role] | index("implement:#386") < index("ci:#7"))' <<<"${json}"
        assert_success
        run git -C "${root}/.worktree/n" rev-parse HEAD
        assert_output "${before}"
        run git -C "${root}/.worktree/n" branch --show-current
        assert_output b
    done
}

@test "pr-loop resume: the open-PR count needs no host jq (#1104)" {
    _pl_resume_setup
    local root="${BATS_TEST_TMPDIR}" nojq
    nojq="$(_path_without_jq)"
    mkdir -p "${root}/bin"
    printf '#!/bin/sh\nprintf "[]\\n"\n' > "${root}/bin/gh"
    chmod +x "${root}/bin/gh"
    _gh_builtin_jq "${root}/bin"
    PL_NODE_PATH="${root}/bin:${nojq}" run _pl_resume_run '{"implementer":"claude"}'
    assert_success
    run jq -e '.error == null and .result.pr == 7 and .result.ciState == "green" and
        ([.calls[].role] | index("implement:#386") < index("ci:#7"))' <<<"${output}"
    assert_success
    printf '#!/bin/sh\nprintf "[{\\"number\\":7}]\\n"\n' > "${root}/bin/gh-raw"
    PL_NODE_PATH="${root}/bin:${nojq}" run _pl_resume_run '{"implementer":"claude"}'
    assert_success
    run jq -e '.error == null and ([.calls[].role | startswith("implement:")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop resume: implementation retains diagnosis and points its brief at state (#403)" {
    _pl_resume_setup
    local root="${BATS_TEST_TMPDIR}" extra json
    mkdir -p "${root}/bin" "${root}/.worktree/n/.agents/state"
    printf '#!/bin/sh\nprintf "[]\\n"\n' > "${root}/bin/gh"
    chmod +x "${root}/bin/gh"
    _gh_builtin_jq "${root}/bin"
    printf 'existing diagnosis\n' > "${root}/.worktree/n/.agents/state/diagnosis.md"
    for extra in '{"implementer":"codex"}' '{"implementer":"claude"}' '{"mode":"light"}'; do
        PATH="${root}/bin:${PATH}" run _pl_resume_run "${extra}"
        assert_success
        json="${output}"
        run jq -e --arg state "${root}/.worktree/n/.agents/state/" '
            .error == null and .result.pr == 7 and
            (.calls[] | select(.role | startswith("implement:")) | .prompt |
                (if contains("brief:\n") then split("brief:\n")[1] else . end) |
                contains($state) and contains("diagnosis") and contains("Preserve"))' <<<"${json}"
        assert_success
        run cat "${root}/.worktree/n/.agents/state/diagnosis.md"
        assert_output 'existing diagnosis'
    done
}

@test "pr-loop resume: reuses a registered legacy worktree for the existing branch (#1165)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    local root="${BATS_TEST_TMPDIR}" legacy
    legacy="${root}/worktree/old name"
    mkdir -p "${root}/worktree"
    git -C "${root}/src" worktree move "${root}/.worktree/n" "${legacy}"

    run _pl_resume_run '{"pr":7}'
    assert_success
    run jq -cr --arg wt "${legacy}" '[
        .result.ciState,
        any(.calls[]; .role == "ci:#7" and (.prompt | contains($wt))),
        any(.calls[]; (.role | startswith("review:")) and (.prompt | contains($wt)))
    ]' <<<"${output}"
    assert_output '["green",true,true]'
    assert [ ! -e "${root}/.worktree/n" ]
    run git -C "${legacy}" branch --show-current
    assert_output b
}

@test "pr-loop resume: existing PR goes straight to CI and independent review (#386)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    run _pl_resume_run '{"pr":7,"base":"acceptance","gates":["just test lint","just test unit test/unit/workflow_spec.bats"]}'
    assert_success
    local json="${output}"
    run jq -e '.error == null and .result.pr == 7 and .result.reviewVerdict == "mergeable" and
        ([.calls[].role | test("^(implement|publish|locate):")] | any | not) and
        (.calls[] | select(.role == "ci:#7") | .prompt | contains("base acceptance")) and
        (.calls[] | select(.role | startswith("review:")) | .prompt | contains("origin/acceptance...HEAD"))' <<<"${json}"
    assert_success
    run git -C "${BATS_TEST_TMPDIR}/.worktree/n" branch --show-current
    assert_output b
}

@test "pr-loop resume: unpublished local commits pass gates and publish before CI (#386)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    git -C "${BATS_TEST_TMPDIR}/.worktree/n" commit -qm 'feat: pending' -m 'Refs: #386' --allow-empty
    local before json
    before="$(git -C "${BATS_TEST_TMPDIR}/.worktree/n" rev-parse HEAD)"
    run _pl_resume_run '{"base":"acceptance","gates":["just test lint","just test unit test/unit/workflow_spec.bats"]}'
    assert_success
    json="${output}"
    run jq -e '.error == null and .result.pr == 7 and .result.reviewVerdict == "mergeable" and
        ([.calls[].role | startswith("implement:")] | any | not) and
        (.calls[] | select(.role == "gates:Resume-publish") | .prompt |
            contains("-- just test lint`") and contains("-- just test unit test/unit/workflow_spec.bats`")) and
        (.calls[] | select(.role | startswith("publish:")) | .prompt |
            contains("git push -u origin b") and contains("--base acceptance --head b") and
            contains("Refs: #386") and contains("noreply") and contains("Body starts with [claude]"))' <<<"${json}"
    assert_success
    run git -C "${BATS_TEST_TMPDIR}/.worktree/n" rev-parse HEAD
    assert_output "${before}"
}

@test "pr-loop resume: Claude paths resume clean committed work without codex output (#417)" {
    _pl_resume_setup
    local root="${BATS_TEST_TMPDIR}" extra
    git -C "${root}/.worktree/n" commit -qm pending -m 'Refs: #417' --allow-empty
    for extra in '{"mode":"light"}' '{"mode":"light","pr":7}' \
        '{"implementer":"claude"}' '{"implementer":"claude","pr":7}' \
        '{"implementer":"claude","codex":"off"}' '{"implementer":"claude","codex":"off","pr":7}'; do
        run _pl_resume_run "${extra}"
        assert_success
        run jq -e '.error == null and .result.pr == 7 and .result.ciState == "green" and
            ([.calls[].role | startswith("implement:")] | any | not) and
            ([.calls[].role | startswith("ci:")] | any)' <<<"${output}"
        assert_success
    done
}

@test "pr-loop resume: light requires independent diff review before publishing pending commits (#386)" {
    _pl_resume_setup
    git -C "${BATS_TEST_TMPDIR}/.worktree/n" commit -qm 'feat: pending' -m 'Refs: #386' --allow-empty
    local review json extra
    for extra in '{"mode":"light"}' '{"mode":"light","pr":7}'; do
        for review in '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' '{"verdict":"blocked","defects":["required fix"],"limitations":[],"suggestions":[],"answer":"ok"}' null; do
            run _pl_resume_run "${extra}" "${PR_LOOP}" "${review}"
            assert_success
            json="${output}"
            run jq -e --argjson review "${review}" '.error == null and
                ([.calls[].role | startswith("implement:")] | any | not) and
                ([.calls[].role] | index("review:#386:light")) != null and
                (if $review.verdict == "mergeable" then
                    .result.ciState == "green" and .result.blockingLeft == [] and
                    ([.calls[].role] | index("review:#386:light") < index("ci:#7")) and
                    ([.calls[].role] | if index("publish:#386:resume") == null then true
                        else index("review:#386:light") < index("publish:#386:resume") end)
                else .result.ciState == "none" and (.result.blockingLeft | length) > 0 and
                    ([.calls[].role | test("^(publish|ci):")] | any | not) end)' <<<"${json}"
            assert_success
        done
    done
}

@test "pr-loop resume: missing worktree is recreated without changing branch history (#386)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    local root="${BATS_TEST_TMPDIR}" before
    git -C "${root}/.worktree/n" commit -qm 'feat: pending' -m 'Refs: #386' --allow-empty
    before="$(git -C "${root}/.worktree/n" rev-parse HEAD)"
    git -C "${root}/src" worktree remove "${root}/.worktree/n"
    run _pl_resume_run '{"pr":7}'
    assert_success
    run jq -e '.error == null and .result.pr == 7 and .result.reviewVerdict == "mergeable" and
        ([.calls[].role | startswith("implement:")] | any | not)' <<<"${output}"
    assert_success
    run git -C "${root}/.worktree/n" rev-parse HEAD
    assert_output "${before}"
    run git -C "${root}/.worktree/n" branch --show-current
    assert_output b
}

@test "milestone-fanout resume: items retain their PR and custom gates (#386)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    run _pl_resume_run '{"base":"acceptance","items":[{"issue":386,"branch":"b","name":"n","task":"t","pr":7,"gates":["just test lint","just test unit test/unit/workflow_spec.bats"]}]}' "${FANOUT}"
    assert_success
    run jq -e '.error == null and .result[0].pr == 7 and .result[0].reviewVerdict == "mergeable" and
        .workflowCalls[0].args.pr == 7 and .workflowCalls[0].args.base == "acceptance" and
        (.calls[] | select(.role == "ci:#7") | .prompt | contains("before pushing run just test lint && just test unit test/unit/workflow_spec.bats")) and
        ([.calls[].role | startswith("implement:")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop resume: CI success cannot bypass the published HEAD guard (#386)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    local root="${BATS_TEST_TMPDIR}"
    local replies='{"prepare:":{"state":"<stdout>"},"ci:":{"state":"green","sha":"abc"},"stage-check:":{"evidence":"{\"status\":\"\",\"localHead\":\"unpushed\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}}'
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${root}/src" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:386,branch:"b",name:"n",task:"t",pr:7}')" \
        "${replies}" exec-resume
    assert_success
    run jq -e '.error == null and .result.codexVerdict == "blocked" and
        (.result.blockingLeft[0] | contains("local HEAD: unpushed")) and
        ([.calls[].role | startswith("review:")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop resume: a deleted worktree with stale registration can be recreated (#386)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    local root="${BATS_TEST_TMPDIR}" before
    before="$(git -C "${root}/.worktree/n" rev-parse HEAD)"
    rm -rf "${root}/.worktree/n"
    run _pl_resume_run '{"pr":7}'
    assert_success
    run jq -e '.error == null and .result.reviewVerdict == "mergeable"' <<<"${output}"
    assert_success
    run git -C "${root}/.worktree/n" rev-parse HEAD
    assert_output "${before}"
}

@test "pr-loop resume: existing PR gates and pushes local-ahead commits before CI (#396)" {
    _pl_stage_setup
    git -C "${BATS_TEST_TMPDIR}/.worktree/n" commit -qm 'fix: pending' -m 'Refs: #396' --allow-empty
    local root="${BATS_TEST_TMPDIR}" replies json
    replies='{"prepare:":{"state":"resume"},"push-check:":{"status":"pushed"},"stage-check:":{"evidence":"<stdout>"},"ci:":{"state":"green","sha":"abc"},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}}'
    PATH="${root}/bin:${PATH}" run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${root}/src" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:396,branch:"b",name:"n",task:"t",pr:7}')" \
        "${replies}" exec-resume-push
    assert_success
    json="${output}"
    run jq -e '.error == null and .result.reviewVerdict == "mergeable" and
        ([.calls[].role] | index("gates:Resume-push") < index("push-check:Resume:#7") and
            index("push-check:Resume:#7") < index("ci:#7"))' <<<"${json}"
    assert_success
    run git --git-dir="${root}/remote" rev-parse refs/heads/b
    local remote="${output}"
    run git -C "${root}/.worktree/n" rev-parse HEAD
    assert_output "${remote}"
    assert [ ! -e "${root}/gates" ]
}

@test "pr-loop resume: unpushed CI repair blocks without publication or review (#396)" {
    _pl_stage_setup
    local root="${BATS_TEST_TMPDIR}" replies json
    replies='{"prepare:":{"state":"resume"},"push-check:":{"status":"pushed"},"stage-check:":{"evidence":"<stdout>"},"ci:":{"state":"green"},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}}'
    PL_ACTION=unpushed PATH="${root}/bin:${PATH}" run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${root}/src" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:396,branch:"b",name:"n",task:"t",pr:7}')" \
        "${replies}" exec-resume-push
    assert_success
    json="${output}"
    run jq -e '.error == null and .result.codexVerdict == "blocked" and
        (.result.blockingLeft[0] | contains("Resume check failed")) and
        ([.calls[].role | test("^(push-check|review):")] | any | not) and
        ([.calls[].role | select(startswith("ci:"))] | length) == 1' <<<"${json}"
    assert_success
    assert [ ! -e "${root}/gates" ]
    run git --git-dir="${root}/remote" rev-parse refs/heads/b
    assert_output "${PL_BEFORE}"
    run git -C "${root}/.worktree/n" rev-parse HEAD
    refute_output "${PL_BEFORE}"
    run git -C "${root}/.worktree/n" status --porcelain
    assert_output ''
}

@test "pr-loop (node): diverged fix history blocks without gates or force push (#396)" {
    _pl_stage_setup
    run _pl_stage_run codex diverged
    assert_success
    local json="${output}"
    run jq -e '.error == null and .result.codexVerdict == "blocked" and
        (.result.blockingLeft[0] | contains("history diverged")) and
        ([.calls[].role | startswith("push-check:")] | any | not) and
        ([.calls[].role | select(startswith("ci:"))] | length) == 1' <<<"${json}"
    assert_success
    assert [ ! -e "${BATS_TEST_TMPDIR}/gates" ]
    run git --git-dir="${BATS_TEST_TMPDIR}/remote" rev-parse refs/heads/b
    local remote="${output}"
    run git -C "${BATS_TEST_TMPDIR}/.worktree/n" rev-parse HEAD
    refute_output "${remote}"
}

@test "milestone goal mapping has one documented template accepted by the hook parser (#407)" {
    local table="${BATS_TEST_TMPDIR}/goal-table" goal
    printf '## 目標對照\n' >"${table}"
    awk '
        /^## milestone 驗收 PR 交出前檢查清單$/ { active=1; next }
        /^## 交出 milestone 驗收 PR$/ { active=1; next }
        /^## / { active=0 }
        active && /^\|/ { print }
    ' "${REPO_ROOT}/doc/workflow.md" >>"${table}"
    goal="$(awk -F '|' '/^\|/ { goal=$2 } END {
        sub(/^[[:space:]]*/, "", goal); sub(/[[:space:]]*$/, "", goal); print goal
    }' "${table}")"
    assert [ -n "${goal}" ]
    run awk -v goal="${goal}" -f "${REPO_ROOT}/.agents/hook/lib/ready_table.awk" "${table}"
    assert_success
    # One header, one separator and one example row: other sections link here.
    assert [ "$(awk '/^\|/ { count++ } END { print count+0 }' "${table}")" -eq 3 ]
}

_handover_run() {
    local replies="${2:-}"
    [[ -n "${replies}" ]] || replies='{}'
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" "$1" "${replies}"
    assert_success
}

@test "milestone-handover rejects invalid arguments before any agent runs (#412)" {
    local args
    for args in '{}' '{"repo":"bad","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1}' \
        '{"repo":"o/r","repoDir":"relative","base":"m3/5-acceptance","pr":1}' \
        '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":0}' \
        '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1,"safeRun":"yes"}' \
        '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1,"milestoneIssue":0}'; do
        _handover_run "${args}"
        jq -e '.error | contains("milestone-handover: invalid args.")' <<<"${output}"
        jq -e '.calls == []' <<<"${output}"
    done
}

_handover_replies() {
    jq -n '{"sync:":{state:"synced",repoDir:"/tmp/acceptance",sha:("a" * 40)},"head:":{sha:("a" * 40),labels:["milestone-gate"],milestoneIssue:5,
        checks:(["verify-all (ubuntu-latest)","verify-all (ubuntu-24.04-arm)","ci-passed"] |
            map({name:.,status:"COMPLETED",conclusion:"SUCCESS",url:"https://github.com/o/r/actions/runs/1"}))},
        "full-run:":{state:"green",line:("full-run: " + ("a" * 40) + " completed success run=9")},
        "artifact-check:":{ok:true},"scratch:":{ok:true},"findings:":{content:"findings: output\n"},"artifact-write:":{ok:true},
        "review:":{line:("交出判定：可交出 head=" + ("a" * 40))},
        "snapshot:":{equal:true,digests:{before:("a" * 64),after:("a" * 64)},diff:[]},
        "independent-cleanup:":{restored:true,childrenStopped:true},"independent-claude-cleanup:":{restored:true,childrenStopped:true},
        "independent-codex:":"No defects; config restored.","independent-claude:":"No defects; config restored.",
        "independent-assess:":{codex:{defects:[],insufficientEvidence:[],pendingHuman:[],passingEvidence:[]},claude:{defects:[],insufficientEvidence:[],pendingHuman:[],passingEvidence:[]}},
        "independent-publish:":{sha:("a" * 40),line:("交出判定：可交出 head=" + ("a" * 40)),reports:["https://github.com/o/r/pull/7#issuecomment-2","https://github.com/o/r/pull/7#issuecomment-3"],reviewUrl:"https://github.com/o/r/pull/7#issuecomment-1",url:"https://github.com/o/r/pull/7#issuecomment-4"},
        "machine:":{content:"machine: output\n"},"evidence:":{evidenceContent:"evidence: output\n",readyContent:"ready: output\n"}} | ."sync:".checks=."head:".checks | ."evidence:" += {sha:."head:".sha,checks:."head:".checks}'
}

@test "milestone-handover (node): any repoDir spelling yields normalized codex -C/-o paths (#1098)" {
    local dir sha
    sha="$(printf 'a%.0s' {1..40})"
    while IFS= read -r dir; do
        _handover_run "$(jq -cn --arg d "${dir}" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')" \
            "$(_handover_replies | jq -c --arg d "${dir}" '."sync:".repoDir = $d')"
        run jq -cr --arg sha "${sha}" '[(.calls[] | select(.role | test("^(sync|review):")) | .prompt | [
            (contains("work ONLY inside \"/a/b/src\"")),
            (contains("/../") or contains("/./") or contains("/a//") or contains("src//") | not)]),
            (.calls[] | select(.role == "review:") | .prompt |
                contains("codex exec --skip-git-repo-check -C '\''/a/b/src'\'' -o '\''/a/b/src/.agents/state/milestone-handover-7-" + $sha + "/codex-result.json'\''"))]' <<<"${output}"
        assert_output '[[true,true],[true,true],true]'
    done < <(_wf_repo_dir_spellings)
    run _wf_same_norm_path "${WF_DIR}/milestone-handover.js"
    assert_success
}

@test "milestone-handover defers every PR comment until both independent reports are ready (#603)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '
        (.calls | map(.role)) as $stages |
        ($stages | index("independent-publish:")) as $publish |
        .result.status == "prepared" and
        ($stages | index("independent-codex:") < $publish and index("independent-claude-cleanup:") < $publish) and
        ([.calls[:$publish][] | select(.prompt | test("gh pr comment|gh pr review|gh api.*comments"))] | length) == 0 and
        (.calls[] | select(.role == "independent-publish:") | .prompt |
            index("independent-codex-report.md\u0027`") < index("Read both posted comments back") and
            index("independent-claude-report.md\u0027`") < index("Read both posted comments back") and
            index("Read both posted comments back") < index("BEGIN CODEX TASK") and
            index("END CODEX TASK") < index("write and post independent-verdict.md") and
            contains("Post the existing codex.md verbatim yourself") and
            contains("Claude must never post or retype the codex comment"))' <<<"${output}"
    assert_success
}

@test "milestone-handover prepares evidence in ordered unstructured stages without publishing readiness (#412)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    jq -e '.result.status == "prepared" and
        [.calls[].role] == ["sync:","head:","full-run:","scratch:","findings:","artifact-write:Findings","artifact-check:Review","review:","artifact-check:Machine","machine:","artifact-write:Machine","snapshot:codex-before","independent-codex:","independent-cleanup:","snapshot:codex-after","snapshot:claude-before","independent-claude:","independent-claude-cleanup:","snapshot:claude-after","independent-assess:","artifact-write:Independent reports","independent-publish:","artifact-check:Evidence","evidence:","artifact-write:Evidence","artifact-check:Prepared"] and
        ([.calls[] | select(.role | test("^(findings|machine|evidence):") | not) | .schema] | all(. == null))' <<<"${output}"
    jq -e '.calls[4].prompt | contains("OWNER") and contains("F1..Fn") and contains("user entry point")' <<<"${output}"
    jq -e '.calls[] | select(.role == "review:") | .prompt | contains("codex exec") and contains("doc/acceptance.md") and contains("actually prints") and contains("local scratch only")' <<<"${output}"
    jq -e '.calls[] | select(.role == "machine:") | .prompt | contains("safeRun=true") and contains("backup+restore") and contains("max 2 worktool-test")' <<<"${output}"
    jq -e '.calls[] | select(.role == "evidence:") | .prompt | contains("| 目標 | 使用者實際入口 | 測試或驗收項目 | 證據 |") and contains("Do not post")' <<<"${output}"
    jq -e '.calls[0].prompt | contains("git worktree list --porcelain") and contains("origin/main") and contains("--no-ff") and contains("-F") and contains("Refs:")' <<<"${output}"
    jq -e '[.calls[1:][].prompt] | all(contains("/tmp/acceptance"))' <<<"${output}"
    jq -e '[.calls[].phase][0:2] == ["Sync","Head"]' <<<"${output}"
    refute_output --partial '允許合併'
    run jq -e '[.calls[].prompt | test("gh pr merge|/merge")] | any | not' <<<"${output}"
    assert_success
}

# #837: hand-over requires a green full serial run of the exact head.
@test "milestone-handover requires a green full serial run of the exact head before Scratch (#837)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    jq -e '.result.status == "prepared"' <<<"${output}"
    jq -e '.calls[] | select(.role == "full-run:") | .prompt |
        contains("./.agents/script/monitor/full-run.sh --repo o/r --sha " + ("a" * 40) + " --dispatch") and
        contains("--wait 540") and contains("10800") and
        contains("both architectures") and contains("actual-checkout SHA verification")' <<<"${output}"
    jq -e '[.calls[].phase] | index("Full run") == 2' <<<"${output}"
}

@test "milestone-handover refuses hand-over when the head has no green full serial run (#837)" {
    local reply
    for reply in '{"state":"pending","line":"full-run: x running"}' \
        '{"state":"failed","line":"full-run: x completed failure run=9"}' \
        '{"state":"green","line":"full-run: bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb completed success run=9"}' \
        '"prose instead of JSON"'; do
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
            "$(_handover_replies | jq --argjson r "${reply}" '."full-run:" = $r')"
        jq -e '.result.status == "full-run-not-green" and ([.calls[].role] | index("scratch:") == null)' <<<"${output}"
    done
}

@test "milestone-handover pins one bounded foreground codex launch with literal paths and forbids detaching (#453)" {
    local scratch="/tmp/acceptance/.agents/state/milestone-handover-7-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    local launch
    launch="rc=0; timeout 570 codex exec --skip-git-repo-check -C '/tmp/acceptance' -o '${scratch}/codex-result.json' - < '${scratch}/codex-prompt.md' > '${scratch}/codex-transcript.log' 2>&1 || rc=\$?; echo \"\$rc\" > '${scratch}/codex-exit.txt'"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    jq -e --arg launch "${launch}" '.calls[] | select(.role == "review:") | .prompt |
        contains($launch) and contains("Bash tool timeout at its maximum (600000 ms)") and
        contains("setsid") and contains("nohup") and contains("disown") and contains("trailing &") and
        contains("run_in_background") and contains("bash -c wrapper") and contains("run script") and
        contains("124")' <<<"${output}"
}

@test "milestone-handover Review resumes the same codex session in bounded foreground calls and fails closed (#453)" {
    local scratch="/tmp/acceptance/.agents/state/milestone-handover-7-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    local again
    again="rc=0; cd '/tmp/acceptance' && timeout 570 codex exec resume --skip-git-repo-check -o '${scratch}/codex-result.json' <session-id> - < '${scratch}/codex-continue.md' >> '${scratch}/codex-transcript.log' 2>&1 || rc=\$?; echo \"\$rc\" > '${scratch}/codex-exit.txt'"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -c --arg again "${again}" --arg cont "${scratch}/codex-continue.md" '.calls[] | select(.role == "review:") | .prompt |
        [contains($again),
         (contains("Using the artifact persistence protocol") and contains($cont)),
         contains("first \"session id: \" line"),
         contains("at most 25 times"),
         contains("If rc is still 124 after the last one, or no session id can be read, fail closed"),
         contains("never relaunch from scratch or detach"),
         (contains("setsid") and contains("nohup") and contains("disown") and contains("trailing &") and
          contains("run_in_background") and contains("bash -c wrapper") and contains("run script")),
         (contains("exceeded the 570-second bound: do not relaunch") | not)]' <<<"${output}"
    assert_output '[true,true,true,true,true,true,true,true]'
}

@test "milestone-handover stops on missing checks or stale and malformed independent verdicts (#412)" {
    local replies mutation
    replies="$(_handover_replies)"
    for mutation in '."head:".checks=[]' '."head:".labels=[]' \
        '."head:".checks += [{status:"COMPLETED",conclusion:"SUCCESS"}]' \
        '."head:".checks[0].conclusion="FAILURE"' \
        '."head:".checks += [{name:"extra",status:"IN_PROGRESS",conclusion:null}]' \
        '."review:".line="交出判定：可交出 head=old"' \
        '."review:".line="prefix 交出判定：可交出 head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"'; do
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(jq "${mutation}" <<<"${replies}")"
        jq -e '.result.status == "head-blocked" or .result.status == "review-failed"' <<<"${output}"
        jq -e '[.calls[].role] | index("machine:") == null' <<<"${output}"
    done
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7,"safeRun":false}' \
        "$(jq '."head:".checks += [{name:"milestone-gate-approval",status:"PENDING"}] |
            ."review:".line=("交出判定：不可交出 head=" + ("a" * 40)) |
            ."independent-publish:".line=."review:".line' <<<"${replies}")"
    jq -e '.result.status == "prepared" and (.calls[] | select(.role == "machine:") | .prompt | contains("safeRun=false"))' <<<"${output}"
}

@test "milestone-handover accepts JSON text from unstructured long stages and fails closed on prose (#412)" {
    local replies
    replies="$(_handover_replies | jq 'with_entries(.value |= tojson)')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
    jq -e '.result.status == "prepared"' <<<"${output}"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
        "$(jq '."review:"="Looks good"' <<<"${replies}")"
    jq -e '.result.status == "review-failed" and ([.calls[].role] | index("machine:") == null)' <<<"${output}"
}

@test "milestone-handover publishes the independent verdict through Codex's real identity hook (#412)" {
    local root="${BATS_TEST_TMPDIR}/handover" json
    mkdir -p "${root}/bin"
    cat >"${root}/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1 $2" == 'pr comment' ]] || exit 1
printf '%s\n' 'https://github.com/o/r/pull/7#issuecomment-1'
STUB
    chmod +x "${root}/bin/gh"
    PATH="${root}/bin:${PATH}" run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" \
        "$(jq -cn --arg d "${root}" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')" "$(_handover_replies | jq --arg d "${root}" '."sync:".repoDir=$d')" exec-handover
    assert_success
    json="${output}"
    run jq -e '.result.status == "prepared" and .ran[0].rc == 0 and .ran[0].poster == "codex" and
        .result.comment == "https://github.com/o/r/pull/7#issuecomment-4"' <<<"${json}"
    assert_success
}

@test "milestone-handover requires a valid acceptance base before agents (#415)" {
    local base
    for base in 'null' '""' '"-bad"' '"a..b"' '"a b"' '"a.lock"' '"a@{b"'; do
        _handover_run "$(jq -cn --argjson b "${base}" '{repo:"o/r",repoDir:"/tmp/w",pr:7,base:$b}')"
        jq -e '.error == "milestone-handover: invalid args.base" and .calls == []' <<<"${output}"
    done
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","pr":7}'
    jq -e '.error == "milestone-handover: invalid args.base" and .calls == []' <<<"${output}"
}

@test "milestone-handover stops unresolved conflicts without force pushing (#415)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
        "$( _handover_replies | jq '."sync:"={state:"blocked",error:"conflict: doc/acceptance.md requires maintainer decision"}')"
    jq -e '.result.status == "sync-blocked" and (.result.report.error | contains("doc/acceptance.md")) and
        [.calls[].role] == ["sync:"]' <<<"${output}"
    jq -e '.calls[0].prompt | contains("git diff --name-only --diff-filter=U") and
        contains("record each resolution") and contains("stop before gates or push") and
        contains("Never rewrite pushed history or force push")' <<<"${output}"
}

_pl_retry_run() {
    local failures="$1" reason="${2:-ERROR: Selected model is at capacity}" replies
    replies="$(jq -cn --argjson failures "${failures}" --arg reason "${reason}" '{
        "implement:#417:retry1": (if $failures then {status:"failed",reason:"HTTP 503 at capacity"} else {status:"ready",reason:""} end),
        "implement:": {status:"failed",reason:$reason},
        "locate:": {pr:7,sha:"abc"},
        "stage-check:": {evidence:"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},
        "ci:": {state:"green",sha:"abc"},"review:":{defects:[],limitations:[],suggestions:[],answer:"ok"}}')"
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg tag "${3:-test-run}" '{runTag:$tag,repo:"o/r",repoDir:"/work",issue:417,branch:"b",name:"n",task:"t"}')" "${replies}"
}

@test "pr-loop retry: capacity failure then success continues in the same worktree (#417)" {
    run _pl_retry_run false
    assert_success
    run jq -e '.error == null and .result.ciState == "green" and
        ([.calls[].role | select(startswith("implement:"))] | length) == 2 and
        (.calls[] | select(.role == "implement:#417:retry1") | .prompt |
            contains("Continue implementation") and contains("/.worktree/n") and
            (contains("git worktree add") | not)) and
        ([.calls[].role] | index("implement-wait:#417:retry1") < index("implement:#417:retry1"))' <<<"${output}"
    assert_success
}

@test "pr-loop retry: three retries exhaust with increasing waits and the final reason (#417)" {
    run _pl_retry_run true
    assert_success
    run jq -e '.error == null and .result.ciState == "none" and
        (.result.blockingLeft[0] | contains("at capacity")) and
        ([.calls[].role | select(startswith("implement:"))] | length) == 4 and
        ([.calls[] | select(.role | startswith("implement-wait:")) | .prompt |
            capture("sleep (?<seconds>[0-9]+)").seconds] == ["30","60","90"]) and
        ([.calls[].role | test("^(locate|ci|review):")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop continue: dirty worktree with commits continues implementation and preserves work (#417)" {
    _pl_resume_setup
    local root="${BATS_TEST_TMPDIR}" before json
    mkdir -p "${root}/.worktree/.scratch/n"
    printf '0\n' > "${root}/.worktree/.scratch/n/implement.rc"
    printf 'finished\n' > "${root}/.worktree/.scratch/n/implement.md"
    printf 'previous run\n' > "${root}/.worktree/.scratch/n/implement.md.log"
    git -C "${root}/.worktree/n" commit -qm pending --allow-empty
    before="$(git -C "${root}/.worktree/n" rev-parse HEAD)"
    printf 'unfinished\n' > "${root}/.worktree/n/pending.txt"
    run _pl_resume_run '{}'
    assert_success
    json="${output}"
    run jq -e '.error == null and .result.ciState == "green" and
        (.calls[] | select(.role | startswith("implement:")) | .prompt |
            contains("git log origin/main..HEAD") and contains("git status --short") and
            contains("git diff") and contains("implement.md.log")) and
        ([.calls[].role | select(startswith("implement:"))] | length) == 1' <<<"${json}"
    assert_success
    run git -C "${root}/.worktree/n" rev-parse HEAD
    assert_output "${before}"
    run cat "${root}/.worktree/n/pending.txt"
    assert_output unfinished
    run cat "${root}/.worktree/.scratch/n/implement.md.log"
    assert_output 'previous run'
}

@test "pr-loop continue: failed implementation rc overrides clean committed work (#417)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    local root="${BATS_TEST_TMPDIR}"
    git -C "${root}/.worktree/n" commit -qm pending --allow-empty
    mkdir -p "${root}/.worktree/.scratch/n"
    printf '1\n' > "${root}/.worktree/.scratch/n/implement.rc"
    printf 'partial report\n' > "${root}/.worktree/.scratch/n/implement.md"
    run _pl_resume_run '{}'
    assert_success
    run jq -e '.error == null and .result.ciState == "green" and
        ([.calls[].role | select(startswith("implement:"))] | length) == 1 and
        ([.calls[].role | select(startswith("publish:"))] | length) == 1' <<<"${output}"
    assert_success
}

@test "pr-loop continue: missing implementation report continues clean committed work (#417)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    rm "${BATS_TEST_TMPDIR}/.worktree/.scratch/n/implement.md"
    git -C "${BATS_TEST_TMPDIR}/.worktree/n" commit -qm pending --allow-empty
    run _pl_resume_run '{}'
    assert_success
    run jq -e '.error == null and .result.ciState == "green" and
        ([.calls[].role | select(startswith("implement:"))] | length) == 1' <<<"${output}"
    assert_success
}

@test "pr-loop retry: actual codex server status errors retry then continue (#417)" {
    local reason
    for reason in 'unexpected status 503 Service Unavailable' 'exceeded retry limit, last status: 502 Bad Gateway'; do
        run _pl_retry_run false "${reason}"
        assert_success
        run jq -e '.error == null and .result.ciState == "green" and
            ([.calls[].role | select(startswith("implement:"))] | length) == 2 and
            ([.calls[].role | select(startswith("implement-wait:"))] | length) == 1' <<<"${output}"
        assert_success
    done
}

@test "pr-loop retry: rate limits and HTTP server failures retry while permanent errors stop (#417)" {
    local reason json
    for reason in 'rate limit exceeded' 'HTTP/1.1 502 Bad Gateway' 'HTTP 500 Internal Server Error' 'authentication failed'; do
        run _pl_retry_run false "${reason}"
        assert_success
        json="${output}"
        run jq -e --arg reason "${reason}" '.error == null and
            (if $reason == "authentication failed" then
                .result.ciState == "none" and (.result.blockingLeft[0] | contains($reason)) and
                ([.calls[].role | select(startswith("implement:"))] | length) == 1
            else .result.ciState == "green" and
                ([.calls[].role | select(startswith("implement:"))] | length) == 2 end)' <<<"${json}"
        assert_success
    done
}

@test "pr-loop continue: interrupted work with an explicit PR still implements without recreating it (#417)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    printf 'unfinished\n' > "${BATS_TEST_TMPDIR}/.worktree/n/pending.txt"
    run _pl_resume_run '{"pr":7}'
    assert_success
    run jq -e '.error == null and .result.pr == 7 and .result.ciState == "green" and
        ([.calls[].role | select(startswith("implement:"))] | length) == 1 and
        (.calls[] | select(.role | startswith("implement:")) | .prompt | contains("Reuse PR #7"))' <<<"${output}"
    assert_success
}

@test "pr-loop continue: codex snapshots previous output before starting another attempt (#417)" {
    local root="${BATS_TEST_TMPDIR}" json
    mkdir -p "${root}/.worktree/.scratch/n"
    printf 'previous report\n' > "${root}/.worktree/.scratch/n/implement.md"
    printf 'at capacity\n' > "${root}/.worktree/.scratch/n/implement.md.log"
    printf '1\n' > "${root}/.worktree/.scratch/n/implement.rc"
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${root}/src" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:417,branch:"b",name:"n",task:"t"}')" \
        '{"prepare:":{"state":"implement"},"implement:":{"status":"ready","reason":""}}' exec
    assert_success
    json="${output}"
    run cat "${root}/.worktree/.scratch/n/implement.md.log.previous"
    assert_success
    assert_output 'at capacity'
    run cat "${root}/.worktree/.scratch/n/implement.md.previous"
    assert_output 'previous report'
    run cat "${root}/.worktree/.scratch/n/implement.rc.previous"
    assert_output 1
    run jq -e '.error == null and (.calls[] | select(.role | startswith("implement:")) | .prompt |
        split("brief:\n")[1] | contains("implement.md.log.previous"))' <<<"${json}"
    assert_success
}

@test "milestone-handover stops CI failures and reports job names and reasons (#415)" {
    local replies
    replies="$(_handover_replies | jq '."sync:".checks=[{name:"verify-all (ubuntu-24.04-arm)",status:"COMPLETED",conclusion:"FAILURE",reason:"verify item 4 failed"}]')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
    jq -e '.result.status == "sync-blocked" and [.calls[].role] == ["sync:"] and
        .result.report.checks[0].name == "verify-all (ubuntu-24.04-arm)" and
        .result.report.checks[0].reason == "verify item 4 failed"' <<<"${output}"
    jq -e '.calls[0].prompt | contains("foreground") and contains("--watch") and
        contains("milestone-gate-approval") and contains("--log-failed") and contains("headRefOid")' <<<"${output}"
    for replies in '{}' '{"state":"synced","repoDir":"/tmp/acceptance","sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","checks":[]}' \
        '{"state":"synced","repoDir":"/tmp/acceptance","sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","checks":[{"name":"ci-passed","status":"IN_PROGRESS"}]}'; do
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
            "$( _handover_replies | jq --argjson s "${replies}" '."sync:"=$s')"
        jq -e '.result.status == "sync-blocked" and [.calls[].role] == ["sync:"]' <<<"${output}"
    done
}

@test "milestone-handover unchanged main waits for green CI before Head (#441)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
        "$( _handover_replies | jq '."sync:".state="unchanged"')"
    jq -e '.result.status == "prepared" and [.calls[].role][0:2] == ["sync:","head:"] and
        ([.calls[1:][].prompt] | all(contains("/tmp/acceptance")))' <<<"${output}"
    run jq -e '.calls[0].prompt | contains("git merge-base --is-ancestor origin/main HEAD") and
        contains("verify local HEAD equals PR headRefOid") and
        contains("skip merge, local gates and push, then continue to the shared CI wait below") and
        contains("For both unchanged and merged paths") and
        contains("each at most 540 seconds") and
        contains("total elapsed wall-clock cap of 7200 seconds") and
        contains("Only after the shared check policy admits the head") and
        (contains("directly to Head") | not)' <<<"${output}"
    assert_success
}

@test "milestone-handover unchanged Sync blocks without completed green CI (#441)" {
    local mutation replies
    for mutation in 'del(."sync:".checks)' '."sync:".checks=[]' \
        '."sync:".checks[0].status="IN_PROGRESS" | ."sync:".checks[0].conclusion=null' \
        '."sync:".checks[0].conclusion="FAILURE"' \
        '."sync:".checks += [{name:"extra",status:"QUEUED",conclusion:null}]'; do
        replies="$(_handover_replies | jq ".\"sync:\".state=\"unchanged\" | ${mutation}")"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e '.result.status == "sync-blocked" and [.calls[].role] == ["sync:"]' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover Sync continues bounded foreground waits beyond 1800 seconds before Head (#421)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '.result.status == "prepared" and [.calls[].phase][0:2] == ["Sync","Head"] and
        (.calls[0].prompt | contains("each at most 540 seconds") and
            contains("total elapsed wall-clock cap of 7200 seconds") and
            contains("A round expiring is not a CI timeout") and
            contains("Re-query headRefOid at the start and end of every round") and
            contains("never use Monitor/background"))' <<<"${output}"
    assert_success
}

@test "milestone-handover Sync stops immediately on failed checks before another wait (#421)" {
    local replies
    replies="$(_handover_replies | jq '."sync:"={state:"blocked",error:"verify-all (ubuntu-latest): test failed",checks:[{name:"verify-all (ubuntu-latest)",status:"COMPLETED",conclusion:"FAILURE",reason:"test failed"}]}')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
    run jq -e '.result.status == "sync-blocked" and [.calls[].phase] == ["Sync"] and
        (.result.report.error | contains("verify-all (ubuntu-latest)") and contains("test failed")) and
        (.calls[0].prompt | contains("Check for failures before sleeping or starting another round") and
            contains("FAILURE, ERROR, CANCELLED, TIMED_OUT, ACTION_REQUIRED, STARTUP_FAILURE, STALE or NEUTRAL") and
            contains("SKIPPED is a failure unless the routing predicate above proves an inactive CI placeholder") and
            contains("Exclude milestone-gate-approval as before") and
            contains("return its name, URL and concrete failure reason"))' <<<"${output}"
    assert_success
}

@test "milestone-handover Sync reports pending and missing checks only at the total timeout (#421)" {
    local replies
    replies="$(_handover_replies | jq '."sync:"={state:"blocked",error:"CI timeout after 7200 seconds",pending:[{name:"verify-all (ubuntu-latest)",status:"IN_PROGRESS",url:"https://example.test/job"},{name:"ci-passed",status:"MISSING"}]}')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
    run jq -e '.result.status == "sync-blocked" and [.calls[].phase] == ["Sync"] and
        .result.report.pending[0].name == "verify-all (ubuntu-latest)" and
        .result.report.pending[1].name == "ci-passed" and
        (.calls[0].prompt | contains("Only exhausting the total 7200-second cap is a CI timeout") and
            contains("return blocked with the elapsed time and every still-pending check") and
            contains("name, status and URL") and contains("missing required checks as MISSING") and
            contains("final fresh head/check query") and
            contains("stop on a changed head or query failure"))' <<<"${output}"
    assert_success
}

@test "milestone-handover stages write only their own artifacts and preserve scratch (#423)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    local json="${output}"
    run jq -e '[.calls[] | select(.role | test("^review:"))] |
        length == 1 and all(.prompt | contains("Only create or overwrite your own files:") and
            contains("Never delete or recreate the scratch directory") and
            (contains("Create this directory and overwrite") | not))' <<<"${json}"
    assert_success
    jq -e '.calls[] | select(.role == "findings:") | .prompt | contains("do not write report files")' <<<"${json}"
    jq -e '.calls[] | select(.role == "review:") | .prompt | contains("own files: codex*")' <<<"${json}"
    jq -e '.calls[] | select(.role == "machine:") | .prompt | contains("Return machine.md as content")' <<<"${json}"
    jq -e '.calls[] | select(.role == "evidence:") | .prompt | contains("Return evidence.md and ready.md as strings")' <<<"${json}"
}

@test "milestone-handover initializes scratch exactly once after Head and stops on failure (#423)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    local json="${output}"
    run jq -e '.result.status == "prepared" and [.calls[].role][0:5] ==
        ["sync:","head:","full-run:","scratch:","findings:"] and
        ([.calls[] | select(.role == "scratch:")] | length) == 1 and
        (.calls[] | select(.role == "scratch:") | .prompt | contains("rm -rf --") and contains("mkdir -p --")) and
        ([.calls[] | select(.role != "scratch:") | .prompt | contains("rm -rf")] | any | not)' <<<"${json}"
    assert_success
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
        "$(_handover_replies | jq '."scratch:"={error:"mkdir failed"}')"
    jq -e '.result.status == "scratch-failed" and [.calls[].role] == ["sync:","head:","full-run:","scratch:"]' <<<"${output}"
}

@test "milestone-handover checks real nonempty artifacts before stages and preserves successful output (#423)" {
    local root="${BATS_TEST_TMPDIR}/handover files" scratch args replies json loss kind stage file mode
    scratch="${root}/.agents/state/milestone-handover-7-$(printf 'a%.0s' {1..40})"
    args="$(jq -cn --arg d "${root}" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')"
    replies="$(_handover_replies | jq --arg d "${root}" '."sync:".repoDir=$d')"
    mkdir -p "${scratch}"
    printf 'stale\n' > "${scratch}/stale.md"
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" "${args}" "${replies}" exec-handover-files
    assert_success
    json="${output}"
    run jq -e '.result.status == "prepared" and
        [.calls[].role] == ["sync:","head:","full-run:","scratch:","findings:","artifact-write:Findings","artifact-check:Review",
            "review:","artifact-check:Machine","machine:","artifact-write:Machine","snapshot:codex-before","independent-codex:","independent-cleanup:","snapshot:codex-after","snapshot:claude-before","independent-claude:","independent-claude-cleanup:","snapshot:claude-after","independent-assess:","artifact-write:Independent reports","independent-publish:","artifact-check:Evidence","evidence:","artifact-write:Evidence","artifact-check:Prepared"] and
        ([.ran[] | select(.cmd | contains("test -s"))] | length) == 4' <<<"${json}"
    assert_success
    [ ! -e "${scratch}/stale.md" ]
    for file in findings.md codex.md codex-result.json machine.md evidence.md ready.md; do
        [ -s "${scratch}/${file}" ]
    done
    for loss in 'findings:findings.md:Review' 'review:findings.md:Machine' 'review:codex.md:Machine' \
        'review:codex-result.json:Machine' 'machine:findings.md:Evidence' 'machine:codex.md:Evidence' \
        'machine:machine.md:Evidence' 'evidence:ready.md:Prepared'; do
        IFS=: read -r stage file kind <<<"${loss}"
        for mode in missing empty; do
            HANDOVER_LOSS="${stage}:${file}:${mode}" run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
                "${WF_DIR}/milestone-handover.js" "${args}" "${replies}" exec-handover-files
            assert_success
            json="${output}"
            run jq -e --arg file "${scratch}/${file}" --arg kind "${kind}" '
                .result.status == "artifacts-missing" and .result.stage == $kind and .result.report.missing == $file and
                .calls[-1].role == ("artifact-check:" + $kind)' <<<"${json}"
            assert_success
        done
    done
}

@test "milestone-handover independent acceptance receives only the maintainer sentence and safety limits (#505)" {
    local sentence='請到 https://github.com/o/r/pull/7，幫我驗證這個 pr 是否正確, 以及是否有不符合 M3 要求。'
    _handover_run "$(jq -cn --arg s "${sentence}" '{repo:"o/r",repoDir:"/tmp/w",base:"m3/5-acceptance",pr:7,maintainerSentence:$s}')" "$(_handover_replies)"
    run jq -e --arg s "${sentence}" '[.calls[] | select(.role == "independent-codex:" or .role == "independent-claude:")] |
        length == 2 and all(.prompt | contains($s) and contains("backup") and contains("restore") and
            contains("#22") and contains("detached") and contains("poll") and contains("local paths") and
            (test("findings|F1|checklist|machine.md|codex.md|expected output|可交出") | not))' <<<"${output}"
    assert_success
}

@test "milestone-handover independent reviewers check and rewrite unsafe report text before returning (#1223)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '[.calls[] |
        if .role == "independent-codex:" then (.prompt | split("BEGIN TASK\n") | .[1] | split("\nEND TASK") | .[0])
        elif .role == "independent-claude:" then .prompt
        else empty end] |
        length == 2 and all(
            contains("including in quoted CI logs") and contains("maintainer approval comment") and
            contains("local paths or local usernames") and contains("Before returning the report, check") and
            contains("rewrite any violating text and check the report again"))' <<<"${output}"
    assert_success
}

@test "milestone-handover retries evidence gathering while verdict preconditions still stop immediately (#639)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '
        [.calls[] | select(.role == "review:" or .role == "independent-codex:" or
            .role == "independent-claude:") | .prompt] as $prompts |
        ($prompts | length == 3) and
        ([$prompts[] | contains("If an evidence-gathering command fails, diagnose the failure and retry another way to obtain the same evidence") and
            contains("Only if evidence still cannot be obtained, report that item as evidence-insufficient") ] | all) and
        ($prompts[0] | split("BEGIN CODEX TASK\n")[1] | split("\nEND CODEX TASK")[0] |
            contains("with error on unrecoverable failure") and
            contains("If an evidence-gathering command fails, diagnose the failure and retry another way to obtain the same evidence") and
            contains("Verdict precondition failures, including a changed frozen head or invalid verdict format, must stop immediately") and
            contains("Validate this exact format and re-query the frozen head; stop on mismatch"))' <<<"$output"
    assert_success
}

@test "milestone-handover Review and independent reviewers receive the same CI log operational hint (#639)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '
        [.calls[] | select(.role == "review:") | .prompt |
            split("BEGIN CODEX TASK\n")[1] | split("\nEND CODEX TASK")[0]] +
        [.calls[] | select(.role == "independent-codex:") | .prompt |
            split("BEGIN TASK\n")[1] | split("\nEND TASK")[0]] +
        [.calls[] | select(.role == "independent-claude:") | .prompt] |
        length == 3 and all(contains("CI job logs can be fetched with gh run view --log or with gh api using --allow-escape-sequences."))' <<<"$output"
    assert_success
}

@test "milestone-handover gh limits allow explicit API repo paths and product just entries across stages (#630)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '[.calls[] | select(.role == "sync:" or .role == "head:" or
        .role == "findings:" or .role == "review:" or .role == "machine:" or
        .role == "evidence:" or .role == "independent-codex:" or .role == "independent-claude:")] |
        length == 8 and all(.prompt |
            (test("All gh calls pass --repo"; "i") | not) and
            contains("gh pr, gh issue and other repo-aware subcommands must pass --repo o/r") and
            contains("gh api must use explicit repos/o/r/ paths") and
            contains("Calls inside product just entries that follow these rules are acceptable"))' <<<"${output}"
    assert_success
}

@test "milestone-handover independent Codex resumes rc 124 with a bounded same-session loop (#505)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '.result.status == "prepared" and
        (.calls[] | select(.role == "independent-codex:") | .prompt |
        contains("timeout 570 codex exec resume") and contains("independent-continue.md") and
        contains("first \"session id: \" line") and contains("at most 25 times") and
        contains("If rc is still 124 after the last one, or no session id can be read, fail closed") and
        contains("never relaunch from scratch or detach") and
        contains("never resume the earlier review") and
        (contains("or resume any session") | not))' <<<"${output}"
    assert_success
}

@test "milestone-handover cleans up exhausted Codex timeouts and blocks unverifiable restoration (#505)" {
    local mutation
    for mutation in '."independent-codex:"=null' \
        '."independent-cleanup:"={error:"Restore command failed",childrenStopped:true}' \
        '."independent-cleanup:"={restored:true,childrenStopped:false}' \
        '."independent-cleanup:"=null'; do
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
            "$(_handover_replies | jq "${mutation}")"
        run jq -e '.result.status == "independent-failed" and
            ([.calls[].role] | index("independent-codex:") < index("independent-cleanup:")) and
            ([.calls[].role] | index("independent-claude:") == null) and
            (.calls[] | select(.role == "independent-cleanup:") | .prompt |
                contains("including exhausted rc 124") and contains("wait") and
                contains("restore") and contains("before-state") and contains("fail closed")) and
            (.calls[] | select(.role == "independent-codex:") | .prompt |
                contains("before any config mutation") and contains("process identity") and
                contains("independent-recovery"))' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover runs fresh acceptance reviewers sequentially and stops after a failed first reviewer (#505)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '[.calls[] | select(.role == "independent-codex:" or .role == "independent-claude:") | [.role,.phase]] ==
        [["independent-codex:","Independent Codex"],["independent-claude:","Independent Claude"]]' <<<"${output}"
    assert_success
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
        "$(_handover_replies | jq '."independent-codex:"=null')"
    jq -e '.result.status == "independent-failed" and .result.reviewer == "codex" and
        ([.calls[].role] | index("independent-claude:") == null)' <<<"${output}"
}

@test "milestone-handover blocks either independent defect or insufficient evidence and retains human pending items (#505)" {
    local reviewer kind replies
    for reviewer in codex claude; do
        for kind in defects insufficientEvidence; do
            replies="$(_handover_replies | jq --arg r "${reviewer}" --arg k "${kind}" '
                .["independent-"+$r+":"]="R7: missing evidence or defect" |
                ."independent-assess:"[$r][$k]=["R7: missing evidence or defect"] |
                ."independent-publish:".line=("交出判定：不可交出 head=" + ("a" * 40))')"
            _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
            run jq -e '.result.verdict == ("交出判定：不可交出 head=" + ("a" * 40)) and
                .result.issues == ["R7: missing evidence or defect"]' <<<"${output}"
            assert_success
        done
    done
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
        "$(_handover_replies | jq '."independent-assess:".claude.pendingHuman=["桌面互動待維護者"]')"
    jq -e '.result.verdict == ("交出判定：可交出 head=" + ("a" * 40)) and
        .result.pendingHuman == ["桌面互動待維護者"] and
        (.calls[] | select(.role == "evidence:") | .prompt | contains("桌面互動待維護者"))' <<<"${output}"
}

@test "milestone-handover publishes both independent reports verbatim before the final verdict (#505)" {
    local reports
    reports="$(_handover_replies | jq '."independent-codex:"="Original Codex report\nR7 details" |
        ."independent-claude:"="Original Claude report\nHuman desktop pending"')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${reports}"
    run jq -e '.result.acceptanceComments == ["https://github.com/o/r/pull/7#issuecomment-2","https://github.com/o/r/pull/7#issuecomment-3"] and
        (.calls[] | select(.role == "independent-publish:") | .prompt |
            contains("Original Codex report\\nR7 details") and contains("Original Claude report\\nHuman desktop pending") and
            contains("verbatim") and contains("own codex hooks") and contains("head")) and
        ([.calls[].role] | index("independent-publish:") < index("evidence:"))' <<<"${output}"
    assert_success
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
        "$(jq '."independent-publish:"={error:"head changed"}' <<<"${reports}")"
    jq -e '.result.status == "independent-publish-failed" and
        ([.calls[].role] | index("evidence:") == null)' <<<"${output}"
}

@test "pr-loop marks every codex launch and restricts its brief to slice specs and lint (#550)" {
    run _pl_run
    assert_success
    run jq -e '.calls[] | select(.role | startswith("implement:")) | .prompt |
        contains("WORKTOOL_AGENT_ROLE=pr-loop timeout 570 codex exec") and
        contains("WORKTOOL_AGENT_ROLE=pr-loop timeout 570 codex exec resume") and
        contains("Run only slice specs and just test lint") and
        contains("Do not push or open a PR; the workflow owns long gates and publication")' <<<"${output}"
    assert_success
}

@test "pr-loop delegates local gates to a low effort job stage before publication (#550)" {
    local replies
    replies='{"implement:":{"status":"ready"},"gates:":{"state":"green","detail":"success"},"publish:":{"pr":7,"sha":"abc"},"locate:":{"pr":7,"sha":"abc"},"stage-check:":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},"ci:":{"state":"green","sha":"abc"},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}}'
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "$PR_LOOP" '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":550,"branch":"b","name":"n","task":"t"}' "$replies"
    assert_success
    run jq -e '.error == null and .result.ciState == "green" and
        (.calls[] | select(.role | startswith("gates:")) | .effort == "low" and
          (.prompt | contains("just dev job start") and contains("just dev job wait") and contains("-- just test lint`") and
            contains("--diff-filter=ACMR") and (contains("test changed") | not))) and
        ([.calls[].role] | index("gates:Implement") < index("publish:Implement"))' <<<"${output}"
    assert_success
}

@test "pr-loop sends only the failed gate summary to codex and reruns gates after repair (#550)" {
    local replies
    replies='{"implement:":{"status":"ready"},"gates:":[{"state":"red","detail":"not ok 1 gate failed"},{"state":"green","detail":"success"}],"gate-fix:":{"status":"ready"},"publish:":{"pr":7,"sha":"abc"},"locate:":{"pr":7,"sha":"abc"},"stage-check:":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},"ci:":{"state":"green","sha":"abc"},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}}'
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "$PR_LOOP" '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":550,"branch":"b","name":"n","task":"t"}' "$replies"
    assert_success
    run jq -e '.result.ciState == "green" and
        (.calls[] | select(.role | startswith("gate-fix:")) | .prompt | contains("not ok 1 gate failed") and contains("WORKTOOL_AGENT_ROLE=pr-loop")) and
        ([.calls[] | select(.role | startswith("gates:"))] | length) == 2' <<<"${output}"
    assert_success
}

@test "pr-loop CI watches checks and runs its gates through jobs (#550)" {
    run _pl_run '{"implementer":"claude"}'
    assert_success
    run jq -e '.calls[] | select(.role | startswith("ci:")) | .effort == "low" and
        (.prompt | contains("just dev job start") and contains("just dev job wait") and
            contains("timeout 1800 gh pr checks 7 --repo o/r --watch --fail-fast") and
            (contains("Then run `timeout 1800") | not))' <<<"${output}"
    assert_success
}

@test "pr-loop gate and CI prompts bound each wait and retry only running jobs (#550)" {
    run _pl_run
    assert_success
    run jq -e '[.calls[] | select(.role | startswith("gates:") or startswith("ci:"))] |
        length >= 2 and all(.[]; .prompt |
            contains("--max-seconds 540") and contains("timeout: 600000") and
            contains("at most 6 wait calls per job") and
            contains("exit 124 means still running") and
            contains("same job name") and contains("Do not restart the job") and
            contains("exhausted rc 124") and
            contains("Return green only when every wait exits 0"))' <<<"${output}"
    assert_success
}

@test "pr-loop transient retries use a detached sleep job instead of foreground polling (#550)" {
    run _pl_retry_run false
    assert_success
    run jq -e '.calls[] | select(.role | startswith("implement-wait:")) | .effort == "low" and
        (.prompt | contains("just dev job start") and contains("-- sleep 30") and contains("just dev job wait"))' <<<"${output}"
    assert_success
}

@test "workflow fixture rejects nondeterministic APIs but accepts dated input (#555)" {
    local expression expected template="${BATS_TEST_TMPDIR}/api.js"
    for expression in 'Date.now()' 'new Date()' 'Math.random()' 'new Date("2026-01-01").toISOString()'; do
        printf 'return %s\n' "${expression}" > "${template}"
        run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${template}" '{}' '{}'
        assert_success
        if [[ "${expression}" == 'new Date("2026-01-01").toISOString()' ]]; then
            expected='[null,"2026-01-01T00:00:00.000Z"]'
        else
            expected="[\"Workflow: ${expression} is forbidden\",null]"
        fi
        run jq -c '[.error,.result]' <<<"${output}"
        assert_output "${expected}"
    done
}

@test "pr-loop rejects missing or unsafe run tags before calling agents (#555)" {
    local tag
    for tag in null '""' '"../escape"' '"two words"' '42'; do
        run _pl_run "{\"runTag\":${tag}}"
        assert_success
        run jq -c '[.error, (.calls | length), (.logs | length)]' <<<"${output}"
        assert_output '["pr-loop: args.runTag must be a non-empty job-safe string (letters, digits, underscore, hyphen)",0,0]'
    done
}

@test "pr-loop job names replay through retry gate CI and differ across runs in one worktree (#555)" {
    local first second fresh
    first="$(_pl_retry_run false)"
    second="$(_pl_retry_run false)"
    fresh="$(_pl_retry_run false "HTTP 503 at capacity" run-two)"
    run jq -e --argjson replay "${second}" --argjson fresh "${fresh}" '
        .error == null and .result.ciState == "green" and
        ([.calls[].role] | any(startswith("implement-wait:"))) and
        ([.calls[].role] | any(startswith("gates:"))) and
        ([.calls[].role] | any(startswith("ci:"))) and
        ([.calls[].prompt | scan("just dev job start \u0027([^\u0027]+)\u0027") | .[0]] as $names |
         ($names | length > 4) and (($names | length) == ($names | unique | length)) and
         ($names == [$replay.calls[].prompt | scan("just dev job start \u0027([^\u0027]+)\u0027") | .[0]]) and
         all($names[]; startswith("test-run-")) and
         ([$names[] | capture("-(?<n>[0-9]+)$").n | tonumber] == [range(1; ($names | length) + 1)]) and
         ($fresh.error == null) and
         ([$fresh.calls[].prompt | scan("just dev job start \u0027([^\u0027]+)\u0027") | .[0]] as $new |
          ($new | length) == ($names | length) and all($new[]; startswith("run-two-")) and
          (($names + $new | unique | length) == ($names + $new | length))))' <<<"${first}"
    assert_success
    assert_output "true"
}

@test "milestone-fanout requires and forwards the caller run tag (#555)" {
    local tag args
    for tag in null '""' '"../escape"' '"wave-555"'; do
        args="$(jq -cn --arg d "${REPO_ROOT}" --argjson tag "${tag}" '{runTag:$tag,repo:"o/r",repoDir:$d,items:[{issue:555,branch:"b",name:"n",task:"t"}]}')"
        run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${FANOUT}" "${args}" '{}'
        assert_success
        if [[ "${tag}" == '"wave-555"' ]]; then
            run jq -c '[.error,.workflowCalls[0].args.runTag,.result[0].ciState]' <<<"${output}"
            assert_output '[null,"wave-555","none"]'
        else
            run jq -c '[.error,(.workflowCalls | length),(.calls | length)]' <<<"${output}"
            assert_output '["milestone-fanout: args.runTag must be a non-empty job-safe string (letters, digits, underscore, hyphen)",0,0]'
        fi
    done
}

_workflow_api_scan() {
    node --input-type=module - "$@" <<'JS'
import { readFileSync } from 'node:fs'
const forbidden = /\bDate\s*\.\s*now\s*\(|\bnew\s+Date\s*\(\s*\)|\bMath\s*\.\s*random\s*\(/g
for (const path of process.argv.slice(2)) {
    for (const match of readFileSync(path, 'utf8').matchAll(forbidden)) {
        console.log(`${path}: ${match[0]}`)
        process.exitCode = 1
    }
}
JS
}

@test "all workflow templates statically exclude nondeterministic APIs (#555)" {
    local expression template="${BATS_TEST_TMPDIR}/static-api.js"
    for expression in 'Date.now()' 'new Date()' 'Math.random()' $'Date\n . now ()' $'new Date(\n)' $'Math\n.random()'; do
        printf 'return %s\n' "${expression}" > "${template}"
        run _workflow_api_scan "${template}"
        assert_failure 1
        assert_output --partial "${template}:"
    done
    printf 'return new Date("2026-01-01")\n' > "${template}"
    run _workflow_api_scan "${template}" "${WF_DIR}"/*.js
    assert_success
    assert_output ""
}

@test "pr-loop publisher uses its own Claude identity consistently (#552)" {
    run _pl_run
    assert_success
    run jq -e '.calls[] | select(.role | startswith("publish:")) | .prompt |
        contains("PR body starts with [claude]") and
        (contains("PR body starts with [codex]") | not)' <<<"${output}"
    assert_success
}

@test "pr-loop publishes a verified adoption comment and updates only stale PR sections (#552)" {
    run _pl_blocked_run codex
    assert_success
    run jq -e '.calls[] | select(.role == "adoption:#7:r1") | .prompt |
        contains("update the affected human-written sections") and
        contains("[claude] 採納第 1 輪:") and contains("gh pr comment 7 --repo o/r --body-file") and
        contains("read the posted comment back")' <<<"${output}"
    assert_success
}

_pl_light_gate_repo() {
    local root="${BATS_TEST_TMPDIR}/light" tier
    mkdir -p "${root}/bin" "${root}/test/unit"
    git init -q "${root}"
    git -C "${root}" config user.name Tester
    git -C "${root}" config user.email '1+tester@users.noreply.github.com'
    touch "${root}/test/unit/untouched.bats" "${root}/test/unit/deleted.bats"
    touch "${root}/test/unit/pending-delete.bats" "${root}/test/unit/pending.bats"
    git -C "${root}" add test
    git -C "${root}" commit -qm base
    git -C "${root}" update-ref refs/remotes/origin/acceptance HEAD
    for tier in unit matrix integration system system-real acceptance; do
        mkdir -p "${root}/test/${tier}/nested"
        printf 'committed\n' > "${root}/test/${tier}/nested/touched.bats"
    done
    printf "real engine\n" > "${root}/test/system/real_engine_spec.bats"
    git -C "${root}" rm test/unit/deleted.bats
    git -C "${root}" add test
    git -C "${root}" commit -qm 'Touch specs'
    printf 'pending\n' >> "${root}/test/unit/nested/touched.bats"
    printf 'pending\n' >> "${root}/test/unit/pending.bats"
    git -C "${root}" rm test/unit/pending-delete.bats
    touch "${root}/test/unit/new spec.bats" "${root}/test/unit/ignored.bats"
    printf 'test/unit/ignored.bats\n' > "${root}/.gitignore"
    touch "${root}/test/unit/helper.sh"
    cat > "${root}/bin/just" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$2" == lint ]]; then [ "$#" -eq 2 ]; else [ "$#" -eq 3 ]; fi
printf '%s\n' "$*" >> "${GATE_LOG}"
SH
    chmod +x "${root}/bin/just"
}

@test "pr-loop adoption comment of a codex fix round can be published by the workflow identity (#561, #804)" {
    run _pl_blocked_run codex
    assert_success
    local body="${BATS_TEST_TMPDIR}/adoption.md" input
    jq -er '.calls[] | select(.role == "adoption:#7:r1") | .prompt |
        [scan("\\[[a-z]+\\] 採納第 [0-9]+ 輪:")] | last' <<<"$output" > "$body"
    printf 'Resolved finding in commit abc.\n' >> "$body"
    input="$(jq -cn --arg cwd "$REPO_ROOT" --arg cmd "gh pr comment 7 --repo ycpss91255/worktool --body-file $body" \
        '{cwd:$cwd,tool_name:"Bash",tool_input:{command:$cmd}}')"
    run bash "${REPO_ROOT}/.agents/hook/enforce_milestone_gate_approval.sh" claude <<<"$input"
    assert_success
}

@test "pr-loop light gates execute touched local specs and leave system-real to CI (#561)" {
    _pl_light_gate_repo
    local root="${BATS_TEST_TMPDIR}/light" json
    run _pl_run '{"mode":"light","codex":"off","base":"acceptance"}'
    assert_success
    json="$output"
    jq -er '.calls[] | select(.role == "gates:Light") | .prompt |
        [match("just dev job start \u0027[^\u0027]*\u0027 -- (.*?)` then"; "gm").captures[0].string] | join(" && ")' \
        <<<"$json" > "${root}/gates.sh"
    run bash -c 'cd "$1" && PATH="$1/bin:$PATH" GATE_LOG="$1/calls" bash gates.sh' _ "${root}"
    assert_success
    run sort "${root}/calls"
    assert_output 'test acceptance test/acceptance/nested/touched.bats
test integration test/integration/nested/touched.bats
test lint
test matrix test/matrix/nested/touched.bats
test system test/system/nested/touched.bats
test unit test/unit/nested/touched.bats
test unit test/unit/new spec.bats
test unit test/unit/pending.bats'
    run jq -e --arg commands "$(cat "${root}/gates.sh")" '
        [.calls[] | select(.role | test("^(review|publish|ci):")) | .prompt |
         contains($commands)] | length == 3 and all' <<<"$json"
    assert_success
}

@test "pr-loop custom gate commands preserve literal commas and support arrays (#552)" {
    local gates json
    for gates in '"printf a,b"' '["just test lint","printf a,b"]'; do
        run _pl_run "{\"gates\":$gates}"
        assert_success
        json="$output"
        run jq -e '.error == null and (.calls[] | select(.role == "gates:Implement") | .prompt |
            contains("-- printf a,b` then") and (contains("-- printf a` then") | not))' <<<"$json"
        assert_success
    done
}

@test "pr-loop prepare blocks a base without just dev job before implementation (#552)" {
    _pl_resume_setup
    local root="${BATS_TEST_TMPDIR}" json
    rm "${root}/.worktree/n/justfile"
    run _pl_resume_run '{"implementer":"claude"}'
    assert_success
    json="$output"
    run jq -e '.result.codexVerdict == "blocked" and
        .result.blockingLeft == ["base 分支缺少 job 模組，先同步 main"] and
        ([.calls[].role | test("^(implement|gates|gate-fix):")] | any | not)' <<<"$json"
    assert_success
    git -C "${root}/src" worktree remove --force "${root}/.worktree/n"
    git -C "${root}/src" branch -D b
    git -C "${root}/src" rm justfile .agents/script/justfile.{dev,job}
    git -C "${root}/src" commit -qm 'Remove job interface'
    git -C "${root}/src" push -q origin main
    run _pl_resume_run '{"implementer":"claude"}'
    assert_success
    run jq -e '.result.blockingLeft == ["base 分支缺少 job 模組，先同步 main"] and
        ([.calls[].role | test("^(implement|gates|gate-fix):")] | any | not)' <<<"$output"
    assert_success
}

@test "pr-loop prepare blocks a base with only the legacy job entry" {
    _pl_resume_setup legacy
    local root="${BATS_TEST_TMPDIR}"
    git -C "${root}/src" worktree remove "${root}/.worktree/n"
    git -C "${root}/src" branch -D b
    run just --justfile "${root}/src/justfile" job help
    assert_success
    assert_output "job help"

    run _pl_resume_run '{"implementer":"claude"}'
    assert_success
    local result="$output"
    run jq -c '.result.blockingLeft' <<<"$result"
    assert_success
    assert_output '["base 分支缺少 job 模組，先同步 main"]'
    run jq -e '[.calls[].role | test("^(implement|gates|gate-fix):")] | any | not' <<<"$result"
    assert_success
    assert [ ! -e "${root}/.worktree/n" ]
}

@test "pr-loop prepare recovers after syncing a base missing job without manual cleanup (#552)" {
    _pl_resume_setup
    local root="${BATS_TEST_TMPDIR}" json
    git -C "${root}/src" worktree remove "${root}/.worktree/n"
    git -C "${root}/src" branch -D b
    git -C "${root}/src" rm justfile .agents/script/justfile.{dev,job}
    git -C "${root}/src" commit -qm 'Remove job interface'
    git -C "${root}/src" push -q origin main
    run _pl_resume_run '{"implementer":"claude","runTag":"missing-base"}'
    assert_success
    run jq -e '.result.blockingLeft == ["base 分支缺少 job 模組，先同步 main"] and
        ([.calls[].role | test("^(implement|gates|gate-fix):")] | any | not)' <<<"$output"
    assert_success
    _pl_resume_job_fixture "${root}/src" 'printf "job help\n"'
    git -C "${root}/src" add justfile .agents/script/justfile.{dev,job}
    git -C "${root}/src" commit -qm 'Restore job interface'
    git -C "${root}/src" push -q origin main
    run _pl_resume_run '{"implementer":"claude","runTag":"synced-base"}'
    assert_success
    json="$output"
    run jq -e '.error == null and .result.ciState == "green" and
        ([.calls[].role | startswith("implement:")] | any)' <<<"$json"
    assert_success
    run just --justfile "${root}/.worktree/n/justfile" dev job help
    assert_success
}

@test "pr-loop prepare leaves no branch or worktree when base job help fails (#561)" {
    _pl_resume_setup
    local root="${BATS_TEST_TMPDIR}"
    git -C "${root}/src" worktree remove "${root}/.worktree/n"
    git -C "${root}/src" branch -D b
    _pl_resume_job_fixture "${root}/src" 'exit 1'
    git -C "${root}/src" add .agents/script/justfile.job
    git -C "${root}/src" commit -qm 'Break job help'
    git -C "${root}/src" push -q origin main
    run _pl_resume_run '{"implementer":"claude"}'
    assert_success
    run jq -e '.result.codexVerdict == "blocked" and
        ([.calls[].role | startswith("implement:")] | any | not)' <<<"$output"
    assert_success
    run git -C "${root}/src" show-ref --verify --quiet refs/heads/b
    assert_failure 1
    assert [ ! -e "${root}/.worktree/n" ]
    run git -C "${root}/src" worktree list --porcelain
    refute_output --partial "${root}/.worktree/n"
    _pl_resume_job_fixture "${root}/src" 'printf "job help\n"'
    git -C "${root}/src" add .agents/script/justfile.job
    git -C "${root}/src" commit -qm 'Repair job help'
    git -C "${root}/src" push -q origin main
    run _pl_resume_run '{"implementer":"claude"}'
    assert_success
    run jq -e '.result.ciState == "green"' <<<"$output"
    assert_success
}

@test "pr-loop gate repairs report missing infrastructure red instead of adding it (#552)" {
    local replies json
    replies='{ "implement:": {"status":"ready"}, "gates:": {"state":"red","detail":"missing hook infrastructure"}, "gate-fix:": {"status":"failed"} }'
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "$PR_LOOP" \
        '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":552,"branch":"b","name":"n","task":"t"}' "$replies"
    assert_success
    json="$output"
    run jq -e '.result.codexVerdict == "blocked" and
        ([.calls[].role | startswith("publish:")] | any | not) and
        (.calls[] | select(.role | startswith("gate-fix:")) | .prompt |
            contains("Do not add workflow infrastructure (job modules or hooks) to the PR branch") and
            contains("return failed and report red"))' <<<"$json"
    assert_success
}

@test "pr-loop light CI repair follows touched-spec rules without full-mode tier bans (#552)" {
    run _pl_run '{"mode":"light","codex":"off"}'
    assert_success
    run jq -e '.calls[] | select(.role == "ci:#7") | .prompt |
        contains("Locally run only just test lint and touched specs") and
        (contains("Never run matrix, integration, system, system-real, acceptance") | not)' <<<"$output"
    assert_success
}

_handover_snapshot_run() {
    local root="${BATS_TEST_TMPDIR}/snapshot" replies="$1"
    mkdir -p "${root}/lib" "${root}/home/.config/ghostty" "${root}/home/.local/share"
    cp "${REPO_ROOT}/lib/"{link,config,log}.sh "${root}/lib/"
    printf 'original\n' > "${root}/home/.config/ghostty/config"
    replies="$(jq --arg d "${root}" '."sync:".repoDir=$d' <<<"${replies}")"
    HOME="${root}/home" XDG_CONFIG_HOME="${root}/home/.config" XDG_CACHE_HOME="${root}/home/.cache" \
        XDG_DATA_HOME="${root}/home/.local/share" \
        run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" \
        "$(jq -cn --arg d "${root}" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')" \
        "${replies}" exec-handover-snapshots
    assert_success
}

@test "milestone-handover compares disk snapshots despite a relayed inode transcription error (#642)" {
    HANDOVER_REAL_HOOKS=1 HANDOVER_RELAY_ERROR=snapshot:claude-after _handover_snapshot_run "$(_handover_replies)"
    run jq -e '.result.status == "prepared" and
        ([.calls[].role] | index("independent-publish:") != null) and
        ([.ran[] | select(.snapshot) | .comparison] | all(
            .equal == true and .diff == [] and .snapshot == null and
            (.digests.before | test("^[0-9a-f]{64}$")) and .digests.before == .digests.after)) and
        ([.ran[] | select(.snapshot) | .data.snapshot] | .[2] == .[3])' <<<"${output}"
    assert_success
}

@test "milestone-handover snapshot comparison runs a digest-verified program file with path-only arguments (#642)" {
    HANDOVER_REAL_HOOKS=1 _handover_snapshot_run "$(_handover_replies)"
    run jq -e '.result.status == "prepared" and
        ([.ran[] | select(.snapshot) | .cmd] | length == 4 and all(
            (contains("node -e") or contains("readFileSync") or contains("require(") | not) and
            contains("sha256sum --check --status") and
            test("node '\''[^'\'']*/independent-snapshot-compare-[a-z]+-[a-z]+[.]cjs'\'' '\''[^'\'']*[.]json'\'' '\''[^'\'']*[.]json'\''$")))' \
        <<<"${output}"
    assert_success
    rm -rf "${BATS_TEST_TMPDIR}/snapshot"
    HANDOVER_COMPARE_TAMPER=snapshot:codex-after _handover_snapshot_run "$(_handover_replies)"
    run jq -e '.result.status == "independent-failed" and .result.reviewer == "codex" and
        (.result.snapshot.error | contains("independent-snapshot-compare-codex-after.cjs") and contains("digest mismatch")) and
        .calls[-1].role == "snapshot:codex-after" and .ran[-1].rc != 0 and
        ([.calls[].role] | index("independent-claude:") == null)' <<<"${output}"
    assert_success
}

@test "milestone-handover decides restoration from equal and diff despite a mis-copied relayed digest (#642)" {
    HANDOVER_RELAY_ERROR=snapshot:claude-after HANDOVER_RELAY_ERROR_KIND=digest \
        _handover_snapshot_run "$(_handover_replies)"
    run jq -e '.result.status == "prepared" and
        ([.calls[].role] | index("independent-publish:") != null) and
        ([.ran[] | select(.snapshot)][3].comparison | .equal == true and .digests.before == .digests.after)' <<<"${output}"
    assert_success
}

@test "milestone-handover equal host snapshots without a journal proceed to Claude (#577)" {
    _handover_snapshot_run "$(_handover_replies)"
    run jq -e '.result.status == "prepared" and
        ([.calls[].role] | index("independent-claude:") != null) and
        [.ran[] | select(.snapshot) | .role] ==
            ["snapshot:codex-before", "snapshot:codex-after", "snapshot:claude-before", "snapshot:claude-after"] and
        ([.ran[] | select(.snapshot) | .rc] | all(. == 0)) and
        ([.ran[] | select(.snapshot) | .data.snapshot] | .[0] == .[1] and .[2] == .[3]) and
        ([.ran[] | select(.snapshot)][0].data.snapshot | to_entries | any(.key | endswith("ghostty/config")))' <<<"${output}"
    assert_success
}

@test "milestone-handover unrelated HOME and data siblings do not block independent reviewers (#577)" {
    HANDOVER_UNRELATED_SIBLINGS=1 _handover_snapshot_run "$(_handover_replies)"
    run jq -e '.result.status == "prepared" and
        ([.calls[].role] | index("independent-claude:") != null) and
        ([.ran[] | select(.snapshot) | .data.snapshot] | .[0] == .[1] and .[2] == .[3])' <<<"${output}"
    assert_success
    assert [ -s "${BATS_TEST_TMPDIR}/snapshot/home/.claude.json" ]
    assert [ -s "${BATS_TEST_TMPDIR}/snapshot/home/.local/share/recently-used.xbel" ]
}

@test "milestone-handover disk differences fail closed with paths fields and digests (#642)" {
    local reviewer
    for reviewer in codex claude; do
        HANDOVER_MUTATE="independent-${reviewer}" _handover_snapshot_run "$(_handover_replies)"
        run jq -e --arg r "${reviewer}" '.result.status == "independent-failed" and
            .result.reviewer == $r and .result.cleanup.restored == false and
            (.result.cleanup.comparison | .equal == false and
                (.digests.before | test("^[0-9a-f]{64}$")) and
                (.digests.after | test("^[0-9a-f]{64}$")) and .digests.before != .digests.after and
                any(.diff[]; (.path | endswith("ghostty/config")) and (.fields | index("sha256") != null))) and
            ([.calls[].role] | index("independent-publish:") == null)' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover snapshot mismatch blocks despite a successful cleanup claim (#577)" {
    local reviewer
    for reviewer in codex claude; do
        HANDOVER_MUTATE="independent-${reviewer}" _handover_snapshot_run "$(_handover_replies)"
        run jq -e --arg r "${reviewer}" '.result.status == "independent-failed" and .result.reviewer == $r and
            ([.calls[].role] | index("independent-assess:") == null) and
            (if $r == "codex" then [.calls[].role] | index("independent-claude:") == null else true end)' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover missing or invalid disk snapshots fail closed and name the file (#642)" {
    local kind moment
    for kind in missing json empty schema; do
        for moment in before after; do
            HANDOVER_SNAPSHOT_DAMAGE="snapshot:codex-${moment}" HANDOVER_SNAPSHOT_DAMAGE_KIND="$kind" \
                _handover_snapshot_run "$(_handover_replies)"
            run jq -e --arg m "$moment" '.result.status == "independent-failed" and
                .result.reviewer == "codex" and
                (.result.snapshot.error | contains("independent-snapshot-codex-" + $m + ".json")) and
                ([.calls[].role] | index("independent-claude:") == null) and
                (if $m == "after" then .result.cleanup.restored == false else true end)' <<<"${output}"
            assert_success
            rm -rf "${BATS_TEST_TMPDIR}/snapshot"
        done
    done
}

@test "milestone-handover tracked snapshot stat or sha256 failure fails closed before serving the next stage (#577)" {
    local reviewer moment kind
    for reviewer in codex claude; do
        for moment in before after; do
            for kind in stat sha256; do
                HANDOVER_SNAPSHOT_FAILURE="snapshot:${reviewer}-${moment}" HANDOVER_SNAPSHOT_FAILURE_KIND="${kind}" \
                    _handover_snapshot_run "$(_handover_replies)"
                run jq -e --arg r "${reviewer}" --arg m "${moment}" '
                    .result.status == "independent-failed" and .result.reviewer == $r and
                    .calls[-1].role == ("snapshot:" + $r + "-" + $m) and
                    .ran[-1].rc != 0 and
                    ([.calls[].role] | index("independent-assess:") == null)' <<<"${output}"
                assert_success
                rm -rf "${BATS_TEST_TMPDIR}/snapshot"
            done
        done
    done
}

@test "milestone-handover derives restoration from equal workflow snapshots and stopped children (#577)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' \
        "$(_handover_replies | jq '."independent-cleanup:"={restored:false,childrenStopped:true} |
            ."independent-claude-cleanup:"={restored:false,childrenStopped:true}')"
    run jq -e '.result.status == "prepared" and
        ([.calls[].role] | index("independent-claude:") != null)' <<<"${output}"
    assert_success
}

# Exercise the actual gh-side filter against unfiltered PR data.
_pl_red_gh() {
    mkdir -p "${BATS_TEST_TMPDIR}/bin"
    cat > "${BATS_TEST_TMPDIR}/bin/gh" <<'SH'
#!/bin/sh
while [ "$#" -gt 0 ]; do
    if [ "$1" = --jq ]; then
        jq "$2" "$RED_SOURCE"
        exit "$?"
    fi
    shift
done
exit 1
SH
    chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
}

@test "pr-loop finds RED among many comments using only filtered evidence (#678)" {
    local root="${BATS_TEST_TMPDIR}" json
    jq -n '{body:"PR description", comments:([range(0;500) | {body:("review note " + tostring)}] +
        [{body:"## RED\n```text\njust test unit test/unit/example_spec.bats\nnot ok 1 regression\n```"}])}' > "${root}/pr.json"
    _pl_red_gh
    RED_SOURCE="${root}/pr.json" PATH="${root}/bin:${PATH}" \
        run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' '{"evidence":"<stdout>"}' exec-red-record
    assert_success
    json="$output"
    run jq -e '.result.reviewVerdict == "mergeable" and
        ([.ran[] | select(.cmd | startswith("gh pr view"))] | length == 1) and
        .result.blockingLeft == [] and
        (.ran[] | select(.cmd | startswith("gh pr view")) | .stdout | utf8bytelength < 16384)' <<<"$json"
    assert_success
}

@test "pr-loop bounds transported RED evidence with 50 large qualifying comments (#678)" {
    local root="${BATS_TEST_TMPDIR}" json
    jq -n '([range(0;2000) | "large review detail"] | join("\n")) as $large |
        {body:("## RED\nNo valid block\n" + $large), comments:
            ([{body:"## RED exemption\nReason: comments cannot exempt"}] +
            [range(0;50) | {body:("## Review\n" + $large +
                "\n## RED\n```text\n" + $large +
                "\njust test unit test/unit/example_spec.bats " + ("x" * 20000) +
                "\nnot ok 1 regression " + ("失敗" * 20000) + "\n```\n## Notes\n" + $large)}])}' > "${root}/pr.json"
    _pl_red_gh
    RED_SOURCE="${root}/pr.json" PATH="${root}/bin:${PATH}" \
        run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' '{"evidence":"<stdout>"}' exec-red-record
    assert_success
    json="$output"
    run jq -e '.result.reviewVerdict == "mergeable" and
        ([.ran[] | select(.cmd | startswith("gh pr view"))] | length == 1) and
        (.ran[] | select(.cmd | startswith("gh pr view")) | .stdout |
            utf8bytelength < 16384) and .result.blockingLeft == []' <<<"$json"
    assert_success
}

@test "pr-loop treats null RED bodies as empty without read errors (#678)" {
    local root="${BATS_TEST_TMPDIR}" scenario expected json
    _pl_red_gh
    for scenario in null-description null-comment absent; do
        jq -n --arg scenario "$scenario" '
            "## RED\n```text\njust test unit test/unit/example_spec.bats\nnot ok 1 regression\n```" as $red |
            if $scenario == "null-description" then {body:null,comments:[{body:$red}]}
            elif $scenario == "null-comment" then {body:"",comments:[{body:null},{body:$red}]}
            else {body:null,comments:[{body:null}]} end' > "${root}/pr.json"
        RED_SOURCE="${root}/pr.json" PATH="${root}/bin:${PATH}" \
            run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' '{"evidence":"<stdout>"}' exec-red-record
        assert_success
        json="$output"
        expected=mergeable
        if [ "$scenario" = absent ]; then expected=blocked; fi
        run jq -e --arg expected "$expected" '(if $expected == "blocked" then .result.codexVerdict == "blocked" else .result.reviewVerdict == $expected end) and
            ([.ran[] | select(.cmd | startswith("gh pr view"))] | length == 1) and
            (.ran[] | select(.cmd | startswith("gh pr view")) | .stdout | utf8bytelength < 16384) and
            .result.blockingLeft == (if $expected == "blocked" then
                ["PR 缺少 RED 紀錄；請補上實際指令與失敗 TAP 輸出後重跑"] else [] end)' <<<"$json"
        assert_success
    done
}

@test "pr-loop rejects RED prose without a Markdown heading during transport (#678)" {
    local root="${BATS_TEST_TMPDIR}" json
    jq -n '{body:"RED\n```text\njust test unit test/unit/example_spec.bats\nnot ok 1 regression\n```",
        comments:[{body:"RED exemption\nReason: missing heading"}]}' > "${root}/pr.json"
    _pl_red_gh
    RED_SOURCE="${root}/pr.json" PATH="${root}/bin:${PATH}" \
        run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' '{"evidence":"<stdout>"}' exec-red-record
    assert_success
    json="$output"
    run jq -e '.result.codexVerdict == "blocked" and
        .result.blockingLeft == ["PR 缺少 RED 紀錄；請補上實際指令與失敗 TAP 輸出後重跑"] and
        ([.ran[] | select(.cmd | startswith("gh pr view"))] | length == 1) and
        (.ran[] | select(.cmd | startswith("gh pr view")) | .stdout | utf8bytelength < 16384)' <<<"$json"
    assert_success
}

@test "pr-loop preserves CRLF exemption records during transport (#678)" {
    local root="${BATS_TEST_TMPDIR}" json
    jq -n '{body:"## RED exemption\r\nReason: docs only\r\n## Notes\r\nUnrelated",
        comments:[]}' > "${root}/pr.json"
    _pl_red_gh
    RED_SOURCE="${root}/pr.json" PATH="${root}/bin:${PATH}" \
        run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' '{"evidence":"<stdout>"}' exec-red-record
    assert_success
    json="$output"
    run jq -e '.result.reviewVerdict == "mergeable" and
        .result.blockingLeft == [] and
        ([.ran[] | select(.cmd | startswith("gh pr view"))] | length == 1) and
        (.ran[] | select(.cmd | startswith("gh pr view")) | .stdout | utf8bytelength < 16384)' <<<"$json"
    assert_success
}

@test "pr-loop retries unreadable RED evidence once and reports a read failure (#678)" {
    local record json
    for record in null '{"evidence":"summary at /tmp/evidence.json"}' '{"evidence":""}' \
        '{"evidence":"{\"body\":\"\",\"comments\":[{}]}"}'; do
        run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' "$record"
        assert_success
        json="$output"
        run jq -e '.error == null and .result.codexVerdict == "blocked" and
            .result.blockingLeft == ["無法讀取 PR RED 紀錄；重試一次仍失敗，請排除讀取錯誤後重跑"] and
            ([.calls[] | select(.role | startswith("red-record:"))] | length == 2) and
            ([.calls[] | select(.phase == "Codex")] | length == 0)' <<<"$json"
        assert_success
    done
}

@test "pr-loop reports genuine RED absence without retrying the read (#678)" {
    run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' \
        '{"evidence":"[]"}'
    assert_success
    local json="$output"
    run jq -e '.error == null and .result.codexVerdict == "blocked" and
        .result.blockingLeft == ["PR 缺少 RED 紀錄；請補上實際指令與失敗 TAP 輸出後重跑"] and
        ([.calls[] | select(.role | startswith("red-record:"))] | length == 1) and
        ([.calls[] | select(.phase == "Codex")] | length == 0)' <<<"$json"
    assert_success
}

@test "pr-loop accepts only shell assignment prefixes in RED commands (#619)" {
    local prefix expected json
    _pl_red_gh
    while IFS='|' read -r expected prefix _; do
        jq -n --arg prefix "$prefix" '{body:
            ("## RED\n```text\n" + $prefix + "just test unit test/unit/example_spec.bats\nnot ok 1 regression\n```"),
            comments:[]}' > "${BATS_TEST_TMPDIR}/pr.json"
        RED_SOURCE="${BATS_TEST_TMPDIR}/pr.json" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" \
            run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' '{"evidence":"<stdout>"}' exec-red-record
        assert_success
        json="$output"
        run jq -e --arg expected "$expected" '(if $expected == "blocked" then .result.codexVerdict == "blocked" else .result.reviewVerdict == $expected end) and
            .result.blockingLeft == (if $expected == "blocked" then
                ["PR 缺少 RED 紀錄；請補上實際指令與失敗 TAP 輸出後重跑"] else [] end) and
            ([.ran[] | select(.cmd | startswith("gh pr view"))] | length == 1) and
            (.ran[] | select(.cmd | startswith("gh pr view")) | .stdout | utf8bytelength < 16384)' <<<"$json"
        assert_success
    done <<'CASES'
mergeable|WORKTOOL_STRESS=1 |
mergeable||
mergeable|$ |
mergeable|$ WORKTOOL_STRESS=1 _MODE2=fast |
mergeable|LABEL='stress run' |
mergeable|LABEL="stress run" WORKTOOL_STRESS=1 |
mergeable|LABEL='' EMPTY="" |
blocked|echo |
blocked|WORKTOOL_STRESS=1 echo |
blocked|env WORKTOOL_STRESS=1 |
blocked|1MODE=fast |
blocked|BAD-NAME=fast |
blocked|LABEL='unterminated |
blocked|LABEL="unterminated |
CASES
}

@test "pr-loop accepts reasoned no-behaviour exemptions only in PR descriptions (#607)" {
    local body comments json expected
    _pl_red_gh
    for body in '## RED exemption' '## RED exemption
Reason:   ' '## RED exemption
Reason: 僅修正文句，沒有行為變更。'; do
        for comments in '[]' '[{"body":"## RED exemption\nReason: docs only"}]'; do
            jq -n --arg body "$body" --argjson comments "$comments" \
                '{body:$body,comments:$comments}' > "${BATS_TEST_TMPDIR}/pr.json"
            RED_SOURCE="${BATS_TEST_TMPDIR}/pr.json" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" \
                run _pl_run '{}' '{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' '{"evidence":"<stdout>"}' exec-red-record
            assert_success
            json="$output"
            expected=blocked
            if [[ "$body" == *'Reason: 僅'* ]]; then expected=mergeable; fi
            run jq -e --arg expected "$expected" '(if $expected == "blocked" then .result.codexVerdict == "blocked" else .result.reviewVerdict == $expected end) and
                .result.blockingLeft == (if $expected == "blocked" then
                    ["PR 缺少 RED 紀錄；請補上實際指令與失敗 TAP 輸出後重跑"] else [] end) and
                ([.ran[] | select(.cmd | startswith("gh pr view"))] | length == 1) and
                (.ran[] | select(.cmd | startswith("gh pr view")) | .stdout | utf8bytelength < 16384)' <<<"$json"
            assert_success
        done
    done
}

@test "milestone-handover persists Findings returned as content without agent file writes (#612)" {
    local root="${BATS_TEST_TMPDIR}/content only" args replies json
    args="$(jq -cn --arg d "$root" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')"
    replies="$(_handover_replies | jq --arg d "$root" '
        ."sync:".repoDir=$d | ."findings:"={content:"F1 中文\n\nLiteral `code`, $HOME, quote: '\''\n"}')"
    mkdir -p "$root"
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" "$args" "$replies" exec-handover-files
    assert_success
    json="$output"
    jq -c '{status:.result.status,report:.result.report}' <<<"$json"
    run jq -e '.result.status == "prepared"' <<<"$json"
    assert_success
    run jq -e --rawfile actual "$root/.agents/state/milestone-handover-7-$(printf 'a%.0s' {1..40})/findings.md" \
        '."findings:".content == $actual' <<<"$replies"
    assert_success
}

@test "milestone-handover persists all returned scratch reports without producer writes (#612)" {
    local root="${BATS_TEST_TMPDIR}/all content" scratch args replies json
    scratch="$root/.agents/state/milestone-handover-7-$(printf 'a%.0s' {1..40})"
    mkdir -p "$root"
    args="$(jq -cn --arg d "$root" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')"
    replies="$(_handover_replies | jq --arg d "$root" '
        ."sync:".repoDir=$d | ."machine:"={content:"機器證據\n\n"} |
        ."evidence:" += {evidenceContent:"[claude] 證據\n",readyContent:"[claude] 待驗收\n\n"}')"
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" "$args" "$replies" exec-handover-files
    assert_success
    json="$output"
    run jq -e '.result.status == "prepared"' <<<"$json"
    assert_success
    run jq -e --rawfile machine "$scratch/machine.md" --rawfile evidence "$scratch/evidence.md" \
        --rawfile ready "$scratch/ready.md" --rawfile codex "$scratch/independent-codex-report.md" \
        --rawfile claude "$scratch/independent-claude-report.md" '
        ."machine:".content == $machine and ."evidence:".evidenceContent == $evidence and
        ."evidence:".readyContent == $ready and
        ("[claude]\n" + ."independent-codex:") == $codex and
        ("[claude]\n" + ."independent-claude:") == $claude' <<<"$replies"
    assert_success
    run jq -e '[.calls[] | select(.role | test("^(review:|independent-(codex:|cleanup:|claude:|claude-cleanup:|publish:))")) |
        .prompt | contains("workflow artifacts") and contains("byte-identical") and contains("node -e")] | all' <<<"$json"
    assert_success
}

@test "milestone-handover persists artifacts larger than 128 KiB without argv overflow (#612)" {
    local root="${BATS_TEST_TMPDIR}/large artifacts" args replies json scratch
    mkdir -p "$root"
    scratch="$root/.agents/state/milestone-handover-7-$(printf 'a%.0s' {1..40})"
    args="$(jq -cn --arg d "$root" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')"
    replies="$root/replies.json"
    _handover_replies | jq --arg d "$root" '
        ."sync:".repoDir=$d | ([range(0;20000) | "中文𠮷 `\\n"] | join("")) as $large |
        ."findings:".content=$large | ."independent-codex:"=$large | ."independent-claude:"=$large' > "$replies"
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" "$args" "@$replies" exec-handover-files
    assert_success
    json="$output"
    run jq -e '.error == null and .result.status == "prepared"' <<<"$json"
    assert_success
    run jq -e --rawfile findings "$scratch/findings.md" --rawfile codex "$scratch/independent-codex-report.md" \
        --rawfile claude "$scratch/independent-claude-report.md" '
        ."findings:".content == $findings and ("[claude]\n" + ."independent-codex:") == $codex and
        ("[claude]\n" + ."independent-claude:") == $claude' "$replies"
    assert_success
}

@test "milestone-handover stops with the failing file when artifact writers alter or reject producer content (#612)" {
    local root="${BATS_TEST_TMPDIR}/writer faults" args replies json row stage file expected kind
    mkdir -p "$root"
    args="$(jq -cn --arg d "$root" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')"
    replies="$(_handover_replies | jq --arg d "$root" '
        ."sync:".repoDir=$d | ."findings:".content="ORIGINAL ledger\n" |
        ."machine:".content="ORIGINAL ledger\n" | ."independent-codex:"="ORIGINAL ledger\n" |
        ."independent-claude:"="ORIGINAL ledger\n" |
        ."evidence:" += {evidenceContent:"ORIGINAL ledger\n",readyContent:"ORIGINAL ledger\n"}')"
    for row in 'Findings:findings.md:findings-failed' 'Machine:machine.md:machine-failed' \
        'Independent reports:independent-codex-report.md:independent-publish-failed' \
        'Independent reports:independent-claude-report.md:independent-publish-failed' \
        'Evidence:evidence.md:evidence-failed' 'Evidence:ready.md:evidence-failed'; do
        IFS=: read -r stage file expected <<<"$row"
        for kind in altered error; do
            run env HANDOVER_WRITE_FAULT="$stage:$file:$kind" node \
                "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
                "${WF_DIR}/milestone-handover.js" "$args" "$replies" exec-handover-files
            assert_success
            json="$output"
            run jq -e --arg status "$expected" --arg file "$file" --arg stage "$stage" '
                .error == null and .result.status == $status and
                (.result.report.detail.error | contains($file)) and
                .calls[-1].role == ("artifact-write:" + $stage)' <<<"$json"
            assert_success
        done
    done
}

@test "milestone-handover artifact commands pass registered Bash hooks with hostile report data (#614)" {
    local root="${BATS_TEST_TMPDIR}/hook safe" args replies json scratch
    mkdir -p "$root"
    args="$(jq -cn --arg d "$root" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')"
    replies="$root/replies.json"
    _handover_replies | jq --arg d "$root" '
        ."sync:".repoDir=$d |
        ("gh api --paginate repos/<owner>/<repo>/issues/157/comments\ngh pr comment\n" +
         "https://api.github.com/repos/example/project/issues/157/comments\n" +
         ("允許" + "合併") + "\ncodex node -e\n中文𠮷 ` $HOME '\''\n\n") as $data |
        ."findings:".content=$data | ."machine:".content=$data |
        ."independent-codex:"=$data | ."independent-claude:"=$data |
        ."evidence:" += {evidenceContent:$data,readyContent:$data}' > "$replies"
    run env HANDOVER_REAL_HOOKS=1 node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" "$args" "@$replies" exec-handover-files
    assert_success
    json="$output"
    jq -c '{result,failed:[.ran[]|select(.rc != 0)]}' <<<"$json"
    run jq -e '.error == null and .result.status == "prepared" and
        ([.ran[].rc] | all(. == 0))' <<<"$json"
    assert_success
    scratch="$root/.agents/state/milestone-handover-7-$(printf 'a%.0s' {1..40})"
    run jq -e --rawfile findings "$scratch/findings.md" --rawfile machine "$scratch/machine.md" \
        --rawfile codex "$scratch/independent-codex-report.md" --rawfile claude "$scratch/independent-claude-report.md" \
        --rawfile evidence "$scratch/evidence.md" --rawfile ready "$scratch/ready.md" '
        ."findings:".content == $findings and ."machine:".content == $machine and
        ("[claude]\n" + ."independent-codex:") == $codex and
        ("[claude]\n" + ."independent-claude:") == $claude and
        ."evidence:".evidenceContent == $evidence and ."evidence:".readyContent == $ready' "$replies"
    assert_success
}

@test "milestone-handover Codex tasks write artifacts directly while Claude keeps its protocol (#623)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '
        [.calls[] | select(.role == "review:" or .role == "independent-publish:") |
            .prompt | split("BEGIN CODEX TASK\n")[1] | split("\nEND CODEX TASK")[0]] as $tasks |
        ($tasks | length == 2) and
        ([$tasks[] | contains("write artifacts directly to the specified destination paths") and
            contains("your own file tools or shell") and
            contains("Never paste report content into gh commands") and
            (test("use Write|Write tool|scratchpad|Artifact copy template|Artifact digest template") | not)] | all) and
        ([.calls[] | select(.role == "review:" or .role == "independent-publish:") |
            .prompt | split("BEGIN CODEX TASK")[0] |
            contains("use Write") and contains("scratchpad directory") and
            contains("Artifact copy template")] | all)' <<<"$output"
    assert_success
}

@test "milestone-handover independent Codex gets direct writes while Claude acceptance and cleanup retain Write (#623)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '
        (.calls[] | select(.role == "independent-codex:") | .prompt |
            split("BEGIN TASK\n")[1] | split("\nEND TASK")[0] |
            contains("write artifacts directly to the specified destination paths") and
            contains("your own file tools or shell") and
            contains("Never paste report content into gh commands") and
            contains("recovery journal") and
            (test("use Write|Write tool|scratchpad|Artifact copy template|Artifact digest template") | not)) and
        ([.calls[] | select(.role == "independent-codex:" or .role == "independent-claude:" or
            .role == "independent-cleanup:" or .role == "independent-claude-cleanup:") |
            .prompt | split("BEGIN TASK\n")[0] |
            contains("use Write") and contains("scratchpad directory") and
            contains("Artifact copy template")] | length == 4 and all)' <<<"$output"
    assert_success
}

@test "milestone-handover final Codex publisher receives direct artifact rules (#623)" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '.calls[] | select(.role == "independent-publish:") | .prompt |
        split("Then launch a fresh Codex publisher")[1] |
        contains("Pass these artifact rules verbatim to this publisher:") and
        contains("write artifacts directly to the specified destination paths") and
        contains("your own file tools or shell") and
        contains("Never paste report content into gh commands") and
        (test("use Write|Write tool|scratchpad|Artifact copy template") | not)' <<<"$output"
    assert_success
}

@test "milestone-handover stage-owned artifacts use file-only commands allowed by real hooks (#614)" {
    local root="${BATS_TEST_TMPDIR}/owned artifacts" args replies json
    mkdir -p "$root"
    args="$(jq -cn --arg d "$root" '{repo:"o/r",repoDir:$d,base:"m3/5-acceptance",pr:7}')"
    replies="$(_handover_replies | jq --arg d "$root" '
        ."sync:".repoDir=$d | ."findings:".content=(
        "gh api --paginate repos/<owner>/<repo>/issues/157/comments\ngh pr comment\n" +
        "https://api.github.com/repos/example/project/issues/157/comments\n" +
        ("允許" + "合併") + "\ncodex node -e\n中文𠮷 '\'' ` $HOME\n\n")')"
    run env HANDOVER_REAL_HOOKS=1 HANDOVER_OWNED_ARTIFACTS=1 node \
        "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" \
        "${WF_DIR}/milestone-handover.js" "$args" "$replies" exec-handover-files
    assert_success
    json="$output"
    jq -c '{error,result}' <<<"$json"
    run jq -e '.error == null and .result.status == "prepared" and
        ([.ran[]|select(.artifact)]|length == 11) and
        ([.ran[]|select(.artifact)|.byteExact]|all) and
        ([.ran[].cmd | contains("gh api --paginate") or contains("gh pr comment") or
            contains("api.github.com") or contains("codex node -e")]|any|not)' <<<"$json"
    assert_success
}

@test "doc/workflow.md explains independent report classification and coverage (#669)" {
    run sed -n '/^8\. \*\*獨立報告彙整與發布/,/^9\. /p' "${REPO_ROOT}/doc/workflow.md"
    assert_success
    assert_output --partial '任一報告有程式、文件或測試缺陷（defects）就阻擋'
    assert_output --partial '同一 frozen head 的 passingEvidence 補足，就不阻擋'
    assert_output --partial 'coveredEvidence 記錄項目、缺證據的報告（missingFrom）、補足的報告（coveredBy）'
    assert_output --partial '兩份報告都沒有該 head 的通過證據時仍阻擋'
    assert_output --partial '主觀感受、人類 gate、維護者自己的主機'
    assert_output --partial '桌面鎖定或沒有圖形 session 而回未判定 rc=3'
    assert_output --partial 'pendingHuman，不阻擋，但不能寫成已通過'
    assert_output --partial '任一報告無法分類或分類格式不符都失敗收場'
    assert_output --partial '判定留言與 ready 草稿都要分開列出 defects、agent 能取得的證據缺口與 pendingHuman'
}

@test "milestone-handover credits same-head evidence from the other report (#669)" {
    local replies
    replies="$(_handover_replies | jq '."independent-assess:".codex.insufficientEvidence=["5.1"] |
        ."independent-assess:".claude.passingEvidence=[{item:"5.1",head:("a" * 40),evidence:"command rc=0; expected output"}]')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
    run jq -e '.result.status == "prepared" and .result.issues == [] and
        .result.coveredEvidence == [{item:"5.1",missingFrom:"codex",coveredBy:"claude",head:("a" * 40),evidence:"command rc=0; expected output"}] and
        ([.calls[] | select(.role == "independent-publish:" or .role == "evidence:") |
            .prompt | contains("coveredBy") and contains("5.1")] | all)' <<<"${output}"
    assert_success
}

@test "milestone-handover rejects a report's own passing evidence for its gap (#669)" {
    local reviewer replies
    for reviewer in codex claude; do
        replies="$(_handover_replies | jq --arg reviewer "${reviewer}" '
            ."independent-assess:"[$reviewer].insufficientEvidence=["5.1"] |
            ."independent-assess:"[$reviewer].passingEvidence=[{item:"5.1",head:("a" * 40),evidence:"command rc=0; expected output"}] |
            ."independent-publish:".line=("交出判定：不可交出 head=" + ("a" * 40))')"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e '.result.status == "prepared" and .result.insufficientEvidence == ["5.1"] and
            .result.issues == ["5.1"] and .result.coveredEvidence == [] and
            .result.verdict == ("交出判定：不可交出 head=" + ("a" * 40))' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover blocks uncovered gaps and rejects malformed coverage (#669)" {
    local replies coverage
    for coverage in '[]' '[{"item":"5.1","head":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","evidence":"rc=0"}]'; do
        replies="$(_handover_replies | jq --argjson coverage "${coverage}" '
            ."independent-assess:".codex.insufficientEvidence=["5.1"] |
            ."independent-assess:".claude.insufficientEvidence=["5.1"] |
            ."independent-assess:".claude.passingEvidence=$coverage |
            ."independent-publish:".line=("交出判定：不可交出 head=" + ("a" * 40))')"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e '.result.status == "prepared" and .result.insufficientEvidence == ["5.1"] and
            .result.coveredEvidence == [] and .result.verdict == ("交出判定：不可交出 head=" + ("a" * 40))' <<<"${output}"
        assert_success
    done
    for coverage in 'null' '{}' '[{"item":"5.1","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","evidence":""}]'; do
        replies="$(_handover_replies | jq --argjson coverage "${coverage}" '."independent-assess:".claude.passingEvidence=$coverage')"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e '.result.status == "independent-failed" and
            ([.calls[].role] | index("independent-publish:") == null)' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover lists maintainer reservations separately without claiming passes (#669)" {
    local replies
    replies="$(_handover_replies | jq '."independent-assess:".claude.pendingHuman=["subjective feel", "human gate", "maintainer host", "locked desktop rc=3", "no graphical session rc=3"]')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
    run jq -e '.result.status == "prepared" and .result.issues == [] and (.result.pendingHuman | length == 5) and
        .result.verdict == ("交出判定：可交出 head=" + ("a" * 40)) and
        ([.calls[] | select(.role == "independent-publish:" or .role == "evidence:") | .prompt |
            contains("Separate defects, agent-obtainable evidence gaps and pendingHuman") and
            contains("Never present pendingHuman as passed") and contains("locked desktop rc=3") and
            contains("no graphical session rc=3")] | all) and
        (.calls[] | select(.role == "independent-assess:") | .prompt |
            contains("subjective feel, human gates") and
            contains("locked desktop or no graphical session") and contains("rc=3"))' <<<"${output}"
    assert_success
}

@test "milestone-handover blocks every defect even with passing evidence (#669)" {
    local reviewer replies
    for reviewer in codex claude; do
        replies="$(_handover_replies | jq --arg reviewer "${reviewer}" '
            ."independent-assess:"[$reviewer].defects=["documented output mismatch", "wrong comment", "test defect"] |
            ."independent-assess:".claude.passingEvidence=[{item:"documented output mismatch",head:("a" * 40),evidence:"rc=0"}] |
            ."independent-publish:".line=("交出判定：不可交出 head=" + ("a" * 40))')"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e '.result.status == "prepared" and (.result.defects | length == 3) and
            .result.issues == .result.defects and
            .result.verdict == ("交出判定：不可交出 head=" + ("a" * 40)) and
            (.calls[] | select(.role == "independent-assess:") | .prompt |
                contains("Code, documentation and test defects") and contains("documentation versus actual output mismatches") and
                contains("wrong comments") and contains("Any defect in either report blocks"))' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover never treats unclassifiable reports as empty success (#669)" {
    local mutation replies
    for mutation in '."independent-assess:"="unclassifiable"' \
        '."independent-assess:".error="cannot classify"' \
        '."independent-assess:".codex.error="cannot classify codex"' \
        'del(."independent-assess:".claude.defects)' \
        '."independent-assess:".claude.pendingHuman=[""]'; do
        replies="$(_handover_replies | jq "${mutation}")"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e '.result.status == "independent-failed" and
            .result.verdict == ("交出判定：不可交出 head=" + ("a" * 40)) and
            ([.calls[].role] | index("independent-publish:") == null)' <<<"${output}"
        assert_success
    done
}

@test "pr-loop keeps review notes out of commits for Implement and Fix (#675)" {
    local implementer role json
    for implementer in codex claude; do
        for role in implement fix; do
            if [[ "$role" == implement ]]; then
                run _pl_run "{\"implementer\":\"$implementer\"}"
            else
                run _pl_blocked_run "$implementer"
            fi
            assert_success
            json="$output"
            run jq -e --arg role "$role:" '[.calls[] |
                select(.role | startswith($role)) | .prompt |
                contains("Review notes, round evidence and coordination notes") and
                contains("PR comments or the gitignored .agents/state/") and
                contains("Never commit these notes into the repo") and
                contains("doc/evidence/ is only for acceptance evidence")] |
                length > 0 and all' <<<"$json"
            assert_success
        done
    done
}

@test "pr-loop fixes defects despite a mergeable reviewer verdict in the same run (#680)" {
    local implementer json
    for implementer in codex claude; do
        run _pl_run "{\"implementer\":\"${implementer}\",\"maxRounds\":1}" \
            '{"verdict":"mergeable","defects":["wrong exit code"],"limitations":[],"suggestions":[],"answer":"可合併"}'
        assert_success
        json="${output}"
        run jq -e '.error == null and .result.codexVerdict == "blocked" and
            .result.rounds == 1 and (.result.blockingLeft | index("wrong exit code") != null) and
            ([.calls[] | select(.role | startswith("fix:"))] | length) == 1 and
            (.calls[] | select(.role | startswith("fix:")) | .prompt | contains("wrong exit code"))' <<<"${json}"
        assert_success
    done
}

@test "pr-loop returns limitations for the PR known limitations section without blocking (#680)" {
    local verdict json
    for verdict in blocked no-output mergeable; do
        run _pl_run '{"maxRounds":0}' \
            "{\"verdict\":\"${verdict}\",\"defects\":[],\"limitations\":[\"environment risk\"],\"suggestions\":[\"optional cleanup\"],\"answer\":\"review complete\"}"
        assert_success
        json="${output}"
        run jq -e '.error == null and .result.reviewVerdict == "mergeable" and
            .result.blockingLeft == [] and .result.limitations == ["environment risk"] and
            .result.suggestions == ["optional cleanup"] and
            ([.calls[] | select(.role | startswith("fix:"))] | length) == 0' <<<"${json}"
        assert_success
    done
}

_pl_auto_gh() {
    local root="$1"
    cat > "$root/bin/gh" <<'SH'
#!/bin/sh
set -eu
case "$1 $2" in
    "pr view")
        if [ "${*#*--jq}" != "$*" ]; then
            case "${AUTO_HEAD_CHANGE:-}" in
                before) printf '%s\n' def ;;
                after) if [ -e "$AUTO_ROOT/watched" ]; then printf '%s\n' def; else printf '%s\n' abc; fi ;;
                unreadable) exit 1 ;;
                *) jq -r .headRefOid "$AUTO_ROOT/pr.json" ;;
            esac
        else
            cat "$AUTO_ROOT/pr.json"
        fi ;;
    "pr edit")
        while [ "$1" != --body-file ]; do shift; done
        cp "$2" "$AUTO_ROOT/body"
        jq --rawfile body "$2" '.body=$body' "$AUTO_ROOT/pr.json" > "$AUTO_ROOT/next.json"
        mv "$AUTO_ROOT/next.json" "$AUTO_ROOT/pr.json"
        ;;
    "pr checks") exit 0 ;;
    "run list")
        if [ "${*#*--commit}" != "$*" ]; then
            printf '%s\n' '[{"databaseId":2,"createdAt":"2099-01-01T00:00:00Z","headSha":"abc","event":"pull_request"}]'
        elif [ "${*#*--created}" != "$*" ]; then
            printf '%s\n' '[{"databaseId":2,"createdAt":"2099-01-01T00:00:00Z","headSha":"abc","event":"pull_request"}]'
        elif [ "${AUTO_DELAYED_OLD:-0}" = 1 ] && [ -e "$AUTO_ROOT/second-log" ]; then
            printf '%s\n' '[{"databaseId":2}]'
        else
            printf '%s\n' '[{"databaseId":1,"createdAt":"2020-01-01T00:00:00Z","headSha":"abc","event":"pull_request"}]'
        fi ;;
    "run watch")
        printf '%s\n' "$3" >> "$AUTO_ROOT/watched"
        [ "${AUTO_FINAL_RED:-0}" != 1 ] ;;
    *) exit 1 ;;
esac
SH
}

_pl_auto_git() {
    local root="$1"
    if [[ "${AUTO_REAL_GIT:-0}" != 1 ]]; then
    cat > "$root/bin/git" <<'SH'
#!/bin/sh
set -eu
case "$1" in
    fetch) exit 0 ;;
    log)
        if [ -e "$AUTO_ROOT/first-log" ]; then touch "$AUTO_ROOT/second-log"; fi
        touch "$AUTO_ROOT/first-log"
        cat "$AUTO_ROOT/commits" ;;
    *) exit 1 ;;
esac
SH
    chmod +x "$root/bin/git"
    fi
}

_pl_auto_job() {
    local root="$1"
    cat > "$root/bin/just" <<'SH'
#!/bin/sh
set -eu
[ "$1" = dev ] && [ "$2" = job ] || exit 1
case "$3" in
    start)
        printf '%s\n' "$4" >> "$AUTO_ROOT/jobs"
        shift 5
        rc=0
        "$@" > "$AUTO_ROOT/job-output" 2>/dev/null || rc=$?
        printf '%s\n' "$rc" > "$AUTO_ROOT/job-rc" ;;
    wait)
        cat "$AUTO_ROOT/job-output"
        exit "$(cat "$AUTO_ROOT/job-rc")" ;;
    *) exit 1 ;;
esac
SH
}

_pl_auto_body() {
    local root="$BATS_TEST_TMPDIR/auto" mode="${1:-full}"
    mkdir -p "$root/bin" "$root/src" "$root/.worktree/n"
    _pl_auto_gh "$root"
    _pl_auto_git "$root"
    _pl_auto_job "$root"
    # Fail immediately when a scenario deliberately exposes no fresh run.
    if [[ "${AUTO_DELAYED_OLD:-0}" == 1 ]]; then
        printf '#!/bin/sh\nexit 1\n' > "$root/bin/sleep"
        chmod +x "$root/bin/sleep"
    fi
    # A local clock ahead of GitHub must not hide the fresh final-body run.
    if [[ "${AUTO_CLOCK_SKEW:-0}" == 1 ]]; then
        printf '#!/bin/sh\nprintf "%%s\\n" 2100-01-01T00:00:00Z\n' > "$root/bin/date"
        chmod +x "$root/bin/date"
    fi
    chmod +x "$root/bin/gh" "$root/bin/just"
    AUTO_ROOT="$root" PATH="$root/bin:$PATH" run _pl_run \
        "$(jq -cn --arg dir "$root/src" --arg mode "$mode" '{repoDir:$dir,mode:$mode}')" \
        '{"defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' \
        '{"evidence":"[{\"source\":\"body\",\"body\":\"## RED exemption\\nReason: fixture\"}]"}' exec-auto-body
    assert_success
}

@test "pr-loop regenerates the machine head and full commit list after a push (#681)" {
    local root="$BATS_TEST_TMPDIR/auto" head base subject
    mkdir -p "$root/.worktree/n"
    git init -q --bare "$root/remote.git"
    git init -q "$root/.worktree/n"
    git -C "$root/.worktree/n" config user.name Fixture
    git -C "$root/.worktree/n" config user.email '1+fixture@users.noreply.github.com'
    git -C "$root/.worktree/n" remote add origin "$root/remote.git"
    printf 'base\n' > "$root/.worktree/n/file"
    git -C "$root/.worktree/n" add file
    git -C "$root/.worktree/n" commit -qm base
    base="$(git -C "$root/.worktree/n" rev-parse HEAD)"
    for subject in first second; do
        printf '%s\n' "$subject" >> "$root/.worktree/n/file"
        git -C "$root/.worktree/n" commit -qam "$subject commit"
        git -C "$root/.worktree/n" push -q origin HEAD:refs/heads/b
        head="$(git -C "$root/.worktree/n" rev-parse HEAD)"
        if [[ "$subject" == first ]]; then
            jq -n --arg head "$head" --arg base "$base" '{body:
                "[codex]\r\nHuman  \r\n<!-- pr-loop:auto:start -->\nstale\n<!-- pr-loop:auto:end -->\r\nTail  \n",
                headRefOid:$head,baseRefOid:$base}' > "$root/pr.json"
        else
            jq --arg head "$head" '.headRefOid=$head' "$root/pr.json" > "$root/next.json"
            mv "$root/next.json" "$root/pr.json"
        fi
        AUTO_REAL_GIT=1 _pl_auto_body
        run cat "$root/body"
        assert_success
        assert_output --partial "head: $head"
        assert_output --partial 'first commit'
        assert_output --partial "- ${head:0:7} $subject commit"
        assert_output --partial 'CI: green'
        run jq -e '.body | startswith("[codex]\r\nHuman  \r\n<!-- pr-loop:auto:start -->") and
            endswith("<!-- pr-loop:auto:end -->\r\nTail  \n")' "$root/pr.json"
        assert_success
    done
}

@test "milestone-handover ignores superseded cancelled checks in Sync and Head (#690)" {
    local replies
    replies="$(_handover_replies | jq '
        ."head:".checks |= map(. + {completedAt:"2026-10-30T02:00:00Z"}) |
        ."head:".checks += (."head:".checks | map(. + {conclusion:"CANCELLED",completedAt:"2026-10-30T01:00:00Z"})) |
        ."sync:".checks=."head:".checks')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
    run jq -e '.result.status == "prepared"' <<<"${output}"
    assert_success
}

@test "milestone-handover ignores superseded cancelled checks when Evidence re-queries (#690)" {
    local replies
    replies="$(_handover_replies | jq '
        ."evidence:".checks |= map(. + {completedAt:"2026-10-30T02:00:00Z"}) |
        ."evidence:".checks += (."evidence:".checks |
            map(. + {conclusion:"CANCELLED",completedAt:"2026-10-30T01:00:00Z"}))')"
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
    run jq -e '.result.status == "prepared"' <<<"${output}"
    assert_success
}

@test "milestone-handover blocks a failing latest check in every check stage (#690)" {
    local stage replies
    for stage in sync head evidence; do
        replies="$(_handover_replies | jq --arg stage "${stage}:" '
            .[$stage].checks = ."head:".checks |
            .[$stage].checks |= map(. + {completedAt:"2026-10-30T01:00:00Z"}) |
            .[$stage].checks += [{name:"ci-passed",status:"COMPLETED",conclusion:"FAILURE",
                completedAt:"2026-10-30T02:00:00Z",url:"https://example.test/latest"}]')"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e --arg stage "${stage}" '.result.status == ($stage + (if $stage == "evidence" then "-failed" else "-blocked" end))' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover waits for a latest in-progress run instead of accepting older success (#690)" {
    local stage replies
    for stage in sync head evidence; do
        replies="$(_handover_replies | jq --arg stage "${stage}:" '
            .[$stage].checks = ."head:".checks |
            .[$stage].checks |= map(. + {completedAt:"2026-10-30T01:00:00Z"}) |
            .[$stage].checks += [{name:"ci-passed",status:"IN_PROGRESS",conclusion:null,
                completedAt:null,runCreatedAt:"2026-10-30T02:00:00Z",url:"https://example.test/running"}]')"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e --arg role "${stage}:" '
            .result.status != "prepared" and
            (.calls[] | select(.role == $role) | .prompt |
                contains("A latest IN_PROGRESS or QUEUED entry means wait, never green") and
                contains("total elapsed wall-clock cap of 7200 seconds"))' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover waits for newer running workflow even when older run completes later (#690)" {
    local stage replies
    for stage in sync head evidence; do
        replies="$(_handover_replies | jq --arg stage "${stage}:" '
            .[$stage].checks = ."head:".checks |
            .[$stage].checks |= map(. + {runCreatedAt:"2026-10-30T01:00:00Z",completedAt:"2026-10-30T03:00:00Z"}) |
            .[$stage].checks += [{name:"ci-passed",status:"IN_PROGRESS",conclusion:null,
                completedAt:null,runCreatedAt:"2026-10-30T02:00:00Z",url:"https://example.test/newer"}]')"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e '.result.status != "prepared"' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover fails closed for mixed check timestamp kinds in every stage (#690)" {
    local stage replies
    for stage in sync head evidence; do
        replies="$(_handover_replies | jq --arg stage "${stage}:" '
            .[$stage].checks = ."head:".checks |
            .[$stage].checks |= map(. + {completedAt:"2026-10-30T03:00:00Z"}) |
            .[$stage].checks += [{name:"ci-passed",status:"IN_PROGRESS",conclusion:null,
                completedAt:null,runCreatedAt:"2026-10-30T02:00:00Z",url:"https://example.test/newer"}]')"
        _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "${replies}"
        run jq -e --arg stage "${stage}" '
            .result.status == ($stage + (if $stage == "evidence" then "-failed" else "-blocked" end)) and
            (.result.report.checks | map(select(.name == "ci-passed")) | length == 2)' <<<"${output}"
        assert_success
    done
}

# The shared PR text rule names the update command and keeps the machine section.
_pl_pr_text_rule() {
    jq -e --arg role "$1" '[.calls[] | select(.role | startswith($role)) | .prompt] | length > 0 and all(
        (contains("Do not edit the existing PR description") | not) and
        contains("update the affected human-written sections") and contains("gh pr edit") and
        contains("--body-file") and contains("<!-- pr-loop:auto:start -->") and
        contains("<!-- pr-loop:auto:end -->"))' <<<"$2"
}

@test "pr-loop publish lets a reused PR update stale human-written sections (#755)" {
    run _pl_run
    assert_success
    run _pl_pr_text_rule "publish:" "${output}"
    assert_success
}

@test "pr-loop Claude fix round updates stale human-written PR sections (#755)" {
    run _pl_blocked_run claude
    assert_success
    run _pl_pr_text_rule "fix:" "${output}"
    assert_success
}

@test "pr-loop codex fix brief leaves stale PR sections to the workflow's diff comparison (#755, #804)" {
    run _pl_blocked_run codex
    assert_success
    local json="${output}"
    run jq -e '.calls[] | select(.role == "fix:#7:r1") | .prompt | split("brief:\n")[1] |
        (contains("Do not edit the existing PR description") | not) and
        (contains("name every human-written PR description section") | not) and
        contains("compares the PR description with the pushed diff, updates stale human-written sections")' <<<"${json}"
    assert_success
    # The stage that does update stale sections is the one after publication.
    run jq -e '.calls[] | select(.role == "adoption:#7:r1") | .prompt |
        contains("Compare the PR description with that diff first")' <<<"${json}"
    assert_success
}

@test "pr-loop adoption stage updates stale PR sections and lists them in the comment (#755)" {
    run _pl_blocked_run codex
    assert_success
    local json="${output}"
    run _pl_pr_text_rule "adoption:" "${json}"
    assert_success
    run jq -e '.calls[] | select(.role == "adoption:#7:r1") | .prompt |
        contains("PR 說明更新:") and contains("[claude] 採納第 1 輪:")' <<<"${json}"
    assert_success
}

# Custom gates make every rendered gate list recognisable in prompts.
PL_755_GATES='["just test lint","just test unit test/unit/x_spec.bats"]'

# No prompt asks for the gate list as one foreground call.
_pl_no_foreground_gates() {
    jq -e '.error == null and ([.calls[].prompt |
        test("x_spec\\.bats\\)? blocking in the foreground|Gates run BLOCKING in the foreground")] | any | not)' <<<"$1"
}

# A Claude fix round whose commit is still local when the Fix check runs.
_pl_755_fix_run() {
    local replies
    replies='{"implement:":{"status":"ready","reason":""},
        "stage-check:Implement":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},
        "stage-check:Fix":[{"evidence":"{\"ahead\":true,\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},
            {"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"}],
        "push-check:":{"status":"pushed"},"locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},
        "review:":{"verdict":"blocked","defects":["broken"],"limitations":[],"answer":"x","suggestions":[]}}'
    local extra="${1:-}"
    [[ -n "${extra}" ]] || extra='{}'
    replies="$(jq -c --argjson extra "${extra}" '. + $extra' <<<"${replies}")"
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --argjson gates "${PL_755_GATES}" '{runTag:"test-run",repo:"o/r",repoDir:"/work",issue:283,branch:"b",name:"n",task:"t",implementer:"claude",maxRounds:1,gates:$gates}')" \
        "${replies}"
}

@test "pr-loop guardrails point long gates at the job interface (#755)" {
    local extra
    for extra in '{}' '{"implementer":"claude"}' '{"mode":"light","codex":"off"}'; do
        run _pl_run "${extra}"
        assert_success
        run jq -e '[.calls[] | select(.role | startswith("implement:")) | .prompt] | length > 0 and all(
            (contains("Gates run BLOCKING in the foreground") | not) and contains("just dev job start") and
            contains("just dev job wait"))' <<<"${output}"
        assert_success
    done
}

@test "pr-loop Claude fix round runs its gates through jobs (#755)" {
    run _pl_755_fix_run
    assert_success
    local json="${output}"
    run _pl_no_foreground_gates "${json}"
    assert_success
    run jq -e '.calls[] | select(.role == "fix:#7:r1") | .prompt |
        contains("just dev job start") and contains("just dev job wait") and contains("--max-seconds 540") and
        contains("-- just test unit test/unit/x_spec.bats`")' <<<"${json}"
    assert_success
}

@test "pr-loop push-check pushes only after a separate gate job stage (#755)" {
    run _pl_755_fix_run
    assert_success
    local json="${output}"
    run jq -e '([.calls[].role] | index("gates:Fix-push") < index("push-check:Fix:#7")) and
        (.calls[] | select(.role == "push-check:Fix:#7") | .prompt |
            ([match("`(cd [^`]*git push origin[^`]*)`").captures[0].string] | length == 1 and
             all(contains("just test") | not)))' <<<"${json}"
    assert_success
    run _pl_755_fix_run '{"gates:":{"state":"red","detail":"not ok 1 lint"}}'
    assert_success
    run jq -e '.result.codexVerdict != "mergeable" and (.result.blockingLeft | length > 0) and
        ([.calls[].role | startswith("push-check:")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop light review and publish leave gates to a job stage (#755)" {
    run _pl_run "$(jq -cn --argjson gates "${PL_755_GATES}" '{mode:"light",codex:"off",gates:$gates}')"
    assert_success
    local json="${output}"
    run _pl_no_foreground_gates "${json}"
    assert_success
    run jq -e '[.calls[].role] | index("review:#283:light") < index("gates:Light") and
        index("gates:Light") < index("publish:#283")' <<<"${json}"
    assert_success
}

@test "pr-loop light gate failure stops before publishing (#755)" {
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":283,"branch":"b","name":"n","task":"t","mode":"light"}' \
        '{"implement:":{"status":"ready","reason":""},"review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"},"gates:":{"state":"red","detail":"not ok 1 lint"}}'
    assert_success
    run jq -e '.result.ciState == "none" and (.result.blockingLeft | index("not ok 1 lint") != null) and
        ([.calls[].role | test("^(publish|ci):")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop resume publish runs gates in a job stage before pushing (#755)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    git -C "${BATS_TEST_TMPDIR}/.worktree/n" commit -qm 'feat: pending' -m 'Refs: #386' --allow-empty
    run _pl_resume_run "$(jq -cn --argjson gates "${PL_755_GATES}" '{gates:$gates}')"
    assert_success
    local json="${output}"
    run _pl_no_foreground_gates "${json}"
    assert_success
    run jq -e '.result.pr == 7 and ([.calls[].role] | index("gates:Resume-publish") < index("publish:#386:resume"))' <<<"${json}"
    assert_success
}

@test "pr-loop resume publish stops on a red gate job without publishing (#755)" {
    _pl_resume_setup
    _pl_resume_codex_complete
    git -C "${BATS_TEST_TMPDIR}/.worktree/n" commit -qm 'feat: pending' -m 'Refs: #386' --allow-empty
    local root="${BATS_TEST_TMPDIR}"
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --arg d "${root}/src" '{runTag:"test-run",repo:"o/r",repoDir:$d,issue:386,branch:"b",name:"n",task:"t"}')" \
        '{"prepare:":{"state":"<stdout>"},"gates:":{"state":"red","detail":"not ok 3 changed spec"},"publish:":{"pr":7,"sha":"abc"}}' exec-resume
    assert_success
    run jq -e '.error == null and .result.pr == 0 and
        (.result.blockingLeft | map(contains("not ok 3 changed spec")) | any) and
        ([.calls[].role | test("^(publish|ci):")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop CI local test rules with custom gates use the job interface (#755)" {
    run _pl_run "$(jq -cn --argjson gates "${PL_755_GATES}" '{gates:$gates}')"
    assert_success
    run _pl_no_foreground_gates "${output}"
    assert_success
}

# Evidence the codex-comment stage returns: the PR head and, when found, one clean round comment.
_pl_755_comment() { jq -cn --arg head "$1" --argjson found "$2" '{evidence: ({head:$head, verdicts:(if $found then [{sections:1, clean:true}] else [] end)} | tojson)}'; }

# Full run with one review reply and a codex-comment reply.
_pl_755_review_run() {
    local replies
    replies='{"implement:":{"status":"ready","reason":""},
        "stage-check:":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},
        "locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},
        "review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"},
        "comment-snapshot:":{"evidence":"[]"}}'
    replies="$(jq -c --argjson comment "$2" '. + {"codex-comment:": $comment}' <<<"${replies}")"
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --argjson extra "$1" '{runTag:"test-run",repo:"o/r",repoDir:"/work",issue:283,branch:"b",name:"n",task:"t"} + $extra')" \
        "${replies}"
}

@test "pr-loop reports a Claude review as reviewer claude, never as codex mergeable (#755)" {
    run _pl_755_review_run '{}' "$(_pl_755_comment abc true)"
    assert_success
    run jq -e '.error == null and .result.reviewer == "claude" and .result.reviewVerdict == "mergeable" and
        .result.codexVerdict == "not-run" and .result.reviews == 1 and .result.rounds == 0 and
        .result.blockingLeft == [] and ([.calls[].role | startswith("codex-comment:")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop codex mergeable requires the round comment at the current head (#755)" {
    run _pl_755_review_run '{"implementer":"claude"}' "$(_pl_755_comment abc true)"
    assert_success
    local json="${output}"
    run jq -e '.error == null and .result.reviewer == "codex" and .result.reviewVerdict == "mergeable" and
        .result.codexVerdict == "mergeable" and .result.reviews == 1 and .result.blockingLeft == [] and
        (.calls[] | select(.role == "review:#7:r1") | .prompt | contains("[codex] 第 1 輪複驗 head abc")) and
        (.calls[] | select(.role == "codex-comment:#7:r1") | .prompt |
            contains("gh pr view 7 --repo o/r --json headRefOid,comments"))' <<<"${json}"
    assert_success
}

@test "pr-loop codex verdict is not mergeable without a confirmed round comment (#755)" {
    local comment
    for comment in null "$(_pl_755_comment abc false)" "$(_pl_755_comment other true)" '{"evidence":"not json"}'; do
        run _pl_755_review_run '{"implementer":"claude"}' "${comment}"
        assert_success
        run jq -e '.error == null and .result.reviewer == "codex" and .result.reviewVerdict == "mergeable" and
            .result.codexVerdict != "mergeable" and (.result.blockingLeft | length > 0)' <<<"${output}"
        assert_success
    done
}

# Fake gh for the codex comment filters: the snapshot (--json comments) reads
# PL_COMMENTS_BEFORE, the confirmation (--json headRefOid,comments) reads
# PL_COMMENTS_AFTER; PL_SNAPSHOT_FAIL=1 fails the snapshot.
_pl_797_gh() {
    mkdir -p "${BATS_TEST_TMPDIR}/bin"
    cat > "${BATS_TEST_TMPDIR}/bin/gh" <<'SH'
#!/bin/sh
src="$PL_COMMENTS_BEFORE"
case " $* " in *" headRefOid,comments "*) src="$PL_COMMENTS_AFTER" ;; *) [ -z "$PL_SNAPSHOT_FAIL" ] || exit 1 ;; esac
while [ "$#" -gt 0 ]; do
    if [ "$1" = --jq ]; then
        jq "$2" "$src"
        exit "$?"
    fi
    shift
done
exit 1
SH
    chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
}

# Run a codex-reviewed pr-loop whose review reports no defects; $1 = comments
# before the review, $2 = comments after it (JSON arrays of {id, body}).
_pl_797_run() {
    local root="${BATS_TEST_TMPDIR}" replies
    jq -n --argjson c "$1" '{headRefOid:"abc", comments:$c}' > "${root}/before.json"
    jq -n --argjson c "$2" '{headRefOid:"abc", comments:$c}' > "${root}/after.json"
    _pl_797_gh
    replies='{"implement:":{"status":"ready","reason":""},
        "stage-check:":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},
        "locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},
        "review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"},
        "comment-snapshot:":{"evidence":"<stdout>"},"codex-comment:":{"evidence":"<stdout>"}}'
    PL_COMMENTS_BEFORE="${root}/before.json" PL_COMMENTS_AFTER="${root}/after.json" PATH="${root}/bin:${PATH}" \
        node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":283,"branch":"b","name":"n","task":"t","implementer":"claude"}' \
        "${replies}" exec-codex-comment
}

@test "#797: codex mergeable needs a round comment posted after this review began with an empty defect section" {
    local clean=$'[codex] 第 1 輪複驗 head abc\r\n\n## 缺陷\n\n無\n\n## 已知限制\n\n- slow runner'
    run _pl_797_run '[{"id":"C1","body":"note"}]' "$(jq -cn --arg b "${clean}" '[{id:"C1",body:"note"},{id:"C2",body:$b}]')"
    assert_success
    run jq -e '.error == null and .result.codexVerdict == "mergeable" and .result.blockingLeft == [] and
        ([.calls[].role] | index("comment-snapshot:#7:r1") as $s | $s != null and $s < index("review:#7:r1"))' <<<"${output}"
    assert_success
}

@test "#797: a stale, prefix-only, defect-listing or sectionless round comment never yields codex mergeable" {
    local stale=$'[codex] 第 1 輪複驗 head abc\n\n## 缺陷\n\n- broken' before after
    local listed=$'[codex] 第 1 輪複驗 head abc\n\n## 缺陷\n\n1. broken\n\n## 改善建議\n\n無'
    local prefix=$'[codex] 第 1 輪複驗 head abcdef\n\n## 缺陷\n\n無'
    local bare=$'[codex] 第 1 輪複驗 head abc\n\n全部通過'
    local cases=(
        "$(jq -cn --arg b "${stale}" '[{id:"C1",body:$b}]')|$(jq -cn --arg b "${stale}" '[{id:"C1",body:$b}]')"
        "[]|$(jq -cn --arg b "${listed}" '[{id:"C2",body:$b}]')"
        "[]|$(jq -cn --arg b "${prefix}" '[{id:"C2",body:$b}]')"
        "[]|$(jq -cn --arg b "${bare}" '[{id:"C2",body:$b}]')"
    )
    local c
    for c in "${cases[@]}"; do
        before="${c%%|*}" after="${c#*|}"
        run _pl_797_run "${before}" "${after}"
        assert_success
        run jq -e '.error == null and .result.reviewVerdict == "mergeable" and
            .result.codexVerdict == "blocked" and (.result.blockingLeft | length > 0)' <<<"${output}"
        assert_success
    done
}

@test "#807: a defect section holding anything but 無 never yields codex mergeable" {
    local paragraph=$'[codex] 第 1 輪複驗 head abc\n\n## 缺陷\n\n`lib/x.sh:12` 在空輸入時回 0，屬 fail-open。\n\n## 已知限制\n\n無'
    local trailing=$'[codex] 第 1 輪複驗 head abc\n\n## 缺陷\n\n無\n另外 `lib/y.sh` 少了錯誤處理。'
    local body
    for body in "${paragraph}" "${trailing}"; do
        run _pl_797_run '[]' "$(jq -cn --arg b "${body}" '[{id:"C2",body:$b}]')"
        assert_success
        run jq -e '.error == null and .result.reviewVerdict == "mergeable" and
            .result.codexVerdict == "blocked" and (.result.blockingLeft | length > 0)' <<<"${output}"
        assert_success
    done
}

@test "#807: the workflow's own [claude] lines after a last 無 defect section still yield codex mergeable" {
    local last=$'[codex] 第 1 輪複驗 head abc\n\n## 已知限制\n\n- slow runner\n\n## 缺陷\n\n  無  \r\n\n[claude] double-check: full context; every item cites a diff location\n可重現:`gh pr diff 7 --repo o/r | codex exec`'
    run _pl_797_run '[]' "$(jq -cn --arg b "${last}" '[{id:"C2",body:$b}]')"
    assert_success
    run jq -e '.error == null and .result.codexVerdict == "mergeable" and .result.blockingLeft == []' <<<"${output}"
    assert_success
}

@test "#797: an unreadable comment snapshot blocks before the codex review" {
    local clean=$'[codex] 第 1 輪複驗 head abc\n\n## 缺陷\n\n無'
    PL_SNAPSHOT_FAIL=1 run _pl_797_run '[]' "$(jq -cn --arg b "${clean}" '[{id:"C2",body:$b}]')"
    assert_success
    run jq -e '.error == null and .result.codexVerdict == "blocked" and (.result.blockingLeft | length > 0) and
        ([.calls[].role | startswith("review:")] | any | not)' <<<"${output}"
    assert_success
}

@test "pr-loop counts reviews separately from fix rounds (#755)" {
    local replies
    replies='{"implement:":{"status":"ready","reason":""},
        "stage-check:Implement":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},
        "stage-check:Fix":{"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"},
        "locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},
        "review:":[{"verdict":"blocked","defects":["broken"],"limitations":[],"suggestions":[],"answer":"x"},
            {"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}]}'
    run node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        '{"runTag":"test-run","repo":"o/r","repoDir":"/work","issue":283,"branch":"b","name":"n","task":"t"}' "${replies}"
    assert_success
    run jq -e '.error == null and .result.reviews == 2 and .result.rounds == 1 and
        .result.reviewer == "claude" and .result.codexVerdict == "not-run"' <<<"${output}"
    assert_success
}

# Full run where the Claude review finds a defect; $1 = extra args, $2 = extra replies.
_pl_769_defect_run() {
    local replies
    replies='{"implement:":{"status":"ready","reason":""},
        "stage-check:Implement":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},
        "stage-check:Fix":{"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"},
        "locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},
        "review:":{"verdict":"blocked","defects":["broken"],"limitations":[],"suggestions":[],"answer":"x"}}'
    replies="$(jq -c --argjson extra "$2" '. + $extra' <<<"${replies}")"
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --argjson extra "$1" '{runTag:"test-run",repo:"o/r",repoDir:"/work",issue:283,branch:"b",name:"n",task:"t"} + $extra')" \
        "${replies}"
}

@test "pr-loop reports not-run when a Claude review ends the loop with defects left (#769)" {
    run _pl_769_defect_run '{"maxRounds":0}' '{}'
    assert_success
    run jq -e '.error == null and .result.reviewer == "claude" and .result.reviewVerdict == "blocked" and
        .result.codexVerdict == "not-run" and .result.blockingLeft == ["broken"]' <<<"${output}"
    assert_success
}

@test "pr-loop reports blocked on a flow abort after a Claude review (#769)" {
    local extra
    for extra in \
        '{"stage-check:Fix":{"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"boom\"}"}}' \
        '{"ci:":[{"state":"green","sha":"abc","detail":""},{"state":"red","sha":"def","detail":"red after fix"}]}'; do
        run _pl_769_defect_run '{"maxRounds":1}' "${extra}"
        assert_success
        run jq -e '.error == null and .result.reviewer == "claude" and .result.reviews == 1 and
            .result.codexVerdict == "blocked" and (.result.blockingLeft | length > 0)' <<<"${output}"
        assert_success
    done
}

# Run pr-loop with canned replies; $1 = extra args, $2 = reply overrides.
_pl_804_run() {
    local replies='{"implement:":{"status":"ready","reason":""},
        "stage-check:":{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"},
        "locate:":{"pr":7,"sha":"abc"},"ci:":{"state":"green","sha":"abc","detail":""},
        "review:":{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}}'
    replies="$(jq -c --argjson o "$2" '. + $o' <<<"${replies}")"
    node "${REPO_ROOT}/test/unit/fixture/workflow_run.mjs" "${PR_LOOP}" \
        "$(jq -cn --argjson extra "$1" '{runTag:"test-run",repo:"o/r",repoDir:"/work",issue:283,branch:"b",name:"n",task:"t"} + $extra')" \
        "${replies}"
}

# Each condition the pr-loop header and doc/workflow.md name for a codexVerdict,
# run through the workflow instead of matching their wording (#804).
@test "#804: every documented codexVerdict condition yields that verdict" {
    local defect='{"verdict":"blocked","defects":["broken"],"limitations":[],"suggestions":[],"answer":"x"}'
    local head_fail='{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"boom\"}"}'
    local -a cases=(
        'round-1 RED record missing, Claude review|{}|{"red-record:":{"evidence":"[]"}}|.codexVerdict == "blocked" and .reviewer == "none" and .reviews == 0'
        'round-1 RED record missing, codex review|{"implementer":"claude"}|{"red-record:":{"evidence":"[]"}}|.codexVerdict == "blocked" and .reviewer == "none" and .reviews == 0'
        'comment snapshot unreadable|{"implementer":"claude"}|{"comment-snapshot:":null}|.codexVerdict == "blocked" and .reviewer == "none" and .reviews == 0'
        "codex defects left after maxRounds|{\"implementer\":\"claude\",\"maxRounds\":0}|{\"review:\":${defect}}|.codexVerdict == \"blocked\" and .reviewer == \"codex\" and .reviewVerdict == \"blocked\" and .blockingLeft == [\"broken\"]"
        'codex malformed findings|{"implementer":"claude"}|{"review:":{"verdict":"mergeable"}}|.codexVerdict == "no-output" and .reviewer == "codex" and .reviewVerdict == "no-output" and .blockingLeft == ["review returned missing or malformed findings"]'
        "Claude defects left after maxRounds|{\"maxRounds\":0}|{\"review:\":${defect}}|.codexVerdict == \"not-run\" and .reviewer == \"claude\" and .reviewVerdict == \"blocked\" and .blockingLeft == [\"broken\"]"
        'red CI before review|{}|{"ci:":{"state":"red","sha":"abc","detail":"red"}}|.codexVerdict == "skipped" and .sha == "abc" and .ciState == "red" and .reviewer == "none"'
        'no PR after implementation|{}|{"locate:":null}|.codexVerdict == "none" and .pr == 0'
        'codex off|{"implementer":"claude","codex":"off"}|{}|.codexVerdict == "off" and .reviewer == "none"'
        'preparation failure|{"mode":"light"}|{"prepare:":{"state":"missing-job"}}|.codexVerdict == "blocked"'
        'fresh light red CI|{"mode":"light"}|{"ci:":{"state":"red","sha":"abc","detail":"red"}}|.codexVerdict == "skipped" and .sha == "abc" and .ciState == "red"'
        'fresh light end|{"mode":"light"}|{}|.codexVerdict == "skipped" and .sha == "abc" and .ciState == "green" and .reviewer == "claude"'
        'light resume failed review|{"mode":"light","pr":7}|{"prepare:":{"state":"resume"},"review:":{"verdict":"mergeable"}}|.codexVerdict == "skipped" and .reviewVerdict == "no-output"'
        "light resume PR head check failure|{\"mode\":\"light\",\"pr\":7}|{\"prepare:\":{\"state\":\"resume\"},\"stage-check:\":${head_fail}}|.codexVerdict == \"blocked\" and .reviewer == \"claude\""
        'light resume gate failure|{"mode":"light"}|{"prepare:":{"state":"resume"},"gates:":{"state":"red","detail":"red"}}|.codexVerdict == "blocked" and .pr == 0'
        'light resume without a PR|{"mode":"light"}|{"prepare:":{"state":"resume"}}|.codexVerdict == "none" and .pr == 0'
        'light resume end|{"mode":"light","pr":7}|{"prepare:":{"state":"resume"}}|.codexVerdict == "skipped" and .sha == "abc" and .ciState == "green"'
    )
    local c name args over expr
    for c in "${cases[@]}"; do
        IFS='|' read -r name args over expr <<<"${c}"
        run _pl_804_run "${args}" "${over}"
        assert_success
        run jq -e ".error == null and (.result | ${expr})" <<<"${output}"
        if [[ "${status}" -ne 0 ]]; then
            printf 'case failed: %s\n' "${name}" >&2
        fi
        assert_success
    done
}

@test "pr-loop appends a missing machine section without changing existing bytes (#681)" {
    local root="$BATS_TEST_TMPDIR/auto"
    mkdir -p "$root"
    jq -n '{body:"[codex]\r\nHuman text  \nwithout trailing newline",
        headRefOid:"aaaaaaa",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    _pl_auto_body
    run jq -e '.body | startswith("[codex]\r\nHuman text  \nwithout trailing newline\n\n<!-- pr-loop:auto:start -->") and
        endswith("CI: green\n<!-- pr-loop:auto:end -->")' "$root/pr.json"
    assert_success
}

@test "pr-loop records failure when CI on the final body fails (#681)" {
    local root="$BATS_TEST_TMPDIR/auto"
    mkdir -p "$root"
    jq -n '{body:"[codex]\n<!-- pr-loop:auto:start -->\nold\n<!-- pr-loop:auto:end -->",
        headRefOid:"aaaaaaa",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    AUTO_FINAL_RED=1 _pl_auto_body
    run jq -e '.result.ciState == "red" and
        (.result.blockingLeft | index("final body CI did not go green on the same head") != null)' <<<"$output"
    assert_success
    run jq -e '.body | contains("CI: red")' "$root/pr.json"
    assert_success
}

@test "pr-loop implementers and fixers reserve volatile metadata for the machine section (#681)" {
    local implementer role json
    for implementer in codex claude; do
        for role in implement fix; do
            if [[ "$role" == implement ]]; then
                run _pl_run "{\"implementer\":\"$implementer\"}"
            else
                run _pl_blocked_run "$implementer"
            fi
            assert_success
            json="$output"
            run jq -e --arg role "$role:" '[.calls[] |
                select(.role | startswith($role)) | .prompt |
                contains("Never write commit lists, head SHAs, push status or workflow-will-take-over lines in the human-written PR body") and
                contains("Never create empty metadata-only commits") and
                contains("fix PR text with gh pr edit --body-file instead")] | length > 0 and all' <<<"$json"
            assert_success
        done
    done
}

@test "pr-loop publication prompts leave the commit list to the machine section (#681)" {
    local mode
    for mode in full light; do
        run _pl_run "{\"mode\":\"$mode\"}"
        assert_success
        run jq -e '[.calls[].prompt | select(contains("\"## commit\"") or contains("## commit,") or contains("本 PR 開啟後由 workflow 跑複驗"))] | length == 0' <<<"$output"
        assert_success
    done
}

@test "pr-loop light blocks CI when machine metadata generation fails (#681)" {
    local root="$BATS_TEST_TMPDIR/auto"
    mkdir -p "$root"
    jq -n '{body:"[codex]\n<!-- pr-loop:auto:start -->\nbroken",
        headRefOid:"aaaaaaa",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    _pl_auto_body light
    run jq -e '.result.blockingLeft == ["machine PR body update failed"] and
        ([.calls[] | select(.role | startswith("ci:"))] | length == 0)' <<<"$output"
    assert_success
}

@test "pr-loop full blocks CI when machine metadata generation fails (#681)" {
    local root="$BATS_TEST_TMPDIR/auto"
    mkdir -p "$root"
    jq -n '{body:"[codex]\n<!-- pr-loop:auto:end -->\nbroken",
        headRefOid:"aaaaaaa",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    _pl_auto_body full
    run jq -e '.result.blockingLeft == ["machine PR body update failed"] and
        ([.calls[] | select(.role | startswith("ci:"))] | length == 0)' <<<"$output"
    assert_success
}

@test "pr-loop preserves marker examples in human text and commit subjects (#681)" {
    local root="$BATS_TEST_TMPDIR/auto"
    mkdir -p "$root"
    jq -n '{body:("[codex]\nExamples: `<!-- pr-loop:auto:start -->` and `<!-- pr-loop:auto:end -->`.\n" +
        "<!-- pr-loop:auto:start -->\nold\n<!-- pr-loop:auto:end -->\nHuman tail"),
        headRefOid:"aaaaaaa",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 mention <!-- pr-loop:auto:end -->\n' > "$root/commits"
    _pl_auto_body
    run jq -e '.body == ("[codex]\nExamples: `<!-- pr-loop:auto:start -->` and `<!-- pr-loop:auto:end -->`.\n" +
        "<!-- pr-loop:auto:start -->\nhead: aaaaaaa\n\n## commits\n" +
        "- 1111111 mention <!-- pr-loop:auto:end -->\n\nCI: green\n<!-- pr-loop:auto:end -->\nHuman tail")' "$root/pr.json"
    assert_success
}

@test "pr-loop publishes a fresh machine body through registered Bash hooks (#681)" {
    local root="$BATS_TEST_TMPDIR/auto"
    mkdir -p "$root"
    jq -n '{body:"[codex] Human text",headRefOid:"abc",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    HANDOVER_REAL_HOOKS=1 _pl_auto_body
    run jq -e '.result.ciState == "green" and .result.blockingLeft == []' <<<"$output"
    assert_success
    run jq -e '.body | contains("CI: green")' "$root/pr.json"
    assert_success
}

@test "pr-loop CI stage reruns the fixed body command after every push before waiting (#681)" {
    run _pl_run '{}'
    assert_success
    run jq -e '[.calls[] | select(.role | startswith("ci:")) | .prompt |
        (index("After every push and before every CI wait, run this fixed body command verbatim") as $rule |
         index("pr-loop-body.md") as $body | index("gh pr checks") as $wait |
         $rule != null and $body != null and $wait != null and $body < $wait)] | length > 0 and all' <<<"$output"
    assert_success
}

@test "pr-loop rejects old green checks when the final edit CI fails (#681)" {
    local root="$BATS_TEST_TMPDIR/auto" json
    mkdir -p "$root"
    jq -n '{body:"[codex] Human text",headRefOid:"abc",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    AUTO_REAL_CI=1 AUTO_FINAL_RED=1 _pl_auto_body
    json="$output"
    run cat "$root/watched"
    assert_success
    assert_output '2'
    run jq -e '.result.ciState == "red" and
        (.result.blockingLeft | index("final body CI did not go green on the same head") != null)' <<<"$json"
    assert_success
}

@test "pr-loop verifies the actual remote head before and after final CI (#681)" {
    local root="$BATS_TEST_TMPDIR/auto" change expected
    mkdir -p "$root"
    printf '1111111 first commit\n' > "$root/commits"
    for change in stable before after unreadable; do
        rm -f "$root/body" "$root/watched"
        jq -n '{body:"[codex] Human text",headRefOid:"abc",baseRefOid:"abcdef"}' > "$root/pr.json"
        AUTO_REAL_CI=1 AUTO_HEAD_CHANGE="$change" _pl_auto_body
        expected=red
        [[ "$change" != stable ]] || expected=green
        run jq -e --arg expected "$expected" '.result.ciState == $expected' <<<"$output"
        assert_success
    done
}

# ciState describes CI on the reported head only: a head no CI stage judged is
# never green (#810). Every case pins the (sha, ciState) pair: the judged head
# keeps its verdict, and a head a pushing stage may have moved without a
# successful re-read is reported unknown as "" with none (#815).
@test "#810: ciState reports CI of the returned head, never green for an unchecked head" {
    local ok='{"verdict":"mergeable","defects":[],"limitations":[],"suggestions":[],"answer":"ok"}'
    local defect='{"verdict":"blocked","defects":["broken"],"limitations":[],"suggestions":[],"answer":"x"}'
    local abc='{"evidence":"{\"status\":\"\",\"localHead\":\"abc\",\"remoteHead\":\"abc\",\"prHead\":\"abc\",\"errors\":\"\"}"}'
    local def='{"evidence":"{\"status\":\"\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"}'
    local dirty_def='{"evidence":"{\"status\":\"?? x\",\"localHead\":\"def\",\"remoteHead\":\"def\",\"prHead\":\"def\",\"errors\":\"\"}"}'
    local fix='{"implementer":"claude","maxRounds":1}'
    # runner|name|args|reply overrides|expected result. _pl_769_defect_run reviews with
    # a defect and checks Implement head abc and Fix head def.
    local -a cases=(
        "_pl_769_defect_run|Fix check fails on a pushed head|${fix}|{\"stage-check:Fix\":${dirty_def}}|.sha == \"def\" and .ciState == \"none\""
        "_pl_769_defect_run|Fix check fails on the CI head|${fix}|{\"stage-check:Fix\":${abc}}|.sha == \"abc\" and .ciState == \"green\""
        "_pl_769_defect_run|Fix check without evidence, codex review|${fix}|{\"stage-check:Fix\":{\"evidence\":\"null\"}}|.sha == \"\" and .ciState == \"none\""
        "_pl_769_defect_run|Fix check without evidence, Claude review|{\"maxRounds\":1}|{\"stage-check:Fix\":{\"evidence\":\"null\"}}|.sha == \"\" and .ciState == \"none\""
        "_pl_769_defect_run|adoption comment fails|${fix}|{\"adoption:\":{\"posted\":false}}|.sha == \"def\" and .ciState == \"none\""
        "_pl_769_defect_run|codex Fix gates fail on the CI head|{\"maxRounds\":1}|{\"gates:\":[{\"state\":\"green\",\"detail\":\"ok\"},{\"state\":\"red\",\"detail\":\"red\"}]}|.codexVerdict == \"blocked\" and .sha == \"abc\" and .ciState == \"green\""
        "_pl_769_defect_run|codex Fix publication fails|{\"maxRounds\":1}|{\"publish:Fix\":null}|.codexVerdict == \"blocked\" and .sha == \"\" and .ciState == \"none\" and .blockingLeft == [\"publication failed\"]"
        "_pl_769_defect_run|post-Fix CI returns nothing|${fix}|{\"ci:\":[{\"state\":\"green\",\"sha\":\"abc\",\"detail\":\"\"},null]}|.codexVerdict == \"blocked\" and .sha == \"\" and .ciState == \"none\""
        "_pl_804_run|CI returns nothing before review|{}|{\"ci:\":null}|.codexVerdict == \"skipped\" and .sha == \"\" and .ciState == \"none\""
        "_pl_804_run|light CI returns nothing|{\"mode\":\"light\"}|{\"ci:\":null}|.codexVerdict == \"skipped\" and .sha == \"\" and .ciState == \"none\""
        "_pl_804_run|full resume check without evidence after CI|{\"pr\":7,\"codex\":\"off\",\"implementer\":\"claude\"}|{\"prepare:\":{\"state\":\"resume\"},\"stage-check:\":[${abc},{\"evidence\":\"null\"}]}|.codexVerdict == \"blocked\" and .sha == \"abc\" and .ciState == \"green\""
        "_pl_769_defect_run|post-Fix CI green without a sha|${fix}|{\"review:\":[${defect},${ok}],\"ci:\":[{\"state\":\"green\",\"sha\":\"abc\",\"detail\":\"\"},{\"state\":\"green\",\"sha\":\"\",\"detail\":\"\"}]}|.sha == \"def\" and .ciState == \"green\""
        "_pl_769_defect_run|post-Fix CI red without a sha|${fix}|{\"ci:\":[{\"state\":\"green\",\"sha\":\"abc\",\"detail\":\"\"},{\"state\":\"red\",\"sha\":\"\",\"detail\":\"red\"}]}|.sha == \"def\" and .ciState == \"red\""
        "_pl_804_run|light resume head moved after CI|{\"mode\":\"light\",\"pr\":7}|{\"prepare:\":{\"state\":\"resume\"},\"stage-check:\":[${abc},${def}]}|.sha == \"def\" and .ciState == \"none\""
        "_pl_804_run|full resume head moved after CI|{\"pr\":7,\"codex\":\"off\",\"implementer\":\"claude\"}|{\"prepare:\":{\"state\":\"resume\"},\"stage-check:\":[${abc},${def}]}|.sha == \"def\" and .ciState == \"none\""
        "_pl_804_run|light CI without a sha reports the checked head|{\"mode\":\"light\"}|{\"locate:\":{\"pr\":7,\"sha\":\"old\"},\"ci:\":{\"state\":\"green\",\"sha\":\"\",\"detail\":\"\"}}|.sha == \"abc\" and .ciState == \"green\""
    )
    local c runner name args over expr got failed=0
    for c in "${cases[@]}"; do
        IFS='|' read -r runner name args over expr <<<"${c}"
        run "${runner}" "${args}" "${over}"
        assert_success
        got="${output}"
        run jq -e ".error == null and (.result | ${expr})" <<<"${got}"
        if [[ "${status}" -ne 0 ]]; then
            printf 'case failed: %s: %s\n' "${name}" "$(jq -c '[.error, (.result | {sha, ciState, codexVerdict})]' <<<"${got}")" >&2
            failed=1
        fi
    done
    assert_equal "${failed}" 0
}

@test "pr-loop reports not-run when a Claude review returns malformed findings (#784)" {
    run _pl_769_defect_run '{"maxRounds":1}' '{"review:":{"verdict":"mergeable"}}'
    assert_success
    run jq -e '.error == null and .result.reviewer == "claude" and .result.reviews == 1 and
        .result.reviewVerdict == "no-output" and .result.codexVerdict == "not-run" and
        .result.rounds == 0 and .result.blockingLeft == ["review returned missing or malformed findings"]' <<<"${output}"
    assert_success
}

@test "doc/workflow.md lists a malformed Claude review among the not-run ends (#784)" {
    run grep -F '審查迴圈正常結束時' "${REPO_ROOT}/doc/workflow.md"
    assert_success
    assert_output --partial '審查回傳缺漏或格式錯誤的結果'
    assert_output --partial "\`reviewVerdict\` 是 \`no-output\`"
}

@test "milestone-fanout logs the reviewer and review verdict of each child (#755)" {
    run _fanout_batches '{}'
    assert_success
    run jq -e '.error == null and ([.logs[] | select(contains(" done:"))] |
        all(contains("reviewer=claude review=mergeable reviews=1")))' <<<"${output}"
    assert_success
}

@test "pr-loop default gates run lint and touched specs, never just test changed (#756)" {
    _pl_light_gate_repo
    local root="${BATS_TEST_TMPDIR}/light" extra json
    for extra in '{"base":"acceptance"}' '{"base":"acceptance","mode":"light","codex":"off"}'; do
        run _pl_run "${extra}"
        assert_success
        json="$output"
        run jq -e '[.calls[] | select(.role | startswith("gates:")) | .prompt] | length > 0 and
            all(contains("test changed") | not)' <<<"$json"
        assert_success
        jq -er '[.calls[] | select(.role | startswith("gates:"))][0] | .prompt |
            [match("just dev job start \u0027[^\u0027]*\u0027 -- (.*?)` then"; "gm").captures[0].string] | join(" && ")' \
            <<<"$json" > "${root}/gates.sh"
        rm -f "${root}/calls"
        run bash -c 'cd "$1" && PATH="$1/bin:$PATH" GATE_LOG="$1/calls" bash gates.sh' _ "${root}"
        assert_success
        run sort "${root}/calls"
        assert_output 'test acceptance test/acceptance/nested/touched.bats
test integration test/integration/nested/touched.bats
test lint
test matrix test/matrix/nested/touched.bats
test system test/system/nested/touched.bats
test unit test/unit/nested/touched.bats
test unit test/unit/new spec.bats
test unit test/unit/pending.bats'
    done
}

@test "pr-loop default local test rules match across modes and implementers (#756)" {
    local extra json
    for extra in '{}' '{"implementer":"claude"}' '{"mode":"light","codex":"off"}'; do
        run _pl_run "${extra}" '{"verdict":"blocked","defects":["broken"],"limitations":[],"suggestions":[],"answer":"x"}'
        assert_success
        json="$output"
        run jq -e '([.calls[].prompt | contains("before pushing run just test lint and just test changed") or
                contains("changed unit specs")] | any | not) and
            ([.calls[] | select(.role | test("^(implement|fix):")) | .prompt |
                if contains("WORKTOOL_AGENT_ROLE=pr-loop") then contains("Run only slice specs and just test lint")
                else contains("before pushing run lint and only the touched specs") end] | all) and
            ([.calls[] | select(.role | startswith("ci:")) | .prompt |
                contains("Locally run only just test lint and touched specs")] | all)' <<<"$json"
        assert_success
    done
}

@test "pr-loop preserves existing RED recheck whitespace acceptance (#681)" {
    local evidence
    evidence="$(jq -cn --arg body $'## RED\n```text\n\vjust test unit test/unit/example_spec.bats\nnot ok 1 regression\n```' \
        '{evidence:([{source:"body",body:$body}] | tojson)}')"
    run _pl_run '{}' '{"defects":[],"limitations":[],"suggestions":[],"answer":"ok"}' "$evidence" canned
    assert_success
    run jq -e '.result.blockingLeft == [] and .result.codexVerdict != "blocked"' <<<"$output"
    assert_success
}

@test "pr-loop collects final body CI through bounded jobs and registered hooks (#681)" {
    local root="$BATS_TEST_TMPDIR/auto" json
    mkdir -p "$root"
    jq -n '{body:"[codex] Human text",headRefOid:"abc",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    HANDOVER_REAL_HOOKS=1 AUTO_REAL_CI=1 _pl_auto_body
    json="$output"
    run cat "$root/jobs"
    assert_success
    assert_output --partial 'ci-final-'
    run jq -e '.result.ciState == "green" and .result.blockingLeft == []' <<<"$json"
    assert_success
}

@test "pr-loop excludes CI runs appearing during final body generation (#681)" {
    local root="$BATS_TEST_TMPDIR/auto" json
    mkdir -p "$root"
    jq -n '{body:"[codex] Human text",headRefOid:"abc",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    AUTO_REAL_CI=1 AUTO_DELAYED_OLD=1 _pl_auto_body
    json="$output"
    run jq -e '.result.ciState == "red" and
        (.result.blockingLeft | index("final body CI did not go green on the same head") != null)' <<<"$json"
    assert_success
    [[ ! -e "$root/watched" ]]
}

@test "pr-loop finds the final body CI run despite a local clock ahead of GitHub (#681)" {
    local root="$BATS_TEST_TMPDIR/auto" json
    mkdir -p "$root"
    jq -n '{body:"[codex] Human text",headRefOid:"abc",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    AUTO_REAL_CI=1 AUTO_CLOCK_SKEW=1 _pl_auto_body
    json="$output"
    run jq -e '.result.ciState == "green" and .result.blockingLeft == []' <<<"$json"
    assert_success
    run cat "$root/watched"
    assert_output 2
}

@test "pr-loop ignores marker lines inside fenced code blocks in the human body (#681)" {
    local root="$BATS_TEST_TMPDIR/auto"
    mkdir -p "$root"
    jq -n '{body:("[codex]\n```text\n<!-- pr-loop:auto:start -->\nexample\n<!-- pr-loop:auto:end -->\n```\n" +
        "<!-- pr-loop:auto:start -->\nold\n<!-- pr-loop:auto:end -->\nHuman tail"),
        headRefOid:"aaaaaaa",baseRefOid:"abcdef"}' > "$root/pr.json"
    printf '1111111 first commit\n' > "$root/commits"
    _pl_auto_body
    run jq -e '.body == ("[codex]\n```text\n<!-- pr-loop:auto:start -->\nexample\n<!-- pr-loop:auto:end -->\n```\n" +
        "<!-- pr-loop:auto:start -->\nhead: aaaaaaa\n\n## commits\n- 1111111 first commit\n\nCI: green\n<!-- pr-loop:auto:end -->\nHuman tail")' "$root/pr.json"
    assert_success
}

@test "milestone-handover permits only proven inactive CI route placeholders (#1088)" {
    local sample checks routing replies mutation
    sample="${REPO_ROOT}/test/unit/fixture/handover-routing-1087.json"
    routing="$(cat "${REPO_ROOT}/test/unit/fixture/handover-routing-evidence-1087.json")"
    checks="$(jq -c '[.retained[] | if .name == "evaluate-approval" and .conclusion == "CANCELLED" then .conclusion="SUCCESS" else . end]' "${sample}")"
    replies="$(_handover_replies | jq --argjson checks "${checks}" --argjson routing "${routing}" '
        ."sync:".sha="c274ecd0a999d0b644c748fc77c532c5aed5605a" |
        ."head:".sha=."sync:".sha | ."head:".checks=$checks | ."head:".routing=$routing')"
    _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1087}' "${replies}"
    run jq -e '.result.status == "full-run-not-green"' <<<"${output}"
    assert_success
    for mutation in \
        'map(if .name == "prior-run" then .conclusion="FAILURE" else . end)' \
        'map(select(.name != "prior-run"))' \
        'map(if .name == "ci-passed" then .conclusion="SKIPPED" else . end)' \
        '. + [{name:"unexpected",status:"COMPLETED",conclusion:"SKIPPED"}]'; do
        replies="$(jq --argjson checks "${checks}" ".\"head:\".checks=(\$checks | ${mutation})" <<<"${replies}")"
        _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1087}' "${replies}"
        run jq -e '.result.status == "head-blocked"' <<<"${output}"
        assert_success
    done
    checks="$(jq -c '.retained' "${sample}")"
    replies="$(jq --argjson checks "${checks}" '."head:".checks=$checks' <<<"${replies}")"
    _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1087}' "${replies}"
    run jq -e '.result.status == "head-blocked"' <<<"${output}"
    assert_success
}

@test "milestone-handover code-only routing still requires code legs (#1088)" {
    local routing checks replies mutation
    routing="$(cat "${REPO_ROOT}/test/unit/fixture/handover-routing-evidence-1087.json")"
    checks="$(jq -c '[.jobs[] | select(.run_id == 43257942823) | {name,status:(.status|ascii_upcase),conclusion:(.conclusion|ascii_upcase),runId:(.run_id|tostring),url:.html_url}]' <<<"${routing}")"
    replies="$(_handover_replies | jq --argjson checks "${checks}" --argjson routing "${routing}" '
        ."sync:".sha="c274ecd0a999d0b644c748fc77c532c5aed5605a" |
        ."head:".sha=."sync:".sha | ."head:".checks=$checks | ."head:".routing=$routing')"
    _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1087}' "${replies}"
    run jq -e '.result.status == "full-run-not-green"' <<<"${output}"
    assert_success
    for mutation in 'del(."head:".routing)' \
        '."head:".routing.jobs |= map(select(.name != "test-unit-verdict"))' \
        '."head:".routing.jobs |= map(if .name == "test-unit-verdict" then .conclusion="skipped" else . end)' \
        '."head:".routing.runs |= map(.head_sha="wrong")' \
        '."head:".routing.source_sha="changed"' \
        '."head:".routing.expectedJobs += ["new required leg"]' \
        '."head:".routing.expectedJobs |= .[1:]' \
        '."head:".routing.jobs |= map(select(.name != "route"))' \
        '."head:".routing.runs |= map(.repository="other/repo")' \
        '."head:".routing.runs |= map(.route_line="event pull_request/edited: code path=false")' \
        '."head:".routing.jobs |= map(if .name == "ci-passed" then .html_url="https://example.invalid/job" else . end)' \
        '."head:".checks |= map(if .name == "test-unit-verdict" then .conclusion="SKIPPED" else . end)'; do
        local bad
        bad="$(jq "${mutation}" <<<"${replies}")"
        _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1087}' "${bad}"
        run jq -e '.result.status == "head-blocked"' <<<"${output}"
        assert_success
    done
}

@test "milestone-handover uses the same CI routing proof at every phase (#1088)" {
    local checks routing replies stage bad
    checks="$(jq -c '[.retained[] | if .name == "evaluate-approval" and .conclusion == "CANCELLED" then .conclusion="SUCCESS" else . end]' "${REPO_ROOT}/test/unit/fixture/handover-routing-1087.json")"
    routing="$(cat "${REPO_ROOT}/test/unit/fixture/handover-routing-evidence-1087.json")"
    replies="$(_handover_replies | jq --argjson checks "${checks}" --argjson routing "${routing}" '
        walk(if type=="string" then gsub("(?<!a)a{40}(?!a)";"c274ecd0a999d0b644c748fc77c532c5aed5605a") | gsub("https://github.com/o/r/pull/7#";"https://github.com/ycpss91255/worktool/pull/1087#") else . end) |
        ."sync:".checks=$checks | ."sync:".routing=$routing |
        ."head:".checks=$checks | ."head:".routing=$routing |
        ."evidence:".checks=$checks | ."evidence:".routing=$routing')"
    _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1087}' "${replies}"
    run jq -e '.result.status == "prepared"' <<<"${output}"
    assert_success
    for stage in sync head evidence; do
        bad="$(jq --arg stage "${stage}:" 'del(.[$stage].routing)' <<<"${replies}")"
        _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1087}' "${bad}"
        run jq -e --arg stage "${stage}" '.result.status == ($stage + "-blocked") or ($stage == "evidence" and .result.status != "prepared")' <<<"${output}"
        assert_success
    done
}

_handover_approval_replies() {
    _handover_replies | jq --slurpfile fixture "${REPO_ROOT}/test/unit/fixture/handover-approval-1210.json" '
        $fixture[0] as $f |
        walk(if type=="string" then gsub("(?<!a)a{40}(?!a)";$f.sha) |
            gsub("https://github.com/o/r/pull/7#";"https://github.com/ycpss91255/worktool/pull/1210#") else . end) |
        [$f.routing.jobs[] | {name,status:(.status|ascii_upcase),conclusion:(.conclusion|ascii_upcase),
            runId:.run_id,url:.html_url,runCreatedAt:(if .run_id == $f.routing.runs[0].id
                then "2026-12-03T16:00:00Z" else "2026-12-03T21:00:00Z" end)}] as $checks |
        reduce ["sync:","head:","evidence:"][] as $stage (.;
            .[$stage] += {checks:$checks, routing:$f.routing, labels:$f.labels})'
}

@test "milestone-handover prepares fork PR evidence while the owner approval is pending (#1211)" {
    _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1210}' "$(_handover_approval_replies)"
    jq -e '[.calls[] | select(.role == "artifact-write:Evidence") | .prompt |
        splits("維護者核准待辦。GitHub 的 ci-passed 仍擋住合併。")] | length == 3' <<<"${output}"
    run jq -c '.result | {status, approvalPending}' <<<"${output}"
    assert_output '{"status":"prepared","approvalPending":true}'
}

@test "milestone-handover blocks ci-passed failures outside the approval exception in every phase (#1211)" {
    local replies stage bad mutation expected
    replies="$(_handover_approval_replies)"
    for stage in sync head evidence; do
        expected="${stage}-blocked"
        if [[ "${stage}" == evidence ]]; then expected="evidence-failed"; fi
        for mutation in \
            'del(.labels)' \
            '.routing.jobs |= map(if .name == "ci-passed" then .approval_line="label query failed" else . end)' \
            '.routing.jobs |= map(if .name == "ci-passed" then (.steps[] | select(.name == "Checkout").conclusion)="failure" else . end)' \
            '.routing.jobs |= map(select(.name != "commit-email"))' \
            '.routing.jobs |= map(if .name == "prior-run" and .conclusion == "success" then .conclusion="failure" else . end)' \
            '.routing.runs |= map(.display_title |= sub("#1210"; "#12100"))' \
            '.routing.runs |= map(.pull_requests=[12100])'; do
            bad="$(jq --arg stage "${stage}:" ".[\$stage] |= (${mutation})" <<<"${replies}")"
            _handover_run '{"repo":"ycpss91255/worktool","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":1210}' "${bad}"
            run jq -r '.result.status' <<<"${output}"
            assert_output "${expected}"
        done
    done
}

@test "milestone-handover routing fixture tracks the checked-out prior-run policy (#1211)" {
    local digest
    digest="$(sha256sum "${REPO_ROOT}/lib/ci_prior_run.sh")"
    run jq -r '.routing.source_sha' "${REPO_ROOT}/test/unit/fixture/handover-approval-1210.json"
    assert_output "${digest%% *}"
}

@test "discuss stops leftover test containers before cleanup and forbids per-issue tags" {
    _discuss_run "$(_discuss_replies)"
    run jq -e '.calls[] | select(.role | startswith("codex:")) | .prompt |
        test("docker ps --filter volume=.*docker stop.*just clean docker") and contains("Never create per-issue tags")' <<<"$output"
    assert_success
}

@test "milestone-handover sync prohibits per-issue image tags and requires cleanup" {
    _handover_run '{"repo":"o/r","repoDir":"/tmp/w","base":"m3/5-acceptance","pr":7}' "$(_handover_replies)"
    run jq -e '.calls[] | select(.role == "sync:") | .prompt |
        contains("just clean docker") and contains("Never create per-issue tags")' <<<"$output"
    assert_success
}
