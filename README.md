# Auto Organizer

**English** · [简体中文](README.zh-CN.md)

**A macOS companion app for [Emby](https://emby.media) running on a Mac.** Auto Organizer watches your
download folders, works out what each finished download is (movie or TV show, Chinese / Foreign / Kids), and
moves it into the right Emby library with names Emby understands. Anything it isn't sure about waits in a
review queue for you.

> **Mac only.** Auto Organizer is a native SwiftUI app for macOS 14 or later. It is designed for a Mac that
> runs Emby Server (for example a Mac mini home server) and keeps your media on a local or external drive.

It is the partner of **[Media Scout](https://github.com/willcai456/MediaScout)**:
**Media Scout finds → Auto Organizer organizes → Emby plays.** Each app also works on its own.

## Features

- **Automatic sorting.** Finished downloads are recognized and moved into your Emby movie and TV libraries
  when both the title and the category are clearly recognized. Everything else goes to a review queue that
  shows the suggestion and the evidence behind it.
- **Safe by design.** Every move is planned before anything moves; nothing is ever overwritten; unfinished
  downloads are never touched; moves are journaled so an interrupted move is reported and rolled back.
- **TV shows done right.** New episodes are merged into the existing show folder, even when the folder names
  differ slightly. Duplicate episodes are held for review instead of being thrown away.
- **Emby-aware.** With an Emby API key it checks what is already in your library, including other-language
  and original titles.
- **Quark Cloud Drive check (optional).** Uses macOS Accessibility to read Quark's “来自：分享” folder and
  start downloads of new shares. Dry run is on by default.
- **Menu-bar app + web dashboard.** Runs on a schedule in the background. A small web page lets family
  members check status and review items from a phone on the home network.

## Requirements

- macOS 14 Sonoma or later (Apple silicon or Intel)
- Emby Server, usually running on the same Mac
- Command Line Tools to build (`xcode-select --install`)
- Optional: Quark Cloud Drive for Mac, `ffprobe` (from `brew install ffmpeg`) for audio-language hints

## Install

```bash
git clone https://github.com/willcai456/AutoOrganizer.git
cd AutoOrganizer
Tools/build_app.sh --install
```

This builds `AutoOrganizer.app` and copies it to `/Applications`.

## First launch: choose your folders

Nothing is preset. The app opens on **Settings** the first time:

1. **Download sources:** press **Choose…** for the folder Quark downloads into, and **Add source folder** for
   any other folder of finished downloads (for example Media Scout's hand-off folder).
2. **Emby libraries:** choose a folder for each of the six libraries
   (Chinese / Foreign / Kids × Movies / TV Shows). These should be the folders your Emby libraries point to.
3. Optional: enter your Emby server URL and an API key (Emby → Settings → Advanced → API Keys).
4. Press **Save**. Nothing is scanned or moved until every folder is set.

For the Quark check, also grant Accessibility access (Settings → Quark → Request Accessibility access).

See the **[detailed guide](docs/GUIDE.md)** for the safety rules, the Quark check, the web dashboard and
development notes.

## Development

```bash
swift build
Tools/test.sh
```

## Disclaimer

Auto Organizer only moves and renames files that are already on your Mac. You are responsible for making
sure you have the right to the media you download and keep. Not affiliated with Emby or Quark.

## License

[MIT](LICENSE)
