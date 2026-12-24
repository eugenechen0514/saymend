<p align="center">
  <img src="Resources/AppIcon.png" width="112" alt="Saymend 的 app icon">
</p>

<h1 align="center">Saymend</h1>

<p align="center"><em>Say it. Consider it mended.</em></p>

<p align="center">
  macOS 的語音輸入工具。你一說完，文字就整理好了；<br>
  要改哪裡，直接說，文字原地更新。
</p>

<p align="center">
  <a href="https://eugenechen0514.github.io/saymend/zh-tw/">產品網站（影片有聲音）</a> ·
  <a href="#開始使用">開始使用</a> ·
  <a href="docs/usage_tw.md">使用說明</a> ·
  <a href="README.md">English</a>
</p>

![在 TextEdit 口述會議通知，再用說的把「下週二」改成「下週三」](docs/media/demo-mend.zh.webp)

## 要解決的問題

語音輸入總是差最後一步。它把話變成字，剩下的還是你的事：

- **拿到的是逐字稿，不是文章。**「呃」「那個」、說錯重講、聽錯的字，全部進了欄位，再由你動手清。
- **錯一個字，就得回去拿滑鼠。** 明明在用說的，卻要停下來對準那個字、選起來、重打。
- **用 coding agent，還是得一直打字。** 好的 prompt 往往很長；回覆也要你坐在螢幕前才看得到。

Saymend 讓這最後一步也用說的完成。

## 特色

### 要改哪裡，直接說

一句話寫進欄位後的 8 秒內，直接說要怎麼改，例如「前面的下週二改成下週三」。Saymend 會分辨這是修改指令，不是要接著輸入的內容，然後原地改好，就像上面的影片。說「復原上一步」就回到上一版。

### 選起來，說你要怎麼改

選取文字、按住熱鍵、說出指令，選取的文字就原地改寫。

![選取一段中文訊息，說「翻譯成英文，語氣正式一點」，選取的文字換成英文](docs/media/demo-rewrite.zh.webp)

### 還有

- **模式**：聽寫整理、逐字稿、可回答的助理、精簡正式改寫。也能自訂模式，並綁定到特定 App。
- **詞彙表**：列出人名、術語和常見的誤聽寫法，語音辨識和語言模型都會參考。
- **依 App 調整**：Slack 口語、郵件正式、終端機不加標點。
- **引擎由你選**：

| 工作 | 在你的 Mac 上 | 透過網路 |
| --- | --- | --- |
| 語音辨識 | Apple SpeechAnalyzer（預設），或 WhisperKit（自備模型） | 相容 OpenAI `audio/transcriptions` 的端點 |
| 潤飾與修改 | Ollama、LM Studio 等本機服務 | OpenAI-compatible 端點，或透過 `claude` 指令沿用 Claude Code 的登入 |
| 朗讀 | macOS 系統語音（預設） | MiniMax，或 OpenAI-compatible 的語音服務 |

沒有設定語言模型也能聽寫，只是保留原始轉錄。

## 用說的操作 Claude Code

裝上 [`saymend-voice`](https://github.com/eugenechen0514/claude-code-mods/tree/main/mods/saymend-voice) 這個 mod 後，你說出 prompt，Claude Code 做事，Saymend 朗讀回覆，接著再聽你說。

![和 Claude Code 的語音對話：先提問、聽回覆，再用說的請它改程式](docs/media/demo-claude-code.zh.webp)

[到網站看有聲音的版本](https://eugenechen0514.github.io/saymend/zh-tw/#claude-code)。安裝時先開著 Saymend，再到 Claude Code 輸入：

```
/plugin install saymend-voice --marketplace eugenechen0514/claude-code-mods
```

**也可以照常打字，只用聽的。** 輸入 `/saymend read`，目前這個 session 每次回覆完就會唸給你聽，Claude Code 做事時你不必盯著螢幕。這是以 session 為單位的設定：想跟哪一個就在哪一個打開，其他的不會出聲。code block 和表格會略過不唸。

| 指令 | 作用 |
| --- | --- |
| `/listen` | 聽一段話，停頓後就送出 |
| `/saymend read` | 這個 session 每次回覆都朗讀 |
| `/saymend loop` | 朗讀回覆、接著聽、送出，一直重複，直到你說「停止語音」 |
| `/saymend off` | 關閉這個 session 的語音 |

Claude Code 在 SSH 連過去的主機上也能用，麥克風和喇叭仍在你的 Mac，見 [docs/remote_tw.md](docs/remote_tw.md)。想自己整合，可以用 `saymend` CLI，見 [docs/control-interface_tw.md](docs/control-interface_tw.md)。

## 開始使用

目前沒有下載版，要自己編譯。需要 macOS 26 以上和 Xcode 26 toolchain。

```sh
git clone https://github.com/eugenechen0514/saymend.git
cd saymend
./Scripts/make-app.sh
open /Applications/Saymend.app
```

1. macOS 詢問時，允許「輔助使用」「麥克風」「語音辨識」。
2. 點進任何文字欄位，按住右 Command 說話，說完放開。
3. 要潤飾和口頭修正，到設定頁選一個語言模型。

語音辨識預設為 zh-TW。所有設定的細節見[使用說明](docs/usage_tw.md)，遇到問題見[疑難排解](docs/usage_tw.md#疑難排解)。

## 它不會做的事

- **在密碼欄位聽寫。** 說到一半焦點移進密碼欄位，聽寫會立刻停止。那句話不會寫入、不進剪貼簿，也不送去潤飾。
- **寫進別的欄位。** 每次寫入前都會確認焦點。焦點已經換了，那句話就改放剪貼簿，並提示你。
- **改掉你自己打的字。** 聽寫途中只要你打字或點滑鼠，這一段就凍結。
- **寫入格式不對的模型回應。** 不符合規定格式的回應，會在寫進文字之前就被擋下。這不代表模型永遠不會被誤導，見[已知限制](docs/usage_tw.md#核心模式與安全邊界)。

## 開發

```sh
swift build
swift test
```

產品網站在 `site/`，由 `main` 部署到 GitHub Pages。網站和本頁的影片都是實際操作的錄影，沒有加速；說話的是合成語音，經虛擬麥克風送進 Saymend。

## 授權

MIT，見 [LICENSE](LICENSE)。產品概念的靈感來自 [Soink](https://www.soink.ai/)，一款 Mac 語音鍵盤。
