# Auto Organizer

**English** · [简体中文](README.zh-CN.md)

**A macOS companion app for [Emby](https://emby.media) running on a Mac.** Save a film or show to your Quark
Cloud Drive and Auto Organizer downloads it and files it into Emby for you. It also watches your other
download folders, works out what each finished download is (movie or TV show, Chinese / Foreign / Kids), and
moves it into the right Emby library with names Emby understands. Anything it isn't sure about waits in a
review queue for you.

> **Mac only.** Auto Organizer is a native SwiftUI app for macOS 14 or later. It is designed for a Mac that
> runs Emby Server (for example a Mac mini home server) and keeps your media on a local or external drive.

It is the partner of **[Media Scout](https://github.com/willcai456/MediaScout)**:
**Media Scout finds → Auto Organizer organizes → Emby plays.** Each app also works on its own.

> 🆕 **New to all this?** Follow the **[from-scratch setup guide](docs/SETUP.md)**: it installs Emby, both
> apps and a downloader, step by step. Using an AI assistant? Point it at [AGENTS.md](AGENTS.md).

## ⭐ Main feature: save it in Quark, watch it in Emby

See something you want? **Save it to your Quark Cloud Drive (夸克网盘) in the default `来自：分享` folder**
— from the Quark phone app, the website or the Mac app, the way you normally save a share. That's your only
step. Auto Organizer does the rest:

1. **Spots it.** On its schedule (every 30 minutes by default) it opens Quark for Mac, goes to `来自：分享`,
   refreshes and reads the list.
2. **Skips what you already have.** Each item is compared with your download folders, your libraries and
   (with an API key) everything Emby knows, including other-language titles. Things already downloaded or
   already in Emby are not downloaded again; unclear matches wait for your call.
3. **Downloads it.** It ticks the new folders and presses Download in Quark for Mac, then confirms each
   download really started.
4. **Files it into Emby.** When Quark's downloads finish, it scans straight away, renames the movie or
   episodes the way Emby expects and moves them into the right library.
5. **Keeps up with shows.** If a saved show folder gets new episodes later (Quark's 更新 badge or a newer
   modified time), it checks inside, downloads the folder again only if something new appeared, and adds just
   the new episodes to the existing show.

**Your Quark copy is left alone.** Auto Organizer never deletes, moves or renames anything in your Quark
drive. After an item is in Emby, the original stays in `来自：分享` until you remove it yourself.

Needs Quark Cloud Drive for Mac (signed in), its download folder set as Auto Organizer's “Quark downloads”
source, and macOS Accessibility permission. **Dry run is on at first**: it shows what it *would* download
until you turn Dry run off in Settings → Quark.

## ⚠️ What is NOT included — please read

Auto Organizer only sorts files on your Mac and downloads what *you* saved to *your own* Quark drive. It does
**not** come with, and the authors do
**not** provide:

- **Any films, TV shows or other media**, and no download sources of any kind (no torrent sites, no share
  links). Where your files come from is entirely your responsibility.
- **Emby or Quark (夸克网盘).** Install them yourself from their official sites, under their own licences
  and terms.
- **Accounts, API keys or memberships** (Emby, Quark). You create and keep your own.
- **Legal advice or permission.** Downloading or keeping copyrighted material without the rights holder's
  permission is illegal in many countries. The optional Quark check controls the Quark app on your behalf
  through macOS Accessibility, which may break Quark's terms of service.
- **Any warranty.** The app moves and renames files (it never overwrites or deletes media, but mistakes in
  your settings can still put files in the wrong place). Keep backups of anything that matters.

Use Auto Organizer only for content you have the right to keep, and follow the law where you live.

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
- **Quark → Emby automation (main feature, optional).** Save something to Quark's `来自：分享` folder and it
  is downloaded and filed into Emby automatically (see above). Your Quark copy is never deleted.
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
2. **Emby libraries:** pick the layout that matches your Emby, then choose the folders your Emby libraries
   point to:
   - **Movies + TV Shows (2 libraries)**, the usual Emby setup: downloads are only sorted into movie or TV.
   - **By category (6 libraries)**: Chinese / Foreign / Kids × Movies / TV Shows. Two slots may share a folder
     (for example Kids Movies and Foreign Movies both pointing at one Movies folder).

   Already using Emby? Keep your libraries as they are and choose the layout that fits.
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

See **What is NOT included** above. Not affiliated with Emby or Quark.

## License

[MIT](LICENSE)
