<p align="center"><img src="assets/icon/icon-512.png" width="128" alt="Runon icon: a lyrebird"></p>

<h1 align="center">Runon</h1>

<p align="center"><b>Dictation that stays on and types where your cursor is.</b></p>

<p align="center"><a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue"></a> <img alt="macOS 27 or later" src="https://img.shields.io/badge/macOS-27%2B-black"> <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-arm64-555"> <a href="https://github.com/operonlab/runon/releases"><img alt="Latest release" src="https://img.shields.io/github/v/release/operonlab/runon"></a></p>

<p align="center">English · <a href="README.zh-Hant.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a></p>

Runon is a small menu bar app for the Mac. Press ⌥Z and talk; the words appear at your cursor, in
whatever app you are using. It keeps listening through pauses, for as long as you keep coming back to
it. Recognition is Apple's own and runs on your Mac.

> **Status: early (0.1).** New, and so far used on one Mac. Expect rough edges.

<p align="center"><img src="docs/lamp.png" width="740" alt="The red lamp at the top of the screen while Runon listens, in four languages"></p>

## What sets it apart

- **Stays on.** A pause does not end it. After 30 seconds of quiet it stands by and picks up when you
  speak again; after 30 minutes of quiet it stops.
- **Types at the cursor.** No window opens and nothing takes the focus. Runon never presses Return.
- **Shows that it is listening.** A red lamp sits in the middle of the menu bar, on every screen.
- **Two languages, one key.** Set a second language and press ⌥X to change while you talk.
- **Your own words.** A dictionary for names and terms: what was heard, and what to write instead.
  Changes apply from the next sentence.
- **Loses nothing it can help.** Text that could not be typed waits in a window. After a crash, the
  last recording is turned into text at the next start.

## The app

| Unsent text and dictionary | Permission step |
|---|---|
| <img src="docs/screenshots/en-window.png" alt="The window with a sentence that could not be typed, and the dictionary row below it"> | <img src="docs/screenshots/en-guide.png" alt="The panel with the Runon icon to drag into the Accessibility list"> |

## Why a lyrebird

A lyrebird listens to the forest and gives back what it hears.

## Install

| | macOS 27 or later, Apple silicon |
|---|---|
| Get it | Homebrew, or `Runon-<version>.dmg` from [Releases](https://github.com/operonlab/runon/releases): drag Runon to Applications |
| First launch | From Homebrew it just opens. From the disk image: not notarized by Apple, so System Settings › Privacy & Security › **Open Anyway** |
| Allow | **Microphone**, and **Accessibility** to type into other apps |
| Update | `brew upgrade --cask runon`, or quit Runon and replace it in Applications |

```bash
brew install --cask operonlab/tap/runon
```

Press ⌥Z the first time and Runon leads you through both permissions: allow the microphone, then drag the
icon it shows you into the Accessibility list. Every release is signed with the same certificate, so updates
keep the permissions.

## Shortcuts

| Key | Does |
|---|---|
| ⌥Z | Start or stop |
| ⌥X | Change between your two languages (only once a second one is set) |

Change both letters in **Settings › Dictation › Shortcuts** (always together with ⌥). The two shortcuts
cannot use the same key.

## Languages

The interface is in English, Traditional Chinese, Japanese and Korean and follows your Mac.

You can dictate in every language Apple's dictation offers, more than 50 languages and regions. Runon
starts with your Mac's language; choose another in **Settings › Dictation › Dictation Language**. A language that is not on
your Mac yet is downloaded from Apple the first time.

| Tested with synthetic speech | Not tested |
|---|---|
| Chinese (Taiwan), English (US), Japanese, Korean | All others |

One language is heard at a time. A few English words inside a Chinese sentence usually come through, and
the dictionary helps with the ones that do not. For a whole sentence in another language, press ⌥X first.

The Japanese and Korean interface texts have not been checked by a native speaker. Corrections are
welcome.

## Privacy and network

| | |
|---|---|
| Sound | Recognized on your Mac. Kept on disk only until it has become text |
| Text | A journal of what you dictated stays in `~/Library/Application Support/Runon` until you delete it |
| Log | `~/Library/Logs/Runon/events.log` (up to 5 files, 1 MB each) records events such as start, stop, stalls, errors, settings changes, the name of your microphone, and which apps came to the front while listening. Never what you say, dictionary words, clipboard, or window titles |
| Network | Downloads a language from Apple on first use; checks GitHub for releases only when **Check for updates automatically** is turned on or when you click **Check for Updates** (sends nothing about you or your text). No account, no telemetry |
| Clipboard | Runon pastes, then puts back what you had copied |

## Phonetic correction (optional)

After your dictionary applies literal replacements, Runon can pass the text to `phonofix` to catch misheard
words you have not listed, by comparing how they sound with the correct terms in your dictionary. It runs locally on your
Mac and is off by default.

Install `phonofix` (0.2.1 or later), then turn on **Also fix misheard words by sound** in **Settings › Dictation**:

```bash
brew install operonlab/tap/phonofix
```

Recent rewrites appear in **Settings › Overview** and the draft window with a button to stop rewriting a word.

## Known limitations

- Text is typed while you are still speaking and is not changed afterwards. Now and then the recognizer
  thinks better of a word after it was typed.
- Where the recognizer leaves no punctuation at a pause, Runon leaves a space.
- Nothing can be typed into password fields.

## Troubleshooting

| Problem | Check |
|---|---|
| ⌥Z does nothing | Another app may use it. Open the menu: a line with ⚠ says so. Choose another letter as shown under [Shortcuts](#shortcuts) |
| It listens, but nothing is typed | Accessibility is on for Runon in System Settings › Privacy & Security, and the cursor is in a place that takes text. What was not typed is in the window |
| A language does not start | The first use needs a network connection for the download |
| Words come out wrong | Add them to the dictionary. A recording in a quiet room helps more than anything else |
| Logs | `~/Library/Logs/Runon/events.log` |

### Reporting a problem

Open **Settings › Advanced** and click **Copy Diagnostics** (or run `Runon diagnose` in Terminal). The copied text contains your version, macOS, hardware, permissions, settings, dictionary count, and the last 200 log lines — never what you dictated or your dictionary words. Clicking **Copy Diagnostics** also writes a `report` line to the log so the timestamp lines up.

## Build from source

With Xcode 27 and Python 3:

```bash
scripts/test.sh
RUNON_SIGN_IDENTITY=- scripts/make-app.sh    # dist/Runon.app
```

An ad-hoc signature (`-`) changes with every build, so macOS asks for the permissions again each time. Use
a certificate of your own to avoid that.

## Support

Runon is maintained on a best-effort basis: issues and pull requests are welcome, with no promised response
time. Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
