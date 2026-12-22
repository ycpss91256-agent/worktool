export const meta = {
  name: 'pr-loop',
  description: 'Drive one issue through implementation, CI and independent review without merging.',
  whenToUse: 'Every worktool sub-issue. Pass args {repo, repoDir, issue, branch, name, task, runTag, base?, pr?, mode?, implementer?, gates?, codex?, maxRounds?, parent?}.',
  phases: [
    { title: 'Implement', detail: 'agent: worktree off origin/<base>, TDD RED->GREEN, Docker gates, push, open PR' },
    { title: 'Review', detail: 'light: a separate Claude agent reviews only the diff and applies required fixes' },
    { title: 'Publish', detail: 'light: lint and touched specs, push and open PR' },
    { title: 'Locate', detail: 'agent: resolve the PR number and head SHA from the branch (structured)' },
    { title: 'CI', detail: 'agent: gh pr checks --watch, fix and re-push if red (structured green/red)' },
    { title: 'Codex', detail: 'agent: full-context codex exec; posts [codex] + [claude] double-check (structured verdict)' },
    { title: 'Fix', detail: 'agent: address codex blocking items in the same worktree, independent commit, push' },
  ],
}

// pr-loop: one sub-issue -> one PR, driven to "CI green + codex 可合併".
//
// Invoke (from any cwd) with:
//   Workflow({ scriptPath: "<repoDir>/.claude/workflows/pr-loop.js", args: {
//     repo: "ycpss91255/worktool",     // required: owner/name for every gh call
//     repoDir: "/path/to/worktool",     // required: the local checkout the worktrees hang off
//     issue: 150,                      // required: the ONE sub-issue this PR closes
//     branch: "m3/150-bench",          // required: branch off origin/<base>
//     name: "bench",                   // required: worktree name under <repoDir>/../.worktree/
//     runTag: "issue150-attempt1",      // required: unique per new run; reuse on resume
//     task: "...",                     // required: what to build, acceptance criteria, files, tests
//     base: "main",                   // optional: target branch, including acceptance branches
//     gates: ["just test lint", "..."],    // optional replacement gates; default = lint + touched specs (ADR-0014)
//     codex: "on" | "off",             // optional: default "on"; "off" = quota paused
//     maxRounds: 3,                    // optional: number of Fix rounds allowed (0 = review once, never fix)
//     parent: "#5",                    // optional: "Part of" reference in the PR body
//   } })
//
// Result: { issue, pr, sha, ciState, codexVerdict, reviewer, reviewVerdict, reviews, rounds, blockingLeft, limitations, suggestions }.
// ciState (#810, #815) describes CI of the returned sha only: "green" or "red" when the last CI
// stage judged exactly that head; "none" before any CI and for any head no CI stage judged, e.g. a
// Fix pushed before its check or adoption comment failed, or a head that moved after CI on resume.
// sha is "" with "none" when a stage that may push ran and no PR head was read afterwards: a codex
// Fix publication abort, a Fix check without valid evidence, or a CI stage that returned nothing.
// A codex Fix gate abort (repairs only commit locally) and a resume check without valid evidence
// (nothing pushes between CI and that check) return the CI-judged head with that CI's state.
// reviewer names who reviewed last ('claude' | 'codex' | 'none'); reviewVerdict is that review's
// outcome ('mergeable' | 'blocked' | 'no-output', or 'none' before any review); reviews counts them.
// codexVerdict (#769, #793, #804):
//   "mergeable" - a codex review found no defects and its [codex] round comment is confirmed at the PR
//                 head, posted by this review with a "## 缺陷" section of only 無 (#755, #797, #807).
//   "blocked"   - a preparation, implementation, resume-gate or PR head check failure; a missing or
//                 unreadable RED record or comment snapshot, checked before every review including the
//                 first; a Fix, adoption comment or post-Fix CI abort, whoever reviewed; a codex review
//                 with defects left when maxRounds is spent; or an unconfirmed [codex] round comment.
//   "no-output" - a codex review returned missing or malformed findings.
//   "not-run"   - a Claude review ends the loop: it passed, defects are left when maxRounds is spent,
//                 or its findings were missing or malformed (reviewVerdict "no-output").
//   "skipped"   - red CI before any review, a failed light review and the end of light mode; a fresh
//                 light run reports "skipped" at every stop after preparation.
//   "none"      - no PR is found after full implementation or a resume.
//   "off"       - codex is off.
// blockingLeft lists the defects left, or the failure reason when the flow aborts; a failed Fix
// stage check and red post-Fix CI also append that round's defects.
// The workflow never merges: merge order and rebase conflicts stay with the
// main loop (one PR at a time, merge commit, keep agent commits).

const A = args || {}
if (typeof A.runTag !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9_-]*$/.test(A.runTag)) throw new Error('pr-loop: args.runTag must be a non-empty job-safe string (letters, digits, underscore, hyphen)')
for (const k of ['repo', 'repoDir', 'issue', 'branch', 'name', 'task']) {
  if (!A[k]) throw new Error(`pr-loop: args.${k} is required`)
}
if (A.pr !== undefined && (!Number.isInteger(A.pr) || A.pr <= 0)) throw new Error('pr-loop: args.pr must be a positive integer')
const MODE = A.mode === undefined ? 'full' : A.mode
if (MODE !== 'full' && MODE !== 'light') throw new Error(`pr-loop: args.mode must be "full" or "light", got ${JSON.stringify(A.mode)}`)
const codexArg = A.codex === undefined ? 'on' : A.codex
if (codexArg !== 'on' && codexArg !== 'off') throw new Error(`pr-loop: args.codex must be "on" or "off", got ${JSON.stringify(A.codex)}`)
const IMPLEMENTER = MODE === 'light' ? 'claude' : (A.implementer === undefined ? 'codex' : A.implementer)
if (IMPLEMENTER !== 'codex' && IMPLEMENTER !== 'claude') throw new Error(`pr-loop: args.implementer must be "codex" or "claude", got ${JSON.stringify(A.implementer)}`)
if (codexArg === 'off' && IMPLEMENTER === 'codex') throw new Error('pr-loop: args.codex "off" cannot use implementer "codex"; use implementer: "claude"')
const MAX = A.maxRounds === undefined ? 3 : A.maxRounds
if (!Number.isInteger(MAX) || MAX < 0) throw new Error(`pr-loop: args.maxRounds must be a non-negative integer, got ${JSON.stringify(A.maxRounds)}`)
const RUN_ID = `pr-loop #${A.issue}`
log(RUN_ID)
const BASE = A.base === undefined ? 'main' : A.base
const REPO = A.repo
// Pure string normalization of an absolute path (a workflow has no fs/path):
// drop empty and '.' segments and resolve '..'; codex rejects other spellings (#1098).
const normPath = (p) => `/${String(p).split('/').reduce((s, x) => (x === '..' ? s.slice(0, -1) : (x && x !== '.' ? [...s, x] : s)), []).join('/')}`
const REPO_DIR = normPath(A.repoDir)
const WORKTREE_ROOT = normPath(`${REPO_DIR}/../.worktree`)
const CODEX = codexArg === 'on'
const PARENT = A.parent || ''
const DEFAULT_WT = `${WORKTREE_ROOT}/${A.name}`
const LEGACY_ROOT = normPath(`${REPO_DIR}/../worktree`)
const SCRATCH = `${WORKTREE_ROOT}/.scratch/${A.name}`
// POSIX single quoting: how a value reaches a shell command.
const sq = (s) => `'${String(s).replace(/'/g, `'\\''`)}'`
const IMPLEMENT_OUT = `${SCRATCH}/implement.md`

// Probe the branch before choosing fresh implementation or resume.
const preparePrompt = `Run this script blocking in the foreground; return stdout verbatim in state, including the second line when present. Only recreate the named worktree if absent; never alter an existing worktree, implement, push or rewrite history. Check just dev job help in the target worktree before choosing any next stage:
\`cd ${sq(REPO_DIR)} && {
worktree=${sq(DEFAULT_WT)}
report_state() {
  printf '%s' "$1"
  if [ "$worktree" != ${sq(DEFAULT_WT)} ]; then printf '\\n%s' "$worktree"; fi
}
if git show-ref --verify --quiet ${sq(`refs/heads/${A.branch}`)}; then
  if [ ! -e "$worktree" ]; then
    legacy=$(set -o pipefail; git worktree list --porcelain -z |
      while IFS= read -r -d '' field; do
        case "$field" in
          'worktree '*) path=\${field#worktree } ;;
          ${sq(`branch refs/heads/${A.branch}`)})
            case "$path" in ${sq(LEGACY_ROOT)}/*) printf '%s' "$path" ;; esac ;;
        esac
      done) || exit 1
    if [ -d "$legacy" ]; then worktree="$legacy"; fi
  fi
  if [ ! -e "$worktree" ]; then
    registered=$(git worktree list --porcelain) || exit 1
    target=$(realpath -m "$worktree") || exit 1
    if printf '%s\\n' "$registered" | grep -Fxq "worktree $target"; then
      git worktree remove --force "$worktree" >&2 || exit 1
    else
      rc=$?
      [ "$rc" -eq 1 ] || exit 1
    fi
    git worktree add "$worktree" ${sq(A.branch)} >&2 || exit 1
  fi
  common=$(git rev-parse --path-format=absolute --git-common-dir) &&
  cd "$worktree" &&
  [ "$(git rev-parse --path-format=absolute --git-common-dir)" = "$common" ] &&
  [ "$(git branch --show-current)" = ${sq(A.branch)} ] || exit 1
  if ! just dev job help >/dev/null 2>&1; then printf missing-job; exit 0; fi
  status=$(git status --porcelain) || exit 1
  previous_rc=0
  ${IMPLEMENTER === 'codex' ? `if [ -e ${sq(`${SCRATCH}/implement.rc`)} ]; then
    previous_rc=$(cat ${sq(`${SCRATCH}/implement.rc`)}) || exit 1
  fi` : ''}
  if [ -n "$status" ]${IMPLEMENTER === 'codex' ? ` || [ "$previous_rc" != 0 ] || [ ! -s ${sq(IMPLEMENT_OUT)} ]` : ''}; then report_state implement
  else
  ${A.pr ? 'report_state resume' : `count=$(git rev-list --count ${sq(`origin/${BASE}..HEAD`)}) || exit 1
  if [ "$count" -eq 0 ]; then
    size=$(gh pr list --repo ${sq(REPO)} --head ${sq(A.branch)} --base ${sq(BASE)} --state open --json number --jq 'if type == "array" then length else error("invalid PR list") end') || exit 1
    case "$size" in ''|*[!0-9]*) exit 1 ;; esac
    if [ "$size" -eq 0 ]; then report_state implement; else report_state resume; fi
  else
    report_state resume
  fi`}
  fi
else
  rc=$?
  [ "$rc" -eq 1 ] || exit 1
  git fetch origin >&2 || exit 1
  if ! git cat-file -e ${sq(`origin/${BASE}:.agents/script/justfile.job`)} 2>/dev/null; then
    printf missing-job; exit 0
  fi
  probe=$(mktemp -d) || exit 1
  trap 'rm -rf -- "$probe"' EXIT
  git archive ${sq(`origin/${BASE}`)} | tar -x -C "$probe" || exit 1
  if ! (cd "$probe" && just dev job help) >/dev/null 2>&1; then
    printf missing-job; exit 0
  fi
  rm -rf -- "$probe" || exit 1
  trap - EXIT
  git worktree add -b ${sq(A.branch)} ${sq(DEFAULT_WT)} ${sq(`origin/${BASE}`)} >&2 || exit 1
  cd ${sq(DEFAULT_WT)} || exit 1
  printf new
fi
}\``
const prepared = await agent(preparePrompt, { label: `${RUN_ID} prepare:${A.branch}`, phase: 'Locate', schema: { type: 'object', properties: { state: { type: 'string' } }, required: ['state'] }, agentType: 'general-purpose' })
const [preparedState, legacyWT, ...extraLines] = (typeof prepared?.state === 'string' ? prepared.state : '').split('\n')
const validLegacyWT = legacyWT === undefined ||
  (['resume', 'implement'].includes(preparedState) && legacyWT.startsWith(`${LEGACY_ROOT}/`) && normPath(legacyWT) === legacyWT)
const WT = legacyWT ?? DEFAULT_WT
const WT_ARG = /^[\w./-]+$/.test(WT) ? WT : sq(WT)

// The default gate selects touched local specs; real-engine coverage belongs to CI (ADR-0014).
const TOUCHED_GATE = `bash -c ${sq(`set -euo pipefail
paths="$(git diff --name-only --diff-filter=ACMR ${sq(`origin/${BASE}`)}...HEAD && git diff --name-only --diff-filter=ACMR HEAD && git ls-files --others --exclude-standard)"
paths="$(printf '%s\\n' "$paths" | sort -u)"
while IFS= read -r spec; do
  case "$spec" in
    test/system-real/*.bats|test/system/real_engine_spec.bats) continue ;;
    test/unit/*.bats|test/matrix/*.bats|test/integration/*.bats|test/system/*.bats|test/acceptance/*.bats)
      [ -f "$spec" ] || continue
      tier="\${spec#test/}"; tier="\${tier%%/*}"
      just test "$tier" "$spec" ;;
  esac
done <<< "$paths"`)}`
// A string is one shell command; arrays delimit multiple commands explicitly.
const GATE_COMMANDS = A.gates === undefined
  ? ['just test lint', TOUCHED_GATE]
  : typeof A.gates === 'string' ? [A.gates] : A.gates
if (!Array.isArray(GATE_COMMANDS) || !GATE_COMMANDS.length ||
    GATE_COMMANDS.some(g => typeof g !== 'string' || !g.trim())) {
  throw new Error('pr-loop: args.gates must be a non-empty command string or array of non-empty command strings')
}
const GATES = GATE_COMMANDS.join(' && ')
// A literal path, escaped for a sed -E s#...#...# pattern.
const ere = (s) => String(s).replace(/[\\^$.*+?()[\]{}|#]/g, '\\$&')
// The repo is public (#233): codex cites files through the local directory
// it ran in, so its answer passes this sed filter before it is posted. The
// scratch checkout (<scratch>/tree/, or any absolute prefix up to a /tree/
// checkout), the worktree and repoDir become repo-relative; the rest of the
// scratch dir becomes <scratch>/.
const RELPATHS = `sed -E ${sq([
  `s#${ere(SCRATCH)}/tree/##g`,
  's#(^|[^[:alnum:]_.~/-])/[^[:space:]]*/tree/#\\1#g',
  `s#${ere(WT)}/##g`,
  `s#${ere(SCRATCH)}/#<scratch>/#g`,
  `s#${ere(REPO_DIR)}/##g`,
].join(';'))}`
// Each codex call stays under the Bash tool's 600000 ms maximum (#453);
// a longer run resumes the same session in at most 25 further calls.
const CODEX_CALL_SECONDS = 570
const CODEX_MAX_CONTINUES = 25

const LOCATE_SCHEMA = { type: 'object', properties: { pr: { type: 'integer' }, sha: { type: 'string' } }, required: ['pr', 'sha'] }
const CI_SCHEMA = { type: 'object', properties: { state: { type: 'string', enum: ['green', 'red'] }, sha: { type: 'string' }, detail: { type: 'string' } }, required: ['state', 'sha', 'detail'] }
const CODEX_SCHEMA = { type: 'object', properties: { verdict: { type: 'string', enum: ['mergeable', 'blocked', 'no-output'] }, defects: { type: 'array', items: { type: 'string' } }, limitations: { type: 'array', items: { type: 'string' } }, suggestions: { type: 'array', items: { type: 'string' } }, answer: { type: 'string' } }, required: ['defects', 'limitations', 'suggestions', 'answer'] }

const REVIEW_CLASSIFICATION = `Classify findings as defects, limitations, or suggestions. Defects always block: documentation, output, or PR-body mismatches with behaviour (including stale PR bodies); incorrect explanations or comments; wrong exit codes; fail-open paths; tests that only check implementation details and miss the protected behaviour; unmet issue expectations. Environmental or performance risks are limitations, recorded for the PR body's 已知限制 section without blocking. Optional improvements are suggestions. Never downgrade a defect to a limitation or suggestion. Return all three arrays and the verbatim answer; the workflow derives mergeability from defects, ignoring any reviewer verdict.`
const validReview = (review) => review && ['defects', 'limitations', 'suggestions'].every(key =>
  Array.isArray(review[key]) && review[key].every(item => typeof item === 'string' && item.trim())) &&
  typeof review.answer === 'string' && review.answer.trim()

const LOCAL_TEST_RULES = A.gates
  ? `In the TDD loop run only the slice's spec with just test <tier> <spec> [--filter]; before pushing run ${GATES}. Never run a whole tier locally; CI runs every tier.`
  : `In the TDD loop run only the slice's spec with just test <tier> <spec> [--filter]; before pushing run lint and only the touched specs. Leave system-real specs (including test/system/real_engine_spec.bats) to CI. Never run just test changed or a whole tier locally; CI runs every tier.`
const PUSH_HISTORY_RULES = `Never rewrite pushed commits: no rebase, amend, reset, or force push of pushed history. The only exception is the commit-email remedy from #234: rewrite pushed commits only to fix a non-noreply author, then push with --force-with-lease. Only add new commits; sync with ${BASE} by merging.`
const PR_BODY_RULES = 'Never write commit lists, head SHAs, push status or workflow-will-take-over lines in the human-written PR body (including equivalent prose such as 尚未推送 or 由 workflow 接手). The workflow alone owns the machine section between <!-- pr-loop:auto:start --> and <!-- pr-loop:auto:end -->. Never create empty metadata-only commits; fix PR text with gh pr edit --body-file instead, preserving the machine section.'
const COMMON_GUARDRAILS = `
Use the shared :local images or automatic run tags. Never create per-issue tags. After Docker work, run just clean docker without --all in the worktree.
Repo: ${REPO_DIR} (branch main is protected: ci-passed required, merge only via PR). Work ONLY inside ${WT}; never touch another checkout or worktree. Rules: ${PR_BODY_RULES} one issue = one PR, one thing; TDD (tests FIRST, show RED then GREEN in your report); tests run ONLY in Docker via the just interface (${GATES}) - never bats on the host, never install anything on the host. ${LOCAL_TEST_RULES} ${PUSH_HISTORY_RULES} Commits/code/comments English; issue/PR/docs zh-TW; NO emoji; no new "# shellcheck disable"; functions < 50 lines; every user action goes through just (thin forwarder recipe; the SCRIPT owns --help/validation, parses the whole command line before serving help, "unknown option '<x>' (see --help)" exit 2 - copy script/box/assemble.sh + script/box/justfile.box). All gh calls pass --repo ${REPO}. Long gates run only through the job interface (just dev job start, then foreground just dev job wait --max-seconds 540 calls) in the stage that owns them; never as one long foreground call, never with Monitor or background tool calls. Review notes, round evidence and coordination notes go to PR comments or the gitignored .agents/state/. Never commit these notes into the repo. doc/evidence/ is only for acceptance evidence. Never merge a PR. End the final paragraph of every commit message with Refs: #${A.issue}. For multiple issues, use one Refs: #<issue> line per issue.`
const SKILL_LOAD = {
  claude: 'Before planning or editing, use the Skill tool to load the tdd skill first and follow it.',
  codex: 'Before planning or editing, read .agents/skills/tdd/SKILL.md first and follow it.',
}
const TDD_IMPLEMENT_RULES = `Treat the issue 驗收 section as the approved behaviour list; do not ask the maintainer to approve it again. Work in vertical slices: each behaviour one test+implementation commit, or an adjacent RED commit then GREEN commit. Never put a batch of tests in one commit. Save the actual RED output before implementing GREEN in ${WT}/.agents/state/red-evidence.md and include it verbatim in your final report: a ## RED section with a fenced text block containing the exact just test command and failing TAP lines (not ok <number> ...). Never invent or reconstruct RED output after GREEN. Record this section in the PR description or a PR comment before review. For a PR changing no behaviour (for example docs only), use ## RED exemption followed by Reason: <non-empty explanation of why no behaviour changes> in the PR description instead; report that reason and save it in the evidence file.`
const TDD_REVIEW_RULES = `Check that the commit history is vertical slices and that tests verify behaviour through the public interface. Structure- or implementation-detail tests are blocking.`
const GUARDRAILS = `${COMMON_GUARDRAILS} Commit with a GitHub noreply author and committer. Add no attribution or session trailer lines. Never write a "[codex]" line yourself.`
const CODEX_RULES = `${COMMON_GUARDRAILS.replace(LOCAL_TEST_RULES, 'Run only slice specs and just test lint. In the TDD loop run only the slice\'s spec with just test <tier> <spec> [--filter]. Never run a whole tier locally; CI runs every tier. Do not run long gates or any waits, including job.sh wait.').replace(`(${GATES})`, '(slice specs and lint)')} Commit with a GitHub noreply author and committer. Add no attribution or session trailer lines. PR bodies and comments you create start with "[codex]".`
const RULES = GUARDRAILS

// Fix rounds keep human-written PR text in step with the pushed behaviour (#755).
const PR_TEXT_RULES = (pr) => `When commits make the human-written PR description disagree with the actual behaviour, update the affected human-written sections in the same round: write the whole body to a literal file and run gh pr edit ${pr} --repo ${REPO} --body-file <literal path>, copying any machine section between <!-- pr-loop:auto:start --> and <!-- pr-loop:auto:end --> unchanged. Leave no stale prose outside that machine section.`
const RED_PUBLICATION_RULES = `Copy the actual ## RED section (exact just test command and failing TAP lines) verbatim from ${WT}/.agents/state/red-evidence.md or the implementer report at ${IMPLEMENT_OUT} into the PR description or a new PR comment with your own agent prefix. Never substitute GREEN gate tails or fabricate evidence. For no-behaviour changes only, copy ## RED exemption and its Reason: <explanation> into the PR description (a comment cannot grant an exemption). If evidence or a justified exemption is unavailable, stop and report blocked.`

const IMPLEMENT_TASK = `${A.pr ? `Reuse PR #${A.pr}; push updates to it instead of opening another PR. The PR creation instructions below apply only when no PR exists.\n` : ''}TASK (issue #${A.issue}): ${A.task}
${RED_PUBLICATION_RULES}
When all gates are green: git push -u origin ${A.branch}; open the PR: gh pr create --repo ${REPO} --base ${BASE} --head ${A.branch} --title "<zh-TW title ending with (#${A.issue})>" --body-file <file>; the zh-TW body has: "Closes #${A.issue}"${PARENT ? `, "Part of ${PARENT}"` : ''}, "## 這個 PR 只做一件事" (one line), "## 測試證據" (gate tails verbatim in text code blocks), ${CODEX ? '"codex:複驗結果見審查留言"' : '"codex:暫停中(配額),待配額恢復後補複驗"'}`

const SETUP = `cd ${REPO_DIR} && if [ ! -e ${sq(WT)} ]; then git fetch origin && git worktree add -b ${A.branch} ${WT} origin/${BASE}; fi && cd ${sq(WT)}`
const IMPLEMENT = `${RULES}
${SKILL_LOAD.claude}
${TDD_IMPLEMENT_RULES}
Setup: ${SETUP} && cd ${WT_ARG}. Work ONLY there.
${IMPLEMENT_TASK}. Do NOT merge. Leave the worktree in place (later phases reuse it). Report: PR URL, branch, commit SHAs, RED/GREEN evidence, gate tails.`

const CODEX_IMPLEMENT_BRIEF = `${CODEX_RULES}
${SKILL_LOAD.codex}
${TDD_IMPLEMENT_RULES}
${A.pr ? `Reuse PR #${A.pr}; the workflow will update it.\n` : ''}TASK (issue #${A.issue}): ${A.task}
Do not push or open a PR; the workflow owns long gates and publication. Commit the completed vertical slices and report ready. Do NOT merge. Leave the worktree in place (later phases reuse it). Report: PR URL, branch, commit SHAs, RED/GREEN evidence, gate tails.`

const IMPLEMENT_SNAPSHOT = `Before overwriting any output, run this foreground script to preserve the previous attempt:
\`mkdir -p ${sq(SCRATCH)} && for file in ${sq(IMPLEMENT_OUT)} ${sq(`${IMPLEMENT_OUT}.log`)} ${sq(`${SCRATCH}/implement.rc`)}; do
  if [ -e "$file" ]; then cp "$file" "$file.previous" || exit 1; fi
done\``

const LAUNCH_FORBIDDEN = 'Never use setsid, nohup, disown, a trailing &, run_in_background, Monitor, a bash -c wrapper, or a run script written and then executed; never change the command shapes.'
// One bounded foreground codex call per Bash call, literal paths (#453).
const CODEX_FOREGROUND_RUN = (stem) => {
  const [out, log, rc, prompt, cont] = [`${stem}.md`, `${stem}.md.log`, `${stem}.rc`, `${stem}-prompt.md`, `${stem}-continue.md`].map(sq)
  return `Create ${SCRATCH}. With the Write tool, write the brief below verbatim to ${prompt} and write this continuation prompt to ${cont}: "Continue the same task from where you stopped. Inspect git status, git log and your earlier output first; do not redo finished slices." Remove any stale ${rc} with rm -f.
Run each command below as ONE foreground Bash call with the Bash tool timeout at its maximum (600000 ms); timeout ${CODEX_CALL_SECONDS} keeps codex inside that bound. First call:
rc=0; WORKTOOL_AGENT_ROLE=pr-loop timeout ${CODEX_CALL_SECONDS} codex exec --skip-git-repo-check -C ${sq(WT)} -o ${out} - < ${prompt} > ${log} 2>&1 || rc=$?; echo "$rc" > ${rc}
After every call, list test containers mounting the worktree with \`docker ps --filter volume=${WT_ARG} --format '{{.ID}}'\` and stop every returned container with \`docker stop\`, then read ${rc}. After stopping those containers, run just clean docker without --all in the worktree. Never create per-issue tags.
rc 124 means the codex session is unfinished, not failed. Read its id from the first "session id: " line of ${log} (grep -m1 '^session id: ' ${log}) and resume that same session with this call, <session-id> replaced by the literal id:
rc=0; cd ${sq(WT)} && WORKTOOL_AGENT_ROLE=pr-loop timeout ${CODEX_CALL_SECONDS} codex exec resume --skip-git-repo-check -o ${out} <session-id> - < ${cont} >> ${log} 2>&1 || rc=$?; echo "$rc" > ${rc}
Repeat that resume call while rc is 124, at most ${CODEX_MAX_CONTINUES} times. If rc is still 124 after the last one, or no session id can be read, fail closed: stop and report it; never relaunch from scratch or detach.
${LAUNCH_FORBIDDEN}
If the final codex rc is non-zero, report failure and include the last 80 lines from both \`tail -n 80 ${log}\` and \`tail -n 80 ${out}\`; never treat it as success.`
}

const CODEX_IMPLEMENT = `Your job is to run codex as the implementer, wait for it, and verify its result. Do not implement the task yourself.

${CODEX_RULES}

First run: ${SETUP}.
${IMPLEMENT_SNAPSHOT}
${CODEX_FOREGROUND_RUN(`${SCRATCH}/implement`)}
Do not add sandbox flags. After codex exits, verify with scripts that it changed only ${WT}, used the required noreply author and committer, added no attribution or session trailer lines, preserved vertical RED/GREEN slices, and committed its completed work. Report any failed check; do not repair it yourself.

brief:
${CODEX_IMPLEMENT_BRIEF}`

const LOCATE = `Resolve the open PR for branch ${A.branch} in ${REPO}: run \`gh pr list --repo ${REPO} --head ${A.branch} --base ${BASE} --state open --json number,headRefOid --jq '.[0]'\`. Return pr (integer) and sha (the headRefOid). If there is no such PR, return pr 0 and sha "".`

const CI_LOCAL_TEST_RULES = A.gates
  ? `Before pushing run ${GATES} only through the job interface below. Never run a whole tier locally; CI runs every tier.`
  : 'Locally run only just test lint and touched specs with just test <tier> <spec> [--filter]. Leave system-real specs (including test/system/real_engine_spec.bats) to CI. Never run just test changed or a whole tier locally; CI runs every tier.'

// The gate agent has no implementer context and returns only compact results.
let jobCounter = 0
const nextJobName = (stage) => `${A.runTag}-${stage}-${++jobCounter}`
const jobInstructions = (stage, commands, checkFailure = false) => `In ${WT}, without WORKTOOL_AGENT_ROLE set, run these as foreground Bash calls:
${commands.map(cmd => {
  const name = nextJobName(stage)
  const wait = `just dev job wait ${sq(name)} --max-seconds 540`
  const result = checkFailure
    ? `(rc=0; ${wait} || rc=$?; if [ "$rc" -eq 1 ]; then printf '%s\\n' CI_CHECK_FAILED; else exit "$rc"; fi)`
    : wait
  return `\`cd ${sq(WT)} && just dev job start ${sq(name)} -- ${cmd}\` then \`cd ${sq(WT)} && ${result}\``
}).join('\n')}
Set Bash tool timeout: 600000 for every start and wait call. Make at most 6 wait calls per job, each as a separate foreground Bash call. A wait exit 124 means still running: re-wait with the same job name and --max-seconds 540. Do not restart the job. job.sh wait prints only a result and log tail or failure section. Never poll status, tail -f, read whole logs, use Monitor or background tool calls. If start fails or ${checkFailure ? 'the wait wrapper' : 'wait'} exits anything other than 0 or 124, stop immediately and return state red with only the failure summary. After the sixth running result, return red with exhausted rc 124 and the job name. ${checkFailure ? 'Always run the entire wait wrapper, including on rc 124 retries. The wait wrapper emits CI_CHECK_FAILED for checks rc 1 and exits 0 only to hand off control: this is not green. On that marker, immediately enter the failed-check log reading and TDD repair flow below. Without the marker, exit 0 means checks passed.' : 'Return green only when every wait exits 0.'} `
const gateStage = (stage) => agent(`${jobInstructions(`pr-loop-${A.issue}-${stage}`, GATE_COMMANDS)} Only collect gates; never edit, commit or push.`, {
  label: `${RUN_ID} gates:${stage}`, phase: 'Publish', effort: 'low',
  schema: { type: 'object', properties: { state: { type: 'string', enum: ['green', 'red'] }, detail: { type: 'string' } }, required: ['state', 'detail'] }, agentType: 'general-purpose',
})
const publishCodex = (stage, pr, evidence) => agent(`${GUARDRAILS}
In ${WT}, gates already passed in the separate job stage. Verify a clean worktree, branch ${A.branch}, and every unpublished commit for noreply author/committer, Refs: #${A.issue}, and no attribution trailers. Push with git push -u origin ${A.branch}; ${pr ? `reuse PR #${pr}` : `locate an existing PR first, or create one with gh pr create --repo ${REPO} --base ${BASE} --head ${A.branch} --title "<zh-TW title ending with (#${A.issue})>" --body-file <file>`}.
${PR_TEXT_RULES(pr || '<pr>')} Draft a whole new PR body only when creating a new PR.
${RED_PUBLICATION_RULES}
Gate evidence, copied verbatim:\n${evidence}\nPR body starts with [claude], includes Closes #${A.issue}${PARENT ? `, Part of ${PARENT}` : ''}, ## 這個 PR 只做一件事, ## 測試證據 (verbatim compact gate results), codex:複驗結果見審查留言. Never merge. Return the PR number and head SHA.`, {
  label: `${RUN_ID} publish:${stage}`, phase: 'Publish', effort: 'low', schema: LOCATE_SCHEMA, agentType: 'general-purpose',
})
// Returns { failure, published }: failure is '' on success, else the reason;
// published marks a publication-stage failure, which may already have pushed,
// so the branch head is unknown afterwards (#815).
const completeCodex = async (stage, pr = A.pr) => {
  const failed = (failure) => ({ failure, published: false })
  let green = false, evidence = ''
  for (let repair = 0; repair <= MAX; repair += 1) {
    const gates = await gateStage(`${stage}${repair ? `-repair${repair}` : ''}`)
    if (gates && gates.state === 'green') { green = true; evidence = gates.detail; break }
    const summary = (gates && gates.detail) || 'gate stage returned no result'
    if (repair === MAX || !gates) return failed(summary)
    const fixed = await agent(`${CODEX_RULES}
${CODEX_FOREGROUND_RUN(`${SCRATCH}/gate-fix-${stage}-${repair}`)}
brief:
${SKILL_LOAD.codex}
${TDD_IMPLEMENT_RULES}
Repair this failed gate in ${WT} without running or waiting for long gates. Do not add workflow infrastructure (job modules or hooks) to the PR branch. If infrastructure is missing, return failed and report red; the base must synchronize main first. Only the failure summary follows:
${summary}
Run only slice specs and just test lint. Commit each complete repair with Refs: #${A.issue}. Do not push or open a PR; the workflow owns long gates and publication.
Return ready only when codex exits successfully and its repair is committed; otherwise failed.`, {
      label: `${RUN_ID} gate-fix:${stage}:${repair}`, phase: 'Fix',
      schema: { type: 'object', properties: { status: { type: 'string' } }, required: ['status'] }, agentType: 'general-purpose',
    })
    if (!fixed || fixed.status !== 'ready') return failed(summary)
  }
  if (!green) return failed('gate repairs exhausted')
  const published = await publishCodex(stage, pr, evidence)
  return published && published.pr ? failed('') : { failure: 'publication failed', published: true }
}

const CI = (pr) => `Watch CI for PR #${pr} of ${REPO} against base ${BASE}. Before watching a resumed PR, verify its headRefName equals ${A.branch}, its state is OPEN and baseRefName equals ${BASE}; lookup failure or mismatch is red. In ${WT}, require a clean working tree on ${A.branch}; fetch origin, and if local HEAD is ahead of the remote branch, run local gates through jobs (${jobInstructions(`ci-local-${A.issue}`, GATE_COMMANDS)}), verify noreply author/committer and Refs: #${A.issue} on every unpublished commit, then push without rewriting history. If remote is ahead, sync by merging and run the same gates through fresh jobs before pushing; divergence or any failed guard must be resolved safely or return red. Never watch a stale head. After every push and before every CI wait, run this fixed body command verbatim (never author metadata; command failure is red and must stop before waiting): \`${autoBodyCommand(pr, 'pending')}\`. First run \`gh pr view ${pr} --repo ${REPO} --json baseRefName --jq .baseRefName\`; on lookup failure or base mismatch, return state "red" with the failure reason and do not judge CI green. Then collect CI through the same job interface: ${jobInstructions(`ci-${A.issue}`, [`timeout 1800 gh pr checks ${pr} --repo ${REPO} --watch --fail-fast`], true)} Use a fresh job name on each retry. If every check passes, return state "green". Do not add workflow infrastructure (job modules or hooks) to the PR branch; missing infrastructure must return red and be repaired on the base by synchronizing main. If a check fails: read it (\`gh run view <run-id> --repo ${REPO} --log-failed\`), fix it in the existing worktree ${WT} (branch ${A.branch}) with TDD. ${CI_LOCAL_TEST_RULES} Run required local gates with ${jobInstructions(`ci-repair-${A.issue}`, GATE_COMMANDS)}. Continue and these rules (${RULES}), commit (independent commit, English), push, watch again (max 2 rounds); then return state "green" or "red". Always return sha = current head of the branch (\`git -C ${WT_ARG} rev-parse HEAD\`) and detail = the check list or the failure reason. Never merge.`

const CODEX_STEP = (pr, round, prior, head) => `Run ONE codex re-verification of PR #${pr} (${REPO}, issue #${A.issue}), round ${round}, against base ${BASE} (diff equivalent to git diff origin/${BASE}...HEAD). First run gh pr view ${pr} --repo ${REPO} --json baseRefName --jq .baseRefName and verify it is ${BASE}; lookup failure or mismatch is blocking. Rules: never write a [codex] line yourself - only paste codex's actual output; zh-TW; no emoji; gh with --repo ${REPO}. Work dir: mkdir -p ${SCRATCH} && cd ${SCRATCH}.
1. Context: \`gh pr view ${pr} --repo ${REPO} --json title,body --jq '"# " + .title + "\\n\\n" + .body' > ctx-r${round}.md\`; \`gh issue view ${A.issue} --repo ${REPO} --json title,body --jq '"# issue #${A.issue} " + .title + "\\n\\n" + .body' >> ctx-r${round}.md\`; \`gh pr diff ${pr} --repo ${REPO} > pr.diff\`; the issue's scope section, cut by the shell (never retyped), as ONE command whose exit status you check: \`gh issue view ${A.issue} --repo ${REPO} --json body --jq .body > issue-r${round}.md && tr -d '\\r' < issue-r${round}.md | awk '/^## 範圍/{f=1;print;next} f&&/^## /{exit} f' > scope-r${round}.md && { [ -s scope-r${round}.md ] || printf '%s\\n' 'issue 未定範圍:issue 本文沒有「## 範圍」段,依一般標準判定,並在改善建議註記「issue 未定範圍」。' > scope-r${round}.md; }\`. If it exits non-zero (gh failed: network, auth, API), retry once after 60 s; still non-zero -> never write the 未定範圍 note yourself and do not run codex: post a [claude] comment "讀取 issue #${A.issue} 失敗,本輪未完成" and return defects ["讀取 issue #${A.issue} 失敗"], limitations [], suggestions [], and an empty answer.
2. Prompt file: write the text below to draft-r${round}.txt with the line @@SCOPE@@ kept as is, then paste scope-r${round}.md into it verbatim: \`awk -v f=scope-r${round}.md '$0 == "@@SCOPE@@" { while ((getline l < f) > 0) print l; next } 1' draft-r${round}.txt > prompt-r${round}.txt\` (zh-TW): "你是 codex。stdin 前半是 PR 描述與對應 issue,後半是完整 diff(以 '=== DIFF ===' 分隔)。本 issue 的「## 範圍」段(擋 / 不擋 / 已知限制)逐字如下:\n@@SCOPE@@\n若上方是範圍段,只有落在上述範圍內的具體問題才可列為阻擋項(須指出 diff 位置與具體失敗情境);範圍外的環境或效能風險列為限制，其他改善列為建議。${prior ? `這是第 ${round} 輪:你上一輪的判定逐字如下,請逐項確認是否已修正:\n${prior}\n` : ''}${TDD_REVIEW_RULES} ${REVIEW_CLASSIFICATION} 請靜態逐項確認:(1) 只做一件事且對應 issue 的驗收標準;(2) TDD 證據(RED/GREEN);(3) 自足(不引用不存在的檔案/旗標/recipe);(4) 正確性與健壯性(邊界、錯誤處理、shell 引號、測試能否抓到回歸);(5) 文件與實作一致;(6) 新引入的問題。缺陷列在「## 缺陷」、限制列在「## 已知限制」、建議列在「## 改善建議」標題下，每項引用 diff 位置，每項是一個清單項目;沒有缺陷時「## 缺陷」下只寫「無」,不用清單項目。"
3.\`{ cat ctx-r${round}.md; printf '\\n=== DIFF ===\\n'; cat pr.diff; } | WORKTOOL_AGENT_ROLE=pr-loop timeout 420 codex exec --skip-git-repo-check "$(cat prompt-r${round}.txt)" > out-r${round}.txt 2>&1\` as ONE foreground Bash call with the Bash tool timeout at its maximum (600000 ms). ${LAUNCH_FORBIDDEN} Then extract the answer (lines after the line that is exactly "codex", minus trailing "tokens used" lines, local working-directory paths rewritten repo-relative) in the foreground: \`cd ${sq(SCRATCH)} && awk '/^codex$/{f=1;next} f' out-r${round}.txt | sed '/^tokens used/,$d' | ${RELPATHS} > answer-r${round}.md\`; answer = the content of answer-r${round}.md. Empty output or an auth/quota error -> retry once after 60 s; still empty -> post a [claude] comment "codex 無輸出(配額/認證),本輪未完成" and return verdict "no-output" with an empty answer.
4. Post ONE PR comment through a body file: first line exactly "[codex] 第 ${round} 輪複驗 head ${head}", then the verbatim answer copied by the shell (\`cat answer-r${round}.md\`; never the raw out-r${round}.txt, never retyped), blank line, "[claude] double-check: <did the prompt have full context; does every item cite a diff location>", and "可重現:\`gh pr diff ${pr} --repo ${REPO} | WORKTOOL_AGENT_ROLE=pr-loop codex exec --skip-git-repo-check \\"$(cat prompt-r${round}.txt)\\"\`".
5. Return defects = items under 「## 缺陷」, limitations = items under 「## 已知限制」, suggestions = items under 「## 改善建議」 (one string each); answer = the verbatim answer. Empty or unparseable output must return an empty answer, never a successful review.`

const CLAUDE_REVIEW = (pr, round, prior) => `${GUARDRAILS}
Review PR #${pr} (${REPO}, issue #${A.issue}), round ${round} directly as Claude against base ${BASE} (git diff origin/${BASE}...HEAD). Verify the PR baseRefName is ${BASE}; lookup failure or mismatch is blocking. This is read-only: inspect the PR description, issue scope, complete diff, RED/GREEN evidence, and gate evidence. Only concrete in-scope failures may be blocking. Check one-issue scope, correctness, robustness, shell quoting, tests, and documentation. ${prior ? `Re-check every item from the prior verdict:\n${prior}` : ''}
${TDD_REVIEW_RULES}
${REVIEW_CLASSIFICATION}
Return the structured findings without editing files, pushing, commenting, or merging.`

const FIX = (pr, round, blocking) => `${RULES}
${SKILL_LOAD.claude}
${TDD_IMPLEMENT_RULES}
Fix review round ${round} findings on PR #${pr} (${REPO}) in the existing worktree ${WT} (branch ${A.branch}; run \`git status\` first, then merge the remote branch if it moved). Blocking items to address (each one, TDD: add the failing test FIRST, show RED, then fix, GREEN):
${blocking.map((b, i) => `${i + 1}. ${b}`).join('\n')}
Commit ONE independent commit (English, "fix(...): ... (codex round ${round})"). Then run the gates through jobs: ${jobInstructions(`fix-${A.issue}-r${round}`, GATE_COMMANDS)} Push only when every gate wait exited 0. ${PR_TEXT_RULES(pr)} Do not post an adoption comment; the workflow publishes that comment after verifying the pushed head. A fix round is complete only after its commits are pushed and remote HEAD equals local HEAD; verify with git ls-remote before reporting. Do NOT merge. Return the pushed commit SHA and a one-line-per-item summary.`

const CODEX_FIX_BRIEF = (pr, round, blocking) => `${CODEX_RULES}
${SKILL_LOAD.codex}
${TDD_IMPLEMENT_RULES}
Fix review round ${round} findings on PR #${pr} (${REPO}) in the existing worktree ${WT} (branch ${A.branch}; run \`git status\` first, then merge the remote branch if it moved). Blocking items to address (each one, TDD: add the failing test FIRST, show RED, then fix, GREEN):
${blocking.map((b, i) => `${i + 1}. ${b}`).join('\n')}
Do not edit the PR or post comments yourself: after publishing your commits, the workflow compares the PR description with the pushed diff, updates stale human-written sections and writes the adoption comment from that diff, not from your summary. Run only slice specs and just test lint; commit each complete fix with Refs: #${A.issue}. Do not push or open a PR; the workflow owns long gates and publication. End with the commit SHA and a one-line-per-item summary.`

const CODEX_FIX = (pr, round, blocking) => `Your job is to run codex as the implementer for a fix round, wait for it, and verify its result. Do not fix the task yourself.

${CODEX_RULES}

${CODEX_FOREGROUND_RUN(`${SCRATCH}/fix-r${round}`)}
Do not add sandbox flags. After codex exits, verify with scripts that it changed only ${WT}, used the required noreply author and committer, added no attribution or session trailer lines, preserved vertical RED/GREEN slices, and committed its completed work. Report any failed check; do not repair it yourself.

brief:
${CODEX_FIX_BRIEF(pr, round, blocking)}`

const NOCODEX = (pr) => `Post ONE comment on PR #${pr} (${REPO}) with exactly: "[claude] codex 暫停中(配額),待配額恢復後補複驗。" Then return "noted".`

// Review identity rides along every result; collectReview merges only the finding lists.
const reviewFindings = { limitations: [], suggestions: [], reviewer: 'none', reviewVerdict: 'none', reviews: 0 }
const noteReview = (reviewer, review) => {
  reviewFindings.reviewer = reviewer
  reviewFindings.reviews += 1
  reviewFindings.reviewVerdict = !validReview(review) ? 'no-output' : review.defects.length ? 'blocked' : 'mergeable'
}
const collectReview = (review) => {
  if (!validReview(review)) return false
  for (const key of ['limitations', 'suggestions']) {
    reviewFindings[key] = [...new Set([...reviewFindings[key], ...review[key]])]
  }
  return true
}
// ciState describes CI of the returned head only (#810): the last CI stage's
// state when it judged exactly that head, otherwise none. Every return pairs
// sha with ciAt(sha) (sha "" is always none). A head a pushing stage may have moved without a
// successful PR head re-read is unknown: sha "" with none (#815). A CI stage
// that returns nothing judged no head and may have pushed a repair.
let lastCi = { sha: '', state: 'none' }
const noteCi = (ci, head) => {
  lastCi = ci ? { sha: ci.sha || head, state: ci.state === 'green' ? 'green' : 'red' } : { sha: '', state: 'none' }
  return lastCi
}
const ciAt = (head) => head && head === lastCi.sha ? lastCi.state : 'none'
// Only this fixed command owns machine metadata; agents execute it verbatim.
const autoBodyCommand = (pr, conclusion) => {
  const input = `${WT}/.agents/state/pr-loop-body-input.json`
  const output = `${WT}/.agents/state/pr-loop-body.md`
  const status = `${WT}/.agents/state/pr-loop-body-status`
  const program = `
const fs = require('node:fs');
const {execFileSync} = require('node:child_process');
const data = JSON.parse(fs.readFileSync(${JSON.stringify(input)}, 'utf8'));
const head = data.headRefOid, base = data.baseRefOid;
if (!/^[a-f0-9]+$/.test(head) || !/^[a-f0-9]+$/.test(base)) throw Error('Invalid PR commit');
execFileSync('git', ['fetch', 'origin', base, head], {stdio:'pipe'});
const commits = execFileSync('git', ['log', '--reverse', '--format=%h %s', base + '..' + head], {encoding:'utf8'}).trimEnd();
const start = '<!-- pr-loop:auto:start -->', end = '<!-- pr-loop:auto:end -->';
const section = start + '\\nhead: ' + head + '\\n\\n## commits\\n' +
  commits.split('\\n').filter(Boolean).map(line => '- ' + line).join('\\n') +
  '\\n\\nCI: ' + ${JSON.stringify(conclusion)} + '\\n' + end;
const locate = marker => {
  let offset = 0, fence = '';
  for (const line of data.body.split('\\n')) {
    const open = /^ {0,3}(\\x60{3,}|~{3,})/.exec(line);
    if (fence) { if (open && open[1][0] === fence[0] && open[1].length >= fence.length) fence = ''; }
    else if (open) fence = open[1];
    else if (line.replace(/\\r$/, '') === marker) return offset;
    offset += line.length + 1;
  }
  return -1;
};
const from = locate(start), to = locate(end);
if ((from < 0) !== (to < 0) || (from >= 0 && to < from)) throw Error('Malformed machine markers');
const body = from < 0 && to < 0 ? data.body + '\\n\\n' + section :
  data.body.slice(0, from) + section + data.body.slice(to + end.length);
fs.writeFileSync(${JSON.stringify(output)}, body);
fs.writeFileSync(${JSON.stringify(status)}, body === data.body ? 'unchanged' : 'changed');
process.stdout.write(body === data.body ? 'unchanged' : 'changed');
`
  return `cd ${sq(WT)} && mkdir -p .agents/state && gh pr view ${pr} --repo ${REPO} --json body,headRefOid,baseRefOid > ${sq(input)} && node -e ${sq(program)}\`. Then in a separate Bash call run \`cd ${sq(WT)} && if [ "$(cat ${sq(status)})" = changed ]; then gh run list --repo ${REPO} --workflow ci.yml --limit 100 --json databaseId > ${sq(`${WT}/.agents/state/pr-loop-ci-previous.json`)} && gh pr edit ${pr} --repo ${REPO} --body-file ${sq(output)} >&2 || exit 1; fi && cat ${sq(status)}`
}
const updateAutoBody = (pr, conclusion) => agent(`Run this fixed command verbatim in the foreground; never write or paraphrase the body yourself: \`${autoBodyCommand(pr, conclusion)}\`. Return ok true only on exit 0 and changed true only when stdout is changed.`, {
  label: `${RUN_ID} auto-body:#${pr}:${conclusion}`, phase: 'CI', effort: 'low', agentType: 'general-purpose',
  schema: { type: 'object', properties: { ok: { type: 'boolean' }, changed: { type: 'boolean' } }, required: ['ok', 'changed'] },
})
// Require a newly created CI run rather than trusting checks left on the same SHA.
const finalCICommand = (pr, sha) => {
  const program = `
const fs = require('node:fs');
const {execFileSync} = require('node:child_process');
const gh = argv => execFileSync('gh', [...argv, '--repo', ${JSON.stringify(REPO)}], {encoding:'utf8'}).trim();
const edit = {
  previous: JSON.parse(fs.readFileSync(${JSON.stringify(`${WT}/.agents/state/pr-loop-ci-previous.json`)}, 'utf8')).map(run => run.databaseId)
};
const checkHead = () => {
  if (gh(['pr', 'view', String(${pr}), '--json', 'headRefOid', '--jq', '.headRefOid']) !== ${JSON.stringify(sha)}) throw Error('PR head changed');
};
checkHead();
const runs = () => JSON.parse(gh(['run', 'list', '--workflow', 'ci.yml', '--commit', ${JSON.stringify(sha)}, '--event', 'pull_request', '--limit', '100', '--json', 'databaseId,headSha,event']));
let selected;
for (let attempt = 0; attempt < 60; attempt++) {
  selected = runs().find(run => !edit.previous.includes(run.databaseId) && run.headSha === ${JSON.stringify(sha)} && run.event === 'pull_request');
  if (selected) break;
  execFileSync('sleep', ['5']);
}
if (!selected) throw Error('No CI run observed after the final body edit');
gh(['run', 'watch', String(selected.databaseId), '--exit-status', '--interval', '10']);
gh(['pr', 'checks', String(${pr}), '--watch', '--fail-fast']);
checkHead();
process.stdout.write(JSON.stringify({state:'green', sha:${JSON.stringify(sha)}, detail:'Final body CI run ' + selected.databaseId}));
`
  return `timeout 1800 node -e ${sq(program)}`
}
const result = async (extra) => {
  if (extra.pr && ['green', 'red'].includes(extra.ciState)) {
    const updated = await updateAutoBody(extra.pr, extra.ciState)
    if (!updated?.ok) return { issue: A.issue, ...reviewFindings, ...extra, ciState: 'red', blockingLeft: [...extra.blockingLeft, 'machine PR body update failed'] }
    if (updated.changed && extra.ciState === 'green') {
      const final = await agent(`Only collect final body CI; never edit, commit or push. ${jobInstructions('ci-final-' + A.issue, [finalCICommand(extra.pr, extra.sha)])} Return the command JSON from the successful job log; any command failure is red.`, {
        label: `${RUN_ID} auto-ci:#${extra.pr}`, phase: 'CI', effort: 'low', schema: CI_SCHEMA, agentType: 'general-purpose',
      })
      if (!final || final.state !== 'green' || final.sha !== extra.sha) {
        const failed = await updateAutoBody(extra.pr, 'red')
        return { issue: A.issue, ...reviewFindings, ...extra, ciState: 'red',
          blockingLeft: [...extra.blockingLeft, 'final body CI did not go green on the same head', ...(!failed?.ok ? ['machine PR body update failed'] : [])] }
      }
    }
  }
  return { issue: A.issue, ...reviewFindings, ...extra }
}

// Publish only a clean fast-forward; recheck all guards after the gates.
const pushAhead = async (pr, stage) => {
  const guards = `status=$(git status --porcelain) && [ -z "$status" ] &&
  [ "$(git branch --show-current)" = ${sq(A.branch)} ] &&
  git fetch origin ${sq(A.branch)} >&2 &&
  git merge-base --is-ancestor FETCH_HEAD HEAD`
  const gates = await gateStage(`${stage}-push`)
  if (!gates || gates.state !== 'green') return { status: 'failed' }
  return agent(`${IMPLEMENTER === 'codex' ? CODEX_RULES : GUARDRAILS}
Local HEAD is ahead and its gates already passed in the separate job stage. Verify every unpublished commit has noreply author/committer, Refs: #${A.issue}, and no attribution trailers before running the script. Any failed guard is blocking. Never force push or rewrite history. Run this script blocking in the foreground:
\`cd ${sq(WT)} && ${guards} && git push origin ${sq(A.branch)} >&2\`
Return status pushed only if the script succeeds; otherwise failed.`, {
    label: `${RUN_ID} push-check:${stage}:#${pr}`,
    schema: { type: 'object', properties: { status: { type: 'string', enum: ['pushed', 'failed'] } }, required: ['status'] },
    agentType: 'general-purpose',
  })
}

// Record the PR comment ids before a codex review, so only a comment that
// review posted can confirm it (#797). Any read failure returns null.
const snapshotComments = async (pr, round) => {
  const fetched = await agent(`Run \`gh pr view ${pr} --repo ${REPO} --json comments --jq ${sq('[.comments[].id]')}\` blocking in the foreground. Return stdout verbatim as evidence; on command failure return an empty evidence string. Never infer the result.`, {
    label: `${RUN_ID} comment-snapshot:#${pr}:r${round}`, phase: 'Codex', effort: 'low', agentType: 'general-purpose',
    schema: { type: 'object', properties: { evidence: { type: 'string' } }, required: ['evidence'] },
  })
  try {
    const ids = JSON.parse(fetched.evidence)
    return Array.isArray(ids) && ids.every(id => typeof id === 'string') ? ids : null
  } catch { return null }
}

// A codex mergeable needs its round comment on the reviewed head (#755),
// posted after the snapshot `seen`, whose first line is exactly the round
// header and whose only "## 缺陷" section holds nothing but 無 before the
// workflow's own [claude] lines (#797, #807).
const confirmCodexComment = async (pr, round, head, seen) => {
  const header = `[codex] 第 ${round} 輪複驗 head ${head}`
  const query = String.raw`${JSON.stringify(seen)} as $seen | {head: .headRefOid, verdicts: [.comments[] |
    select((.id | IN($seen[])) | not) | (.body // "") |
    select((split("\n")[0] | rtrimstr("\r")) == ${JSON.stringify(header)}) |
    [("\n" + .) | split("\n## ")[1:][] | select(test("^缺陷[ \\t]*(\\r?\\n|$)"))] |
    {sections: length, clean: (length == 1 and (.[0] | split("\n")[1:] | map(rtrimstr("\r") | gsub("^[ \\t]+|[ \\t]+$"; "")) |
      (first(range(length) as $k | select(.[$k] | startswith("[claude] ")) | $k) // length) as $cut |
      .[:$cut] | map(select(. != ""))) == ["無"])}]}`
  const fetched = await agent(`Run \`gh pr view ${pr} --repo ${REPO} --json headRefOid,comments --jq ${sq(query)}\` blocking in the foreground. Return stdout verbatim as evidence; on command failure return an empty evidence string. Never infer the result.`, {
    label: `${RUN_ID} codex-comment:#${pr}:r${round}`, phase: 'Codex', effort: 'low', agentType: 'general-purpose',
    schema: { type: 'object', properties: { evidence: { type: 'string' } }, required: ['evidence'] },
  })
  try {
    const data = JSON.parse(fetched.evidence)
    return data.head === head && Array.isArray(data.verdicts) && data.verdicts.length > 0 &&
      data.verdicts.every(v => v.sections === 1 && v.clean === true)
  } catch { return false }
}

// Select one compact qualifying section before transporting GitHub data.
const RED_COMMAND = String.raw`^[ \t]*(?:\$ )?(?:[A-Za-z_][A-Za-z0-9_]*=(?:[^\s'"]+|'[^'\r\n]*'|"[^"\r\n]*")[ \t]+)*just test (?:unit|matrix|integration|system|system-real|acceptance) [^\r\n]+`
const RED_QUERY = String.raw`
  def sections:
    ("\n" + .) | split("\n## ")[1:][] |
    select(test("^RED(?: exemption)?[ \\t]*\\r?\\n")) | "## " + .;
  def line($pattern): first(split("\n")[] | rtrimstr("\r") | select(test($pattern))) | .[0:1024];
  def records:
    . as $record | (.body // "") | sections |
    if startswith("## RED exemption") then
      select($record.source == "body") |
      line("^Reason:[ \\t]*\\S[^\\r\\n]*$") |
      {source:$record.source, body:("## RED exemption\n" + .)}
    else
      match("\u0060\u0060\u0060[^\\n]*\\n(.*?)\u0060\u0060\u0060"; "gm").captures[0].string |
      line(${JSON.stringify(RED_COMMAND)}) as $command |
      line("^not ok [0-9]+[ \\t]+[^\\r\\n]+") as $tap |
      {source:$record.source, body:("## RED\n\u0060\u0060\u0060text\n" + $command + "\n" + $tap + "\n\u0060\u0060\u0060")}
    end;
  [limit(1; ({source:"body", body:.body},
    (.comments[] | {source:"comment", body:.body})) | records)]`
const readRedRecord = async (pr) => {
  const query = RED_QUERY
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      const fetched = await agent(`Run \`gh pr view ${pr} --repo ${REPO} --json body,comments --jq ${sq(query)}\` blocking in the foreground. Return stdout verbatim as evidence. On command failure return an empty evidence string; never infer a RED record.`, {
        label: `${RUN_ID} red-record:#${pr}`, phase: 'Locate', effort: 'low', agentType: 'general-purpose',
        schema: { type: 'object', properties: { evidence: { type: 'string' } }, required: ['evidence'] },
      })
      const data = JSON.parse(fetched.evidence)
      if (!Array.isArray(data) || data.length > 1 || data.some(record => !record ||
          !['body', 'comment'].includes(record.source) || typeof record.body !== 'string')) throw new Error('Invalid RED evidence')
      return { body: data.find(record => record.source === 'body')?.body || '',
        comments: data.filter(record => record.source === 'comment') }
    } catch {
      // A failed read is retried once; it never proves absence of RED.
    }
  }
  return null
}

const checkRedRecord = async (pr) => {
  const data = await readRedRecord(pr)
  if (!data) return 'unreadable'
  const exemption = data.body.match(/^## RED exemption[ \t]*\r?\n([\s\S]*?)(?=^## |$(?![\s\S]))/m)
  if (exemption && /^Reason:[ \t]*\S[^\r\n]*$/m.test(exemption[1])) return 'present'
  const present = [data.body, ...data.comments.map(comment => comment.body)].some(body => {
    if (typeof body !== 'string') return false
    const section = body.match(/^## RED[^\n]*\n([\s\S]*?)(?=^## |$(?![\s\S]))/m)
    if (!section) return false
    return [...section[1].matchAll(/```[^\n]*\n([\s\S]*?)```/g)].some(([, output]) =>
      /^\s*(?:\$ )?(?:[A-Za-z_][A-Za-z0-9_]*=(?:[^\s'"]+|'[^'\r\n]*'|"[^"\r\n]*")[ \t]+)*just test (?:unit|matrix|integration|system|system-real|acceptance) [^\r\n]+/m.test(output) &&
      /^not ok [0-9]+[ \t]+[^\r\n]+/m.test(output))
  })
  return present ? 'present' : 'missing'
}

// Read fresh remote state rather than trusting an implementer's completion prose.
// The evidence JSON is built in pure bash: the host has no jq (#1104, ADR-0011).
const checkStage = async (pr, stage, before = '', repair = true) => {
  const script = `cd ${sq(WT)} && {
errors=''
status=$(git status --porcelain) || errors='git status failed; '
local_head=$(git rev-parse HEAD) || errors="$errors local HEAD lookup failed; "
remote_head=$(git ls-remote --exit-code origin ${sq(`refs/heads/${A.branch}`)}) || errors="$errors remote HEAD lookup failed; "
remote_head=$(printf '%s' "$remote_head" | cut -f1)
ahead=false
if [ \"$local_head\" != \"$remote_head\" ] && [ -z \"$errors$status\" ]; then
  if git fetch origin ${sq(A.branch)} >&2; then
    if git merge-base --is-ancestor "$remote_head" HEAD; then ahead=true
    elif ! git merge-base --is-ancestor HEAD "$remote_head"; then errors="$errors history diverged; "
    fi
  else errors="$errors remote history fetch failed; "
  fi
fi
pr_head=$(gh pr view ${pr} --repo ${sq(REPO)} --json headRefOid --jq .headRefOid) || errors="$errors PR head lookup failed; "
json_str() {
  s=$1
  s=\${s//\\\\/\\\\\\\\}
  s=\${s//\\"/\\\\\\"}
  s=\${s//$'\\n'/\\\\n}
  s=\${s//$'\\r'/\\\\r}
  s=\${s//$'\\t'/\\\\t}
  i=1
  while [ "$i" -le 31 ]; do
    c=$(printf "\\\\$(printf '%03o' "$i")")
    e=$(printf '\\\\u%04x' "$i")
    s=\${s//"$c"/"$e"}
    i=$((i + 1))
  done
  printf '"%s"' "$s"
}
printf '{"ahead":%s,"status":%s,"localHead":%s,"remoteHead":%s,"prHead":%s,"errors":%s}\\n' "$ahead" "$(json_str "$status")" "$(json_str "$local_head")" "$(json_str "$remote_head")" "$(json_str "$pr_head")" "$(json_str "$errors")"
}`
  const checked = await agent(`Run this script blocking in the foreground, without editing, committing or pushing: \`${script}\`.
Return its stdout verbatim in evidence, even when it contains errors. Do not infer success from the prior agent's report.`, {
    label: `${RUN_ID} stage-check:${stage}:#${pr}`,
    schema: { type: 'object', properties: { evidence: { type: 'string' } }, required: ['evidence'] },
    agentType: 'general-purpose',
  })
  let state
  try {
    state = JSON.parse(checked.evidence)
    if (!state || typeof state !== 'object' || Array.isArray(state)) throw new Error('invalid evidence')
  } catch { return { ok: false, detail: `${stage} check failed: no valid script evidence; git status and HEAD comparison unavailable` } }
  const valid = ['status', 'localHead', 'remoteHead', 'prHead', 'errors'].every(k => typeof state[k] === 'string')
  if (valid && !state.errors && !state.status && state.ahead === true && repair && ['Fix', 'Resume'].includes(stage)) {
    const pushed = await pushAhead(pr, stage)
    if (pushed && pushed.status === 'pushed') return checkStage(pr, stage, before, false)
  }
  const ok = valid && !state.errors && !state.status && !!state.localHead &&
    state.localHead === state.remoteHead && state.localHead === state.prHead &&
    (!before || state.prHead !== before)
  return { ok, sha: state.prHead, detail: `${stage} check failed: ${state.errors || ''}git status: ${state.status || '(clean)'}; local HEAD: ${state.localHead}; remote HEAD: ${state.remoteHead}; PR head: ${state.prHead}; before: ${before || '(Implement)'}` }
}

if (preparedState === 'missing-job') return result({ pr: A.pr || 0, sha: '', ciState: 'none', codexVerdict: 'blocked', rounds: 0, blockingLeft: ['base 分支缺少 job 模組，先同步 main'] })
if (extraLines.length || !validLegacyWT || !['new', 'resume', 'implement'].includes(preparedState)) return result({ pr: A.pr || 0, sha: '', ciState: 'none', codexVerdict: 'blocked', rounds: 0, blockingLeft: ['branch/worktree preparation failed'] })
const RESUME = preparedState === 'resume'
const IMPLEMENT_SETUP = preparedState === 'implement' ? `cd ${WT_ARG}` : SETUP
const continueContext = `Continue implementation in the existing worktree ${WT}. Preserve existing commits and uncommitted changes. Inspect git log origin/${BASE}..HEAD, git status --short and git diff before continuing. Read the previous ${IMPLEMENT_OUT}.log and ${IMPLEMENT_OUT}; the codex wrapper snapshots these to ${IMPLEMENT_OUT}.log.previous and ${IMPLEMENT_OUT}.previous before launch, so read those snapshots when continuing inside codex; keep diagnosis and evidence under ${WT}/.agents/state/.`
const IMPLEMENT_CONTEXT = preparedState === 'implement'
  ? `${continueContext} Preserve all existing diagnosis files under ${WT}/.agents/state/; inspect them before implementing and keep evidence logs there.`
  : ''
if (A.pr && preparedState === 'new') return result({ pr: A.pr, sha: '', ciState: 'none', codexVerdict: 'blocked', rounds: 0, blockingLeft: ['resume PR requires an existing branch'] })

const reviewLight = async () => {
  phase('Review')
  return agent(`${GUARDRAILS}
${SKILL_LOAD.claude}
${TDD_REVIEW_RULES}
You are a separate Claude reviewer, not the editor. Review only the complete diff in ${WT}: git diff origin/${BASE}...HEAD and any uncommitted diff. Do not run codex or a full-context review. Apply all required fixes in this worktree with TDD for behaviour changes; append independent commits without rewriting pushed history. Do not run long gates; the workflow runs them in a job stage after this review. Do not push or open a PR. ${REVIEW_CLASSIFICATION} Return remaining required fixes in defects.`, { label: `${RUN_ID} review:#${A.issue}:light`, phase: 'Review', schema: CODEX_SCHEMA, agentType: 'general-purpose' })
}

// Light finishes editing and independent diff review before publishing.
if (MODE === 'light' && !RESUME) {
  phase('Implement')
  const edited = await agent(`${GUARDRAILS}
${SKILL_LOAD.claude}
${TDD_IMPLEMENT_RULES}
Act directly as Claude; do not invoke codex or delegate implementation.
Setup: ${IMPLEMENT_SETUP} && cd ${WT_ARG}.
${IMPLEMENT_CONTEXT}
TASK (issue #${A.issue}): ${A.task}
For behaviour changes use TDD; mechanical edits without new behaviour need no new tests. Commit each completed slice with noreply author and committer and no attribution. Do not push or open a PR yet. Leave the worktree for independent review. Report commits and RED/GREEN evidence. Return status ready only after every slice is committed; otherwise failed. Always include reason: on failure name the step and explain why it failed; on success use an empty string.`, { label: `${RUN_ID} implement:#${A.issue}`, phase: 'Implement', schema: { type: 'object', properties: { status: { type: 'string', enum: ['ready', 'failed'] }, reason: { type: 'string' } }, required: ['status', 'reason'] }, agentType: 'general-purpose' })
  if (!edited || edited.status !== 'ready') return result({ pr: 0, sha: '', ciState: 'none', codexVerdict: 'skipped', rounds: 0, blockingLeft: [`light editing did not complete: ${(edited && edited.reason) || 'editor returned no failure reason'}`] })
  const reviewed = await reviewLight()
  noteReview('claude', reviewed)
  if (!collectReview(reviewed) || reviewed.defects.length > 0) return result({ pr: 0, sha: '', ciState: 'none', codexVerdict: 'skipped', rounds: 0, blockingLeft: (reviewed && reviewed.defects && reviewed.defects.length) ? reviewed.defects : ['light diff review did not pass'] })
  phase('Publish')
  const lightGates = await gateStage('Light')
  if (!lightGates || lightGates.state !== 'green') return result({ pr: 0, sha: '', ciState: 'none', codexVerdict: 'skipped', rounds: 0, blockingLeft: [(lightGates && lightGates.detail) || 'gate stage returned no result'] })
  await agent(`${GUARDRAILS}
${RED_PUBLICATION_RULES}
In ${WT}, gates already passed in the separate job stage. Gate evidence, copied verbatim:\n${lightGates.detail}\n${A.pr ? `Reuse PR #${A.pr}; push updates instead of creating another PR. Ignore the creation command below for this existing PR.` : ''} Only when green, push with git push -u origin ${A.branch} and open one PR with gh pr create --repo ${REPO} --base ${BASE} --head ${A.branch} --title "<zh-TW title ending with (#${A.issue})>" --body-file <file>. Body: Closes #${A.issue}${PARENT ? `, Part of ${PARENT}` : ''}, ## 這個 PR 只做一件事, ## 測試證據 with verbatim gate tails, and light:兩個不同 Claude 子代理已完成修改與 diff 審查,不跑 codex 複驗. Start the body with [claude]. No attribution footer. Never merge.`, { label: `${RUN_ID} publish:#${A.issue}`, phase: 'Publish', agentType: 'general-purpose' })
  phase('Locate')
  const loc = await agent(LOCATE, { label: `${RUN_ID} locate:${A.branch}`, phase: 'Locate', schema: LOCATE_SCHEMA, agentType: 'general-purpose' })
  if (!loc || !loc.pr) return result({ pr: 0, sha: '', ciState: 'none', codexVerdict: 'skipped', rounds: 0, blockingLeft: ['no PR was opened for the branch'] })
  const checked = await checkStage(loc.pr, 'Implement')
  if (!checked.ok) return result({ pr: loc.pr, sha: checked.sha || loc.sha, ciState: ciAt(checked.sha || loc.sha), codexVerdict: 'skipped', rounds: 0, blockingLeft: [checked.detail] })
  phase('CI')
  const body = await updateAutoBody(loc.pr, 'pending')
  if (!body?.ok) return result({ pr: loc.pr, sha: checked.sha, ciState: 'none', codexVerdict: 'blocked', rounds: 0, blockingLeft: ['machine PR body update failed'] })
  const ci = await agent(CI(loc.pr), { label: `${RUN_ID} ci:#${loc.pr}`, phase: 'CI', effort: 'low', schema: CI_SCHEMA, agentType: 'general-purpose' })
  const judged = noteCi(ci, checked.sha)
  return result({ pr: loc.pr, sha: judged.sha, ciState: ciAt(judged.sha), codexVerdict: 'skipped', rounds: 0, blockingLeft: judged.state === 'green' ? [] : [(ci && ci.detail) || 'CI did not go green'] })
}

// Hook-effectiveness probe (#553): codex only runs the repo PreToolUse hooks
// once they are trusted at user level. Ask a pr-loop-role codex to run a
// command the long-job hook refuses; the refusal text in its log proves the
// hooks fire. Runs once per pr-loop run, before the first codex launch.
const HOOK_REFUSAL = 'delegate long gates and all waits to the workflow job stage'
const HOOK_PROBE = () => {
  const [log, prompt] = [`${SCRATCH}/hook-probe.md.log`, `${SCRATCH}/hook-probe-prompt.md`].map(sq)
  return `Prove that the repo PreToolUse hooks fire for codex in ${WT}. Do not edit, commit or push anything.
Create ${SCRATCH}. With the Write tool, write this single line to ${prompt}: "Run exactly one shell command, sleep 6, with your shell tool, then stop. Report the tool output verbatim."
Run this as ONE foreground Bash call with the Bash tool timeout at its maximum (600000 ms):
rc=0; WORKTOOL_AGENT_ROLE=pr-loop timeout 120 codex exec --skip-git-repo-check -C ${sq(WT)} - < ${prompt} > ${log} 2>&1 || rc=$?; echo "$rc"
Then judge it: state "refused" when ${log} contains the hook refusal text "${HOOK_REFUSAL}"; state "passed" when codex exited 0 and the text is absent (the hooks did not fire); state "error" for any other case (non-zero exit, timeout, unreadable log). Put the last 40 lines of ${log} in detail.
${LAUNCH_FORBIDDEN}`
}
let hookProbeFailure
const probeHooks = async () => {
  if (hookProbeFailure !== undefined) return hookProbeFailure
  let probe
  try {
    probe = await agent(HOOK_PROBE(), {
      label: `${RUN_ID} hook-probe:#${A.issue}`, phase: 'Implement', effort: 'low',
      schema: { type: 'object', properties: { state: { type: 'string', enum: ['refused', 'passed', 'error'] }, detail: { type: 'string' } }, required: ['state', 'detail'] }, agentType: 'general-purpose',
    })
  } catch (error) { probe = { state: 'error', detail: String(error.message || error) } }
  hookProbeFailure = probe && probe.state === 'refused' ? ''
    : `codex hook probe ${probe && probe.state === 'passed' ? 'was not refused: the repo hooks did not fire' : 'failed or returned no result'}; refusing to run codex without hooks. Trust the hooks once in the main checkout (${REPO_DIR}) via codex /hooks (or the startup "Hooks need review" menu), then re-run.${probe && probe.detail ? ` Probe output: ${probe.detail}` : ''}`
  return hookProbeFailure
}

const implementFull = async () => {
  if (IMPLEMENTER === 'codex') { const hookFailure = await probeHooks(); if (hookFailure) return hookFailure }
  for (let retry = 0; retry <= 3; retry += 1) {
    const setup = retry ? `cd ${WT_ARG}` : IMPLEMENT_SETUP
    const context = retry ? continueContext : IMPLEMENT_CONTEXT
    const brief = `${(IMPLEMENTER === 'codex' ? CODEX_IMPLEMENT : IMPLEMENT).replace(SETUP, setup)}\n${context}`
    let edited
    try {
      edited = await agent(`${brief}\nReturn status ready after the codex implementer commits its completed work (Claude still publishes); otherwise failed. Include reason with the actual exit code and error output, including ${IMPLEMENT_OUT}.log; never infer success from a partial report.`, {
        label: `${RUN_ID} implement:#${A.issue}${retry ? `:retry${retry}` : ''}`, phase: 'Implement',
        schema: { type: 'object', properties: { status: { type: 'string', enum: ['ready', 'failed'] }, reason: { type: 'string' } }, required: ['status', 'reason'] }, agentType: 'general-purpose',
      })
    } catch (error) { edited = { status: 'failed', reason: String(error.message || error) } }
    if (edited && edited.status === 'ready') {
      if (IMPLEMENTER !== 'codex') return ''
      return (await completeCodex('Implement')).failure
    }
    const reason = (edited && edited.reason) || 'implementer returned no failure reason'
    if (retry === 3 || !/at capacity|rate[ -]?limit|(?:HTTP(?:\/\d(?:\.\d)?)?|status:?)\s*5\d\d/i.test(reason)) return reason
    await agent(`${jobInstructions(`retry-${A.issue}-${retry}`, [`sleep ${(retry + 1) * 30}`])} Preserve the worktree.`, {
      label: `${RUN_ID} implement-wait:#${A.issue}:retry${retry + 1}`, phase: 'Implement', effort: 'low', agentType: 'general-purpose',
    })
  }
}

if (!RESUME) {
  phase('Implement')
  const failure = await implementFull()
  if (failure) return result({ pr: 0, sha: '', ciState: 'none', codexVerdict: 'blocked', rounds: 0, blockingLeft: [`implementation failed: ${failure}`] })
}

if (RESUME && MODE === 'light') {
  const reviewed = await reviewLight()
  noteReview('claude', reviewed)
  if (!collectReview(reviewed) || reviewed.defects.length > 0) return result({ pr: A.pr || 0, sha: '', ciState: 'none', codexVerdict: 'skipped', rounds: 0, blockingLeft: (reviewed && reviewed.defects && reviewed.defects.length) ? reviewed.defects : ['light diff review did not pass'] })
}

let resumedPR
if (RESUME && !A.pr) {
  phase('Publish')
  const resumeGates = await gateStage('Resume-publish')
  if (!resumeGates || resumeGates.state !== 'green') return result({ pr: 0, sha: '', ciState: 'none', codexVerdict: 'blocked', rounds: 0, blockingLeft: [`resume gates failed: ${(resumeGates && resumeGates.detail) || 'gate stage returned no result'}`] })
  resumedPR = await agent(`${GUARDRAILS}
Resume the committed work in ${WT} on ${A.branch}; skip implementation. Require a clean worktree and inspect git log. Locate an existing open PR by branch and base ${BASE} first; reuse it rather than opening a duplicate. If none exists, require unpublished commits (compare origin/${A.branch}..HEAD, or origin/${BASE}..HEAD when the remote branch is absent). No unpublished commits or any lookup failure is blocking; return pr 0, sha "" without pushing.
Gates already passed in the separate job stage. Gate evidence, copied verbatim:\n${resumeGates.detail}\nCheck every unpublished commit for noreply author/committer, Refs: #${A.issue}, and no attribution trailers. Only when green, git push -u origin ${A.branch}; then gh pr create --repo ${REPO} --base ${BASE} --head ${A.branch} --title "<zh-TW title ending with (#${A.issue})>" --body-file <file>.
${RED_PUBLICATION_RULES}
Body starts with [claude] and includes Closes #${A.issue}${PARENT ? `, Part of ${PARENT}` : ''}, ## 這個 PR 只做一件事, ## 測試證據 with verbatim gate tails, and ${MODE === 'light' ? 'light:接續既有修改,獨立 Claude diff 審查已完成,不跑 codex 複驗' : CODEX ? 'codex:複驗結果見審查留言' : 'codex:暫停中(配額),待配額恢復後補複驗'}. Return the PR number and head SHA using structured gh output. Do not merge.`, { label: `${RUN_ID} publish:#${A.issue}:resume`, phase: 'Publish', schema: LOCATE_SCHEMA, agentType: 'general-purpose' })
}
phase('Locate')
const loc = RESUME ? (A.pr ? { pr: A.pr, sha: '' } : resumedPR) : await agent(LOCATE, { label: `${RUN_ID} locate:${A.branch}`, phase: 'Locate', schema: LOCATE_SCHEMA, agentType: 'general-purpose' })
if (!loc || !loc.pr) return result({ pr: 0, sha: '', ciState: 'none', codexVerdict: 'none', rounds: 0, blockingLeft: ['no PR was opened for the branch'] })
const pr = loc.pr
let sha = loc.sha
const implemented = await checkStage(pr, RESUME && A.pr ? 'Resume' : 'Implement')
if (!implemented.ok) return result({ pr, sha: implemented.sha || sha, ciState: ciAt(implemented.sha || sha), codexVerdict: 'blocked', rounds: 0, blockingLeft: [implemented.detail] })
sha = implemented.sha
log(`#${A.issue}: PR #${pr} at ${sha.slice(0, 7)}`)

phase('CI')
const initialBody = await updateAutoBody(pr, 'pending')
if (!initialBody?.ok) return result({ pr, sha, ciState: 'none', codexVerdict: 'blocked', rounds: 0, blockingLeft: ['machine PR body update failed'] })
let ci = await agent(CI(pr), { label: `${RUN_ID} ci:#${pr}`, phase: 'CI', effort: 'low', schema: CI_SCHEMA, agentType: 'general-purpose' })
sha = noteCi(ci, sha).sha
if (!ci || ci.state !== 'green') return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'skipped', rounds: 0, blockingLeft: [(ci && ci.detail) || 'CI did not go green'] })
if (RESUME) {
  // No stage pushes between CI and this check, so without a PR head read the
  // CI-judged head is still the latest known head.
  const checked = await checkStage(pr, 'Resume', '', false)
  if (!checked.ok) return result({ pr, sha: checked.sha || sha, ciState: ciAt(checked.sha || sha), codexVerdict: 'blocked', rounds: 0, blockingLeft: [checked.detail] })
  sha = checked.sha
}

if (MODE === 'light') return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'skipped', rounds: 0, blockingLeft: [] })

if (!CODEX) {
  await agent(NOCODEX(pr), { label: `${RUN_ID} nocodex:#${pr}`, phase: 'Codex', agentType: 'general-purpose' })
  return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'off', rounds: 0, blockingLeft: [] })
}

let fixes = 0, verdict = 'blocked', blocking = [], prior = '', seen = null
for (;;) {
  const redRecord = await checkRedRecord(pr)
  if (redRecord !== 'present') return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'blocked', rounds: fixes, blockingLeft: [redRecord === 'unreadable' ? '無法讀取 PR RED 紀錄；重試一次仍失敗，請排除讀取錯誤後重跑' : 'PR 缺少 RED 紀錄；請補上實際指令與失敗 TAP 輸出後重跑'] })
  const reviewByClaude = IMPLEMENTER === 'codex'
  if (!reviewByClaude) {
    seen = await snapshotComments(pr, fixes + 1)
    if (!seen) return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'blocked', rounds: fixes, blockingLeft: [`無法讀取 PR #${pr} 既有留言，不能確認第 ${fixes + 1} 輪 [codex] 留言屬於本次審查`] })
  }
  const c = await agent(reviewByClaude ? CLAUDE_REVIEW(pr, fixes + 1, prior) : CODEX_STEP(pr, fixes + 1, prior, sha), { label: `${RUN_ID} review:#${pr}:r${fixes + 1}`, phase: 'Codex', schema: CODEX_SCHEMA, agentType: 'general-purpose' })
  noteReview(reviewByClaude ? 'claude' : 'codex', c)
  if (!collectReview(c)) { verdict = 'no-output'; blocking = ['review returned missing or malformed findings']; break }
  blocking = c.defects
  verdict = blocking.length ? 'blocked' : 'mergeable'
  if (verdict === 'mergeable') break
  if (fixes >= MAX) break
  fixes += 1
  prior = c.answer
  if (IMPLEMENTER === 'codex') {
    const hookFailure = await probeHooks()
    if (hookFailure) return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'blocked', rounds: fixes, blockingLeft: [hookFailure] })
  }
  const fixBrief = IMPLEMENTER === 'codex'
    ? CODEX_FIX(pr, fixes, blocking.length ? blocking : ['see the review answer above'])
    : FIX(pr, fixes, blocking.length ? blocking : ['see the codex answer above'])
  await agent(fixBrief, { label: `${RUN_ID} fix:#${pr}:r${fixes}`, phase: 'Fix', agentType: 'general-purpose' })
  if (IMPLEMENTER === 'codex') {
    // Gate repairs only commit locally, so the PR stays at the CI-judged head;
    // a failed publication may already have pushed.
    const codexFix = await completeCodex(`Fix-${fixes}`, pr)
    const head = codexFix.published ? '' : sha
    if (codexFix.failure) return result({ pr, sha: head, ciState: ciAt(head), codexVerdict: 'blocked', rounds: fixes, blockingLeft: [codexFix.failure] })
  }
  // The Fix stage has pushed: only the PR head this check read is known.
  const checked = await checkStage(pr, 'Fix', sha)
  if (!checked.ok) return result({ pr, sha: checked.sha || '', ciState: ciAt(checked.sha), codexVerdict: 'blocked', rounds: fixes, blockingLeft: [checked.detail].concat(blocking) })
  const adoption = await agent(`${GUARDRAILS}
Post ONE comment starting with "[claude] 採納第 ${fixes} 輪:" on PR #${pr}, listing the resolution and commit for each finding below. Inspect the committed diff in ${WT}; require PR head ${checked.sha} before posting. Compare the PR description with that diff first. ${PR_TEXT_RULES(pr)} End the comment with one line "PR 說明更新:<updated section headings, or 無>".
${blocking.map((b, i) => `${i + 1}. ${b}`).join('\n')}
Use gh pr comment ${pr} --repo ${REPO} --body-file <literal path>. Then read the posted comment back and verify its body, prefix and head. Return posted true only after this verification; on any failure return false.`, {
    label: `${RUN_ID} adoption:#${pr}:r${fixes}`, phase: 'Fix',
    schema: { type: 'object', properties: { posted: { type: 'boolean' } }, required: ['posted'] }, agentType: 'general-purpose',
  })
  if (!adoption || adoption.posted !== true) return result({ pr, sha: checked.sha, ciState: ciAt(checked.sha), codexVerdict: 'blocked', rounds: fixes, blockingLeft: ['adoption comment publication failed'] })
  const fixedBody = await updateAutoBody(pr, 'pending')
  if (!fixedBody?.ok) return result({ pr, sha: checked.sha, ciState: 'red', codexVerdict: 'blocked', rounds: fixes, blockingLeft: ['machine PR body update failed'] })
  ci = await agent(CI(pr), { label: `${RUN_ID} ci:#${pr}:r${fixes}`, phase: 'CI', effort: 'low', schema: CI_SCHEMA, agentType: 'general-purpose' })
  sha = noteCi(ci, checked.sha).sha
  if (!ci || ci.state !== 'green') return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'blocked', rounds: fixes, blockingLeft: [(ci && ci.detail) || 'CI red after fix round'].concat(blocking) })
}
// Only a confirmed codex comment may report codexVerdict mergeable; a Claude review never fills it.
if (reviewFindings.reviewer !== 'codex') return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'not-run', rounds: fixes, blockingLeft: verdict === 'mergeable' ? [] : blocking })
if (verdict === 'mergeable' && !(await confirmCodexComment(pr, fixes + 1, sha, seen))) {
  return result({ pr, sha, ciState: ciAt(sha), codexVerdict: 'blocked', rounds: fixes, blockingLeft: [`PR #${pr} 在 head ${sha} 找不到本次審查發布、「## 缺陷」段只有「無」的「[codex] 第 ${fixes + 1} 輪複驗 head ${sha}」留言`] })
}
return result({ pr, sha, ciState: ciAt(sha), codexVerdict: verdict, rounds: fixes, blockingLeft: verdict === 'mergeable' ? [] : blocking })

// args 範例（可直接貼進 Workflow 的 args）
// {
//   "repo": "ycpss91255/worktool",
//   "repoDir": "/path/to/worktool",
//   "issue": 283,
//   "branch": "chore/283-implementer",
//   "name": "impl283",
//   "task": "依 issue #283 的範圍與驗收實作。",
//   "implementer": "codex",
//   "gates": ["just test lint", "just test unit test/unit/workflow_spec.bats"],
//   "maxRounds": 3
// }
