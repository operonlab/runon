<p align="center"><img src="assets/icon/icon-512.png" width="128" alt="Runon 圖示：一隻琴鳥"></p>

<h1 align="center">Runon</h1>

<p align="center"><b>一直開著的語音輸入，字直接打在游標那裡。</b></p>

<p align="center"><a href="README.md">English</a> · 繁體中文 · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a></p>

Runon 是 Mac 選單列上的小程式。按 ⌥Z 開始講話，字就出現在游標的位置，用哪個 App 都可以。中間停下來想一想也不會斷。
辨識用的是 Apple 自己的技術，在你的 Mac 上完成。

<p align="center"><img src="docs/lamp.png" width="740" alt="收音時螢幕上方的紅燈，四種語言"></p>

## 它會做什麼

- **一直開著。** 停頓不會結束。安靜 30 秒就待命，再開口就接著聽；安靜 30 分鐘才停止。
- **打在游標位置。** 不跳視窗、不搶焦點，也絕對不會替你按 Enter。
- **看得出有沒有在聽。** 每個螢幕的選單列中間都有一顆紅燈。
- **兩種語言，一個鍵。** 設好第二種語言，講到一半按 ⌥X 就換。
- **自己的字典。** 人名和術語可以設定「聽到什麼、要寫成什麼」，下一句就生效。
- **盡量不掉字。** 打不進去的字會留在視窗裡。萬一當掉，下次打開會把最後那段錄音轉成字。

## 安裝

1. 從 [Releases](https://github.com/operonlab/runon/releases) 下載 `Runon-<版本>.dmg`，打開後把 Runon 拖進「應用程式」。
2. 打開 Runon。它沒有經過 Apple 公證，第一次會被擋下來：到「系統設定」›「隱私權與安全性」，按「強制打開」。
3. 按 ⌥Z，允許使用麥克風，再把畫面上的圖示拖進「輔助使用」清單。macOS 規定要有這個權限，才能把字打進別的 App。

每一版都用同一張憑證簽章，macOS 就是靠它認權限的，所以更新後應該不會再問一次。

需要 macOS 27 和 Apple 晶片。

## 快捷鍵

| 按鍵 | 作用 |
|---|---|
| ⌥Z | 開始或停止 |
| ⌥X | 在兩種語言之間切換（設了第二種語言才有） |

想換成別的字母（一定要搭配 ⌥）：

```bash
defaults write com.operonlab.runon hotKey s
defaults write com.operonlab.runon switchKey d
```

## 語言

介面有繁體中文、英文、日文、韓文，跟著你的 Mac 走。

聽寫可以用 Apple 支援的所有語言，連同地區有 50 多種。一開始用 Mac 的語言，要換就到選單的「聽寫語言」。Mac 上還沒有的語言，第一次用會先向 Apple 下載。

| 用合成語音測過 | 沒測過 |
|---|---|
| 中文（台灣）、英文（美國）、日文、韓文 | 其他全部 |

一次只聽一種語言。中文句子裡夾幾個英文詞通常聽得懂，聽錯的可以加進字典。要講一整句別的語言，先按 ⌥X。

日文和韓文介面還沒有母語者看過，歡迎指正。

## 隱私

| | |
|---|---|
| 聲音 | 在你的 Mac 上辨識，變成字之後就刪掉 |
| 文字 | 講過的內容會記在 `~/Library/Application Support/Runon`，要自己刪 |
| 紀錄檔 | `~/Library/Logs/Runon/events.log` 記開始和停止的時間，還有收音時切換過哪些 App，不記內容 |
| 網路 | 只有向 Apple 下載語言時會用到。不用帳號，也不收集資料 |
| 剪貼簿 | Runon 用貼上的方式打字，貼完會把你原本複製的東西放回去 |

## 已知的限制

- 字是邊講邊打的，打出去就不會再改。辨識偶爾會事後改變主意，這時打出去的那個字就留著了。
- 停頓的地方如果辨識沒給標點，Runon 會留一個空格。
- 密碼欄打不進去。

## 自己建置

需要 Xcode 27 和 Python 3：

```bash
scripts/test.sh
RUNON_SIGN_IDENTITY=- scripts/make-app.sh    # dist/Runon.app
```

臨時簽章（`-`）每次建置都不一樣，macOS 會每次重新要權限。用自己的憑證就不會。

## 為什麼是琴鳥

琴鳥聽見森林裡的聲音，就能唱出來。

## 授權

[MIT](LICENSE)。有空就維護，歡迎回報問題和送 PR。
