# Auto Organizer — detailed guide

[← Back to README](../README.md) · [中文说明](../README.zh-CN.md)

A native macOS app that sorts finished downloads into Emby libraries. It is meant for a home media server:
a Mac with your media drive mounted and (optionally) Quark Cloud Drive installed. It runs as a normal app with
a menu-bar item and keeps working after its window is closed. No folders are preset: on first launch you
choose your own download folders and library folders in Settings.

What it does:
- **Local scan.** Finds finished downloads in the source folders, guesses each title, year and category,
  and moves clean cases into the Emby libraries without asking. A clean case has a title score **and** a
  category score both strictly above 70%, a readable source, nothing still downloading, and no collision.
- **Category tags from Media Scout.** Media Scout saves Quark folders named from TMDb with a tag after the
  year. Shows: `Bluey (2018) 儿童`, `繁花 (2023) 华语`, `Black Mirror (2011) 外语` → Kids / Chinese / Foreign TV
  at 90% category confidence, and the tag is dropped from the show name. Movies use words the guesser already
  knew: `ParaNorman (2012) 儿童电影`, `流浪地球 (2019) 华语电影`; foreign movies come with English names.
- **Review queue.** Shows everything else with its suggestion, both scores and the evidence behind them.
  For each item you can organize it with an edited name and library, or dismiss it.
- **Quark share check.** Uses macOS Accessibility to go Home → `来自：分享` → refresh → read the list.
  It compares each row with the download folders and the libraries, ticks the complete folders, presses
  Download, then confirms each start in the download folder or in Transfers.
- **Schedule.** By default every 30 minutes around the clock (00:00–23:30, in the Mac's time zone). Each slot runs the Quark check
  (which starts new downloads) and then the local scan (which organizes finished ones). A local scan also runs
  at launch. The Quark check never runs at the same time as a local scan.
- **Download finished → organize.** The app checks Quark's download folder every 10 seconds. When Quark's
  last transfer finishes, the *Downloading* report is marked finished, a *Quark downloads finished* report is
  added, and a local scan runs straight away instead of waiting for the next slot.

## Web dashboard (family, home network + Tailscale)

The app also serves the dashboard as a web page. It shows the same status and review queue as the
window, and has the same "Check local folders" and "Check Quark" buttons. It's on by default at port
**8080** and has **no login**.

- **At home:** open `http://<mac-name>.local:8080` or `http://<lan-ip>:8080`.
- **Away from home:** install Tailscale on the server Mac and on each family device, then open
  `http://<mac-tailscale-ip>:8080` (a 100.x address) or the Mac's MagicDNS name.
- **Finding the addresses:** Settings → Web dashboard lists them, and the menu-bar item has
  "Open web dashboard".
- **Keep it private:** anyone who can reach the port can organize or dismiss items. Don't forward port
  8080 on your router.
- **Remote access through FireFly:** FireFly serves this dashboard at `http://<server>:8099/ao/`, behind
  FireFly's login. If you forward a port for remote access, forward only FireFly's. The page calls its API
  with relative paths (`api/state`), so it works both at `/` and under a sub-path like `/ao/`.

The window and the web page use the same job lock, so a check started from a phone and one started on
the Mac can never run at the same time.

## Install

Requires macOS 14 or later.

Build it on the Mac that will run it. It needs only the Command Line Tools (`xcode-select --install`):

```bash
Tools/build_app.sh --install
```

### First launch

1. Open the app.
2. The app opens on **Settings**. Nothing is preset, so choose your own folders with **Choose…**:
   - **Quark downloads:** the folder Quark Cloud Drive downloads into.
   - **Add source folder** for every other folder of finished downloads you want sorted.
   - A folder for each Emby library (Chinese / Foreign / Kids × Movies / TV Shows).

   Then press **Save**. Nothing is scanned or moved until every folder is set.
   - A source can be any folder of finished downloads, such as Media Scout's hand-off folder
     (FireFly → Settings → 交给 AutoOrganizer 整理). The trash button removes a source; that only stops
     scanning it, and nothing in it is deleted. The source that Quark downloads into can't be removed.
   - Save is refused while two sources, or a source and a library, are the same folder or inside each
     other, or a source or library has no folder yet. The problems are listed above the Save button.
3. Under **Settings → Quark**, press **Request Accessibility access**, then enable AutoOrganizer in
   System Settings → Privacy & Security → Accessibility.
   - The build is ad-hoc signed, so **after every rebuild** you need to remove and re-add it in that list.
4. Optional: allow **Screen Recording** so each Quark step saves an audit screenshot to
   `~/Library/Application Support/AutoOrganizer/quark-audit/`.
5. Optional: turn on **Open at login** (Settings → Schedule). The app must be in `/Applications` for this.

### Verified on Quark 7.4.5 (dry run, 2026-11-12)

These were checked on a test Mac. No download was started.
- **Navigation:** Home → double-click the `来自：分享` row. Pressing a row only *selects* it.
- **Open-folder check:** done with the breadcrumb `文件 › 来自：分享`. The window title always says 首页.
- **Refresh:** the toolbar icons have no labels. Refresh is the rightmost one (tooltip `刷新`); the others
  are 筛选 and 排序. The adapter tries the tooltip first, then that position.
- **Rows:** read from table cells (checkbox, name, size, type, modified). Rows without a checkbox, such as
  the "点击上传文件" hint, are ignored.
- **Bringing Quark forward:** macOS won't let a background app activate Quark, so the adapter raises it
  through Accessibility and sends no click unless Quark is confirmed frontmost.
- **Download (not yet run):** ticking a row shows the 下载 toolbar button. Before pressing it, the adapter
  clears any other ticked rows and refuses to download if anything else is still ticked.

`swift run QuarkProbe dryrun <folder>` repeats this read-only check from the terminal. The terminal app
needs Accessibility access for this.

### First Quark runs: tune before downloading

The Quark adapter was written without access to Quark, so on-screen labels and row structure are
unverified. **Dry run is on by default:** the check reads the listing and reports what it *would* download,
but never presses Download.

1. Press **Check Quark** and read the result on the Dashboard, the step log and the screenshots.
2. If a step fails, press **Export Quark accessibility map** in Settings. This writes
   `quark-accessibility-map.txt`, which shows what Quark exposes. Fix the labels under
   Settings → Quark → On-screen labels, or send the map back for adapter changes.
3. When the dry-run report lists the right rows, turn off **Dry run**.

How the Quark check behaves:
- **It never reports "no new media" from a screen it couldn't verify.** No readable rows and no visible
  empty-folder message counts as a failure. So does a listing that changes between two reads.
- **It downloads each item at most once.** Anything it started before is skipped. A row with an `更新`
  badge for something already downloaded or organized is marked *Needs attention*, not downloaded again.
- **It only downloads whole folders,** or loose video files sitting directly at the share root.
- **It never deletes anything in Quark.** The cloud originals stay.
- **It closes Quark pop-ups first.** Before each step it looks for pop-up windows and dialogs (share-updated
  notices, promotions, tips), ticks “不再提示” if offered, and presses only a close-type button (关闭, 我知道了,
  以后再说, ×…) or the small icon in the pop-up's top-right corner. It never presses buttons like 立即开通, 查看
  or 下载. The labels are editable under Settings → Quark → On-screen labels, and it can be switched off.
  To get fewer pop-ups in the first place, turn off Quark's own notifications (see the setup guide).

### Download memory (Quark)

Every row the app downloads is remembered with what was inside the folder and Quark's 修改时间 for it.
Later checks:

- **Unchanged** (same modified time, no 更新 badge): skipped without opening it.
- **Changed** (newer time or an update badge): the app opens the folder in Quark (read-only), compares its
  files with the remembered list and downloads the folder again only if something new appeared. Example: a
  first share of 嫁金钗 with episodes 1–10, later 1–30 under the same name, downloads again. Episodes already
  in the library are not moved twice; those copies stay in the download folder for review.
- **Remembered by an older version** (no contents on record): opened once to record a baseline, not downloaded.
- Loose video files at the share root are skipped once downloaded.

### Emby lookup before downloading

With an Emby API key in Settings (Emby → Settings → Advanced → API Keys), the Quark check compares each new
share row with everything Emby knows, not just folder names:

- **Exact names:** Emby's title, original title and sort name, with the year (±1). `Zootopia.2016.1080p`
  matches 疯狂动物城 because Emby's original title is *Zootopia*.
- **Emby's own metadata search** (the same search as *Identify*, using Emby's TMDb/TVDb providers, so no
  separate key is needed): `金爆行动 (2023)` resolves to *Operation Fortune* (TMDb 726759), which is already in
  the library.
- **Uncertain cases are held, not downloaded:** a partial or mixed-language name such as `Crazy 动物city`
  whose Chinese part appears in 疯狂动物城 is marked *Needs your call*.

The dashboard (app and web) lists these rows under **Your call** with **Download anyway** (starts a Quark
check) and **Don't download** (never offered again). Rows matched as *Already in library* can be overridden
the same way. If Emby cannot be reached, the check falls back to folder names and says so in the report.

## Safety rules

- **No overwrites.** Every move is planned first. If any target exists or two targets clash, nothing moves.
  `moveItem` also refuses to replace an existing file, which covers races.
- **Movie cuts are never merged.** If an existing title/year folder is found in any movie library, the
  item goes to review. Several cuts in one download are kept with labels, e.g. ` - 2160P`, ` - 1080P`.
- **TV: one show folder per series.** The whole TV library is searched by normalized title, ignoring year
  and punctuation. Duplicate folders (`The Bear`, `The Bear (2022)`) are recognized together. New episodes
  go to the folder with the most episodes.
  - Only episodes that are missing everywhere are moved. Duplicates stay in the download folder and come
    back as review items marked as possible alternate versions.
  - A series found under two categories is never moved automatically.
- **Sidecars move with their video.** Subtitles and NFO files whose name matches a video are renamed with
  it, including those next to loose episode files. Extras folders are left out of renaming.
- **Whole downloads only.** Nothing is guessed or organized while any of its files is unfinished:
  - any download marker (`.qkdownloading`, `.downloading`, …) inside it;
  - for TV, another episode of the same show still downloading beside loose episode files;
  - for a show folder in the Quark folder, any Quark transfer still in progress (Quark only creates a queued
    episode's file when it starts it, so a folder can look finished while episodes are still queued);
  - any file changed in the last 3 minutes (Settings → Automatic organization).
  Held downloads are listed in the scan report. An item already in review shows *Waiting: …* and cannot be
  organized by hand until it is finished.
- **Unavailable is not empty.** An unmounted or unreadable source keeps its queue items and is reported as
  *Needs attention*. Library counts show "Unreadable" instead of 0.
- **Moves are journaled in SQLite.** If the app stops mid-move, the next launch reports exactly which files
  had moved. After a failed step, completed steps are rolled back.
- **Source folders are removed only when truly empty** (`rmdir`).

## Behavior changes from the Python app

Each change is pinned by a test against fixtures recorded from the legacy `app.py`
(`Tools/make_goldens.py`; see `Tests/OrganizerCoreTests/GoldenTests.swift`).

| Legacy behavior | Now |
|---|---|
| `Show_S05E16_Title.mkv` was not recognized as an episode (`_` after the number) | Recognized |
| Files named only `S01E05.mkv` or `第03集.mp4` were not episodes, so a folder of them became a "movie" named `01` | Recognized. The title comes from the folder and the season from a `Season N`/`第N季` folder |
| `[Group] Show S01E01` kept the group tag in the show name | Tag removed |
| `流浪地球2 The Wandering Earth II` was titled "2 The Wandering Earth II" | "The Wandering Earth II", with the alias `流浪地球2` |
| `Amélie` was split into "Am" and "lie" | Accented Latin titles stay whole |
| One active download anywhere in a source root hid every finished loose episode in that root | Each loose episode is checked on its own |
| Auto TV handled only single loose episodes, matched one folder by prefix, and ignored the category score | Full-library matching, both 70% gates, merges missing episodes only |
| A subtitle next to a loose episode or loose movie file was left behind | Moved and renamed with its video |
| Duplicate episodes were silently marked processed | Held for review (they may be alternate versions); **Dismiss** hides them |
| Web server listening on `0.0.0.0` with no authentication | No network server |
| `data.json` | SQLite with versioned migrations (`~/Library/Application Support/AutoOrganizer/organizer.sqlite`) |

Category scoring is unchanged. For example, a bilingual movie title with no audio or origin evidence still
gets 72% and is organized automatically, by design.

## Development

```bash
swift build
```

```bash
Tools/test.sh
```

```bash
Tools/build_app.sh
```

- `Tools/test.sh` runs the tests using the Command Line Tools' Swift Testing.
- `Tools/build_app.sh` produces `build/AutoOrganizer.app`.
- Set `AUTO_ORGANIZER_DATA_DIR=/some/dir` to run against a throwaway database.

Layout:
- `Sources/OrganizerCore`: the engine. It contains the parsers, guessers, the TV library index,
  discovery, the move planner and executor, the SQLite store, the scheduler, and the `Organizer` pipeline.
  It has no UI.
- `Sources/QuarkAdapter`: the Accessibility driver, the pure download-decision logic (`QuarkPlanner`),
  audit screenshots, and the `QuarkCheck` workflow.
- `Sources/AutoOrganizerApp`: the SwiftUI window, menu-bar item and settings.

## Not done yet

- **TMDb lookup.** Movie guesses are still offline only. Next step:
  key stored in Keychain, a cache, and attribution.
- **Quark adapter verification** against the real Quark app, as described above.
