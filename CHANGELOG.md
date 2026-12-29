# Changelog

## [Unreleased]

- **Settings window** (⌘, or reopen Runon from Finder/Spotlight): four pages — Overview (recording switch,
  permissions, recent phonetic fixes, draft window shortcut), Dictation (languages, shortcuts, phonetic
  correction, ignored words), Dictionary (search, grouped add/edit/delete with ⌘Z undo), and Advanced
  (open at login, update checks, data folder). Changes apply immediately.
- **Update check**: optional daily check against GitHub (off by default; sends no data, never downloads
  or installs automatically). You can also check manually from Advanced, the sidebar version, or the
  menu's update item. Homebrew cask installs can open Terminal to run the upgrade; self-built copies
  show the latest public version without offering an upgrade.
- **Open at Login**: optional toggle in Settings › Advanced using macOS Login Items (off by default).
- **Simpler menu**: keeps warnings (click to open the draft window), an available update item,
  Start / Stop, Switch language (when a second language is set), Settings… (⌘,), and Quit. Language
  selection, phonetic correction, permissions, and the dictionary moved into Settings.
- **Phonetic correction**: with [phonofix](https://github.com/operonlab/phonofix) 0.2.1 installed, turn on
  "Also fix misheard words by sound" in Settings › Dictation. It compares how words sound with the correct
  terms in your dictionary, on this Mac. Off by default. Recent fixes appear in both Overview and the draft
  window with a button to never change that word again; ignored words can be restored in Dictation.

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
