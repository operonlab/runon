<p align="center"><img src="assets/icon/icon-512.png" width="128" alt="Runonのアイコン：コトドリ"></p>

<h1 align="center">Runon</h1>

<p align="center"><b>つけたままにできる音声入力。文字はカーソルの位置に入ります。</b></p>

<p align="center"><a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue"></a> <img alt="macOS 27" src="https://img.shields.io/badge/macOS-27%2B-black"> <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-arm64-555"> <a href="https://github.com/operonlab/runon/releases"><img alt="Release" src="https://img.shields.io/github/v/release/operonlab/runon"></a></p>

<p align="center"><a href="README.md">English</a> · <a href="README.zh-Hant.md">繁體中文</a> · 日本語 · <a href="README.ko.md">한국어</a></p>

RunonはMacのメニューバーで動く小さなアプリです。⌥Zを押して話すと、使用中のアプリのカーソル位置に文字が入ります。
途中で黙っても終了しません。認識にはAppleの技術を使い、Mac上で処理します。

> **現在の状態：初期バージョン（0.1）。** 公開したばかりで、これまで1台のMacで使っただけです。粗い部分があります。

<p align="center"><img src="docs/lamp.png" width="740" alt="聞き取り中に画面上部に出る赤いランプ（4言語）"></p>

## 特長

- **つけたまま使えます。** 30秒静かだと待機し、話すと再開します。30分静かだと停止します。
- **カーソルの位置に入力します。** ウインドウは開かず、フォーカスも奪いません。Returnキーを押すこともありません。
- **聞き取り中かどうかがわかります。** すべての画面のメニューバー中央に赤いランプが出ます。
- **2つの言語をキー1つで。** 2つ目の言語を設定すると、話の途中でも⌥Xで切り替えられます。
- **自分の辞書。** 名前や用語の「聞こえ方」と「書き方」を登録できます。次の文から適用されます。
- **できるだけ文字を失いません。** 入力できなかった文字はウインドウに残ります。異常終了したときは、次回の起動時に最後の録音を文字にします。

## 画面

| 未送信の文字と辞書 | 許可の手順 |
|---|---|
| <img src="docs/screenshots/ja-window.png" alt="入力できなかった文と、その下の辞書"> | <img src="docs/screenshots/ja-guide.png" alt="「アクセシビリティ」のリストへドラッグするRunonのアイコン"> |

## なぜコトドリか

コトドリは、森で聞いた音をそのまま歌にします。

## インストール

| | macOS 27以降、Appleシリコン |
|---|---|
| 入手 | Homebrew、または[Releases](https://github.com/operonlab/runon/releases)の`Runon-<バージョン>.dmg`を開き、Runonを「アプリケーション」へドラッグ |
| 初回の起動 | Homebrewならそのまま開けます。DMGの場合はAppleの公証を受けていません。「システム設定」›「プライバシーとセキュリティ」で「このまま開く」を選択 |
| 許可 | 「マイク」と、ほかのアプリに入力するための「アクセシビリティ」 |
| アップデート | `brew upgrade --cask runon`、またはRunonを終了し、「アプリケーション」のRunonを新しいものに置き換える |

```bash
brew install --cask operonlab/tap/runon
```

最初に⌥Zを押すと、Runonが2つの許可を案内します。マイクを許可し、表示されたアイコンを「アクセシビリティ」のリストへドラッグしてください。どのバージョンも同じ証明書で署名しているため、アップデート後も許可は残ります。

## ショートカット

| キー | 動作 |
|---|---|
| ⌥Z | 開始／停止 |
| ⌥X | 2つの言語を切り替える（2つ目を設定したときのみ） |

ほかの文字に変えるには（必ず⌥と組み合わせます）：

```bash
defaults write com.operonlab.runon hotKey s
defaults write com.operonlab.runon switchKey d
```

## 言語

画面は日本語、英語、繁体字中国語、韓国語で、Macの言語に合わせます。

音声入力は、Appleの音声入力が対応するすべての言語（地域を含めて50以上）で使えます。最初はMacの言語になり、メニューの「音声入力の言語」で変更できます。Macにない言語は、初回にAppleからダウンロードします。

| 合成音声でテスト済み | 未テスト |
|---|---|
| 中国語（台湾）、英語（米国）、日本語、韓国語 | その他すべて |

一度に聞き取るのは1つの言語です。別の言語で1文まるごと話すときは、先に⌥Xを押してください。

日本語と韓国語の画面は、母語話者の確認を受けていません。訂正を歓迎します。

## プライバシーと通信

| | |
|---|---|
| 音声 | Mac上で認識し、文字になったら削除します |
| 文字 | 話した内容の記録は、削除するまで`~/Library/Application Support/Runon`に残ります |
| ログ | `~/Library/Logs/Runon/events.log`に、開始と停止の時刻、聞き取り中に前面になったアプリを記録します。内容は記録しません |
| 通信 | Appleから言語をダウンロードするときだけです。アカウントも情報収集もありません |
| クリップボード | ペーストで入力し、そのあと元の内容に戻します |

## 発音による誤変換補正（任意）

辞書の置換のあとで、`phonofix`を使って登録していない誤変換を辞書の正しい語の発音と照らし合わせて補正できます。Mac上だけで動き、既定ではオフです。

`phonofix`（0.2.1以降）をインストールしてから、Runonメニューの「未登録の誤字も音で補正」をオンにします。

```bash
brew install operonlab/tap/phonofix
```

最近の補正はウインドウに表示され、「今後この語は補正しない」で除外できます。

## 既知の制限

- 文字は話している途中で入力し、あとから直しません。入力したあとに認識結果が変わることがあります。
- パスワード欄には入力できません。

## 困ったときは

| 症状 | 確認すること |
|---|---|
| ⌥Zを押しても反応しない | ほかのアプリが使っている可能性があります。メニューの⚠の行を確認し、[ショートカット](#ショートカット)の方法で別の文字に変えてください |
| 聞き取っているのに入力されない | 「アクセシビリティ」でRunonがオンか、カーソルが入力できる場所にあるか。入力できなかった文字はウインドウにあります |
| ある言語で始まらない | 初回はダウンロードのためネットワーク接続が必要です |
| 特定の語をよく間違える | 辞書に追加してください |
| ログ | `~/Library/Logs/Runon/events.log` |

## ソースからビルド

Xcode 27とPython 3が必要です。

```bash
scripts/test.sh
RUNON_SIGN_IDENTITY=- scripts/make-app.sh    # dist/Runon.app
```

## サポート

できる範囲で保守しています。IssueとPull Requestを歓迎しますが、返信の時期は約束できません。変更点は[CHANGELOG.md](CHANGELOG.md)（英語）にあります。

## ライセンス

[MIT](LICENSE)
