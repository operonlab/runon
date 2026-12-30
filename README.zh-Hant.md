<p align="center"><img src="assets/icon/icon-512.png" width="128" alt="Runon 圖示：一隻琴鳥"></p>

<h1 align="center">Runon</h1>

<p align="center"><b>一直開著的語音輸入，字直接打在游標那裡。</b></p>

<p align="center"><a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue"></a> <img alt="macOS 27" src="https://img.shields.io/badge/macOS-27%2B-black"> <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-arm64-555"> <a href="https://github.com/operonlab/runon/releases"><img alt="Release" src="https://img.shields.io/github/v/release/operonlab/runon"></a></p>

<p align="center"><a href="README.md">English</a> · 繁體中文 · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a></p>

Runon 是 Mac 選單列上的小程式。按 ⌥Z 開始講話，字就出現在游標的位置，用哪個 App 都可以。中間停下來想一想也不會斷。
辨識用的是 Apple 自己的技術，在你的 Mac 上完成。

> **目前狀態：早期版本（0.1）。** 剛推出，到現在只在一台 Mac 上用過，難免有粗糙的地方。

<p align="center"><img src="docs/lamp.png" width="740" alt="收音時螢幕上方的紅燈，四種語言"></p>

## 特點

- **一直開著。** 停頓不會結束。安靜 30 秒就待命，再開口就接著聽；安靜 30 分鐘才停止。
- **打在游標位置。** 不跳視窗、不搶焦點，也絕對不會替你按 Enter。
- **看得出有沒有在聽。** 每個螢幕的選單列中間都有一顆紅燈。
- **兩種語言，一個鍵。** 設好第二種語言，講到一半按 ⌥X 就換。
- **自己的字典。** 人名和術語可以設定「聽到什麼、要寫成什麼」，下一句就生效。
- **盡量不掉字。** 打不進去的字會留在視窗裡。萬一當掉，下次打開會把最後那段錄音轉成字。

## 畫面

| 沒送出的字和字典 | 開權限 |
|---|---|
| <img src="docs/screenshots/zh-Hant-window.png" alt="視窗裡有一句沒打出去的話，下面是字典"> | <img src="docs/screenshots/zh-Hant-guide.png" alt="可以拖進「輔助使用」清單的 Runon 圖示"> |

## 為什麼是琴鳥

琴鳥聽見森林裡的聲音，就能唱出來。

## 安裝

| | macOS 27 以上，Apple 晶片 |
|---|---|
| 下載 | 用 Homebrew，或從 [Releases](https://github.com/operonlab/runon/releases) 拿 `Runon-<版本>.dmg`，把 Runon 拖進「應用程式」 |
| 第一次打開 | 用 Homebrew 裝的可以直接打開。從 DMG 裝的沒有經過 Apple 公證，要到「系統設定」›「隱私權與安全性」按「強制打開」 |
| 權限 | 「麥克風」，還有把字打進別的 App 要用的「輔助使用」 |
| 更新 | `brew upgrade --cask runon`，或先結束 Runon，再換掉「應用程式」裡的舊版 |

```bash
brew install --cask operonlab/tap/runon
```

第一次按 ⌥Z，Runon 會帶你開好這兩個權限：先允許麥克風，再把畫面上的圖示拖進「輔助使用」清單。每一版都用同一張憑證簽章，更新後權限會留著。

## 快捷鍵

| 按鍵 | 作用 |
|---|---|
| ⌥Z | 開始或停止 |
| ⌥X | 在兩種語言之間切換（設了第二種語言才有） |

兩個按鍵都可以在「設定 › 聽寫 › 快捷鍵」直接改（一律搭配 ⌥），兩者不能選同一個。

## 語言

介面有繁體中文、英文、日文、韓文，跟著你的 Mac 走。

聽寫可以用 Apple 支援的所有語言，連同地區有 50 多種。一開始用 Mac 的語言，要換就到「設定 › 聽寫 › 聽寫語言」。Mac 上還沒有的語言，第一次用會先向 Apple 下載。

| 用合成語音測過 | 沒測過 |
|---|---|
| 中文（台灣）、英文（美國）、日文、韓文 | 其他全部 |

一次只聽一種語言。中文句子裡夾幾個英文詞通常聽得懂，聽錯的可以加進字典。要講一整句別的語言，先按 ⌥X。

日文和韓文介面還沒有母語者看過，歡迎指正。

## 隱私與網路

| | |
|---|---|
| 聲音 | 在你的 Mac 上辨識，變成字之後就刪掉 |
| 文字 | 講過的內容會記在 `~/Library/Application Support/Runon`，要自己刪 |
| 紀錄檔 | `~/Library/Logs/Runon/events.log`（最多留 5 份，各 1 MB）記開始、停止、中斷、錯誤、設定改變、麥克風的名稱，還有收音時切換過哪些 App；不記你講的話、字典的詞、剪貼簿或視窗標題 |
| 網路 | 第一次用某語言時向 Apple 下載；只有開啟「自動檢查更新」或按下「檢查更新」時才會問 GitHub 有沒有新版，不帶任何內容。不用帳號，也不收集資料 |
| 剪貼簿 | Runon 用貼上的方式打字，貼完會把你原本複製的東西放回去 |

## 依發音校正錯字（選用）

字典先照字面替換後，Runon 可以把結果交給 `phonofix`，拿字典裡正確的詞比發音，補救還沒列過的聽錯寫法。只在本機執行，預設關閉。

安裝 `phonofix`（0.2.1 以上），再到「設定 › 聽寫」開啟「沒教過的錯字也校正」：

```bash
brew install operonlab/tap/phonofix
```

「設定 › 總覽」與草稿視窗都會列出最近改過的字，不想再改某個字可以按「別再改這個」。

## 已知的限制

- 字是邊講邊打的，打出去就不會再改。辨識偶爾會事後改變主意，這時打出去的那個字就留著了。
- 停頓的地方如果辨識沒給標點，Runon 會留一個空格。
- 密碼欄打不進去。

## 疑難排解

| 狀況 | 檢查 |
|---|---|
| 按 ⌥Z 沒反應 | 可能被別的 App 用掉了。打開選單，有 ⚠ 的那行會說明。要換字母，看[快捷鍵](#快捷鍵) |
| 有在收音，字卻沒出來 | 「系統設定」›「隱私權與安全性」›「輔助使用」裡的 Runon 有沒有打開，游標是不是在可以打字的地方。沒打出去的字在視窗裡 |
| 某個語言開不起來 | 第一次用要下載，需要網路 |
| 常聽錯某些詞 | 加進字典。環境安靜最有幫助 |
| 紀錄檔 | `~/Library/Logs/Runon/events.log` |

### 回報問題

打開「設定」›「進階」，按「拷貝診斷資訊」（或在終端機跑 `Runon diagnose`）。內容包含版本、macOS、機型、權限、設定、字典筆數和最近 200 筆紀錄，不會有你講過的話或字典的詞。按「拷貝診斷資訊」時也會在紀錄最後記一筆 `report`，方便對時間。

## 從原始碼建置

需要 Xcode 27 和 Python 3：

```bash
scripts/test.sh
RUNON_SIGN_IDENTITY=- scripts/make-app.sh    # dist/Runon.app
```

臨時簽章（`-`）每次建置都不一樣，macOS 會每次重新要權限。用自己的憑證就不會。

## 支援

有空就維護，歡迎回報問題和送 PR，但不保證多久回覆。更新內容記在 [CHANGELOG.md](CHANGELOG.md)（英文）。

## 授權

[MIT](LICENSE)
