# worktool 驗收清單(distrobox UX 累積驗收)

預期輸出分為固定判準、工具版本會影響的輸出及動態示例。行內判準屬固定條件，佔位符依本輪值替換；省略內容不要求沒有其他診斷。動態數值依各項形狀與條件判讀，不能省略明列的失敗、順序或清理條件。

每個 milestone 都有明確驗收標準,分兩類:

- 自動:Docker / docker-in-docker 內可跑的具體測試或指令,必須綠。
- 人類實機:UX / 硬體 / 顯示只能在真實機器驗證的項目,列成勾選清單。

本清單累積成長:每個 milestone 貢獻自己的項目;在 M15(測試完整)與 M17
(release)整份跑一遍,作為 distrobox UX 的最終驗收。milestone 間的人類 gate
會同時檢查「自動綠」與「人類項目已勾」。

---

## M1 repo 骨架(已完成)

- 自動:`just test lint` / `just test unit` / `just test integration` 全綠(M1 當時為 `just -f justfile.ci ...`,M2 改為 base 模型的 namespace 指令);
  log.sh 單元測試證明 harness 可用。

## M2 盒子清單 + 最小 assemble(審核中)

人類 gate 用的驗收清單(= M2 驗收 PR 的描述;逐項勾選,有差異回 PR 留言):

### 通用指令

前提:host 有 docker(可 `--privileged`)與 just;不需 distrobox / root;所有測試在 Docker 內跑。

```bash
git clone https://github.com/ycpss91255/worktool.git && cd worktool
just --version && docker info >/dev/null && echo prereq-ok
```

輸出類型：工具版本會影響的輸出；版本依環境，`prereq-ok` 為固定判準。
```text
just 1.53.0        (版本不限)
prereq-ok
```

### 驗收項目

規則:0-4 是 worktool 動作,一律 `just`;5 用 gh / git 查外部證據;6 用 grep 查文件;7 選做(distrobox 原生指令)。

- [ ] 0. 使用者介面:`just` 是唯一入口
  - [ ] 0.1 裸 `just` 只列 namespaces(test、box),沒有頂層動作
    - 預期看到資訊
      輸出類型：工具版本會影響的輸出；版本與清單依目前工具，明列的行為與結束碼為固定判準。
      ```text
      Available recipes:
          default  # Default: list the namespaces.
          box ...  # Dev box lifecycle: just box assemble [--dry-run] [--file X]  (M3 adds enter / rm)
          test ... # Self-test: lint + bats tiers in Docker (just test [build|lint|unit|integration|system|system-real|acceptance|selfcheck])
      ```
    - 驗收方式
      ```bash
      just
      ```
  - [ ] 0.2 namespace 清單與 help 都來自底層腳本
    - 預期看到資訊: `just box` 列出目前的 box 動詞；test 與 assemble 說明的第一行為
      輸出類型：工具版本會影響的輸出；版本與清單依目前工具，明列的行為與結束碼為固定判準。
      ```text
      Usage: test.sh [OPTION...]
      Usage: assemble.sh [--file <manifest>] [--home <path>] [--dry-run]
      ```
      原 M2 清單只有 assemble；目前還有其他動詞，完整清單以 `just box` 的輸出為準。
    - 驗收方式
      ```bash
      just box
      just test help 2>&1 | head -2
      just box assemble --help 2>&1 | head -2
      ```
  - [ ] 0.3 錯誤輸入不跑任何東西:未知動作 just 報錯 exit 1;未知選項腳本報錯 exit 2
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      error: justfile does not contain recipe `test bogus`
      rc=1
      ./script/box/assemble.sh "$@"
      assemble.sh: unknown option '--bogus' (see --help)
      error: recipe `assemble` failed on line 32 with exit code 2
      rc=2
      ```
    - 驗收方式
      ```bash
      just test bogus; echo rc=$?
      just box assemble --bogus; echo rc=$?
      ```

- [ ] 1. 自動測試:各層 gate 全綠
  - [ ] 1.1 lint:ShellCheck 零違規
    - 預期看到資訊
      輸出類型：動態示例；版本、案例數及 runner 輸出依現行來源，明列的行為與結束碼為固定判準。
      輸出與案例清單以 [script/test/test.sh](../script/test/test.sh) 為準；此項依行為與結束碼驗收，不固定輸出快照。

      ```text
      rc=0
      ```
    - 驗收方式
      ```bash
      just test lint; echo rc=$?
      ```
  - [ ] 1.2 單元:現行必要 spec 與案例全 ok，skip 依 runner 政策判定
    - 預期看到資訊
      輸出類型：動態示例；案例數與 skip 依現行 runner，結束碼與本項行為為固定判準。
      輸出與案例清單以 [script/test/test.sh](../script/test/test.sh) 為準；此項依行為與結束碼驗收，不固定輸出快照。

      ```text
      rc=0
      ```
    - 驗收方式
      ```bash
      just test unit; echo rc=$?
      ```
  - [ ] 1.3 整合:mock distrobox 逐參數記錄,無效清單絕不呼叫 distrobox
    - 預期看到資訊
      輸出類型：動態示例；版本、案例數及 runner 輸出依現行來源，明列的行為與結束碼為固定判準。
      輸出與案例清單以 [script/test/test.sh](../script/test/test.sh) 為準；此項依行為與結束碼驗收，不固定輸出快照。

      ```text
      rc=0
      ```
    - 驗收方式
      ```bash
      just test integration; echo rc=$?
      ```
  - [ ] 1.4 系統 shim:真實 distrobox 1.8.2.5 + 假 container manager
    - 預期看到資訊
      輸出類型：動態示例；版本、案例數及 runner 輸出依現行來源，明列的行為與結束碼為固定判準。
      輸出與案例清單以 [script/test/test.sh](../script/test/test.sh) 為準；此項依行為與結束碼驗收，不固定輸出快照。

      ```text
      rc=0
      ```
    - 驗收方式
      ```bash
      just test system; echo rc=$?
      ```
  - [ ] 1.5 系統 real-engine(docker-in-docker):真的建出可用 dev 盒;host docker 前後不變
    - 預期看到資訊(約 2-4 分鐘)
      輸出類型：動態示例；版本、案例數及 runner 輸出依現行來源，明列的行為與結束碼為固定判準。
      輸出與案例清單以 [script/test/test.sh](../script/test/test.sh)、[script/test/system-real-entry.sh](../script/test/system-real-entry.sh) 與 [test/system/real_engine_spec.bats](../test/system/real_engine_spec.bats) 為準；此項依行為與結束碼驗收，不固定輸出快照。host 前後清單相同時，下方比較指令印出 `host unchanged`。

      ```text
      rc=0
      ```
    - 驗收方式
      ```bash
      docker ps -a --format '{{.Names}}' | sort > /tmp/before.txt
      just test system-real; echo rc=$?
      docker ps -a --format '{{.Names}}' | sort | diff /tmp/before.txt - && echo "host unchanged"
      ```
  - [ ] 1.6 交付驗收:直接執行交付的 selfcheck(含負向案例)
    - 預期看到資訊
      輸出類型：動態示例；版本、案例數及 runner 輸出依現行來源，明列的行為與結束碼為固定判準。
      輸出與案例清單以 [script/test/test.sh](../script/test/test.sh) 為準；此項依行為與結束碼驗收，不固定輸出快照。

      ```text
      rc=0
      ```
    - 驗收方式
      ```bash
      just test acceptance; echo rc=$?
      ```

- [ ] 2. 交付自檢
  - [ ] 2.1 正常 repo:9 個 PASS、ALL PASS、rc=0
    - 預期看到資訊
      輸出類型：動態示例；版本、案例數及 runner 輸出依現行來源，明列的行為與結束碼為固定判準。
      ```text
      ./script/test/selfcheck.sh "$@"
      [INFO] self-checking /<clone 路徑>
      PASS 3a
      PASS 3b
      PASS reject no-image.ini
      PASS reject blank-name.ini
      PASS reject blank-image.ini
      PASS reject spaced-image.ini
      PASS reject single-quoted-image.ini
      PASS reject unbalanced-quote-image.ini
      PASS reject multi.ini
      ALL PASS
      rc=0
      ```
    - 驗收方式
      ```bash
      just test selfcheck; echo rc=$?
      ```
  - [ ] 2.2 壞掉的 repo:FAIL + SOME FAILED、rc=1(自檢不是空判定)
    - 預期看到資訊
      輸出類型：工具版本會影響的輸出；just 診斷依版本，SOME FAILED、失敗條件與結束碼為固定判準。
      ```text
      ./script/test/selfcheck.sh "$@"
      [INFO] self-checking /tmp/wt-bad
      FAIL 3a: rc=1 stdout='' stderr='[ERROR] manifest missing required key 'image' in section [dev]: box/dev.ini'
      FAIL 3b: rc=1 stdout='' stderr='[ERROR] manifest missing required key 'image' in section [dev]: /tmp/wt-bad/box/dev.ini'
      PASS reject no-image.ini
      ...(其餘 6 行 PASS reject ...)
      SOME FAILED
      error: recipe `selfcheck` failed on line 61 with exit code 1
      rc=1
      ```
    - 驗收方式
      ```bash
      rm -rf /tmp/wt-bad && cp -r . /tmp/wt-bad && printf '[dev]\n' > /tmp/wt-bad/box/dev.ini
      (cd /tmp/wt-bad && just test selfcheck; echo rc=$?)
      ```

- [ ] 3. assemble 手動抽驗(dry-run 不執行 distrobox;STDOUT 只印指令、診斷走 STDERR)
  - [ ] 3.1 repo 根目錄 dry-run:印出指令、rc=0
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      ./script/box/assemble.sh "$@"
      distrobox assemble create --file box/dev.ini
      rc=0
      ```
    - 驗收方式
      ```bash
      just box assemble --dry-run; echo rc=$?
      ```
  - [ ] 3.2 從子目錄執行:結果與 3.1 相同(recipe 以 repo 根為工作目錄)
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      ./script/box/assemble.sh "$@"
      distrobox assemble create --file box/dev.ini
      rc=0
      ```
    - 驗收方式
      ```bash
      (cd doc && just box assemble --dry-run; echo rc=$?)
      ```
  - [ ] 3.3 缺 image:[ERROR]、rc=1、STDOUT 沒有 distrobox 指令
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      ./script/box/assemble.sh "$@"
      [ERROR] manifest missing required key 'image' in section [dev]: /tmp/a.ini
      error: recipe `assemble` failed on line 32 with exit code 1
      rc=1
      ```
    - 驗收方式
      ```bash
      printf '[dev]\n' > /tmp/a.ini; just box assemble --dry-run --file /tmp/a.ini; echo rc=$?
      ```
  - [ ] 3.4 單引號包空白 `image='   '`:視為空值拒絕
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      ./script/box/assemble.sh "$@"
      [ERROR] manifest missing required key 'image' in section [dev]: /tmp/c.ini
      error: recipe `assemble` failed on line 32 with exit code 1
      rc=1
      ```
    - 驗收方式
      ```bash
      printf "[dev]\nimage='   '\n" > /tmp/c.ini; just box assemble --dry-run --file /tmp/c.ini; echo rc=$?
      ```
  - [ ] 3.5 不成對引號:專屬訊息 unbalanced quote(不是誤報缺 image)
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      ./script/box/assemble.sh "$@"
      [ERROR] manifest image value has an unbalanced quote: 'ubuntu:26.04" (section [dev]): /tmp/b.ini
      error: recipe `assemble` failed on line 32 with exit code 1
      rc=1
      ```
    - 驗收方式
      ```bash
      printf "[dev]\nimage='ubuntu:26.04\"\n" > /tmp/b.ini; just box assemble --dry-run --file /tmp/b.ini; echo rc=$?
      ```
  - [ ] 3.6 多區段:M2 只支援單一盒
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      ./script/box/assemble.sh "$@"
      [ERROR] manifest declares multiple sections; worktool supports a single box: /tmp/d.ini
      error: recipe `assemble` failed on line 32 with exit code 1
      rc=1
      ```
    - 驗收方式
      ```bash
      printf '[dev]\nimage=ubuntu:26.04\n[debug]\nimage=ubuntu:26.04\n' > /tmp/d.ini; just box assemble --dry-run --file /tmp/d.ini; echo rc=$?
      ```
  - [ ] 3.7 image 在區段之前:區段外的 key 不算數
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      ./script/box/assemble.sh "$@"
      [ERROR] manifest missing required key 'image' in section [dev]: /tmp/e.ini
      error: recipe `assemble` failed on line 32 with exit code 1
      rc=1
      ```
    - 驗收方式
      ```bash
      printf 'image=ubuntu:26.04\n[dev]\n' > /tmp/e.ini; just box assemble --dry-run --file /tmp/e.ini; echo rc=$?
      ```

- [ ] 4. gate 防漏(必要 spec 被刪/清空不會因同層還有別的 spec 而綠燈)
  - [ ] 4.1 刪掉必要 spec:該層失敗並指名檔案
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      [ci] ERROR: integration required spec missing: test/integration/assemble_spec.bats
      error: recipe `integration` failed on line 45 with exit code 1
      rc=1
      ```
    - 驗收方式
      ```bash
      rm -rf /tmp/wt-del && cp -r . /tmp/wt-del && rm /tmp/wt-del/test/integration/assemble_spec.bats
      (cd /tmp/wt-del && just test integration 2>&1 | tail -3; echo rc=${PIPESTATUS[0]})
      ```
  - [ ] 4.2 清空必要 spec(0 案例):該層失敗並指名檔案
    - 預期看到資訊
      輸出類型：固定判準；本輪路徑代入佔位符，工具診斷的大小寫與行號可能依版本改變。
      ```text
      [ci] ERROR: integration required spec defines zero cases: test/integration/assemble_spec.bats
      error: recipe `integration` failed on line 45 with exit code 1
      rc=1
      ```
    - 驗收方式
      ```bash
      rm -rf /tmp/wt-empty && cp -r . /tmp/wt-empty
      printf '#!/usr/bin/env bats\nload ../helper/common\n' > /tmp/wt-empty/test/integration/assemble_spec.bats
      (cd /tmp/wt-empty && just test integration 2>&1 | tail -3; echo rc=${PIPESTATUS[0]})
      ```

- [ ] 5. CI 與流程(gh / git 查外部證據)
  - [ ] 5.1 一個 sub-issue 一個 PR:12 個 PR(#135-#146)各自 CI 全 pass,以 merge commit 合併(不 squash)
    - 預期看到資訊
      輸出類型：動態示例；數量、名稱及版本依實際查詢，明列的條件與結束碼為固定判準。
      ```text
      #135 pass=4
      #136 pass=4
      #137 pass=4
      #138 pass=4
      #139 pass=4
      #140 pass=4
      #141 pass=6
      #142 pass=7
      #143 pass=8
      #144 pass=8
      #145 pass=8
      #146 pass=8
      12d4431 Merge pull request #146 from ycpss91255/m2/134-just-interface
      ...(共 12 個 Merge pull request,#146 到 #135)
      7029917 Merge pull request #135 from ycpss91255/m2/122-manifest-format
      ```
      (每行只有 `pass=N`,沒有 fail / cancel / skipping;N 隨該 PR 當時的 gate 數量遞增:4 -> 6 -> 7 -> 8)
    - 驗收方式
      ```bash
      for n in $(seq 135 146); do printf '#%s ' "$n"; gh pr checks "$n" --repo ycpss91255/worktool --json bucket --jq 'group_by(.bucket) | map("\(.[0].bucket)=\(length)") | join(" ")'; done
      git log --oneline --merges main | head -12
      ```
  - [ ] 5.2 main 最新 commit 的 workflow 成功;`docker run` 只有 system-real 這一處帶 `--privileged`
    - 預期看到資訊
      輸出類型：動態示例；數量、名稱及版本依實際查詢，明列的條件與結束碼為固定判準。
      ```text
      completed success 12d4431 Merge pull request #146 from ycpss91255/m2/134-just-interface
      12d4431
      script/test/test.sh:165:    docker run --rm \
      script/test/test.sh:190:    docker run --rm --privileged \
      ```
      (第一行的 SHA 與第二行 `origin/main` 相同;兩個 `docker run` 中只有 190 行 —— `_run_system_real_in_runner`,即 `just test system-real` —— 帶 `--privileged`;其餘檔案裡的 `--privileged` 都是註解)
    - 驗收方式
      ```bash
      gh run list --repo ycpss91255/worktool --branch main --limit 1 --json status,conclusion,headSha,displayTitle --jq '.[] | "\(.status) \(.conclusion) \(.headSha[0:7]) \(.displayTitle)"'
      git rev-parse --short origin/main
      grep -rn '^ *docker run' script .github justfile dockerfile
      ```
  - [ ] 5.3 codex 協作:每個 PR 都有 [codex] 留言判定可合併(原始四層複審與十一輪複驗在 PR #20)
    - 預期看到資訊
      輸出類型：動態示例；數量、名稱及版本依實際查詢，明列的條件與結束碼為固定判準。
      ```text
      #135 2
      #136 1
      ...(12 行,每行數字 >= 1)
      #146 1
      ```
    - 驗收方式
      ```bash
      for n in $(seq 135 146); do printf '#%s ' "$n"; gh pr view "$n" --repo ycpss91255/worktool --comments | grep -c '\[codex\].*可合併\|最終判定:.*可合併'; done
      ```

- [ ] 6. 文件(grep 查內容)
  - [ ] 6.0 just 介面決策在 design.md(base 模型、ADR 引用)與 README
    - 預期看到資訊
      輸出類型：動態示例；數量、名稱及版本依實際查詢，明列的條件與結束碼為固定判準。
      ```text
      README.md:1
      doc/design.md:11
      ```
    - 驗收方式
      ```bash
      grep -c '通用介面\|ADR-0000001' doc/design.md README.md
      ```
  - [ ] 6.1 manifest.md 有引號規則、驗證邊界、固定版本(1.8.2.5 / 29.8.0)、host 只留 runner 映像
    - 預期看到資訊
      輸出類型：動態示例；數量、名稱及版本依實際查詢，明列的條件與結束碼為固定判準。
      ```text
      17
      ```
    - 驗收方式
      ```bash
      grep -c '引號規則\|驗證邊界\|1.8.2.5\|29.8.0\|runner 映像' doc/manifest.md
      ```
  - [ ] 6.2 manifest.md 的 M2 驗收紀錄表有三列(審核時填 SHA 與結果)
    - 預期看到資訊
      輸出類型：固定判準；本項要求三列與結束碼，審核 SHA 和結果依實際填寫。
      ```text
      | 自動化全綠(lint + u
      | 一鍵自檢 `just test
      | 真實可用盒(`script/
      ```
    - 驗收方式
      ```bash
      grep '^| 自動化全綠\|^| 一鍵自檢\|^| 真實可用盒' doc/manifest.md | cut -c1-20
      ```

- [ ] 7. 選做:真實主機(需 host 有 distrobox;host 沒裝可略過 —— 1.5 已在 Docker 內做等價的真實盒驗證)
  - [ ] 7.1 一鍵 assemble、進盒可用、冪等、可清理
    - 實機執行前，請人工確認沒有同名 `dev` 盒；若已存在或無法確認，勿執行此項。最後的刪除命令只可清除本輪建立且已確認屬於本輪的盒；無法確認所有權時勿按名稱刪除。這些確認由人執行，以下指令不會自動檢查。
    - 預期看到資訊
      輸出類型：工具版本會影響的輸出；版本與清單依目前工具，明列的行為與結束碼為固定判準。
      ```text
      ripgrep 15.x.x ...
      0.6x (fzf 版本)
      fish, version 4.x
      (第二次 assemble 不重建;rm 後 docker ps -a 無 dev)
      ```
    - 驗收方式
      ```bash
      just box assemble
      distrobox enter dev -- rg --version && distrobox enter dev -- fzf --version
      distrobox enter dev -- fish --version
      just box assemble
      distrobox rm -f dev
      ```

## M3 終端自動進盒 + 效能

- 測試機驗收工具:實機項目 5.1 / 5.3 / 5.4 在用完即丟的測試機上執行,測試機不得安裝 gh、不得登入 GitHub,也不需要 jq(#1102);實機項目只把結果寫成紀錄檔,由開發機發佈。需要的工具有 `timeout` / `mktemp` / `sort` / `wc` / `cut` / `sha256sum` / `stat` / `sleep` 等 coreutils 指令、`awk` / `grep` / `sed`,以及 `find`(findutils;3.1 / 3.4 / 3.5 / 3.10-3.13 / 5.1 / 5.2 / 5.2.1-5.2.3 / 5.3 / 5.4 用)、`diff`(diffutils;3.4 用)、`cmp`(diffutils;3.1-3.3 / 3.5-3.13 / 5.1 / 5.2 / 5.2.1-5.2.3 / 5.3 / 5.4 用)、`flock`(util-linux;3.5 用)、`setsid`(util-linux;5.4 用)、`ps`(procps;5.2 / 5.2.2 / 5.2.3 / 5.3 用)、`kill`(PATH 上的外部執行檔,不是 shell 內建,procps;5.2 / 5.2.2 / 5.2.3 / 5.3 用)、`gapplication`(glib;5.2 / 5.2.2 / 5.2.3 / 5.3 用)(各工具括號內的項目由 `test/unit/acceptance_tools_spec.bats` 從腳本的前置檢查推導比對；5.4 每格以子行程執行完整的 5.1，所以也列入 5.1 需要的工具，缺任何一項都在啟動第一格前回退出碼 3);3 需要 host 的 PATH 上有 `distrobox` 與 `ghostty`(setup 解析這兩個絕對路徑寫進決策 log 與受管 command,少一個就沒得驗);5(實機)另需真的建得起盒、開得起 ghostty 視窗。1-2、4、6 不需 distrobox / ghostty。5.2.3 的視窗專用工具僅在備份有 `processes-before` 時需要；缺少時先還原磁碟檔案、保留備份並回 3。少任何一項時,對應的驗收指令 會印 `[UNAVAILABLE] <腳本>: <工具> not found on PATH` 並回非 0(退出碼 3),絕不會靜默跳過而讀成通過。
- 開發機驗收工具:發佈與外部證據(#1102),需要`gh`(已登入,2.1-2.3 / 6.1-6.3 用)、`jq`(6.1 / 6.3 用)；2.1、2.3 僅在 CI 證據模式需要 gh。`just test publish <紀錄>` 在開發機把測試機寫出的實機紀錄發到 #22:需要已登入的 `gh`(以 `gh api --jq` 取回留言,不需 host 的 `jq`,#1122)、`sha256sum`、`cmp`、`mktemp`、`timeout` 與基本 coreutils 指令；缺 `gh` 時印 `[UNAVAILABLE] publish.sh: gh not found on PATH` 並回 3。開發機沒有 distrobox／ghostty 的需求。

- 設定備份與還原的完整性檢查假設備份在檢查與還原期間不被並行修改；
  檢查無法驗證沒有可信簽章的資料是否遭一致竄改。

- 外部證據：`just test evidence` 查驗固定的 M3 sub-issue PR CI 結果、
  決議紀錄與 blocked review 後續（6.1–6.3）；可傳入項目編號單獨執行，
  `--list` 列出項目。查詢失敗或證據不足不算通過。
  - 各項可用 `just test evidence 6.1`、`just test evidence 6.2` 或
    `just test evidence 6.3` 執行；逐列印查驗結果，最後印 `rc=0`
    表示通過、`rc=1` 表示失敗，缺少必要工具回 `rc=3`。
  - 6.1：#152–#156、#165–#169 的 CI 均通過；#152 早於 arm64 runner，
    其餘 PR 需兩種架構。對應 issue 依序為 #151、#149、#150、#21、
    #23、#164、#163、#160、#161、#162。每個 PR 的 checks 非空且全部 pass，
    並恰有一行 `Closes #` 指向對應 issue，十個 issue 互異（`distinct=10`）。
    參照須單獨成行，issue 編號後僅可接空白。程式碼圍欄內的行不計入。
    #153 起 amd64 與 arm64 的相異 check 名稱數均大於零且相等，兩組名稱不重疊。
    各列印 `total`、`nonpass`、`amd`、`arm`、`both`、`closes` 與 `issue`；
    查詢或解析失敗會印 `gh-failed`、`jq-failed`、`grep-failed`，空回應、
    格式錯誤、數量不符或 `issue-mismatch` 均不通過。
    輸出類型：固定判準；各查詢的計數為動態值，架構、配對及失敗條件依本項比對。
  - 6.2：查詢指定 issue 的 `[claude]` 留言，檢查各決議關鍵字均存在：
    #22 須有 `median=<數字> ms`（可含小數）與「維持 docker + 預設 runc」，#148 須有
    「只用 LTS」與「ubuntu-24.04-arm」，#21 須有「預設 = 直接進盒」與「印 log」。
    留言查詢涵蓋所有分頁；各列印 `median-ms`、`runc`、`lts-only`、
    `arm-runner`、`default-enter`、`log` 中對應 issue 的欄位。
    每格必須為 `1`。`0` 表示未找到決議，`no-comments` 表示沒有該留言，
    `gh-failed`／`grep-failed` 表示查詢／搜尋失敗，均不通過。
    輸出類型：固定判準；查詢結果依實際留言，欄位值、關鍵字及失敗條件依本項比對。
  - 6.3：#156、#165–#169 的最後 `[codex]` 判決需可合併；原本 blocked
    的 #152、#153、#154、#155 分別由 issue #163、#164、#162、#161
    與修復 PR #166、#165、#169、#168 接續，修復 PR 的最後判決需可合併。
    原 PR 的最後判決須為 `blocked`，其 `[claude]` 留言須指向唯一的對應
    follow-up issue；查詢回傳的已合併修復 PR 中，恰有一個在 fenced code
    區塊之外以行首 `Closes #` 指向該 issue（此查詢未分頁，唯一性限於回傳集合），
    且須符合上述固定配對。四個 follow-up 與四個修復 PR 各不相同
    （`distinct-follow-ups=4`、`distinct-fix-prs=4`）。留言查詢涵蓋
    所有分頁，判決取自最後一則含判決行的 `[codex]` 留言。
    逐列印原判決、follow-up、修復 PR 與鏈的 `ok`／`BAD`。
    合法修復鏈可包含 `blocked`；必要判決為 `blocked` 或 `NOT`、鏈為 `BAD`，
    或出現 `gh-failed`、`no-codex`、`no-follow-up`、`no-fix-pr`、`jq-failed`、
    `no-claude-comment`、`grep-failed`、`bad-fix-pr` 均不通過。
    輸出類型：固定判準；查詢結果依實際回傳集合，固定配對、唯一性範圍及失敗條件依本項比對。
- TDD 證據：`just test gate 2.2` 檢查十個 sub-issue PR 描述中
  非空 RED 區塊先於非空 GREEN 區塊及完整結果集合；直接執行
  `bash doc/evidence/tdd.sh` 可檢查指定 PR，但不替代 gate 的集合判準。
  證據內容仍需人類審閱。

- [ ] 1.1 使用者介面：`just box` 列出 assemble、bench、default、enter、help、setup、status 七個動作，`just box help` 依序列出五支腳本的 usage。
  - 驗收方式：`just test ui 1.1; echo rc=$?`。
  - 預期看到 recipe 清單及以下 usage 行，最後顯示 `five-usages` 與 `rc=0`；recipe 說明與行寬可隨工具版本變動。
    輸出類型：工具版本會影響的輸出；固定判準為依序出現下列五支腳本的 `Usage: <腳本名>` 前綴與結束碼。前綴後的參數文字為示例。
    ```text
    Usage: assemble.sh [--file <manifest>] [--home <path>] [--dry-run]
    Usage: bench.sh [--box NAME] [--runs N] [--warmup N] [--max-ms N] [--json]
    Usage: setup.sh [--auto-enter yes|no] [--terminal ghostty|none]
    Usage: status.sh
    Usage: enter.sh [--box <name>] [--distrobox <path>] [--timeout <seconds>]
    five-usages
    rc=0
    ```

- 交接前:同步驗收 PR 後取得最新 head SHA,在該 linked worktree 前景執行
  `.agents/script/monitor/full-run.sh --repo <repo> --sha <PR head SHA> --dispatch --wait 540`;
  回 3 時繼續以前景 `--wait 540` 查詢,總上限 10800 秒。只有回 0 才繼續 Scratch 與交接;
  查不到、查詢失敗、SHA 不符、仍 pending 或必要測試未完整成功均拒絕交接(#837、#899)。
  綠燈要求兩架構(`ubuntu-latest`、`ubuntu-24.04-arm`)的 full-serial/isolation 各一個
  completed/success job,各有成功的 `Verify checkout <PR head SHA>` 實際 HEAD 比對步驟。
  workflow success 但 job skipped 不算完整驗證,最新非綠燈也不回退舊綠燈。
  `milestone-handover` 的 Head -> Full run -> Scratch 順序使用同一個檢查。

- 自動:進盒延遲量測腳本的 shell median ≤ 300 ms;**整條「開窗 -> setup 受管 command -> `enter.sh` wrapper -> `distrobox enter dev` -> 盒內
  fish」鏈在 CI 內無頭驗證**(issue #172),分兩層。#374 延遲 gate 讀取隔離暫存設定中 setup
  實際寫出的受管 command,經 wrapper 量測 enter / shell / inbox;setup 準備不計時,
  shell median 仍以 300 ms 判定。Ghostty 的受管 command 直接進入盒內 fish，由使用者自行啟動 herdr。
  - 第一層(整合層 ghostty 組,不需顯示器,`just test integration`):
    `just box setup` 寫出的受管區塊交給**真的 ghostty** 讀 ——
    `ghostty +validate-config` 接受該檔,`ghostty +show-config` 解析出的生效
    `command` 恰為 `'<repo>/script/box/enter.sh' --distrobox '<distrobox 絕對路徑>' --box 'dev'`,後面沒有額外命令
    (issue #175:受管 command 寫**已 quote 的**絕對路徑,斷言同時 refute 裸名字
    那一行;另有一案以含空白與 `$(...)` 的安裝路徑證明 quoting 真的擋得住);
    `--box <name>` 也照樣傳到 ghostty;並以「`--auto-enter no`
    之後不再有該指令」與「亂鍵設定被 `+validate-config` 拒絕」兩個對照案例證明
    斷言不是恆真。
  - 第二層(system-real 組,`just test system-real`):在 DinD 內用
    `xvfb-run -a` 開一個**真的 ghostty 視窗**,以測試寫入的
    `distrobox enter dev -- fish <script>` 驗證盒內執行;另以 setup 實際寫出的
    wrapper command 加上 `-- fish <script>` 驗證桌面 PATH 下的完整進盒路徑。
    兩者皆斷言**盒內**留下的標記檔顯示 fish 版本、
    `herdr=no`（進盒時未自動啟動 herdr）與**所用引擎的容器檔存在**(issue #179 寫的 `/run/.containerenv` 是
    podman 的;docker 對應的是 `/.dockerenv`,distrobox 自己也以兩者之一判定在容器
    內——斷言因此 Docker / Podman 通用:要求的是所用引擎的那一個)、寫檔的 fish 所在
    的 **mount namespace 等於引擎回報的 dev 容器 pid 的**(不是 runner 自己的——
    DinD runner 本身也是 docker 容器、自己也有 `/.dockerenv`,光看檔案分不出兩者),
    且節點名等於 `docker inspect dev` 的 hostname(runner 自己沒有 fish,preflight
    先證明,所以回答的只可能是盒內那一個)。判準是盒內標記檔,不是 ghostty 的結束碼。issue #175 再加
    一案:把 ghostty 的 PATH 換成桌面工作階段那種(只放得到容器引擎,**沒有**
    distrobox),先以對照斷言證明該 PATH 下裸 `distrobox` 是 127,再用
    `just box setup` 自己解析寫進受管區塊的 wrapper 與 distrobox **絕對路徑**跑完同一條鏈。
    冷啟動(#434、#472):以 host `SHELL=/bin/bash` 建盒,在尚未初始化時
    執行 setup 實際寫出的 Ghostty 受管命令;送出任何輸入前先觀察預設登入
    行程為 fish、mount namespace 等於 dev,並驗證首次初始化持續輸出不同的
    進度、完成訊息與非空紀錄。unit 測試從同一類 setup 寫出的命令驗證
    失敗及 timeout 有界且顯示診斷和復原方式。
  - herdr 隔離（#1133、#1137）：host 已有 herdr server 時，驗證 Ghostty 受管命令與其他進盒路徑。
    即使進盒前的環境含 host herdr 變數，盒內 CLI 仍只連到盒內 server。測試也覆蓋共享設定
    與 host `XDG_CONFIG_HOME` 情境。
  - 遠端（#1135）：CI 以 sibling 容器的 SSH 與 herdr server 驗證非互動
    `herdr machine add`，以及盒內 `herdr --machine <label> agent list` 能列出該遠端專有的 agent。
    透過實際安裝的 `herdr-machine` 輔助指令補驗仍待 [#1191](https://github.com/ycpss91255/worktool/issues/1191)。
  - 防卡與假陽性防護各有負向測試:盒內 payload **先寫 ready 標記再**
    `exec sleep infinity`,測試只在 ready 標記出現的前提下接受 `timeout` 的 124
    (否則是「沒進到盒子」這個不同的失敗),並以耗時上下界證明它跑滿預算才被砍;
    另有案例實地**觀測並量測** `gtk-single-instance` 開啟時的假陽性:第二次啟動
    **遠比它要求的指令可能耗費的時間更快就返回 0**(該指令永不結束),而在它
    **返回後隨即取樣**時,那個指令還沒開始;之後才開始 —— 順序以「start 檔 mtime
    嚴格晚於該時間戳」量出來。取樣不是返回瞬間的原子快照,但方向上只會讓案例假紅、
    不會假綠。期間沒有任何指令跑完。因此測試設定一律明寫
    `gtk-single-instance = false` 並以盒內標記檔為證。
- 人類:實機開新終端主觀順暢、開窗到提示字元無明顯延遲。host 已有 herdr server 時，依 5.2 手動比對盒內外 session；盒內有可用遠端時，確認可列出遠端 agent。條件不足時維持待驗。

### 非實機驗收入口

執行 `just test accept-all` 依序驗證 ui、gate、setup、diagram 與 evidence；任一群組失敗即停止並列出已通過和未執行的群組。全部通過回 0，失敗回 1，無法驗證或結果未定回 3。群組不可用時會印 `UNAVAILABLE (rc=3)`，總結仍印 `VERDICT FAIL`，請一併轉錄 exit 3。此指令不執行需使用實機的 realbox。`just --list test` 列出測試與驗收動詞，不執行驗證。

要在本機重現 CI 的 `verify-all`，先執行 `just test verify-env` 驗證環境。兩個入口各自建置及清理本輪驗收映像，無須保留前一次的 tag。在本機 shell 將具備 GitHub 證據查詢權限的唯讀 token 設為 `GH_TOKEN` 並匯出（`export GH_TOKEN`），再執行 `just test verify-all`。依 [CI job 驗收追蹤](workflow.md#ci-job-驗收追蹤363)，容器透過 `GH_TOKEN` 進行唯讀證據查詢，因此即使本機的 `gh` 已登入，也需要匯出此變數。

`just test verify-all` 與 CI 使用同一個入口，在該映像內執行 `just test accept-all`，checkout 在容器內外使用同一絕對路徑。從 linked worktree 執行時，另以唯讀方式掛載 `git rev-parse --path-format=absolute --git-common-dir` 取得的目錄；取不到時明確失敗，不啟動容器。一般 clone 不多掛任何東西。

### 自動測試驗收

- [ ] 2. 自動測試:七個階段全綠(含 300 ms 進盒延遲 gate)
  - [ ] 2.1 裸 `just test` 跑完七個階段(依序為 lint、unit、matrix、integration、system、acceptance、system-real);system-real 確認盒內有 fish、首次進盒以 SHA-256 驗證並安裝 herdr，且 `herdr --version` 回報釘選版 0.9.5（#1201）,bench 以 `fish -c exit` 通過 `--max-ms 300`,負向 `--max-ms 1` 會咬
    - 預期看到資訊(完整入口請預留至少一小時，負載下實測約 65 分鐘（見上方說明）;每層 `required specs OK` 後全部 ok,案例數隨版本增加不釘死)
      輸出類型：動態示例；編號、數量、SHA、行號與實測值不逐字比對，固定判準依本項說明。
      ```text
      ./script/verify/gate.sh "$@"
      ...(stdout：每層的 N 由來源掃描取得，1..N 全部 ok;沒有 not ok，skip 僅允許下列 unit 負載重現例外)
      ok 10 real engine (#1128): distrobox enter dev -- command -v tmux finds nothing (the box has no tmux package)
      ok 11 real engine: distrobox enter dev -- fish --version prints a fish version (auto-enter prerequisite)
      ok 12 real engine (#1201): default assemble initializes Herdr with the pinned version and SHA-256
      ...(省略其餘 herdr 與盒 HOME 案例)
      # bench: enter: min=91.1 median=93.8 max=102.0 ms
      # bench: shell: min=95.2 median=99.7 max=100.3 ms
      # bench: inbox: min=4.7 median=5.1 max=5.9 ms
      # bench: [INFO] shell median 99.7 ms within --max-ms 300
      ok 16 real engine: bench.sh --box dev --runs 5 --warmup 2 --shell 'fish -c exit' --max-ms ENTER_MAX_MS exits 0 (enter-latency gate on fish) and prints the enter, shell and inbox metric lines
      # bench-gate: [ERROR] shell median 98.4 ms exceeds --max-ms 1
      ok 17 real engine: bench.sh --box dev --runs 1 --warmup 0 --shell 'fish -c exit' --max-ms 1 exits 1 with the threshold message (the gate bites on a real box)
      ...(接著重播 stderr，以下省略其他階段的診斷)
      ./script/test/test.sh
      [ci] ShellCheck OK
      （required specs OK 的案例與檔案數直接由 script/test/test.sh 掃描現行 declarations）
      ...(各層的 `[ci] <tier> bats OK`)
      [ci] system-real bats OK
      [system-real] cleanup: containers left in the nested daemon: 0
      rc=0
      ```
      (本項完整擷取整條 `just test` 的 stdout 與 stderr 後，先將 stdout 重播到 stdout，再將 stderr 重播到 stderr，各串流內的內容與順序保留；上例按重播順序列出，不代表執行當下兩串流的交錯順序。`[ci]` 與 `[system-real]` 行屬於 stderr。數字是你機器的實測;判準 = `just test` **自己**回 0,加上 shell median ≤ 300 且三行指標都在。自動測試只證明「盒內有 fish 與固定版 herdr、進盒 + 起 fish ≤ 300 ms」;「ghostty 開窗 -> 受管 command -> 盒內 fish」整條鏈由 2.3 在 CI 內驗證,實機主觀感受由 5.2 驗)
    - 依 ADR 0003，若 `just test` 回 1，且完整 system-real TAP 的所有紅燈都只來自上述兩個 bench 案例，每個紅燈都同時帶有 assertion 的 exit 3 與 bench 主機忙碌的未判定診斷，2.1 印出「延遲 gate 未判定、請在閒置時重跑」並回 3，不印 PASSED／FAILED。其他失敗、混合失敗、輸出不完整或無法可靠辨識時，一律回 1；system-real 本身仍將 bench 的 3 當紅燈，CI 不跳過 gate。2.1 分別完整擷取兩個串流，再依上述順序重播供判讀；未判定辨識不依賴 stdout 與 stderr 之間的到達順序。
    - 唯一 skip 例外：未設 `WORKTOOL_STRESS=1`（未設定或值不是 `1`）時，unit 層只允許以下三個 CPU 負載重現案例以列出的訊息 skip。除此之外，每層都不得有任何 skip；設 `WORKTOOL_STRESS=1` 時，這三個案例也不得 skip。案例名稱與訊息必須完全符合 `lib/test_shard.sh` 的共用豁免清單（整層與分片聯集都使用）。

      | 案例名稱 | skip 訊息（TAP 後綴） |
      | --- | --- |
      | `verify_run: HUP under CPU load always finishes before cleanup` | `# skip set WORKTOOL_STRESS=1 to run CPU repro` |
      | `5.1: group HUP under CPU load finishes before cleanup during assemble and bench` | `# skip set WORKTOOL_STRESS=1 to run CPU repro` |
      | `timeout cleanup: TERM-ignoring just descendant under CPU load` | `# skip set WORKTOOL_STRESS=1 to run CPU repro` |

      另跑這三個案例時，設定 `WORKTOOL_STRESS=1`，透過 `just` 在 Docker 內執行各自的切片：
      ```bash
      WORKTOOL_STRESS=1 just test unit test/unit/verify_run_signal_spec.bats --filter '^verify_run: HUP under CPU load always finishes before cleanup$'
      WORKTOOL_STRESS=1 just test unit test/unit/verify_realbox_spec.bats --filter '^5\.1: group HUP under CPU load finishes before cleanup during assemble and bench$'
      WORKTOOL_STRESS=1 just test unit test/unit/verify_realbox_spec.bats --filter '^timeout cleanup: TERM-ignoring just descendant under CPU load$'
      ```
      #582 的 Docker amd64 重現：四個 CPU worker 與 assemble shell 固定在同一個允許的 CPU，timeout 監督程序不固定 CPU；沿用 0.2 秒 stub，各跑 30 次。修正前漏印診斷 17/30，修正後 0/30；兩輪 descendant 的 PID 就緒標記皆為 30/30，且沒有存活的 descendant 或延遲寫入。原因是逾時監督程序退出後立即清除 process group，內層 shell 未必來得及印診斷；改由存活的外層在取得監督結果後印出 assemble 失敗訊息。這是產品程式競態，未改逾時長度或清理順序。
    - 驗收方式
      ```bash
      just test gate 2.1; echo rc=$?
      ```
    - CI 模式（#833，#824 第 1 項）：當 CI 在同一個 run 的 gate job 之後執行此項，並以 `WORKTOOL_VERIFY_GATE_RUN`／`_SHA`／`_REPO` 指名該 run；此時 2.1 不再重跑 `just test`，改判讀該 run 中每個架構、裸 `just test` 每個階段（`script/test/test.sh` 的 `HOST_STEPS`）的 gate job：每個都必須恰好一個、`completed`、`success`、屬於該 run 且 head sha 相同；缺少、重複、執行中、skipped、cancelled、失敗或 sha 不符一律失敗（fail closed）。stdout 逐行列出沿用的 job：`reused: <job 名稱> success run=<run> job=<id>`。三個變數只設一部分時回 3（UNAVAILABLE），不會退回本機模式。本機 `just test gate 2.1` 三者都不設，照常完整執行 `just test`。
  - [ ] 2.2 TDD 證據:固定十個 sub-issue PR(#152-#156、#165-#169)的描述都有一個非空的 RED 程式碼區塊,且其後另有一個非空的 GREEN 程式碼區塊(只證明「有貼輸出且順序正確」,不判讀內容語意;`red=` / `green=` 是該區塊開頭的行號)
    - 預期看到資訊(10 行,每行 order=ok;行號依 PR 內容而異)
      輸出類型：動態示例；編號、數量、SHA、行號與實測值不逐字比對，固定判準依本項說明。
      ```text
      #152 order=ok red=31 green=51
      #153 order=ok red=21 green=40
      #154 order=ok red=27 green=41
      #155 order=ok red=31 green=49
      #156 order=ok red=29 green=49
      #165 order=ok red=25 green=72
      #166 order=ok red=21 green=58
      #167 order=ok red=20 green=56
      #168 order=ok red=25 green=44
      #169 order=ok red=22 green=47
      rc=0
      ```
      (失敗時的樣子:缺段、區塊是空的或順序錯是 `#N order=BAD ...`,查詢失敗是 `#N evidence=gh-failed`,兩者最後都 `rc=1`。
      判準是「上面這十個 PR 各有一行、各只有一行 `order=ok`,且 `green` 大於 `red`」,不是「有看到某一行 order=ok」——
      `script/verify/gate.sh` 就是照這個集合判的:少一個、多一個、重複一個都會被指名並回 `rc=1`。
      **行的順序也在判準內**:十行全對但其中兩行對調,代表檢查程式跑的是另一份清單,
      `gate.sh` 會印出實測順序與本文件公佈的順序並回 `rc=1`)
    - 驗收方式
      ```bash
      just test gate 2.2; echo rc=$?
      ```
  - [ ] 2.3 「開窗 -> 進盒 -> fish」整條鏈由 CI 自動驗證(#172):整合層用真的 ghostty 斷言受管區塊解析出的 command;system-real 用 `xvfb-run` 開真視窗,判準是**盒內**留下的標記檔(runner 自己沒有 fish);另有 #434 冷啟動：在尚未啟動的乾淨盒上執行 setup，讀回並在 PTY 終端原樣執行受管命令，以至少兩次變動的進度更新、初始化完成與盒內 fish 輸出判定成功；失敗與 timeout 則由 unit 的 setup 命令入口驗證有界非零結果、原因與復原訊息。並有防卡與假陽性兩個負向測試
    - 預期看到資訊（本機成功時依序印 integration 與 system-real 兩段，中間空一行）。每段先擷取完整的 tier 輸出再篩選。上游非零時診斷保留原結束碼，2.3 將失敗統一回 1。上游回 0 但證據缺漏或不符判準時，2.3 也會回 1。轉錄時保留診斷與 2.3 自己的結束碼。
      輸出類型：動態示例；編號、數量、SHA、行號與實測值不逐字比對，固定判準依本項說明。
      ```text
      ok 38 the managed ghostty command enters the box login shell without a multiplexer
      ok 39 setup then status: status reports the stored decisions and the ghostty and distrobox blocks without a multiplexer decision
      ok 1 preflight: a real ghostty is on PATH and reports its version
      ok 2 setup.sh writes a ghostty config that +validate-config accepts
      ok 5 +show-config follows setup.sh --box work (the box name reaches ghostty)
      ok 6 #175: the effective command ghostty resolves is an ABSOLUTE distrobox path, not the bare name
      ok 9 #175r2: a distrobox path holding a newline is refused, because ghostty could not parse what it would write
      ok 10 #175r1: a distrobox path with spaces and metacharacters survives ghostty and the shell it hands the command to
      ok 11 after setup.sh --auto-enter no there is no enter command left for ghostty to run
      ok 12 +validate-config refuses a config ghostty cannot parse (the check bites)

      # chain-cold: changing progress updates=42; setup command entered fish in dev
      ok 5 ghostty chain cold start (#434): setup-written command reports continuous first-init progress and enters fish
      ok 12 ghostty chain: the managed block pins gtk-single-instance = false (no D-Bus false positive)
      # chain: inbox-ok fish=4.2.1 ctrenv=/run/.containerenv mntns=mnt:[1234] herdr=no host=ca83e9d035cd
      # chain-in-box: marker mntns=mnt:[1234] == dev container; host=ca83e9d035cd == docker inspect dev hostname
      ok 13 ghostty chain: a real window runs the managed block's command and leaves a marker INSIDE the box (fish, the box's mount namespace, no herdr)
      # hang-ready: hang-ready fish=4.2.1 host=ca83e9d035cd
      # hang: in-box command started, then timed out after 45s (budget 45s, status 124)
      ok 14 ghostty chain: a command that has STARTED inside the box and never ends FAILS within its budget instead of hanging
      # single-instance: PRIMARY=up
      # single-instance: SECOND_RC=0
      # single-instance: SECOND_ELAPSED=1
      # single-instance: STARTED_AT_RETURN=1
      # single-instance: FORWARDED_STARTED=yes
      # single-instance: FORWARDED_AFTER_RETURN=yes
      # single-instance: FORWARDED_DELAY_MS=319
      # single-instance: RUNNING_COMMANDS=2
      # single-instance: PRIMARY_WRAPPER_ALIVE=yes
      # single-instance: COMMAND_FINISHED=no
      ok 15 ghostty chain: with gtk-single-instance on, a forwarded launch exits 0 while the command it asked for has not begun yet (the false positive the guard prevents)
      # chain-desktop-path: inbox-ok fish=4.2.1 ctrenv=/run/.containerenv mntns=mnt:[1234] herdr=no host=ca83e9d035cd
      # chain-desktop-path-in-box: marker mntns=mnt:[1234] == dev container; host=ca83e9d035cd == docker inspect dev hostname
      ok 16 ghostty chain (#175): the absolute distrobox path just box setup writes enters the box from a desktop session's PATH
      rc=0
      ```
      (`host=` 是那一輪盒子的容器 id、`fish=`、`FORWARDED_DELAY_MS=` 與 `SECOND_ELAPSED=` 是實測值,每次都不一樣,不要照字面比 —— 尤其 `SECOND_ELAPSED` 是「第二次啟動花了幾秒」,測試接受的是 0-15,上面印 `1` 只是某一輪的實測(round 11:一輪量到 `0`,照字面比會無故變紅);判準是這些 `ok` 行都在、沒有 `not ok`、`FORWARDED_STARTED` / `FORWARDED_AFTER_RETURN` 是 `yes`、`COMMAND_FINISHED` 是 `no`、整段 `rc=0`。任何一層出現 `not ok`,即使該層 `just test` 回 0 也算失敗;integration 紅掉時不會再跑 system-real。hang 案例只在盒內 ready 標記出現後才接受 `timeout` 的 124,否則算「沒進到盒子」這個不同的失敗;single-instance 案例證明為什麼所有測試設定都明寫 `gtk-single-instance = false`。
      `script/verify/gate.sh` 判的就是上面這整組,不是「有某一行對到就算數」:integration 與 system-real 的 `ok` 案例分別以 `INTEGRATION_CASES` 與 `SYSTEM_REAL_CASES` 清單為準(以案例敘述比對,不比 `ok` 後面的編號,編號會隨新增案例位移)，清單中的每個案例各出現一次、不能多也不能少，只適用於 pattern 選中的 `ok` 行（含 ghostty）；其餘案例的失敗由 `^not ok` 與 tier rc 擋住;`herdr=no`、`PRIMARY=up`、`SECOND_RC=0`、`STARTED_AT_RETURN=1`、`FORWARDED_STARTED=yes`、`FORWARDED_AFTER_RETURN=yes`、`RUNNING_COMMANDS=2`、`PRIMARY_WRAPPER_ALIVE=yes`、`COMMAND_FINISHED=no` 這些判定值逐字比對,`ctrenv=` 必須是 `/run/.containerenv` 或 `/.dockerenv`，mntns 相等由 bats 案例保證，`gate.sh` 只檢查 `mntns=mnt:[數字]` 格式與字面 `== dev container`；`host=` / `fish=` / `FORWARDED_DELAY_MS=` / budget 秒數這些實測值只比形狀;`SECOND_ELAPSED=` 也是實測值,但本文件公佈了它的範圍(0-15),所以 `gate.sh` 就照 `0-15` 比 —— 只比 `[0-9]+` 的話,`SECOND_ELAPSED=999`(第二次啟動花了十六分鐘才返回,正好是本案例要否證的那件事)也會過;`# hang-ready:` 必須排在 `# hang:` 與 hang 案例之前。新增一個 ghostty 鏈案例時,這份文件的區塊與 `gate.sh` 的清單要一起改)
    - 驗收方式
      ```bash
      just test gate 2.3; echo rc=$?
      ```
    - CI 模式（#833）：同 2.1 的條件下，2.3 不再重跑 integration 與 system-real，改判讀同一個 run 中每個架構的 `test-integration (<runner>)` 與 `test-system-real (<runner>)` job（判準與 2.1 相同，fail closed），再下載這些 job 的 log、去掉時間戳記後，以本機模式相同的區塊檢查（案例集合、判準值、順序、`^not ok`）逐一判讀；stdout 先列 `reused:` 行，再依 tier（integration、system-real）分組，各組內按 runner 印出區塊。本機模式不變。
  - [ ] 2.4 驗收程式本身的負向:2.2 的檢查程式會咬錯誤的證據;沒有 `pipefail` 的 pipeline 會漏掉上游失敗(#176 item 7 / item 8 的回歸守門)
    - 預期看到資訊(前四行 = 檢查程式咬住順序顛倒與空的 RED 區塊;後兩行 = 同一條 pipeline 有無 `pipefail` 的差別)
      輸出類型：固定判準（佔位符以本輪路徑替換後逐字比對；省略號只表示省略內容）。
      ```text
      order=BAD red=6 green=0
      wrong-order rc=1
      order=BAD red=0 green=0
      empty-red-block rc=1
      guarded-rc=7
      unguarded-rc=0
      rc=0
      ```
      (前四行是 `script/verify/gate.sh` 拿 2.2 的檢查程式去跑兩份壞掉的證據:兩次都必須
      **先** exit 1(拒絕),印出來的判定行才拿去比對。`unguarded-rc=0` 是**刻意留下的
      反例**,不是本清單還在用的寫法 —— 它就是這一項要示範的那個缺陷:上游 exit 7,
      整條 pipeline 仍然回 0。`script/verify/` 的每支腳本都不用這種寫法:外部指令的輸出
      先收進變數或檔案、先判它自己的結束碼再用)
    - 驗收方式
      ```bash
      just test gate 2.4; echo rc=$?
      ```

- [ ] 3. 進盒設定:user 可選、預設直接進盒、每個決策印 log(`script/verify/setup.sh` 每項自建拋棄式 HOME 並在 EXIT / INT / TERM / HUP 清掉,不動你的家目錄)

  受管檔案是**使用者的**,`just box setup` 只是在裡面租一個區塊。所以**每一個**會寫入或移除受管區塊的項目 —— 3.1 / 3.2 / 3.3 / 3.5 / 3.6 / 3.7 / 3.8 / 3.9 / 3.10 / 3.11 / 3.12 / 3.13 —— 都在跑 setup **之前**就先把臨時 HOME 的 ghostty 設定與 `~/.config/herdr/config.toml` 種進三行看得出來的使用者內容,並在每一次寫入、改寫、移除之後再查一次:受管區塊以外的內容必須還是那三行、順序不變、一行不多一行不少，連檔尾空白行與最後換行也必須相同。這是 `user-content <時機>: ghostty=intact herdr-config=intact` 那幾行。少了這個斷言,一個「把整份設定覆寫成受管區塊」的 setup 會讓區塊在、`status` 說 `present`、檔案數與結束碼全對 —— 而使用者的 ghostty 設定已經被刪掉了。3.4 不在名單裡,因為它只驗「被拒絕的輸入」與壞掉的狀態檔,整項從頭到尾不寫也不移除任何受管區塊(它反而要求 HOME 底下一個檔案都沒被建立)。

  setup 不管理 host 的 `~/.config/herdr/config.toml`；`herdr-config=intact` 在所有項目都表示它未被改動。3.7 改驗 distrobox.conf 的隔離區塊；3.8 驗 terminal none 的移除；3.9 改驗 PR #351 的 Ghostty 單區塊搬移。其餘項目保留寫入／移除兩側的使用者內容判準。#178 的五條 setup 路徑單元案例已由 PR #227 交付，新增驗收範圍留在 #231。

  `<repo>` 是 checkout 的絕對路徑；`<D>` 是 distrobox 絕對路徑。受管 command 使用產品的 shell quoting 與預設盒名，來源比對由 `verify_setup_spec.bats` 守住。setup verifier 先合併擷取受測命令的 stdout 與 stderr，再正規化並印出。轉錄這類輸出時，保留合併後的內容。

  - [ ] 3.1 dry-run 只印決策、不寫檔;受管 command 寫的是**已 quote 的 distrobox 絕對路徑**(#175)
    - 預期看到資訊
      輸出類型：固定判準（佔位符以本輪路徑替換後逐字比對；省略號只表示省略內容）。
      ```text
      ./script/box/setup.sh "$@"
      [INFO] auto-enter: yes (default)
      [INFO] terminal: ghostty (default)
      [INFO] terminal detected: ghostty (ghostty executable <G>)
      [INFO] box: dev (default)
      [INFO] ghostty config: <H>/.config/ghostty/config (config.ghostty absent; legacy fallback)
      [INFO] distrobox: <D> (absolute path written into the managed command)
      [INFO] dry-run: would write <H>/.config/worktool/config
      [INFO] dry-run: would write <H>/.config/distrobox/distrobox.conf (managed block: _worktool_n=; _worktool_v=; for _worktool_a in "$@"; do if [ -n "${_worktool_v}" ]; then [ "${_worktool_v}" = n ] && [ -n "${_worktool_a}" ] && _worktool_n="${_worktool_a}"; _worktool_v=; continue; fi; case "${_worktool_a}" in --|-e|--exec) break ;; -n|--name) _worktool_v=n ;; -a|--additional-flags) _worktool_v=a ;; -*) ;; *) _worktool_n="${_worktool_a}" ;; esac; done; [ "${_worktool_n:-${DBX_CONTAINER_NAME:-}}" != 'dev' ] || unset HERDR_ENV HERDR_SOCKET_PATH HERDR_SESSION HERDR_WORKSPACE_ID HERDR_TAB_ID HERDR_PANE_ID HERDR_BIN_PATH; unset _worktool_a _worktool_n _worktool_v)
      [INFO] dry-run: would write <H>/.config/ghostty/config (managed block: command = '<repo>/script/box/enter.sh' --distrobox '<D>' --box 'dev')
      rc=0
      files 2->2
      user-content after-dry-run: ghostty=intact herdr-config=intact
      rc=0
      ```
      (第一個 `rc=` 是 `just box setup` 自己的結束碼,最後一行是本項 `echo rc=$?`。files 是整個臨時 HOME 下由 `find -type f` 計得的一般檔案總數,不只 worktool 設定檔:那兩個是本項在跑 setup 前種下的 ghostty 設定與 `~/.config/herdr/config.toml`,dry-run 不得新增任何檔案,也不得改動它們 —— 檔案數看不出「dry-run 把既有檔案重寫了一遍」,`user-content` 那行看得出來。`terminal detected:` 那行說明 ghostty 是怎麼判出來的;`<G>` 是 `script/verify/setup.sh` 自己用 `command -v ghostty` 算出來、再從輸出換掉的,所以 ghostty 裝在哪都對得起來,PATH 上沒有 ghostty 的機器則在跑 setup 前就報 `[UNAVAILABLE]` 並回非 0。上面每一行**內容**都在判準內、且各只能出現一次 —— 結束碼與檔案數看不出「受管 command 退回裸名字」(#175 的回歸)或「某個決策不再印 log」,只有文字看得出來)
    - 驗收方式
      ```bash
      just test setup 3.1; echo rc=$?
      ```
  - [ ] 3.2 寫入後由 status 與檔案全文確認直接進盒及 distrobox.conf 的 herdr 隔離區塊；狀態檔由共用 config 介面保存，沒有多工器決策（PR #232、#228）
    - 寫入後還要出現 Ghostty reload 提示；完整文字以 `script/box/setup.sh` 的 `_ghostty_reload_hint` 為來源，由真實產品 control 與移除提示的負例守住。
    - 預期看到資訊：`command = '<repo>/script/box/enter.sh' --distrobox '<D>' --box 'dev'`；`ghostty: <H>/.config/ghostty/config (managed block: present)`、`distrobox.conf: <H>/.config/distrobox/distrobox.conf (managed block: present)`、`distrobox: <D> (recorded in a managed block: runnable)`。暫存 HOME 尚未 assemble，故印 `link: box HOME not recorded - user config not linked yet (run: just box assemble)` 與 `home: not recorded (run: just box assemble)`；`user-content after-write: ghostty=intact herdr-config=intact`；第二次 setup 後另印 `user-content after-rewrite: ghostty=intact herdr-config=intact`。
      輸出類型：固定判準；本輪路徑代入佔位符後比對，明列的保留與拒絕條件不可省略。
    - 驗收方式
      ```bash
      just test setup 3.2; echo rc=$?
      ```
      預期 `rc=0`。狀態檔全文逐行比對。首次寫入與改寫後，各以兩個子 shell 讀入寫出的 `distrobox.conf`，分別傳入 `dev` 與 `other`，並逐一驗證 `HERDR_ENV`、`HERDR_SOCKET_PATH`、`HERDR_SESSION`、`HERDR_WORKSPACE_ID`、`HERDR_TAB_ID`、`HERDR_PANE_ID` 與 `HERDR_BIN_PATH`。`herdr-isolation box=dev` 下七行皆為 `<變數名>=`（未設定）；`herdr-isolation box=other` 下七行皆為 `<變數名>=set:host:<變數名>`（保留原值）。`~/.config/herdr/config.toml` 僅作為不得被改動的使用者檔案。
      第二輪透過 `lib/config.sh` 種下 `home=<H>/dev-box`、`home.source=default` 與 `link=.acceptance-user`，並建立 symlink，再跑 setup；原有 home／link 行不變，status 印 `home: <H>/dev-box (default)` 與 `link: <H>/dev-box/.acceptance-user -> <H>/.acceptance-user (linked)`（PR #228）。盒子預設獨立 HOME 是 `~/dev-box`，建立後固定；使用者設定以連結帶入，不靠共用 host HOME。
  - [ ] 3.3 `--auto-enter no` 移除 Ghostty 受管 command，保留 distrobox.conf 的 `HERDR_*` 隔離區塊（PR #232）
    - 預期看到資訊：`blocks-before=1`、`blocks=0`、`ghostty: <H>/.config/ghostty/config (managed block: absent)`、`distrobox.conf: <H>/.config/distrobox/distrobox.conf (managed block: present)`。`user-content after-write` 與 `after-removal` 都是 `ghostty=intact herdr-config=intact`；沒有 herdr 決策或 herdr 設定移除訊息。
      輸出類型：固定判準；本輪路徑代入佔位符後比對，明列的保留與拒絕條件不可省略。
    - 驗收方式
      ```bash
      just test setup 3.3; echo rc=$?
      ```
      預期 `rc=0`；先量區塊確實存在，再判斷移除，並比對使用者內容。
  - [ ] 3.4 錯誤輸入 exit 2、不建檔；壞掉的 terminal 設定不論 default／user 來源都 exit 1；受管標記損壞或多個區塊時 dry-run 與實際 setup 都拒絕、HOME 目錄項目與內容通過遞迴比對，status 報 MALFORMED（PR #232、#351）
    - 預期看到資訊：unknown option `--bogus`、`rc=2`、`files=0`；兩次 `invalid value 'sideways' for terminal (expected ghostty|none)` 與 `rc=1`。逐檔印 `malformed-refused=distrobox/distrobox.conf unchanged=yes`、`malformed-refused=ghostty/config unchanged=yes`、`malformed-refused=ghostty/config.ghostty unchanged=yes`；各檔 status 是 `managed block: MALFORMED - BEGIN at line 1 has no END; fix or remove the markers, then re-run: just box setup`。
      輸出類型：固定判準；本輪路徑代入佔位符後比對，明列的保留與拒絕條件不可省略。
    - 驗收方式
      ```bash
      just test setup 3.4; echo rc=$?
      ```
      預期 `rc=0`。拒絕後以 `diff -r` 比對臨時 HOME 與快照，證據涵蓋目錄項目與檔案內容。mode、inode 與 mtime 不在這項檢查範圍內。
      同檔兩個區塊（distrobox.conf、Ghostty legacy）與 Ghostty 兩檔各一個區塊都必須拒絕，不再折疊成一個；印 `multiple-refused=<檔案> unchanged=yes`。同檔重複區塊 status 報 MALFORMED；跨檔各一個區塊由 setup 的總數驗證拒絕。
  - [ ] 3.5 PATH 上沒有 distrobox 時 setup 直接拒絕、什麼都不寫;`--distrobox <絕對路徑>` 可以指定要寫進受管 command 的執行檔(#175:桌面啟動的終端找不到 `~/.local/bin`,所以受管 command 絕不能是裸名字)
    - 預期看到資訊
      輸出類型：工具版本會影響的輸出（just 診斷行）；其餘為固定判準（替換佔位符後逐字比對）。
      ```text
      ./script/box/setup.sh "$@"
      [INFO] auto-enter: yes (default)
      [INFO] terminal: ghostty (default)
      [INFO] terminal detected: ghostty (ghostty executable <H>/bin/ghostty)
      [INFO] box: dev (default)
      [INFO] ghostty config: <H>/.config/ghostty/config (config.ghostty absent; legacy fallback)
      [ERROR] distrobox: not found on PATH - the managed command must name an absolute path a terminal launched from the desktop can run (install distrobox, or pass --distrobox <path>); nothing was written
      error: Recipe `setup` failed on line 45 with exit code 1
      rc=1
      files 2->2
      user-content after-refusal: ghostty=intact herdr-config=intact
      rc=0
      command = '<repo>/script/box/enter.sh' --distrobox '<D>' --box 'dev'
      user-content after-write: ghostty=intact herdr-config=intact
      rc=0
      ```
      (just 診斷屬於**工具版本會影響的輸出**：``error: Recipe `setup` failed on line 45 with exit code 1`` 是示例，大小寫、行號會隨 just 版本與 recipe 位置變動；只比對 recipe 名稱 `setup` 與 `exit code 1`。其餘正規化產品行是固定判準，逐字比對。
      前半是「PATH 上沒有 distrobox」那一輪:`rc=1`、`files 2->2`(什麼都沒寫);後半是 `--distrobox <絕對路徑>` 那一輪:`rc=0` 與它寫出的受管 command。最後一行是本項 `echo rc=$?`。
      `files` 的那兩個數字是本項在跑 setup 前種下的 ghostty 設定與 `~/.config/herdr/config.toml`:被拒絕的那一輪不得新增檔案,也不得改動既有的 —— 檔案數看不出「拒絕之前先把設定重寫了一遍」,`user-content after-refusal` 看得出來(round 17)。
      `--distrobox` 那一輪是本項真正寫出受管區塊的地方,所以後面跟著 `user-content after-write`:受管 command 那行寫得再對,也分不出區塊是**放進**使用者的設定裡,還是**取代**了整份設定 —— 把 `enter_block_compose` 退化成「印出區塊、忘掉原檔」後,上面的 `command = ...` 一字不差,而使用者的 `font-size` 已經沒了)
    - 驗收方式
      ```bash
      just test setup 3.5; echo rc=$?
      ```
  - [ ] 3.6 `status` 的 `distrobox:` 那行:除了 3.2 的 runnable,其餘四種狀態(#177)各印一次,證明「受管 command 還跑不跑得起來」在壞掉的情況下也講得出來
    - 預期看到資訊(四案各兩行,依序:受管絕對路徑被移走、舊版留下的裸名稱、沒有受管紀錄但 PATH 上有、兩者都沒有;每案的第二行是那次 `status` 自己的結束碼與它寫到 stderr 的行數。兩行 `user-content` 夾住本項用來佈置狀態的那一次寫入與那一次移除)
      輸出類型：固定判準（佔位符以本輪路徑替換後逐字比對；省略號只表示省略內容）。
      ```text
      user-content after-write: ghostty=intact herdr-config=intact
      distrobox: <H>/bin/distrobox (recorded in a managed block: NOT RUNNABLE - moved or removed; re-run: just box setup)
      rc=0 stderr=0
      distrobox: distrobox (recorded in a managed block: a bare name, not an absolute path - a terminal launched from the desktop may not find it; re-run: just box setup)
      rc=0 stderr=0
      user-content after-removal: ghostty=intact herdr-config=intact
      distrobox: <D> (on PATH; no managed block records one)
      rc=0 stderr=0
      distrobox: not found on PATH (install distrobox, then re-run: just box setup)
      rc=0 stderr=0
      distinct-states=4/4
      rc=0
      ```
      (這行共五種狀態,runnable 由 3.2 驗,其餘四種在這裡。**上面那四行 `distrobox:` 是逐字判準,而且各綁定它所屬的那一個狀態**:本項問的不是「有沒有一行以 `distrobox:` 開頭」,而是「這個狀態有沒有印出本文件為它公佈的那一行」。這是必要的 —— 把 `status.sh` 的三分支改成單分支、一律回 `runnable`,四案仍然各有一行 `distrobox:`、各自 `rc=0 stderr=0`,舊版判準全綠(round 16)。`distinct-states=4/4` 是同一件事的另一半:四案確實給了四個**不同**的答案。**沒有被端到端涵蓋的是裸名稱那一種**:#175 之後的 `setup` 一律拒絕裸名字,本版沒有任何路徑會寫出它,所以這裡只能手寫一個舊格式的受管區塊 —— 驗的是 `status` 讀到舊設定時講不講得清楚,不是本版產得出這種設定。最後一案的受限 PATH 放的是 `status` 這條路徑**真正會用到的**六個工具(`just` / `sh` / `bash` / `dirname` / `awk` / `grep`)、獨缺 distrobox,所以不管你的 distrobox 裝在 `/usr/bin` 還是 `~/.local/bin`,那一輪都一定找不到 —— 而且找不到的是 distrobox,不是 `status` 自己要用的工具。`rc=` / `stderr=` 是這件事的守門:`stderr=0` 表示那次 `status` 除了 just 的回聲之外一個字都沒往 stderr 寫,少放工具的話那些 `command not found` 會被算進去(實測把 `awk` / `grep` 拿掉是 `stderr=18`),案子直接紅,不會被後面的 `grep` 濾掉當成過關;`script/verify/setup.sh` 在這裡不架任何管線,輸出先落到檔案再讀,所以 `rc=` 一定是那次 `status` 自己的結束碼(round 11)。stderr 收在臨時 HOME 底下,跟著 HOME 一起被清掉。
      本項不是只讀 `status`:它用一次真的 `setup --distrobox` 寫出受管區塊、再用一次真的 `setup --auto-enter no` 把它移除,才佈置得出第一案與第三案,所以那兩步的兩側各查一次使用者內容(round 17)。少了這兩行,把 `enter_block_compose` 退化成覆寫整份檔案、或把 `enter_block_strip` 退化成清空整份檔案,上面四個 `distrobox:` 文字、四個 `rc=0 stderr=0` 與 `distinct-states=4/4` 全數照舊 —— 第三案的「沒有受管紀錄」對一份被清空的設定同樣成立 —— 而使用者的 ghostty 設定已經被刪掉了。最後一行是本項 `echo rc=$?`)
    - 驗收方式
      ```bash
      just test setup 3.6; echo rc=$?
      ```
  - [ ] 3.7 distrobox.conf 受管區塊清掉進入 dev 時繼承的 host herdr 變數，保留其他盒子的環境與使用者內容（PR #232、#1131）
    - 預期有 `distrobox-blocks=1` 與 `user-content after-write: ghostty=intact herdr-config=intact`，並保留 `distrobox.conf` 區塊外的使用者設定。子 shell 讀入寫出的 `distrobox.conf`，依 3.2 的判準驗證 `dev` 的七個 `HERDR_*` 均未設定，`other` 的七個均保留原值。
      輸出類型：固定判準；本輪路徑代入佔位符後比對，明列的保留與拒絕條件不可省略。
    - 驗收方式
      ```bash
      just test setup 3.7; echo rc=$?
      ```
      預期 `rc=0`；受管 distrobox.conf 在 shell 中以 dev 與 other 參數執行，前者清掉 host herdr 變數、後者保留。設定檔原有內容不變；host 的 `~/.config/herdr/config.toml` 完全不改動。
  - [ ] 3.8 `--terminal none` 移除 Ghostty profile，保存 none 決策及 distrobox.conf 的 herdr 隔離區塊（PR #232）
    - 預期看到資訊：`ghostty-blocks-before=1`、`ghostty-blocks=0`、`terminal: none (user)`、`ghostty: <H>/.config/ghostty/config (managed block: absent)`、`distrobox.conf: <H>/.config/distrobox/distrobox.conf (managed block: present)`。寫入與移除後的 `user-content` 都是 `ghostty=intact herdr-config=intact`；沒有 distrobox 執行檔解析或 terminal 偵測決策。
      輸出類型：固定判準；本輪路徑代入佔位符後比對，明列的保留與拒絕條件不可省略。
    - 驗收方式
      ```bash
      just test setup 3.8; echo rc=$?
      ```
      預期 `rc=0`。先量既有區塊，再確認移除及使用者全文不變；不寫終端 command 仍保留 distrobox.conf。
  - [ ] 3.9 `config.ghostty` 存在時成為目標；legacy config 的單一區塊搬過去，兩個檔案的使用者內容保留（PR #351）
    - 預期看到資訊：`[INFO] ghostty config: <H>/.config/ghostty/config.ghostty (config.ghostty exists)`、`[INFO] moved: <H>/.config/ghostty/config -> <H>/.config/ghostty/config.ghostty (managed block)`、`legacy-blocks=0 target-blocks=1`。status 分別報新檔 `present`、舊檔 `absent`；目標 command 是 `command = '<repo>/script/box/enter.sh' --distrobox '<D>' --box 'dev'`。
      輸出類型：固定判準；本輪路徑代入佔位符後比對，明列的保留與拒絕條件不可省略。
    - 驗收方式
      ```bash
      just test setup 3.9; echo rc=$?
      ```
      預期 `rc=0`。先確認 legacy 確實有一個區塊，並在 staging 後印 `user-content after-write: ghostty=intact herdr-config=intact`；再建立新檔、搬移並比較兩份檔案的使用者內容。3.1–3.8 沒有新檔時仍使用 legacy fallback；兩檔驗證與損壞／多區塊拒絕由 3.4 檢查。
      host Ghostty 低於 1.3.0 且選用新檔時，必須有 `[WARN] ghostty <版本> does not read <H>/.config/ghostty/config.ghostty (requires 1.3.0 or newer)`；host 沒有執行檔就不查版本（PR #351）。
  - [ ] 3.10 原子寫入失敗不破壞原檔；status 報 absent，重跑補完
    - 驗收方式：`just test setup 3.10`。只讓 Ghostty profile 的最後 rename 失敗，worktool 狀態檔與 distrobox.conf 仍照實寫入。錯誤必須恰好一次、setup exit 1；原檔逐 byte 相同，沒有 `config.XXXXXX` 殘留。status exit 0 且報 absent，移除故障後 setup exit 0、區塊 present、使用者內容保留。
    - 下列判準取自 Docker 內實際執行輸出；路徑以 `<H>`／`<D>`／`<repo>` 正規化。進度與 just 的 recipe echo 不列入判準；本項最後 exit 0。
      輸出類型：工具版本會影響的輸出（just 診斷行）；其餘為固定判準（替換佔位符後逐字比對）。just 診斷只比對 recipe 名稱 `setup` 與 `exit code 1`，大小寫與行號不列入逐字判準，與 3.5 相同。
      ```text
      [INFO] auto-enter: yes (default)
      [INFO] terminal: ghostty (user)
      [INFO] box: dev (default)
      [INFO] ghostty config: <H>/.config/ghostty/config (config.ghostty absent; legacy fallback)
      [INFO] distrobox: <D> (absolute path written into the managed command)
      [INFO] wrote: <H>/.config/worktool/config
      [INFO] wrote: <H>/.config/distrobox/distrobox.conf (managed block: _worktool_n=; _worktool_v=; for _worktool_a in "$@"; do if [ -n "${_worktool_v}" ]; then [ "${_worktool_v}" = n ] && [ -n "${_worktool_a}" ] && _worktool_n="${_worktool_a}"; _worktool_v=; continue; fi; case "${_worktool_a}" in --|-e|--exec) break ;; -n|--name) _worktool_v=n ;; -a|--additional-flags) _worktool_v=a ;; -*) ;; *) _worktool_n="${_worktool_a}" ;; esac; done; [ "${_worktool_n:-${DBX_CONTAINER_NAME:-}}" != 'dev' ] || unset HERDR_ENV HERDR_SOCKET_PATH HERDR_SESSION HERDR_WORKSPACE_ID HERDR_TAB_ID HERDR_PANE_ID HERDR_BIN_PATH; unset _worktool_a _worktool_n _worktool_v)
      [ERROR] failed to write <H>/.config/ghostty/config
      error: Recipe `setup` failed on line 45 with exit code 1
      setup-rc=1
      user-content after-failure: ghostty=intact herdr-config=intact
      original=intact temp-files=0
      config: <H>/.config/worktool/config
      auto-enter: yes (default)
      terminal: ghostty (user)
      box: dev (default)
      ghostty: <H>/.config/ghostty/config (managed block: absent)
      distrobox.conf: <H>/.config/distrobox/distrobox.conf (managed block: present)
      distrobox: <D> (on PATH; no managed block records one)
      link: box HOME not recorded - user config not linked yet (run: just box assemble)
      home: not recorded (run: just box assemble)
      status-rc=0
      [INFO] auto-enter: yes (default)
      [INFO] terminal: ghostty (user)
      [INFO] box: dev (default)
      [INFO] ghostty config: <H>/.config/ghostty/config (config.ghostty absent; legacy fallback)
      [INFO] distrobox: <D> (absolute path written into the managed command)
      [INFO] wrote: <H>/.config/worktool/config
      [INFO] unchanged: <H>/.config/distrobox/distrobox.conf (managed block already up to date)
      [INFO] wrote: <H>/.config/ghostty/config (managed block: command = '<repo>/script/box/enter.sh' --distrobox '<D>' --box 'dev')
      [INFO] Ghostty config changed: a running Ghostty must reload its config (Linux default: Ctrl+Shift+,). Reload is asynchronous; wait until the config takes effect before opening a new window, or start a new Ghostty process first. Keep your existing windows open.
      setup-rc=0
      user-content after-recovery: ghostty=intact herdr-config=intact
      config: <H>/.config/worktool/config
      auto-enter: yes (default)
      terminal: ghostty (user)
      box: dev (default)
      ghostty: <H>/.config/ghostty/config (managed block: present)
      distrobox.conf: <H>/.config/distrobox/distrobox.conf (managed block: present)
      wrapper: <repo>/script/box/enter.sh (recorded in a managed block: runnable)
      distrobox: <D> (recorded in a managed block: runnable)
      link: box HOME not recorded - user config not linked yet (run: just box assemble)
      home: not recorded (run: just box assemble)
      status-rc=0
      ```
  - [ ] 3.11 既有受管檔案的 0644／0600 模式不變
    - 驗收方式：`just test setup 3.11`。各以 legacy `config` 與 `config.ghostty` 當目標，種下使用者內容及 0644／0600，真的寫入 dev、改寫成 second、再以 `--auto-enter no` 移除 Ghostty 區塊；每步以 `stat -c %a` 比較 Ghostty、distrobox.conf 與 worktool 狀態檔。後兩檔在移除操作中仍保留；host herdr 設定不受管理，每次寫入、改寫與移除後都檢查 `~/.config/herdr/config.toml` 的使用者內容。
    - 下列為 Docker 實跑輸出的判準行（依原順序）；各步 setup／status exit 0，區塊以外的使用者內容保持完整。
      輸出類型：固定判準；路徑代入本輪值，明列的模式、保留與 unchanged 條件固定。
      ```text
      setup-rc=0
      mode 644 config after-write: ghostty=644 distrobox=644 state=644
      setup-rc=0
      mode 644 config after-rewrite: ghostty=644 distrobox=644 state=644
      setup-rc=0
      mode 644 config after-removal: ghostty=644 distrobox=644 state=644
      ghostty: <H>/.config/ghostty/config (managed block: absent)
      status-rc=0
      setup-rc=0
      mode 644 config.ghostty after-write: ghostty=644 distrobox=644 state=644
      setup-rc=0
      mode 644 config.ghostty after-rewrite: ghostty=644 distrobox=644 state=644
      setup-rc=0
      mode 644 config.ghostty after-removal: ghostty=644 distrobox=644 state=644
      ghostty: <H>/.config/ghostty/config.ghostty (managed block: absent)
      status-rc=0
      setup-rc=0
      mode 600 config after-write: ghostty=600 distrobox=600 state=600
      setup-rc=0
      mode 600 config after-rewrite: ghostty=600 distrobox=600 state=600
      setup-rc=0
      mode 600 config after-removal: ghostty=600 distrobox=600 state=600
      ghostty: <H>/.config/ghostty/config (managed block: absent)
      status-rc=0
      setup-rc=0
      mode 600 config.ghostty after-write: ghostty=600 distrobox=600 state=600
      setup-rc=0
      mode 600 config.ghostty after-rewrite: ghostty=600 distrobox=600 state=600
      setup-rc=0
      mode 600 config.ghostty after-removal: ghostty=600 distrobox=600 state=600
      ghostty: <H>/.config/ghostty/config.ghostty (managed block: absent)
      status-rc=0
      ```
  - [ ] 3.12 已有區塊的 dry-run 移除不寫檔
    - 驗收方式：`just test setup 3.12`。先真的寫入一個 Ghostty 區塊，再跑 `--dry-run --auto-enter no`；不是以空檔案的無事可做當作通過。Ghostty、distrobox.conf、worktool 狀態檔均與第一次寫入後逐 byte 相同；status 仍讀到原本的 yes 決策與 present 區塊。host herdr 設定的使用者內容也不變。
    - 下列判準取自 Docker 實跑的 dry-run 與其後 status；setup／status／本項皆 exit 0。
      輸出類型：固定判準；路徑代入本輪值，明列的模式、保留與 unchanged 條件固定。
      ```text
      [INFO] auto-enter: no (user)
      [INFO] terminal: ghostty (user)
      [INFO] box: dev (default)
      [INFO] ghostty config: <H>/.config/ghostty/config (config.ghostty absent; legacy fallback)
      [INFO] dry-run: would write <H>/.config/worktool/config
      [INFO] unchanged: <H>/.config/distrobox/distrobox.conf (managed block already up to date)
      [INFO] dry-run: would remove managed block from <H>/.config/ghostty/config
      setup-rc=0
      ghostty-blocks-before=1 ghostty-blocks-after=1
      dry-run-files=identical
      user-content after-dry-run: ghostty=intact herdr-config=intact
      config: <H>/.config/worktool/config
      auto-enter: yes (default)
      terminal: ghostty (user)
      box: dev (default)
      ghostty: <H>/.config/ghostty/config (managed block: present)
      distrobox.conf: <H>/.config/distrobox/distrobox.conf (managed block: present)
      wrapper: <repo>/script/box/enter.sh (recorded in a managed block: runnable)
      distrobox: <D> (recorded in a managed block: runnable)
      link: box HOME not recorded - user config not linked yet (run: just box assemble)
      home: not recorded (run: just box assemble)
      status-rc=0
      ```
  - [ ] 3.13 同決策連跑兩次，受管區塊 unchanged
    - 驗收方式：`just test setup 3.13`。兩次真的呼叫同一組 setup 決策，第二次兩個受管區塊都逐行回報 unchanged、各只有一塊，沒有 Ghostty／distrobox.conf 的 wrote 行。比對三份檔案的 bytes 與兩個區塊檔的 inode，證明 unchanged 沒有重新 rename；worktool 狀態檔仍可照正常流程回報 wrote，但內容相同。
    - 下列判準取自 Docker 實跑的第二次 setup 與 status；setup／status／本項皆 exit 0。
      輸出類型：固定判準；路徑代入本輪值，明列的模式、保留與 unchanged 條件固定。
      ```text
      [INFO] unchanged: <H>/.config/distrobox/distrobox.conf (managed block already up to date)
      [INFO] unchanged: <H>/.config/ghostty/config (managed block already up to date)
      setup-rc=0
      unchanged-inodes=identical
      unchanged-files=identical ghostty-blocks=1 distrobox-blocks=1
      user-content after-unchanged: ghostty=intact herdr-config=intact
      config: <H>/.config/worktool/config
      auto-enter: yes (default)
      terminal: ghostty (user)
      box: dev (default)
      ghostty: <H>/.config/ghostty/config (managed block: present)
      distrobox.conf: <H>/.config/distrobox/distrobox.conf (managed block: present)
      wrapper: <repo>/script/box/enter.sh (recorded in a managed block: runnable)
      distrobox: <D> (recorded in a managed block: runnable)
      link: box HOME not recorded - user config not linked yet (run: just box assemble)
      home: not recorded (run: just box assemble)
      status-rc=0
      ```
### M3 實機驗收

- [ ] 4. README 圖（draw.io，可編輯）
  - [ ] 4.1 文字檢查：`doc/diagram/` 恰有三張 `.drawio.svg`，皆無 `<foreignObject` 字樣且有 `content="&lt;mxfile` 前綴；README 有四行符合圖檔路徑樣式；流程圖包含「host 只需 docker + just」。
    - 預期看到資訊（固定判準）：
      輸出類型：固定判準；列出的數量、結構及結束碼依本項判準比對。
      ```text
      svg=3
      foreignobject=0/3
      mxfile=3/3
      readme=4
      flow-wording=1
      rc=0
      ```
    - 驗收方式：
      ```bash
      just test diagram 4.1; echo rc=$?
      ```
      分母是實際掃描的檔案數。輸入不存在、不可讀或為空，或工具無法可靠讀取時須失敗；不完整輸出不可視為通過。此項只比對文字，內嵌 XML 是否可開啟及 README 連結是否指向正確檔案由 4.2 驗收。
  - [ ] 4.2 維護者在本輪審查的完整 commit SHA 下開啟 [README 的架構與流程](../README.md#架構與流程)。若目前頁面未固定版本，先將下列網址的 `<SHA>` 換成該 SHA 再開啟。
    - `https://github.com/ycpss91255/worktool/blob/<SHA>/README.md#架構與流程`
    - 目視三張圖，確認文字可見且沒有「Text is not SVG」。
    - 逐一核對 README 的圖檔與編輯連結，確認連結可用且各自指向對應的 `doc/diagram/*.drawio.svg`。若編輯連結的圖檔網址使用分支名稱，開啟審查版本時將該名稱換成同一個 SHA。
    - 從同一 SHA 取得三張 SVG，用 draw.io 逐一開啟三張圖的內嵌圖源，確認均可編輯，並核對流程圖顯示的階段和連線與圖源一致。任何圖源無法開啟或連結指錯檔案，本項不通過。

- [ ] 5. 實機（需要 host 有 distrobox + ghostty；會以 `--home` 在本輪 scratch／backup 目錄內建 dev 盒的獨立 HOME 與 user config symlink，並改動真實設定）。5.1 以 scratch 內的 `XDG_CONFIG_HOME` 隔離 assemble 狀態寫入，並連結真實 config 目錄中除 `worktool/` 以外的所有頂層項目（含隱藏項目），讓 assemble、bench 與清理沿用相同的容器工具儲存位置、連線設定、container manager、使用者設定與 herdr 隔離區塊；成功、失敗及中斷都不改動真實狀態檔（原本不存在時仍不存在）。5.1／5.2 先拒絕既有同名盒，清理只刪自己建立的盒。5.2 在建盒前備份 setup 可能寫入的五個檔：Ghostty legacy config、config.ghostty、worktool 狀態檔、distrobox.conf、初始化 log（init-log）（PR #232、#351）；任何檔備份不了就拒絕。symlink 及其目標一起備份，還原前確認受管檔的使用者內容仍在。清理失敗回非零；host 沒有 Ghostty 時 5.2 保持未勾。
  - 5.1 與 5.4 使用 host 的預設設定根 `$HOME/.config`（`XDG_CONFIG_HOME` 未設定、為空或指向預設位置）。其他 host 設定根會在 5.1 呼叫 assemble 時被拒絕；5.4 的內層 5.1 適用同一限制。
  - 首次進入本輪新建的 dev 盒時，盒內初始化需要連線下載 herdr 的 GitHub Release 安裝資產。執行 5.1、5.2.2（含完整 5.2）或 5.4 前，先確認盒內可連線至下載來源。
  - 5.2 套用（含 5.2.2）在任何套用副作用前先檢查 live 設定仍與備份一致，並驗證完整備份可還原；備份損壞或缺少可驗證的路徑 metadata 時拒絕套用並保留備份。檢查期間及其後不支援並發修改備份。
  - 快取隔離（#511）：5.1 的 assemble、首次初始化與 bench 都將 `XDG_CACHE_HOME` 指向本輪 scratch 的 `cache/`；5.2 由 realbox 執行的 assemble 指向本輪備份目錄的 `cache/`；5.3 decoy 的 create 指向本輪 scratch 的 `cache/`。5.2 的 setup、status 與還原時的 setup 不呼叫產品 enter.sh，不寫初始化 log。這些隔離呼叫及其子行程寫入的初始化 log 都落在本輪目錄，成功清理時隨 scratch／備份一起移除；清理失敗則沿用保留目錄供檢查與重試的規則。realbox 自己的這些呼叫不改動真實 `${XDG_CACHE_HOME:-~/.cache}/worktool`（預設 `~/.cache/worktool`）：原本不存在時仍不存在，既有內容與 mtime 不變，也不以備份後覆寫再還原代替隔離。
  - 盒名由交付的 `box/dev.ini` manifest 決定（目前為 `[dev]`），不支援自訂 manifest。省略 `--box` 時沿用該盒名；`--box <name>` 只能指定相同名稱。若不一致（例如 `--box work`），在任何副作用前以 exit 2 拒絕，stderr 的 `realbox.sh: ...` 訊息會說明 manifest 決定盒名；不呼叫 assemble、distrobox 或 gh。5.3 的 decoy 仍使用 manifest 的盒名。
  - [ ] 5.1 進盒延遲 ≤ 300 ms(以 fish 為準);在測試機上由 `script/verify/realbox.sh` 把三行數字連同被驗 checkout 的完整 head SHA 寫成一個紀錄檔並印出路徑(測試機不需要 gh、不登入 GitHub,#1102);紀錄檔複製回開發機後,以 `just test publish <紀錄檔>` 發到 #22、依留言 id 讀回,比對（忽略結尾換行）本輪識別碼、head SHA 與三行數字;中斷(Ctrl-C)與正常結束都會清掉自己建立的盒子,清不掉就失敗。中斷仍為失敗：SIGINT 回 130、SIGTERM 回 143、SIGHUP 回 129，不以清理成功當作驗收通過。assemble、首次初始化或 bench 中斷時，腳本先停止本輪子行程群組，再自行清理並印出 `cleanup-rc=<n>`、`box-state` 與 `host-state` 清理報告；清理失敗優先，以 exit 1 結束。
    - assemble 完成後先以 `just box enter --box dev -- true` 完成首次啟動與初始化（沿用本輪 data／cache／config 隔離，stdin 關閉以避免失敗等待互動確認），再呼叫 bench，讓既有 quiet-wait 等待主機安靜後才量測。stderr 依序印 `phase=first-start`、產品首次初始化進度、`phase=bench` 與 bench 診斷；初始化失敗回 1、清理且不執行 bench、不發留言。ADR 0003 的 2.00 門檻、連續 5 秒、warmup 檢查、300 ms 與 exit 3 語意不變。
    - 預期看到資訊（實機正常路徑的 stdout 如下；assemble 的輸出略；數字是實測值，host baseline 的項目數依環境而異，`record` 路徑與 `run` 每次不同，`head` 是本輪 checkout 的完整 40 字元 SHA；最後一行是 `echo rc=$?`）。清理狀態行出現在第一個 `rc=0` 之後、`cleanup-rc=0` 之前，依序回報盒 HOME 與其 `.config/herdr` 目錄清理前後與 host 狀態清理前、保留未知項目數、清理後。
      輸出類型：動態示例；路徑、識別碼與實測數值依本輪，明列的順序、狀態與結束碼為固定判準。
      ````text
      preexisting-dev=0
      host-state baseline: present=0
      enter: min=136.1 median=171.1 max=197.0 ms
      shell: min=143.8 median=176.9 max=215.5 ms
      inbox: min=14.9 median=17.5 max=25.4 ms
      rc=0
      box-state before-cleanup: home=1 herdr=1
      box-state after-cleanup: home=0 herdr=0
      host-state before-cleanup: new=0
      host-state kept-unknown=0
      host-state after-cleanup: new=0
      cleanup-rc=0
      record=<path> run=<run> head=<sha>
      rc=0
      ````
      量測通過且清理成功後才寫紀錄，暫存 payload 也清除後才印 `record=` 行。若寫檔前清理失敗，或 bench 失敗或未判定，兩者皆無。
      stderr 的固定階段與摘要行如下；首次初始化進度、bench 的 setup 決策／設定寫入與 PSI／量測進度、just recipe echo 屬額外診斷，不是 stdout。兩個串流交錯顯示時，不保證相對順序。stub 不建立盒 HOME／herdr，因此其 `box-state before-cleanup` 為 `home=0 herdr=0`；實機正常建盒後為 `home=1 herdr=1`。
      輸出類型：工具版本會影響的輸出；實測值與路徑依本輪，明列的 phase、失敗與清理條件固定。
      ````text stderr
      phase=first-start
      phase=bench
      [INFO] shell median 176.9 ms within --max-ms 300
      ````
      (三行數字本身也在判準內,不只是形狀:每個指標都要 `min <= median <= max`,而且 `shell` 的 median 要小於或等於這一輪真的傳給 `bench` 的 `--max-ms`(300;剛好等於門檻算通過,與 `bench` 及 #181 一致)。只比形狀的話,`min=500 median=400 max=1` 是三個合法的數字、卻不是任何東西的量測,而且 median 還超過它自己的門檻,照樣會過。
      紀錄檔的內容與發佈判準見下面「紀錄檔與發佈」一條(#1102)。`cleanup-rc` 在盒子、獨立 HOME、host 狀態與 scratch 清理結果都確定後只印一次；任何一步失敗都印 `cleanup-rc=1` 並讓本項 exit 非 0。盒子仍在時需手動移除；HOME 或 host 狀態清理失敗時保留 scratch 與未知資料供檢查，scratch 刪除失敗時也回報 1，不能將盒子已移除讀成整體清理成功。所有權須以 assemble 前確認盒子不存在、執行後合法列表確認盒子存在為證據，才把該盒的 container ID 寫入 `created-box`。清理前必須以合法列表比對本輪記錄的 ID；ID 不同或取不到時拒絕刪盒、回非零並保留證據。ID 相符的盒子照常清理；空表仍代表盒子不存在。`assemble-started` 只記錄已確認不存在後的 assemble 嘗試，不授予所有權；正常成功另記 `assemble-success`，仍須再次查到盒子。中斷後 assemble 回非零時，先停止本輪子行程群組，再於本次 realbox 執行內以合法列表確認盒子存在並記下 ID（assemble 子 shell 被中斷時，由已停止子行程的父行程在還原與互動前完成最後一次確認，隨即取消補記權限），才取得清理所有權；因此 Ctrl-C 跑到一半仍可清掉本輪已確認 ID 的盒。若本次執行結束時仍未記下 ID，後續獨立執行 5.2.3 不得只憑名稱補取得所有權。失敗且確認盒子不存在時不取得所有權、不呼叫刪盒，並清除嘗試紀錄，避免日後還原誤認使用者新建的同名盒；列表失敗或無法解析時拒絕刪盒、回非零並保留證據；assemble 失敗且確認列表無法解析（列表狀態 2）時，必須保留 `assemble-started`、印 `cleanup-rc=1`，且不呼叫 `distrobox rm`。取得所有權後清理只看最後盒子是否確定不存在，`distrobox rm` 沒東西可刪不算失敗。)
    - head SHA（#1096）：5.1 在工具檢查之後、建立 scratch 與盒子之前，以 `git rev-parse --verify HEAD` 取得 realbox 所在 checkout 的完整 40 字元 SHA（`lib/head_sha.sh`）。留言第一行格式為 `[<標記> ]M3 5.1 real-machine bench (<uname -sm>, run m3-51-<UTC 時間戳>-<pid>, head <40 字元 SHA>)`，例如 `M3 5.1 real-machine bench (Linux x86_64, run m3-51-20261201T080000Z-4242, head 0123456789abcdef0123456789abcdef01234567)`。PATH 上沒有 `git` 時印 `[UNAVAILABLE] realbox.sh: git not found on PATH` 並回 3；不是 git 目錄、`git rev-parse` 失敗或輸出不是完整 SHA 時印 `[FAIL] cannot resolve the head commit ...` 並回 1，不退回空字串、不寫紀錄檔。工作樹有未提交變更（tracked 變更或未被 ignore 的未追蹤檔）時一律拒絕，印 `[FAIL] the checkout ... does not match head <sha>; commit or stash, then re-run` 並回 1；`git status` 失敗也同樣拒絕，不當成乾淨。拒絕時不建立 scratch、不建盒、不寫紀錄檔。
    - 紀錄檔與發佈（#1102）：測試機是用完即丟的 VM／測試主機，不得安裝 `gh`、不得登入 GitHub，所以 5.1、5.3、5.4 在測試機上不呼叫 `gh`、不讀寫 GitHub，也不需要 `jq`；實機資料先複製回開發機，由開發機發佈。5.1 在量測通過且清理成功後寫紀錄。5.3 在確認既有盒觸發拒絕、受保護狀態未被改動且清理成功後，寫出拒絕證據。兩者各寫一個機器產生、自包含的紀錄檔 `<目錄>/<run id>.record`，並在完成暫存 payload 清理後於 stdout 印 `record=<路徑> run=<run id> head=<SHA>`。目錄預設 `${XDG_STATE_HOME:-~/.local/state}/worktool/realbox-records`，可用 `--record-dir <目錄>` 改；已存在同 run id 的檔案不覆寫；5.1 量測或 5.3 拒絕判準未通過、未判定（exit 3）或寫檔前的清理失敗時，不寫紀錄檔。寫檔後若移除暫存 payload 失敗，可能已有完整的本機紀錄，但命令回 1 且不印 `record=` 行。發佈 5.1／5.3 前須對照同一輪終端輸出，確認 exit 0 且 `record=` 行的路徑、run id 與 SHA 對應該檔。5.4 的[矩陣紀錄](#interrupt-matrix-record)依該節的規則寫出。紀錄的 `text` 區塊保留各格結果，並列整體 `interrupt-matrix:` 判決行與實際結束碼 `exit-code=<數字>`。`--comment-tag` 只寫進紀錄第一行；`--repo`／`--issue` 在 realbox 為相容而接受、不使用，改給 `just test publish`。
      紀錄檔格式（`lib/realbox_record.sh`）：第一行 `[<標記> ]<標題> (<uname -sm>, run <run id>, head <40 字元 SHA>)`，標題 5.1 為 `M3 5.1 real-machine bench`、5.3 為 `M3 5.3 negative refusal`、5.4 為 `M3 5.4 interrupt matrix`；空行；` ```text ` 區塊放原始證據行（5.1 的三行、5.3 本項印出的 `51-rc`／`52-rc`／`still-there`／`decoy-cleanup-rc` 等行、5.4 每格印在 stdout 的原始行）；最後是 HTML 註解 footer，欄位為 `item`、`run`、`head`、每個工具一行 `tool: <名稱> <--version 第一行>`（distrobox、just、git）與 `sha256`。`sha256` 是第二行起到 `sha256:` 行之前所有位元組的 sha256。第一行只檢查標頭格式與 run／head 是否和 footer 一致。只要標頭仍符合格式，改動標題、主機文字或發佈時加上的標記都不影響檢查結果。run id 必須屬於該項目。校驗碼不符、結構不完整或欄位不一致時 `realbox_record_check` 回非 0。
      開發機發佈：`just test publish [--comment-tag <標記>] [--repo OWNER/NAME] [--issue N] <紀錄檔>`（`script/verify/publish.sh`，預設 `ycpss91255/worktool` #22）。先重算校驗碼與欄位（不符時拒絕、不呼叫 gh），再以 `gh issue comment` 發出，依留言 id 以 `gh api` 讀回；讀回的留言必須位於指定 issue，且 body 與發出的內容相同（忽略結尾換行，因 GitHub 存放留言時會去掉；含 SHA 與 run id），才印 `publish: posted=1 comment=<id> item=<項目> run=<run id> head=<SHA>` 並 exit 0。內容不符印 `posted=0` 並 exit 1；發出失敗、讀不到留言 id、讀回失敗、紀錄校驗不通過一律 exit 1（fail closed）；參數錯誤 exit 2；缺 `gh` 等工具 exit 3。留言發出後若任何步驟失敗，重試前先用 stderr 提供的網址或留言 id 查該留言。無法取得 id 時，可在目標 issue 依 run id 搜尋。確認沒有既有留言後再發佈。紀錄第一行未帶標記時，`--comment-tag` 把標記加在最前面；已帶不同標記則拒絕。agent 必須加自己的名稱標記（例如 `--comment-tag '[claude]'`），標記須符合 `^\[[a-z]+\]$`，否則 exit 2。
    - assemble 的暫存檔以本輪 scratch 下的 `assemble-tmp` 為 TMPDIR。distrobox 1.8.2.5 的 `distrobox-assemble` 在解析前以 `expanded_file=$(mktemp -u)` 建立展開的 manifest，卻未將它列入 EXIT trap；realbox 因此將建立步驟的暫存目錄納入本輪所有權，成功、失敗與 INT／TERM／HUP 後均隨 scratch 清除，不刪外層 TMPDIR 的其他檔案。5.4 每格也核對本輪 scratch 已不存在。
    - 主機忙碌時，bench 依 ADR 0003 回 3，代表未判定。本項仍清理本輪建立的盒子，不寫紀錄檔；清理成功時不印 `[FAIL]`，整項 exit 3。預期輸出包含以下各行（清理的狀態行照常穿插，最後一行為 `echo rc=$?`）：
      輸出類型：動態示例；壓力與等待時間依本輪，未判定、結束碼與清理條件固定。
      ```text
      rc=3
      [INCONCLUSIVE] item 5.1: host too busy (bench exit 3), re-run when idle
      cleanup-rc=0
      rc=3
      ```
      清理失敗優先：即使 bench 未判定，仍印清理失敗診斷並以 exit 1 結束；bench 回 1（有效量測超標或量測失敗）也維持功能失敗、exit 1。300 ms 判準、PSI 門檻 2.00、不重試與不刪樣本均不變；未判定須等主機閒置後另行重跑，不算通過或退化。
    - 驗收方式（測試機、開發機分開）：先在測試機執行 5.1 並記下 `record=` 印出的路徑，把該紀錄檔複製回開發機，再在開發機發佈。維護者本人可省略標記；agent 在 realbox 或 publish 任一處加自己的名稱標記。
      ```bash
      just test realbox --allow-real-box 5.1; echo rc=$?
      ```
      ```bash
      just test publish --comment-tag '[claude]' <複製回開發機的紀錄檔>; echo rc=$?
      ```
  - [ ] 5.2 開終端即在盒內 fish，主觀無明顯延遲；一次呼叫依序備份、建盒、首次初始化、套用、確認新視窗、還原。套用期間收到 SIGINT／SIGTERM／SIGHUP 時先停止本輪子行程群組，再自行還原、清理並印出 `cleanup-rc=<n>`、`box-state` 與 `host-state` 清理報告；清理成功時回 130／143／129，還原或清理失敗時回 1、保留備份，單獨跑 5.2.3 重試還原。
    - 人工查核依 [M3 人類驗收清單](m3-human-review.md) 分別執行 5.2.1、5.2.2，在盒子仍存在時檢查 host herdr 隔離及完成 [VM 遠端實機證據](m3-human-review.md#vm-遠端實機證據)，最後以 5.2.3 還原。隔離人工查核需要已執行的 host herdr，VM 遠端查核需要盒內的 SSH 客戶端與 `ssh-keygen`、可用的遠端 SSH 與 herdr。兩項人工結果初始均為待驗，條件不足時各自維持待驗。
    - 5.2.3 磁碟還原前置檢查要求 `distrobox just timeout awk sha256sum grep cut readlink cp rm rmdir mkdir id ps find cmp stat touch date sleep`，共用執行保護另要求 `mktemp`。缺少其中任何一項會在磁碟還原前回 3，已套用的設定維持套用。磁碟還原成功且備份有 `processes-before` 時，才檢查視窗專用工具 `ghostty gapplication` 與外部 `kill`，視窗階段也會使用 `sleep` 與 `mktemp`。缺少視窗專用工具時，磁碟設定已還原，視窗驗證回報未判定。
    - 完整的 `just test realbox --allow-real-box 5.2` 在建盒、備份與 setup 套用前先檢查桌面（#529）：以 `loginctl show-session "${XDG_SESSION_ID:-self}" --property=LockedHint --value` 查詢呼叫者的 session，查詢有 timeout。成功回 `yes` 時，stderr 印 `[INCONCLUSIVE] item 5.2: session is locked; an unlocked desktop is needed`，exit 3；不建盒、不建立備份、不改設定。成功回 `no` 時維持原流程；有呼叫者 session 時，loginctl 缺少、查詢失敗（即使 stdout 是 `yes`）、空值或非 yes/no 時，stderr 印 `[WARN] item 5.2: cannot determine session lock state; proceeding` 並繼續，但仍須通過 display 檢查。此方法只偵測 logind 的 LockedHint；未向 logind 回報的鎖定方式無法偵測，也無法保證檢查後桌面不再鎖定。
    - session active 檢查（#1112）：鎖定檢查之後，另以有 timeout 的 `loginctl show-session "${XDG_SESSION_ID:-self}" --property=Active --property=State` 查詢；回報 `Active` 不是 `yes` 或 `State` 不是 `active`（例如被 GDM greeter 切走、`Active=no State=online`，但 `LockedHint=no`）時，stderr 印 `[INCONCLUSIVE] item 5.2: graphical session <id> is not active (Active=... State=...)`，exit 3；完整 5.2 會印重跑命令，不建盒、不備份、不改設定。5.2.2 與 5.2.3 在開窗前同樣檢查（5.2.3 的磁碟還原仍先完成）。鎖定優先：已鎖定時仍印鎖定訊息。這次查詢失敗或 Active 與 State 皆無值時會靜默繼續。只取得其中一個值也會回 3。下述 fallback 對候選 session 要求 `Active=yes`，不查 `State`。5.3 不使用此桌面 preflight，行為不變。
    - 沒有 `XDG_SESSION_ID` 且 `self` 查不到 yes/no 時（#545），改以有 timeout 的 `loginctl list-sessions --no-legend --no-pager` 列出 session，只查 `id -u` 對應使用者的 session，再以 `show-session` 取得 `User`、`Type`、`Active`、`LockedHint`。所有查詢成功且至少一個 session 的 User 是目前 uid、Type 是 wayland／x11、Active=yes、LockedHint=no，才繼續；其他使用者的 session 不算。列表或任一同使用者 session 查詢失敗（即使有看似有效的 stdout）、找不到合格 session、鎖定或未知狀態都印 `[INCONCLUSIVE] item 5.2: cannot confirm an unlocked graphical session for this user`，exit 3，不建盒、不備份、不改設定。有一個合格 session 即可，不判斷使用者實際看的是哪個；LockedHint 仍依桌面回報，沒有回報鎖定時無法偵測。
    - 首次初始化（#691）：assemble 成功後、setup 與 apply 開窗前，以 `just box enter --box dev -- true </dev/null` 完成首次啟動；`XDG_DATA_HOME` 與 `XDG_CACHE_HOME` 分別沿用本輪備份目錄的 `data`／`cache`，不覆寫使用者的 distrobox config。stderr 先印 `phase=first-start`，再由真實 enter.sh 印首次啟動通知、log 路徑、進度與完成訊息。enter 預設初始化期限 900 秒（可由 WORKTOOL_INIT_TIMEOUT 調整），外層 verify_run 另有 1800 秒整體上限，因此不依賴 distrobox-enter 無期限的初始化迴圈。失敗一律 rc=1；完整 5.2 與獨立 5.2.2 都先還原設定，再清理盒子與本輪 HOME，此時尚未開窗。成功後才開始 20 秒的新 shell 搜尋預算；期限仍有穩定非 fish shell 回 1，沒有候選或候選已消失回 3。
    - 獨立 5.2.2 的 assemble 失敗時，若仍列得到盒子或已有 `created-box`，stderr 會提示先跑 5.2.3 完成還原，再從 5.2.1 重來。5.2.3 會依備份還原磁碟設定及清理本輪建立的空 Herdr 掛載點；只會自動刪除與本輪已確認的盒子 ID 相符的盒子。若仍有盒子卻無法確認所有權，依診斷人工確認並處理盒子後，再重跑 5.2.3。
    - assemble 暫存目錄（#562）：5.2 以 `TMPDIR=<本輪 5.2 備份目錄>/assemble-tmp` 執行 assemble，展開後的 manifest 留在該目錄；成功清理時隨備份目錄一起移除，清理失敗時隨備份目錄保留，供 5.2.3 重試。
    - display 檢查：`WAYLAND_DISPLAY` 的絕對路徑或 `${XDG_RUNTIME_DIR}/${WAYLAND_DISPLAY}` 必須是可讀寫 Unix socket；若不可用，再檢查 X11。本機 `DISPLAY`（`:N[.screen]`、`unix:N[.screen]`、`unix/:N[.screen]`）須有 `/tmp/.X11-unix/XN` socket；非本機 X11 若有 `xdpyinfo`，以 timeout 包住 `xdpyinfo -display "$DISPLAY"`，回非零即不可用。沒有 xdpyinfo 時無法確認非本機 X11，印 warning 後繼續。兩種 display 都不可用時，stderr 印 `[INCONCLUSIVE] item 5.2: no usable Wayland/X11 display; an unlocked desktop is needed`，exit 3，同樣不建盒、不備份、不改設定。本機 socket 檢查不驗證協定握手或 X11 授權；後續原有視窗證據仍須通過。exit 3 代表未判定，不算通過或產品失敗。完整 5.2 若在備份前的桌面檢查回 3，維持待驗，回到解鎖的圖形桌面後重跑；分步入口的保留狀態與重試順序見 [M3 人類驗收清單](m3-human-review.md)。獨立 5.2.1 與 5.3 維持原入口行為；5.2.2 與 5.2.3 開窗前也檢查桌面，但還原磁碟檔案不因鎖定而受阻。
    - 中斷後先關閉本輪開啟的視窗，再還原檔案並自動確認還原後的新視窗；清理期間忽略 SIGINT／SIGTERM／SIGHUP。確認失敗仍還原磁碟檔案、清理本輪盒子並保留備份，之後用 `just test realbox --allow-real-box 5.2.3` 重試。逾時、鎖定或沒有圖形 session 是 rc=3（未判定）；中斷清理未完成時回 1。
    - 真實 Ghostty 新視窗的快取是產品行為，與上述 realbox 呼叫分開：setup 寫入的受管 `command` 只帶 `enter.sh`、distrobox 路徑及盒名，不帶 `XDG_CACHE_HOME`。從已執行的 Ghostty 開新視窗時，wrapper 沿用 Ghostty 的環境，不會繼承 realbox 對 assemble 的暫時環境。依 [enter.sh](../script/box/enter.sh) 的 `_first_launch`／`_init_notice`／`_first_init`，若 distrobox 所選引擎的 `State.StartedAt` 顯示盒子從未啟動，就建立或截斷 Ghostty 環境下 `${XDG_CACHE_HOME:-~/.cache}/worktool/<盒名>-init.log`，再寫入啟動及初始化輸出；預設盒名的路徑是 `~/.cache/worktool/dev-init.log`。盒子已啟動過則不走這段初始化 log 寫入。本驗收先在隔離 cache 完成初始化，正常 apply 新視窗不再寫真實 init log；若盒子被外部重建，真實新視窗仍可能改動它；5.2.1 將此檔納入備份，5.2.3 逐 byte 還原，原本不存在時刪除，並納入 `restore-files-ok` 核對。產品行為不變；執行驗收時的 `XDG_CACHE_HOME` 必須與 Ghostty 的環境一致。
    - 5.2 前提（#1233）：使用預設設定根 `~/.config`（`XDG_CONFIG_HOME` 未設或為空時使用此路徑），或讓非預設設定根下的 `herdr` 成為指向 `~/.config/herdr` 完整絕對路徑的 symlink。設定根不受支援時，5.2.1 在建立備份前回 1 並指出原因。備份前須確認執行中的 Ghostty 實例讀取本流程將編輯的同一設定根，且驗收終端的 `XDG_CACHE_HOME` 與該實例的環境一致，解析到同一個 cache 根目錄。分步執行時維持相同 HOME、XDG 設定及工作目錄。
    - 備份集合（PR #157 說明的第 5 節）：`$XDG_CONFIG_HOME/ghostty/config`（Ghostty legacy config）、`$XDG_CONFIG_HOME/ghostty/config.ghostty`、`$XDG_CONFIG_HOME/worktool/config`（狀態檔）、`$XDG_CONFIG_HOME/distrobox/distrobox.conf`、`${XDG_CACHE_HOME:-~/.cache}/worktool/<盒名>-init.log`（manifest 預設盒名為 dev）；init log 原本不存在時記為 `absent-file`；另以 `absent-directories` 記錄五個受管檔案各自原本不存在的完整上層目錄鏈，例如 `~/missing/config/ghostty` 與 `${XDG_CACHE_HOME:-~/.cache}/worktool`，各自一路記錄到第一個既有祖先前的所有缺失目錄（#589、#626）。`XDG_CONFIG_HOME` 未設時用 `~/.config`，不包含 `~/.config/herdr`。集合來源是 [config_backup_paths.sh](../script/verify/config_backup_paths.sh) 的 `CFGBK_NAMES`；3.x 的 `herdr-config=intact` 是不得改動使用者檔案的判準，不代表它列入 5.2 備份。
    - 5.1、5.2 與 5.4 各格建盒前建立缺少的 host Herdr 掛載點 `~/.config/herdr`，並記錄本輪建立的目錄身分。清理以 `rmdir` 移除身分仍相符的空目錄，包含本輪為掛載點建立的空 `~/.config`。原本存在的目錄保留。5.2 將所有權記錄留在備份中，5.2.3 先移除本輪空掛載點，讓原本不存在的設定上層目錄鏈可以還原。清理遇到非空目錄、目錄身分或記錄路徑不符時回非零並保留清理證據。此時 5.2.3 暫停上層目錄鏈與目錄 mtime 的還原。依診斷處理保留的目錄後，須重跑 5.2.3 完成還原。
    - 歷史備份中的 `tmux-conf` 若採第 2 版格式且通過路徑與完整性驗證，仍可透過獨立使用的 `lib/config_backup.sh` 還原，目標是使用者的 `~/.tmux.conf`。Setup 維持該檔原樣，驗收 5.2 只備份上列五個檔案。
    - init-log 若是 dangling symlink，備份保留連結本身，manifest 的 `.tpath` 記錄解析後的絕對目標路徑，以空的 `.tsha` 記錄目標原本不存在；無法確定目標是否不存在時拒絕備份，不發布 manifest。套用前重新校驗連結仍相同且目標仍不存在；5.2.3 還原連結，並刪除原本不存在、驗收期間才建立的目標檔，最後核對連結仍為 dangling 且該目標路徑不存在（含不得殘留 symlink）。刪除或核對失敗均回非零並保留備份，不以「連結文字相同」當作還原成功（#588）。
    - cache 路徑：`XDG_CACHE_HOME` 未設或為空時用 `~/.cache`。非絕對路徑的 `XDG_CACHE_HOME` 不會單憑此條件拒絕備份；缺失父目錄鏈以備份當時工作目錄為基準，經 `readlink -m` 正規化為絕對路徑後記錄，因此該目錄鏈可從其他工作目錄還原。新版 manifest 記錄受管目標；相對 cache 另記錄備份時的工作目錄與 cache 根目錄。還原前驗證這些資料並使用同一組已驗證的原目標，因此相對 cache 可從其他工作目錄還原，不會改寫該工作目錄下的無關檔案。套用前的 live 一致性檢查仍使用當前環境與工作目錄，不會沿用還原專用路徑。缺少足以驗證原目標的舊版備份拒絕自動還原，保留備份供人工檢視與復原。正規化、目錄記錄或 mtime 讀取失敗時備份回非零，不發布 manifest（#589）。
    - 目錄 mtime（#526）：5.2.1 同時記錄備份集合內各檔案（含原本不存在的檔案）及 symlink 目標的既有上層目錄 mtime，HOME 內的路徑一路記錄至 HOME（含 HOME），保留 #526 的既有保證。HOME 外的受管路徑只記錄至其 `XDG_CONFIG_HOME` 或 `XDG_CACHE_HOME` 根目錄（含根目錄）；HOME 外的 symlink 目標只記錄解析後目標的直接父目錄，不向上延伸。根目錄與父目錄以正規化後的路徑判定；備份集合中原本存在的直接父目錄仍受保護，一般路徑依 #536 不記錄、不核對，也不恢復設定根目錄以上的系統目錄 mtime；但五個受管檔案的缺失父目錄鏈各自另記錄第一個既有祖先的 mtime，移除目錄鏈後還原並核對。第一個既有祖先可能高於 config 或 cache 根目錄，例如 HOME，或 HOME 外 config／cache 路徑的既有祖先；例如 `XDG_CONFIG_HOME=/x/missing/config` 且 `/x` 是第一個既有祖先時，記錄並還原 /x 的 mtime，這是 #589 引入、#626 擴及五個受管檔案的 #536 範圍例外。5.2.3 還原時，live 檔案與備份的類型、內容、mode 與連結目標均相同就略過，不刪除、不重建，inode 不變；symlink 及其目標各自比對。需要重建或刪除檔案時，所有檔案、本輪新增設定目錄與五個受管檔案的缺失父目錄鏈處理完後才恢復既有目錄 mtime，最後核對全部記錄。判準包含 `~/.config`、`~/.config/ghostty`、`~/.cache/worktool` 與集合內其他檔案的既有上層目錄 mtime 回到備份值；本輪建立後刪除的目錄不在判準內。目錄 mtime 不一致時 `restore-files-ok=0`、`restore-ok=0`，回非零並保留備份。已知限制：除上述五個受管檔案缺失父目錄鏈的第一個既有祖先外，設定根目錄以上的目錄 mtime 不受保護；執行期間其他程式若改動記錄範圍內的目錄，mtime 可能被恢復成備份值，或在核對時被誤判為還原失敗。
    - 5.2.1 備份前先檢查兩份 Ghostty 設定檔（legacy `config` 與 `config.ghostty`）：任一份含 worktool 受管區塊就拒絕，stdout 只印 `baseline-managed-ghostty=1`，回非零；不建立任何備份、不套用、不改動任何設定檔。stderr 說明此基準還原後可能正確進入原本的盒子，無法符合 host 新視窗判準，並指示先移除受管區塊（例如執行 `just box setup --terminal none`），再重跑 5.2。5.2 套用時明確執行 `just box setup --terminal ghostty --auto-enter yes --box <manifest 盒名>`，啟用 Ghostty 自動進入 manifest 的盒子，不沿用已保存的 terminal、auto-enter 或盒名選擇；結束後由既有五檔備份還原原本的設定與使用者選擇，狀態檔仍須與備份前逐 byte 相同。受管區塊以外的內容與其他設定檔的既有內容仍照原規則保留、備份與還原。
    - 預期看到資訊（無 Ghostty 受管區塊的基準）：`backup-covers=5/5`；每個 manifest key（清單以 `script/verify/config_backup_paths.sh` 為來源，守門 spec 與真實 setup 寫檔集合比對，另加真實新視窗的 init log）印 `regular`／`symlink`／`absent-file`／`absent-dir` 與對應 checksum／link 明細。其後有 `revalidate=1`、`preexisting-dev=0`、setup／status 輸出及 `setup-rc=0`。
      輸出類型：動態示例；真機 PID、namespace、路徑與 checksum 依本輪，測試替身中的明列值及備份、順序、結束碼與清理條件固定。
      `user-content after-apply: ghostty=intact config.ghostty=intact distrobox.conf=intact` 在還原前檢查。worktool 狀態由 lib/config.sh 共用，HOME／link 保留由 3.2 驗；host 的 herdr 設定由使用者管理。
      還原先印 `restore-rc=0`、`restore-files-ok=1`，接著自動重新載入還原後的 Ghostty 設定並開窗，印 `ghostty-reload=1`、`ghostty-new-window=1`，自動尋找新 host shell。成功依序印 `restore-window-evidence: pid=<PID> comm=<shell> host=mnt:[<host>] window=mnt:[<host>] enter=absent`、`restore-window-ok=1`、`restore-ok=1`、`blocks=<執行前的區塊總數>`、`leftover-dirs=0`、`dev-gone=1`、`backup-removed=1`、`cleanup-rc=0`。還原判準是內容與執行前基準逐 byte 相同（含原本不存在的檔案），Ghostty 的既有受管區塊已在 5.2.1 拒絕，其他設定檔的既有受管區塊不算失敗；`blocks` 只報告區塊數，讀取失敗仍回非零。兩個 Ghostty 檔共用目錄，還原先移掉原本不存在的檔案，再還原目錄，避免 sibling 阻擋移除。所有受管檔案還原後，五個受管檔案原本不存在的上層目錄鏈依正規化路徑反向排序（`LC_ALL=C sort -zru`）去重，由最深層往上以 `rmdir` 移除；只移除空目錄，非空目錄保留，還原 fail closed，回非零並保留備份供重試（#589、#626）。`leftover-dirs=N` 計算這些記錄與 manifest 的原本不存在受管設定目錄中仍存在的路徑（含被換成 symlink 的路徑），共用路徑只計一次，N 非零就失敗。還原失敗保留備份。`restore-files-ok=1` 只代表磁碟檔案已還原；reload 證據未通過時印 `restore-window-ok=0`、`restore-ok=0`，回非零，不印 `backup-removed=1`。
    - 驗收方式
      ```bash
      just test realbox --allow-real-box 5.2; echo rc=$?
      # 中斷時的還原手段：
      just test realbox --allow-real-box 5.2.3; echo rc=$?
      ```
      預期 `rc=0`。5.2 套用與 5.2.3 還原均可使用非 tty stdin，自動重新載入、開窗並尋找新 shell。找不到新視窗或開窗逾時回 rc=3，仍保留還原能力；尋找新 shell 以未判定回 rc=3 時，stderr 一律說明原因：`[WARN] Ghostty new shell timed out; acceptance inconclusive`（搜尋期限內沒有新 shell）、`[WARN] window ownership undetermined; acceptance inconclusive`（所有權探測無法判定）、`[WARN] Ghostty new shell not confirmed at deadline; acceptance inconclusive`（期限時最後的非 fish 候選無法確認，含探測失敗）、`[WARN] process snapshot failed before the window deadline; window ownership undetermined; acceptance inconclusive`（期限前的 `timeout -s KILL 1 ps` 行程快照失敗或逾時）、`[WARN] window search retry pause failed; Ghostty new shell not confirmed; acceptance inconclusive`（輪間的 `sleep 0.1` 失敗）。完整 5.2 仍會還原磁碟檔案並清理本輪盒子，還原確認未通過時保留備份。5.2.3 先還原磁碟檔案；備份沒有 `processes-before` 時不執行視窗檢查，不要求視窗專用工具。備份有 `processes-before` 但缺少視窗工具時，印 `restore-files-ok=1`、`restore-window-ok=0`、`restore-ok=0`，並說明 `config restored, but the window check could not run`；清理本輪盒子後保留備份，回 rc=3 供補齊工具後重試。共用執行保護機制仍需要 `mktemp`，此依賴不屬於視窗檢查。沒有備份時 5.2.3 的 stdout 只印 `no-backup=1`；stderr 的 `[INFO]` 會列出查找路徑並要求對照 5.2.1 保存的 `backup=` 路徑。三個分步命令須使用相同 UID 與 `TMPDIR`（未設定或空值時使用 `/tmp`）；路徑不同時，回到原 UID 與 `TMPDIR` 重跑 5.2.3，單憑 `no-backup=1` 與退出碼 0 無法確認還原完成。備份使用帶 UID 的專屬目錄，既有目錄或 symlink 都拒絕；套用僅信任已發布 manifest，重新校驗 checksum 後才建盒。所有權沿用 5.1 的「assemble 前確認不存在、執行後確認存在」證據；assemble 嘗試紀錄不代表所有權，中斷也須在子行程停止後確認，清理會判斷盒是否真的消失。
      自動化機制（Linux GTK Ghostty 1.3.1）：先以 `gapplication action com.mitchellh.ghostty reload-config` 呼叫執行中應用的 action，再以 `ghostty +new-window --working-directory=<本輪專屬目錄>` 請它開窗。依據 [Ghostty v1.3.1 GTK application 原始碼](https://github.com/ghostty-org/ghostty/blob/v1.3.1/src/apprt/gtk/class/application.zig) 的 `initActions`、`actionReloadConfig` 與 `actionNewWindow`：前者註冊 reload-config，後兩者執行 reload 與解析 working-directory。依據 [Ghostty v1.3.1 的 +new-window 原始碼與 help](https://github.com/ghostty-org/ghostty/blob/v1.3.1/src/cli/new_window.zig)，視窗設定僅支援 working-directory、command、title，不使用 `--env`。依據 [distrobox-enter 1.8.2.5](https://github.com/89luca89/distrobox/blob/1.8.2.5/distrobox-enter)，預設將工作目錄傳入 engine exec，家目錄外的路徑加上 `/run/host` 前綴；以盒內 fish 的 `/proc/<pid>/cwd` 核對本輪專屬目錄。此處原始碼核對與 Docker stub 測試不等於桌面實測；維護者已回報桌面版本為 Ghostty 1.3.1，尚缺修正後的 5.2 桌面執行證據，因此不得宣稱已滿足「以實測版本為準」。不對 Ghostty 行程發送訊號。IPC 成功只代表請求已送出，最終仍須通過新 shell 的客觀證據。
      逾時／rc=3 時保留專屬目錄與開窗前快照，再用有界收尾掃描等待 D-Bus 排隊後才出現的視窗；收尾以整數 SECONDS 設共用期限為開始值加 10，第 9 秒起不再開始重試（開始值加 9）；關窗升級沿用同一期限，不另起計時。期限前開始的最後一次外部呼叫可能是 `guard_timed 1 ps` 或 `guard_timed 1 kill`：1 秒後 TERM，最多再等 10 秒才 KILL，因此收尾掃描與升級的等待上限為 21 秒（10 + 11）。快照、cwd 與 root 消失後另查 PGID／SID 的 session 探測使用 `timeout -s KILL 1`，各硬限 1 秒，不會增加上述最長等待。此處上限只計期限與 timeout 的等待，不含排程延遲、shell 解析與未設 timeout 的本機檔案操作；收尾不計入新 shell 搜尋預算。每輪以行程快照與 cwd 確認新 Ghostty 直接子行程，只關閉本輪專屬目錄所屬的隔離 session，沿用 HUP／TERM／KILL 有界升級，追蹤到的 root PID 消失後（含首次收尾快照已缺少已確認 root 的情況），同樣確認 session 的 PGID／SID 已無存活成員後才移除目錄；成員仍存活或 session 檢查無法判定時，保留目錄並回非零；只有完整掃描確定沒有本輪視窗，且未有無法判定的紀錄時，才可在重試期滿後清除目錄；掃描因共用期限中斷時回 rc=1、保留目錄，不能視為「沒有視窗」。期限只決定是否開始下一個外部觀測或動作：已取得的快照、cwd 與 session 清單照實判定，已完成的掃描與已確認清空的 session 不會被之後的期限讀值推翻；期限造成的中止，訊息說的是期限（#816）。超過收尾期限才出現的視窗不在此有界掃描的保證內。腳本在開窗前記錄行程，以快照與所有權掃描的 20 秒搜尋預算尋找新 fish（還原後接受 fish／bash／sh／zsh／dash／ksh）：整數 SECONDS 的開始值加 19 為掃描期限，預留 1 秒給最後的非 fish 探測。每輪只取一份含 PID／PPID／comm 的行程快照，從該表解析所有權，內層掃描也檢查同一期限，不逐一 fork ps 查祖先。快照與 cwd 探測各用 `timeout -s KILL 1`；期限前已開始的呼叫最多再等 1 秒，輪間另有 `sleep 0.1`，最後非 fish 探測另以 `timeout -s KILL 1 ps` 硬限 1 秒，因此 20 秒是搜尋預算，並非整段確認的硬上限。找到候選後的證據探測不受該搜尋期限截斷：ps 與引擎 `exec <box> readlink` 各沿用 TIMEOUT_SHORT=180 秒，TERM 後最多再等 10 秒才 KILL（各最多等待 190 秒）；namespace 的本機 readlink 沒有獨立 timeout，還原祖先鏈最多 64 次 ps 也各自計時，整段證據確認可超過上述搜尋預算。候選 shell 必須是新行程；開窗前及 setup／還原前行程清單的 membership 查詢失敗時，不能視為 PID 不在清單，也不得宣告視窗證據成功。開窗前清單查詢失敗時所有權未判定，收尾不得據此送訊號，並保留 evidence。套用時先找出 cwd 等於本輪專屬目錄的新 Ghostty 直接子行程，候選 fish 的 `/proc/<pid>/cwd` 也必須等於同一本輪專屬目錄，或 distrobox 加上 `/run/host` 前綴的對應路徑。盒內 fish 的父行程可為 podman 的 conmon 或 docker 的 containerd-shim，不要求其祖先到達 Ghostty；僅憑出現在快照之後不能取得所有權；候選 fish 的 cwd 讀取失敗或目錄不同時均被排除。找窗（套用與還原）對 Ghostty 直接子行程的所有權探測若無法判定（cwd 讀取失敗／逾時，不論該行程是否仍存在，或探測開始前已到期），立即印 `window ownership undetermined; acceptance inconclusive` 並回 rc=3，不跳過該結果後繼續宣告成功。套用模式的例外：到期時若先前已記錄非 fish 候選，即使期限落在 apply-root 掃描內，仍由最後的非 fish 探測決定：穩定非 fish 回 rc=1，候選已消失或無法確認回 rc=3；所有結果均非零。仍執行獨立收尾，若收尾也無法判定則依前述規則保留證據並將整體結果升為 rc=1。套用判準沿用 `_52_window_evidence`：fish 不在 setup 前清單中，mount namespace 不同於 host 且等於本輪盒子；盒子 namespace 由 distrobox 引擎的 `exec <box> readlink /proc/self/ns/mnt` 取得。錯誤 namespace、讀取失敗或格式錯誤均回非零，不算通過。還原要求新 shell 的 namespace 等於 host、祖先鏈到達 Ghostty 且不含 `script/box/enter.sh`；沒有套用紀錄的備份還原無須開窗確認。
      成功、失敗與中斷都會清理本輪視窗：重新核對專屬目錄、Ghostty 祖先與獨立 session 後，只向該視窗行程群組送 HUP，未退出才依序 TERM、KILL；不關閉既有視窗、不向 Ghostty 本身送訊號。無法安全清理時回非零並保留所有權證據。對任何 Ghostty 直接子行程的 cwd 探測失敗（讀取失敗或逾時，不論該行程是否仍存在）一律屬於「無法判定」，與「確定不是本輪視窗」分開處理；收尾只要有任何一筆無法判定，或掃描因期限中斷，就回 rc=1 並保留 `window.*` 目錄。stderr 印出以下診斷（路徑以實際值代入），要求人工核對快照、行程 cwd 與祖先，確認視窗已關閉、保存證據後才移除目錄並重跑 5.2.3：
      輸出類型：固定判準；路徑代入本輪值，警告及人工清理條件固定。
      ```text stderr
      [WARN] cannot safely close owned window; keeping ownership evidence; kept evidence=<本輪 window.* 目錄>
      [WARN] manual check: inspect <本輪 window.* 目錄>/before and process cwd/ancestry; confirm the owned window is closed, save evidence, then remove <本輪 window.* 目錄> and retry 5.2.3
      ```
      5.2.3 即使已成功還原設定與確認還原視窗，只要備份內仍有保留的 `window.*` 所有權目錄，就不刪除備份並回非零；須先人工確認該視窗已關閉、保存所需證據並移除對應目錄，才能重跑 5.2.3 完成清理。本輪須進入 `_52_auto_window`（套用或還原開窗），且走到退出收尾的提醒步驟，才印「請維護者自行判斷開窗是否順暢（主觀項目，不影響 rc）。」
      `box-state` 分別回報盒 HOME 與 `.config/herdr` 是否存在。盒內預設 socket 存在時，5.2.3 先核對本輪所有權並嘗試停止 herdr server。若停止失敗，會確認該盒子已停止，或在盒內探測該 socket 並確認連線遭拒（`ECONNREFUSED`），才繼續移除盒子，並隨本輪 HOME 清掉殘留 socket。探測無法確認時保留盒子與備份供重試。以下 stdout 以 Docker start stub 建立盒 HOME 與 herdr 目錄作為示例；實際路徑、PID、namespace 與狀態值依本輪而異。
      輸出類型：動態示例；真機識別與數值依本輪，測試替身明列值、狀態順序及結束碼固定。
      ````text stdout
      backup-covers=5/5
      host-state baseline: present=0
      backup.version=2
      ghostty.path=<path>
      ghostty=regular
      ghostty.sha=<sha>
      ghostty-modern.path=<path>
      ghostty-modern=absent-file
      worktool.path=<path>
      worktool=absent-dir
      distrobox-conf.path=<path>
      distrobox-conf=absent-dir
      init-log.path=<path>
      init-log=absent-file
      directories.sha=<sha>
      absent-directories.sha=<sha>
      backup=<path> ok=1
      revalidate=1
      preexisting-dev=0
      config: <path>
      auto-enter: yes (user)
      terminal: ghostty (user)
      box: dev (user)
      ghostty: <path> (managed block: present)
      distrobox.conf: <path> (managed block: present)
      wrapper: <path> (recorded in a managed block: runnable)
      distrobox: <path> (recorded in a managed block: runnable)
      link: box HOME not recorded - user config not linked yet (run: just box assemble)
      home: not recorded (run: just box assemble)
      setup-rc=0
      user-content after-apply: ghostty=intact config.ghostty=intact distrobox.conf=intact
      ghostty-reload=1
      ghostty-new-window=1
      window-evidence: pid=4242 comm=fish host=mnt:[100] window=mnt:[200] dev=mnt:[200]
      herdr-host-isolation=待驗
      完整步驟與證據請見 doc/m3-human-review.md。
      在本次 checkout 內的 host herdr pane 記錄 `herdr session list --json`
      與 `herdr status server`，再執行 `just box enter`。
      在手動進盒與 Ghostty 新視窗兩條路徑都查這兩項，比對 socket 與 session，確認只見盒內 server 與 session。
      如需啟動盒內 herdr server，先確認 `HERDR_SOCKET_PATH` 指向盒 HOME 下的 `.config/herdr/herdr.sock`。
      herdr-remote=待驗
      依 doc/m3-human-review.md 的「VM 遠端實機證據」小節查核，
      以 `herdr --machine <label> agent list` 比對該遠端專有的 agent。
      缺少 host server 或可用遠端時，對應項目維持待驗。
      要保留盒子讓維護者操作，請分開執行 5.2.1、5.2.2，確認後執行 5.2.3 還原。
      restore-rc=0
      restore-files-ok=1
      ghostty-reload=1
      ghostty-new-window=1
      restore-window-evidence: pid=4344 comm=fish host=mnt:[100] window=mnt:[100] enter=absent
      restore-window-ok=1
      restore-ok=1
      blocks=0
      leftover-dirs=0
      dev-gone=1
      box-state before-cleanup: home=1 herdr=1
      box-state after-cleanup: home=0 herdr=0
      host-state before-cleanup: new=0
      host-state kept-unknown=0
      host-state after-cleanup: new=0
      backup-removed=1
      cleanup-rc=0
      請維護者自行判斷開窗是否順暢（主觀項目，不影響 rc）。
      ````
      首次啟動與 setup 的完整 stderr（正常 Docker 新盒的初始化進度可出現多行，依安裝耗時與階段而異）：
      輸出類型：工具版本會影響的輸出；實測值與路徑依本輪，明列的 phase、失敗與清理條件固定。
      ````text stderr
      phase=first-start
      [INFO] first launch of box 'dev': distrobox installs its packages first - this can take several minutes (timeout 15m00s)
      [INFO] follow the full output in another terminal: docker logs -f dev
      [INFO] full init log: <path>
      [INFO] first launch: initialisation complete after <elapsed> - entering the box
      [INFO] auto-enter: yes (user)
      [INFO] terminal: ghostty (user)
      [INFO] box: dev (user)
      [INFO] ghostty config: <path> (config.ghostty absent; legacy fallback)
      [INFO] distrobox: <path> (absolute path written into the managed command)
      [INFO] wrote: <path>
      [INFO] wrote: <path> (managed block: _worktool_n=; _worktool_v=; for _worktool_a in "$@"; do if [ -n "${_worktool_v}" ]; then [ "${_worktool_v}" = n ] && [ -n "${_worktool_a}" ] && _worktool_n="${_worktool_a}"; _worktool_v=; continue; fi; case "${_worktool_a}" in --|-e|--exec) break ;; -n|--name) _worktool_v=n ;; -a|--additional-flags) _worktool_v=a ;; -*) ;; *) _worktool_n="${_worktool_a}" ;; esac; done; [ "${_worktool_n:-${DBX_CONTAINER_NAME:-}}" != 'dev' ] || unset HERDR_ENV HERDR_SOCKET_PATH HERDR_SESSION HERDR_WORKSPACE_ID HERDR_TAB_ID HERDR_PANE_ID HERDR_BIN_PATH; unset _worktool_a _worktool_n _worktool_v)
      [INFO] wrote: <path> (managed block: command = '<path>' --distrobox '<path>' --box 'dev')
      [INFO] Ghostty config changed: a running Ghostty must reload its config (Linux default: Ctrl+Shift+,). Reload is asynchronous; wait until the config takes effect before opening a new window, or start a new Ghostty process first. Keep your existing windows open.
      ````
      此例的 assemble stub 未記錄 HOME／link，因此 status 如上；實機會依 assemble 保存的 HOME／link 印出對應路徑與狀態。實機每 10 秒可能另印 `[INFO] first launch: <stage> - <elapsed> elapsed - <latest>`。純 just stub 不執行 enter.sh，stderr 僅有 phase 行；雙向比對 spec 使用真實 enter.sh、setup.sh、status.sh 與立即完成的 Docker stub，核對完整 stdout 與 stderr；setup 的診斷走 stderr。以下保留純 stub 的視窗與還原輸出，供視窗 spec 比對：
      stubbed 非 tty 完整執行的視窗與還原輸出如下（其餘備份明細如上；PID 與 namespace 由 fixture 固定）：
      輸出類型：固定判準；PID 與 namespace 是 fixture 的固定值，狀態及順序也固定。
      ```text
      ghostty-reload=1
      ghostty-new-window=1
      window-evidence: pid=4242 comm=fish host=mnt:[100] window=mnt:[200] dev=mnt:[200]
      herdr-host-isolation=待驗
      完整步驟與證據請見 doc/m3-human-review.md。
      在本次 checkout 內的 host herdr pane 記錄 `herdr session list --json`
      與 `herdr status server`，再執行 `just box enter`。
      在手動進盒與 Ghostty 新視窗兩條路徑都查這兩項，比對 socket 與 session，確認只見盒內 server 與 session。
      如需啟動盒內 herdr server，先確認 `HERDR_SOCKET_PATH` 指向盒 HOME 下的 `.config/herdr/herdr.sock`。
      herdr-remote=待驗
      依 doc/m3-human-review.md 的「VM 遠端實機證據」小節查核，
      以 `herdr --machine <label> agent list` 比對該遠端專有的 agent。
      缺少 host server 或可用遠端時，對應項目維持待驗。
      要保留盒子讓維護者操作，請分開執行 5.2.1、5.2.2，確認後執行 5.2.3 還原。
      restore-rc=0
      restore-files-ok=1
      ghostty-reload=1
      ghostty-new-window=1
      restore-window-evidence: pid=4344 comm=fish host=mnt:[100] window=mnt:[100] enter=absent
      restore-window-ok=1
      restore-ok=1
      blocks=0
      leftover-dirs=0
      dev-gone=1
      box-state before-cleanup: home=0 herdr=0
      box-state after-cleanup: home=0 herdr=0
      host-state before-cleanup: new=0
      host-state kept-unknown=0
      host-state after-cleanup: new=0
      backup-removed=1
      cleanup-rc=0
      請維護者自行判斷開窗是否順暢（主觀項目，不影響 rc）。
      ```

  - [ ] 5.3 先建同名 dev 盒，證明 5.1 與 5.2 套用都拒絕，既有盒始終不被刪除。最後清理本輪建立的 decoy，`decoy-cleanup-rc` 與 5.1 相同，納入盒子、獨立 HOME、host 狀態與 scratch 的最終結果後只印一次；任何一步失敗都印 1、回非零，HOME 或 host 狀態失敗時保留 scratch 與未知資料。
    - decoy create 失敗（包含檢查後發生的同名衝突）時，不取得刪盒權、不呼叫 `distrobox rm`；印出所有權未確認的診斷與 `decoy-cleanup-rc=1`，保留盒子與 scratch 供人工檢查。
    - create 成功後，沿用 5.1／5.2 的 `guard_box_id` 所有權確認路徑，將容器 ID 記入 scratch 的 `created-box` 才取得刪盒權。清理前重新查詢 ID；ID 不同、盒子不存在、查詢失敗或輸出無法解析時，不呼叫 `distrobox rm`，印出原因與 `decoy-cleanup-rc=1`，保留 scratch 與所有權證據供人工檢查。仍有「確認 ID 相同」到「按名稱執行 `distrobox rm -f dev`」之間的競態窗口；distrobox 此入口無法按 ID 刪除，執行驗收時應避免其他操作同時建立或替換同名盒。
    - 拒絕套用後的還原也遵守 5.2 的目錄 mtime 與 inode 判準：所有既有上層目錄 mtime 不變；與備份相同的檔案、symlink 及其目標保持原 inode。`restore-files-ok=1`／`restore-ok=1` 包含目錄 mtime 核對，不能只以內容相同判定成功；其他程式同時改動目錄的已知限制同 5.2。
    - 清理本輪 decoy 時輸出的 `box-state` 中，`home` 與 `herdr` 分別是本輪盒 HOME 與其 `.config/herdr` 的存在旗標。通過時印出 `box-state after-cleanup: home=0 herdr=0`；既有 dev 的保留由 `dev-untouched=1` 與 `still-there=dev` 確認。
    - 預期看到資訊：`preexisting=dev`、`51-rc=1`；備份摘要同 5.2（`backup-covers=5/5`），`revalidate=1` 後套用拒絕，印 `52-rc=1`。接著還原依序印 `restore-rc=0`、`restore-files-ok=1`、`restore-ok=1`、`blocks=<執行前的區塊總數>`、`leftover-dirs=0`、`dev-untouched=1`、`backup-removed=1`、`cleanup-rc=0`，最後確認既有盒仍在，印 `still-there=dev`；本項最後只清除自己建的 decoy。通過且 decoy 清理成功後，印 `record=<路徑> run=m3-53-<UTC 時間>-<pid> head=<SHA>` 並寫出紀錄檔（#1102，格式見 5.1「紀錄檔與發佈」），內容為本項自己印出的 `preexisting`、`51-rc`、`52-rc`、`still-there`、`decoy-cleanup-rc` 行；5.3 在測試機上不需要 `gh`，由開發機以 `just test publish` 發佈。
      輸出類型：動態示例；路徑、識別碼與實測數值依本輪，明列的順序、狀態與結束碼為固定判準。
    - 驗收方式
      ```bash
      just test realbox --allow-real-box 5.3; echo rc=$?
      ```
      預期 `rc=0` 並印 `record=` 行，紀錄檔複製回開發機後以 `just test publish <紀錄檔>` 發佈；本項最初就遇到既有 dev 時直接拒絕，不取得所有權。
  - [ ] 5.4 自動完成 assemble／bench × SIGINT／SIGTERM／SIGHUP 實機中斷矩陣，不需要人按鍵。每格在獨立 session／行程群組啟動原有 5.1；內層 5.1 以 `--record-dir <該格證據目錄>/records` 執行；`--comment-tag` 只寫進外層矩陣紀錄，不轉發給內層。assemble 以 distrobox list 觀察盒子出現，查詢返回後及送訊號前都再次確認 capture 尚無 `phase=first-start` 或 `phase=bench`（若已進入首次初始化或 bench 或送訊號前無法讀取 phase 證據就判失敗，不送該格指定的訊號，改以 TERM 收尾），bench 格先完成首次初始化與既有 quiet-wait，初始化進度與 `phase=first-start` 不算 bench 事件；bench 以實際 `[INFO] psi before enter run ...` 或 `[INFO] enter: ... done` 診斷行決定時點。觀察期限為 1800 秒。盒子查詢的逾時以剩餘觀察時間與 180 秒兩者的較短者為上限，查詢逾時後仍有既有的 10 秒強制終止寬限期。查詢返回後及送出該格指定訊號前再次檢查觀察期限，已到期就判失敗並以 TERM 收尾。中斷後須在 180 秒內完成，逾時即失敗並停止本輪 session；deadline 只限制等待，絕不依 sleep 或經過時間送出該格指定的驗證訊號。每格先拒絕既有同名盒，5.1 保持只刪本輪盒與 #511／#516 的 XDG 隔離。
    - 通過的格必須回 130／143／129，捕捉到 `cleanup-rc=0`、`box-state after-cleanup: home=0 herdr=0`、`host-state after-cleanup: new=0`，再次查詢確認盒已移除、獨立 HOME 不存在，並確認該 session 無仍能執行的子行程。移除盒子前，若盒內預設 herdr socket 存在，先對已確認屬於本輪的盒子執行 `herdr server stop` 並等待 socket 消失；停止失敗時該格失敗。不需要 GitHub（#1102，取代舊的 `gh issue view --json comments` 留言集合比對）：每格的內層 5.1 寫入該格自己的 `<證據目錄>/records`，通過的格要求該目錄沒有任何完整的 `*.record` 檔，且 capture 沒有 `^record=` 行。紀錄檔只在量測完成且清理成功後才寫，所以被中斷的 5.1 留下完整紀錄，就代表它走過了訊號本應中止的位置，該格判失敗。這個檢查不讀 GitHub，因此不受其他使用者同時留言影響；語意是「中斷的內層 5.1 沒有產出紀錄」，而不再是「#22 留言集合不變」。
    - bench 格的內層 5.1 因主機忙碌回 3 時（含尚未出現可中斷事件就結束），依 ADR 0003 分類為未判定；仍須通過上述全部清理、盒子／HOME／session 與無紀錄檢查。該格印 `interrupt bench <signal>: INCONCLUSIVE (rc=3; cleanup-rc=0; host too busy, re-run when idle)`，原始 5.1 輸出送到 stderr，不印該格 FAIL 或 PASS，繼續其餘格。任何格或清理真正失敗仍優先 exit 1；沒有失敗但至少一格未判定時，移除本輪證據目錄後印 `interrupt-matrix: INCONCLUSIVE (host too busy, re-run when idle)`、exit 3，代表「未判定、請在閒置時重跑」。只有六格全部通過才印 `interrupt-matrix: PASS (6/6)`、exit 0。
      `just test realbox --allow-real-box 5.4` 與 5.1 相同，保留 exit 3、不加印 `[FAIL] item 5.4 failed`；無項目或指定多項目的 realbox 遇到未判定即停止後續項目。`just test accept-all` 不執行或彙整 realbox（須在實機明確 opt-in），其 PASS 只涵蓋非實機組，不能代替 5.4 的結果；5.4 未判定須另行重跑實機入口。
    - 外層收尾等待逾時（rc=124）或停止 session 失敗（包含 cell 失敗後重試仍失敗）時 exit 1，保留本輪證據目錄，不印矩陣 PASS／INCONCLUSIVE。目錄中的 `cleanup.pid` 紀錄本輪擁有的子行程（session leader）的 PID；寫入成功時 stderr 印 `[ERROR] interrupt cleanup: kept evidence=<目錄>; pid-record=<目錄>/cleanup.pid; pid=<PID>`。若無法寫入紀錄，stderr 保留 `[ERROR] interrupt cleanup: cannot write PID record (pid=<PID>)` 錯誤，並改印 `[ERROR] interrupt cleanup: kept evidence=<目錄>; pid-record=missing; pid=<PID>`，人工復原指引也不要求檢查缺失的 `cleanup.pid`。兩種情況都會印 `[ERROR] interrupt cleanup: surviving processes in owned session <PID>:`、每個仍可執行行程的 `[ERROR] interrupt cleanup: surviving process: pid=<PID> ppid=<PPID> pgid=<PGID> sid=<SID> stat=<狀態>`，以及 `[ERROR] interrupt cleanup: manual recovery:` 指引。先檢查 capture 與成功寫入的 PID 紀錄；紀錄缺失時參考 stderr 的 PID 與行程清單，確認所有權並排除 PID 重用，再對仍存活的本輪行程群組送 TERM；確認全部停止後才手動刪除證據目錄。即使逾時後已無存活行程，也保留資料供檢查；行程清單是當下快照。正常收尾仍刪除證據目錄。
    - 剩餘非原子窗口：外部 5.1 的 phase marker 寫入與 supervisor 的檢查、送訊號無法原子化。assemble 在送訊號後立即再讀 capture；若此時出現 `phase=first-start`、`phase=bench` 或讀取失敗，無法確定切換與訊號的先後，保守回報 `signal-phase=unknown` 並判該格失敗，絕不列為 assemble PASS；這也可能拒絕實際仍打在 assemble 的訊號，須以 `just test realbox --allow-real-box 5.4` 重跑整個矩陣。送訊號前已看到 bench 時不印指定訊號的 `signal-phase`。`signal-phase=assemble` 只代表前後觀察均未見首次初始化或 bench，不是原子同步的保證；marker 尚未寫入或在訊號後檢查完成才變更的窗口仍存在。bench 格的事件判定與內層 rc=3 分類不變。
    - stdout 成功輸出如下（每格逐行比對；`<ms>` 是實測的非負整數）。每格送訊號後印出 `signal-phase`（訊號前後觀察一致的 assemble／bench 階段）與 `signal-after-ms`（從子行程啟動到送訊號的毫秒數，以 Bash `EPOCHREALTIME` wall clock 計算，若時鐘回撥使差值為負則輸出 0），緊鄰結果行；成功刪除證據目錄後仍保留這些 stdout 欄位。任一格失敗即停止、回 1，印該格 `FAIL (rc=...; cleanup-rc=...; evidence=...)` 與 `interrupt-matrix: FAIL`；單格子行程啟動前失敗（既有同名盒被拒或盒狀態查詢失敗、單格證據目錄或 capture 建立失敗）也印 `interrupt <phase> <signal>: FAIL (<reason>)` 與 `interrupt-matrix: FAIL`，不啟動 5.1。原始 5.1 輸出送到 stderr，本輪證據與尚存的盒／HOME 保留供檢查。不宣稱涵蓋每行指令間的中斷，也不替代人類 Ctrl-C 主觀體驗。
    - 矩陣外層證據目錄、紀錄暫存檔或輪詢 FIFO 建立失敗時，在 stderr 印出原因，在 stdout 印 `interrupt-matrix: FAIL`，回 1。此時沒有啟動任何格，也不寫出矩陣紀錄。
      輸出類型：固定判準；六格順序與結束碼固定，路徑及觀察值依本輪代入。
      ```text
      interrupt assemble INT: signal-phase=assemble signal-after-ms=<ms>
      interrupt assemble INT: rc=130 cleanup-rc=0 box-gone=1 home=0 herdr=0 host-new=0 record=0 PASS
      interrupt assemble TERM: signal-phase=assemble signal-after-ms=<ms>
      interrupt assemble TERM: rc=143 cleanup-rc=0 box-gone=1 home=0 herdr=0 host-new=0 record=0 PASS
      interrupt assemble HUP: signal-phase=assemble signal-after-ms=<ms>
      interrupt assemble HUP: rc=129 cleanup-rc=0 box-gone=1 home=0 herdr=0 host-new=0 record=0 PASS
      interrupt bench INT: signal-phase=bench signal-after-ms=<ms>
      interrupt bench INT: rc=130 cleanup-rc=0 box-gone=1 home=0 herdr=0 host-new=0 record=0 PASS
      interrupt bench TERM: signal-phase=bench signal-after-ms=<ms>
      interrupt bench TERM: rc=143 cleanup-rc=0 box-gone=1 home=0 herdr=0 host-new=0 record=0 PASS
      interrupt bench HUP: signal-phase=bench signal-after-ms=<ms>
      interrupt bench HUP: rc=129 cleanup-rc=0 box-gone=1 home=0 herdr=0 host-new=0 record=0 PASS
      interrupt-matrix-record: record=<路徑> run=m3-54-<UTC 時間>-<pid> head=<40 字元 SHA>
      interrupt-matrix: PASS (6/6)
      ```
    - <a id="interrupt-matrix-record"></a>矩陣紀錄（#1095、#1102）：啟動第一格前以 `lib/head_sha.sh` 讀取被驗 checkout 的完整 40 字元 HEAD SHA，讀不到或格式不符即 exit 1，不啟動任何格。矩陣跑完（六格結束，或某格失敗而停止）後，不論結果是 PASS、INCONCLUSIVE 或 FAIL，都寫一個機器產生的紀錄檔（格式見 5.1「紀錄檔與發佈」，標題 `M3 5.4 interrupt matrix`，run id 為 `m3-54-<UTC YYYYmmddTHHMMSSZ>-<pid>`），text 區塊為本輪每格印在 stdout 的原始行（`signal-phase`、`signal-after-ms`、`rc`、`cleanup-rc`、`box-gone`、`home`、`herdr`、`host-new`、`record` 與 PASS，或該格的 FAIL／INCONCLUSIVE 行），逐格原始行與 stdout 逐字相同，並印 `interrupt-matrix-record: record=<路徑> run=<run id> head=<SHA>`。
      共用 EXIT 清理結束後才寫紀錄並輸出最終判決。紀錄的 text 區塊在逐格原始行後並列終端的 `interrupt-matrix:` 判決行與實際程序結束碼 `exit-code=<數字>`；清理失敗時記為 FAIL 與 `exit-code=1`。紀錄寫出失敗時一律印 `interrupt-matrix: FAIL` 並 exit 1；`interrupt-matrix: PASS (6/6)` 只在紀錄檔寫出之後才印。FAIL 的矩陣同樣寫紀錄（失敗格的證據目錄照常保留）。工具前置檢查失敗（exit 3）、HEAD SHA 讀取失敗與外層 supervisor 本身被中斷時不寫紀錄。紀錄檔複製回開發機後以 `just test publish <紀錄檔>` 發佈與讀回驗證；測試機不需要 `gh`。成功收尾仍刪除證據目錄，逐格原始結果改由這個紀錄檔保存。
      成功時，紀錄的 text 區塊在逐格原始行後以這兩行結尾。
      ```text
      interrupt-matrix: PASS (6/6)
      exit-code=0
      ```
    - 驗收方式：
      ```bash
      just test realbox --allow-real-box 5.4; echo rc=$?
      ```
      預期終端並陳 `interrupt-matrix: PASS (6/6)` 與 `rc=0`，且 `interrupt-matrix-record:` 行的 `record=` 路徑即本輪 5.4 的紀錄檔，檔內並列相同判決與 `exit-code=0`；複製回開發機後執行 `just test publish <紀錄檔>`，其 `publish: posted=1` 的留言即本輪 5.4 的外部紀錄。無參數的 realbox 現在依序執行 5.1–5.4。

  realbox 監督的命令收到中斷後，若停止行程群組失敗，或停止函式回報成功但群組仍有存活成員，會回報 `configuration restore refused`、exit 1，並嘗試以 KILL 清除存活成員；即使補救成功，也不會進入會改動設定的還原或清理。保留本輪備份、scratch 與診斷中的 `wt-verify-guard.*` 目錄，供人工確認行程已停止後再復原。停止成功時，原有訊號退出碼、容器清理與還原流程維持不變。驗證：`test/unit/verify_realbox_spec.bats` 的 `5.2: failed group stop after real TERM refuses config restore and kills survivors`，`5.2: surviving group after successful stop report refuses config restore`，以及既有 realbox／verify_run 中斷案例。

  realbox 自己的 5.1 assemble／首次初始化／bench、5.2 assemble 與 5.3 decoy create 將 `XDG_DATA_HOME` 指到本輪 scratch／備份目錄的 `data`，刪盒也使用同一路徑。Docker 中固定 distrobox 1.8.2.5 的真實 create／generate-entry 驗證 desktop entry 與 Ubuntu 圖示落在該目錄，清理後隨本輪目錄移除。host `${XDG_DATA_HOME:-~/.local/share}/applications` 與 `icons/distrobox` 保持執行前的內容與 mtime，原本不存在時仍不存在；不以刪除 host 匯出檔案補救。
  PR #228 後盒 HOME 獨立且建盒後固定。5.1 用本輪 scratch 下的 `box-home`；5.2 用備份目錄下的 `box-home`；rootless Docker 的 5.1 與 5.2 改用並列的 `*.box-home`，備份目錄維持 0700，清理時由暫時容器清空本輪確認擁有的盒 HOME；5.3 的 decoy 也用本輪 scratch 下的 `box-home`。user config 連結只落在該 HOME。realbox 在建盒前記錄 host 預設目錄（`~/<盒名>-box`，dev 為 `~/dev-box`）的既有項目；還原時先刪除本輪建立的盒子，再回報 host 預設目錄的清理前／後新增項目數，所有權僅限本輪明確指定的獨立 `box-home`；基準差異與 `created-box` 都不能證明 host 預設目錄內路徑的歸屬。該目錄的所有新增項目（含目錄、檔案、symlink 與 socket）一律保留，stdout 印 `host-state kept-unknown=<新增項目數>`（正常為 `0`），stderr 逐項列出路徑；若數量非零，清理後仍印 `host-state after-cleanup: new=<新增項目數>` 並回非零，保留備份供檢查與重試。5.1、5.2、5.3 共用此規則，本輪獨立 HOME 仍會先清除。5.2.3 缺少 `created-box` 代表本輪未確認盒子所有權（未執行 assemble、失敗且未建出盒子，或尚未確認列表；有嘗試紀錄但沒有本輪記錄的 ID 時，不得因同名盒存在而取得所有權；拒絕刪盒、保留嘗試紀錄並回非零，留給使用者手動處理）；確認仍無所有權時，stdout 會印 `dev-untouched=1` 與 `host-state untouched: new=<新增項目數>`。有 `rootless-home` 標記時，可另印本輪獨立盒 HOME 的 `box-state` 清理狀態行。host 預設目錄不清理；本輪未確認所有權、保留所有盒的說明以 `[INFO]` 寫到 stderr，5.3 的還原也相同；5.2.1 之後由使用者新增的檔案、symlink、目錄與 socket 全部保留，新增項目不視為本輪殘留。自訂盒 HOME（含 `.config/herdr` 下的 socket 目錄）也回報清理前／後是否存在，清理後必須不存在。刪盒或狀態清理失敗會回非零並保留尚未清除的盒 HOME 與備份供重試；`leftover-dirs=0` 代表五個受管檔案原本不存在的完整上層目錄鏈均無殘留，不能單獨證明盒內狀態已清乾淨。產品預設 HOME 與 config 的保存／回報由 3.2 驗。

## M4 host bootstrap

- 自動:乾淨環境跑 install.sh 後 docker 與 distrobox 皆存在;再跑一次為 no-op
  (冪等測試)。
- 人類:全新機器一鍵到「盒子可 assemble」。

## M5 shell 核心(fish + herdr)

- 自動:盒內 fish 為互動 shell,herdr 可在盒內啟動工作階段,工具設定從盒子 HOME 載入。
- 人類:在實機操作 fish 和 herdr,確認兩者的按鍵綁定正常。

## M6-M10 盒內工具(每工具一項)

- 自動:每個工具在盒內可呼叫且基本功能正常的 smoke 測試(例如 rg 能搜尋、
  yazi 能開、lazygit 能起)。
- 人類:抽驗數個 TUI 工具在實機顯示/互動正常。

## M11 host 驅動

- 自動:install-script 冪等 + 移除的可測部分。
- 人類(實機):`nvidia-smi` 有輸出、`virsh list` 可用。

## M12 host 桌面 GUI

- 自動:install-script 冪等 + repo/key 加入與移除對稱的可測部分。
- 人類(實機/顯示):每個 GUI app 可啟動。

## M13 新前端 UX 設計

- 人類:互動原型涵蓋 install / remove / list / doctor 流程;design checkpoint
  通過。

## M14 新前端實作

- 自動:前端四動作(install/remove/list/doctor)端到端 e2e 測試;效能達標量測。
- 人類:實機操作前端主觀順暢。

## M15 CI / 測試完整

- 自動:完整測試金字塔(單元 / 整合 / 系統 / 交付驗收)全綠;conformance 綠。
- 人類:本 acceptance.md 的所有人類項目重跑一遍並全數勾選。

## M16 文件 + 遷移對照

- 人類:依使用文件可完成安裝;與 init_ubuntu 的對照可依循。

## M17 release 2.0.0

- 自動:release 前 CI 全綠;tag 只打在有綠燈完整序列執行的 sha 上(#837、ADR-0019):
  `.agents/script/monitor/full-run.sh --repo <repo> --sha <要打 tag 的 sha> --dispatch`
  回 0 才打 tag。綠燈包含兩架構 full-serial/isolation 各一個成功 job 與實際 checkout
  sha 的成功驗證;workflow success 但必要 job skipped／缺漏／重複或證據查詢失敗均非綠燈(#899)。
  有 release workflow 時,它必須在打 tag 前執行同一個檢查並在非 0 時失敗。
- 人類:全清單通過 + 明確的 RELEASE 同意(唯一需人類同意的 release)。
