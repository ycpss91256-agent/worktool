# 盒子清單格式與 assemble 流程

本文件說明 worktool 的「盒子清單」(box manifest)格式,以及如何從清單
assemble 出共用的 dev 盒。狀態:M2(盒子清單格式 + 最小 assemble)。整體設計與
治理見 [`design.md`](design.md);目錄結構與測試 gate 見
[`structure.md`](structure.md)。

## 決策:直接沿用 distrobox-assemble 原生格式

worktool 的盒子清單**就是一個原生的 distrobox-assemble 檔案**(INI 格式),
不另外發明新格式。理由:

- 研究後重用(research-and-reuse)、不重複(DRY):distrobox 已定義好一套成熟
  的 assemble 清單格式,自訂新格式只會增加維護負擔與轉譯層。
- 相容性:清單可直接餵給 `distrobox assemble create --file <清單>`,不需要任何
  轉換;所有 distrobox-assemble 的鍵(key)天生可用。
- 單一事實來源:盒子的定義只有一份,就是這個清單檔。

## 格式

清單是 INI 檔。**區段標頭(section header)`[名稱]` 就是盒子的名稱**;區段內
以 `鍵=值` 宣告 distrobox-assemble 的欄位。worktool 的共用盒清單放在
[`box/dev.ini`](../box/dev.ini):

```ini
[dev]
image=ubuntu:26.04
additional_packages="ripgrep fzf fish"
additional_flags="--env HERDR_SOCKET_PATH"
init_hooks=rm -f /etc/profile.d/worktool-tmux.sh /etc/fish/conf.d/worktool-tmux.fish
init_hooks=echo <box/herdr-env.sh 的 base64> | base64 -d >/etc/profile.d/worktool-herdr.sh && chmod 0644 /etc/profile.d/worktool-herdr.sh
init_hooks=mkdir -p /etc/fish/conf.d && echo <box/herdr-env.fish 的 base64> | base64 -d >/etc/fish/conf.d/worktool-herdr.fish && chmod 0644 /etc/fish/conf.d/worktool-herdr.fish
```

`additional_packages` 目前三個套件的來歷:`ripgrep fzf` 是 M2 為驗證 assemble 流程
放的最小工具集;`fish` 是 **M3(issue #160)** 加的 —— `just box setup` 預設把
終端指到 `'<repo>/script/box/enter.sh' --distrobox '<distrobox>' --box 'dev'`,#5 的驗收要求「開終端即盒內 fish」。
盒內多工器為釘選版 herdr（ADR-0026）。`just box assemble` 以唯讀方式掛載安裝器，第一次進盒時由 init hook 驗證 SHA-256 並安裝（#1201）。fish 的設定留在 M5。

`additional_flags` 是 **#1129（ADR-0026）** 的盒內 socket 釘定。herdr 的預設 socket
位於 `~/.config/herdr/herdr.sock`。host 的 herdr pane 會匯出
`HERDR_SOCKET_PATH`,`distrobox enter` 又會把呼叫端環境帶進盒內,所以明確以
`--env HERDR_SOCKET_PATH` 設**容器環境變數**,由引擎繼承 assemble 傳入的值。
assemble 依實際盒子 HOME 決定 `HERDR_SOCKET_PATH=<盒子 HOME>/.config/herdr/herdr.sock`
(比照 #361),與 `DBX_CONTAINER_CUSTOM_HOME` 使用同一個解析結果;自訂 `--home` 或已
記錄的 HOME 都跟著變,`XDG_CONFIG_HOME` 改道或 host 的 herdr 設定被共享進盒(#1137)
都不影響:socket 與 `sessions/` 永遠在盒子私有的 HOME 內。路徑只在 assemble 決定,
清單不另寫盒名或 HOME,也不產生第二份清單(ADR 0005)。請經 `just box assemble`
建盒,讓這個環境值一起傳入。
盒內登入 shell 的第二道隔離由 #1132 的 `init_hooks` 安裝。
先清除舊版遺留的 tmux snippets，再把 [`box/herdr-env.sh`](../box/herdr-env.sh) 裝到
`/etc/profile.d/worktool-herdr.sh`，把 [`box/herdr-env.fish`](../box/herdr-env.fish)
裝到 `/etc/fish/conf.d/worktool-herdr.fish`。
`HERDR_SOCKET_PATH` 恰好等於盒子 HOME 下的 `.config/herdr/herdr.sock` 時保留
herdr pane 環境，其餘情況清除匯出的 `HERDR_*`。host 設定檔共享到盒內時也適用同一條規則。
兩個 snippet 以 base64 存在清單中，由 `test/unit/box_herdr_env_spec.bats` 驗證解碼後逐位元組相同。
distrobox-assemble 以 `&&` 依序串接重複的 `init_hooks`。
已建立的盒子沿用建立時傳入的 hooks，須重建才會套用新版清單。
見 [`enter.md`](enter.md)。

### worktool 要求的必要鍵

M2 的 assemble 包裝器(`script/box/assemble.sh`)在動作前會驗證清單,最少需要:

| 欄位 | 說明 | 必要 |
|------|------|------|
| 區段標頭 `[名稱]` | 盒子名稱(distrobox 以標頭當容器名) | 是 |
| `image=` | 盒子的基底映像檔;M2 鎖定 `ubuntu:26.04` | 是(不可為空) |

### 驗證規則(嚴格)

除了「有名稱、有 image」之外,驗證還會強制以下規則,任一不符即以清楚的
`[ERROR]` 快速失敗:

- **單一盒子(single box)**:worktool 只出一個共用的 dev 盒,因此清單**只能有
  一個區段**。宣告多個區段(`[a]`、`[b]`…)會被拒絕(否則「哪個區段的 image
  才算數」是模稜兩可的)。
- **image 必須屬於盒子自己的區段**:`image=` 必須寫在該區段標頭**之後**。出現在
  任何區段標頭**之前**的 `image=`,不屬於這個盒子,會被視為「缺少 image」而拒絕。
- **拒絕純空白值**:`[   ]` 這種只有空白的名稱會被當成缺少盒子名稱;
  `image="   "`、`image='   '`、`image=''` 這種(引號內只有空白或什麼都沒有)
  會被當成空的 image。名稱與 image 值都會先去除前後空白再判斷是否為空。
- **引號規則(單/雙引號一視同仁;只認「成對」)**:distrobox-assemble 會把每一行
  `鍵=值` 寫進暫存檔再以 shell 的 `.` source 進來,也就是**值被當成 shell 指派**
  解讀,因此單引號與雙引號在上游都是有效的引號 —— 反過來說,**沒有結尾、或兩端
  種類不一致的引號,在上游就是 shell 語法錯誤**。worktool 的處理是:先去除整個
  值的前後空白(所以 `image= '   '` 這種引號前有空格的寫法也一樣),接著只要
  **第一個或最後一個字元是引號**(`"` 或 `'`),就要求它必須是**成對的**:兩端是
  **同一種**引號、且**長度至少 2**(也就是真的有開有關);符合,就去掉這**一對**
  外層引號(只剝一層)、再去除一次前後空白,結果為空就走上面的「空 image」拒絕。
  其他任何以引號開頭或結尾的寫法都是**格式錯誤**,一律以清楚的訊息
  `[ERROR] manifest image value has an unbalanced quote: <值> ...` 拒絕、exit 1,
  且完全不呼叫 distrobox:單獨一個引號(`image='` / `image="`)、種類不一致
  (`image='ubuntu:26.04"`)、只有一邊有引號(`image="ubuntu:26.04` /
  `image=ubuntu:26.04"`)都屬此類。理由:上游把值當 shell 指派來 source,這些寫法
  到了 distrobox 只會變成一句難懂的 shell 錯誤,由 worktool 的前置檢查提早、明確地
  擋下更穩健。合法寫法 `image=ubuntu:26.04`、`image="ubuntu:26.04"`、
  `image='ubuntu:26.04'` 三者結果都是 `ubuntu:26.04`;**不在兩端**的引號(值中間)
  一律不處理、原樣保留。

### 常用的 distrobox-assemble 欄位(可用,非必要)

沿用 distrobox 原生語意,常見的還有:

- `additional_packages`:要在盒內安裝的套件(空白分隔、以引號包起)。
- `init_hooks` / `pre_init_hooks`:建立盒子後 / 前執行的指令。
- `additional_flags`:傳給容器管理器的額外旗標。
- `volume`、`exported_apps`、`exported_bins`、`start_now`、`nvidia`、`pull`、
  `root`、`entry` 等。

完整欄位以 distrobox 官方 `distrobox-assemble` 文件為準。M2 的 dev 盒刻意只放
1-2 個工具(ripgrep、fzf)以驗證 assemble 流程;M3 加上 fish 作為自動進盒的
前提。多工器 herdr 由映像提供（見上方「格式」）;完整工具集在 M5-M10 逐步移植
(見 [`design.md`](design.md) 的 milestone 計畫)。

## assemble 流程

`script/box/assemble.sh` 是一層薄而穩健的包裝器,行為如下:

1. **解析清單路徑(只解析一次)**:相對路徑先對目前目錄、再對 repo 根目錄嘗試,
   得到一個**確定的路徑**。這條解析後的路徑會**同時**用於驗證、dry-run 輸出與真正
   的 distrobox 呼叫,三者一致。這避免了「驗證對著解析後的路徑通過,distrobox 卻
   收到另一條(可能不存在)的路徑」——特別是從 repo 以外的目錄執行、又用預設相對
   清單時。從 repo 根目錄執行預設清單時仍是 `box/dev.ini`;從其他目錄則是絕對的
   `${REPO_ROOT}/box/dev.ini`。
2. **驗證清單**(`lib/manifest.sh` 的 `manifest_validate`):清單檔存在、有盒子
   名稱、只有單一區段、且該區段內有非空的 `image=`(詳見上面「驗證規則」);任一
   不符即以清楚的 `[ERROR]` 訊息快速失敗(fail fast)。驗證失敗時**完全不會**呼叫
   distrobox。
3. **組出 distrobox 呼叫**:`distrobox assemble create --file <解析後的清單>`。
4. **執行或試跑**:
   - 一般模式:呼叫 distrobox(需要 PATH 上有 `distrobox`)。
   - 試跑模式(dry-run):把「將要執行的完整指令」印到 **STDOUT**、**不執行**。
     以 `WORKTOOL_DRY_RUN=1` 環境變數或 `--dry-run` 旗標開啟。診斷訊息一律走
     STDERR(沿用 `lib/log.sh`),讓 STDOUT 保持乾淨、機器可讀。輸出採**逐一參數的
     shell 跳脫**(`printf '%q'`),因此含有空白、`;` 或 `$()` 的路徑會被表示成
     單一安全參數,直接複製貼上即可忠實重跑,不會被再次拆分或解讀。
5. **連結 user config 進盒子 HOME**(issue #199,[ADR 0002](adr/0002-box-owns-its-home.md)
   決策 3):distrobox 建立容器**成功之後**才做,試跑模式與 distrobox 建立容器失敗時都不做。詳見下方
   「user config 連結」。

包裝器**絕不在 host 上安裝任何東西、也不需要 root**;副作用只有呼叫 distrobox
(由 distrobox 自己管理容器),以及成功後把盒子 HOME 記進設定檔、在盒子 HOME 裡建
user config 的 symlink(見下兩節)。選項:
`--dry-run`、`--file <manifest>`、`--home <路徑>`、`--help`(`-h`,印 usage 後 exit 0);未知選項以
`assemble.sh: unknown option '<x>' (see --help)` 拒絕、exit 2、什麼都不跑。

### 盒子的 HOME(`--home`,issue #198)

盒子有自己的 HOME(決定見 #196)。distrobox **只在建立容器時**決定 HOME,之後要換只能
刪盒重建,所以:

- **解析順序**(與 `just box setup` 相同):`--home <路徑>`(`user`)> 設定檔裡
  `home.source=user` 的紀錄(`user`)> 預設 `~/<盒名>-box`(`default`;盒名取自清單
  的區段名,dev 盒 = `~/dev-box`)。解析結果印在 stderr:
  `[INFO] box home: /home/me/dev-box (default)`。
- **驗證**(腳本負責):`--home` 必須是絕對路徑、不可含換行、不可是 `/`;結尾的 `/`
  會去掉(distrobox 也這麼做)。不合格是參數錯誤:
  `assemble.sh: --home needs an absolute path, got 'dev-box' (see --help)`、exit 2。
  設定檔裡的 `home` 套用同一組規則(絕對路徑、不可含 CR、不可是 `/`),`home.source`
  必須是 `default|user`,且 `home` 與 `home.source` 必須成對出現;任一不符時 exit 1:
  `[ERROR] <設定檔>: invalid value 'dev-box' for home (expected an absolute path)`、
  `[ERROR] <設定檔>: home.source without home (the two are recorded together)`。
- **交給 distrobox 的方式**:以環境變數 `DBX_CONTAINER_CUSTOM_HOME`(distrobox-create
  文件列出的變數,效果等同 `--home`)傳入,所以 dry-run 印出的指令行維持
  `distrobox assemble create --file <清單>` 不變;這不是包含環境設定的重播指令,
  例如 #472 建盒時的 `SHELL=/usr/bin/fish` 也不會印出。使用者環境裡原本的
  `DBX_CONTAINER_CUSTOM_HOME` 一律被解析結果蓋掉。清單裡若自己寫了
  distrobox-assemble 的 `home=` 鍵(它會蓋過環境變數)則拒絕、exit 1,盒子 HOME
  只由 `--home` 決定。
- **記錄**:distrobox 成功後,把 `home=<路徑>` 與 `home.source=default|user` 寫進
  `~/.config/worktool/config`(與 `just box setup` 同一份檔、同一種
  `key=value` + `key.source` 格式)。寫法經過 `lib/config.sh`:就地改這兩行(重複的
  同名行一併收掉,沒有就附加),其他行逐字保留,`just box setup` 也只改它自己的 key;
  `just box status` 最後一行顯示它。dry-run 不寫。
- **已存在的盒子換 HOME 一律拒絕**:真正執行前向 container manager 查詢同名盒子
  distrobox 建立容器時的 HOME(`<manager> inspect` 讀 distrobox 交給 init 的 `--home` 參數;manager
  與 distrobox 的選法相同:`DBX_CONTAINER_MANAGER`(非空)優先,其次是 distrobox
  設定檔(`distrobox.conf`、`~/.distroboxrc` 等,依 distrobox 的讀取順序,取最後一個
  `container_manager=`;只讀不 source,接受引號與行尾 `# 註解`;讀不成 manager 名稱的
  `container_manager=` 行(空值、命令替換等)一律拒絕、exit 1,不跳過),都沒有時照 distrobox 的順序 podman、
  podman-launcher、docker、lilipod 自動偵測)。盒子是否存在看 `<manager> ps -a`
  的容器名單。與解析結果不同時 exit 1、**什麼都不改**(不呼叫 distrobox、不寫
  設定檔),印出刪盒重建的指令(有給 `--file` 時一併帶上清單的絕對路徑),
  **絕不自動重建**:

```text
[ERROR] box 'dev' already exists with HOME /home/me/dev-box; distrobox sets a box's HOME only when the box is created, so it cannot become /data/dev-box. Nothing was changed.
[ERROR] to use /data/dev-box, remove the box and recreate it (the files under /home/me/dev-box stay on disk):
[ERROR]   distrobox rm dev
[ERROR]   just box assemble --home /data/dev-box
[ERROR] or keep the current HOME: just box assemble --home /home/me/dev-box
```

  沒給 `--home`、而既有的盒子是舊的共用 HOME 盒(HOME 就是 host 的 `~`)時同樣
  被拒絕,重建指令是不帶 `--home` 的 `just box assemble`。HOME 相同時照常往下跑
  (distrobox 自己回報 `dev already exists`,不重建)。manager 不在 PATH 上、或名單
  查詢失敗時無法判斷盒子在不在,盒子存在但讀不到 HOME(inspect 失敗)時也無法比對,
  兩者都 exit 1、什麼都不改(`[ERROR] cannot tell whether box 'dev' already exists:
  ...`)。dry-run 不查 manager。

目前只偵測 rootless Docker，rootless Podman 不在此機制的支援範圍。rootless Docker
將主機使用者映射成盒內 UID 0，distrobox 的登入帳號仍使用主機的
非零 UID。assemble 完成連結後，透過暫時的 Alpine 容器替獨立盒 HOME 內原屬 UID 0
的目錄授予登入 UID 的 ACL。首次建置輔助映像需要網路，以取得 digest 固定的基底映像
與 ACL 套件。後續使用本機映像 ID 啟動無網路的容器。盒 HOME 需要支援 POSIX ACL，
其上層路徑也必須可由盒內帳號穿越。若預設路徑位於只有 host 帳號可穿越的 HOME，
assemble 會在發現上層沒有 other-execute 權限時提示改用 `--home`。assemble 拒絕放寬
既有的限制性 ACL mask。已存在的檔案保留原權限，主機帳號持有的 `0600` 檔案在盒內
仍無法寫入。盒內帳號新建的私有資料可能只能從盒內讀寫或清理。

### user config 連結(issue #199)

盒子有自己的 HOME 之後,盒內的 git 與 gh 找不到 host 的 user config,所以
`script/box/assemble.sh` 在 distrobox 建立容器成功後,以 `lib/link.sh` 把 user config 用
**symlink** 帶進盒子 HOME:

- 每一項是 `<盒子 HOME>/<路徑> -> $HOME/<路徑>` 的**絕對路徑** symlink。distrobox
  會把 host HOME 以原路徑掛進盒內,所以這條連結在盒內也解得開。**不複製、不修改**,
  host 那份是唯一一份。
- 預設清單:`~/.gitconfig`、`~/.gnupg`、`~/.config/gh`。herdr 的預設共享項目見[設定共享](#herdr-設定共享)（#1137）。**預設不連結 `~/.ssh`**(ADR-0026 決策 4、issue #1130):要用的話在狀態檔寫 `link=.ssh` 明確選用。先前版本留下的預設 `.ssh` 連結不會替你刪除,`just box assemble` 與 `just box status` 會提示(`old default link`),要不要留由你決定。
  在 `~/.config/worktool/config`(`$XDG_CONFIG_HOME/worktool/config`)加
  `link=<路徑>`(一行一項,可寫 `~/.aws` 或相對 HOME 的 `.aws`)可以擴充;HOME
  以外的路徑、含 `..` 的路徑會 `[WARN]` 並略過。
- 盒子 HOME 已有同名項目(檔案、目錄、別的 symlink,含失效的 symlink)→
  **不覆蓋**,`[WARN]` 並略過。host 上沒有的來源 → 略過,不建失效連結。
- **只寫在盒子 HOME 之內**:盒子 HOME 本身、或某一項的上層目錄在盒子 HOME 裡
  是 symlink(例如 `.config -> /elsewhere`)或不是目錄 → 不跟隨,`[WARN]` 並略過
  該項,不會經由它把連結建到盒子 HOME 外面。
- 每一項都印 log(stderr):`[INFO] link: <盒子 HOME>/.gitconfig -> $HOME/.gitconfig`、
  `(already linked)`、`not found on the host - skipped` 或上述 `[WARN]`。
  有連結建不起來時 exit 1。
- 盒子 HOME 就是上節 #198 解析、交給 distrobox、記進設定檔的**同一個路徑**
  (`--home`、設定檔的 `home.source=user` 紀錄或預設 `~/<盒名>-box`),所以連結建在
  盒內 `$HOME` 實際指向的目錄,盒內的 git、gh 在 `$HOME/.gitconfig`、
  `$HOME/.config/gh` 就找得到(選用 `link=.ssh` 時 ssh 在 `$HOME/.ssh` 也一樣)。連結在記錄盒子 HOME 之後才建。
- 盒子 HOME 就是 host HOME(`--home ~`)時兩邊共用 HOME,user config 本來就在盒內的
  `$HOME`,所以**不建任何連結**,只印一行
  `[INFO] link: box dev shares the host HOME - user config already in place`。
- 專案目錄不連結:盒內以絕對路徑就讀得到。
- 每一項的狀態由 `just box status` 報告(見 [`enter.md`](enter.md))。

### 用法

使用者介面是 `just box assemble [--dry-run] [--file <manifest>] [--home <路徑>]`(`box` 是盒子
生命週期的 namespace;`just` 是使用者的通用介面,命令模型比照 base
ADR-00000005/10/11,見 [`design.md`](design.md)「決策」)。recipe 只是把參數**原樣**
轉發給 `script/box/assemble.sh`;參數驗證與 `--help` 都在腳本。

```bash
# 試跑:只印出指令,不執行(單元測試就是斷言這個輸出)
just box assemble --dry-run
# -> distrobox assemble create --file box/dev.ini

# 指定其他清單
just box assemble --dry-run --file box/other.ini

# 實際 assemble(需要 host 上有 distrobox)
just box assemble
just box assemble --file box/other.ini

# 指定盒子的 HOME(預設 ~/dev-box;distrobox 建立容器後不可改)
just box assemble --home /data/dev-box

# 說明(由腳本印出)
just box assemble --help
```

底層指令(recipe 呼叫的就是這些;沒有 `just` 時可直接執行):

```bash
./script/box/assemble.sh --dry-run                    # = just box assemble --dry-run
WORKTOOL_DRY_RUN=1 ./script/box/assemble.sh           # 以環境變數試跑,同上
./script/box/assemble.sh                              # = just box assemble
./script/box/assemble.sh --file box/other.ini         # = just box assemble --file box/other.ini
./script/box/assemble.sh --home /data/dev-box         # = just box assemble --home /data/dev-box
```

## 進盒延遲量測(just box bench)

M3(issue #150;issue #162 補第三個指標 `inbox` 與輸入驗證)加入量測工具
`script/box/bench.sh`,使用者介面是 `just box bench [選項]`(recipe 只是把參數**原樣**
轉發給腳本;參數驗證與 `--help` 都在腳本,與 `just box assemble` 同一個模型)。它用
bash 內建的 `EPOCHREALTIME`(微秒精度的 wall clock)計時,**不依賴 hyperfine**、不需要
在 host 上安裝任何東西。

### 用法

```text
bench.sh [--box NAME] [--runs N] [--warmup N] [--max-ms N] [--json] [--shell CMD] [--max-wait N] [-h|--help]
```

| 選項 | 說明 | 預設 |
|------|------|------|
| `--box NAME` | 要進的盒子;只允許 `^[A-Za-z0-9._-]+$`(見下方「輸入驗證」) | `dev` |
| `--runs N` | 每個指標**計入統計**的次數(N >= 1) | `10` |
| `--warmup N` | 每個指標量測前**不計入**的暖身次數(N >= 0;第一次 enter 可能要先啟動停著的容器) | `2` |
| `--max-ms N` | 門檻:**shell 指標的中位數**超過 N ms 即 exit 1(供 gate 使用) | 無門檻 |
| `--json` | 改印**一個** JSON 物件,不印三行文字 | 關 |
| `--shell CMD` | shell 與 inbox 指標要跑的指令(以空白拆成參數);不得含控制字元(見下方「輸入驗證」) | `sh -c :` |
| `--max-wait N` | 量測前最多等幾秒讓主機安靜下來(N >= 1;見下方「安靜主機前置條件」);逾時 exit 3 | `60`;有設 `CI` 時 `120` |
| `-h`, `--help` | 印 usage 後 exit 0 | |

```bash
just box bench                          # dev 盒,每個指標 2 次暖身 + 10 次量測
just box bench --runs 3 --warmup 1      # 快一點
just box bench --max-ms 300             # 當 gate:shell 中位數 > 300 ms 即 exit 1
just box bench --max-wait 30            # 最多等 30 秒安靜,等不到即 exit 3
just box bench --json                   # 一個 JSON 物件
just box bench --shell 'fish -c exit'   # 量另一個 shell 的啟動
just box bench --help                   # 說明(由腳本印出)
# 底層:./script/box/bench.sh [同樣的選項]
```

### 指標的意義

三個指標,依序 **enter、shell、inbox**;每個指標先跑 `--warmup` 次(不記錄),再跑
`--runs` 次(記錄),對記錄到的樣本算 min / median / max(偶數個樣本的中位數取中間
兩個的平均):

#374 起,bench 在暫存的 `XDG_CONFIG_HOME` 中執行真正的 setup,讀取其寫出的
Ghostty 受管 `command`,以 shell 執行該命令再附加各指標的 `-- <payload>`。
受管 command 經 `script/box/enter.sh` wrapper,包含首次啟動檢查與 distrobox
絕對路徑;不再直接量裸 `distrobox enter`。setup 與讀設定的準備工作不計時,
暫存設定隨即清除,使用者設定不變。unit 會比對 setup 寫出的命令與 bench
實際執行的 shell source,不一致即失敗。

| 指標 | 實際執行的指令 | 量的是什麼 |
|------|----------------|------------|
| `enter` | `<受管 command> -- true` | 終端 shell + enter.sh wrapper + distrobox + 容器引擎的一次來回(進盒的固定成本);host 端計時 |
| `shell` | `<受管 command> -- <shell>`(預設 `sh -c :`;system-real gate 用 `fish -c exit`) | 同上再加一個 shell 的啟動,也就是使用者「進盒拿到提示字元」感受到的總延遲;host 端計時 |
| `inbox` | `<受管 command> -- bash -c '<timer>' bench-inbox <shell>` | **只有 shell 的啟動**,在**盒內**計時:`<timer>` 是一行 bash,在盒內讀兩次自己的 `EPOCHREALTIME`、中間跑 `<shell>`(以 `"$@"` 收到、參數邊界不變,stdout 丟棄),把差值(微秒、一個整數)印在 stdout 最後一行、以 `<shell>` 的結束碼結束;bench.sh 解析那個數字,所以 enter 的來回**不在**這個數字裡(shell − inbox 約等於 enter)。timer 印出的不是整數(例如盒內 bash 太舊沒有 `EPOCHREALTIME`)視同量測失敗 |

輸出(STDOUT,機器可讀;診斷一律走 STDERR):

```text
enter: min=<ms> median=<ms> max=<ms> ms
shell: min=<ms> median=<ms> max=<ms> ms
inbox: min=<ms> median=<ms> max=<ms> ms
```

`--json` 時改為恰好一個物件:

```json
{"box":"dev","runs":10,"warmup":2,"shell_cmd":"sh -c :","unit":"ms","enter":{"min":..,"median":..,"max":..},"shell":{"min":..,"median":..,"max":..},"inbox":{"min":..,"median":..,"max":..}}
```

### 安靜主機前置條件(issue #181)

在忙碌主機上量到的 wall-clock 延遲不是證據:同一個 commit 在同一台機器上,曾因負載
不同得到相反的判定(issue #181)。所以 bench.sh 在**第一次量測之前**先確認主機安靜,
量測途中也持續確認;結果因此分成三種(通過、退化、未判定),決議與依據見
`doc/adr/0003-latency-gate-inconclusive.md`。

- **安靜判準**:CPU pressure(PSI)的 `some avg10 <= 2.00`(含 2.00),**連續 5 秒**
  成立(每秒讀一次,t .. t+5 都成立)。PSI 優先讀 bench.sh **自己所在 cgroup v2** 的
  `cpu.pressure`(`/proc/self/cgroup` 的 `0::<路徑>` 對到 `/sys/fs/cgroup<路徑>/cpu.pressure`),
  讀不到才讀 `/proc/pressure/cpu`。另以 engine `inspect --format '{{.State.Pid}}' <box>`
  取得盒子主 PID,解析 `/proc/<pid>/cgroup` 的 `0::<路徑>`,相對於讀取者的
  cgroup namespace 對應 `/sys/fs/cgroup<路徑>/cpu.pressure`;以兩個來源的**較大值**判定。
  loadavg(`/proc/loadavg`)**只記錄、不判定**。
- **最多等待**:`--max-wait` 秒,預設 60;有設 `CI` 環境變數時預設 120
  (`script/test/test.sh` 以 `-e CI` 把它傳進 system-real 的 DinD runner)。逾時 →
  exit 3,STDERR 印
  `[ERROR] host too busy to measure (inconclusive): <PSI 路徑> some avg10=<值> for <n>s; loadavg=<值>; re-run when idle`,
  STDOUT 什麼都不印,distrobox 一次都沒被呼叫。
- **量測途中**:每一次執行(暖身也算、失敗的那一次也算)的**前後**都讀取並**記錄** PSI
  (每個邊界在 STDERR 為每個可讀來源各印一行 `[INFO] psi <before|after> <指標> run <k>: <PSI 路徑> some avg10=<值>`,
  STDOUT 不變);任何一次超標(精確比較、不截斷小數:`2.001` 算超標),
  **整批作廢** → exit 3,STDERR 印
  `[ERROR] host too busy mid-run (inconclusive): <PSI 路徑> some avg10=<值> <before|after> <指標> run <k>; loadavg=<值>; batch void, re-run when idle`,
  不印任何指標行、不判 `--max-ms`;同一次執行本身失敗時也是 exit 3、不是 1。讀不到
  數值時 `<值>` 印 `?`。**不刪慢樣本**、不重試到通過(會放過真實退化)。
- **cgroup 的盲點**:盒內行程跑在盒子的 cgroup,並非 bench 自身的 cgroup;只檢查
  bench 的 PSI 會漏掉盒內任務的 CPU 排隊。#491 補上盒子來源,前置等待與執行前後
  都比較兩者,理由見 ADR 0003。不刪樣本、不加重試。
- **冷啟動查找**:開始時盒子尚未啟動而解析不到來源,每次執行前(含暖身)重新解析,
  直到成功;從成功的該次起,每個 PSI 邊界都納入盒子來源並記錄路徑與數值。
  這不重試量測,前置等待規則不變。
- **盒子 PSI 讀不到**:整批仍無法解析 PID 或 cgroup、壓力檔讀不到或沒有合法數值時,
  警告 `box cgroup PSI unreadable (<路徑或 unresolved>) - box cgroup check skipped`,
  仍保留 bench 自身來源的判定;已解析的壓力檔在量測途中讀不到也逐次警告。
  結尾以 `box cgroup PSI not checked at: before enter run 1; after enter run 1`
  格式列出所有缺少盒子讀值的執行前後邊界(含暖身),不宣稱盒子全程安靜。
- **證據**:安靜後印 `[INFO] host quiet: <PSI 路徑> some avg10=<值> <= 2.00 for 5s; loadavg=<值>`,
  量完為每個全程可讀的來源各印 `[INFO] host stayed quiet: <PSI 路徑> some avg10 peak=<整批最高值> over every run; loadavg=<值>`。
- **沒有 PSI**:bench 的兩個候選來源與盒子 PSI 都讀不到(核心沒開 PSI,或檔案裡沒有可解析的 `some avg10`)時,
  印 `[WARN] no CPU pressure (PSI) readable (...) - quiet-host check skipped, measuring anyway; loadavg=<值>`
  並**照常量測、照常判定**——說出來、不假裝檢查過,也不無止境地等下去。
- **測試專用**:環境變數 `BENCH_PSI_FILE` 取代上述查找,直接讀指定檔案(`--help` 標為
  tests only);`BENCH_BOX_PSI_FILE` 則取代盒子 PSI 查找。單元測試以假 PSI 檔與假
  `sleep` 驅動等待。

CI 與實機同一套規則、同一個入口:CI 上的 3 一樣讓 job 失敗,不因 runner 忙而跳過 gate;
300 ms 門檻不變。

### 輸入驗證(`--json` 永遠是合法 JSON)

物件裡只有兩個字串(`box`、`shell_cmd`),bench.sh 不寫完整的 JSON 跳脫器,而是在
**任何東西執行之前**把會讓物件壞掉的值擋掉(整條指令列先解析完才動作,與未知選項
同一個時機;distrobox 一次都不會被呼叫):

| 選項 | 規則 | 違反時 |
|------|------|--------|
| `--box` | 必須符合 `^[A-Za-z0-9._-]+$`(字母、數字、`.`、`_`、`-`;不可為空) | `bench.sh: invalid --box <值>: only letters, digits, '.', '_' and '-' are allowed (see --help)`,exit 2 |
| `--shell` | 不得含控制字元(換行、tab、ESC 等;不可為空);反斜線與雙引號**合法**,會在 `shell_cmd` 裡跳脫成 `\\` 與 `\"` | `bench.sh: invalid --shell <值>: control characters are not allowed (see --help)`,exit 2 |

訊息裡的 `<值>` 以 `printf %q` 引用,所以就算值裡有換行,錯誤訊息仍是 STDERR 上的
**一行**。

結束碼:`0` 量測有效且完成(且未超過 `--max-ms`);`1` 量測失敗(任一指標任一次 enter 非零結束,
或 inbox 的 timer 印出的不是整數;失敗的 enter 沒有值得報告的延遲,立即中止、不印統計)
或 shell 中位數超過 `--max-ms`(統計仍會印出,原因印在 STDERR;`--max-ms` **只看
shell**,enter 與 inbox 只報告不判定);`2` 用法錯誤(未知選項以
`bench.sh: unknown option '<x>' (see --help)` 拒絕,整條指令列先解析完才動作,
所以 `--help --bogus` 也是 exit 2、什麼都不跑;`--runs 0`、`--warmup -1`、
`--max-ms abc`、`--max-wait 0`、以及上表的 `--box` / `--shell` 違規同樣 exit 2);
`3` **未判定(inconclusive)**:主機在 `--max-wait` 內沒有安靜下來,或量測途中壓力
超標(見上方「安靜主機前置條件」;不給通過也不給退化、不印指標行);`127` PATH 上
沒有 distrobox。

### 達標由 system-real gate 強制,runtime 決策不在這裡

這支工具**只量測、只在 `--max-ms` 明確給定時才判定**;本工具是 issue #22 從中拆出來
的量測部分,換不換容器 runtime(runc / crun)的決策留在 #22(結論:CI 實測約 88 ms,
維持 docker + 預設 runc)。「進盒 ≤ 300 ms」的達標**由系統層 real-engine 組強制**
(issue #23;見下方「測試對應」):`test/system/real_engine_spec.bats` 對 DinD 內建出
的真實 dev 盒實跑 `bench.sh --box dev --runs 5 --warmup 2 --shell 'fish -c exit'
--max-ms 300`(門檻只寫在該 spec 的 `ENTER_MAX_MS` 一處;shell 指標自 M3 issue #160
起以盒內 **fish** 為準 —— 使用者實際拿到的 shell,而不是 `sh`),斷言 exit 0、三行
指標存在(`inbox` 那行只有 timer 真的在盒內跑過並印出整數才會出現)、且印出
`within --max-ms 300` 的判定行,並把數字印進 TAP log 當證據;另以 `--max-ms 1` 的
負向案例要求 exit 1 與 `exceeds --max-ms 1` 訊息,證明 gate 會咬。實機數字則進人類
清單(#22)。

## herdr 設定共享

- worktool 將使用者已安裝在 host `~/.config/herdr/` 的 `config.toml`、`status.sh`、`lib_stat.sh`、`shell/`、`plugins/` 逐項連結到盒 HOME。來源不存在就略過。已安裝的 `herdr_setting` 由使用者管理。
- 盒 HOME 的 `.config/herdr` 是實體目錄，存放 socket、`sessions/` 與 plugin 登錄資料。盒內可用 `herdr plugin link` 登錄共享目錄裡的插件。herdr 0.9.5 的 machine catalog 位於盒 HOME 的 `.local/state/herdr/client/endpoints.json`。`link=` 指定共享清單以外的 `.config/herdr` 項目、`.local/state/herdr` 項目或這兩個目錄的上層時，會警告並略過。assemble 遇到舊盒 HOME 的這些路徑已有不安全的連結會拒絕執行，並指出需處理的路徑。使用 `--home ~` 時沿用共用 HOME 的規則。
- #1187 在使用隨附清單建立獨立 HOME 的 dev box 時，遮蔽 host `~/.config/herdr` 的原路徑與 `/run/host` 下的路徑。建立時存在且通過來源檢查的五個設定項目以 bind mount 提供，盒 HOME 裡的逐項連結仍指向原路徑。首次建立時，如果 host 尚無該目錄，assemble 會以呼叫者身分建立空目錄作為掛載點。既有盒子需重建才會取得掛載。新增頂層設定項目或更換來源 symlink 的目標後需重建。原地修改檔案及共享目錄內的變更可直接讀取。若用重新命名取代已掛載的單一檔案，須重啟盒子。
- 使用隨附清單組裝獨立 HOME 盒子時，assemble 接受預設的 `$HOME/.config`，也接受其 `herdr` 項目以絕對路徑直接連到 `$HOME/.config/herdr` 的設定根目錄。realbox 5.1 與 5.4 內層的 5.1 用這個別名隔離 worktool 狀態寫入，沿用相同的 Herdr 遮蔽掛載。其他設定根目錄會在呼叫 Distrobox 前被拒絕，避免盒內存取未被遮蔽的 host Herdr 執行期路徑。
- 若五個來源項目或共享目錄內的 symlink 無法解析、連結鏈經過 host HOME 以外或連到 herdr 執行期狀態，assemble 會對整項發出警告並跳過，`just box status` 會顯示 `unsafe herdr source`。把來源與各段連結目標放在 host HOME 內、修好連結後重建盒子，以重新選取可掛載的項目。既有連結由使用者處理。
- 盒內 sh／Bash 的登入設定讀取 `~/.config/herdr/shell/herdr-machine.bash`，fish 啟動時讀取同目錄的 `herdr-machine.fish`；檔案需可讀，且語法需與載入它的 shell 相容。既有盒子的啟動 hook 在重建後更新。

## 盒內 ssh 預設:拒絕解析到 host 的目標(issue #1130,ADR-0026 決策 3、4、5)

盒預設不連結 host 的 `~/.ssh`(見上節),使用者在盒內自建專用金鑰連遠端與 GitHub。`box/dev.ini` 的 init hook 在首次啟動時安裝預設 ssh 設定,盡力讓盒內 ssh 不連回 host:

- **內容**:`box/ssh-host-guard.conf` 安裝為 `/etc/ssh/ssh_config.d/00-worktool-host-guard.conf`,用 `Match exec "/usr/local/libexec/worktool/ssh-host-guard match %h"` 判斷目標,符合時 `ProxyCommand` 走 `ssh-host-guard refuse`,以訊息說明原因後失敗。`box/ssh-host-guard.sh` 安裝為該 libexec 路徑。
- **判斷**:目標是 loopback(`127.0.0.0/8`、`::1`、`0.0.0.0`)、本機任一網卡的位址(盒與 host 共用網路,所以包含 host 的所有 IP),或本機主機名,或解析結果含上述任一位址,就拒絕。解析不到的名稱不處理(交給 ssh 自己報錯);一般遠端不受影響。`herdr --remote`、`herdr machine` 走 ssh,同樣受限,所以 `herdr --remote localhost`、`ssh://127.0.0.1` 與 host 主機名預設都會失敗。
- **這是約定,不是保證**:`ssh -F /dev/null`、使用者自己的 `~/.ssh/config`(先於系統設定生效)、使用者蓄意放進盒內的 host 已授權金鑰,都能繞過;本專案不聲稱防繞過(ADR-0026 決策 5 的保證邊界)。`known_hosts` 與 herdr machine 目錄只在盒 HOME。
- **測試**:`test/unit/ssh_host_guard_spec.bats`(判斷案例、drop-in 內容、manifest 安裝 hook、文件),只驗預設設定。system-real 使用產品 manifest 初始化盒子,確認預設 ssh 拒絕解析到 host loopback 的別名。

## herdr 映像層與版本升級(issue #1126,ADR-0026 決策 3)

herdr 沒有 apt 套件,所以不在 `additional_packages` 裡(清單屬 #1128)。預設 `just box assemble` 與共用這條路徑的 realbox 在第一次進盒時安裝釘選的二進位檔。

- **預設盒初始化**:Worktool 將 checkout 的 `box/` 唯讀掛載至 `/usr/local/share/worktool/herdr`。盒子存在期間須保留這個 checkout 路徑，以便容器重新啟動時掛載。首次進盒時，init hook 依盒內的 dpkg 架構呼叫安裝器，驗證並安裝成功後才寫入 `/usr/local/libexec/worktool/herdr-init-done`。有此標記便跳過安裝，已成功安裝的盒子須重建才會採用新 pin。
- **失敗與重試**:離線、下載失敗或 SHA-256 不符時，預設盒不會裝入 herdr，也不會寫入完成標記。初始化回報錯誤，之後每次嘗試進盒都會重新執行安裝。直接呼叫原生 distrobox assemble 時，若無安裝器掛載，init hook 會在 stderr 顯示警告並跳過安裝，盒子仍可繼續初始化。

- **單一記錄處**:`box/herdr.pins` 記 `HERDR_VERSION`(目前 0.9.5)、`HERDR_SHA256_AMD64`、`HERDR_SHA256_ARM64`(上游 release 資產 `herdr-linux-x86_64`、`herdr-linux-aarch64` 的 sha256)。
- **測試映像建置**:`dockerfile/Dockerfile.box` 只供 system-real runner 在巢狀 daemon 中準備測試盒映像。它依 `TARGETARCH` 使用同一個 `box/herdr-install.sh`，在 `BASE_IMAGE` 上疊加驗證過的 herdr。映像建置時的 `http_proxy` build arg 照常生效（ADR-0023）。安裝器以 curl 下載二進位檔，核對 SHA-256 後才安裝。pin 格式不合法、下載失敗或雜湊不符都會回報錯誤（ADR-0007）。`herdr-install.sh --check` 只驗證釘選檔。
- **安裝位置**:真正的二進位在 `/usr/local/libexec/worktool/herdr`(root 擁有、模式 0555),`/usr/local/bin/herdr` 是 `box/herdr-wrapper.sh`。wrapper 拒絕 `herdr update`(含 `--session`/`--machine`/`--remote` 之後的寫法)與 `herdr channel set`,結束碼 2 並指向本節;其餘指令原樣 exec 真正的二進位。herdr 的背景檢查只會通知有新版(「waiting for explicit install」),從不自行安裝;二進位唯讀且屬 root,也無法自我替換。通知本身(`[update] version_check`)屬使用者的 herdr 設定,不在映像層處理。
- **測試**:`test/unit/herdr_supply_spec.bats`(釘選檔格式、缺漏與不符即失敗、wrapper、Dockerfile)、`test/unit/system_real_entry_spec.bats`(`_bake_herdr_image`)、`test/system/real_engine_spec.bats`(`distrobox enter dev -- herdr --version` 印釘選版本、`herdr update` 被拒絕)。system-real gate 的巢狀 daemon 內,entry 以同一個 tag 重建 box 映像並疊上 herdr 層。

### herdr 版本升級

1. 到 https://github.com/herdrdev/herdr/releases 確認新的 stable 版本(例如 0.9.6)。
2. 把 `box/herdr.pins` 的 `HERDR_VERSION` 改成新版;兩個雜湊改成該 release 兩個 linux 資產的 sha256(`gh release view vX.Y.Z -R herdrdev/herdr --json assets` 的 `digest`,或自行下載後 `sha256sum`)。
3. `just test unit test/unit/herdr_supply_spec.bats` 確認格式;PR 內的 system-real 會真的建映像並印出版本。
4. 其他地方不寫版本號(文件以 `box/herdr.pins` 為準),所以一個 PR 改一個檔案即可。

## 測試對應

四層測試金字塔見 [`design.md`](design.md)「測試策略」。M2 四層**全部落地**,每一
層都是 CI 的必要 gate;下面逐層寫明**驗證什麼**與**延後什麼**。系統層分成**兩組**:
shim 組(建立請求正確性,快)與 real-engine 組(真正可用的 dev 盒,docker-in-docker,
慢);「可用的盒子」由 real-engine 組**真的驗證**(2026-09-16 人類決策採 DinD,見
issue #129),不再延後到 M5。

- 單元(`test/unit/manifest_spec.bats`、`test/unit/assemble_spec.bats`):
  - **驗證什麼**:清單驗證(有效通過,含不加引號 / 雙引號 / 單引號三種合法寫法都
    得到同一個 image 值;缺 image / 缺名稱 / 檔案不存在 / 純空白名稱 /
    雙引號或單引號內純空白或全空的 image(含引號前有空格)/ 引號不成對(單獨一個
    引號、種類不一致、只有一邊)以 `unbalanced quote` 訊息拒絕 / image 出現在
    區段之前 / 多區段,皆以正確訊息失敗)與指令組裝
    (dry-run 印出正確的 `distrobox assemble create --file ...`,且不執行;從 repo
    以外執行時輸出解析後的絕對路徑;含空白與 shell 特殊字元的路徑經跳脫後可還原成
    單一參數)。純 bash、完全可 mock。M3 加 `test/unit/bench_spec.bats`:以一支
    **假 `distrobox`**(記錄每次呼叫的參數、可注入固定或逐次不同的延遲、可分別對
    enter / shell / inbox 注入失敗;對 inbox 的 timer 呼叫不真的跑 timer,而是印出
    被告知要睡的微秒數,或以 `FAKE_DBX_INBOX_OUT` 注入任意輸出)
    驗證 `bench.sh` 的參數形狀(`enter <box> -- true` / `enter <box> -- sh -c :` /
    `enter <box> -- bash -c <timer> bench-inbox sh -c :`,timer 是**一個**參數、讀兩次
    `EPOCHREALTIME`、以 `"$@"` 跑 shell)、暖身與量測次數、min <= median <= max 且暖身
    不計入、inbox 的數字是盒內印出的值而非 host 來回(偶數樣本中位數可**精確**斷言)、
    `--max-ms` 的通過/失敗結束碼且不看 inbox、`--json` 形狀(以文法斷言整個物件、
    反斜線與雙引號的跳脫)、`--box` / `--shell` 的輸入驗證(`a"b`、含換行的 shell 等
    exit 2 且什麼都沒呼叫)、enter 全過之後 shell 或 inbox 失敗、timer 印非整數、
    `--help`、未知選項 exit 2 且什麼都沒呼叫;issue #181 再以假 PSI 檔
    (`BENCH_PSI_FILE`)與假 `sleep`(每次呼叫計為一秒、可逐次改寫 PSI)驗證安靜主機
    前置條件:安靜即量、忙到 `--max-wait` 用完 exit 3 且 distrobox 一次都沒呼叫、
    安靜秒數必須連續、幾秒後變安靜就量、量測途中 PSI 超標整批作廢 exit 3、讀不到 PSI
    時警告並照常量測、PSI 來源的優先順序(cgroup v2 → `/proc/pressure/cpu`)、
    `--max-wait` 的預設(60 / CI 120)與輸入驗證;
    `test/unit/justfile_spec.bats` 另證明 `just box bench --runs 3` 原樣轉發。
    M3(issue #198)在 `assemble_spec.bats` 加盒子 HOME:預設 `~/<盒名>-box`(盒名
    取自清單)、`--home` / `--home=` 為 `user`、結尾 `/` 去掉、設定檔的 user 紀錄
    優先於預設而 default 紀錄會重新推導;缺參數 / 相對路徑 / 空字串 / `/` / 含換行
    皆 exit 2 且什麼都不跑;設定檔裡壞掉的 `home` 與清單自帶 `home=` 皆 exit 1;
    dry-run 的 STDOUT 指令行不變、不寫設定檔。#361 再驗證自訂 HOME(含空白)
    的 create 環境帶 `HERDR_SOCKET_PATH=<盒子 HOME>/.config/herdr/herdr.sock`,覆蓋 host
    傳入的值（#1129）；清單只宣告 `--env HERDR_SOCKET_PATH`。
  - **不證明什麼**:distrobox 是否真的會被呼叫、以及它如何解讀清單 —— 那是整合層與
    系統層的事;bench 的數字是否真實 —— 那是 real-engine 組的事。
- 整合(`test/integration/assemble_spec.bats`):
  - **驗證什麼**:把一支 **mock `distrobox`** 放到 PATH(**逐一參數**、每行一個地
    記錄自己被呼叫的參數),以真實(非 dry-run)模式跑包裝器,斷言它確實以
    `assemble create --file <解析後的清單>` 呼叫 distrobox;另外斷言「從 repo 以外
    執行會傳入解析後的絕對路徑」以及「清單無效時(缺 image、image 引號不成對)
    完全不呼叫 distrobox 且以非零結束」。證明包裝器到 distrobox 的接線。
    M3(issue #198)再加一支假 `docker`(`inspect` 回答既有盒子由 distrobox 建立容器時的
    `--home`):盒子 HOME 以 `DBX_CONTAINER_CUSTOM_HOME` 交給 distrobox(argv 不變、
    環境裡原有的值被蓋掉)、成功後記進設定檔且保留其他行、distrobox 失敗不記;既有
    盒子 HOME 不同(含沒給 `--home` 的舊盒)時 exit 1、印刪盒重建指令、不呼叫
    distrobox、設定檔不變;HOME 相同時照常執行;dry-run 不查 manager。
  - **不證明什麼**:真正的 distrobox 會怎麼解析清單(mock 不解析),更不證明盒子
    能建出來。
- 整合,**ghostty 組**(`test/integration/ghostty_config_spec.bats`,M3 issue
  #172):ghostty 只在 Ubuntu 26.04(resolute)的官方庫裡,所以這一組跑在自己的
  映像 `dockerfile/Dockerfile.ghostty`(ubuntu:26.04 + ghostty + 同一份 bats);
  `just test integration` 會**兩組都跑**(先預設組、再 ghostty 組),每組各自適用
  同一套 tier 規則(必備 spec 存在且非空、至少跑一個 case、不得 skip)。
  - **驗證什麼**:`just box setup` 寫出的受管區塊交給**真的 ghostty** ——
    `ghostty +validate-config --config-file=<該檔>` 接受它(marker 行對 ghostty
    是 `#` 註解),`ghostty +show-config`(沒有 `--config-file`,只能靠
    `XDG_CONFIG_HOME`)解析出的**生效** `command` 恰為
    `'<repo>/script/box/enter.sh' --distrobox '<distrobox 絕對路徑>' --box 'dev'`（直接進盒，#179）、`--box work`
    換成該盒名。另有兩個對照案例證明斷言不是
    恆真:`--auto-enter no` 之後那個 command 不再存在,以及亂鍵設定被
    `+validate-config` 以 `unknown field` 拒絕。
  - **不證明什麼**:視窗真的開得起來、真的進得了盒 —— 那是 real-engine 組的
    ghostty 鏈案例(需要顯示器與真引擎)。
- 系統,**shim 組**(`test/system/real_assemble_spec.bats`):在測試映像內執行
  **真正的、鎖定版本的 distrobox**(`dockerfile/Dockerfile.test` 固定 `1.8.2.5`,
  建置時驗證 tarball 的 sha256),容器管理器則換成一支**假的 `docker`**
  (`test/system/fixture/fake_container_manager.sh`,以
  `DBX_CONTAINER_MANAGER=docker` 選用、symlink 到 PATH 最前面):它回答 distrobox
  實際會發出的探測(`ps` / `inspect` / `pull` / `create`)、**逐一參數**
  (NUL 分隔,非 `$*`)記錄每一次呼叫、遇到不支援的子指令一律以非零失敗(不是
  一律 exit 0),並可用 `FAKE_CM_FAIL_CREATE=1` 注入 `create` 失敗。**不需要
  docker-in-docker**,快。
  - **驗證什麼**:以真實(非 dry-run)模式跑包裝器,斷言**真正抵達容器管理器的
    create 請求**帶有容器名 `dev`、映像 `ubuntu:26.04`(緊接在
    `--entrypoint /usr/bin/entrypoint` 之後),且清單的 `additional_packages`
    (`ripgrep fzf fish`)被 distrobox 交給盒內 entrypoint(distrobox-init)的
    `--additional-packages`(位於映像之後、恰好一次);`pull` 請求的映像同為
    `ubuntu:26.04` 且發生在 create 之前;上游自己的
    `distrobox assemble create --dry-run --file box/dev.ini` 解析出名稱/映像正確
    的 create 指令;管理器 `create` 失敗時包裝器以非零結束、失敗訊息來自上游。
    一句話:**清單被真實 distrobox 1.8.2.5 解析成預期的 create 請求**。
  - **不證明什麼**:映像真的拉得下來、套件真的裝進盒(distrobox-init 在這裡從未
    執行,沒有任何容器被啟動)、盒子可用。這些交給下面的 real-engine 組。
  - gate:`just test system`(CI `lint-system-acceptance` leg 的 system 步驟,必要;底層
    `./script/test/test.sh --system`)。
    `script/test/test.sh` 對每一層 bats gate 都要求「至少跑了一個案例、無失敗、無
    `skip`」,並在 `_required_specs` 明列該層的**必要 spec**,bats 跑之前逐檔確認
    存在且至少一個案例:必要 spec 被刪、被清空、被 skip 都**不會**因同層還有別的
    spec 而被當成綠燈(`test/unit/ci_gate_spec.bats` 以刪檔/空檔負向案例證明)。
- 系統,**real-engine 組**(`test/system/real_engine_spec.bats`):以**真正的
  docker 引擎**證明 M2 的「可用 dev 盒」承諾。做法是 **docker-in-docker**
  (2026-09-16 人類決策;三種做法的研究與比較見 issue #129):一個專用的系統測試
  runner 映像 `dockerfile/Dockerfile.system-real`,基底自 M3 issue #172 起從官方
  `docker:29.8.0-dind`(alpine)**改為 `ubuntu:26.04`**(ghostty 鏈案例需要真的
  ghostty 與無頭 X,而 ghostty 只有 26.04 有)。引擎與 dind 啟動機制**仍來自同一個
  鎖定的 `docker:29.8.0-dind`**:`/usr/local/bin`(dockerd、containerd、runc、
  docker CLI、`dockerd-entrypoint.sh`、`dind`,都是靜態 Go binary 或 POSIX shell)、
  `/usr/local/sbin/.iptables-legacy`(指向 `/usr/sbin` 的符號連結,由 ubuntu 的
  iptables 套件補齊)與 `/usr/local/libexec/docker/cli-plugins`(buildx / compose)
  全部 COPY 進來,所以巢狀 daemon 的**啟動方式沒有改變**;再加上 bash、bats 1.14.0
  (+ bats-support v0.3.0 / bats-assert v2.1.0)、ghostty + Xvfb + xauth + dbus-x11,
  與**同一份**鎖定的 distrobox 1.8.2.5(同一個 tarball、同一個 sha256、同一個上游
  安裝器)。

  **真正鎖定的是哪些**:`docker:29.8.0-dind`(tag)、distrobox 1.8.2.5
  (tarball + sha256 + 上游安裝器)、bats 1.14.0 與 bats-support v0.3.0 /
  bats-assert v2.1.0(git tag)、以及 `alpine:3.24` / `ubuntu:26.04` 這兩個基底的
  **tag**(tag 不是 digest,同一個 tag 的內容會隨上游 rebuild 變動)。
  **沒有鎖定的**:apt 裝進來的一切 —— ghostty、bash、iptables、Xvfb、
  `bsdextrautils` 等,全部拿 archive 當下的版本,沒有寫 `=<version>`。斷言只釘
  形狀(例如 ghostty 的 `major.minor`),所以 archive 更新不會立刻紅,但**這個
  映像不是逐位元可重現的**。

  這是**改基底,不是把整個 dind 映像搬過來**,而且它讓這個 gate 的語意變了,必須
  說清楚:

  - **host 側不再是 Alpine**。real-engine 組跑 worktool / distrobox host 端腳本的
    那一層,從 Alpine + busybox 換成 Ubuntu + GNU userland。**這個 gate 因此不再
    涵蓋 Alpine host 相容性**,而且較完整的 GNU userland可能**掩蓋**「少了某個
    工具」的問題 —— 這次就踩到一個實例:`distrobox-enter` 要用 `rev`,busybox
    內建、Debian/Ubuntu 拆進 `bsdextrautils`,必須點名安裝。換句話說:gate 變**寬**
    了,不是等價替換。worktool 交付的目標平台本來就是 Ubuntu(見 `design.md`),
    所以這個取捨是刻意的,但它不應該被說成「一樣」。
  - **沒有搬過來的東西**:dind 映像的 `dockremap` 使用者/群組與
    `/etc/subuid` / `/etc/subgid`。它們只服務 rootless dockerd 與 userns-remap;
    `script/test/system-real-entry.sh` 的 preflight 本來就要求 root,這裡的巢狀
    daemon 一律 rootful,所以**不在本 runner 的契約內**。真要驗 rootless 是另一
    個 issue 的事。
  - **ghostty(以及其他 apt 套件)沒有釘版本**:見上面「真正鎖定的是哪些」。
    ghostty 拿的是 26.04 archive 當下的版本(撰寫時 `1.3.0~us1-0ubuntu1.1`),
    斷言只釘 `major.minor` 形狀,所以**版本會漂移**;要完全可重現得改成釘
    `=<version>` 並自行承擔套件被移出 archive 的風險。
  - **iptables 的 legacy fallback 沒有獨立測試**:entrypoint 會先試現行
    `iptables`、失敗才退回 legacy。兩架構 CI 的真 dockerd 都成功啟動,證明目前的
    選擇可用,但沒有案例強制走 legacy 那條路。
  runner 以 `docker run --rm --privileged` 啟動(巢狀 dockerd 需要;**這是唯一
  使用 `--privileged` 的地方**),入口 `script/test/system-real-entry.sh` 在容器內
  背景啟動一個獨立的 dockerd(沿用 dind 映像自己的 `dockerd-entrypoint.sh`:
  cgroup v2 巢狀、`mount --make-rshared /`、tmpfs `/tmp`),有界等待 `docker info`
  就緒(逾時即帶著 daemon 日誌大聲失敗),再經 `test.sh --ci-system-real` 跑這支
  spec;結束時盡力 `distrobox rm -f dev` 並停掉 dockerd。測試建立的每個容器/映像/
  volume(`dev` 盒、`ubuntu:26.04`、盒子的 volume)都住在巢狀 daemon 裡(其
  `/var/lib/docker` 是 dind 映像宣告的匿名 volume),隨 runner 一起被 `--rm` 銷毀:
  **host 的 docker daemon 從頭到尾看不到 dev 盒、host 不安裝任何東西**。精確地說,
  本機只在本輪使用 `worktool-system-real:run-<uuid>`。結束時移除映像和專屬 builder 的快取。CI 載入的預建映像由 CI 管理。
  - **CI 的 apt 來源(issue #843)**:CI 的 amd64 腿設 `WORKTOOL_APT_MIRROR`
    (GitHub ubuntu runner 自己用的 `http://azure.archive.ubuntu.com/ubuntu/`;
    arm 腿為空),`test.sh` 以 `-e WORKTOOL_APT_MIRROR` 傳進 runner。設了它時,
    entry 在 dockerd 就緒後於巢狀 daemon 內以真正的 `ubuntu:26.04` 為底、**以同一
    個 tag** 重建 box 映像,差別只有 `script/test/apt-mirror.sh` 把
    `ubuntu.sources` 每一個 `URIs:` 改成
    `mirror+file:/etc/apt/worktool-mirrors.list`,並開 `Acquire::Retries`。清單以
    該鏡像為 `priority:1`,再依 sources 檔原有 URIs 的順序去重加入備援來源
    (amd64 為 archive 再 security;有設定鏡像的 arm root 則為 ports)。apt 對單一
    檔案下載失敗時依 priority 改向下一個來源取,仍以索引 hash 核對;全部來源失敗
    仍讓安裝失敗(#885、[ADR-0022](adr/0022-isolation-image-cache-and-apt-source-fallback.md))。鎖定版 distrobox 在映像已存在時不 pull(manifest 沒有
    `pull=`),所以 assemble、manifest、`image=ubuntu:26.04` 與 distrobox-init
    首次啟動的完整 apt 安裝(case 5 驗的進度行與 host log)都不變,**只有套件從哪
    裡下載不同**;因此不把套件預先烤進映像(那會跳過受測的安裝路徑)。未設時(本機、
    arm 腿)完全不動。`Dockerfile.ghostty` / `Dockerfile.system-real` 以同名
    build arg `APT_MIRROR`(預設空)套用同一支腳本。
  - **CI 保存 box 下載的套件(issue #847)**:CI 兩個架構都設 `WORKTOOL_APT_CACHE_DIR`
    (actions/cache 還原的目錄),`test.sh` 把它掛到 runner 的 `/var/cache/worktool-apt`
    並以 `WORKTOOL_APT_ARCHIVES` 告訴 entry;entry 同樣以同一個 tag 重建 box 映像,
    `apt-mirror.sh --archives /run/host/var/cache/worktool-apt/` 只多寫一行
    `Dir::Cache::Archives`(distrobox 把 runner 的 `/` 掛在 box 的 `/run/host`)。
    distrobox-init 照樣跑 `apt-get update` 與完整的 `apt-get install`,apt 以索引的
    版本與 hash 核對目錄裡的 `.deb`,相符的不下載、不符的照常下載,**受測的安裝路徑不變**。
    只有 main push 修剪(每個套件與架構留最新版本,`lib/apt_cache.sh`)並寫回 cache。
  - **驗證什麼**:(a) 前置:runner 內真的有活著的引擎(`docker info`)、跑的是
    鎖定版 distrobox、巢狀 daemon 起初沒有 `dev`;(b) 以真實(非 dry-run)模式、
    `DBX_CONTAINER_MANAGER=docker`、**交付的** `box/dev.ini` 跑
    `script/box/assemble.sh`:exit 0、印出上游的 `Distrobox 'dev' successfully
    created.`、`docker ps -a` 恰好列出一個 `dev`,且它由 `ubuntu:26.04` 建出、帶
    `manager=distrobox` 標籤;(c) 盒子可用:`distrobox enter dev -- rg --version`
    印出 `ripgrep <版本>`(第一次 enter 會啟動容器並執行 distrobox-init:apt 安裝
    distrobox 依賴與 `ripgrep fzf fish`,約 2 分鐘)、`distrobox enter dev --
    fzf --version` 印出版本,容器狀態為 `running`;M3(issue #160)再加 `distrobox enter dev --
    fish --version` 印出 `fish, version <版本>`,兩個版本都印進 TAP log 當證據
    (終端 profile 經 `script/box/enter.sh` wrapper 得到盒內 fish，herdr 由使用者在盒內手動啟動);(d) 進盒延遲 **gate**(M3,issues #150 / #23 / #160):對這個已初始化的
    盒子實跑 `script/box/bench.sh --box dev --runs 5 --warmup 2 --shell 'fish -c
    exit' --max-ms 300`(門檻為 spec 內唯一的 `ENTER_MAX_MS` 常數;shell 指標以盒內
    fish 為準),斷言 exit 0(shell 中位數超過 300 ms 即紅)、
    `enter: ...` / `shell: ...` / `inbox: ...` 三行指標存在(`inbox` 那行只有 timer
    真的在盒內跑過並印出整數才會出現)、bench.sh 的兩行 INFO 都釘在 fish:
    `[INFO] shell: ... of '<受管 command> -- fish -c exit' done`
    與
    `[INFO] inbox: ... of '<受管 command> -- bash -c <timer> bench-inbox fish -c exit' done`
    都存在(其中 `<受管 command>` 必須是 setup 寫出的 enter.sh wrapper 命令;前者證明 host 端量的是 fish,後者證明盒內 timer 也真的啟動了 fish),且
    不得出現任何 `sh -c :` 的 INFO 行(spec 的 `_assert_fish_timed`;只釘 shell 那行
    證明不了盒內 timer 跑的是什麼)、`[INFO] shell median ... within --max-ms 300`
    判定行存在,並把數字印進 TAP log 當證據;再以 `--runs 1 --warmup 0 --shell
    'fish -c exit' --max-ms 1` 跑一次負向案例,要求 exit 1、三行指標仍在、同樣兩行
    fish INFO 仍在、`[ERROR] shell median ... exceeds --max-ms 1`,證明 gate 會咬
    (見上方「進盒延遲量測」);兩個案例都要求安靜主機前置條件的證據行
    (`[INFO] host quiet: <PSI 路徑> ...` 或讀不到 PSI 的 `[WARN]`,issue #181),
    且只接受自己的判定碼(0 / 1),所以 runner 太忙回 3 一樣是紅;(e) **ghostty 鏈**(M3,issue #172):在 runner 內
    用 `xvfb-run -a`(`LIBGL_ALWAYS_SOFTWARE=1 GDK_BACKEND=x11`)開一個**真的
    ghostty 視窗**,測試設定檔由交付的 `lib/enter.sh` 組出**一個**受管區塊、並在區塊外
    釘住 `gtk-single-instance = false`,測試自行指定的 command 為
    `distrobox enter dev -- fish <盒內腳本>`（直接執行盒內 fish，#179）;判準是
    **盒內**留下的標記檔(內容含 `fish=<版本>`、`ctrenv=<容器檔>`、
    `mntns=<mount namespace>`、`herdr=no`（受管命令直接執行 fish）、`host=<節點名>`),而不是 ghostty 的結束碼
    —— runner 本身沒有裝 fish(spec 明確斷言),所以會回答的只可能是盒內那一個;
    容器身分的斷言 Docker / Podman 通用:`ctrenv=` 必須是**所用引擎**寫進每個容器
    的檔案(podman `/run/.containerenv`、docker `/.dockerenv`,distrobox 自己也以
    兩者之一判定「在容器內」),且因為 DinD runner 本身也是 docker 容器、光看檔案
    分不出 runner 與盒子,`mntns=` 還必須等於引擎回報的 dev 容器 pid
    (`inspect --format '{{.State.Pid}}'`,兩個引擎同一個模板)的 mount namespace、
    且不是 runner 自己的;標記裡的 `host=` 還要等於
    `docker inspect dev` 報的 hostname。要講精確:標記檔位於**共享**的 bind-mount
    HOME,不是盒內私有命名空間;撐住「盒內執行」這個結論的是「runner 沒有 fish」
    +「每次啟動前先刪檔」+「整行格式由 fish 語法產生」+「hostname 對得上」這四
    件事,不是路徑本身。桌面 PATH 案則取 setup 寫出的 wrapper command,附加
    `-- fish <盒內腳本>` 開真視窗並驗證相同標記;先證明該 PATH 下裸 `distrobox`
    回 127。回歸案例（#179、#1133）先在 runner 啟動 herdr server，再驗證
    受管命令直接進入盒內 fish，且 runner 的 herdr server 仍在執行。herdr 本機隔離的驗證見 [進盒設定](enter.md)。
    另兩個負向案例:
    - **永不結束的指令**:盒內 payload **先寫一個獨立的 ready 標記**(內含
      `fish=<版本>`),**再** `exec sleep infinity`。案例只有在 ready 標記出現的
      前提下才接受 `timeout` 的 124 —— 否則就是「視窗/`distrobox enter` 在到達
      盒子前就卡住」這個**不同的**失敗,會以可辨識訊息紅掉,而不是被當成通過。
      另外斷言耗時**同時有上下界**(下界 = 預算 - 2s),證明它是跑滿預算才被砍,
      不是一啟動就死。
    - **假陽性示範**:`test/system/fixture/ghostty_single_instance.sh` 在一個
      `xvfb-run` + `dbus-run-session` 裡,讓每個 ghostty 視窗跑同一份 payload
      (寫在檔案裡,所以 payload 裡的 `$` / `(` / `)` 不必跟 ghostty 的設定解析
      搏鬥;設定只需要帶路徑,而那個路徑是**加單引號**的):一開始就把**自己的
      pid 與 starttime** 寫成一個獨一無二的檔(每一步都檢查,寫不出來就不往下
      走)、`sleep infinity`、跑完才會再寫一個 done 檔。

      為什麼是**單**引號:ghostty 1.3.0 的 `command` 若**沒有** `direct:` 前綴,
      存的是一條 **shell 命令列**、交給 `/bin/sh -c`,所以設定層的引用還要撐過
      第二層 shell 解析。拿 runner 映像裡的 ghostty 實測(payload 寫到固定路徑,
      只驗路徑的傳遞):

      | 形式 | 路徑含空白 | 路徑含 `$` | 路徑含反引號 |
      |------|-----------|-----------|-------------|
      | `direct:`(不引用) | 壞 | — | — |
      | shell + 雙引號 | 可 | **壞**(展開) | **壞**(命令替換被執行) |
      | shell + 單引號 | 可 | 可 | 可 |

      `direct:` 會跳過 shell,但它**完全不做引用處理**,所以帶不動含空白的路徑;
      雙引號則讓 `$` 展開、讓反引號**執行** —— 那是路徑形狀的注入。單引號三種
      都帶得動,因此採用它。單引號唯一帶不動的是單引號本身,`_check_workdir`
      拒絕它與換行(會終止設定行),並額外拒絕 `$` / 反引號 / 雙引號 / 反斜線
      作為縱深防禦(單引號內它們本來就是字面字元,但一旦引用形式改變就會變危險),
      每個字元各自給訊息。這個字元矩陣由 `test/unit/ghostty_fixture_spec.bats`
      在**單元層**驗證(fixture 的 `--check-workdir` 模式不需要顯示器或 ghostty),
      不必等慢的 system-real。
      於是實地**觀測**:`gtk-single-instance = true` 時第二次啟動 ghostty
      **遠比它要求的指令可能耗費的時間更快就返回 0**(`SECOND_ELAPSED` 斷言
      0-15 秒;門檻放寬是為了不讓慢 runner 假紅,要證明的是「沒有等那個指令」,
      而那個指令永不結束,不是「一定幾秒內」),而**在它返回後隨即取樣時,它要求
      的工作還沒開始**(`STARTED_AT_RETURN=1`)。

      這個取樣**不是返回瞬間的原子快照**:先取時間戳、再讀計數,中間隔著兩個
      subshell。方向上只會害自己 —— 轉交的指令若快到擠進這個空檔,計數會讀到 2
      而讓案例**紅**,不可能因此變綠。順序則是**量出來的**:第二個 start 檔的
      mtime 嚴格晚於上面那個時間戳(`FORWARDED_AFTER_RETURN=yes`,實測延遲約
      300-400 ms),不是靠「腳本後看才寫後發生」推論;同毫秒不算晚(嚴格 `>`),
      所以精度不足只會假紅。**未檢查**的是 workdir 所在檔案系統的 mtime 粒度:
      若某天落在只有秒級粒度的掛載上,這個比較會大量假紅(仍不會假綠)。

      此時這一輪的兩個視窗指令都還在跑(`RUNNING_COMMANDS=2`):對每個指令**自己
      記下的 pid** 檢查「行程還在 + starttime 與當初相同(排除 pid 被重用)+
      狀態不是 `Z`(排除 zombie)」;只用 `kill -0` 這兩種情況都會誤判成活著,
      而掃行程名或命令列更不行 —— DinD 下巢狀容器與 runner 同一個 PID namespace,
      數 `sleep` 會把 dev 盒裡的殘留算進去(實測 4),`pgrep -f` 則會連引用到該
      字串的 harness 一起算(實測 5)。持有 bus name 的 ghostty 行程也仍在
      (`PRIMARY_WRAPPER_ALIVE=yes` —— 這驗的是**包裝行程**,不是指令自己的
      shell;指令有沒有開始由 `STARTED_AT_RETURN` 說了算)、且**沒有任何視窗指令
      跑完**(`COMMAND_FINISHED=no`,由 done 檔數量觀測而來,不是固定輸出)。
      時間戳一律走 `date +%s%N`(26.04 的 uutils `date` 接受 `%3N` 但**忽略
      寬度**、照印九位,信任格式字串會少算 10^6 倍),並在用之前驗證:必須**恰好
      19 位**數字(不支援 `%N` 的 `date` 會把字母原樣印出來),而且**不得大於
      2^63-1** —— 位數不等於範圍檢查,`9223372036854775808` 到
      `9999999999999999999` 都是 19 位但會讓 bash 算術 **wrap**(實測
      `9223372036854775808` 會變成 `-9223372036854`);epoch 奈秒是 **2262 年**
      越過 2^63-1,不是等變成 20 位。上界比較拆成兩半各自比,所以檢查本身不會
      wrap;毫秒值則直接砍掉末六位取得,不對 19 位數做除法。這兩件事同樣由
      `test/unit/ghostty_fixture_spec.bats`(fixture 的 `--check-epoch-ms` 模式)
      在單元層驗證。
      這就是「拿結束碼當成功判準」的假陽性,也是每個案例都釘
      `gtk-single-instance = false`、都以標記檔為證的原因。
    三層防卡:
    設定不覆寫 `wait-after-command` / `quit-after-last-window-closed`(讓 ghostty
    自己在指令結束後退出)、每個 ghostty 呼叫外層 `timeout -k`、CI job 的
    `timeout-minutes`;(f) 冪等:第二次
    `script/box/assemble.sh` exit 0、印上游的 `dev already exists`、不重建、`dev` 仍
    恰好一個、仍可 `rg --version`;盒子 HOME(issue #198):第一次 assemble 帶
    `--home <BOX_HOME>`(刻意不是預設 `~/dev-box`),盒內 `printenv HOME` 恰為該路徑、
    `DISTROBOX_HOST_HOME` 為 runner 的 HOME、設定檔記下 `home=<BOX_HOME>`;第二次
    不帶 `--home` 沿用紀錄(`(user)`)而不被拒絕;再以不同的 `--home` 執行則
    exit 1、印 `distrobox rm dev`、新路徑沒被建立、`dev` 仍一個且 HOME 不變;
    (g) 清理:`distrobox rm -f dev` exit 0 後
    `docker ps -a` 不再有 `dev`。長步驟都包在有界的 `timeout` 裡(assemble 600s、
    第一次 enter 900s、其餘 300s/120s),失敗時印出 dockerd 日誌與盒子的
    `docker logs`。環境隔離同 shim 組:全新的 HOME(因盒子會 bind-mount HOME、
    且要跨案例存活,放在 per-file 的 `BATS_FILE_TMPDIR`)、
    `DBX_CONTAINER_GENERATE_ENTRY=0`。distrobox 在 runner 內以 root 執行(uid 0),
    上游視為「以 root 登入的 rootful」:不會前綴 sudo、盒內使用者即 root、HOME
    為上述全新目錄;這對本證明沒有影響,一般使用者(非 root)的情境留給 M3/M5 與
    人類清單。一句話:**交付的清單經真實 distrobox 1.8.2.5 與真實 docker 引擎,
    建出可用的 dev 盒(ubuntu:26.04 + ripgrep + fzf + fish)**。
  - **驗證邊界(套件何時裝好)**:distrobox 的 `assemble create` 只負責 `pull` 與
    `create`(建立容器、把 `--additional-packages` 交給盒內 entrypoint);套件
    初始化(apt 安裝 distrobox 依賴與 `ripgrep fzf fish`)是由 distrobox-init
    在**第一次 `distrobox enter`** 啟動容器時執行的。因此這組測試證明的是
    「**assemble 成功後,enter 會完成初始化、工具可用**」,**不是**「assemble 返回時
    套件已安裝完成」—— 只跑 `script/box/assemble.sh` 而不 enter,盒內還沒有 `rg` /
    `fzf` / `fish`。
  - **不證明什麼(延後)**:**實機**的進盒延遲(gate 判定的是 CI runner 上 DinD
    內的盒子;實機數字進人類清單,#22)、終端自動進盒(M3)、更廣的環境矩陣
    (真實硬體、非 root 使用者、GPU 等,M5 與人類清單)。
  - gate:`just test system-real`(CI `test-system-real` job,必要,被
    `ci-passed` 彙總要求;慢,約 2-3 分鐘、CI 上限 40 分鐘;底層
    `./script/test/test.sh --system-real`)。同樣適用
    「至少一個案例、無失敗、無 `skip`、必要 spec 不存在或被清空即失敗」的規則。
- 交付/驗收(`test/acceptance/m2_selfcheck_spec.bats`):
  - **驗證什麼**:以使用者拿到交付品的方式驗證 —— 直接執行交付的公開入口
    **`script/test/selfcheck.sh`**(`just test selfcheck` 呼叫的就是這支,也就是
    下方 3g 要使用者跑的那支;測試**不**在 bats 裡重寫它的檢查),斷言它 exit 0 且印出
    `ALL PASS`(3a/3b 的 dry-run 契約 + 3c-3e
    七個無效清單的拒絕,共 9 個 `PASS`),從 repo 內或 repo 外執行皆然;並以負向
    案例證明它的判定不是空的:清單壞掉(缺 image)時、以及包裝器被換成「跳過驗證、
    永遠印成功指令」的版本時,都必須報 `SOME FAILED` 且 exit 1;`--root` 指到
    不是 worktool checkout 的目錄時給出清楚錯誤。
  - **不證明什麼(延後)**:真實硬體上的盒子(效能目標、非 root 使用者、GPU 等)——
    留在下方「M2 驗收紀錄」的人類清單與 **M3/M5**;「盒子可用」本身已由系統層
    real-engine 組在 CI 內證明。
  - gate:`just test acceptance`(CI `lint-system-acceptance` leg 的 acceptance 步驟,必要;底層
    `./script/test/test.sh --acceptance`)。

所有測試都在 Docker 內執行(host 不安裝任何套件);裸 `just test`(底層
`./script/test/test.sh` 不帶旗標)依序跑七個 tier(lint、unit、matrix、integration、
system、acceptance、system-real),遇到第一個失敗即停,等同 CI;子 recipe
`just test <tier>` 只收窄到一層。執行方式見 [`structure.md`](structure.md)。

## M2 驗收紀錄(人類清單)

M2 的人類 gate 依此表逐項填寫。「版本(commit)」填當時審核的 commit SHA;「結果」
填 PASS / FAIL / 延後;「證據」填可回溯的連結或指令輸出。**能自動化的已自動化**
(三列全部由 CI、`script/test/selfcheck.sh` 與 CI 內的 docker-in-docker 系統測試產生
證據);仍需要真實機器的部分(效能、非 root、GPU)誠實留給 M3/M5。

| 項目 | 版本(commit) | 環境 | 預期 | 結果 | 證據 |
|------|--------------|------|------|------|------|
| 自動化全綠(lint + unit + matrix + integration + system + acceptance + system-real) | main(#146 合併後;審核時填 SHA) | GitHub Actions `ubuntu-latest`;Docker 測試映像 `worktool-test:local`(alpine + bash + bats + shellcheck + distrobox 1.8.2.5)與 DinD runner `worktool-system-real:local`(docker:29.8.0-dind + bash + bats 1.14.0 + distrobox 1.8.2.5) | `ci-passed` 綠:七個 tier 的 CI 結果皆通過,無非預期 skip、無零案例 | 待審核填寫 | main 最新 run 的 checks(`ci-passed` job 記錄;`gh pr checks 146`) |
| 一鍵自檢 `just test selfcheck`(= `./script/test/selfcheck.sh`)印出 `ALL PASS` | main(#146 合併後;審核時填 SHA) | 任一有 bash + just 的機器(clone 後於 repo 根目錄執行;不需 distrobox;沒有 just 時直接跑 `./script/test/selfcheck.sh`) | 9 個 `PASS` 行 + `ALL PASS`、exit 0 | 待審核填寫 | 貼上 `just test selfcheck; echo rc=$?` 的輸出 |
| 真實可用盒(`script/box/assemble.sh` 真的 assemble 盒子 -> `distrobox enter dev -- rg --version` / `fzf --version` 可執行、第二次 assemble 冪等、`distrobox rm -f dev` 可清理;另驗 `fish --version`（#160）與 `herdr --version`（#1126）) | main(#146 合併後;審核時填 SHA) | CI 內 docker-in-docker(`test-system-real` job;`docker run --rm --privileged` 的 runner,巢狀 dockerd + 真實 distrobox 1.8.2.5 + 真實 `ubuntu:26.04`);本機 `just test system-real` 同一 runner | `test/system/real_engine_spec.bats` 全部案例 `ok`(案例數依目前 spec 的 TAP 計畫為準):盒子由 `ubuntu:26.04` 建出、第一次 `distrobox enter` 完成初始化後 可印出 `ripgrep`、`fzf` 與 `fish` 的版本（套件於首次進盒安裝），以及首次進盒驗證並安裝的 herdr 釘選版本、冪等、可清理;巢狀 daemon 內的容器/映像/volume 隨 runner 銷毀,本機同時清理 runner 映像和專屬建置快取 | **已由自動化驗證**(不再延後 M5;M5 保留更廣的環境矩陣) | `test-system-real` job 記錄(TAP `1..N` 全 `ok`、結尾 `[ci] system-real bats OK`);本機同指令輸出 |

## 如何人工驗證(M2,從 clone 到 assemble)

以下是從零開始、端到端親自複驗 M2(盒子清單格式 + 最小 assemble 包裝器)的完整流程。
全程只需要 **docker** 與 **just**:`just` 是使用者的通用介面(命令模型比照 base
ADR-00000005/10/11,見 [`design.md`](design.md)「決策」),所有步驟都以 `just ...`
執行;每一步之後以一行 `# 底層:...` 標出 recipe 實際轉發到的腳本(沒有 `just` 時
可直接執行那一行)。不需要在 host 裝 `distrobox`(系統測試用的 distrobox 已鎖定版本、
烘進測試映像與 DinD runner;真實可用盒的驗證也在 Docker 內完成)。每個指令都可直接
複製貼上。

### 0. 前置

- 已安裝並可用 docker,且**目前使用者**可直接執行(例如 `docker run --rm hello-world`
  能成功),不需要 `sudo`。
- 已安裝 `just`(`just --version` 可執行)。M4 host bootstrap 起會由 install script
  一併安裝;在那之前是前置需求,請自行安裝。
- 不需要 root、host 上不需要 `distrobox`。

### 1. 取得原始碼

```bash
git clone https://github.com/ycpss91255/worktool.git
cd worktool
```

### 2. 自動測試(全部在 Docker 內,不需 distrobox)

入口是 `just`:裸 `just` 列出 namespaces(`test`、`box`、`dev`、`clean`)與各自的一行說明；`just --list test` 列出 test 的子 recipe。裸 `just test` **不是列表**,而是直接跑全部;腳本層的
usage 用 `just test help`。第一次可先建測試映像,再依序跑七個 tier;每一步下一行的
`# 底層:` 標出 recipe 實際轉發到的腳本(沒有 `just` 時可直接執行那一行):

```bash
just test build         # (選用) 先建 worktool-test:local 測試映像
# 底層:./script/test/test.sh --build
just test lint          # ShellCheck(*.sh + *.bats)
# 底層:./script/test/test.sh --lint
just test unit          # 單元 bats(test/unit/)
# 底層:./script/test/test.sh --unit
just test matrix        # 完整乘積矩陣 bats(test/matrix/)
# 底層:./script/test/test.sh --matrix
just test integration   # 整合 bats(test/integration/;兩組:預設組 + ghostty 組,後者在 ubuntu:26.04 的 ghostty 映像內,不需顯示器)
# 底層:./script/test/test.sh --integration
just test system        # 系統 bats,shim 組(test/system/;真實 distrobox + 假容器管理器)
# 底層:./script/test/test.sh --system
just test acceptance    # 驗收 bats(test/acceptance/;跑交付的 script/test/selfcheck.sh)
# 底層:./script/test/test.sh --acceptance
just test system-real   # 系統 bats,real-engine 組(docker-in-docker,--privileged;慢,約 2-3 分鐘)
# 底層:./script/test/test.sh --system-real
```

一次跑完:裸 `just test`(底層 `./script/test/test.sh` 不帶旗標;依序 lint、unit、
matrix、integration、system、acceptance、system-real,遇到第一個失敗即停;CI 以合併 leg
與 unit 分片執行相同七個 tier,執行方式見 [`structure.md`](structure.md#ci))。
子 recipe 只收窄:`just test <tier>` 只跑那一層。打錯 recipe 名(例如 `just test bogus`)
得到的是 `just` 自己的錯誤「Justfile does not contain recipe `bogus`」、exit 1,什麼都
不跑;justfile 本身不印 usage,說明由腳本提供(`just test help`,底層
`./script/test/test.sh --help`)。

- `just test build` 是選用的:後面的 gate 若發現映像不存在會自動建。想先建好映像、或快速驗
  Dockerfile 有沒有壞掉,才需要先手動 `just test build`。`just test system-real` 每次都會
  建 `worktool-system-real:run-<uuid>` runner 映像,並以 `docker run --rm
  --privileged` 執行;這是唯一需要 `--privileged` 的 gate。結束後,測試在巢狀 daemon
  內建立的容器、映像與 volume(`dev` 盒、`ubuntu:26.04`)都隨 runner 銷毀、不會出現
  在 host daemon 上。本輪映像與建置快取會自動清理，手動補清可用 `just clean docker`。
- 預期輸出:
  - `just test lint`:結尾出現 `[ci] ShellCheck OK`,沒有任何 ShellCheck 違規。
  - `just test unit`:所有測項 `ok`(涵蓋缺 image / 缺名稱 / 檔案不存在 / 純空白名稱 /
    單或雙引號內純空白 image / 引號不成對的 image / image 出現在區段之前 / 多區段
    等案例),結尾 `[ci] unit bats OK`。
  - `just test matrix`:所有測項 `ok`(完整乘積矩陣),結尾 `[ci] matrix bats OK`。
  - `just test integration`:所有測項 `ok`(含「無效 manifest(缺 image、引號不成對)
    絕不呼叫 distrobox」負向測試),結尾 `[ci] integration bats OK`。
  - `just test system`:所有測項 `ok`(真實 distrobox 1.8.2.5 把 `box/dev.ini` 解析成
    帶 `dev` / `ubuntu:26.04` / `ripgrep fzf fish` 的 create 請求;管理器失敗會
    傳回非零),
    結尾 `[ci] system bats OK`。
  - `just test acceptance`:所有測項 `ok`(交付的 `script/test/selfcheck.sh` 對交付的
    repo 印 `ALL PASS`;壞清單 / 跳過驗證的包裝器被判 `SOME FAILED`),結尾
    `[ci] acceptance bats OK`。
  - `just test system-real`:先看到 `[system-real] dockerd ready after Ns` 與
    `[system-real] engine 29.8.0 ...`,接著 `1..N` 且 N 項全 `ok`(N 依目前 spec 的 TAP 計畫)(assemble、第一次 enter
    完成初始化後 `rg --version`、`fzf --version`、`fish --version`、`herdr --version` 印出映像釘選版本、以 fish
    量的進盒延遲 gate 與其負向案例、冪等、`distrobox rm`),結尾
    `[ci] system-real bats OK`、`[system-real] cleanup: containers left in the nested
    daemon: 0`。
- 任一 gate 失敗會以 `[ci] ERROR: ...` 與非零結束碼結束;bats gate 若有非預期的 `skip`
  、根本沒跑到任何案例、或該層任一必要 spec 缺檔/零案例(每層先印
  `[ci]   required specs OK (N case(s) declared by M file(s))` 才開始跑),同樣視為失敗。只有 unit 的三個 CPU repro 案例在 `WORKTOOL_STRESS` 不為 `1` 且 skip 原因精確為 `set WORKTOOL_STRESS=1 to run CPU repro` 時可略過；設為 `1` 時必須執行。完整名稱與判定見 [`lib/test_shard.sh`](../lib/test_shard.sh)。

### 3. 手動驗證 assemble 包裝器(不需 distrobox,用 dry-run)

使用者介面是 `just box assemble --dry-run [--file <manifest>]`(3a 用預設清單;指定
其他清單加 `--file <manifest>`)。recipe 把參數原樣轉發給 `script/box/assemble.sh`,
所以 3b-3f 驗證的雖然是**腳本層本身的行為**(路徑解析、`--file` 旗標、清單驗證),
但都可以經 `just box assemble --dry-run --file <x>` 到達;只有 3b 例外(見該步說明)。
人類驗收清單(`doc/acceptance.md` M2 節)全部以 `just` 形式提供對應步驟。
`WORKTOOL_DRY_RUN=1`(或 `--dry-run`)會把「將要執行的 distrobox 指令」印到
**STDOUT** 而**不執行**;診斷訊息一律走 STDERR。指定清單的旗標是 **`--file`**
(不是 `--manifest`)。下面每步都保持在 repo 根目錄執行(除了 3b 特意換到別的目錄)。

**3a. 正常 dry-run(從 repo 根目錄)**

```bash
just box assemble --dry-run
# 底層:./script/box/assemble.sh --dry-run(或 WORKTOOL_DRY_RUN=1 ./script/box/assemble.sh)
```

預期(從 repo 根目錄執行時,預設清單保留相對路徑,且不呼叫 distrobox):

```text
distrobox assemble create --file box/dev.ini
```

**3b. 從 repo 以外呼叫(驗證路徑一致)**

這一步驗證的是**腳本層**的路徑解析:目前目錄找不到 `box/dev.ini` 時回退到 repo 內的
絕對路徑。經 `just` 執行時 recipe 一律在 repo 根目錄執行(module 的
`set working-directory := '../..'`),看到的永遠是 3a 的相對路徑,所以這一步刻意
直接呼叫腳本(`just test selfcheck` 的 `PASS 3b` 也是這樣驗的):

```bash
cd /tmp
WORKTOOL_DRY_RUN=1 bash /path/to/worktool/script/box/assemble.sh   # 換成你的 repo 絕對路徑
```

預期:目前目錄找不到 `box/dev.ini`,包裝器會回退到 repo 內的**絕對路徑**(repo 根
= 腳本往上兩層),而且驗證與 dry-run 輸出用的是同一條解析後的路徑(三者一致):

```text
distrobox assemble create --file /path/to/worktool/box/dev.ini
```

**3c. 無效清單(缺 image)應被拒,且完全不呼叫 distrobox**

```bash
printf '[dev]\n' > /tmp/bad.ini
just box assemble --dry-run --file /tmp/bad.ini; echo "exit=$?"
# 底層:./script/box/assemble.sh --dry-run --file /tmp/bad.ini
```

預期:STDERR 印出
`[ERROR] manifest missing required key 'image' in section [dev]: /tmp/bad.ini`、
STDOUT 為空、`exit=1`,而且完全不呼叫 distrobox(驗證在 dry-run 之前就失敗,
`--dry-run` 只是再保險一層)。

**3d. 空白繞過與不成對引號應被拒**

```bash
printf '[   ]\nimage=ubuntu:26.04\n'   > /tmp/ws-name.ini    # 純空白名稱
printf '[dev]\nimage="   "\n'           > /tmp/ws-img.ini     # 雙引號內純空白
printf '[dev]\nimage= "   "\n'          > /tmp/ws-img2.ini    # 空格後才是引號
printf "[dev]\nimage='   '\n"           > /tmp/ws-img3.ini    # 單引號內純空白
printf "[dev]\nimage='ubuntu:26.04\"\n" > /tmp/unbalanced.ini # 引號種類不一致
for f in /tmp/ws-name.ini /tmp/ws-img.ini /tmp/ws-img2.ini /tmp/ws-img3.ini /tmp/unbalanced.ini; do
  just box assemble --dry-run --file "$f"; echo "  ($f) exit=$?"
done
# 底層:./script/box/assemble.sh --dry-run --file "$f"
```

預期:五者都以 `exit=1` 被拒,且完全不呼叫 distrobox。名稱與 image 值都會先去除
前後空白再判斷是否為空,成對的單/雙引號一視同仁、不成對的引號是格式錯誤(見
「驗證規則」的引號規則),因此:
- `[   ]` 判為缺盒子名稱:`[ERROR] manifest missing box name ...`。
- `image="   "`、`image= "   "` 與 `image='   '` 都判為缺 image:
  `[ERROR] manifest missing required key 'image' ...`。
- `image='ubuntu:26.04"` 判為引號不成對:
  `[ERROR] manifest image value has an unbalanced quote: 'ubuntu:26.04" (section [dev]): /tmp/unbalanced.ini`。
  單獨一個引號(`image='`)或只有一邊有引號(`image="ubuntu:26.04`)也是同一個訊息。

**3e. 多區段應被拒(單一盒子規則)**

```bash
printf '[dev]\nimage=ubuntu:26.04\n[other]\nimage=debian:13\n' > /tmp/multi.ini
just box assemble --dry-run --file /tmp/multi.ini; echo "exit=$?"
# 底層:./script/box/assemble.sh --dry-run --file /tmp/multi.ini
```

預期:`[ERROR] manifest declares multiple sections; worktool supports a single box: ...`、`exit=1`。

**3f. 含空白/特殊字元的清單路徑(路徑安全)**

dry-run 輸出採逐一參數的 `%q` 跳脫,所以含空白、`;` 或 `$()` 的路徑會被表示成單一安全
參數,可直接複製貼上忠實重跑,不會被再次拆分或解讀。這也是腳本層的行為,經
`just box assemble --dry-run --file '<含空白的路徑>'` 到達(`just` 把整個引號內的值
當一個參數原樣轉發;底層 `./script/box/assemble.sh --dry-run --file '<含空白的路徑>'`)。

**3g. 一鍵自檢(交付的公開入口)**

想一次跑完上面 3a-3e 的斷言,執行 `just test selfcheck`,它呼叫交付的自檢腳本
[`script/test/selfcheck.sh`](../script/test/selfcheck.sh)(只需要 bash;不需要
distrobox、不動 host):

```bash
just test selfcheck; echo "rc=$?"
# 底層:./script/test/selfcheck.sh; echo "rc=$?"
```

預期輸出(每項一行 `PASS`,結尾 `ALL PASS`、`rc=0`):

```text
[INFO] self-checking /path/to/worktool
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

任一項不符會印 `FAIL <項目>: rc=... stdout='...' stderr='...'`,結尾 `SOME FAILED`、
`rc=1`。腳本預設檢查它自己所在的 checkout,從任何目錄執行都可以;要檢查另一份
checkout 用 `just test selfcheck --root <repo>`(`--root` 原樣傳給腳本;底層
`./script/test/selfcheck.sh --root <repo>`;指到不是 worktool checkout 的目錄會以
`[ERROR]`、`rc=2` 結束)。驗收層測試(`test/acceptance/`)跑的就是這支腳本,
並且以「清單壞掉」與「包裝器跳過驗證」兩個負向案例證明它會誠實地報 `SOME FAILED`。

### 4. 真實 assemble(已自動化;host 上手動為選用)

「映像拉得下來、套件裝得進去、盒子可用」已由系統層 real-engine 組在 Docker 內以真實
docker 引擎證明(`just test system-real`,見「測試對應」),host 不需要 distrobox。
若手邊已有 docker + distrobox、想在 host 上主觀確認,可拿掉 `--dry-run` 實際建出 dev 盒
(這會在 host 的 docker 上留下 `dev` 容器,用 `distrobox rm -f dev` 清掉):

```bash
just box assemble         # 需要 PATH 上有 distrobox;否則會以 [ERROR] ... 與 exit=127 結束
# 底層:./script/box/assemble.sh
distrobox enter dev -- rg --version
distrobox enter dev -- fzf --version
distrobox enter dev -- herdr --version
distrobox enter dev -- fish --version
distrobox rm -f dev
```
