# 目錄結構與測試 gate

本文件說明 worktool 的 repo 目錄結構、`just` 使用者介面,以及如何在 Docker 內
執行各項測試 gate。狀態:M2(盒子清單格式 + 最小 assemble)。M1 建立骨架、測試
框架與 CI;M2 加入第一個 distrobox 邏輯:盒子清單格式與 assemble 包裝器(見
[`manifest.md`](manifest.md)),並把 `just` 定為使用者介面(base 模型,見下)。

## 目錄結構

```text
worktool/
├── lib/                 共用 bash helper(被 tool/box/script 腳本 source)
│   ├── log.sh           日誌 helper:log_info / log_warn / log_error(寫入 stderr)
│   ├── docker_run.sh    本輪容器、映像與專屬 builder 的生命週期
│   ├── docker_verify.sh 驗收映像建置
│   ├── manifest.sh      盒子清單 helper:manifest_name / manifest_image / manifest_validate
│   ├── approval.sh      milestone-gate 核准判斷(純函式,不呼叫 GitHub API):approval_evaluate / approval_is_human_approval(#187)、approval_pr_from_merge_group_ref(#1148)
│   ├── approval_gate.sh ci-passed 的核准 gate:approval_gate_run 以 gh api 取標籤與留言再交給 approval.sh(#1148)
│   ├── attribution.sh   署名行判斷(純函式、一份樣式表):attribution_find / attribution_patterns;agent hook enforce_no_attribution 與 CI 檢查(#271)共用(#270)
│   ├── commit_attribution.sh  commit 訊息與 PR 說明署名檢查:事件範圍、違規 SHA 與行、修正提示(#271)
│   ├── auto_merge.sh    機器人自動合併決策(純函式,不呼叫 GitHub API):auto_merge_decide 輸出 enable / skip / disable(#1149)
│   ├── ci_prior_run.sh  CI meta 路徑的前次 code run 判斷(純函式,不呼叫 GitHub API):ci_prior_run_select / ci_prior_run_evaluate / ci_prior_run_expected_jobs(#688)
│   ├── commit_email.sh  commit email 判斷:author 必須是 GitHub noreply,committer 為 noreply 或 noreply@github.com(格式判斷為純函式,#234);`<id>+<帳號>` 的 ID 須是該帳號的 GitHub ID(只有 commit_email_lookup_id 呼叫 gh,查詢失敗即擋,#515)(commit_email_evaluate / commit_email_range)
│   ├── config_backup.sh 驗收設定檔備份與還原
│   ├── distrobox_manager.sh 容器管理器解析
│   ├── rootless_home.sh  rootless Docker 盒 HOME 的 ACL 與 realbox 專用清理
│   ├── guard.sh         失敗封閉的狀態原語，區分不存在與無法判定，避免失敗被當作通過
│   ├── head_sha.sh      驗收紀錄的 commit：取完整 head SHA 與確認工作樹乾淨，失敗封閉(#1096)
│   ├── realbox_interrupt.sh 實機驗收中斷清理
│   ├── realbox_record.sh 實機項目（5.1/5.3/5.4）在測試機寫出的自包含紀錄檔：寫入、校驗碼檢查，以及開發機發佈用的發出並依留言 id 讀回 helper(#1102)
│   ├── verify_run.sh    驗收程序執行與訊號處理
│   ├── git_common_dir.sh linked worktree 的 Git common dir 唯讀掛載參數(test.sh 與 verify-all.sh 共用,#1097)
│   └── enter.sh         自動進盒 helper:路徑(HOME / XDG_CONFIG_HOME)、預設值、執行檔解析與 shell quoting(ghostty / distrobox,issue #175)、設定檔讀取、受管區塊(setup.sh / status.sh 共用)
├── box/                 distrobox 盒子清單
│   ├── dev.ini          共用 dev 盒清單(distrobox-assemble 格式;M2 最小工具集)
│   ├── herdr.pins       herdr 的唯一釘選處:版本與 amd64 / arm64 的 sha256(#1126)
│   ├── herdr-install.sh 驗證釘選檔、下載、核對 sha256 後安裝(缺漏或不符即失敗)
│   └── herdr-wrapper.sh 盒內 PATH 上的 herdr:拒絕 update / channel set,其餘 exec 真正的二進位
├── tool/                host 端 GUI/驅動 install script(M11/M12 佔位,.gitkeep)
├── script/              腳本樹,依「動作」命名,每個動作一個目錄 = 一個 just 命名空間
│   ├── clean/           justfile.clean 與 docker.sh，清理未使用的 worktool Docker 資源
│   ├── test/            自我測試(just test ...)
│   │   ├── justfile.test        `test` 命名空間:薄轉發到 test.sh / selfcheck.sh
│   │   ├── test.sh              測試執行器:host 端旗標 --lint/--unit/.../--system-real
│   │   │                        (無旗標 = 全部依序跑);容器內以 --ci-* 跑真正的 gate
│   │   ├── selfcheck.sh         一鍵自檢(使用者 clone 後執行;dry-run 契約 + 無效清單拒絕)
│   │   ├── verify-all.sh        CI 與本機共用的 verify-all 容器入口(just test verify-all,#1097)
│   │   └── system-real-entry.sh DinD runner 入口:起巢狀 dockerd、等就緒、跑 real-engine 組、清理
│   ├── verify/          驗收腳本與共用 helper（由 test 命名空間轉發）
│   │   ├── all.sh       非實機群組入口
│   │   ├── ui.sh        使用者介面驗證
│   │   ├── gate.sh      自動 gate 驗證
│   │   ├── setup.sh     設定驗證
│   │   ├── diagram.sh   圖面驗證
│   │   ├── evidence.sh  外部證據驗證
│   │   ├── realbox.sh   實機驗收（測試機，不需要 gh，只寫紀錄檔）
│   │   ├── publish.sh   開發機把實機紀錄檔發到 #22 並逐位元組讀回驗證(#1102)
│   │   └── config_backup_paths.sh 備份路徑 helper
│   └── box/             dev 盒生命週期(just box ...)
│       ├── justfile.box         `box` 命名空間:薄轉發到 assemble.sh / bench.sh / setup.sh / status.sh / enter.sh
│       ├── assemble.sh          從清單 assemble dev 盒的薄包裝器(--dry-run / --file / --home / --help);建立時指定盒子獨立 HOME
│       ├── setup.sh             終端自動進盒設定:--auto-enter / --terminal / --box / --distrobox / --dry-run / --help;寫單一設定檔 + Ghostty 受管區塊 `command = '<repo>/script/box/enter.sh' --distrobox '<distrobox>' --box '<盒>'`(wrapper 與 distrobox 都是已 quote 的絕對路徑,#180;直接進盒，不啟動多工器，#179／#1134),每次另寫 distrobox.conf 受管區塊(只對受管盒清除呼叫端 herdr 環境，#1131);見 enter.md)
│       ├── enter.sh             Ghostty 受管命令與手動進盒共用的包裝層(just box enter):首次啟動偵測（用 distrobox 所選的 Docker 或 Podman 查 StartedAt 零值）、說明 + 引擎的 logs 指令 + host log、每 10 秒進度、逾時 / 失敗印原因與復原方式、trap 清背景行程,完成後 exec distrobox enter(#180;--box / --distrobox / --timeout / -- 指令 / --help)
│       └── status.sh            印出生效的進盒決策、來源(default / user)、受管區塊是否存在,以及受管 command 裡的 wrapper 與 distrobox 是否可執行;repo 搬走或 wrapper 不可執行時提示重跑 just box setup(--help)
├── test/
│   ├── unit/            單元測試(bats):個別函式/腳本隔離測試
│   │   ├── log_spec.bats
│   │   ├── manifest_spec.bats    清單驗證與欄位擷取
│   │   ├── assemble_spec.bats    assemble 指令組裝(dry-run)+ CLI(--help / 未知選項 exit 2)
│   │   ├── setup_spec.bats       setup.sh:預設 + 每行 log、user 覆蓋、區塊只寫一次且冪等、沒有多工器決策、--auto-enter no 移除並回報、--dry-run 不寫、CLI、ghostty 執行檔偵測與 distrobox 絕對路徑(#175)(暫時 HOME)
│   │   ├── enter_spec.bats       enter.sh:首次啟動偵測、進度行持續產生、host log、逾時 / 失敗 exit 1 並印 log 最後 20 行與復原方式、成功 / 失敗 / SIGINT / SIGTERM 後沒有遺留背景行程、TTY 原地覆寫、CLI(假 Docker、Podman 與 distrobox，#180／#1272)
│   │   ├── status_spec.bats      status.sh:設定檔與來源、受管區塊 present / absent、distrobox 是否還跑得起來(#175)、無設定檔時的預設報告、CLI(暫時 HOME)
│   │   ├── docker_cleanup_spec.bats  並行、中斷、預建映像及手動清理
│   │   ├── test_sh_spec.bats     test.sh host 端 CLI:--help、未知選項、無旗標的執行順序與遇錯即停(假 docker 記錄呼叫)
│   │   ├── selfcheck_spec.bats   selfcheck.sh CLI 與新版面下的路徑解析(script/box/assemble.sh)
│   │   ├── ci_gate_spec.bats     test.sh 每層必要 spec 防漏:在 repo 副本上刪檔/空檔必紅、正常樹必綠
│   │   ├── system_real_entry_spec.bats  DinD runner 入口:docker 卡死時等待/清理仍在期限內結束
│   │   ├── justfile_spec.bats    just 文法:根 justfile 只有命名空間、每個 recipe 原封轉發 argv、錯誤來自 just 或腳本本身
│   │   ├── diagram_spec.bats     README 三張 draw.io 圖的單一事實來源守門:存在、是 SVG、無 foreignObject、內嵌 mxfile、README 引用
│   │   ├── ci_yml_spec.bats      ci.yml 兩架構矩陣:每個 job 跑兩種 runner、artifact 依 runner 命名、ci-passed 依賴全部;code／meta 路徑分流、concurrency、prior-run 接線(#688)
│   │   ├── ci_prior_run_spec.bats  lib/ci_prior_run.sh:挑最新 code run、未完成或缺 leg 一律失敗、verify-all 依目前標籤要求(#688)
│   │   ├── auto_merge_spec.bats  lib/auto_merge.sh:標籤路徑 enable、milestone-gate／draft／fork 一律 skip、synchronize 等 disable、里程碑路徑依核准、未知輸入 fail closed(#1149)
│   │   ├── auto_merge_yml_spec.bats  auto-merge.yml 的觸發事件、最小權限、只用 github.token、不 checkout PR 程式碼、--auto --merge --match-head-commit(文字層級,#1149)
│   │   ├── approval_spec.bats    lib/approval.sh、lib/approval_gate.sh:未貼標籤、有標籤無核准、非 OWNER、agent 標記開頭、正確核准(#187);佇列 ref 解析與 PR/merge_group 的 gate 決策、查詢失敗即失敗(#1148)
│   │   ├── attribution_spec.bats  lib/attribution.sh:三種署名行在任何位置、大小寫都抓到並原樣列出,只提到 claude 的一般文字不算(#270)
│   │   ├── commit_attribution_spec.bats  lib/commit_attribution.sh:三種署名、正常訊息、merge commit、範圍外舊 commit 與 PR 說明(#271)
│   │   ├── commit_email_spec.bats  lib/commit_email.sh:noreply 通過、一般 email 失敗、noreply@github.com committer 不豁免 author、偽造日期／web-flow committer 不能繞過、範圍輸入狀態矩陣(事件用到的欄位缺值即擋、另一事件的欄位忽略)與實際檢查的 commit 集合、git log 往返(#234);以 stub 的 gh 測 noreply ID 核對:一致通過、不一致失敗並列出兩個 ID、查詢失敗或回傳非數字判失敗、格式錯誤不查詢即擋、同一 login 一輪只查一次、noreply@github.com committer 與舊式無 ID 地址不查詢(#515)
│   │   ├── milestone_gate_yml_spec.bats  milestone-gate.yml 只剩 issue_comment 重跑觸發:觸發事件、權限、不 checkout、只重跑 ci-passed、job 不與必要檢查同名(文字層級,#1148)
│   │   ├── adr_spec.bats         所有 invariant ADR 的資料驅動格式守門:四節非空、引用 spec 存在、待補揭露
│   │   ├── adr/                  各 ADR 特有的語意斷言(依 ADR 編號分檔:0004、0005、0006、0007、0008、0009、0010、0011、0012、0013)
│   │   │   ├── 0004_spec.bats   ADR 0004 的討論、引用案例、writer、狀態鍵例外與 contract 對齊
│   │   │   ├── 0007_spec.bats   ADR 0007 的機制引用、精確案例名、退出碼文件與 contract 索引守門(#205)
│   │   │   ├── 0008_spec.bats  不變量 5 的 issue、just 命令模型連結、引用案例與介面語意守門
│   │   │   └── 0012_spec.bats  ADR 0012 的引用案例、議題與平台宣稱守門
│   │   ├── contract_spec.bats    doc/contract.md 的形狀:六節依序、每條承諾一行「驗證:」、引用的測試檔存在、十條不變量依序列出負責寫 ADR 的 issue(#202-#211)、相對連結都存在、structure.md 目錄樹列出(#201)
│   │   ├── agent_config_spec.bats  repo 層級 agent 設定(#189,#282):.claude/* symlink、Claude/Codex 共用 Bash hook 清單與 Claude 身分例外、兩者註冊路徑跑得起來、
│   │   │                           不依賴 initialization 路徑、memory 全是實體檔且索引齊全、skill 清單、
│   │   │                           skill / memory 已改成 worktool 語境(doc/agent、doc/adr、無不存在的介面、無斷掉的 [[連結]]、無個人或本機資訊)
│   │   ├── hook/                 .agents/hook/ 每支 hook 與 lib 的 spec(以 stdin JSON 驅動,跟 Claude Code 呼叫方式相同；含 Stop 回覆語言檢查 #281)
│   │   ├── script/               .agents/script/ 的 wait-pr-ci.sh / watch-user-replies.sh spec(gh 以 PATH stub 取代)
│   │   └── fixture/
│   │       ├── entry_driver.sh   在隔離 shell 內驅動 system-real-entry.sh 的單一函式
│   │       ├── apt_origin.mjs / workflow_run.mjs  測試伺服器與 workflow fixture
│   │       ├── handover-routing-1087.json / handover-routing-evidence-1087.json  交接 CI 路由的真實 check 與 run/job 證據
│   │       ├── handover-approval-1210.json  fork 驗收 PR 的 CI 路由與維護者核准待辦證據
│   │       ├── legacy_tmux_references.txt  舊版多工器字樣掃描的逐行允許清單
│   │       ├── realbox_cold_tool.sh / realbox_matrix_just.sh / realbox_shim.sh / realbox_tool.sh
│   │       ├── verify_setup_just.sh / verify_signal.js / verify_signal_anchor.js
│   │       └── adr/              9999-invariant-missing-guard.md / 9999-invariant-missing-section.md
│   ├── matrix/          完整乘積矩陣(bats):CI 必跑、不納入本機推送前 unit gate
│   │   ├── enforce_milestone_gate_approval_spec.bats
│   │   └── enforce_no_attribution_spec.bats  no-attribution hook 的完整署名×位置×來源×包裝矩陣(#270)
│   ├── integration/     整合測試(bats):元件協作,在 Docker 內跑
│   │   ├── smoke_spec.bats
│   │   ├── assemble_spec.bats    以 mock distrobox 驗證 assemble 接線
│   │   ├── setup_spec.bats       setup -> status 來回(暫時 HOME):直接進盒且不啟動多工器、保護 host herdr 設定（#1134）、--auto-enter no、--dry-run、log 與報告一致、受管 command 在桌面式縮減 PATH 下可執行(#175)
│   │   └── enter_spec.bats       首次進盒端到端:just box enter 經過 enter.sh 顯示進度;setup 寫出的 ghostty command 直接進盒且不啟動多工器(假 docker / distrobox,#180)
│   ├── system/          系統測試(bats):真實 distrobox 端到端,分兩組
│   │   ├── real_assemble_spec.bats  shim 組:真實 distrobox 1.8.2.5 + 假容器管理器(不需 DinD)
│   │   ├── real_enter_env_spec.bats shim 組:真實 distrobox-enter --dry-run,setup.sh 寫的 distrobox.conf 區塊讓進盒請求不帶 host pane 的 herdr 環境（#1131）
│   │   ├── real_engine_spec.bats    real-engine 組:真實 docker 引擎(DinD)建出可用 dev 盒
│   │   ├── rootless/     獨立 rootless DinD runner 與盒 HOME、SSH 及 herdr 回歸測試（#1202）
│   │   └── fixture/
│   │       └── fake_container_manager.sh  假 docker:逐一參數記錄、可注入失敗
│   ├── acceptance/      交付/驗收測試(bats):跑交付的公開入口
│   │   └── m2_selfcheck_spec.bats   script/test/selfcheck.sh 對交付 repo 印 ALL PASS(含負向)
│   └── helper/          bats 共用 helper
│       ├── common.bash  路徑常數 + bats-support / bats-assert 載入
│       ├── diagnostics.bash / interrupt_load.bash / realbox_window.bash  驗收診斷、負載與視窗測試 helper
│       └── hook.bash    hook spec 共用:hook_json / run_hook / disable_line
├── dockerfile/
│   ├── Dockerfile.box   system-real 測試盒映像的 herdr 層:BASE_IMAGE 上疊釘選的 herdr(#1126)
│   ├── Dockerfile.rootless-home  rootless Docker 盒 HOME 的離線 ACL 輔助映像（#1202）
│   ├── Dockerfile.agent  `just dev agent codex` 的 docker 容器映像:bash + git + jq + just + docker CLI + 鎖定版 codex(#1163)
│   ├── Dockerfile.test  測試映像(bash + bats + shellcheck + just + jq + 鎖定版 distrobox)
│   └── Dockerfile.system-real  DinD runner 映像(docker:29.8.0-dind + bash + bats 1.14.0 + 同一鎖定版 distrobox)
├── doc/
│   ├── contract.md      對外契約:痛點、做與不做的事、對使用者與相容性的承諾(各附驗證方式)、十條不變量索引(各列負責寫 ADR 的 issue #202-#211,ADR 合併後改連結)(#201)
│   ├── design.md        整體設計、治理、milestone 計畫
│   ├── manifest.md      盒子清單格式、assemble 流程、測試對應、人工驗證
│   ├── workflow.md      Workflow 範本說明:pr-loop(一個 sub-issue -> 一個 PR 的實作/CI/codex/修正迴圈)與 milestone-fanout
│   ├── enter.md         終端自動進盒:just box setup / status 的選項、設定檔、受管區塊、範例 log
│   ├── structure.md     本文件
│   ├── acceptance.md    驗收清單(通用指令 + 各 milestone 的人類驗收項目)
│   ├── agent/           給 agent skill 讀的設定:issue-tracker.md / triage-labels.md / domain.md
│   ├── evidence/        驗收證據、TDD 檢查與負向 fixture；保留既有 review 紀錄，新增審查紀錄放 PR 留言或 .agents/state/
│   │   ├── README.md / verify-image.md / 363-review-round-1.md / 607-review-round-1.md
│   │   ├── tdd.sh / tdd.awk
│   │   └── negative/    empty-red-block.md / wrong-order.md
│   └── diagram/         README 嵌入的 draw.io 圖;`.drawio.svg` 同時是圖與可編輯原始檔(單一事實來源,
│       │                純 SVG 文字、無 foreignObject,GitHub 可直接顯示;以 Docker 內的 drawio 匯出,host 不裝 draw.io)
│       ├── architecture.drawio.svg  架構:host -> distrobox -> dev 盒、盒子 HOME、ghostty -> enter.sh wrapper -> distrobox enter dev -> fish(不自動啟動多工器，#179)
│       ├── flow.drawio.svg          流程:clone -> just test -> just box assemble -> 進盒 -> 日常;CI matrix -> ci-passed
│       └── milestone.drawio.svg     milestone:M1-M17 順序、每段之間的人類 gate、目前位置
├── .agents/             agent 設定的實體檔(repo 層級:不依賴別的 repo、不在使用者層級建立任何東西;#189)
│   ├── hook/            agent hook(test-must-use-docker、enforce_long_job_timeout、check_main_fresh_before_worktree、
│   │   │                remind_main_sync、enforce_gh_body_file、enforce_no_local_paths、enforce_milestone_gate_approval、
│   │   │                enforce_main_checkout_readonly、enforce_main_session_coordinates_only(主 session 只協調,#416)、
│   │   │                enforce_codex_round_cap、enforce_codex_via_workflow(主 session 派工限制與 agent_id 子代理例外,#366)、
│   │   │                enforce_scope_on_guard_issues、enforce_issue_milestone、enforce_no_attribution、
│   │   │                enforce_shellcheck_disable_approval、
│   │   │                enforce_cpu_capacity(Workflow 或背景 Agent 啟動前檢查 CPU 壓力與測試容器數,#244;
│   │   │                容器上限依 nproc 與 MemTotal 推算、下限 2,可用 CPU_GATE_CONTAINERS_LIMIT 覆寫,#1100)、
│   │   │                enforce_tdd_commit(git commit 前依暫存區檢查 TDD 的測試與垂直切片,#268)、
│   │   │                worktree_create、remind_workflow_tdd、remind_no_emoji、enforce_reply_language(Claude Stop 回覆語言,#281)、
│   │   │                codex_apply_patch(Codex 編輯轉接層,#282))
│   │   └── lib/         hook 共用 lib(hook_bootstrap.sh、subcommand.sh、issue_body.sh);hook 以自身位置 source,不碰 repo 的 lib/
│   ├── script/justfile.dev 開發者入口，列出 agent、job、worktree
│   ├── script/job.sh    共用脫離行程的 job start／wait／status；justfile.job 提供 just dev job，state 在 .agents/state/job/<name>/
│   ├── script/monitor/  agent 用的 Monitor 腳本:wait-pr-ci.sh(等 PR 的 ci-passed)、watch-user-replies.sh
│   │                    (state 預設在被 gitignore 的 .agents/state/)
│   ├── script/worktree/ prune-merged.sh：先 fetch origin；預設 dry-run，--apply 才清除已合併且乾淨的 linked worktree（#392）
│   │                    justfile.worktree 提供 just dev worktree prune-merged，參數原樣轉發
│   ├── skills/          agent skill 的實體檔:i-have-adhd(#191)+ 工程類 skill(tdd、triage、wait-pr-ci ...,#189)
│   └── memory/          agent memory 的實體檔 + MEMORY.md 索引
├── .claude/
│   ├── settings.json    進版控的 hook 註冊,一律 ${CLAUDE_PROJECT_DIR}/.claude/hook/<名稱>.sh
│   ├── hook             -> ../.agents/hook(以下四個都是相對 symlink,真檔在 .agents/)
│   ├── script           -> ../.agents/script
│   ├── skills           -> ../.agents/skills(Claude Code 從專案目錄載入 skill)
│   ├── memory           -> ../.agents/memory
│   └── workflows/       Claude Code Workflow 範本(見 doc/workflow.md)
│       ├── pr-loop.js
│       └── milestone-fanout.js
├── .gemini/
│   └── settings.json    Gemini BeforeTool 留言 hook 註冊
├── .codex/
│   └── hooks.json       Codex repo hook 註冊:Bash 共用 Claude PreToolUse Bash hook，但排除 Claude 主 session 身分 guard；apply_patch 經轉接層跑 Edit/Write hook
├── .vscode/
│   └── extensions.json  推薦 `hediet.vscode-drawio`:在 VS Code 內就地編輯 `doc/diagram/*.drawio.svg`
├── AGENTS.md            給 agent 的 repo 約定(Agent skills、決議流程、git 慣例、shell 慣例);CLAUDE.md 是指向它的 symlink
├── justfile             使用者介面入口:四個 `mod?`(test / box / dev / clean)+ `default`(= just --list)
└── .github/workflows/
    ├── ci.yml           GitHub Actions:push / PR 到 main 時跑全部 gate + commit-email + commit-attribution + commit-refs + review-log；milestone-gate PR 加跑 verify-all，由 ci-passed 彙總；merge_group(merge queue)事件走 code 路徑(#1145);只改 PR 說明／標題／標籤時走 meta 路徑,跳過測試 tier、改要求同一 head sha 最新 code run 全綠(#688)
    ├── auto-merge.yml   `ready-to-merge` 標籤(或里程碑 PR 的維護者核准留言)觸發,以 github-actions[bot] 啟用 auto-merge(#1149)
    └── milestone-gate.yml  PR 留言事件時重跑最新 ci.yml 的 `ci-passed` job(核准檢查已併入 ci-passed,#1148)
```

命名採全單數(沿用 init_ubuntu 慣例):`test/`、`script/`、`doc/`、`lib/`、
`box/`、`tool/`、`dockerfile/`。`script/` 之下依**動作**分目錄(`test/`、
`box/`),而不是依 ci/cd 之類的流程角色。
`script/` 與 `.agents/script/` 的可執行腳本必須放在類型子目錄內，
不得直接放在頂層；#550 指定的共用 `.agents/script/job.sh` 是唯一例外。
agent 的 Monitor 腳本放在 `.agents/script/monitor/`。

`.agents/script/network/wait-ubuntu-dns.sh -- <命令>` 在執行前有界等待 Ubuntu 三個來源網域由主機解析；僅檢查主機 resolver，不保證容器 DNS 或服務可用。不得用來包住還原或清理命令。
`just test lint` 在 Docker 內檢查此規則，違反時列出檔名並失敗；
`just test script-layout [--root <repo>]` 可指定檢查目錄，參數驗證與 help 由腳本負責。

版本產物不得包含 `*.bak`、`*.orig`、`*.rej`、`*.log` 或任一層的
`_backup/`、`review_log/` 目錄。清單只定義於
`script/test/check-script-layout.sh` 的 `ARTIFACT_PATTERNS`，lint 檢查已追蹤
及未被 ignore 的未追蹤路徑；已追蹤檔案即使符合 ignore 規則仍會檢查。
本機已被 ignore 的未追蹤狀態檔不納入版本產物檢查。
為支援 linked worktree，host 執行器先以 Git 產生 NUL 分隔的路徑清單，
暫存於 `.agents/state/`，容器用此清單檢查產物，結束後移除；
不需掛載其他 checkout 的 Git metadata。

workspace 版面以 main checkout 的上一層為根:`<workspace>/src` 只放 main 的最新
commit,所有分支 worktree 放在 `<workspace>/.worktree/<name>`,agent 暫存檔放在
`<workspace>/.worktree/.scratch/<name>`。repo checkout 內不建立 worktree 或 scratch。
舊 `<workspace>/worktree/` 下的 linked worktree 由維護者在使用結束後遷移。
維護者在終端機從主 checkout 執行 `mkdir -p ../.worktree`，再針對各 worktree 執行
`git worktree move ../worktree/<name> ../.worktree/<name>`。

## Agent hook

`enforce_ghostty_gui.sh` 僅在 Bash 原始指令文字含 `ghostty`（不分大小寫）時
追蹤視窗；PreToolUse 記錄快照，PostToolUse／PostToolUseFailure 比對並以 HUP
關閉新增的 Ghostty 直接子 shell，既有視窗不受影響。原始文字比對涵蓋
`env`、`timeout`、`bash -c` 與 heredoc 包裝，也包含文件文字中的提及。
無關指令在前後事件都略過追蹤，不需要快照；符合條件的指令缺少快照時明確報錯。
對 Ghostty 行程發訊號的阻擋維持不變，包含原始文字未提及 Ghostty 的數字 PID。

已知限制：agent 執行提到 ghostty 的指令期間，維護者剛好自己開的新視窗可能會被一起關掉。
原始指令未提及 ghostty、但腳本內部開的視窗，由腳本自己負責關閉。
背景指令在 PostToolUse 之後才開的視窗不會被清理；PostToolUse／PostToolUseFailure
未觸發時，快照會留在被 gitignore 的 `.agents/state/ghostty-windows/`。

`.codex/hooks.json` 以 `Bash` matcher 註冊 `.claude/settings.json` 裡共用的
PreToolUse Bash hook，但排除 `enforce_main_session_coordinates_only.sh`：Codex 的
hook payload 沒有 Claude 的 `agent_id`，不能以此判斷主 session 與實作者。
command 每次從 `git rev-parse --show-toplevel` 解析目前
worktree 的 repo root，再執行同一份 `.agents/hook/` 腳本，不依賴
`CLAUDE_PROJECT_DIR`。留言 guard 在 Codex command 末尾傳入 `codex`，
Claude 預設傳入 `claude`。`test/unit/agent_config_spec.bats` 排除上述 Claude 身分
guard 後比較兩份 Bash 清單，所以其他共用 hook 漏登 Codex 時會失敗。

`.agents/hooks.json` 在 agy 的 `PreToolUse`／`run_command` 註冊
`.agents/hook/agy_comment.sh`，把實測的 `toolCall.args.CommandLine`、`Cwd`
轉成 Bash payload。`.gemini/settings.json` 在 `BeforeTool`／`run_shell_command`
註冊 `.agents/hook/gemini_comment.sh`，沿用 `tool_input.command`。
兩者分別傳入 `agy`、`gemini`。agy 將共用 hook 的拒絕與 stderr 理由轉成
stdout 的 `{"decision":"deny","reason":"..."}`，以 exit 0 交給 CLI 解析；
通過時維持靜默，保留既有權限檢查。Gemini 沿用 exit 2、stderr 拒絕工具。
agy 出口契約見[官方文件](https://antigravity.google/docs/hooks)。
四家共用 `enforce_milestone_gate_approval.sh` 的留言內容與 shell 解析，
以及 `lib/approval.sh` 的自身標記判定；去掉前導空白後，只放行自己的
`[claude]`、`[codex]`、`[agy]` 或 `[gemini]`，外家標記仍拒絕。

2026-10-01 的 headless 實測及環境限制記在
[#242 實測留言](https://github.com/ycpss91255/worktool/issues/242#issuecomment-5928231226)
與 [agy 拒絕格式更正及實機驗證](https://github.com/ycpss91255/worktool/issues/242#issuecomment-5928827779)。
Codex 在 worktree 子路徑下，即使加 bypass 與 `--no-daemon`，仍未證明本
worktree 的新版留言 hook 被載入；不能只憑 PreToolUse 事件存在判定安全。
因此 headless 啟動使用 `just dev agent codex -- <Codex 參數...>`：codex 跑在
docker 容器內（`dockerfile/Dockerfile.agent`，host 只需 docker、git、just；
repo hooks 要的 jq 在容器內，host 不必有，#1163）。容器以相同路徑掛載
worktree（與連結 worktree 所屬的主 clone .git），以呼叫者的 uid:gid 執行，
掛載 host 的 docker socket（`DOCKER_HOST`，預設 `/var/run/docker.sock`；
docker-outside-of-docker，容器內 `just test` 啟動的測試容器由 host 的
docker 管理），並掛載 CODEX_HOME（預設 `~/.codex`）沿用登入狀態與 hooks 信任設定。
呼叫者的 GitHub token 四種（`GH_TOKEN`、`GITHUB_TOKEN` 與兩個 enterprise 版）與 gh 設定都不傳入容器，使用 `.agents/state/` 下的空 HOME、
GH_CONFIG_DIR 與 XDG_CONFIG_HOME，退出刪除暫存目錄。codex 改用自己的唯讀帳號 `ycpss91256-agent`（`WORKTOOL_CODEX_GH_USER` 可改，#1164）：
host 以 `gh auth token --user` 取 token，寫成 0600 的 `hosts.yml` 放進 scratch 的 GH_CONFIG_DIR（codex 會濾掉名稱含 TOKEN 的環境變數，所以不用環境變數）；
取不到 token 就 exit 1。容器內 git 以 `gh auth git-credential` 認證；因為該帳號對本 repo 只有 pull 權限，
codex push 要推到它自己的 fork：`git push https://github.com/ycpss91256-agent/worktool.git <分支>`，再從 fork 開 PR。credential helper 對任何 github.com URL 都有效，擋住 push 到主 repo 的是帳號的 pull-only 權限；token 以明文（0600）留在 `.agents/state/` 的 scratch 目錄直到退出。
沒有建立使用者層級設定。這隔離預設 gh 認證，仍保留網路；不是阻止同一使用者
刻意指定原始憑證絕對路徑的 sandbox，沿用 #242／#190 的已知限制。
原始 Codex read-only sandbox 在此主機遭 bubblewrap 拒絕，agy sandbox
也拒絕探測命令，因此不能宣稱其 sandbox 內的憑證或網路可達性已驗證。

Codex 的檔案編輯以 `apply_patch` 傳入整份 patch；
`.agents/hook/codex_apply_patch.sh` 將 Add、Update、Delete 與 Move 拆成逐檔的
Claude-style `Write` / `Edit` payload，再依 `.claude/settings.json` 執行現有
Edit/Write hooks，但跳過依賴 Claude `agent_id` 的
`enforce_main_session_coordinates_only.sh`。轉接層做格式轉換、dispatch 與此身分
guard 的排除，不複製
`enforce_shellcheck_disable_approval.sh`、`enforce_main_checkout_readonly.sh` 等 hook
的判定；因此 Codex 對主 checkout 的 `apply_patch` 也會被同一規則擋下。

`.agents/hook/enforce_main_checkout_readonly.sh` 把 `git rev-parse --git-dir` 與
`--git-common-dir` 相同的 working tree 判為主 checkout。Claude 的檔案編輯工具與
Codex 的 `apply_patch` 不得寫入其中（僅 `.agents/memory/` 例外）；linked worktree
位於 repo 同層的 `.worktree/`，不在主 checkout 內。Bash
裡會改動 working tree 的 git 指令同樣拒絕，包含經 `git -C`、`bash -c` 或
`eval` 指定的呼叫。`git fetch`、`git pull --ff-only`、指定的 `git worktree`
管理動作、唯讀 git 指令與 `gh` 仍可在主 checkout 執行。

`.agents/hook/enforce_main_session_coordinates_only.sh` 在 PreToolUse 檢查 Bash 與
Edit、Write、MultiEdit、NotebookEdit。主 session（沒有非空字串 `agent_id`）只負責
協調：禁止 `git commit|merge|rebase|push|cherry-pick|revert|am|reset|restore|stash|apply`、
`git checkout -- <path>`、`just test ...`（含 `test::*` 與
recipe 前的 just 選項）、Docker 裡的 bats，以及編輯主 checkout
同層 `.worktree/` 與遷移前的 `worktree/` 下的檔案。檔案路徑依 `cwd` 解讀、正規化並解析既有 symlink；
從 Git 共用目錄定位主 checkout，因此從 linked worktree 呼叫也適用。

仍允許 `gh` 留言、review、merge、issue 操作、唯讀 git、`git fetch`、
`git pull --ff-only`（不得搭配改變合併模式的旗標）、`git worktree add|remove|prune|list`，
以及 `.agents/memory/` 和 repo、`.worktree/`、舊 `worktree/` 以外的工作檔。原有主 checkout 唯讀
hook 繼續限制主 checkout 的寫入。拒絕訊息指出應使用 `pr-loop`、`milestone-fanout`
或 `milestone-handover`。這個 guard 的 Bash 註冊只套用 Claude；Codex 的
檔案編輯轉接沿用 Claude 的 Edit／Write 註冊，但明確跳過此 guard，避免把
缺少 `agent_id` 的 Codex 實作者誤判成主 session。ShellCheck 與主 checkout
唯讀 guard 仍照常執行。

`just --list test` 只列出 recipes，因此直接呼叫時放行，可帶既有支援的 just 全域選項。
多帶動詞或參數的呼叫仍須交由 Workflow。

身分例外與 `enforce_codex_via_workflow.sh` 共用 `hook_bootstrap.sh` 的
`hook_subagent_call`：只以 hook 輸入的非空字串 `agent_id` 放行 workflow／sub-agent；
不讀 transcript，不採用環境變數或 `agent_type` 當身分。這是合作代理的守門規則，
不提供身分認證。

Bash 檢查沿用 `subcommand.sh` 的指令拆解；直接指令包含引號、常見 wrapper、
`timeout` 與 git／just 全域選項仍會檢查。`eval`、`bash -c`、`xargs`、shell
heredoc／here-string 或 inline 直譯器含有受限動作時採封閉規則；帶引號的 xargs
指令也會拆解，影響 git／just 動作判定的參數有 shell 展開或未知全域旗標時拒絕；
明確唯讀的 git 子指令與 `fetch` 的資料參數可展開，內嵌的指令替換仍會逐一檢查。
間接執行的 raw-text tripwire 涵蓋 `just ... test`（含
namespace 與 recipe 前的選項），可能連純文字提及或 help 也拒絕；上述唯讀
列表例外只適用於可直接解析的呼叫。無受限動作的日常指令放行。
`bash`／`sh` 的腳本路徑或路徑前的選項（含選項值）有 shell 展開時一律拒絕。
執行字面路徑的腳本時，依 payload 的 `cwd` 讀取該檔；內容以與 raw-text tripwire
共用的正規表示式檢查 `just ... test`，含 just 選項、多個空白、
註解與 help 文字。符合就拒絕，檔案不存在、不是一般檔案或讀取失敗也拒絕。
不相關的字面路徑腳本放行，不執行、不遞迴追查腳本內容；workflow／sub-agent
仍依上述 `agent_id` 例外放行。已知限制：腳本再呼叫別的腳本、經 python 等其他
直譯器執行檔案、自訂 just recipe、編碼或執行時
組出的指令仍不在靜態檢查範圍內。

本次對齊仍有事件差異：Claude 的 `UserPromptSubmit`、`WorktreeCreate` 與 `Stop`
在此 Codex 接線沒有對應事件，因此不註冊；`enforce_reply_language.sh` 只接 Claude
的 `Stop`，不是 PreToolUse Bash hook。自動化呼叫 Codex 時帶
`--dangerously-bypass-hook-trust`；這表示呼叫端明確信任 repo hook，而 hook 來源與
變更由 PR review 把關。

## 使用者介面:`just`(base 模型)

`just` 就是 worktool 的使用者介面,介面模型沿用
[ycpss91255-docker/base](https://github.com/ycpss91255-docker/base)
(ADR-00000005/10/11),原則如下:

- **零特例**:根 `justfile` 只有 `mod?` 行(每個動作一個命名空間)加一個
  `default`(= `just --list`);根層沒有任何其他 recipe。
- **動作命名的命名空間**：各 module 與腳本位置見下表；不用 ci / cd 這種流程角色。
- **min -> max**:不帶參數的 `just test` 跑**全部**(CI 跑的一切);子 recipe
  與旗標只用來**縮小**範圍。
- **薄轉發**:每個 recipe 只是把 `*args` 原封不動(`set positional-arguments`
  + `"$@"`,argv 邊界保留)交給背後的腳本;**所有**驗證、用法文字、選項清單、
  `--help` 都在腳本裡。justfile 永遠不印用法、不印 `valid: ...` 之類的清單。
- **每個命名空間有自己的 `default`**；help 與工作目錄依各 module 而定，見下表。

| 命名空間 | module 與腳本目錄 | `default` | help 入口 | `set working-directory` |
| --- | --- | --- | --- | --- |
| `test` | `script/test/` | 跑全部 CI 步驟 | `help`（alias `h`） | `'../..'` |
| `box` | `script/box/` | 列出動詞 | `help`（alias `h`） | `'../..'` |
| `clean` | `script/clean/` | 列出動詞 | 無；各動詞用 `--help` | `'../..'` |
| `dev` | `.agents/script/` | 列出動詞 | 無；各動詞用 `--help` | `'../..'` |
| `dev agent` | `script/agent/` | 列出動詞 | 無；各動詞用 `--help` | `'../..'` |
| `dev worktree` | `.agents/script/worktree/` | 列出動詞 | 無；各動詞用 `--help` | `'../../..'` |
| `dev job` | `.agents/script/` | 列出動詞 | `help`（無 alias `h`） | `'../..'` |

沒有 `just` 的機器上直接呼叫腳本效果完全相同(`./script/test/test.sh --unit`、
`./script/box/assemble.sh --dry-run`),`just` 只是它們的介面。

| 指令 | 實際執行 |
|------|----------|
| `just` | `just --list`(列出命名空間) |
| `just dev` | 列出開發者命名空間 |
| `just dev job` | 列出共用 job 動作 |
| `just dev job start <name> -- <cmd...>` | 脫離行程啟動工作；pid、log、rc 在 `.agents/state/job/<name>/`，名稱不得覆寫 |
| `just dev job wait <name> [--max-seconds N]` | 單次阻塞收集結果與尾段／失敗段落；成功 0、失敗 1、仍執行 124、參數錯誤 2 |
| `just dev job status <name>` | 不阻塞回報 success／failed／running；退出碼分別 0／1／124 |
| `just dev job help [args...]` | job.sh 驗證整份參數後顯示 help |
| `just dev worktree` | 列出 worktree 動作 |
| `just dev worktree prune-merged [args]` | 清理已合併的 linked worktree，預設預覽 |
| `just dev agent` | 列出 agent 啟動動作 |
| `just dev agent codex [--help] -- <Codex 參數...>` | `./script/agent/codex.sh`（在 docker 容器內用 Codex 專屬 GitHub 帳號啟動 codex；`--` 後原樣轉發） |
| `just clean` | 列出清理動作 |
| `just clean docker [--all]` | `./script/clean/docker.sh [args]`，先列出再刪除閒置資源，跳過並列出活躍輪次。預設保留共用映像，`--all` 連未使用的共用映像一起清除。 |
| `just test` | `./script/test/test.sh`(全部:lint、unit、matrix、integration、system、acceptance、system-real,依序、遇錯即停) |
| `just test verify-env [--help]` | `./script/test/verify-env.sh [args]`（建置真實驗收映像，驗證 uid 1001 bind mount 的 Git checkout 與 host 工具） |
| `just test verify-all [--help]` | `./script/test/verify-all.sh [args]`（與 CI 的 `verify-all` 相同，在 `worktool-verify:run-<uuid>` 中執行 `just test accept-all`；checkout 在容器內外同一絕對路徑，linked worktree 另以唯讀掛載 Git common dir） |
| `just test build [args]` | `./script/test/test.sh --build [args]` |
| `just test lint [args]` | `./script/test/test.sh --lint [args]` |
| `just test script-layout [args]` | `./script/test/check-script-layout.sh [args]`（檢查腳本版面） |
| `just test guards [args]` | `./script/test/test.sh --guards [args]`（執行 `test.sh` 的共用全 repo 守門清單） |
| `just test changed [--base <ref>]` | `./script/test/test.sh --changed [--base <ref>]`（預設比較 `origin/main`；一律跑 lint，執行改到或映射到的 unit 與 matrix spec；改到 `script/`、`lib/`、`box/`、`justfile*`、`doc/adr/` 時加跑整份守門清單；無法判定影響、缺少映射 spec、測試基礎設施變更或無法讀取 diff 時，列出檔名（若可取得）與原因，提示交由 CI 驗證；integration、system、system-real、acceptance 與需建映像的驗證只提示交由 CI） |
| `just test unit [spec...] [--filter REGEX]` | `./script/test/test.sh --unit [spec...] [--filter REGEX]` |
| `just test matrix [spec...] [--filter REGEX]` | `./script/test/test.sh --matrix [spec...] [--filter REGEX]` |
| `just test integration [spec...] [--filter REGEX]` | `./script/test/test.sh --integration [spec...] [--filter REGEX]` |
| `just test system [spec...] [--filter REGEX]` | `./script/test/test.sh --system [spec...] [--filter REGEX]` |
| `just test system-real [args]` | `./script/test/test.sh --system-real [args]` |
| `just test acceptance [spec...] [--filter REGEX]` | `./script/test/test.sh --acceptance [spec...] [--filter REGEX]` |
| `just test selfcheck [args]` | `./script/test/selfcheck.sh [args]`(`--root X` 直接透傳) |
| `just test isolation [args]` | `./script/test/isolation.sh [args]`(tier 隔離守門,`--seed N` 重現順序;見 ADR-0018) |
| `just test help` / `just test h` | `./script/test/test.sh --help` |
| `just test accept-all [args]` | `./script/verify/all.sh [args]`（依序驗證所有非實機群組） |
| `just test setup [args]` | `./script/verify/setup.sh [args]`（在暫存 HOME 驗證設定與狀態） |
| `just test diagram [args]` | `./script/verify/diagram.sh [args]`（檢查圖面及 README 引用） |
| `just test ui [args]` | `./script/verify/ui.sh [args]`（檢查 box 動詞與 help） |
| `just test gate [args]` | `./script/verify/gate.sh [args]`（檢查自動 gate 與 TDD 證據） |
| `just test evidence [args]` | `./script/verify/evidence.sh [args]`（查驗 M3 外部 CI 與流程證據） |
| `just test realbox [args]` | `./script/verify/realbox.sh [args]`（在測試機直接執行實機驗收；需 `--allow-real-box`）。5.2 視窗搜尋預算為 20 秒，清理共用期限為 10 秒，詳見 [驗收](acceptance.md) |
| `just test publish [args] <紀錄檔>` | `./script/verify/publish.sh [args] <紀錄檔>`（開發機發佈實機紀錄到 #22 並逐位元組讀回驗證；測試機不需要 gh） |
| `just box` | 列出 box 的動詞(`just --justfile script/box/justfile.box --list`) |
| `just box assemble [args]` | `./script/box/assemble.sh [args]`(`--dry-run`、`--file <清單>`、`--home <路徑>`、`--help`) |
| `just box bench [args]` | `./script/box/bench.sh [args]`（效能量測） |
| `just box setup [args]` | `./script/box/setup.sh [args]`(`--auto-enter yes\|no`、`--terminal ghostty\|none`、`--box <名稱>`、`--distrobox <路徑>`、`--dry-run`、`--help`;見 [`enter.md`](enter.md)) |
| `just box status [args]` | `./script/box/status.sh [args]`(`--help`) |
| `just box enter [args]` | `./script/box/enter.sh [args]`(`--box <名稱>`、`--distrobox <路徑>`、`--timeout <秒>`、`-- <指令>...`、`--help`;見 [`enter.md`](enter.md)) |
| `just box help` / `just box h` | 依序 `./script/box/assemble.sh --help`、`./script/box/bench.sh --help`、`./script/box/setup.sh --help`、`./script/box/status.sh --help`、`./script/box/enter.sh --help` |

`start` 以暫存檔改名原子發布 pid；`wait` 在 pid 尚未發布時視為啟動中，仍受 `--max-seconds` 限制，不會誤報 worker 異常結束。

錯誤來源分兩種,都不是 justfile 印的:`just test bogus` 是 just 自己的
「does not contain recipe」(exit 1),什麼都不會跑;`just box assemble --bogus`
是 `assemble.sh` 自己的 `assemble.sh: unknown option '--bogus' (see --help)`
(exit 2),同樣在任何東西執行之前就拒絕。`test.sh` / `selfcheck.sh` /
`setup.sh` / `status.sh` 的未知選項也是同一形式(`<腳本>: unknown option '<x>'
(see --help)`,exit 2)。

`just box assemble` 的例子:`just box assemble --dry-run` 印出
`distrobox assemble create --file box/dev.ini`;
`just box assemble --dry-run --file /tmp/a.ini` 對 `/tmp/a.ini` 做驗證(壞清單會以
exit 1 印出 `[ERROR] manifest missing required key 'image' ...`);
`just box assemble` 真的 assemble 盒子。

盒子使用獨立 HOME,預設 `~/<盒名>-box`(dev 盒 = `~/dev-box`),建盒時可用
`just box assemble --home <路徑>` 指定;容器建立後要換 HOME 只能刪盒重建,
既有盒子若指定不同 HOME 會拒絕,不自動重建。tool config 留在盒子 HOME,
user config 以 symlink 從 host 帶入;解析、記錄與連結規則見
[`manifest.md`](manifest.md)「盒子的 HOME」與「user config 連結」。

`just box setup` / `just box status` 的例子與每個決策的 `[INFO]` log 見
[`enter.md`](enter.md)「進盒設定」。

## 測試策略對應

四層測試金字塔見 [`design.md`](design.md)「測試策略」;每一層驗證什麼、延後
什麼,詳見 [`manifest.md`](manifest.md)「測試對應」。M2 落地:

- 單元(unit):`test/unit/*.bats` —— `log_spec.bats` 驗證 `lib/log.sh`;
  `manifest_spec.bats` 驗證清單解析/驗證;`assemble_spec.bats` 驗證 dry-run 的
  指令組裝與 CLI;`test_sh_spec.bats` 以假 `docker` 驗證 `test.sh` 的 host 端
  CLI(無旗標的順序、遇錯即停、`--help`、未知選項);`selfcheck_spec.bats`
  驗證 `selfcheck.sh` 在新版面下仍找得到 `script/box/assemble.sh`;
  `justfile_spec.bats` 以 stub 腳本驗證整套 just 文法的轉發;`diagram_spec.bats`
  守住 README 三張 draw.io 圖的單一事實來源(`doc/diagram/*.drawio.svg` 存在、是
  SVG、不含 `<foreignObject>`、內嵌 `mxfile`、README 以連到 app.diagrams.net 的圖
  嵌入、`.vscode/extensions.json` 推薦 `hediet.vscode-drawio`)。
- 矩陣(matrix):`test/matrix/*.bats` —— CI 必跑的完整乘積覆蓋;
  unit 只保留每個維度的代表路徑,避免本機每次推送前重複承擔完整矩陣成本。
- 整合(integration):`test/integration/*.bats` —— `smoke_spec.bats` 證明 Docker
  harness 能跑;`assemble_spec.bats` 以 mock `distrobox` 證明 assemble 端到端接線
  (`distrobox assemble create --file box/dev.ini`)。
- 系統(system),兩組:
  - shim 組 `test/system/real_assemble_spec.bats` —— 在測試映像內跑**真正
    的、鎖定版本的 distrobox**(1.8.2.5),容器管理器換成假的 `docker`
    (`test/system/fixture/fake_container_manager.sh`),斷言真正抵達管理器的
    create 請求帶有 `dev` / `ubuntu:26.04` / `ripgrep fzf fish`,也驗證 realbox 5.1
    隔離設定後仍能送出含兩個 host Herdr 遮蔽掛載的 create 請求。
    這組測試不需要 docker-in-docker,不證明映像可拉、套件可裝、盒子可用。
  - real-engine 組 `test/system/real_engine_spec.bats` —— 在專用的 docker-in-docker
    runner(`dockerfile/Dockerfile.system-real`,`docker run --rm --privileged`,
    入口 `script/test/system-real-entry.sh` 起巢狀 dockerd)內,以同一鎖定版 distrobox
    與**真實 docker 引擎**把交付的 `box/dev.ini` 建成真正的 `dev` 盒
    (`ubuntu:26.04`),斷言 `distrobox enter dev -- rg --version` / `fzf --version`
    / `fish --version` 成功(fish 是 M3 #160 加的 auto-enter 前提,設定留 M5)、盒內 `herdr --version` 印出釘選版本、首次進盒的安裝紀錄與二進位檔 SHA-256 符合釘選、盒內 `command -v tmux` 找不到舊版多工器（#1128 移除套件的回歸檢查）、以 `fish -c exit` 量的進盒延遲 gate 達標、第二次 assemble 冪等、
    `distrobox rm -f dev` 清理乾淨;慢(約 2-3 分鐘)。
    測試建立的容器/映像/volume 都在巢狀 daemon 內、隨 runner 銷毀,host daemon
    也會清除本輪 runner 映像與專屬建置快取(見
    [`manifest.md`](manifest.md)「測試對應」的精確說明)。**這一組證明盒子可用**
    (驗證邊界:套件在第一次 `distrobox enter` 時才初始化,測試證明的是
    「assemble 後 enter 可完成初始化並使用工具」)。
- 交付/驗收(acceptance):`test/acceptance/m2_selfcheck_spec.bats` —— 直接執行
  交付的公開入口 `script/test/selfcheck.sh`,斷言它對交付的 repo 印 `ALL PASS`、
  exit 0;以「清單壞掉」與「包裝器跳過驗證」負向案例證明判定不是空的。仍需要真實
  機器的驗收項目(效能、非 root、GPU)留在 [`manifest.md`](manifest.md)「M2 驗收
  紀錄」與 M3/M5。

## 執行 gate(全部在 Docker 內)

所有測試都在 Docker 容器內執行,host 不安裝任何套件。前置需求:host 需有
`docker` 與 `just`(`just` 是使用者的通用介面,見 design.md「決策」);沒有 `just`
的機器上可直接呼叫底層實作 `./script/test/test.sh --lint` / `--unit` /
`--matrix` / `--integration` / `--system` / `--acceptance` / `--system-real`(或不帶旗標跑全部)
效果完全相同;`./script/test/test.sh --help` 列出全部選項。

```bash
# ShellCheck 檢查所有 *.sh 與 *.bats
just test lint

# 單元測試(test/unit/*.bats)
just test unit

# 完整乘積矩陣(test/matrix/*.bats;CI 必跑,本機推送前不必跑)
just test matrix

# 整合測試(test/integration/*.bats)
just test integration

# 系統測試,shim 組(test/system/*.bats 扣除 real_engine_spec;真實 distrobox + 假容器管理器)
just test system

# 交付/驗收測試(test/acceptance/*.bats;跑交付的 script/test/selfcheck.sh)
just test acceptance

# 系統測試,real-engine 組(test/system/real_engine_spec.bats;docker-in-docker,
# --privileged,慢;唯一需要 --privileged 的 tier)
just test system-real

# 全部(lint、unit、matrix、integration、system、acceptance、system-real,依序,遇到第一個
# 失敗就停):與 CI 完全相同
just test

# 跑交付的一鍵自檢(host 直接跑,不進容器)
just test selfcheck
```

本機建置需要 Docker Buildx。每輪使用獨立的 `docker-container` builder，結束時連同快取移除。
`worktool-test:local` 與 `worktool-agent:local` 依 Dockerfile 的 SHA-256 標籤重用。
`just test build` 不強制重建，`alpine:latest` 等上游更新不會改變雜湊。
要重新抓取基底，先等測試和 agent 結束，再執行 `just clean docker --all` 與 `just test build`。下一次啟動 agent 時也會重建其映像。
`just test build` 可預先準備測試映像。Ghostty、system-real、verify 使用 `run-<uuid>`，
成功、失敗、INT、TERM、HUP 都清理本輪資源，外部預建映像由提供者管理。
`just test verify-env` 和 `just test verify-all` 各自建置，後者提供預建映像給內層測試。
手動補清用 `just clean docker`。啟動器持有 `.agents/state/worktool-run-<uuid>.lock` 的 flock。強制終止後，清理指令取得同一把鎖才能刪除孤兒 builder 和狀態卷。鎖仍被持有時跳過該輪。缺少鎖檔或 flock 時會列出手動指令，請先確認原工作樹已停止使用。其他專案與預設 builder 的快取不在清理範圍。
`--all` 也會清除未使用的 `worktool-rootless-home:*`。驗收入口只在 `just test` 已註冊 Docker 清理機制且逾時或中斷時，預留 5 秒停止容器與 10 秒刪除映像及 builder。

底層由 `script/test/test.sh` 驅動(`just test` 只是它的介面):host 端旗標
(`--lint` / `--unit` / `--matrix` / `--integration` / `--system` / `--acceptance`)會把對應的
容器內旗標(`--ci-lint` / `--ci-unit` / `--ci-matrix` / `--ci-integration` / `--ci-system` /
`--ci-acceptance`)丟進掛載 `/source` 的一次性容器執行;`--system-real`
則以 `docker run --rm --privileged` 啟動 DinD runner,由 runner 入口
`script/test/system-real-entry.sh` 起巢狀 dockerd、等 `docker info` 就緒後再呼叫
`--ci-system-real`,結束時清理盒子並停掉 dockerd(巢狀 daemon 內的一切隨 runner
容器銷毀;本機會清除本輪 runner 映像與建置快取;入口對 `docker info` /
`docker ps` / `distrobox rm` / `docker rm` 的每一次呼叫都各自包在 `timeout` 內,
等待迴圈以 `WORKTOOL_DOCKERD_READY_TIMEOUT` 為權威總期限——就緒探測失敗或成功都一樣:
探測成功後的引擎資訊查詢只拿得到**剩餘**的就緒預算,預算用完就直接略過並說明,
整個等待的最壞情況固定為期限 + 5 秒 kill 寬限 + 1 秒,daemon 卡死也不會把本機
執行拖過期限;`WORKTOOL_DOCKERD_READY_TIMEOUT` / `WORKTOOL_DOCKER_CALL_TIMEOUT`
在起 dockerd 之前就先驗證必須是正整數,`0`(等於 `timeout` 無上限)、負數、非數字
一律直接失敗;清理時若查不到剩餘容器數(`docker ps` 失敗或逾時)會如實印出
`unknown (query failed)` 而不是假的 `0`)。`test.sh` 會先把整條命令列解析完才開始
執行,未知選項在任何 docker 呼叫之前就以 exit 2 拒絕。每一層 bats gate(含兩個
系統組)都在 `test.sh` 的 `_required_specs` 明列**必要 spec**(unit:`log_spec`、
`manifest_spec`、`assemble_spec`、`ci_gate_spec`、`system_real_entry_spec`、
`test_sh_spec`、`selfcheck_spec`、`justfile_spec`、`diagram_spec`、`ci_yml_spec`、`bench_spec`、
`setup_spec`、`status_spec`、`workflow_spec`、`approval_spec`、`attribution_spec`、`commit_attribution_spec`、`ci_prior_run_spec`、`commit_email_spec`、`milestone_gate_yml_spec`、`agent_config_spec`、`adr_spec`、`adr/` 底下每份 ADR spec（含 `0011_spec.bats` 的 host 依賴最小語意斷言）、`contract_spec`、`hook/` 與 `script/` 底下每一支
agent spec;matrix:`enforce_milestone_gate_approval_spec`、`enforce_no_attribution_spec`;integration:`smoke_spec`、`assemble_spec`、`setup_spec`;system shim:
`real_assemble_spec`;system-real:`real_engine_spec`;
acceptance:`m2_selfcheck_spec`),bats 跑之前逐檔確認**存在且至少定義一個案例**
(`bats --count`),跑完再確認 TAP 計畫涵蓋這些案例、至少跑了一個、無失敗、無
非預期的 `skip`:必要 spec 被刪、被清空、被非預期地 `skip` 都不會因為同層還有別的 spec 而被當成
綠燈;非必要的額外 spec 照常一起跑。例外僅限 unit 的三個具名 CPU 負載重現案例，
且 `WORKTOOL_STRESS` 不為 `1`、skip 原因完全相符時才允許；設為 `1` 時必須執行。 案例為 `verify_run: HUP under CPU load always finishes before cleanup`、`5.1: group HUP under CPU load finishes before cleanup during assemble and bench`、`timeout cleanup: TERM-ignoring just descendant under CPU load`；完整 skip 原因見 [acceptance.md 2.1](acceptance.md)。各 bats tier 預設以
`WORKTOOL_TEST_JOBS=4` 並行,跨 spec 也在同一 spec 內並行(#689);案例會與牆鐘期限賽跑、或共用檔案層狀態的 spec 在檔案層級寫 `export BATS_NO_PARALLELIZE_WITHIN_FILE=true`,維持該檔內序列執行。CI 的 bats gate 設 `WORKTOOL_TEST_JOBS=8`(4 vCPU runner 上實測的拐點:arm 的 unit 在 4／8／16 jobs 為 616／503／517 秒)。可在 `just` 前設定正整數
覆寫(例如 `WORKTOOL_TEST_JOBS=2 just test unit`),無效值在啟動 Docker 或 bats 前以
exit 2 拒絕。設定 `WORKTOOL_TEST_REPORT_DIR`(checkout 內的相對路徑,不得含 `..`)時,
共用測試映像內的每個 bats tier 另以 `--report-formatter junit` 把每個案例的耗時寫到
`<dir>/<tier>/report.xml`(#827);TAP 的計畫、`ok`／`not ok`、`skip` 判定不變,只是 bats
會在每個案例行尾加上 `# in N ms` 的計時註記;無效值同樣在啟動前以 exit 2 拒絕。
`test/unit/ci_gate_spec.bats` 在 repo 副本上以
刪檔/空檔負向案例證明這條規則。

## CI

`.github/workflows/ci.yml` 在 push 與對 `main` 的 pull request 時,於 Docker 內
跑 lint-system-acceptance(lint、system、acceptance 每個架構共用一條 leg,依序各自以
`just test <tier>` 執行、第一個失敗即失敗,#841)、test-matrix、test-integration(共用測試
映像的 matrix)、unit tier 的分片 job(`test-unit I/N (<runner>)`)與其聯集 verdict
`test-unit-verdict`,以及獨立的 `test-system-real` job(自建 DinD runner 映像、
`docker run --rm --privileged`,上限 40 分鐘)。貼有 `milestone-gate` 標籤的 PR
另跑 `verify-all` job(上限 180 分鐘),以 `just test verify-all` 在驗收容器內執行 `just test accept-all`
(本機從一般 clone 或 linked worktree 都用同一入口,#1097),執行非實機驗收,
不傳 `--allow-real-box`,第 5 節留給實機驗收。CI 的 2.1／2.3 等待並判讀同一次
run、同一 PR head SHA 的必要 gate job；2.3 另檢查 integration 與 system-real 日誌。
`test-system-real` 前置 job 以 `--privileged` 實跑；CI 模式的 `verify-all` 對 2.1／2.3 只判讀
這些 job 的結果與日誌，不重跑 2.1／2.3 的測試 tier。缺少或不符的證據不通過，
不退回重跑；本機則完整執行這兩項(ADR-0017、#951)。
`test-system-real` 的 DinD runner 映像與 integration ghostty 群組的映像由 buildx 以 GitHub
Actions cache(`type=gha`,每個映像、每個架構一個 scope)建置後載入,`test.sh` 以
`SYSTEM_REAL_IMAGE_PREBUILT=1`／`GHOSTTY_IMAGE_PREBUILT=1` 沿用而不重建;只有 main push 寫
cache,PR 讀 main 的層,cache 沒命中就完整建置(#829)。本機不設這兩個變數,照常建置。
PR 的 edited / labeled / unlabeled 事件也會觸發 CI,但只改 PR 說明、標題或標籤
不會重跑測試 tier(#688)。

`ci-passed` 要求映像建置、每個 matrix gate、`test-system-real`、`commit-email`、
`commit-attribution`、`commit-refs`、`review-log` 都 `success`;這些必要 gate 被 skip、取消或缺席
一律視為失敗。只有 `milestone-gate` PR 額外要求 `verify-all` 全部成功;
普通 PR 與 main push 的 `verify-all` 預期 skipped,不列為必要 gate。
每個 bats gate 以 `WORKTOOL_TEST_REPORT_DIR` 產生 junit 報告並上傳成
`test-report-<tier>-<runner>` artifact(gate 失敗也上傳;綠燈卻沒有報告則該 job 失敗)。
main push 另跑 `shard-weights` job:以 `lib/shard_weights.sh` 把 unit 與 matrix 的報告合併成
「spec → 毫秒」的分片權重(同一 spec 取較慢的架構;另以 `longest/` 列記每個 spec 最長的單一
案例,#868),存進 actions cache
(key `shard-weights-<run_id>-<attempt>`,PR 以前綴讀最新一份);main push 的 `ci-passed`
要求它 `success`,PR 上預期 skipped(#827)。權重只用來排序與平衡工作量,不決定跑什麼。
兩個 Ubuntu 映像(ghostty、system-real)的建置都經 runner 上的本機套件代理
(`script/test/apt-seed.sh`、`script/test/apt-seed-proxy.mjs`,以預先定義的 `http_proxy` build arg
接上,不進層快取 key、不寫進映像):代理從最新的 `apt-image-<runner>-` cache 供應 pool 的 `.deb`,
其餘(索引、miss)直通原本的來源。main push 另跑 `image-seed` job,以 `no-cache` 重建兩個映像、
記下冷建置需要的全部 `.deb`,以集合的 digest 為 key 寫回;main push 的 `ci-passed` 要求它
`success`,PR 上預期 skipped(#892、ADR-0023)。
映像建置、各測試 gate 與 `verify-all` 都以 `runner` matrix 維度同時跑在 `ubuntu-latest`(amd64)與
`ubuntu-24.04-arm`(arm64,GitHub 託管)兩種 runner 上(check 名稱為
`<gate> (<runner>)`,測試映像 artifact 依 runner 分開命名,`ci-passed` 要求兩個架構
的每一條 leg 都綠;#149,`test/unit/ci_yml_spec.bats` 斷言此矩陣)。sub-issue PR
全綠且 codex「可合併」後自主合併;milestone 驗收 PR 全綠後交由人類審核合併。

### nightly 完整序列執行(#836)

**main push 的完整檢查(#851、ADR-0020)**:每個合併進 main 的 sha 都觸發 `nightly.yml`
(`push: branches: [main]`),在那個 sha 上跑 `full-serial` 與 `isolation`(不限時間),
疊在 ci.yml 的分片 tier 之上;run 標題同為 `full-serial <sha>`,交接與 release 的
`full-run.sh` 直接沿用。concurrency 依 sha 分組,連續合併時每個 sha 都跑完。失敗時與排程相同,
開或留言 `nightly-failure` issue(有 open 的就不另開)。排程只補空缺:main HEAD 已有綠燈
(`skip-green`)或正在跑(`skip-running`)的完整執行時略過並記錄原因。

`.github/workflows/nightly.yml` 每天 03:00(台北,cron `0 19 * * *`)與手動
(`workflow_dispatch`)在 main 上、兩種架構各一個 job,序列執行裸 `just test`(七個 tier
依序、遇第一個失敗即停;驗收 2.3 的檢查 integration 與 system-real 就在其中,不另跑第二次,#888),
不分片、不沿用 PR 的結果。以標籤 `nightly-failure` 辨識未解決的失敗(標籤不存在就建立):

- 排程觸發時若有 open 的 `nightly-failure` issue,不跑測試,記下是哪個 issue 造成略過並以
  成功結束(不開新 issue、不留言);列不出 issue 時照跑。
- 手動觸發一律照跑,用來驗證修正。
- 跑完:失敗且沒有 open issue 時開恰好一個新的 `nightly-failure` issue 附 run 連結;有 open
  issue 時把這次的 run 連結(綠或紅)留在該 issue;關閉由修正 PR 或人處理。
- 規則在 `lib/nightly.sh`,`test/unit/nightly_spec.bats` 覆蓋每個分支,
  `test/unit/nightly_yml_spec.bats` 釘住 workflow 接線。
- 指定 commit 的完整序列執行(#837、ADR-0019):手動執行可給 `sha`(完整 40 碼;格式不符時
  decide 直接失敗),測試就跑在那個 commit 上,run 標題為 `full-serial <sha>`,同一個 sha
  各自排隊、不互相取代;這類 run 不開也不留言 `nightly-failure` issue,由呼叫者自己讀結果。
  `.agents/script/monitor/full-run.sh --repo <repo> --sha <sha> [--dispatch] [--wait N]`
  以該 sha 最新一次 run 判定(較新的失敗蓋過較舊的成功):0 綠燈、1 非綠燈(失敗、沒有
  run、查詢失敗)、2 參數錯誤(含 sha 不是該 repo 的 commit,#865)、3 仍在執行;milestone
  交接(`milestone-handover` 的 Full run 階段)與 release 打 tag 都要求退出碼 0。
  實際派送時，`--dispatch` 將派送時間及可取得的 run ID 寫入 worktree 的
  `.agents/state/`，可用 `WORKTOOL_AGENT_STATE_DIR` 指定共用位置。
  後續單獨執行 `--wait N` 會在
  N 秒及派送後 540 秒的期限內找同 repo、同 sha 的新 run，逾時回 `none`（1）。
  沒有有效派送紀錄時，`--wait N` 只輪詢已在執行的 run。
  綠燈另要求兩架構(`ubuntu-latest`、`ubuntu-24.04-arm`)的 `full-serial` 與
  `isolation` 各恰好一個 job,皆 completed/success,且各有恰好一個成功的
  `Verify checkout <sha>` 步驟,實際比較 checkout HEAD 與目標 sha(#899)。push/schedule
  另核對 run headSha;dispatch 的 headSha 是 workflow ref,目標以 checkout 證據核對。
  最新 run 即使 workflow success,若測試 skipped、缺漏、重複或無 checkout 證據仍是非綠燈;
  不回退較舊綠燈,`--dispatch` 可重跑。run/job 查詢失敗不綠燈也不自動 dispatch。
  修復前缺 checkout 證據的舊 run 需重跑。此 monitor 在 host 只需 `gh` 與 `git`,判斷交給 gh 內建的 jq(#1104)。

### unit 分片與聯集 verdict(#831,ADR-0016)

- **分片**:`unit-shard` job 以 `runner × shard` 展開,每條 leg 跑
  `just test unit --shard I/N`(N 目前為 4)。`test.sh` 把 `test/unit/` 下所有 `*.bats`
  依權重以 `lib/test_shard.sh` 的 `test_shard_assign` 分配(每片估為 `max(負載 / jobs,
  片內最長單一案例)`,由重到輕交給加入後估計值最小的分片,#868;`test_shard_rows` 組出
  每檔的權重與最長案例),只跑自己分到的,檢查自己分到的必要 spec,TAP 計畫必須等於自己各檔
  `bats --count` 的總和;紀錄(分片、權重檔 sha256、各檔案例數、計畫)、TAP 與 junit
  報告上傳成 `test-report-unit-<i>-<runner>`。
- **權重**:build-image 每個架構只讀一次 `shard-weights-` cache(#827),隨映像
  artifact 傳給同架構的所有分片;沒有 cache 時每檔以 `@test` 行數乘 1000 毫秒計。
  權重只影響平衡,不影響跑什麼。
- **聯集 verdict**:`test-unit-verdict` 以 `test_shard_verdict` 對每個架構檢查:恰好
  N 份紀錄且各自標 `i/N`、權重 hash 一致、檔案兩兩不重疊且聯集等於 verdict 自己
  checkout 的 `test/unit` 清單、每個必要 spec 都在聯集中且有案例、每份計畫等於其
  案例數且 TAP 恰有那麼多 `ok`、沒有 `not ok` 與非預期的 `# skip`，沿用上面的 CPU 案例例外。任何一項不成立(含缺
  一份分片)都失敗。分片 leg 與 verdict 都是 `ci-passed` 與 `prior-run` 要求的 leg。
- **本機**:`just test unit --shard I/N` 可單獨跑一片;它只代表那一片,整層仍是
  `just test unit`。
- **流程圖**:`doc/diagram/flow.drawio.svg` 列出完整七個 tier(含 matrix),CI 區塊
  表達「每個架構跑同一組 tier、unit 分片、其餘依 CI leg 分組、全部 success 才綠」;
  分片數與 leg 接線以本節及 `ci.yml` 為準(#831、#841、#901)。

### code 路徑與 meta 路徑(#688)

- **分流**:`ci.yml` 以同一個運算式(`run-name`、`concurrency`、`route` job 三處逐字相同)
  判定路徑。push、`opened`／`synchronize`／`reopened`、加上 `milestone-gate` 標籤
  (`verify-all` 變成必要)、改 base 的 `edited` 走 **code 路徑**,所有 tier 照跑,
  run 名稱以 `CI code run` 開頭;其餘 edited／labeled／unlabeled 走 **meta 路徑**
  (以 `CI meta run` 開頭),跳過 build-image、gate、`test-system-real`、`verify-all`。
  PR 名稱後接 `· PR #編號 · 標題`,其他事件後接 `· ref · SHA`。
  舊版固定名稱須由 `pull_requests` 確認 PR 編號。fork 的 `pull_requests` 為空時，
  以固定前綴 `CI code run · PR #編號 · ` 辨認（#1172）。
- **meta 路徑不放水**:policy job(`commit-email`、`commit-attribution` 含 PR 說明、
  `commit-refs`、`review-log`)照跑;新增的 `prior-run` job 以 `lib/ci_prior_run.sh`
  找出同一 head sha、同一 PR **最新一次** code run,要求它已完成且兩個架構的每一條
  測試 leg 都 `success`,PR **目前**貼著 `milestone-gate` 時再加兩條 `verify-all`。
  仍在跑時先等它完成(`ci_prior_run_await`,最多 380 次 × 30 秒,#872;立即失敗會留下
  code run 之後的綠燈蓋不掉的紅燈)再判定;找不到、等到上限仍未完成、缺 leg 或任何 leg
  不是 success 一律失敗;不採信該 run 的整體結論
  或它的 `ci-passed`,meta run 不能互相背書。`ci-passed` 在 code 路徑要求測試 leg、
  在 meta 路徑要求 `prior-run`,兩條路徑都要求 policy job,並在彙總前以 API 重讀一次
  PR 說明做署名檢查。`ci-passed` 永不 skip(skip 的 check run 會被當成通過)。
- **concurrency**:兩條路徑各自一個 group,改說明不會取消正在跑的 code run;
  `cancel-in-progress` 只對 `pull_request` 生效,main push 不會被取消。
- **required check 不變**:branch protection 仍只要求 `ci-passed`(與
  `milestone-gate-approval`)。code run 還在跑時改說明,meta run 的 `prior-run`
  會等待 code run 完成再判定;超時或測試 leg 不綠仍失敗(#872)。不能依賴 code run
  較晚的綠燈覆蓋 meta run 的紅燈,因為 GitHub 可能仍採用較新的 meta check suite。
  #688 原本設想拆出獨立 workflow 並新增 required check,因不改 branch protection
  而改採同一 workflow 的 code／meta 分流(見 #688 留言)。
- `test/unit/ci_prior_run_spec.bats` 測判斷規則,`test/unit/ci_yml_spec.bats`
  釘住分流、concurrency 與 `prior-run`／`ci-passed` 接線,並核對 lib 預期的 leg
  名稱與 `ci.yml` 矩陣一致。

### commit email 必須是 GitHub noreply(`commit-email`,#234)

- **規則**:repo 已公開,檢查範圍內每個 commit 的 author email 都必須以
  `@users.noreply.github.com` 結尾;committer email 也必須是 noreply,或正好是
  `noreply@github.com`(GitHub 自己的 committer:合併按鈕、網頁編輯)。這個
  committer 例外不洩漏個資,但本機一樣設得出來,所以絕不豁免 author。
  `<id>+<帳號>@users.noreply.github.com` 形式的 author 與 committer email,`<id>` 必須是
  `<帳號>` 這個 GitHub 帳號的數字 ID(以 GitHub API `users/<帳號>` 查詢,同一輪同一個帳號只查
  一次,#515)。查詢失敗(gh 錯誤、帳號不存在、rate limit、回傳空值或非數字)一律判失敗
  (fail closed);local part 含 `+` 卻不是「數字 `+` 帳號」(帳號只允許英數與 `-`)也判失敗,
  且不查詢。舊式沒有 ID 的 `<帳號>@users.noreply.github.com` 依原規則處理、不查詢。
  已知限制:只能證明 ID 與帳號一致,不能證明 commit 真的是那個人寫的;帳號改名後,舊 commit
  的帳號可能對不上,舊歷史一樣靠檢查範圍排除。
  **不以任何日期豁免**:commit 日期由提交者自訂(`GIT_COMMITTER_DATE`),以日期
  放行等於留後門;規則之前的歷史靠檢查範圍排除(main 歷史不改寫、不 force push)。
- **機制**:`ci.yml` 的 `commit-email` job(單一 `ubuntu-latest`,`permissions` 只有
  `contents: read`,檢查步驟以 `GH_TOKEN: ${{ github.token }}` 查 noreply ID,
  `fetch-depth: 0`、`persist-credentials: false`)以 `commit_email_range` 取範圍
  (PR:base..head;push:before..after;只有 `before` 為 40 個 0 才算新 ref,查 `after`
  可達、但不在預設分支上的每一個 commit,不只最頂端那個)。只驗證該事件用到的輸入:
  pull_request 驗 base、head 與預設分支 ref,**忽略** before、after(不論值為何);push 驗
  before、after 與預設分支 ref,**忽略** base、head。事件只接受這兩種;sha 必須是 40 位小寫
  hex(GitHub repo 為 SHA-1);預設分支 ref 以 `git check-ref-format` 驗證。用到的輸入缺值、
  空值或格式不對一律失敗,不退回任何預設範圍;通過後
  再用 `git log` 取出 `<sha>\t<author>\t<email>\t<committer>\t<email>`
  紀錄交給 `lib/commit_email.sh` 的 `commit_email_evaluate`,在 stderr 列出每個違規 commit
  (ID 不一致時寫出 email 的 ID、帳號真正的 ID 與該用的地址)與修正指令後失敗。`ci-passed` 要求它 `success`。`test/unit/commit_email_spec.bats`
  測判斷規則,`test/unit/ci_yml_spec.bats` 釘住 job 接線。
- **修正**:`git config user.email "<id>+<帳號>@users.noreply.github.com"`(`<id>` 用帳號真正的
  GitHub ID)後,
  `git rebase -r --exec 'git commit --amend --no-edit --reset-author' origin/main`
  改寫 PR 分支,再 `git push --force-with-lease`。

### commit 訊息的 issue footer(`commit-refs`,#312)

- **規則**:最後一段至少一行 `Refs: #<數字>`，多個 issue 各一行。
  merge commit 與 committer email 為 `noreply@github.com` 的 GitHub 網頁 commit 豁免。
- **合併佇列(#1146)**:`commit_email_range`／`commit_refs_range`／`commit_attribution_range`
  接受 `merge_group` 事件，範圍為 merge_group payload 的 `base_sha..head_sha`
  (呼叫端把兩者放在 PR base／head 欄位)；缺漏、全零或格式錯誤一律失敗封閉。
  佇列產生的 merge commit(標題為 GitHub 預設 `Merge pull request #N from owner/branch`、
  committer `noreply@github.com`)屬 merge commit 與 GitHub 產生的 commit，豁免 Refs 規則，
  且符合 committer email 規則；PR 內的實際 commit 規則不放寬。push 到 main 的
  before..after 含佇列 merge commit 時同樣通過。ci.yml 的 `merge_group:` 觸發不在此範圍。
- **引入邊界**:從 checkout 的 Git 歷史以
  `git log --format=%H --reverse --diff-filter=A -- lib/commit_refs.sh`
  取第一個 SHA，作為首次引入 footer 檢查的 commit；規則併入 main 後仍由歷史推導，
  不寫死 SHA、不依可偽造的 commit 日期。只檢查以它為祖先的 commit（含它本身）；
  舊 PR 與尚未採用規則的分支 commit 印出 SHA 與跳過註記，已推送歷史不改寫。
- **機制**:`commit_refs_range` 沿用 commit-email 的 PR、push 與新 ref 範圍驗證，
  `commit_refs_check_commits` 逐筆判斷 ancestry 與 footer，診斷輸出到 stderr。
  找不到引入點、無法確認 ancestry 或 shallow clone 一律失敗並提示取得完整歷史；
  shallow boundary 可能被 Git 當成檔案新增點，因此拒絕淺層歷史而不猜測。
  CI checkout 已設定 `fetch-depth: 0`，結果納入 `ci-passed`。
  `test/unit/commit_refs_spec.bats` 以暫存 Git repo 驗證規則前後與淺層歷史的行為。

### 審查紀錄不得進入版本歷史（`review-log`，#675）

- 審查紀錄、回合證據、協調筆記放 PR 留言或被 gitignore 的 `.agents/state/`；
  `doc/evidence/` 只放驗收證據。
- CI 沿用 `commit_email_range` 的 PR、push 與新 ref 範圍，透過
  `lib/review_log.sh` 檢查適用規則的 commit 新增的檔案，包括之後又刪除的檔案；
  merge commit 以所有 parent 比較，rename 以新增與刪除看待。
- **引入邊界（#684）**：從 checkout 的 HEAD 歷史以
  `git log --format=%H --reverse --diff-filter=A -- lib/review_log.sh`
  取第一個 SHA 作為規則引入點，只檢查以它為祖先的 commit（含它本身）。
  其餘 commit 印出 SHA、引入點與跳過註記，不依 commit 日期判斷；
  從規則引入前分岔的 PR，即使包含後來已刪除的舊審查紀錄也會跳過，
  已推送歷史不改寫。找不到引入點、歷史不足（含 shallow clone）或無法確認
  ancestry 時一律失敗；歷史不足時提示取得完整歷史。
- `doc/evidence/` 下檔名含 `review`，或任意目錄檔名為
  `<issue>-review-round-<n>`（可帶副檔名）就失敗，提示改貼 PR 留言。
  比對不分大小寫；既有檔案的修改、刪除及一般驗收證據不受影響。
  合併提交只有在所有 parent 都不存在的檔案才算新增；同步 main 帶入的既有
  檔案放行，合併解衝突時才新增的審查紀錄仍會被擋下。
- `review-log` job 納入 `ci-passed`。這是路徑與檔名檢查，改名可避開，
  不判讀檔案內容。`test/unit/review_log_spec.bats` 驗證 Git 歷史，
  `test/unit/ci_yml_spec.bats` 驗證 CI 接線。

### milestone 驗收 PR 的核准 gate(併入 `ci-passed`,#187、#1148)

- **規則**:貼了 `milestone-gate` 標籤的 PR(milestone 驗收 PR)合併前,必須有維護者在
  該 PR 上留下核准紀錄;沒貼標籤的 PR 不受影響。
- **核准格式**:一則留言,作者 `author_association` 為 `OWNER`,本文(忽略開頭空白)不以
  任一 agent 名稱標記(`[claude]`、`[codex]`、`[agy]`、`[gemini]`)開頭,內容含「允許合併」。
- **機制(#1148)**:合併佇列要求必要檢查回報在佇列的暫存 merge-group commit 上,PR head
  上的 commit status 滿足不了,所以核准檢查改併入 `ci.yml` 的 `ci-passed`,org ruleset
  只需要 `ci-passed` 一個必要檢查。`ci-passed` 的「Milestone approval gate」步驟在每個
  事件都跑:`pull_request` 用 payload 的 PR 編號,`merge_group` 由
  `github.event.merge_group.head_ref`(`refs/heads/gh-readonly-queue/<base>/pr-<N>-<sha>`)
  經 `approval_pr_from_merge_group_ref` 解析 PR 編號,其他事件(push)沒有 PR 直接通過。
  `lib/approval_gate.sh` 的 `approval_gate_run` 以 `gh api`(重試)讀該 PR 的即時標籤與
  留言,把留言轉成 `<author_association>\t<body>` 的 NUL 分隔紀錄交給 `lib/approval.sh`
  的 `approval_evaluate`(純函式,不呼叫 GitHub API,與 agent 端 hook #190 共用,片語與
  規則不變)。編號解析失敗、標籤或留言讀不到一律讓 `ci-passed` 失敗(fail closed)。
  `ci-passed` 為此多要 `issues: read`。
- **重新評估**:核准留言出現、修改、刪除時 ci.yml 不會自己重跑,所以
  `.github/workflows/milestone-gate.yml` 縮減為只監聽 `issue_comment`(created、edited、
  deleted;只處理 PR 的留言):對貼了標籤的 PR,找該 head SHA 最新的 ci.yml
  `pull_request` run,等它結束後只重跑其中的 `ci-passed` job(`actions: write`、
  `issues: read`、`pull-requests: read`,不 checkout 任何程式碼)。標籤變動不需要這條
  路徑,ci.yml 本身就在 `labeled` / `unlabeled` 觸發。它不再發 `milestone-gate-approval`
  commit status,該 status 也不再是 required check(classic protection 於移轉作業 g 移除,#1144)。
- **job 不與必要檢查同名**(#258、#1148):milestone-gate.yml 的 job id 與名稱為
  `rerun-gate`,不得等於 `ci-passed` 或 `milestone-gate-approval`,否則同名 check run
  會被當成必要檢查的結果。
- **只信預設分支的規則**:`ci-passed` 在一般 checkout 之外,另把預設分支的 `lib/`
  checkout 到 `.trusted/`(`persist-credentials: false`)並 source 它,PR 改了
  `lib/approval*.sh` 也鬆不了自己的 gate;改動規則的 PR 合併後才生效。
  `test/unit/approval_spec.bats` 測解析函式與 gate 決策(以 stub 的 `gh`),
  `test/unit/ci_yml_spec.bats` 與 `test/unit/milestone_gate_yml_spec.bats` 以文字層級釘住接線。
- **已知限制**:agent 用維護者的 token 發留言,GitHub 上無法區分維護者本人與 agent
  代發;這道檢查擋的是「忘了等核准」,擋不住 agent 冒名寫「允許合併」。後者由
  agent 端的 Claude Code PreToolUse(Bash)hook `.agents/hook/enforce_milestone_gate_approval.sh`
  擋(#190,與 `enforce_gh_body_file` 並列註冊在 `.claude/settings.json`,exit 2 = 擋下、
  原因寫 stderr),規則一律 source `lib/approval.sh`,不另寫一份:
  - **合併閘門**:`gh pr merge <n>`(任何旗標,含 `--auto`)與 `gh api .../pulls/<n>/merge`
    (完整 URL、query string 也算)。repo 取自 `-R`/`--repo`、PR URL 或 api 路徑,都沒有就用
    當下目錄的 `gh repo view`;分支或省略的 PR 以 `gh pr view` 解析。以 `gh api` 取標籤與留言交給
    `approval_evaluate`,不過就擋並說明缺什麼;任何查詢失敗都擋(fail closed)。
    `gh api graphql` 的合併 mutation(`mergePullRequest`、`enablePullRequestAutoMerge`、
    `mergeBranch`)一律擋。
  - **留言一律帶 agent 標記**(#190「範圍修訂」,取代原本「未標記且含核准字樣才擋」):agent
    送出的每一則留言類內文,開頭(去掉前導空白後)不是自己的名稱標記就擋(#242),不論是否
    含「允許合併」;依據是 CI(#187)把開頭沒有標記的 OWNER 留言認定為維護者本人。適用
    `gh pr comment`、`gh issue comment`、有內文的 `gh pr review`、`gh pr|issue close|reopen`
    的 `--comment`/`-c`,以及 `gh api` 對 comments/reviews 端點的**寫入**(`issues/<n>/comments`、
    `issues/comments/<id>`、`pulls/<n>/comments`、`pulls/comments/<id>`、`pulls/<n>/reviews[...]`;
    `-f`/`-F`/`--raw-field`/`--field` 的 `body=`/`message=`、`body=@檔案`、`--input` JSON 裡每個
    `body`/`message`)。內文來源:`--body`、`-b`、`--body-file`/`-F` 的檔案內容,以及 `-` 配字面
    heredoc/here-string。重複的旗標每一個值都檢查,各種寫法都算(`-b x`、`-bx`、`-b=x`、
    `--body=x`)。讀不到的內文(展開、不存在的檔案、非字面的 stdin、留言指令沒給內文、
    `--editor`、`--web`)一律擋。PR/issue 的 create 內文不是留言,不在此規則內。GraphQL 的
    留言/review mutation(`addComment`、`updateIssueComment`、`addPullRequestReview`、
    `addPullRequestReviewComment`、`submitPullRequestReview` 等)一律擋。擋下訊息:agent 的留言
    必須以自己的名稱標記開頭,未標記的留言視為維護者本人(見 #187)。
  - **HTTP 方法(讀或寫)**(codex 第 9、10、11 輪):只有**寫入**才算。**任何資料旗標都算寫入**,
    不論方法(即使配 `-G`、`-X GET` 或 GET/HEAD;fail closed);**讀取只有「沒有資料旗標且方法為
    未指定/GET/HEAD」**。各工具的資料旗標(curl、wget、httpie、gh api)只定義在一個地方:
    `lib/subcommand.sh` 的 `hook_http_data_flags` 表(每行「旗標 值的個數」;httpie 的 request
    item 分隔字也在表內)。分類器 `hook_http_is_write`、hook 的 `_api_is_read`(gh api)與 spec 的
    矩陣產生器都讀這張表,文件不另列清單。帶值的旗標以工具接受的每種寫法辨識:分開
    (`--raw BODY`、`-d BODY`)、`=`(`--raw=BODY`)、短旗標黏著(`-dBODY`)。curl 藏了 `-X` 或短
    資料旗標的合併短旗標一律當寫入。對 merge endpoint 的讀取不走閘門;`gh api` 對
    comments/reviews 端點的寫入沒有可檢查的 `body`/`message` 也擋。GraphQL:內文是 `mutation`
    或無法判斷(讀檔、stdin、`\u` 跳脫)算寫入,字面的 `query { ... }` 是讀取。不認得的工具、或
    指令字含展開,一律當寫入(fail closed)。
  - **封閉規則**(codex 第 3 輪後定案:靜態解析追不完所有 shell 寫法,改成只判斷看得懂的、
    其餘 fail closed):
    - 相關指令(任何 `gh api`,以及上述 pr/issue 子命令)只要有**任何一個字**含 shell 會先
      展開的東西(`$VAR`、`${...}`、`$'...'`、`$(...)`、反引號、`<(...)`、glob、brace
      expansion;判斷在 `lib/subcommand.sh` 的 `hook_word_has_expansion`,單引號與跳脫的
      字面文字不算)就擋,要 agent 以字面參數重跑(值先在另一步算好;內文先寫檔,
      `--body-file <字面路徑>`)。含 body-file 的路徑。
    - 看不出是哪個子命令的 gh(子命令之前或本身含展開,如 `gh $SUB`、`gh pr "$(echo merge)"`,
      或子命令前出現 `--`)一律擋;不是 gh 內建指令的第一個字(alias 或 extension,可能執行
      任何東西)也擋。
    - 子命令前的 gh root 旗標:`-R`/`--repo`/`--repo=` 與 `-h`/`--help` 照常解析(視同寫在
      子命令後,`gh -R o/r pr merge 7` 照樣判斷);其他旗標出現在相關子命令前一律擋。
    - 相關指令裡合併的短旗標(`-eb x`)擋;只有 hook 會讀值的旗標(`-Rx`、`-bx`、`-Fx`、
      `-fx`、`-Xx` 等)可以黏著值。
    - 指令名稱本身是展開(`$GH pr merge`、`eval "$CMD"`、`bash -c "$CMD"`)一律擋,除非
      最後一段路徑是 gh 以外的字面名稱(`$HOME/bin/tool`);外層 shell 的展開帶進
      `bash -c`/`eval` 腳本後仍算展開。
    - 經其他指令啟動的 gh(`nice gh`、`xargs gh`)是相關子命令就擋,要直接執行 gh。
    - 不相關的指令(`gh pr view $N`、`echo $X`、`git commit -m "$MSG"`)不受影響。
  - **`--help`/`-h`**(codex 第 4 輪):相關指令帶自己的 `-h`/`--help`(不是某個帶值旗標的值、
    也不在 `--` 之後,如 `gh pr merge --help`、`gh -h pr merge 7`、`gh api --help`)只印用法、
    不會合併或寫入,直接放行且不呼叫 gh。
  - **shell 讀的 heredoc/here-string**(codex 第 4 輪):shell 直譯器(bash、sh、dash、zsh、
    ksh、fish,含 `env <shell>`、`-s`;沒有 `-c`、沒有腳本檔)從 stdin 讀的 heredoc
    (`sh <<'EOF' ... EOF`)或 here-string(`bash <<< '...'`)是看得見的腳本,內文照一般
    指令逐段判斷。分隔字未加引號時外層 shell 會先展開內文,所以其中的 `$`、反引號都算展開;
    加引號(`'EOF'`、`"EOF"`、`\EOF`)則為字面。餵給非直譯器(`cat`、`tee`、
    `gh --body-file -` 除外:其 heredoc 內文當作留言內文檢查)的 heredoc 仍只是資料。
  - **raw-text tripwire**(codex 第 5 輪定案:不再逐一追 parser 邊角,改加封閉規則的後盾):
    在任何解析之前,對**整段原始指令文字**(含 heredoc 內文與 here-string)找以空白連接的相關
    gh 呼叫(`gh [root 旗標] pr merge|comment|review|create|new|close|reopen`、
    `gh issue comment|create|new|close|reopen`、`gh api`)、核准片語,以及 GitHub API 的
    merge/comments/graphql 字面 URL(`api.github.com` 或 GHES `/api/v3` 的
    `.../pulls/<n>/merge`、`.../comments`、`/graphql`,即 `curl`/`wget`/`http` 的直接呼叫);
    URL 由 `lib/subcommand.sh` 的 `hook_api_endpoint_urls` **先正規化再比對**(codex 第 8 輪:
    不再逐一補寫法):scheme 可有可無(`http`、`https`、無、`//`),host 轉小寫並去掉帳密前綴
    `user[:pw]@`、`:port` 與結尾的點,路徑轉小寫、解 percent-encoding、去掉 query/fragment、
    處理空段、`.` 與 `..`;

    出現次數多於結構化解析實際檢查並放行的字面 gh 啟動,就表示有一處沒被檢查到,一律擋,
    訊息要 agent 把 gh 指令單獨、以字面參數執行,長文字寫檔用 `--body-file`。已檢查放行的
    呼叫(含以完整 URL 寫的 `gh api`)不會被重複擋。**接受的代價**:只是「提到」這些東西的
    純文字(commit 訊息、echo、非直譯器的 heredoc)也會被擋,改用 `-F`/`--file`
    (如 `git commit -F <檔案>`)。heredoc 分隔字接受 shell 允許的任何字(`END-X`、`"a.b"`、
    `\EOF` 等),結束行必須與分隔字完全相同(`<<-` 先去掉開頭的 tab);`fish -C <指令>` 等帶值
    選項與 `busybox sh` 也認得為讀 stdin 腳本的直譯器。
  - **inline-code tripwire**(codex 第 6 輪):非 shell 直譯器(`hook_is_interpreter`:python、
    perl、ruby、node、php、awk、lua 等,含 `env`/`busybox` 形式)的指令字(`-c`/`-e`/`-r` 的
    inline 程式、awk 程式、餵給它的 heredoc/here-string 內文)只要同時含 `gh` 這個字與任一
    子命令字(pr、issue、api、merge、comment、review、graphql),或含 `api.github.com`、
    核准片語,就擋(`os.execlp("gh","gh","pr","merge","7")` 這類以 argv 陣列呼叫 gh 的寫法)。
    只是便宜的後盾。
  - **涵蓋範圍與已知限制**(codex 第 6 輪定案,最終範圍):
    - **有檢查**:字面的 gh 啟動(含子命令前的 root 旗標、`timeout`/`sudo`/`env` 等包裝);
      shell 的 `-c`、`eval`、heredoc 與 here-string 腳本;上述 raw-text tripwire 與
      inline-code tripwire;`curl`/`wget`/`http` 等以字面 URL 直接打 merge/comments/graphql API
      (網址先正規化:大小寫、結尾點、連接埠、帳密前綴、scheme、路徑寫法)。`gh api` 不接受
      `-R`/`--repo`,帶了就擋(hook 無法判斷 endpoint)。
    - **測法**:`test/matrix/enforce_milestone_gate_approval_spec.bats` 以等價類別矩陣
      測,每個格子是各維度各取一值的完整乘積,失敗時列出變體(新的繞過類別＝在某維度加一個值):
      - 操作 × gh 寫法 × 包裝:範圍內所有操作(pr merge/comment/review/close/reopen、issue
        comment/close/reopen、gh api merge、comments 集合與成員、graphql merge 與 comment
        mutation)× 寫法(一般、`-R`/`--repo=` 在子命令前、`--repo` 在群組與子命令之間、`-R` 在後)×
        包裝(無、`bash -c`、`sh -c`、`eval`、`env`、`timeout`、`busybox sh -c`、heredoc 餵 `sh`、
        here-string 餵 `bash`、`python3 -c` argv、`perl -e`、`node -e`),全部要擋;已核准/已標記的
        字面呼叫與讀取在所有 shell 包裝與寫法下都放行。
      - 方法 × 資料旗標 × 寫法 × 工具 × 端點:資料旗標維度由 `hook_http_data_flags` 表產生(spec 不另列
        清單,並以測試確認產生器裡沒有寫死的旗標)。程序內跑分類器 `hook_http_is_write` 的完整乘積:
        方法(未指定、GET、HEAD、POST、PUT、PATCH、DELETE)× 表內每個資料旗標(含「無」)× 寫法(分開、
        `=`、短旗標黏著)× curl 的 `-G` 有無 × 工具(curl、wget、httpie)。端到端經整個 hook:工具(再加
        gh api)× 方法 × 資料旗標(curl/wget/httpie 取分開寫法;gh api 在 hook 內判斷,取全部寫法)×
        端點類別(merge、comment、reply、review)。讀取＝無資料旗標且方法為未指定/GET/HEAD,放行;
        其餘擋。每個類別的所有路徑((issues|pulls) × (集合|成員) 的 comments、replies、所有 reviews
        路徑)× 兩種 host 由端點辨識矩陣證明屬於同一類別。
      - GraphQL 內文 × 工具 × host:內文(無、query、merge mutation、comment mutation、讀檔)×
        curl/wget/http/gh api × api.github.com/GHES;query 讀取放行,其餘擋。
      - 標記 × 操作 × 內文來源:標記(`[claude]`、`[codex]`、前導空白加標記、未標記、標記不在開頭、
        空內文)× 每個留言寫入操作 × 它適用的每種內文來源(`--body`、`-b`、`--body=`、`--body-file`、
        `-F`、here-string、heredoc;`--comment`/`-c`/`--comment=`;`-f`、`--raw-field`、`-F body=@`、
        `--field body=@`、`--input`);未標記與外家標記擋、自己的標記放行。GraphQL 的留言/review mutation(9 種)×
        標記 × 內文來源(`-f query=`、`-F query=@檔案`、`--input`、`--raw-field`)全部擋(這些
        mutation 一律擋)。
      - 單一來源的行為守門:複製一份 hook 樹,只在 `hook_http_data_flags` 表裡加一個虛構旗標
        (gh api 的 `-Z`/`--zz-data`、curl 的 `--zz-curl`),不改其他任何地方,驗證 endpoint 的
        positional 解析、短旗標黏著與讀寫判斷都跟著生效。gh api 的帶值選項、可黏著的短旗標字母與
        raw/typed/input 欄位集合都由這張表推出,hook 內不另寫一份。
      - 控制字元 × 引號情境:0x01–0x1f 與 0x7f 的每個位元組,在單引號、雙引號與無引號(0x09、0x0a
        在無引號時是 shell 語法,除外)中,`hook_word` 還原後與原文完全相同、不被當成展開;hook 的
        判斷與去掉該位元組的同一指令相同。解析不使用任何 in-band 哨兵位元組:輸入裡的每個 `\001`
        先轉成跳脫序列 `\001z`,所有標記都是 `\001` 加字母的跳脫序列,heredoc 運算子的欄位走陣列
        (out of band),所以沒有輸入位元組能冒充標記。
      - host × 路徑的網址寫法:端點 × host 寫法(一般、大寫、結尾點、`:443`、結尾點加 `:443`、帳密前綴、
        `http`、無 scheme)× 路徑寫法(一般、`/./`、`/x/../`、`//`、percent、結尾斜線、query、大寫),
        由 `hook_api_endpoint_urls` 全部辨識。
    - **不檢查**:直譯器執行的腳本**檔**(`bash script/x.sh`、`python x.py`、`node x.js`、
      `just ...`,檔案內容不在指令文字裡);混淆過的 inline 程式(字串拼接、編碼);執行時才組出
      呼叫的程式;以 IP 位址、DNS 別名或轉址連到 API(網址裡沒有可辨識的 API host)。這一類沒有邊界(任何語言、任何組字方式),agent 端 hook 只做到上述後盾;
      並非「不認得的直譯器都擋得住」。
    - **合併仍由伺服器端保證**:未核准的合併不論從哪裡發出,都會被 main 的 required status
      check `ci-passed`(內含核准檢查,#187、#1148)擋下;hook 剩下的缺口只有「刻意以上述不檢查的
      方式發冒名核准留言」。若為此擋下所有腳本執行,會擋掉 `just test` 等日常工作。
  - 只看真正啟動的 gh(`lib/subcommand.sh`),前置的 `timeout`/`gtimeout` 連同選項
    (含帶值的 `-k 5`、`--signal TERM`)與時限一併略過(`hook_timeout_lead`),
    複合指令逐段判斷;commit 訊息、echo,以及餵給非直譯器的 heredoc 內文在結構化解析中
    都只是資料(但仍受上述 tripwire 檢查)。其餘指令放行且不呼叫 gh。
    `test/matrix/enforce_milestone_gate_approval_spec.bats` 以 PATH 上的 gh stub 測,
    不連網。

每個 job 跑的就是使用者打的同一套 `just test <tier>`(matrix 把 job 名稱對應到
tier:`lint-system-acceptance` -> `just test lint`、`just test system`、`just test acceptance`、`test-unit I/N` -> `just test unit --shard I/N`、`test-matrix` -> `just test matrix`、
`test-integration` -> `just test integration`;`test-system-real` ->
`just test system-real`);check 名稱為 `<gate> (<runner>)`,
branch protection 只要求 `ci-passed`。本機不帶參數的 `just test` = 這七個 gate
依序跑完,與 CI 在本機架構上的那一組 leg 等價。


### 已合併 worktree 清理（#392）

`just dev worktree prune-merged [--apply] [--help]` 對主 checkout 同層的
`.worktree/` 下 linked worktree 執行清理；主 checkout 與範圍外目錄一律保留。
遇到舊 `worktree/` 下的項目時，腳本保留該項目並提示維護者用 `git worktree move` 遷移。
預設 stdout 列出候選路徑，`--apply` 才移除。腳本先 `git fetch --prune origin`，
只接受 HEAD 是 `origin/main` 或遠端 `m<數字>/<issue>-acceptance`
驗收分支祖先的項目。
有分支的 worktree 清理前也要求 HEAD reflog 記錄的建立點是 HEAD 的嚴格祖先，
證明建立後已有 commit；零 commit 的新分支或缺少建立點紀錄時保留。
detached HEAD worktree 不受建立後需有 commit 或建立點紀錄的限制（#398）。
未提交、未追蹤與被忽略的檔案都阻止清理，僅被
gitignore 忽略的 `.agents/state/` 例外；鎖定或目錄遺失的 worktree 也保留。
有分支時只用 `git branch -d`，拒絕刪除的分支保留。每個保留原因與刪除結果
寫到 stderr；參數錯誤 exit 2，完整驗證參數後才處理 `--help`。

`remind_main_sync.sh` 同時註冊 PreToolUse 與 PostToolUse（Claude／Codex）。
前者維持同步 main 提醒；後者在 `gh pr merge` 成功（回應的
`exit_code: 0`，或 Claude 原生 Bash 回應的 `stdout`／`stderr` 與
`interrupted: false`）且非 `--auto`、非 help 時執行腳本的 `--apply`，回報結果。
[Claude 官方 hook 文件](https://code.claude.com/docs/en/hooks#posttooluse)
定義 PostToolUse 為成功事件，原生 Bash 回應不帶 exit_code。
失敗或缺少成功證據的工具回應不清理；清理失敗以提醒回報，不改變已完成的合併結果。

## 機器人自動合併(#1149)

- **決策**:「機器人合併」是 `.github/workflows/auto-merge.yml`,以 `GITHUB_TOKEN`
  (github-actions[bot])對準備好的 PR 執行 `gh pr merge --auto --merge --match-head-commit <head sha>`;
  啟用後由 GitHub 在必要檢查(`ci-passed`,pull_request 與 merge_group)綠後合併或入列,
  機器人不輪詢 CI。決策邏輯為 `lib/auto_merge.sh` 的 `auto_merge_decide`(純函式,全覆蓋單元測試)。
- **觸發**:`pull_request_target`(labeled、synchronize、reopened、converted_to_draft)與
  `issue_comment`(created、edited)。標籤路徑只認 `ready-to-merge`;PR 有 `milestone-gate`
  標籤、是 draft 或來自 fork 一律略過。`synchronize`、`reopened`、`converted_to_draft` 會
  `gh pr merge --disable-auto` 並移除 `ready-to-merge`,因為新內容需重新獨立複驗。
- **里程碑 PR**:agent 永不加標籤給 `milestone-gate` PR(加了也被略過)。維護者留下核准留言後,
  `issue_comment` 觸發的路徑以 `lib/approval.sh` 判定核准成立才啟用 auto-merge;沒有核准不動作。
- **限制**:用 `GITHUB_TOKEN` 產生的事件不會觸發其他 workflow。因此 `ready-to-merge` 由 agent
  以自己帳號的 token 加上(`labeled` 事件才會觸發本 workflow),機器人本身不加標籤,
  也不依賴自己產生的事件去觸發別的 workflow;移除標籤與停用 auto-merge 不需觸發後續 workflow。
- **安全**:兩種觸發都跑預設分支的 workflow,checkout 固定預設分支且不保留憑證,不取用 PR 程式碼;
  權限只有 `contents: write`、`pull-requests: write`,PR 資料一律當 API 資料讀取。
- **維運前提**:倉庫設定 `allow_auto_merge=true`(維護者執行或授權)。實測(加標籤後 auto-merge 出現)
  待組織 ruleset(#1151 之後)就位後記錄。
