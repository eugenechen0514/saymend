# 本機控制介面與 `saymend` CLI（契約 v1）

[English](control-interface.md) | 繁體中文

讓別的程式（例如 Claude Code 的 mod）把 Saymend 當成語音輸入來源：請執行中的 Saymend.app 錄一段話，辨識結果**只回給呼叫端**，不上屏、不碰剪貼簿。

```
mod ──(執行)──▶ saymend CLI ──(unix socket, NDJSON v1)──▶ Saymend.app ──▶ 麥克風／辨識引擎
```

- `saymend` 是薄 client：不錄音、不載模型，只把請求送給**正在執行的** app。app 沒在跑就回 exit 3。
- Claude Code 在 SSH 主機上時，由 Saymend.app 的「設定 › 遠端」建立橋接，遠端的 client 經它使用同一套輸出契約，見 [remote_tw.md](remote_tw.md)。
- mod 只依賴本文件的 **CLI 輸出契約**（第 1 節）。app ⇄ CLI 之間的**線上協定**（第 2 節）是內部實作，可以各自演進。
- 位置：`Saymend.app/Contents/Helpers/saymend`（不放 `Contents/MacOS/`：檔案系統不分大小寫，會和主程式 `Saymend` 撞名）。`Scripts/make-app.sh` 打包時一併簽章，並建立 `~/.local/bin/saymend` symlink 指向這次打包的 bundle——有成功安裝就指向 `/Applications` 那份，否則指向 `build/` 底下那份（`SAYMEND_SKIP_CLI_LINK=1` 可略過；同名的一般檔案不會被覆蓋）。

## 1. CLI 輸出契約（mod 依賴這一節）

所有 `--json` 輸出都是 NDJSON：一行一個 JSON 物件、寫完立刻 flush、每個物件第一個欄位是 `"v":1`。字串一律跳脫控制字元，所以輸出裡不會出現真正的換行。人讀的訊息一律走 stderr（`saymend: …`）。

### `saymend status --json`

輸出一行後結束：

```json
{"v":1,"app":"running","state":"idle","source":null,"modelReady":true,"presence":{"loop":1}}
```

- `state`：`idle`｜`recording`（麥克風開著）｜`transcribing`（麥克風已關、辨識引擎還在處理）｜`polishing`（語言模型潤飾在途）
- `source`：`hotkey`｜`cli`｜`null`（閒置時）。CLI 聽寫進行中以 CLI 為準。
- `modelReady`：只有本機 WhisperKit 引擎有「模型還沒載入」的狀態；系統內建（SpeechAnalyzer）與 Whisper 遠端一律 `true`。
- `presence`：各 tag 目前宣告中的 events 連線數，與 `events` 的 `presence` 是同一份計數（見下方 `events`）。
- 熱鍵聽寫結束後的 8 秒延續窗對外算 `idle`（麥克風是關的）。
- app 沒在跑：輸出 `{"v":1,"app":"not_running"}`，exit 3。
- 不加 `--json`：印一行人讀的狀態。

### `saymend dictate --json [--max-seconds N] [--silence-ms N] [--no-speech-seconds N] [--polish]`

請 app 開始一段 **CLI 來源**的聽寫，阻塞到結束。

用的是設定裡選的輸入裝置，與熱鍵聽寫相同（指定的裝置不在時改用系統預設）。

```json
{"v":1,"type":"started"}
{"v":1,"type":"partial","text":"今天天氣"}
{"v":1,"type":"partial","text":"今天天氣很好"}
{"v":1,"type":"final","text":"今天天氣很好。","raw":"今天天气很好。","durationMs":4210}
```

- `started`：麥克風已開。開始不了（忙碌、權限）時不會有 `started`，直接是 error。
- `partial`（可選，0～多則）：**到目前為止的全文**（已定稿＋暫時文字），只在內容改變時送。暫時文字可能被辨識器改寫，所以後一則不保證是前一則加長。
- `final`：
  - `raw`：辨識引擎的原文。
  - `text`：給呼叫端用的文字＝`raw` 經過本機確定性後處理（見下）；加了 `--polish` 則是潤飾結果再經同一套後處理。潤飾失敗（逾時、格式不合）時降級成本機後處理過的原文，不報錯。
  - `durationMs`：**錄音長度**（開麥到關麥），不含錄音結束後等辨識、等潤飾的時間。
- 參數：

  | 參數 | 預設 | 說明 |
  |---|---|---|
  | `--max-seconds N` | 120 | 達到即正常定稿（不是錯誤）。0 < N ≤ 3600，可帶小數。 |
  | `--silence-ms N` | 0（不啟用） | **偵測到說話之後**連續靜音達 N 毫秒即定稿。還沒開口前不會因為靜音而結束。0 ≤ N ≤ 600000。 |
  | `--no-speech-seconds N` | 0（不啟用） | 開始後 N 秒內完全沒偵測到說話 → 放棄（exit 6）。0 ≤ N ≤ 3600。 |
  | `--polish` | 關 | 走設定中的語言模型 provider 潤飾（**可能上雲**，取決於設定）。預設不潤飾、全本機。 |

  兩種寫法都收：`--silence-ms 1200` 與 `--silence-ms=1200`。
- 結束條件（任一）：另一個行程執行 `saymend stop`；`--silence-ms`；`--max-seconds`；`--no-speech-seconds`（exit 6）；使用者按熱鍵（＝定稿）或 Esc（＝取消，exit 5）；`saymend cancel`（exit 5）。
- 不加 `--json`：stdout **只印最終文字**一行；錯誤只寫 stderr。
- **SIGINT／SIGTERM**：CLI 在同一條連線上請 app 取消這一段並丟棄，exit 5（app 2 秒內沒確認也照樣 exit 5）。已送出取消之後才到的 `final` 不會印出。
- **CLI 被 kill（含 `kill -9`）**：連線一斷，app 自己取消這一段，麥克風立刻關閉。

#### 本機確定性後處理（不潤飾時的全部處理）

不碰網路、不碰語言模型，同樣的輸入永遠得到同樣的輸出：

1. **簡轉繁**：全域「輸出語系」是 zh-TW 才轉（與潤飾後的簡繁保險絲同一個轉換器：OpenCC traditionalize＋twStandard＋twIdiom）。CLI 聽寫沒有目標 App，所以不看 per-app 固定語系、也不看熱鍵 session 的臨時覆蓋。
2. **詞彙表誤轉寫替換**：設定頁「詞彙表」登記的「常見誤轉寫」換成正確詞彙。長的先換；英數開頭／結尾的誤轉寫要求字邊界（`ai` 不會吃掉 `said` 裡的字）、不分大小寫；中文照字面比對。

這兩步只用在 CLI 聽寫；熱鍵聽寫的行為不變。

#### 端點判斷（`--silence-ms`／`--no-speech-seconds`）

以麥克風的音量位準為主（刻度與 HUD 音量條相同：`min(1, RMS × 20)`）：

- **開口**：位準連續高於門檻 0.25 秒（擋掉咳嗽、敲桌一下）；或辨識器吐出**變長的**文字。
- **說完**：開口之後，位準低於門檻、且辨識文字沒有變長，連續達 `--silence-ms`。
- **門檻**：`max(0.08, 噪音底線 × 2.5)`。噪音底線從第一個樣本起算、往下立即跟；低於門檻的樣本正常往上拉，高於門檻的樣本只能極慢地推（一口氣講十秒不會被自己的聲音抬高門檻）。吵雜環境（風扇、冷氣）不會一開麥就算開口。

每段 CLI 聽寫結束時，app 會在系統 log 記一行只有數字的摘要（`io.saymend.app`／`cli`：「CLI 端點摘要：開口=… 最大位準=… 底線=… 門檻=…」），供日後校準。

### `saymend stop [--json]`

結束目前**聽寫中**（麥克風開著）的 CLI 聽寫並定稿，文字交給正在等待的 `dictate`。成功 exit 0（`--json` 輸出 `{"v":1,"type":"ok"}`）。沒有聽寫中的 CLI 聽寫（已經在辨識的也不算）→ exit 4，`code` 為 `nothing_to_stop`。

### `saymend cancel [--json]`

丟棄目前的 CLI 聽寫（任何階段：聽寫中、辨識中、潤飾中），等待中的 `dictate` 以 exit 5 結束。不影響熱鍵聽寫。成功 exit 0（`--json` 輸出 `{"v":1,"type":"ok"}`）；沒有 CLI 聽寫 → exit 4（`nothing_to_stop`）。

### `saymend events --json [--presence <tag>]`

長駐串流，涵蓋**所有來源**（熱鍵與 CLI）的狀態變化，以及 presence 的連線數變化：

```json
{"v":1,"type":"state","state":"idle","source":null,"presence":{},"at":"2026-11-26T14:30:37.469Z"}
{"v":1,"type":"state","state":"recording","source":"hotkey","presence":{},"at":"2026-11-26T14:35:57.731Z"}
{"v":1,"type":"state","state":"recording","source":"hotkey","presence":{"loop":1},"at":"2026-11-26T14:36:02.118Z"}
```

- 連上後第一行是當下快照，之後每次變化一行。`state`／`source` 同 `status`；`at` 為 ISO 8601（UTC、毫秒）。
- `presence`：各 tag 目前宣告中的 events 連線數。只列數量大於 0 的 tag（依 tag 排序），沒有就是 `{}`。
- 同一瞬間連跳的變化會合併，只送最後的結果；`state`、`source`、`presence` **都沒變**才不送——presence 的數量變了，即使 state／source 沒變，也會對所有 events 連線（含沒宣告 tag 的）送一行。
- `--presence <tag>`（也收 `--presence=<tag>`）：這條 events 連線開著的期間，代表「有一個 client 宣告了這個 tag」。
  - tag：`[a-z0-9_-]{1,32}`。不合法 → 用法錯誤（exit 2），不會連到 app。一條連線只宣告一個 tag，重複指定也是 exit 2。`--presence` 後面緊接著 `--` 開頭的參數（例如 `--presence --json`）視為漏了 tag。
  - 連上後的第一行快照就包含自己：宣告 `loop` 的連線，第一行的 `presence.loop` 至少是 1。
  - 以連線存活為準，沒有心跳或逾時：CLI 結束、被 kill（含 `kill -9`）或 app 發現對方斷線，就不再計入，其他連線隨即收到減少後的數量。同一條連線只算一次。
  - app 只計數、不解讀 tag 的意思。
  - 不帶 `--presence` 的 events 連線行為不變，也不計入任何 tag。
- 相容性（presence 自 0.2.0 起）：
  - 舊版 CLI（0.1.0）不認得 `--presence`，回 exit 2（`usage`）；mod 可據此退回不帶這個參數。
  - 新版 CLI 接上還沒重開的舊版 app（例如 bundle 已重新打包、執行中的仍是舊行程）：舊 app 照收請求但不計數，`state` 與 `status` 的輸出**沒有 `presence` 欄位**（CLI 不會補成 `{}`）。欄位缺席＝執行中的 app 不支援 presence。
  - 舊版 CLI 讀新版 app：照常輸出，只是沒有 `presence` 欄位。
- app 結束 → 串流結束：`--json` 時先輸出一行 `{"v":1,"type":"error","code":"not_running",…}`，exit 3。
- 不加 `--json`：每行 `<at> <state> <source|->`，presence 不為空時再接 ` <tag>=<n>,…`（例：`… idle - loop=2`）。

### `saymend say [--json] [-v 語音] [文字…]`

用「設定 › 朗讀」選的 provider（系統語音、MiniMax、OpenAI compatible）唸出文字，**阻塞到唸完**。

- 文字：有文字參數就用（以空白連接），沒有就讀 stdin（與 macOS 的 `say` 相同）。開頭是 `-` 的文字放在 `--` 後面，或走 stdin。超過 8000 字截掉；空白文字直接成功。
- `-v 語音`（也收 `--voice 語音`、`--voice=語音`）：macOS 的語音名稱，字母、數字、底線、空白與 `.()-`，1～64 字，不能以 `-` 開頭，不合法 exit 2。只用在系統語音；雲端 provider 用設定頁選的聲音，不看 `-v`。macOS `say` 的其他選項（`-f`、`-o`、`-r`…）一律 exit 2。
- 雲端 provider 失敗（HTTP 錯誤、餘額不足、逾時、音訊解不開）時，從失敗的那一段起改用系統語音唸完，仍 exit 0；stderr 印 `saymend: <原因>，改用系統語音`，HUD 也會提示（同一原因 60 秒內只提示一次，聽寫進行中不提示）。
- 成功：exit 0，不加 `--json` 時 stdout 沒有輸出；`--json` 輸出 `{"v":1,"type":"spoken","provider":"minimax","fallback":null}`（`provider`：`system`｜`minimax`｜`openAICompat`；`fallback`：退回系統語音時的原因）。
- 失敗（連系統語音也失敗，例如語音名稱不存在）：exit 1，`code` 為 `error`。
- SIGINT／SIGTERM 或行程被結束：連線關閉，app **立刻停止朗讀**（播放、合成中的 HTTP 請求、`say` 行程都會收掉），exit 5。
- 朗讀與聽寫互不影響，可以同時進行；多個 `say` 同時進行時會一起出聲（同時執行多個 macOS `say` 也是這樣）。
- 舊版 app 不認得 `say`：exit 2（`usage`）。saymend-voice mod 據此改用自己的系統語音。

### `saymend --version [--json]`

```
saymend CLI 0.2.0
Saymend.app 0.2.0
protocol v1
```

`--json`：`{"v":1,"cli":"0.2.0","app":"0.2.0","protocol":1}`。CLI 版本從它所在的 app bundle 的 Info.plist 讀（與 app 同一份）。app 沒在跑時 `app` 為 `null`（文字版印「（未執行）」），仍 exit 0。

### Exit codes

| code | 意義 | 對應的 error `code` |
|---|---|---|
| 0 | 成功 | — |
| 1 | 一般錯誤 | `error`、`unsupported_version`、`microphone_unavailable`（麥克風開不起來，非權限）、`asr_failed`（辨識引擎報錯）、`no_response`（app 10 秒內沒回應） |
| 2 | 用法錯誤 | `usage` |
| 3 | app 未執行（或中途結束） | `not_running` |
| 4 | 忙碌，或沒有可停／可取消的 CLI 聽寫 | `busy`、`nothing_to_stop` |
| 5 | 已取消 | `cancelled` |
| 6 | 沒偵測到說話／結果為空 | `no_speech`（從頭到尾沒判定開口）、`empty_result`（有開口但辨識不出字） |
| 7 | 模型未就緒或逾時 | `model_not_ready`（等本機模型時失敗、或沒選模型）、`timeout`（錄音結束後等辨識結果超過上限） |
| 8 | 權限不足 | `permission_denied`（麥克風權限被拒；尚未詢問過時會順手跳出系統授權視窗，這一次仍回 8） |

錯誤時若有 `--json`，另輸出一行 `{"v":1,"type":"error","code":"…","message":"…"}`（`message` 是給人看的中文說明，不要拿來比對）。

## 2. 線上協定 v1（app ⇄ CLI，內部實作）

- socket：`~/Library/Application Support/Saymend/control.sock`（環境變數 `SAYMEND_CONTROL_SOCKET` 可覆寫，app 與 CLI 用同一個解析）。
- 框架：NDJSON，UTF-8，`\n` 分行，一行上限 64 KiB。每個物件帶 `"v":1`；**版本先驗**，不符一律回 `unsupported_version` 並關閉連線。
- 一條連線一個請求（第一行）。`dictate` 連線之後可以再送 `{"v":1,"cmd":"cancel"}`（CLI 收到 SIGINT／SIGTERM 時送），其他後續行一律忽略。CLI 一定先寫出 `dictate` 才可能送這個 `cancel`——第一行的 `cancel` 是獨立的 `saymend cancel`，會取消**任何**進行中的 CLI 聽寫。
- 請求：`{"v":1,"cmd":"status|version|stop|cancel|events"}`；`{"v":1,"cmd":"say","text":"…","voice":"Meijia"|null}`（`voice` 不合法回 `usage`；文字超過 8000 字截掉；**連線斷了＝停止朗讀**）；`{"v":1,"cmd":"events","presence":"loop"}`（`presence` 可省略或為 `null`＝不宣告；不是字串或不符 `[a-z0-9_-]{1,32}` 回 `usage` 並關閉連線）；`{"v":1,"cmd":"dictate","maxSeconds":120,"silenceMs":0,"noSpeechSeconds":0,"polish":false}`（欄位可省略＝預設值；不合法回 `usage`）。
- 回覆：`status`（`{"v":1,"type":"status","state":…,"source":…,"modelReady":…,"presence":{…}}`）、`version`（`{"v":1,"type":"version","app":"0.2.0","protocol":1}`）、`spoken`（`{"v":1,"type":"spoken","provider":"minimax","fallback":null|"…"}`）、`started`、`partial`、`final`、`state`（`{"v":1,"type":"state","state":…,"source":…,"presence":{…},"at":…}`）、`ok`、`error`。`status`／`version`／`ok`／`spoken`／`final`／`error` 之後 app 關閉連線；`events` 不關。
- `presence` 是協定裡唯一的巢狀物件，值一律是整數。app 一律送；0.1.0 的 app 不送，解碼端把「欄位不存在」當成「對端不支援」，不當成 `{}`。
- presence 是往上相容的新增：沒有新的指令或訊息類型，協定版本仍是 v1。

### 安全邊界

這個介面能從別的行程開麥克風，所以：

1. socket 檔權限 **0600**。
2. 所在目錄 **0700**，且必須是目前使用者擁有，否則 app 拒絕啟動控制介面。預設路徑的目錄原本較寬鬆時，啟動時收緊成 0700；用 `SAYMEND_CONTROL_SOCKET` 覆寫的路徑**不替使用者改既有目錄的權限**（可能是家目錄），比 0700 寬就拒絕啟動。
3. 每條連線 accept 之後立刻 `getpeereid`，uid 不同就直接關閉，一個位元組都不回。CLI 端也驗 server 的 uid（縱深防禦）。
4. 路徑上若是**死掉的** socket（app 當掉留下的）就清掉重建；有人在 listen（另一個 Saymend 在跑）就不搶、只記 log；不是 socket 的檔案一律不刪。
5. **聽寫一定看得見**：CLI 聽寫中 HUD 顯示紅色麥克風＋音量條＋「CLI 聽寫中｜Esc 取消」，與熱鍵聽寫同一個浮條。遠端主機經橋接發起的聽寫改顯示「遠端 <主機> 聽寫中｜Esc 取消」（[remote_tw.md](remote_tw.md)）。

## 3. 與熱鍵聽寫的關係

CLI 聽寫與熱鍵聽寫共用同一組麥克風、辨識引擎與 HUD（辨識引擎同一時間只能跑一條串流），所以**互斥**：

| 情境 | 行為 |
|---|---|
| 熱鍵聽寫中、排空中、排隊中，或上一句潤飾還在途 | `dictate` → exit 4（`busy`） |
| 熱鍵聽寫結束後的 8 秒延續窗（沒有在途潤飾） | `dictate` 照常開始，並**封存延續窗**（同使用者活動）：CLI 的文字不會進那個欄位，不是延續；不封存的話延續窗到期會把 CLI 聽寫中的 HUD 一起收掉 |
| CLI 聽寫中按熱鍵（按住熱鍵按下，或點按熱鍵觸發） | **結束聽寫並定稿**（同鎖定聽寫時觸發點按熱鍵），文字交給等待中的 `dictate`；**不**開始熱鍵聽寫 |
| CLI 辨識／潤飾中按熱鍵 | 只提示「CLI 聽寫處理中」，不開始熱鍵聽寫 |
| CLI 聽寫任何階段按 Esc | **取消並丟棄**（`dictate` exit 5）。Esc 被吞掉、不傳給前景 App——與熱鍵聽寫中按 Esc 一致 |
| CLI 聽寫中打字、點滑鼠、切 App | 不影響（CLI 的文字不上屏，沒有東西要凍結） |

熱鍵聽寫、口頭修正、密碼欄位硬規則的行為都沒有改變。

### 密碼欄位規則（規格 §5.3）不適用於 CLI 聽寫

§5.3 的觸發條件是「聽寫的**目標**是聚焦中的密碼欄」：拒絕的理由是文字會被打進那個欄位，所以「不錄音、不送 LLM、不留歷史」。CLI 聽寫沒有目標欄位——結果在構造上就到不了任何欄位（這條路上根本沒有 inserter、不碰剪貼簿），焦點在哪裡和使用者說的話要去哪裡無關。套用它只會讓 saymend-voice mod 的 loop 模式（朗讀後自動聆聽並送出）在焦點剛好停在某個密碼欄（例如 1Password 解鎖框）時隨機失敗，換不到任何保護。詳見 ADR 0005。

### 歷史紀錄

照現有的「記錄聽寫歷史」設定記錄，歷史分頁的 App 欄顯示 **「CLI（saymend）」**，遠端主機發起的顯示 **「遠端 <主機>（saymend）」**（兩者的 `history_session.targetKind` 都是 `"cli"`）。

- 正常定稿：一列 `cliRaw`（不潤飾）或潤飾的結果類別（`newContent`／`degraded`…），session 的最終文字＝回給呼叫端的 `text`。
- 取消、失敗但已辨識出文字：一列 `outcomeDropped`，說明 `cli:<code>`。
- **沒有任何內容的嘗試（沒人說話就放棄）不開 session**：mod 的 loop 模式會反覆開這種聽寫，每次一筆空白紀錄會把歷史洗掉。
- 字幕幻覺（Whisper 在沒人聲時解出的罐頭語）與熱鍵聽寫同樣不算進結果，記一列 `insertSkipped`／`captionHallucination`。

## 4. 驗證紀錄（2026-11-26，`feat/control-cli`）

- 單元測試：`swift test` 全綠（SaymendCore 1005 項，含 1 項預設跳過的實音訊 harness；SaymendControl 41 項；SaymendApp 167 項）。新邏輯的測試在 `Tests/SaymendControlTests/`（協定字面形狀、參數、真 socket 的 server／client／權限／uid 拒絕／CLI exit code）與 `Tests/SaymendCoreTests/{EndpointDetector,CLIDictationController,ControlService}Tests.swift`。
- 實音訊 harness（預設跳過，`CLIDictationLiveHarness`）：`say -v Meijia` 合成的 7.2 秒中文語音，以即時速度、前後墊環境噪音餵進真的 WhisperKit（small）引擎，`--silence-ms 1200`：句中停頓沒被切斷，說完後約 0.5 秒（門檻＋tick）自動定稿；`raw` 簡體、`text` 經 OpenCC 轉繁。
- 實機（執行中的 Saymend.app、系統內建辨識引擎、真麥克風）：`status`、`events`（熱鍵與 CLI 兩種來源）、`--version`、`dictate` 的 `--max-seconds`／`--no-speech-seconds`、另一行程 `stop`／`cancel`、SIGINT、SIGTERM、`kill -9` CLI；熱鍵聽寫中與排空中 `dictate` 回 4、延續窗中 `dictate` 照常開始、CLI 聽寫中按熱鍵定稿、按 Esc 取消；socket 0600／目錄 0700。麥克風開關以 CoreAudio 的 per-process 屬性（`kAudioProcessPropertyIsRunningInput`）確認：每一種結束方式（含 `kill -9`）之後 Saymend 都不再收音。
- 真人實機（Eugene 本人，經 Claude Code 的 mod；系統內建辨識引擎、外接耳機麥克風、`--silence-ms 1500`，部分在帶 `--no-speech-seconds 10` 的 loop 模式下）：說話 → 靜音自動結束 → 文字回到 CLI 的完整路徑。以下只取自歷史資料庫與 app log 的 metadata，不含說話內容：
  - 2026-11-26 14:52～15:19（UTC）共 10 段 CLI 聽寫（`history_session.targetKind = cli`），每一段都有最終文字（`cliRaw`）。
  - 10 段的錄音結束原因全部是 `silence`（靜音自動結束），錄音長度 5.9～32.1 秒；最長那段 32 秒的話沒有在句中被切斷。
  - 人聲最大位準 1.0（頂到上限）；環境噪音底線 0.066～0.113，自適應門檻 0.165～0.282。
  - 同一期間另有一次由 `saymend cancel` 取消的聽寫（端點判斷尚未判定開口就被取消，不計入上面的 10 段）。
- **沒驗的**：`--polish` 沒有在實機上驗過，只有單元測試。

## 5. 驗證紀錄：presence（2026-11-27，`feat/control-presence`）

- 單元測試：`swift test` 全綠（SaymendCore 1016 項，含預設跳過的 harness；SaymendControl 54 項；SaymendApp 167 項）。
  - `Tests/SaymendControlTests/`：`events` 請求帶／不帶 `presence` 的字面形狀、不合法 tag 一律 malformed；`state`／`status` 含 `presence` 的字面形狀（只列大於 0、依 tag 排序）、0.1.0 app 不送 presence 時解成「不存在」且不補 `{}`；`--presence` 兩種寫法與任意順序、各種不合法輸入都是 exit 2；真 socket 的 CLI 輸出（JSON 與文字版）。
  - `Tests/SaymendCoreTests/ControlServiceTests.swift`：宣告者第一行就看得到自己、不宣告的連線不計數也不觸發廣播、presence 變化會廣播給所有連線（state／source 沒變也送）、斷線遞減並廣播、同一個 turn 內連上又斷不送一閃而過的值、同一條連線只算一次、`status` 帶 presence。
  - `Tests/SaymendCoreTests/ControlPresenceSocketTests.swift`：真 socket＋真 `ControlServer`＋真 `ControlService`，斷線經 server 偵測 EOF → `peerClosed` 的真實路徑遞減；線上送不合法 tag 回 `usage` 且不計數。
- 真 CLI 行程（預設跳過的 `ControlPresenceCLIProcessHarness`；`SAYMEND_CLI_BINARY=<新版 CLI> SAYMEND_OLD_CLI_BINARY=<0.1.0 CLI>`）：起兩個 `saymend events --json --presence loop` 與一個不宣告的觀察者，觀察者看到 `{}` → `{"loop":2}`；`kill -9` 其中一個 → `{"loop":1}`；另一個收 SIGTERM（exit 5）→ `{}`；`status --json` 帶 `"presence":{}`；不合法 tag exit 2。0.1.0 的 CLI：`events --json --presence loop` exit 2；`events --json` 接新版 app 照常輸出、沒有 `presence` 欄位。
- **沒驗的**：沒有在執行中的 Saymend.app（實機打包版）上驗；沒有接 mod 驗證它的退回路徑。

## 6. 驗證紀錄：朗讀 `saymend say`（2026-12-01～02，`feat/tts-providers`，PR #105）

- 單元測試：`swift test` 全綠（SaymendCore 1118 項，含預設跳過的 harness；SaymendControl 66 項；SaymendApp 175 項）。新增的測試：
  - `Tests/SaymendControlTests/SayCommandTests.swift`：`say` 請求與 `spoken` 回覆的字面形狀；`-v`／`--voice`／`--voice=`／`--` 的寫法，以及不合法參數回 exit 2；真 socket 的 CLI 端到端，退回時 stderr 印原因、仍 exit 0。
  - `Tests/SaymendCoreTests/SpeechProviderTests.swift`：MiniMax 與 OpenAI compatible 的 request 欄位、錯誤碼對應；服務回「不支援 mp3」時自動改要 wav；模型清單解析；依檔頭判斷 mp3／wav。
  - `Tests/SaymendCoreTests/SpeechServiceTests.swift`：切段、播放時預先合成下一段、從失敗的那一段起退回系統語音、試聽不退回、取消、雲端 provider 不看 `-v`。同一個檔案另有 `SpeechTextSplitterTests`、`SystemSayRunnerTests`、`SpeechSettingsTests`。
  - `Tests/SaymendCoreTests/ControlServiceSpeechTests.swift`：連線斷了就停止朗讀，也不再回任何東西。
- mutation 9 項全部被抓到：拿掉退回、退回時從頭唸、拿掉預先合成、雲端 provider 照 `-v` 改用系統語音、斷線不取消（控制介面與遠端橋接各一項）、speed 一律送出、CLI 不印退回原因、遠端 client 不轉 `saymend say`。
- 預設跳過的 harness：
  - `OpenRouterLiveHarness`（`SAYMEND_OPENROUTER_KEY=<key>`）：對真的 OpenRouter 只合成、不播放。模型清單列出各模型支援的語音；`hexgrad/kokoro-82m` 回 mp3；`google/gemini-2.5-flash-tts` 自動改要 wav；語音名稱填錯時，錯誤訊息講得出原因。
  - `SpeechSettingsSnapshot`（`SAYMEND_SNAPSHOT_DIR=<資料夾>`）：三個 provider 的設定頁畫成 PNG，檢查過版面。
- 實機（Eugene；含 #105 的打包版，裝在 `/Applications`）：
  - 「設定 › 朗讀」三種 provider 的試聽都有出聲：系統語音、MiniMax、OpenAI compatible（OpenRouter）。
  - 退回：把 MiniMax 的 API key 故意改錯，再讓 Claude Code 朗讀一則回覆。app log 記下 MiniMax 回「API key 無效」（1004），接著改用系統語音唸完，HUD 也顯示了原因。
  - Claude Code 的 saymend-voice 0.8.1 沒設 `speaker`：`/saymend status` 顯示 `speaker: saymend say`，回覆經 `saymend say` 唸出來。遠端主機的情境見 [remote_tw.md](remote_tw.md) 第 8 節。
- **沒驗的**：
  - OpenAI 官方的 API 沒有實機試過；OpenAI compatible 只試了 OpenRouter。
  - 朗讀到一半中斷（CLI 被結束、連線斷了）只有自動化測試，實機上沒有刻意驗過。
