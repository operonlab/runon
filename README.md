<p align="center"><img src="assets/icon/icon-512.png" width="128" alt="Runon icon: a lyrebird"></p>

<h1 align="center">Runon</h1>

<p align="center"><b>Dictation that stays on and types where your cursor is.</b></p>

<p align="center"><a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue"></a> <img alt="macOS 27 or later" src="https://img.shields.io/badge/macOS-27%2B-black"> <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-arm64-555"> <a href="https://github.com/operonlab/runon/releases"><img alt="Latest release" src="https://img.shields.io/github/v/release/operonlab/runon"></a></p>

<p align="center">English · <a href="README.zh-Hant.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a></p>

Runon is a small menu bar app for the Mac. Press ⌥Z and talk; the words appear at your cursor, in
whatever app you are using. It keeps listening through pauses, for as long as you keep coming back to
it. Recognition is Apple's own and runs on your Mac.

<p align="center"><img src="docs/lamp.png" width="740" alt="The red lamp at the top of the screen while Runon listens, in four languages"></p>

## What it does

- **Stays on.** A pause does not end it. After 30 seconds of quiet it stands by and picks up when you
  speak again; after 30 minutes of quiet it stops.
- **Types at the cursor.** No window opens and nothing takes the focus. Runon never presses Return.
- **Shows that it is listening.** A red lamp sits in the middle of the menu bar, on every screen.
- **Two languages, one key.** Set a second language and press ⌥X to change while you talk.
- **Your own words.** A dictionary for names and terms: what was heard, and what to write instead.
  Changes apply from the next sentence.
- **Loses nothing it can help.** Text that could not be typed waits in a window. After a crash, the
  last recording is turned into text at the next start.

## Install

1. Download `Runon-<version>.dmg` from [Releases](https://github.com/operonlab/runon/releases), open it
   and drag Runon to Applications.
2. Open Runon. It is not notarized by Apple, so macOS blocks the first launch: go to System Settings ›
   Privacy & Security and choose **Open Anyway**.
3. Press ⌥Z. Allow the microphone, then drag the icon Runon shows you into the **Accessibility** list.
   macOS requires that before an app may type into others.

Every release is signed with the same certificate, which is what macOS ties these permissions to, so an
update should not ask again.

Requires macOS 27 and Apple silicon.

## Shortcuts

| Key | Does |
|---|---|
| ⌥Z | Start or stop |
| ⌥X | Change between your two languages (only once a second one is set) |

To use other letters, always together with ⌥:

```bash
defaults write com.operonlab.runon hotKey s
defaults write com.operonlab.runon switchKey d
```

## Languages

The interface is in English, Traditional Chinese, Japanese and Korean and follows your Mac.

You can dictate in every language Apple's dictation offers, more than 50 languages and regions. Runon
starts with your Mac's language; choose another under **Dictation Language**. A language that is not on
your Mac yet is downloaded from Apple the first time.

| Tested with synthetic speech | Not tested |
|---|---|
| Chinese (Taiwan), English (US), Japanese, Korean | All others |

One language is heard at a time. A few English words inside a Chinese sentence usually come through, and
the dictionary helps with the ones that do not. For a whole sentence in another language, press ⌥X first.

The Japanese and Korean interface texts have not been checked by a native speaker. Corrections are
welcome.

## Privacy

| | |
|---|---|
| Sound | Recognized on your Mac. Kept on disk only until it has become text |
| Text | A journal of what you dictated stays in `~/Library/Application Support/Runon` until you delete it |
| Log | `~/Library/Logs/Runon/events.log` notes when Runon started and stopped and which apps came to the front while it listened, never the text |
| Network | Only to download a language from Apple. No account, no telemetry |
| Clipboard | Runon pastes, then puts back what you had copied |

## Known limits

- Text is typed while you are still speaking and is not changed afterwards. Now and then the recognizer
  thinks better of a word after it was typed.
- Where the recognizer leaves no punctuation at a pause, Runon leaves a space.
- Nothing can be typed into password fields.

## Build it yourself

With Xcode 27 and Python 3:

```bash
scripts/test.sh
RUNON_SIGN_IDENTITY=- scripts/make-app.sh    # dist/Runon.app
```

An ad-hoc signature (`-`) changes with every build, so macOS asks for the permissions again each time. Use
a certificate of your own to avoid that.

## Why a lyrebird

A lyrebird listens to the forest and gives back what it hears.

## License

[MIT](LICENSE). Maintained on a best-effort basis; issues and pull requests are welcome.
