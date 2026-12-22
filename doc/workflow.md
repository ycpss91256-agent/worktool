# Workflow 範本(`.claude/workflows/`)

worktool 的 sub-issue 都用同一條迴圈交付:**實作(TDD)-> CI -> 另一方複驗 -> 修正 -> 再複驗**。
`mode: "full"` 為預設，codex 實作、Claude 審查；也可切成 Claude 實作、codex 審查。CI 綠且審查方判定可合併後，才由主迴圈合併(一次一個 PR、merge commit、保留各 agent 的 commit)。
這條迴圈寫成兩個可重用的 Claude Code Workflow 腳本,不再每次臨時寫;查資料另有 `research-verify.js`。

| 檔案 | 用途 | 何時用 |
|------|------|--------|
| `pr-loop.js` | 一個 sub-issue -> 一個 PR,推到「CI 綠 + codex 可合併」 | 每一個 sub-issue；機械式小修改用 light |
| `milestone-fanout.js` | 多個**彼此獨立**的 sub-issue 各自跑一遍 `pr-loop`(pipeline,誰先好誰先回報) | milestone 開工、一波獨立的 sub-issue |
| `research-verify.js` | 找資料:agy(gemini)查,codex 逐條開來源核對、claude 抽查與整合,結論留言在 issue | 任何需要查證的設計問題(見下方「research-verify」) |

## 主迴圈的 Codex 派工限制（#366）

`enforce_codex_via_workflow.sh` 在 Claude 與 Codex 的 PreToolUse Bash 註冊。
#364（PR #369）已合併，提供 base 分支支援；本 hook 隨設定載入立即啟用。
主 session 直接派 Codex 實作（含 `bash run.sh`、巢狀或 sourced 包裝腳本）會拒絕，
並提示改走 pr-loop／milestone-fanout。

身分依據是 [Claude Code hook 輸入契約](https://code.claude.com/docs/en/hooks#common-input-fields)：
子 agent 的工具呼叫帶 `agent_id`，主 session 沒有。依 PR #372 收尾決議，
任何非空字串 `agent_id` 都放行，包含一般子 agent 與 Workflow agent；
不靠 `agent_type`、環境標記或 transcript 格式判斷。空值或錯誤型別不構成例外。
測試 fixture 依 2026-10-02 查閱的官方文件欄位建立，並非擷取實際執行輸入。

主 session 的唯讀例外只接受字面 `codex exec --sandbox read-only`（含 `e`、`-s` 等形式）。
Codex 呼叫的未知選項與 sandbox 覆寫仍拒絕。
依 #384，指令文字（含 heredoc 與 `bash -c` 字串）提到 codex 時，才對 shell 展開、
eval／xargs、不透明 launcher、非 shell 直譯器與不可讀包裝腳本採封閉拒絕。
未提到 codex 的 awk、jq、python、背景 launcher、xargs、just 與 docker 日常指令放行。
包裝腳本只讀取不執行，仍遞迴檢查 `bash <路徑>`、`./x.sh` 與 launcher 後的腳本；
`bash -c` 檢查字串內容，不把 `-c` 當檔案路徑。靜態遞迴檢查上限為 16 層。
依 #1052，讀取包裝腳本時略過 shell 註解（位於字首、不在引號或命令替換內的 `#` 到行尾），
註解裡的路徑、撇號與反引號文字不再被當成啟動指令；Codex 原始文字計數仍包含註解。
未被結構化檢查核對的 Codex 原始文字會觸發拒絕，單純提到 Codex 也可能被擋。
僅透過 PATH 解析的自訂執行檔、自訂 just recipe、編碼或執行時才組出的呼叫不在靜態檢查範圍；
此 hook 是合作 agent 的規則護欄，不是作業系統 sandbox，也不驗證 agent 身分真偽。

## 呼叫方式

從任何 cwd 以 `scriptPath` 呼叫(不需要把腳本裝進 session 的專案目錄):

```text
Workflow({ scriptPath: "/path/to/worktool/.claude/workflows/pr-loop.js", args: {
  repo: "ycpss91255/worktool",
  repoDir: "/path/to/worktool",
  issue: 150,
  branch: "m3/150-bench",
  name: "bench",
  runTag: "issue150-attempt1",
  parent: "#5",
  mode: "full",
  implementer: "codex",
  codex: "on",
  maxRounds: 3,
  task: "<要做什麼、驗收標準、檔案、測試;越具體越好>"
} })
```

## pr-loop 的 args

| 參數 | 必要 | 說明 |
|------|------|------|
| `repo` | 是 | `owner/name`;所有 gh 指令都帶 `--repo` |
| `issue` | 是 | 這個 PR 關閉的**唯一** sub-issue(PR 描述會有 `Closes #N`) |
| `branch` | 是 | 從 `origin/<base>` 開的分支名；本機分支已存在時接續，依工作區、前次實作結果、commit 與 PR 狀態決定是否進入實作 |
| `pr` | 否 | 接續用的既有 PR 正整數編號；實作完成且乾淨時直接進入 CI 與獨立審查；中斷時接續實作並重用 PR |
| `base` | 否 | PR 目標分支，預設 `main` |
| `name` | 是 | worktree 名稱(`../.worktree/<name>`);各 PR 各自的 worktree,不互相干擾 |
| `task` | 是 | 交給實作 agent 的完整任務描述 |
| `runTag` | 是 | 呼叫端提供的唯一 run 標記；英數開頭，只含英數、底線或連字號。新 run（含以 `pr` 接續同一 worktree）必須換值，resume 同一 run 沿用原值；缺少或格式錯誤會在任何代理呼叫前拒絕 |
| `gates` | 否 | 字串代表一整條 shell 指令（逗號保留）；多條指令用字串陣列，例如 `["just test lint", "just test changed"]`。傳入時完整取代預設推送前 gate，呼叫者須自行包含 `just test lint`；僅省略時採用預設：full 與 light 都是 `just test lint` 與改到的 spec（推送前本機 gate 的定義見 [ADR-0014](adr/0014-local-tests-changed-only.md) 決策 2）；`just test changed` 是選用指令，需要時以 `gates` 明確指定；不得用它要求本機跑整個 tier |
| `mode` | 否 | `full`（預設）或 `light`；其他值直接 throw。light 固定由 Claude 修改與另一個 Claude 子代理審查，不呼叫 codex |
| `implementer` | 否 | `codex`(預設)或 `claude`;實作與 Fix 由這一方執行，Review 永遠由另一方執行 |
| `codex` | 否 | 只接受 `on`(預設)/ `off`(配額暫停:改在 PR 留 `[claude]` 註記,不冒充 codex);其他值直接報錯 |
| `maxRounds` | 否 | 允許的 Fix 輪數(非負整數,預設 3;`0` = 只複驗一次、不修);用完就回報 `blockingLeft` 交主迴圈處理 |
| `parent` | 否 | PR 描述的 `Part of` 參照(例如 `#5`) |
| `repoDir` | 是 | 本機 main checkout 路徑(不預設,換機器就換值);worktree 在 `$(dirname <repoDir>)/.worktree/<name>`、暫存檔在 `$(dirname <repoDir>)/.worktree/.scratch/<name>` |

`pr-loop` 以 `base` 指定 milestone 驗收分支（例如 `m3/5-acceptance`）時，CI 同樣適用；
此為既有分支的相容能力。子功能 PR 依 ADR-0024 合併到 main，新流程的驗收 PR
差異只保留人類審查清單及必要證據。
`ci.yml` 的 PR base 篩選接受 `main` 與 `m*/*-acceptance`，所有既有 CI gates 與
`ci-passed` 彙總照常執行；push 觸發仍限 `main`。`verify-all` 仍依 PR 的
`milestone-gate` 標籤決定是否執行，不因 base 是驗收分支而自動啟用。

## 既有分支接續

本機 `branch` 已存在時自動接續，不需額外 mode 旗標。worktree 不存在時，以 `git worktree add <worktree> <branch>` 重建；若目錄已刪除但登錄仍在，只移除該路徑的殘留登錄再重建，不清理其他 worktree。已存在時確認它屬於此 repo 且位於指定分支，錯誤不覆寫。
若預設的新路徑不存在，而該分支仍登錄在舊 `worktree/` 下且目錄存在，續跑會沿用該工作樹。Workflow 暫存檔仍放在 `.worktree/.scratch/`。
Locate 先檢查指定 worktree：工作目錄不乾淨時，一律判為 `implement`，在原 worktree 接續實作。只有 codex 實作路徑額外檢查 `.scratch/<name>/implement.rc` 非 `0` 或 `.scratch/<name>/implement.md` 不存在／為空；這些完成檔由 codex 前景啟動指令寫入，light、Claude 實作與 `codex: "off"` 的 Claude 路徑不以它們判斷完成狀態。brief 要求檢查 `git log origin/<base>..HEAD`、`git status --short`、`git diff`、前次報告與 `implement.md.log`，保留既有 commit、未提交修改與 `.agents/state/` 的診斷及測試證據。codex 啟動前以 `.previous` 副本保存前次報告、rc 與 log，供實作方在新輸出覆寫原檔後繼續閱讀。
codex 實作與 Fix 的啟動方式固定（#453）：每次一個前景 Bash 呼叫（Bash 工具 timeout 設最大值）、路徑全部寫成字面值，
`rc=0; WORKTOOL_AGENT_ROLE=pr-loop timeout 570 codex exec --skip-git-repo-check -C <worktree> -o <scratch>/<stem>.md - < <scratch>/<stem>-prompt.md > <scratch>/<stem>.md.log 2>&1 || rc=$?; echo "$rc" > <scratch>/<stem>.rc`；
rc 為 124 表示 session 未完成，從 log 第一行 `session id:` 取得 id，以 `codex exec resume <id>` 在 worktree 內接續同一個 session（輸出附加到同一份 log），
最多接續 25 次，仍未完成或讀不到 session id 即失敗並回報，不重新從頭啟動。
禁止 `setsid`、`nohup`、`disown`、結尾 `&`、`run_in_background`、`bash -c` 包裝與先寫 run script 再執行。
所有 pr-loop 的 codex exec（包括 resume 與複驗）都帶 `WORKTOOL_AGENT_ROLE=pr-loop`。

codex hook 生效探針（#553）：codex 只有在 repo 的 `.codex/hooks.json` hook 於使用者層級被信任後才會執行 PreToolUse hook；未信任時所有 codex 守門（主 checkout 唯讀、milestone gate、round 上限、無署名、長 job timeout）靜默失效。
因此 codex 實作者（`implementer: "codex"`）在每次 pr-loop 執行中、第一次啟動 codex 之前（實作，或接續 run 的第一輪 Fix），先跑一次探針：以 `WORKTOOL_AGENT_ROLE=pr-loop timeout 120 codex exec` 在同一個 worktree 要求執行 `sleep 6`，該指令在 pr-loop 角色下會被 `enforce_long_job_timeout.sh` 拒絕。log 出現拒絕訊息才算 hook 生效，繼續實作。
沒有被拒絕（hook 未生效）、探針出錯、逾時或沒有結果，一律 fail closed：不啟動實作，回傳 `codexVerdict: "blocked"`，`blockingLeft` 說明請維護者在主 checkout 以 codex `/hooks`（或啟動時的「Hooks need review」選單）信任 hook 後重跑。
信任是一次性的人工步驟，pr-loop 不寫 `~/.codex`、也不使用 `--dangerously-bypass-hook-trust`。信任 key 以主 checkout 的 `hooks.json` 絕對路徑開頭（linked worktree 沿用主 checkout 的 hook 來源），所以搬移主 checkout 要重新信任；`hooks.json` 的項目（command、matcher、timeout）改變也要重新信任，只改 hook 腳本內容不需要。
`implementer: "claude"` 與 light 模式不跑探針；維護者自己啟動的 codex 不受影響。
實作 codex 只跑切片 spec 與 `just test lint`，完成後提交，不守長 gate、不等待、不發布。
prepare 階段先在目標 worktree 執行 `just dev job help`；缺少入口就回報「base 分支缺少 job 模組，先同步 main」，不進入實作或 gate。gate 與 CI 修復不得在 PR 分支補 job 模組或 hook 等 workflow 基礎設施，這類缺口必須回報 red，先同步 base。

workflow 另開低 effort gate stage，以 `just dev job start <name> -- <gate...>` 與 `just dev job wait <name> --max-seconds 540`
收集結果；每次 start／wait 都是獨立前景 Bash 呼叫，工具 timeout 設為 `600000` ms。
wait 回傳 `124` 代表仍在執行，以同一名稱再 wait，不重新 start，每個 job 最多六次 wait。
start 失敗、wait 回傳非 `0`／`124`，或六次仍為 `124` 時回報紅；只有成功退出 `0` 才算綠。
紅時只把失敗摘要交回 codex 修正，再跑 gate，綠後才由發布 stage 推送與開／更新 PR。
job 名稱由 `runTag`、階段名稱與腳本內遞增計數組成，不讀取時間或亂數；同一 run 重播時依固定順序產生相同名稱。
完整 log 留在 `.agents/state/job/<name>/log`，綠的結果尾段逐字交給發布 stage 作為測試證據。
CI 的本機 gate 與有 timeout 的 `gh pr checks --watch` 同樣走 job；一般未帶標記的獨立驗收 session
仍可跑 `just test accept-all`、`just test realbox` 與 `just test`（長工作仍遵守 timeout 規則）。見 ADR-0015。
resume 發布（分支已有 commit、還沒有 PR）、light 發布，以及本地 HEAD 領先遠端時的 push-check，都先跑同一種 gate stage，綠了才推送；gate 紅就停止，並在 `blockingLeft` 附上失敗摘要。push-check 的腳本只檢查狀態後推送，不再跑 gate。Claude 的 Fix 輪同樣以 job start／wait 執行 gate。沒有任何 stage 要求把 gate 當成一次前景呼叫跑完（#755）。
只有 CI checks job 的 wait 回傳 `1` 時，前景 wrapper 會輸出 `CI_CHECK_FAILED` 並交回控制；這不代表綠燈，CI agent 必須讀取失敗 log、以 TDD 修復、推送後重看 checks，修復上限維持兩輪。start 失敗、其他非 `0`／`124` 退出碼與六次 wait 耗盡仍直接回報紅；CI 本機 gate 與修復後 gate 的失敗規則不變。
指定既有 `branch` 與 `pr` 且實作已完成、工作區乾淨時，跳過實作與開 PR，直接進入 CI／審查迴圈；需要接續實作時仍重用指定 PR，不另開 PR。
CI 先確認 worktree 乾淨、分支與開啟中的 PR 相符、目標是 `base`。
本機若有未推送的修正，先跑 `gates`、核對 noreply 與 `Refs`，再推送並等待該 head 的 CI。
未傳 `pr` 且相對 `origin/<base>` 沒有新增 commit 時，以結構化查詢確認是否已有相同分支與 base 的開啟 PR；沒有 PR 就在原 worktree 進入實作，不另建分支或 worktree。保留 `.agents/state/` 的既有診斷，實作 brief 明確指出該目錄，要求先讀診斷並將測試證據留在其中。查詢失敗或回傳格式無效則停止。
有既有 commit、工作區乾淨（codex 實作另須前次 rc 不為非零且有非空實作報告）時，判為 `resume`，接續發布：先查相同分支與 base 的開啟 PR；有就重用。沒有 PR 時必須有本機未推送的 commit，先跑 gates、推送、開 PR，再進入原迴圈；沒有未推送 commit 或查詢失敗則停止。
CI 綠後再以腳本核對工作區乾淨、本機 HEAD、遠端分支與 PR head 相同，未通過就停止，不相信 CI agent 的完成敘述。
接續 light 模式先看工作區；工作區乾淨且有 commit 或 PR 時跳過實作，空分支且無 PR 或工作區不乾淨時先在原 worktree 實作。在發布或 CI 前仍由獨立 Claude 子代理審查完整 diff；只有有效審查的 `defects` 為空才能繼續；有缺陷或無有效結果就停止，忽略 reviewer 的 `verdict`。仍不跑 codex 複驗。
同步遠端只用 merge，不改寫已推送歷史；失敗就回報阻擋原因，不合併 PR。

## PR 上的 RED 紀錄（#607）

實作方在 GREEN 之前保存實際 RED 輸出至該 worktree 的
`.agents/state/red-evidence.md`，並在完成報告附上原文。發布階段將其逐字貼到
PR 說明或有自己 agent 前綴的 PR 留言；GREEN gate 尾段不能代替 RED。
紀錄使用 `## RED` 標題，下方的同一個 fenced code block 包含完整
`just test <tier> <spec> [--filter ...]` 指令與實際失敗的 `not ok <number> ...` TAP 行。
指令前可有 `$ ` 提示符與零個或多個 `NAME=value` 環境變數指派，例如
`WORKTOOL_STRESS=1 just test unit test/unit/example_spec.bats`。
`NAME` 須符合 `[A-Za-z_][A-Za-z0-9_]*`；值可為不含空白或引號的非空字串，
或以一對單引號／雙引號包住的簡單字串。任意文字前綴（如 `echo`），
以及 `env`、`sudo` 等包裝指令不接受；仍須有同一區塊內的失敗 TAP 行。
不能在 GREEN 後虛構或重編 RED 證據。

full 模式每輪獨立審查前，以 `gh pr view --json body,comments --jq ...` 在 gh 端篩選，
只擷取 `## RED` 或 `## RED exemption` 區段，最多傳回第一筆合格紀錄，
不傳送完整 body；傳輸量不隨留言數或 body 長度成長。RED 必須在同一 fenced block
具有上述指令與失敗 TAP 行；只保留第一個匹配的指令行與 TAP 行，各截取至 1024 字元，
組成一個 fenced block。豁免只從 PR 說明取出非空 `Reason:` 行，截取至 1024 字元。
回傳陣列保留說明與留言的來源區別；沒有合格紀錄時回傳空陣列。
說明或留言的 body 為 null 時視為空字串，不算讀取失敗；LF 與 CRLF 紀錄均可，
擷取出的證據統一使用 LF。
由 workflow 程式檢查 RED 紀錄。agent 錯誤、gh 失敗、非 JSON 或資料格式錯誤
會立即重讀一次；仍失敗時回報「無法讀取 PR RED 紀錄」，與缺少紀錄分開。
成功讀取但沒有有效紀錄時不重試，回報「PR 缺少 RED 紀錄」。
缺少紀錄或重讀失敗時，回傳 `codexVerdict: "blocked"` 與含 RED 的 `blockingLeft`，不啟動該輪審查，
也不會宣告 mergeable。補上原始證據後可接續同一 PR。
`milestone-fanout` 呼叫同一份 `pr-loop`，因此沿用此檢查。

沒有行為變更（例如純文件修正）的 PR，可在 **PR 說明**使用
`## RED exemption`，下一行寫 `Reason: <沒有行為變更的具體理由>`。
理由必須非空，不能只在留言宣告豁免；審查方仍須核對理由是否符合 diff。
此檢查確認紀錄存在，不驗證輸出真偽，也不取代審查方對 TDD 的判斷。

## PR 說明的機械段落

workflow 在推送後、等待 CI 前，以固定命令讀取
`gh pr view --json body,headRefOid,baseRefOid`，fetch base 與 head 物件，
用 `git log --reverse --format=%h %s <base>..<head>` 取得完整 commit 清單。
固定 Node 程式產生 `<!-- pr-loop:auto:start -->` 與
`<!-- pr-loop:auto:end -->` 之間的 head SHA、短 SHA 與 subject 清單，以及
`CI: pending`／`green`／`red`。標記必須各自獨佔一行（接受 LF 或 CRLF）；人寫文字與 commit subject 內的行內範例不算標記。
已有標記時只替換該段，標記外文字逐 byte 保留；
沒有標記時在原文後加兩個換行與整段內容，不改動原文。
只有單邊標記或順序錯誤時停止，避免覆蓋人寫文字。

命令將結果寫入 worktree 的 `.agents/state/pr-loop-body.md`，
先完成產檔，再用另一個 Bash 呼叫、以字面路徑的 `gh pr edit --body-file` 發布，
讓 PreToolUse hook 檢查本次將發布的檔案；內容相同時不 edit。
CI 內部修正並推送後也必須先執行同一固定命令，再等待 CI；
機械段落不由 agent 撰寫。workflow 結束前再以最終 CI 結論更新；
若成功結論造成 edit，會再等該版說明的 CI 並要求 head 相同。
發布呼叫完成 hook 檢查後、edit 前記錄既有 CI run ID，
排除產檔期間才出現的舊 run；最終等待不使用本機時鐘，只接受
不在既有清單、event 為 pull_request 且 head 相符的 `ci.yml` run，
先以 `gh run watch --exit-status` 確認該 run 成功，再確認 PR checks。
等待前後都用 `gh pr view --json headRefOid --jq .headRefOid` 讀取實際遠端 head；
任一次讀取失敗或與預期 SHA 不同都阻擋，不採信 agent 自報的 SHA。
最終 CI 固定命令仍透過既有 `just dev job start`／`wait` 收集結果，
避免 CI 等待超過單次 Bash 呼叫時限。
未觀察到新 run、查詢失敗或等待失敗都視為 red，不沿用同 SHA 的舊綠燈。
最後一次 CI 失敗或 head 改變時回報阻擋，機械結論改為 red；
機械更新失敗也阻擋，不宣告成功。

實作、發布、CI 修正與 Fix prompt 禁止在人寫內容放 commit 清單、head SHA、
推送狀態或「由 workflow 接手」等字句。PR 文字需要修正時使用
`gh pr edit --body-file` 並保留機械段落，不得為此建立空的 metadata commit。
審查仍把人寫內容與行為不符視為缺陷；機械段落由固定命令維護。

## 實作暫時性錯誤

full 模式的 implement 階段會讀取實作方的結構化完成狀態與失敗原因；codex 非零退出時，原因包含退出碼、報告與 `implement.md.log` 的錯誤輸出。遇到 `at capacity`、rate limit 或 HTTP 5xx（含 HTTP 版本格式）時，初次執行後最多再重試三次，分別由低 effort agent 透過 job start／wait 等待 30、60、90 秒，不直接執行前景長 sleep。每次都使用同一個 worktree、保留既有工作，不再次建立分支或 worktree，並附上接續 brief 與前次輸出。成功後繼續 Locate／CI；耗盡重試、非暫時性錯誤或沒有失敗原因時，停止並在 `blockingLeft` 回報原因，不進入 CI／審查。light 模式維持原有失敗回報，不套用 codex 重試。

## light 模式

機械式、只有幾行且沒有新行為的修改使用 `mode: "light"`；實質改寫使用 `full`。
light 不受 `implementer` 的選擇影響，也不因 `codex: "off"` 留配額暫停註記。

1. 一個 Claude 子代理在獨立 worktree 直接修改並 commit，不叫 codex 實作；有行為改變時仍依 TDD 逐片 RED→GREEN。
2. 另一個 Claude 子代理只看完整 diff，審查並套用必改，追加 commit；修改或審查未成功就停止，不發布。
3. 審查後由獨立的 job gate stage 執行 `just test lint` 與改到的 spec（`just test <tier> <spec> [--filter REGEX]`）；排除 CI-only 的 `test/system-real/` 與 `test/system/real_engine_spec.bats`，交由 CI 驗證，不跑 `just test changed` 或完整 tier；通過後才推送、開 PR。
4. 等 CI 全綠，失敗時在同一 worktree 修正並追加 commit、再推送；不跑 codex 複驗，也不 merge。

仍遵守一個 issue 一個 PR、noreply author 與 committer、無署名、不改寫已推送 commit。
修改失敗的結構化結果須帶 `reason`（失敗步驟與原因），workflow 會把它附在 `blockingLeft`；未提供原因時明確標示。發布並 Locate 後，同樣執行下述 Implement 完成檢查。

回傳沿用 full 的欄位，`rounds: 0`。新開的 light run 在準備階段之後的每個停止點都回 `codexVerdict: "skipped"`；接續（resume）時，light 審查未通過、CI 紅與正常結束回 `skipped`，resume gate 或 PR head 檢查失敗回 `blocked`，找不到 PR 回 `none`；兩者的準備階段失敗都回 `blocked`。diff 審查以 `reviewer: "claude"`、`reviewVerdict` 與 `reviews` 回報；以 `ciState` 與 `blockingLeft` 判斷是否完成。
例如上述呼叫只需把 `mode` 改為 `"light"`，並以 `gates` 指定此次修改的 lint 與 spec 指令。

## full 迴圈內容

1. **Implement**:agent 在自己的 worktree(`git worktree add -b <branch> <worktree 根>/<name> origin/main`;`<worktree 根>` 是 repoDir 同層的 `.worktree/`,由 workflow 先把路徑正規化成不含 `.`、`..`、重複或結尾斜線的絕對路徑,codex 的 `-C`、`-o` 才收得下,#1098)依 TDD 做:
   先寫測試看到 RED,再實作到 GREEN;每個 TDD 切片只在 Docker 內跑該 spec（`just test <tier> <spec...> [--filter REGEX]`）；
   push 前跑 `just test lint` 與改到的 spec（見 ADR-0014 決策 2）。本機不跑整個 tier；全部 tier 由 CI 執行；
   開 PR(zh-TW 描述:`Closes #N`、`Part of`、「這個 PR 只做一件事」、「測試證據」)。
   Locate 找到 PR 後，以腳本讀取 `git status --porcelain`、本地 HEAD、`git ls-remote` 的遠端分支 HEAD 與 PR head；工作區必須乾淨，三個 HEAD 必須相同。檢查失敗就以 `blockingLeft` 附上狀態與 HEAD 比較，不進入 CI。
2. **Locate**:agent 以 `gh pr list --head <branch>` 結構化回傳 PR 編號與 head SHA(不從自由文字猜)。
3. **CI**:agent 以 `gh pr checks --watch` 等到全綠;紅就讀 log 修正、再推(最多兩輪);仍紅就以 `ciState: red`、`codexVerdict: "skipped"` 結束,不進 codex;CI stage 沒有回傳結果時沒有任何 CI 判定,修復也可能已推送,以 `sha: ""`、`ciState: none`、`codexVerdict: "skipped"` 結束(#815)。
4. **Codex**:agent 把 **PR 描述 + 對應 issue + 完整 diff** 餵給 `codex exec`,逐項確認
   (一件事 / TDD 證據 / 自足 / 正確性與健壯性 / 文件一致 / 新問題),把 codex 原文以 `[codex]`
   貼到 PR,加一行 `[claude] double-check`(上下文是否完整、每項是否引用 diff 位置)與可重現指令。
   issue 本文的「## 範圍」段(擋 / 不擋 / 已知限制)由 shell 切出、逐字貼進 prompt,審查只把範圍內的具體問題列為缺陷;
   issue 沒有該段時 prompt 註明「issue 未定範圍」(#238;攔截型 issue 缺範圍段在建立時就會被 `enforce_scope_on_guard_issues` hook 擋下)。
   讀取 issue 失敗(`gh` 非零)不會被當成「未定範圍」:重試一次仍失敗就不跑 codex,以 `no-output` 結束本輪。
   第二輪起會把上一輪判定逐字附在 prompt 裡,要求逐項確認是否已修正。審查結構化回傳 `defects`（缺陷）、`limitations`（已知限制）、`suggestions`（改善建議）與原文 `answer`。
   文件、輸出或 PR 說明與行為不符（含過時的 PR 說明）、錯誤的說明或註解、錯誤退出碼、fail-open 路徑、
   只驗實作細節而驗不到保護行為的測試，以及未達成的 issue 預期，一律是缺陷，不得降級為限制或建議。
   環境或效能風險列為限制，其他可選改善列為建議；兩者不阻擋。此分類規則也適用 Claude 審查與 light diff 審查。
   workflow 只在有效審查的 `defects` 為空時判定 `mergeable`，忽略 reviewer 的 `verdict`；無輸出、分類欄位缺漏或格式錯誤時 `reviewVerdict` 是 `no-output`（codex 審查時 `codexVerdict` 也是 `no-output`，Claude 審查時是 `not-run`），停止且不修正。
5. **Fix**:`defects` 非空時（即使 reviewer 寫 `mergeable`），直接在同一次 workflow 進入既有 Fix 迴圈，不必重開或手動設定 `implement.rc`；agent 在同一 worktree 針對每個缺陷先補失敗測試再修,獨立 commit,
   push,PR 留言 `[claude] 採納第 N 輪:`;回到 CI -> Codex;最多 `maxRounds` 輪。
   Fix 輪的 commit 讓人寫的 PR 說明與實際行為不一致時，同一輪以 `gh pr edit --body-file` 更新受影響的段落，`<!-- pr-loop:auto:start -->` 到 `<!-- pr-loop:auto:end -->` 之間的機械段落原樣保留（#755）；採納留言最後一行 `PR 說明更新:` 列出改了哪些段落（沒有則寫「無」）。codex 實作的 Fix 輪不由 codex 改 PR 或留言，codex 的摘要也不交給其他 stage；發布 stage 與採納留言 stage 確認 head 後自行比對 PR 說明與 diff、更新過時段落，採納留言由採納 stage 依 diff 撰寫（#804）。
   Fix 結束也以同一腳本確認工作區乾淨、本地 HEAD 已推送且與 PR head 相同，並要求 PR head 與修正前不同；codex 與 Claude 路徑皆適用。任一檢查失敗就回報 `blocked`，`blockingLeft` 附上 git status、修正前後 HEAD 與遠端比較，不進入下一輪 CI／審查。
   已推送的 commit 不得 rebase、amend、reset 或 force push 改寫；只追加新 commit，需要同步 main 時用 merge。
6. 回傳 `{ issue, pr, sha, ciState, codexVerdict, reviewer, reviewVerdict, reviews, rounds, blockingLeft, limitations, suggestions }`，`blockingLeft` 列出剩餘缺陷；流程中止時列出失敗原因，Fix 檢查失敗與 Fix 後 CI 紅另附該輪缺陷。
   `ciState` 只描述回傳的 `sha`：最後一次 CI stage 判定的正是該 head 時，回該次的 `green` 或 `red`；還沒跑 CI，或該 head 沒有經過 CI 判定時回 `none`，例如 Fix 已推送但 Fix 檢查或採納留言失敗、接續時 CI 之後 PR head 又變動（#810）。
   可能推送的 stage 執行後沒有成功讀到 PR head 時，head 未知，回 `sha: ""` 與 `none`：codex Fix 的發布中止、Fix 檢查沒有有效證據（Fix 已可能推送），以及 CI stage 沒有回傳結果（沒有任何 CI 判定，修復也可能已推送）。codex Fix 的 gate 中止（gate 修復只在本地 commit，PR head 仍是 CI 判定過的 head）與接續檢查沒有有效證據（CI 與該檢查之間沒有 stage 推送）回 CI 判定過的 head 與該次的 `green` 或 `red`（#815）。
   `reviewer` 是最後一次審查的審查者（`claude`、`codex`，沒有審查時為 `none`），`reviewVerdict` 是該次審查的結論（`mergeable`、`blocked`、`no-output`，沒有審查時為 `none`），`reviews` 是審查次數，與只計 Fix 輪數的 `rounds` 分開（#755）。
   預設 `implementer: "codex"` 由 Claude 審查：審查迴圈正常結束時（審查通過、`maxRounds` 用完仍有缺陷，或審查回傳缺漏或格式錯誤的結果；最後一種的 `reviewVerdict` 是 `no-output`，`blockingLeft` 寫明原因，#784）`codexVerdict` 是 `not-run`，審查結論看 `reviewVerdict` 與 `blockingLeft`；RED 紀錄（每次審查前檢查，第一輪時還沒有任何審查）、Fix、採納留言或 Fix 後 CI 任一流程中止時回 `blocked`，與審查者無關（#769）。呼叫者依 `reviewer` 判斷是否仍需 codex 確認。
   `implementer: "claude"` 由 codex 審查：審查通過且下述留言確認成功回 `mergeable`；`maxRounds` 用完仍有缺陷回 `blocked`；審查回傳缺漏或格式錯誤回 `no-output`；RED 紀錄、留言快照、Fix、採納留言、Fix 後 CI 中止或留言確認失敗回 `blocked`（#804）。
   兩種審查者之外：準備、實作、resume gate 或 PR head 檢查失敗回 `blocked`，審查前 CI 紅回 `skipped`，full 模式實作後或接續後找不到 PR 回 `none`，`codex: "off"` 回 `off`。
   codex 審查時，`[codex] 第 N 輪複驗` 留言的第一行帶上審查的 head（`[codex] 第 N 輪複驗 head <sha>`），沒有缺陷時「## 缺陷」段只寫「無」、不用清單項目。每次 codex 審查前，workflow 先以 `gh pr view --json comments` 記下 PR 既有留言的 id，讀取失敗就回 `blocked`、不進入審查（#797）。回報 `codexVerdict: "mergeable"` 前，以 `gh pr view --json headRefOid,comments` 確認 PR head 仍是該 sha，且至少有一則 id 不在快照內、第一行（去掉結尾 `\r`）與上述格式完全相同的留言；每則這樣的留言都要恰有一個「## 缺陷」段，段內（在 workflow 自己附上、以 `[claude] ` 開頭的第一行之前）去掉空白與空行後只剩「無」一行（#807）。舊 run 留下的同 head 留言、只有前綴相同的 head、缺陷段有任何其他內容（清單項目或段落文字）或缺少「## 缺陷」段的留言都不算；讀取失敗或找不到就回 `blocked`。
   `limitations` 與 `suggestions` 累積各輪有效審查的內容並去重，包含 Fix 後或流程失敗的回傳；
   `limitations` 提供呼叫者寫入 PR 說明的「已知限制」段落，workflow 只機械更新下述標記段落，不改寫人寫內容。**不 merge PR**:PR 合併順序與衝突由主迴圈處理。

## milestone-fanout

用途：讓多個彼此獨立的 sub-issue 各跑一遍 `pr-loop`。每批最多 `concurrency` 個 `pr-loop` 子 workflow 並行（預設 10）；一批結束才開始下一批。`concurrency` 限制同時進行的實作工作數；CPU 閘門（#279／#288）另外限制同時執行的測試容器數；上限依主機容量推算（`max(2, min(nproc / 4, MemTotal GiB / 4))`，下限 2，可用 `CPU_GATE_CONTAINERS_LIMIT` 覆寫，#1100）。每個結果完成後都會寫入 log，workflow 本身不 merge。

| 參數 | 必要 | 說明 |
|------|------|------|
| `repo` | 是 | `owner/name`;轉傳給每個 `pr-loop` |
| `repoDir` | 是 | 本機 checkout 的絕對路徑 |
| `runTag` | 是 | 本次 fanout 的唯一 run 標記，格式與 `pr-loop` 相同；原樣轉傳各子 workflow。新 run 換值，resume 沿用原值 |
| `items` | 是 | 非空陣列；每項必須有 `issue`、`branch`、`name`、`task`；`pr` 為可選接續 PR 編號，與既有 `branch` 一起轉傳；`gates` 若有指定就原樣轉傳，省略時由 `pr-loop` 依 mode 選擇預設 gate |
| `mode` | 否 | `full`（預設）或 `light`；轉傳給每個 `pr-loop` |
| `implementer` | 否 | `codex`(預設)或 `claude`;轉傳給每個 `pr-loop` |
| `parent` | 否 | 每個 PR 的 `Part of` 參照 |
| `codex` | 否 | `on`(預設)或 `off` |
| `maxRounds` | 否 | 每個 PR 的 Fix 輪數上限，預設 3 |
| `concurrency` | 否 | 每批實作工作數上限，正整數，預設 10；非法值 throw，不啟動子 workflow |

args 範例：

```json
{
  "repo": "ycpss91255/worktool",
  "repoDir": "/path/to/worktool",
  "parent": "#280",
  "runTag": "milestone280-wave1",
  "implementer": "codex",
  "maxRounds": 3,
  "concurrency": 4,
  "items": [
    { "issue": 281, "branch": "feat/281-a", "name": "impl281", "task": "完成 issue #281。" },
    { "issue": 282, "branch": "feat/282-b", "name": "impl282", "task": "完成 issue #282。" }
  ]
}
```

## milestone 驗收 PR 交出前檢查清單

交給維護者驗收前，agent 必須逐項完成並在 PR 說明附上證據：

- [ ] 驗收 PR 已貼 `milestone-gate`，目前 head 的 CI 全部成功，包含兩種架構的 `verify-all` 與彙總 `ci-passed`；附上成功 run 的連結。CI 的 `verify-all` 實跑 `just test accept-all`，只涵蓋非實機項目，不含需要 `--allow-real-box` 的第 5 節。普通 PR 不要求這個 job。
- [ ] milestone 每個目標都對應至少一個從使用者實際入口出發的測試或驗收項目；在 PR 說明列出目標對照表，每列填入可查證的測試位置、驗收編號與輸出或 CI 連結。入口應是使用者會啟動的命令或操作，例如 setup 寫出的命令或正在執行的 Ghostty；只驗腳本接線或 stub 成功，不能當作目標已達成的證據。
- [ ] 第 5 節實機項目中，agent 能在 host 上安全執行、有備份與還原流程的項目，交出前先跑一次並貼出輸出與還原結果。無法安全執行的項目，列出原因與待維護者實跑的命令，不宣稱通過。

目標對照表統一使用[交出 milestone 驗收 PR](#交出-milestone-驗收-pr) 的範本；PR 說明與就緒留言使用相同格式。

這份清單是交出前的責任；就緒留言的自動檢查另由 #365 處理。milestone 驗收 PR 的合併仍須維護者在該 PR 留下核准紀錄。

### CI job 驗收追蹤(#363)

`verify-all` 在 amd64 與 arm64 的原生 runner 各自建置 `dockerfile/Dockerfile.ghostty`，再接上 `dockerfile/Dockerfile.verify` 的階段 補齊 Docker CLI、GitHub CLI、jq、just 與 time，並從該架構的測試映像複用鎖定版 distrobox。兩個入口各自建置並清理本輪映像與專屬 builder。內層測試透過預建旗標沿用外層映像。CI 先執行 `just test verify-env`，對 bind mount 的 uid 1001 checkout 實跑 `git ls-files` 與必要工具；容器入口只將目前工作目錄加入 Git `safe.directory`，不信任任意 repository。驗收容器內的 Ghostty 是 integration 使用的真實工具；不得以 stub 或略過檢查替代。CI 與本機都以 `just test verify-all` 啟動此容器（#1097）：容器掛載 runner 的 Docker socket，checkout 在容器內外使用相同絕對路徑，讓 `just test accept-all` 啟動的 Docker gate 讀到同一份程式碼；從 linked worktree 執行時另以唯讀掛載 Git common dir；`GH_TOKEN` 傳入容器供唯讀證據查詢。仍不執行第 5 節，`ci-passed` 仍只在 `milestone-gate` PR 要求兩種架構的 `verify-all` 成功。

#363 的最終驗收須在新 milestone 驗收 PR 的固定 head 實跑，附上同一次 CI run 中兩種架構的 `verify-all` 成功證據及必要驗收結果。原 #157 的 F1 修正早於該 job 首次執行，沒有取得 F1 的 CI RED；歷史上實際取得的是缺少 Ghostty 與舊版 `gh` 的環境失敗，見 #363 討論。證據齊全前，CI 變更 PR 使用 `Refs #363`，#363 保持開啟。普通 PR 的 `verify-all` 為 skipped、本機 spec 通過或 workflow 接線正確，都不能代替固定 head 的真實驗收。

## research-verify

暫存目錄以本次經驗證的 16 位十六進位 nonce 區分；resume 重用本次 nonce。同一 issue 的並行執行各自保存與讀取研究、驗證、log 及留言中間檔，互不覆蓋。

維護者規則:找資料一律用 agy(gemini)查,由 claude 與 codex 做驗證(#220)。`args` = `{ repo, repoDir, issue, question, context?, sources?, timeoutMin? }`:

| 參數 | 必要 | 說明 |
|------|------|------|
| `repo` | 是 | `owner/name`(只允許英數、`.`、`_`、`-`);gh 一律帶 `--repo` |
| `repoDir` | 是 | 本機 main checkout 的絕對路徑(可含空白,不可含控制字元或反引號);prompt 與原始輸出放在 `$(dirname <repoDir>)/.worktree/.scratch/research-<issue>-<nonce>/` |
| `issue` | 是 | 正整數;結論與研究明細以一則或多則留言貼到這個 issue |
| `question` | 是 | 研究問題 |
| `context` | 否 | 背景說明,agy 與兩個驗證者都會拿到 |
| `sources` | 否 | 本機一手資料路徑陣列(例如鎖定版原始碼),給 claude 與 codex 驗證時直接讀 |
| `timeoutMin` | 否 | agy `--print-timeout` 分鐘數(正整數,預設 15);外層再包 `timeout` 硬上限 |

args 範例：

```json
{
  "repo": "ycpss91255/worktool",
  "repoDir": "/path/to/worktool",
  "issue": 220,
  "question": "這個設計選項的一手資料與限制是什麼？",
  "context": "只採用官方文件與鎖定版原始碼。",
  "sources": ["/path/to/worktool/doc/design.md"],
  "timeoutMin": 15
}
```

1. **Research**:先由一個 agent 以 `od -An -N8 -tx1 /dev/urandom` 取得本次執行的 nonce(16 位小寫十六進位),
   沒有或格式不對就回傳 `status: 'setup-failed'` 並停在這裡,agy 不會被呼叫;有 `sources` 時先檢查每個路徑都可讀,
   有一個不可讀就回傳 `status: 'sources-invalid'` 並停在這裡,agy 同樣不會被呼叫;接著每次研究呼叫（含重試）前，agent 以字面路徑呼叫
   `.agents/script/research/agy-model.sh`，執行 `agy models` 並解析版本號最高的 Gemini flash-high。
   版本以數字比較（例如 3.10 > 3.9），只接受模型 ID `gemini-<數字版本>-flash-high`；解析規則集中在此共用腳本，
   後續使用 agy 的 workflow 也遵守同一規則。指令失敗或沒有匹配模型時立即回報 `status: 'agy-failed'`，
   不執行該次研究呼叫、不重試解析、不退回舊版或其他模型。使用者可透過薄轉發介面
   `just --justfile .agents/script/research/justfile.research model [--help]` 取得模型 ID；stdout 只輸出 ID，診斷與 help 走 stderr。
   解析成功後 agent 跑 `agy --sandbox --dangerously-skip-permissions -p <prompt> --print-timeout <m>m --model <解析結果>`，
   留言會記錄每次研究呼叫實際使用的模型名稱。
   prompt 要求只用一手來源、每條主張標來源類型、查不到標 `UNVERIFIED`;找前例優先查 Ubuntu／Canonical 與 ROS 生態系，其他大型 repo 作補充；輸出寫進 `agy.md`。
   指令本身以 exit status 表達成敗(agy exit 0 且 `agy.md` 非空才是 0)。
   無輸出或逾時重試一次,仍失敗就回傳 `status: 'agy-failed'` 並停在這裡,**不改用其他模型或自己的知識冒充**;
   agent 回報的 `attempts` 不是 1 或 2 也算失敗。
2. **Verify**:先由 codex 逐條核對；成功後 claude agent 讀取 codex 核對結果，抽查部分一手來源（至少一條，優先分歧、`UNVERIFIED` 與關鍵主張；只有一條主張時可抽查該條），附抽樣理由與成立 / 不成立 / 無法確認的依據，不重做全量核對、不自行大量網路查找。
   codex 的 agent 以 `cat agy.md | codex exec --skip-git-repo-check` 讓 codex 逐條開啟每個主張的一手來源（含 `UNVERIFIED`），記錄來源是否支持主張、實際 URL／檔案:行號、摘錄與依據；不可讀或判定不了就標「無法確認」，不憑記憶或搜尋摘要、不自行大量網路查找。`codex.md` 只存 codex 的**最終回答**:
   優先取 codex 以 `-o`(`--output-last-message`)自己寫出的檔案;沒有才取 transcript 最後一個 `codex` 區塊,
   且該區塊必須緊接內容恰為 `tokens used` 的一行(回合完成的邊界;`tokens used by ...` 之類的文字只是回答內容,不算邊界),不含 commentary、工具執行紀錄與 `tokens used` 之後重複的回答(#223)。
   沒有這個邊界(停在 commentary、工具呼叫中或錯誤)就視為沒有最終回答,`codex.md` 為空,Record 不發(fail closed)。
   codex 非零結束、無輸出或最終回答抽取失敗都以非零結束。
   **兩路都必須有結果**:claude 沒回 claims(空值、空陣列,或任一條缺 claim / verdict / basis)或 codex 無輸出(配額/認證)就回傳
   `status: 'verify-failed'` 並停在這裡,不綜合、不留言(研究原文留在 scratch,可重跑)。
3. **Synthesize**:由 claude 依 agy brief、codex 全量來源核對與自己的抽查結果整合：驗證後成立的事實、被推翻的主張、分歧、仍需實測的點、建議方案、需要維護者拍板的參數（結構化），不自行大量網路查找。
   無法由來源判定（含雙方皆無法確認）或來源無法解決的矛盾只能歸入 `disagreements`，每條必含非空的 `claim`、`codexBasis`、`claudeBasis`，列出雙方依據或缺乏證據的原因；不投票、不偏好某模型、不選邊、不放進成立或推翻，也不在建議方案中假定任一方成立。`needsExperiment` 只列可解除不確定性的實測，不能取代分歧紀錄。
   結果缺欄位、型別不對或建議方案為空就回傳 `status: 'synthesize-failed'`,不留言,**不以替代結論冒充**。
4. **Record**:留言一律以 `--body-file` 發出,每則上限集中為 60,000 bytes(低於 GitHub 的 65,536 字元限制)。
   小型研究仍合併成一則;超過上限時第一則固定是驗證後成立、被推翻、分歧（不選邊）、仍需實測、建議方案與待拍板參數,
   後續依序放 claude 來源抽查明細、引用格式的 codex 原文與 agy 原文,每則標明「第 n／N 則」。單一段落仍放不下時截斷並標記,
   不會讓整次 Record 因該段落失敗。每則都以 `[claude]` 開頭;codex 原文逐行引用,不會出現行首 `[codex]`。
   每頁帶本次 run nonce 組成的 marker;重試先讀 issue 既有留言,已存在的 marker 不再張貼,只補先前未成功的頁。
   `claude.md`、`agy.md` 或 `codex.md` 為空就不發。留言本文先拆分、過濾並驗證完整行數後才發送,
   任一步(讀檔或過濾)失敗都不發出空白或不完整的留言(fail closed)。
   每則留言發出前經過路徑過濾(#223):`sources` 改寫成其目錄名、`repoDir` 改寫成 `.`(只在路徑邊界),
   `$HOME` 與任何 `/home/<user>`、`/Users/<user>` 改成 `~`,Claude session 的 `/tmp` 暫存路徑改成 `<tmp>`;
   其餘絕對路徑一律遮成 `<path>`(預設拒絕,不留例外:`/usr`、`/etc`、`/root`、`/workspace`、`/private/tmp`、`/var/folders`、
   `/mnt/c/Users`、`file:///...` 的路徑、緊跟在非 URL 冒號後的路徑如 `location:/root`、`host:/srv`、`C:\Users\...`、
   UNC 路徑 `\\server\share\...` 等),只保留 `scheme://host` 形式的 URL、單獨的 `/` 與 HTML 結束標籤(如 `</details>`)。
   只有 gh 印出的網址是這個 issue 的留言網址(`https://github.com/<repo>/issues/<issue>#issuecomment-<n>`)才算 `recorded`,
   gh 失敗、沒輸出或輸出不是留言網址都是 `record-failed`。
   留言之後由 `repo-check` agent 再跑一次 `git -C <repoDir> status --porcelain --untracked-files=all`
   (逐檔列出未追蹤檔,不折疊成 `?? dir/`),與 Research 第一步存下的空白 `status-before.txt`
   雙向比對。Research 會先要求完整 status 為空,之後才在 checkout 外 `mkdir`/`rm`/寫檔;
   多出的行記為 `+ <行>`,理論上不應存在的消失行仍記為 `- <行>`;
   任何一行差異、`git`/`grep` 出錯(`grep` exit 2,例如基準檔不可讀)或 agent 沒回結果,都回傳 `status: 'repo-dirty'`,
   `detail` 列出這些行,且不替你清掉(留給維護者判斷)。
5. 回傳 `{ issue, status, codex, claims, comment, synthesis }`,`status` 為
   `recorded` / `setup-failed` / `sources-invalid` / `agy-failed` / `verify-failed` / `synthesize-failed` / `record-failed` / `repo-dirty`;
   只有 `recorded` 代表留言已發出且 repo 未被動過(`repo-dirty` 時留言可能已發出,`comment` 仍帶網址)。

不寫進 repo(#243):`repoDir` 是別的 session 正在用的工作目錄。每個階段的 prompt 都附同一條規定:中間檔
(筆記、草稿、log)只能寫在 `$(dirname <repoDir>)/.worktree/.scratch/research-<issue>-<nonce>/`(或系統暫存),不得新增、修改、
刪除 `repoDir` 底下其他任何追蹤或未追蹤路徑,結論寫在回覆裡而不是檔案裡。

shell 安全:所有進入 shell 指令的值(scratch 路徑、`repo`)都以 POSIX 單引號包住,`repoDir` 的空白與
metacharacter 只會是資料。逐字寫檔的區塊以 `===BEGIN-<run>-<n>===` / `===END-<run>-<n>===` 包住:`<run>` 是上述 nonce,
所以 marker 每次執行都不同(#225),同一組 args 的兩次執行也不會共用;`n` 在同一次執行內只增不減,
每個區塊各用一個不同的 `n`,並跳過會出現在區塊內容或 `repoDir` 中的值,問題或結論裡的任何文字都不會提早結束區塊。
Workflow 不能用 `Math.random`(否則無法 resume),所以 nonce 由 agent 從 `/dev/urandom` 讀;
resume 時會重播這個 agent 的快取結果,續跑的執行沿用自己的 marker,resume 的決定性不受影響。

`test/unit/workflow_spec.bats` 在測試映像內以 node 實際執行這個範本(`test/unit/fixture/workflow_run.mjs`,
agent 以替身代打並真的跑每個 shell 步驟,agy / codex / gh 以 stub 代替),驗證參數拒絕、quoting 與 fail-closed 流程。
替身 fail closed:任一 shell 步驟非零結束(或有寫檔目標卻沒有完整區塊)就停下並回傳 null,如同失敗的 agent,
不會回傳預設結果;因此「shell 失敗 → 不進 Record」是實際執行證明,不是文字比對。
測試矩陣涵蓋 Research、claude 驗證、codex 驗證、Synthesize、Record 五個階段 × 非零結束、無輸出、格式錯誤三種失敗
(沒有外部工具的 claude 驗證與 Synthesize,「非零結束」即 agent 本身失敗),每一格都斷言沒有留言被記錄、
Record 之前的失敗 gh 完全沒被呼叫。

## 對應的治理規則

- 一個 issue 一個 PR、一個 PR 只做一件事(`issue` 是單一值;`Closes #N` 只有一個)。
- 每個 agent 獨立 commit,合併不 squash(範本只 push,不 merge)。
- codex 是靜態審查:測試證據一律由本機 gate + CI 提供;codex 暫停時不冒充,留 `[claude]` 註記。
- 可並行的就並行:獨立的 sub-issue 用 `milestone-fanout`;有相依的用 `pr-loop` 依序。
- 守門測試 `test/unit/workflow_spec.bats` 包含**文字層級**的規約檢查與 node 執行的流程測試:
  釘住 meta 在第一行且看起來是純字面量、phase 名稱、參數驗證、結構化 PR/CI/codex、CI gate、Fix 輪數、
  回傳契約、已知的 merge 指令、不寫死機器路徑 / session。文字檢查擋的是「不小心改壞」;
  流程測試以代理替身驗證 light 不呼叫 codex、不同代理分別修改與審查、非法 mode 拒絕及 full 路徑維持原樣；真實 sub-issue 的 gate 與 CI 證據留在該 PR。

## discuss

每次執行沿用經驗證的 16 位十六進位 nonce 建立獨立暫存目錄；resume 重用本次 nonce。同一 issue 可並行討論多題，各次輸出、rc、log、比對與留言只使用本次目錄。

問維護者之前，先讓 Claude 與 codex 各自獨立回答一題。`args` = `{ repo, repoDir, issue, question, context?, premises?, references? }`：

| 參數 | 必要 | 說明 |
|------|------|------|
| `repo` | 是 | `owner/name`；所有留言指令帶 `--repo` |
| `repoDir` | 是 | 供只讀調查的 checkout 絕對路徑；中間檔放在同層 `.worktree/.scratch/discuss-<issue>-<nonce>/` |
| `issue` | 是 | 正整數；結論留言記錄到此 issue |
| `question` | 是 | 單一待決題目 |
| `context` | 否 | 背景與現況 |
| `premises` | 否 | 已定案前提；雙方都收到 |
| `references` | 否 | 相關 issue 連結、ADR 與檔案位置 |

```json
{
  "repo": "ycpss91255/worktool",
  "repoDir": "/path/to/worktool",
  "issue": 309,
  "question": "這個設計應採用哪個既有機制？",
  "context": "請先核對現有 workflow。",
  "premises": "不更動已定案的不變量。",
  "references": "doc/contract.md、相關 ADR 與 issue 連結"
}
```

以 `Workflow({ scriptPath: "<repoDir>/.claude/workflows/discuss.js", args: ... })` 呼叫。
首輪互不看對方答案；分歧時把上一輪雙方答案與分歧點交回雙方，最多三輪，一致即停。
結果分成「一致（定案）」、「分歧（交維護者，一次一題）」與「可由不變量／前例推出（自行定案）」。
比對代理不得自行選邊；自行定案必須附已定案 issue、不變量或 repo 前例的依據。
未收斂時 `ask_maintainer` 只有一題，定案時為空陣列。
維護者問題必須為非空單行、只問一件事；「A？還是 B？」的二選一句型視為一題，
也接受兩個問句之間先補一段陳述、再以「還是」等選擇連接詞引出另一選項。

codex 以 `setsid nohup` 脫離執行，寫 rc 檔；每次前景等待上限 540 秒，codex 硬上限 14,400 秒。
完成後清理掛載該 checkout 的測試 container；非零 rc 或空輸出不能當成功。
雙方作答分成 `answer`、`reasons`、`notes` 與 `risks`；判斷放在 `reasons` 並逐條附依據，
說明與執行紀錄放在 `notes`，不需引用、不算判斷、不傳給比對代理或下一輪的前次答案。
每條理由與比對依據接受完整 issue URL、本 repo 的 issue／PR 簡寫 `#<正整數>`（例如 `#212`），
repo 相對路徑的 `檔案:行號`（例如 `doc/contract.md:1`），或搜尋紀錄 `grep:<pattern> in <路徑> -> N 筆`；
`grep:` 搜尋紀錄容忍空白與括號，只要含 `->`、非負整數與 `筆` 即可，例如 `grep:dev 盒 in doc/（不含 *.svg）-> 30 筆`。
`N` 是非負整數，`0 筆` 可引用找不到用法的反面證據（例如 `grep:開發盒|dev 容器 in doc/ -> 0 筆`）。
每條判斷與比對依據都必須含至少一項依據；`notes` 不會豁免 `reasons` 內缺少依據的判斷。
作答與比對各自驗證失敗時，只向原作者重問一次，附未通過條目原文、原始提交與可接受依據格式；只修正格式，不改判斷或捏造依據。
`question` 的多行、空白或多題格式也在每輪比對時走同一個修復重問，附欄位名稱、規則與原文；修復成功才繼續。
作答修復仍不通過才回傳 `answer-failed`，不進入比對或發布；比對修復仍不通過則回傳 `compare-failed`，不發布。修復次數上限由 `FORMAT_REPAIR_LIMIT` 統一設定為 1。
留言以 `[claude]` 開頭，包含結論、每個判斷的依據、分歧與維護者問題；雙方 `notes` 各列「說明與執行紀錄」一節，與判斷分開；
codex 最終輸出由 shell 複製並逐行引用，不由 Claude 重打，發布前過濾本機路徑與署名。
Record 分兩次前景工具呼叫：先刪除舊 `body.md` 並組文；組文成功後才執行獨立的發布指令，
`--body-file` 使用字面絕對路徑，讓 PreToolUse hook 在發布前讀到本次完成的內文。組文失敗就停止發布。
Workflow 腳本不能互相 import，因此各自保留一份與 `pr-loop` 相同措辭的護欄。

回傳 `{ issue, status, rounds, conclusion, basis, disagreements, ask_maintainer, claude, codex, comment }`。
成功的 `status` 是 `agreed`／`derived`／`diverged`；nonce、作答、比對或留言失敗分別為
`setup-failed`／`answer-failed`／`compare-failed`／`record-failed`，失敗不冒充定案。
`answer-failed` 另帶 `failed_reasons`，每項為 `{ agent, reason_index, reason }`：
`agent` 是 `claude` 或 `codex`，`reason_index` 從 1 起算，`reason` 保留未通過依據檢查的理由原文。
`compare-failed` 另帶 `failed_basis`，每項為 `{ basis_index, basis }`；索引從 1 起算，保留修復後仍未通過的比對依據原文。
另帶 `failed_question`，每項為 `{ field: "question", rule, value }`，回報問題欄位、未通過規則與修復後原文；問題格式通過時為空陣列。
作答的 `failed_reasons` 同樣回報修復後內容；若修復代理未回傳內容，則保留原始未通過條目。
雙方的所有未通過理由都會回報；作答失敗時不進入比對或留言。若失敗源於缺少答案等其他格式錯誤，
而沒有可列出的未通過理由，`failed_reasons` 為空陣列。

## 交出 milestone 驗收 PR

宣告「就緒」、「請驗收」或「待維護者驗收」之前，先確認驗收 PR 目前 head 的
`verify-all` job 已完成且結論為 `success`，並在留言附上成功 job 的連結。
一般產品 CI 的綠燈不能取代這個 job；head 更新後要等新 head 的結果。

留言須以自己的 agent 標記開頭，包含 `## 目標對照` 段落與下列四欄表格（唯一範本）：

| 目標 | 使用者實際入口 | 測試或驗收項目 | 證據 |
|---|---|---|---|
| milestone issue 的目標原文 | 使用者實際命令或操作 | 對應 spec 或驗收項目 | 輸出或 CI 連結 |

milestone issue 取自 PR 說明第一個 `Closes #N`（也接受 `Fixes`、`Resolves`）參照，
因此驗收 PR 必須把 milestone issue 放在關閉參照的第一筆。
目標來源支援 `目標:`／`目標：` 單行（以分號分隔）及 `## 目標` 的逐行清單。
每個目標各一列，目標欄須與擷取出的目標文字完全相同（目標來源擷取時略去末尾句號）；四欄都不能空白或只填 `-`。
驗證應從使用者入口出發；表格只能檢查證據是否齊備，不能取代實際驗證。

Claude 與 Codex 的 `enforce_milestone_ready_evidence.sh` 在留言送出前檢查上述條件。
缺 job、未成功、查詢失敗、無法辨識 milestone 或目標、缺表或漏列目標均拒絕。
命令解析共用 approval hook 的封閉規則；shell 展開、間接執行與無法靜態辨識的
API 留言不得繞過檢查。腳本檔與執行期組出的呼叫仍沿用 approval hook 的已知限制。
人類核准與合併仍走既有 milestone gate。

## milestone-handover

每次 milestone 驗收交出前，執行 `.claude/workflows/milestone-handover.js`。
這個 workflow 不合併 PR、不代寫維護者核准，也不自動張貼就緒留言。

| 參數 | 必要 | 說明 |
|---|---|---|
| `repo` | 是 | `owner/name`；每個 gh 指令明寫 `--repo` |
| `repoDir` | 是 | 起始 linked worktree 的絕對路徑；Sync 找到或建立驗收 worktree 後，後續階段都在該 worktree 執行 |
| `base` | 是 | 驗收分支名稱（例如 `m3/5-acceptance`）；拒絕不合法的分支名稱 |
| `pr` | 是 | milestone 驗收 PR 的正整數編號 |
| `milestoneIssue` | 否 | milestone issue 正整數；省略時取 PR 第一筆 Closes/Fixes/Resolves 參照 |
| `maintainerSentence` | 否 | 維護者原句，原文傳給兩位獨立驗收者；省略時使用含 PR URL 與 milestone issue 編號的開放式驗證句 |
| `safeRun` | 否 | 布林值，預設 `true`；為 `false` 時只列安全分類與待執行命令 |

1. **Sync**：從 `git worktree list --porcelain` 找到 `base` 的 linked worktree，
   沒有時在 repo 同層 `.worktree/` 建立；不使用主 checkout。先確認乾淨且 PR head 分支相符，
   fetch `origin/main`。main 已是 HEAD 的祖先時略過 merge、gate、push，仍須以共用規則檢查同一個 head 才進 Head。
   否則以 merge commit 合入，訊息透過 `-F` 檔案提供，末段為 milestone issue 的 `Refs: #N`，
   author 與 committer 使用 GitHub noreply，不加署名、不改寫歷史、不 force push。
   衝突逐處記錄兩邊意圖、解法、理由與驗證；無法安全解決就列出路徑和原因並停止。
   在 Docker 前景依序跑 `just test guards`、合入變更涉及的 spec 和 `just test lint`，
   每次確認最多兩個 worktool-test container；失敗即停止，不推送。
   推送後分輪在前景等待，每輪最多 540 秒，從開始等待起以實際經過時間累計最多 7200 秒；
   最後一輪只使用剩餘時間，單輪到期仍繼續下一輪，超過 1800 秒也不停止。
   每輪開始、結束與每次 poll 都重新確認同一 PR head，每次 poll 也重查標籤。
   每次等待前先判定最新 check；不符合下方共用規則的已完成失敗立即停止，
   回報 job 名稱、連結與 log 的具體原因。查詢失敗或 head 改變也立即停止。
   缺少或仍在執行的 check 跨輪繼續等待；只有累計 7200 秒用盡才判為 CI 逾時。
   上限到期再查一次 head／checks 並套用共用規則；仍未完成才回報逾時，列出
   已經過時間與所有尚未完成的 check 名稱、狀態、連結，缺少的必要 check 標為 MISSING，
   並保存最後一輪證據。
   命令、退出碼、衝突紀錄與 gate／CI 證據留在驗收 worktree 的
   `.agents/state/milestone-handover-<pr>-sync/`；保留 worktree 供後續階段使用。
   Sync、Head、Evidence 的選取、等待與成敗判定只由共用的 `CHECK_POLICY` 定義，
   各階段僅補充操作與輸出要求；回傳篩選後的候選（包含仍保留的失敗），不另設未篩選判定。
   共用 check 選取規則：同名只保留最新一筆，候選都有
   workflow run 建立時間 `runCreatedAt` 時依此比較，避免舊 run 較晚完成蓋過新 run；
   只要任一候選提供 `runCreatedAt`，就必須全部以此欄位比較（缺漏時先嘗試查詢）；
   全部未提供時才統一比較 `completedAt`。不得混用完成時間與建立時間。已被同 workflow
   新 run 取代的舊 run 不參與成敗判定。時間缺失或相同而無法判定先後時保留候選，
   除非全部成功，否則封閉失敗。最新一筆為 IN_PROGRESS／QUEUED 或缺少必要 check 時，
   三階段都分輪前景等待（每輪最多 540 秒、總計最多 7200 秒且不重設；Sync 沿用既有等待預算），
   每次 poll 重查 head 與 checks，套用相同選取規則；共用規則判為失敗、查詢失敗或 head 改變時立即停止。
   上限到期仍未完成才回報含 pending 名稱、狀態、URL 的錯誤。
   兩種架構的 `verify-all` 均須 COMPLETED／SUCCESS。只有同一 PR、同一 head 的 CI run
   證明路由未啟用，且最新 code run 的必要 job 都成功，才接受路由產生的 SKIPPED placeholder。
   fork PR 的 run 若沒有關聯 PR 編號，從 workflow 設定的 run title 固定前綴核對 PR 編號。
   `ci-passed` 須成功，或有完整證據證明只差維護者核准。後者要求 PR 有 `milestone-gate`，
   同一 run 的其他必要 job 全部成功，且唯一失敗步驟為 `Milestone approval gate`，
   該步驟的日誌明確表示缺少維護者核准。查詢快照保留 `ci-passed` 的 FAILURE；
   GitHub 仍以伺服器端的 `ci-passed` 擋住合併。
2. **Head**：確認 full head SHA、`milestone-gate`，並以同一套規則檢查同一 head。
   最新仍在執行或缺少必要 check 時依共用規則等待；失敗或逾時即回報並停止。
   **Full run**（#837、ADR-0019）：交出前同一個 head 必須有綠燈的完整序列執行。
   前景執行 `./.agents/script/monitor/full-run.sh --repo <repo> --sha <head> --dispatch --wait 540`
   （沒有該 sha 的 run 或最新一次失敗時以 `workflow_dispatch` 對該 sha 啟動 Nightly），
   仍 pending（退出碼 3）就以 `--wait 540` 再查，累計最多 10800 秒；只有退出碼 0
   且輸出為 `full-run: <head> completed success run=<id>` 才繼續，失敗、查不到、逾時或
   sha 不符一律回 `full-run-not-green` 並停止，不進入 Scratch。
3. **Scratch**：Head 通過後，在前景統一清除並建立當次 per-head scratch 目錄，僅執行一次；
   初始化失敗即停止，不進入 Findings。
   所有 scratch 報告都視為 workflow 產物：Findings、Machine、Evidence agent 只回傳內容字串，
   專責產物步驟以固定 Bash／Node 命令寫檔並讀回逐 byte 比對；空白內容或寫入／比對失敗
   會回報檔名並停止。`machine.md`、`evidence.md`、`ready.md` 與兩份加上 `[claude]` 前綴的
   `independent-*-report.md` 共用此步驟；獨立報告先保存，再由原發布階段核對及依序張貼。
   必須自行保存的 Codex 原判定、最終判定、prompt、recovery journal 與 cleanup 紀錄，
   也使用提示內同一固定 Bash／Node 寫法，僅代入檔案與內容資料，驗證非空及逐 byte 相同；
   不再要求以 Write 工具保存報告。操作日誌與 Codex `-o` 輸出維持原本的命令輸出路徑。
4. **Findings**：分頁讀取全部留言與 review，保留所有 OWNER 且非 agent 標記的歷次
   驗收報告；逐項編為 F1..Fn，附來源、此次重現方法、使用者入口與證據。
   真機限定的 finding 不得以 CI 或靜態閱讀宣稱通過。Findings 只以 structured output 的
   `content` 字串回傳總帳，由專責產物步驟執行固定 Bash／Node 命令寫入 `findings.md`，
   讀回確認非空且逐 byte 相同後才進入 Review；失敗回報檔名並停止。
5. **Review**：前景執行獨立 codex 對整個 head 複驗，核對 milestone 目標、
   `doc/acceptance.md` 與全部 finding，也逐項比對文件預期輸出和腳本實際輸出。
   每次 codex 呼叫都是一次前景 Bash 呼叫（Bash 工具 timeout 設最大值）、路徑全部寫成字面值；
   提示與接續提示（`<scratch>/codex-continue.md`）以固定產物寫入協定保存。首次呼叫：
   `rc=0; WORKTOOL_AGENT_ROLE=pr-loop timeout 570 codex exec --skip-git-repo-check -C <repoDir> -o <scratch>/codex-result.json - < <scratch>/codex-prompt.md > <scratch>/codex-transcript.log 2>&1 || rc=$?; echo "$rc" > <scratch>/codex-exit.txt`；
   完整複驗常超過 10 分鐘，結束碼 124 表示 session 未完成，從 transcript 第一行 `session id:` 取得 id，
   以 `rc=0; cd <repoDir> && timeout 570 codex exec resume --skip-git-repo-check -o <scratch>/codex-result.json <session-id> - < <scratch>/codex-continue.md >> <scratch>/codex-transcript.log 2>&1 || rc=$?; echo "$rc" > <scratch>/codex-exit.txt`
   接續同一個 session，最多接續 25 次；仍為 124 或讀不到 session id 即失敗並回報，不從頭重啟、不轉背景。
   禁止 `setsid`、`nohup`、`disown`、結尾 `&`、`run_in_background`、`bash -c` 包裝與先寫 run script 再執行（#453）。
   codex 子程序先把原始結果保留在本地 scratch，不發布 PR 留言；
   兩份獨立報告都發布並核對後，才由 Codex 以自己的 hook 身分發布原始結果，Claude 不代貼。
   留言以 `[codex]` 開頭且包含一行
   `交出判定：可交出 head=<full sha>` 或 `交出判定：不可交出 head=<full sha>`，列出阻擋項。
   非零結束、空結果、格式不符或 head 改變均停止。
6. **Machine**：逐項檢查真機項目（M3 第 5 節），只有不發未標記 GitHub 留言、
   修改 live user config 有內建備份與還原、不需人類桌面互動、無同名盒子才安全。
   安全且 `safeRun=true` 才實跑，保留輸出、退出碼與還原結果；最多兩個
   worktool-test container，不停止別人的容器。不安全或停用實跑的項目附理由及維護者命令。
7. **Independent Codex → Independent Claude**：先啟動全新 Codex session，完成且確認
   真實設定已還原後，才啟動全新 Claude agent；同一時間只有一位驗收者操作真實設定。
   兩者只收到 `maintainerSentence`（或預設開放式驗證句）及操作／安全限制：
   真實設定先備份，退出時還原並核對。遇到 realbox 回報 `configuration restore refused` 時，保留備份與診斷，依 [M3 實機驗收指引](acceptance.md#m3-實機驗收)先確認受監督的寫入行程群組已停止，再進行人工復原。除文件規定且有 agent 標記的 #22 發文外
   不寫 GitHub；不寫維護者核准片語；長指令背景執行並輪詢到完成；報告不含本機路徑。
   repo 操作仍透過 just，測試只在 Docker，禁止 host 安裝與本機整個 tier。
   Codex 的 launcher 本身遵守前景、字面路徑與 bounded call 限制；不沿用 Review session。
   每次呼叫上限 570 秒，rc 124 以 transcript 首筆 session id 續跑同一個獨立 session，
   最多續跑 25 次；耗盡上限、session id 缺失或其他非零退出均停止，不重新啟動驗收。
   啟動前建立獨立 recovery journal；任何設定變更前持久保存備份與原狀態，
   背景工作先登錄 PID、啟動時間及專屬 process group，再允許變更設定。
   所有 Codex 結果（含逾時耗盡、啟動失敗及空報告）都進入獨立清理階段：
   確認 launcher 退出，核對行程身分，只終止自己的子行程並等待它們結束，才還原設定；
   核對內容、symlink 與 metadata 的原狀態，保存清理證據與備份。
   workflow 在獨立 Codex、Claude 各自啟動前及完成清理後，以自己的唯讀收集器保存
   host-config 快照；涵蓋 5.2 五檔備份集合（兩個 Ghostty 設定、worktool 設定、
   distrobox 設定與 dev init log）及上層目錄、`~/dev-box`、applications/icons 項目，
   以及 `link_apply` 的預設與自訂來源（含 symlink 目標）。記錄缺席、type、mode、inode、mtime
   與 SHA-256；目錄包含遞迴項目，symlink 另外記錄連結文字。
   workflow 自行以「前後快照相等且所有子行程已退出」計算 `restored`，
   不採用驗收者或 cleanup 回傳的舊還原旗標；journal 留作 agent 操作紀錄，
   缺少或空白本身不阻擋。快照不一致、快照拍攝失敗、子行程退出或還原無法確認時封閉失敗。
   任一受追蹤路徑的 stat、目錄列舉或 SHA-256 失敗都停止；前置快照失敗不啟動驗收者。
   收集器不掃描 `/tmp`，無關 root-owned 目錄的 permission-denied 不影響完整快照。
   Claude 也經獨立清理與快照核對後，才進入報告彙整。
   不傳 Findings、Machine、Review 產物、驗收清單或預期答案；Claude 也不收到 Codex 報告。
   任一驗收失敗、報告為空或設定還原無法確認就停止，不啟動後續驗收。
8. **獨立報告彙整與發布**：兩者完成後才分類缺陷、證據不足與待維護者人工項目。
   任一報告有程式、文件或測試缺陷（defects）就阻擋，即使另一份有通過證據也判「不可交出」。
   agent 能取得的證據缺口（insufficientEvidence），若由另一份報告中同一項目、
   同一 frozen head 的 passingEvidence 補足，就不阻擋；以
   coveredEvidence 記錄項目、缺證據的報告（missingFrom）、補足的報告（coveredBy）、head 與具體證據。
   兩份報告都沒有該 head 的通過證據時仍阻擋，與缺陷一起列出要開的 issue。
   保留給維護者的項目包括主觀感受、人類 gate、維護者自己的主機，以及需要解鎖桌面、
   因桌面鎖定或沒有圖形 session 而回未判定 rc=3 的項目；全部列入
   pendingHuman，不阻擋，但不能寫成已通過，也不能把缺陷或 agent 能取得的證據缺口改列人工待驗。
   任一報告無法分類或分類格式不符都失敗收場，不得以空的成功結果代替。
   判定留言與 ready 草稿都要分開列出 defects、agent 能取得的證據缺口與 pendingHuman，
   完整保留人工待驗項目，並附 coveredEvidence 說明跨報告補足來源。
   workflow 以 `[claude]` 身分前綴分別原文貼出兩份完整報告，逐次確認 frozen head，
   讀回留言核對原文；不改寫報告，含本機路徑或核准片語的報告拒絕發布。
   本輪在此之前不發布任何 PR 留言，兩位獨立驗收者只能讀到前幾輪既有留言。
   接著由 Codex publisher 透過自己的 hook 原文發布本地 `codex.md`，核對原文與 frozen head，
   Claude 不代貼或重寫；再由 Codex publisher 透過自己的 hook 發布最終判定，附兩份報告連結、待開 issue 與人工待驗項目。
   原 Review 的負面判定仍阻擋；最終正面判定必須在獨立驗收之後，不能只引用早期 Review。
   任一發布或核對失敗即停止，不宣告就緒。
9. **Evidence**：再次查詢並回傳 SHA、標籤與含時間欄位的 checks，workflow 依共用規則驗證同一 head 後，才產生 PR 說明證據段落 `evidence.md` 與
   `ready.md` 草稿，兩者使用發布草稿的 Claude session 身分標記 `[claude]`。
   若最終快照只差維護者核准，兩份草稿均會明列核准待辦，結果回傳 `approvalPending: true`。
   採用上方唯一四欄目標對照範本，含 CI 連結、每個 finding 與
   第 5 節的輸出／還原／待驗項目、兩份獨立報告與最終判定連結。ready 留言必須明列全部
   待維護者人工項目及待開 issue，即使判定可交出也不省略人工項目。不自動更新 PR 說明或張貼草稿。

中間檔與證據置於 `<repoDir>/.agents/state/milestone-handover-<pr>-<sha>/`，
各階段只能建立或覆寫自己的檔案：Findings 的 `findings.md`、Review 的 `codex*`、
Machine 的 `machine.md` 與 `machine/` 子目錄、獨立驗收的 `independent-*`、Evidence 的 `evidence.md` 與 `ready.md`。
回傳內容由專責寫入步驟使用 Write 寫入環境提供的 scratchpad 目錄下的 `.txt`，
再以固定命令複製到 workflow scratch；命令參數只帶路徑、byte 數及十六進位 digest。
內容僅經檔案寫入工具傳送，不放進 argv、heredoc 或 here-string，也不編碼或拆分內容來避開 hook。
workflow 從各階段回傳的原始字串計算 UTF-8 byte 數及 SHA-256，寫完後以此核對整個檔案；
後續讀取前沿用同一份驗證基準，不能用寫入代理重述的內容作為基準。
寫入錯誤或內容不符即停止，錯誤包含失敗檔名。
Claude agent 自行產生的 codex prompt、continuation、recovery journal 與 cleanup 記錄也沿用
Write 到 scratchpad `.txt` 再複製的規則；先以固定的路徑命令取得來源檔 byte 數與 digest，
再核對來源與目的檔。這些動態產物的基準仍是 agent 寫出的來源檔，並非 workflow 已知的原始字串。
scratchpad 位置由當次 agent 環境提供，不硬編 session 路徑；Write 拒絕時停止並指出目的檔。
交給 Codex 程序的 Review、發布與獨立驗收任務改用 Codex 自己的檔案工具或 shell，直接寫入指定目的路徑，
不得將報告內容貼入 gh 命令；發布仍使用字面 `--body-file` 路徑。Claude launcher 與獨立 cleanup agent
保留 Write／scratchpad 規則；獨立驗收只將 `BEGIN TASK` 內的 Codex 規則傳入 Codex。
寫完後仍由 workflow 側的 Claude agent 檢查檔案存在、非空及格式；失敗時停止並指出檔名。
所有階段（含 Review 的 codex 子程序）禁止刪除或重建 scratch 目錄，必須保留前面階段的產物。Review 前以獨立 agent 在前景執行 `test -s` 確認 `findings.md`；Machine 前確認
`findings.md`、`codex.md`、`codex-result.json`；Evidence 前再次確認這些檔案與 `machine.md`，以及兩份獨立報告
`independent-codex-report.md`、`independent-claude-report.md` 與最終 `independent-verdict.md`。
Evidence 完成後也確認全部前段產物及 `evidence.md`、`ready.md`，才回傳 prepared。
任一檔案不存在或為空即停止，回傳 `status: artifacts-missing`、被阻擋的階段及缺檔完整路徑；
檢查失敗或回傳格式不符也停止並列出無法確認的檔案，不補寫或重編 F 編號。

回傳 `status: prepared` 只代表文件已產生；
負面判定或實跑／還原失敗的草稿明列阻擋，不能宣告就緒。

就緒 hook 另要求同 head 的 `[codex]`「可交出」判定，其時間必須晚於該 SHA
任何「不可交出」判定；查詢失敗、舊 SHA 或後續負面判定都拒絕。
