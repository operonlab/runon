# Changelog

## [0.2.1] - 2026-12-30

- When something goes wrong, the log now says why: what interrupted the microphone, which app did not take the
  text, what phonofix did, and whether Runon quit normally the last time. What you say and the words in your
  dictionary are never in it.
- **Copy Diagnostics** under Settings › Advanced puts the version, permissions, settings and the latest events on
  the clipboard, ready to paste into a report. `Runon diagnose` prints the same in Terminal.
- The log no longer grows without end: at 1 MB it starts a new file and keeps five.

## [0.2.0] - 2026-12-30

- A settings window: languages, shortcuts, permissions and the dictionary are now in one place. Open it with
  **Settings…** in the menu, or open Runon again. Changes apply at once.
- The dictionary can be searched, edited and switched off word by word. Deleting can be undone with ⌘Z.
- Misheard words you have not listed can be fixed too: with [phonofix](https://github.com/operonlab/phonofix)
  0.2.1 or later installed, turn on **Also fix misheard words by sound** under Dictation. It compares how words
  sound with the correct terms in your dictionary, on this Mac. Off by default. The latest fixes are listed,
  each with a button to never change that word again.
- Runon can check GitHub for a new version once a day, and can open at login. Both are off by default. It only
  tells you; a copy installed with Homebrew can start the upgrade from the same window.
- The menu keeps start and stop, the language switch, settings and quit. A warning in the menu opens the draft
  window when clicked.

## [0.1.1] - 2026-12-27

- The menu bar item is a small lyrebird, red while Runon listens. The words stay in the lamp and are no
  longer shown twice.
- Installs and updates with Homebrew: `brew install --cask operonlab/tap/runon`.
- Menu bar managers such as Thaw no longer show a new Runon icon for every second of recording. Icons they
  already collected can be removed in the manager.

## [0.1.0] - 2026-12-27

First public release.

- Press ⌥Z and talk: the words are typed at the cursor, in any app. Pauses do not end it.
- Dictation in every language Apple offers, downloaded on first use. ⌥X changes between two of them while
  you talk.
- A dictionary for names and terms, applied from the next sentence.
- Interface in English, Traditional Chinese, Japanese and Korean.
- Text that could not be typed is kept, and a recording cut off by a crash becomes text at the next start.
