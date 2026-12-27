<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
  <img src="docs/images/icon-light.png" alt="Upkeep app icon" width="112">
</picture>

# Upkeep

**Keep your Mac's apps, packages, and developer tools up to date, and tidy, from one native app.**

[![Latest release](https://img.shields.io/github/v/release/dyd4dsh7/UpKeep?label=release)](https://github.com/dyd4dsh7/UpKeep/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Universal build](https://img.shields.io/badge/Build-Apple%20silicon%20%2B%20Intel-blue)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)

[Download](https://github.com/dyd4dsh7/UpKeep/releases/latest) ·
[Changelog](CHANGELOG.md) ·
[Privacy](PRIVACY.md) ·
[Report a bug](https://github.com/dyd4dsh7/UpKeep/issues)

<img src="docs/images/main-window.png" alt="Upkeep's Applications view listing installed apps with available updates, with TablePro's Sparkle update and release notes open in the detail pane" width="880">

</div>

## Why Upkeep

- **One list for everything.** Apps, Homebrew, macOS, packages from 43 developer
  tools (npm, pip, Cargo, Go, Docker, Conda, and more), and local AI models share one
  **All Updates** view, with a live count in the toolbar, menu bar, and Dock.
- **Uses what you already have.** Upkeep works through the tools installed on your
  Mac. Homebrew and developer checks are opt-in.
- **Updates from the real source.** App Store updates open in the App Store (or
  install with [`mas`](https://github.com/mas-cli/mas) when you have it), Sparkle
  downloads come from the developer's own feed, and Homebrew upgrades run through
  your local Homebrew. Upkeep has no download servers of its own.
- **Knows what everything is.** Each app, package, and model shows a one-line
  description, and packages show the release notes for the version on offer.
- **Tidy up as well as update.** Uninstall apps, Homebrew packages, developer
  packages, and AI models, optionally with an app's leftover data, and find tools
  and runtimes installed more than once.
- **Safe by default.** Upkeep backs up supported app updates. Cleaner and
  Uninstaller leave optional data unchecked. History shows what can still
  be put back from Trash. Batch review only preselects stable
  updates Upkeep can finish itself, and automatic updates are off until you turn
  them on.
- **Security checks built in.** The CVE Checker flags known advisories for
  installed apps and packages.

## Install

Requires **macOS 14 or newer**. Starting with **0.30.0**, the same download
includes native code for both Apple silicon and Intel Macs.

1. Download `Upkeep.zip` and `Upkeep.zip.sha256` from
   [GitHub Releases](https://github.com/dyd4dsh7/UpKeep/releases/latest). Only download builds from there.
2. In the download folder, run:
   ```sh
   shasum -a 256 -c Upkeep.zip.sha256
   ```
3. Extract the ZIP and move `Upkeep.app` to Applications.

> [!IMPORTANT]
> Current releases are signed locally and **not notarized** by Apple, so macOS
> blocks the first launch. After the checksum passes, Control-click `Upkeep.app`,
> choose **Open**, and confirm. You can also use **Open Anyway** in
> System Settings › Privacy & Security. Do not turn off Gatekeeper.
> Each release says whether its build is notarized.

From 0.25.5, Upkeep updates itself: **Upkeep › Check for Upkeep Updates…**
verifies the release's checksum and Ed25519 signature before installing in place.
If a release has no build attached, [build from source](#build-from-source).

## What Upkeep checks

| Source | How Upkeep checks |
| --- | --- |
| **Mac App Store** | Mac listings for native apps and separate iPhone and iPad listings for those apps on Apple silicon |
| **Sparkle** | Appcast feeds declared by the app, its runtime preferences, or a trusted mapping |
| **Publisher version services** | Browsers, editors and IDEs, creative apps, cloud drives, chat clients, Microsoft AutoUpdate, Steam and more. Browse individual channels in Settings |
| **Electron update servers** | Public Mac manifests from electron-updater and Squirrel.Mac, including publisher-hosted feeds, Amazon S3, DigitalOcean Spaces and Cloudflare R2 |
| **Tauri updates** | Public Mac releases for supported apps, with separate checks for Apple silicon and Intel |
| **Homebrew** | Installed formulae, casks and dependencies, plus version notices for matching standalone apps |
| **GitHub Releases** | Repos found in app or Electron update metadata, trusted mappings, or a repo you verify. Optional GitHub CLI sign-in provides a higher hourly limit |
| **macOS** | Apple's Software Update catalog (macOS, Safari, and Command Line Tools for Xcode) and full installers |
| **Developer packages** | Global packages from 43 managers, including npm, pnpm, Yarn, Bun, pip, uv, Conda, RubyGems, Android SDK, Cargo, Go, and Docker images |
| **Local AI models** | Ollama registry manifests, LM Studio's Hugging Face repos, and the Hugging Face cache |

Apps with their own updater are recognised and handed to it: TestFlight, Setapp,
Microsoft AutoUpdate, Steam, Adobe Creative Cloud, JetBrains Toolbox, Epic Games,
Spotify, Discord, standalone Tailscale, and macOS-managed apps, including Apple's
utilities such as Feedback Assistant.

Upkeep checks standalone WhatsApp and Tailscale through their channel-specific
Sparkle feeds and opens each app to install an update. Ports updates open the
publisher's download page. One recommended Thincast Client release covers Remote
Desktop, RD WebAccess and the updater, so only Remote Desktop offers the update.
Safari appears under macOS even when its Applications link is hidden.

### Look up a Mac app

Open **Settings › Sources › Browse Catalog** to check an app before installing it.
The available sources depend on your Mac and the switches in Settings.

- In **Publishers**, search for an app, release channel or bundle ID. Choose
  **Check Release** for one result or check all matches together. **Show
  Unavailable** isolates failed checks for a retry. The **Catalog only**
  label marks releases that can't trigger a standalone update notice, such
  as the CuaDriver and Storyboarder previews. If Homebrew is enabled,
  a failed check can also show a separate Homebrew listing for the same
  filename and bundle ID. Turning off GitHub Releases also hides public
  fallbacks that rely on GitHub release assets.
- In **Homebrew**, search by app name, filename, cask or bundle ID. Select
  **Include catalog-only listings** to see alternate editions and previews,
  suites, installers, plug-ins and command-line tools. **No version listed**
  means Homebrew provides a rolling download or an identifier Upkeep can't
  compare. These extra listings can't trigger standalone update notices.
  On Apple silicon, **Requires Rosetta** marks downloads Homebrew identifies
  as needing translation. Upkeep only matches those to installed Intel-only
  apps with a 64-bit executable. It never installs Rosetta.
- In **Formulae**, search Homebrew Core by name or alias. For example,
  `sqlite3` finds `sqlite`. Upkeep lists the default prebuilt packages for
  this Mac, including Homebrew revisions. **Preview** flags explicit labels
  such as beta or release candidate in the version name. Homebrew still checks
  local requirements and manages installed versions and pins. Turning off
  Homebrew hides both Homebrew catalogs.
- In **App Store**, select **Top Free** or **Top Paid** and a category.
  To search across the store, enter a name, bundle ID, numeric app ID or
  App Store link and press Return. Clear the field to return to the selected
  chart. Upkeep checks the Mac version because the same app can have a
  different version on iPhone.

An app can appear in several catalogs. An installed app can also supply
its own feed, repository or App Store receipt.

For apps such as Linear, Paste and Postman Agent, Upkeep can check the
filename in the publisher's download headers without downloading the app.
It checks the expected host and Mac archive name, including the processor
when the publisher ships separate files. A manual update opens the
publisher's website. Beyond Compare, Carbon Copy Cloner, iStat Menus and
Surge checks stay within the installed major edition.

For Titanium Software utilities such as Maintenance and Deeper, Upkeep
looks up the release for the Mac's current operating system. For Shottr it
reads the version on the publisher's site because the disk image can have
an extra suffix. Herdr's public Mac release is for Apple silicon.

OnyX, Qt Creator, Dolphin and Little Snitch can share an app identifier
across release channels. Several distributions ship Emacs under one ID.
These publisher listings stay in the catalog, along with the separate
build numbers for Gemini 2 and HyperFrames. Upkeep still respects an
installed app's own update feed.

For GitHub apps such as UTM and Pearcleaner, Upkeep checks the latest
release tag and confirms the exact Mac archive exists. For apps such as
BlueJ and Greenfoot that share a repository, Upkeep checks each product's
release tags and Mac files separately. MindRoom checks skip releases without
a Mac disk image. QuickLook Video checks the bundle ID and release title
for the current macOS version. When a release lacks a Mac archive for
your processor, Upkeep can look back for a compatible build of apps
such as Gaphor and RustGIS. If GitHub pauses API checks, Upkeep shows
the reset time.
A full publisher check can take several minutes on the first run.
Searching first limits the check to matching apps.

During a normal scan Upkeep uses the installed app's own update settings.
For example, it distinguishes Firefox ESR from Beta, Zen from Twilight,
GitHub Desktop from its beta, T3 Code Beta from Nightly, and Dropbox Stable
from Beta. 1Password builds marked `.BETA` use the beta updater. Nightly
builds stay with 1Password. Arduino IDE, Livebook and RetroArch Metal
have separate nightly listings. Donut Browser and kitty nightlies show
the publisher's commit when the Mac disk image is available. A nightly
build date or commit never competes with the stable version.
Defold checks use the editor version and channel in its build
configuration. Upkeep checks standalone OneDrive on its configured ring.
Google Drive's published release line can differ from an individual patch
build during a gradual rollout.
Steam's client build comes from the active installation and channel.
Steam handles client updates and game downloads separately.

For Electron apps such as Canva, Asana, ClickUp and Notion Calendar,
Upkeep can read a public Mac release if the installed app has no configured
source. It checks the bundle ID, app filename and published Mac archive.
Private update services and staged rollouts stay with the app. MongoDB
Compass and its Readonly edition use separate Mac releases. For Compass
Isolated Edition, Upkeep can match the shared Homebrew catalog locally.

For Tauri apps such as Codex Monitor, Conductor, Plexamp and Read AI,
Upkeep checks the publisher's release for the Mac's processor. The app's
own updater verifies and installs the download.

Some publishers distribute several paid editions under one app identifier.
Upkeep checks each compatible edition of BBEdit and Parallels Desktop
separately. For Rogue Amoeba apps such as SoundSource and Audio Hijack it
requests the matching edition and macOS
version. Each listing is a version check. It doesn't establish license eligibility.

Microsoft AutoUpdate records each app's ID and channel. Upkeep compares the
installed build with the corresponding public manifest and opens AutoUpdate
to install. Custom company feeds stay with AutoUpdate. Upkeep never invokes
`msupdate`, which can start downloads.

### Export public versions

The Mac executable writes public results to standard output as CSV.
The optional final argument limits the search.

```sh
/Applications/Upkeep.app/Contents/MacOS/Upkeep --catalog publishers "Microsoft Word"
/Applications/Upkeep.app/Contents/MacOS/Upkeep --catalog homebrew "Craft"
/Applications/Upkeep.app/Contents/MacOS/Upkeep --catalog homebrew-all "Firefox"
/Applications/Upkeep.app/Contents/MacOS/Upkeep --catalog formulae "sqlite3"
/Applications/Upkeep.app/Contents/MacOS/Upkeep --catalog app-store "Things 3"
/Applications/Upkeep.app/Contents/MacOS/Upkeep --catalog app-store-free "Developer Tools"
/Applications/Upkeep.app/Contents/MacOS/Upkeep --catalog app-store-paid Productivity
```

Without a search, `publishers` checks all enabled public channels, `homebrew`
lists eligible standalone matches and `homebrew-all` includes catalog-only
rows with a blank bundle ID. Entries marked **No version listed** also have
a blank version field. The `formulae` export lists tools and libraries
with the formula name in the first column. The `app-store` export defaults to Apple's top
free Mac chart. The `app-store-free` and `app-store-paid` exports accept
the category name shown in the catalog or its numeric Apple ID. The status
column identifies unavailable publisher feeds, catalog-only listings,
Rosetta requirements on Apple silicon and Mac apps that require a newer system. Exporting
doesn't scan installed software or install updates.

## Features

### Mac Dashboard

Click the Upkeep icon for an overview or a menu bar reading for details.
**⌥⇧⌘D** opens the panel, even with the main window closed. If the menu
item is off, choose **View › Enable Menu Bar Dashboard**.

**Set up a compact monitor**

1. Open **Monitor** in the sidebar or choose **View › Show Monitor Settings**.
   Right-clicking the menu bar item and choosing **Customize Menu Bar** opens
   a smaller editor. Click a reading in the live preview to inspect it.
2. Choose **Essentials** for CPU, GPU, RAM, disk usage, network speeds and
   battery. **Mini Columns** puts labels above values and uses tight spacing.
   Both hide the Upkeep icon and keep your selected connection. The panel
   still shows updates. Right-click the strip for commands and settings.
3. Drag a handle to change the order, or right-click a row to move it.
   Pick **Value**, **Mini**, **Bars**, **Line** or **Area** where supported.
   The sliders beside each reading let you set the label, size and spacing.
   For example, use **SSD** for the startup disk. An empty label restores
   the default name.
4. In **Layout**, choose spacing, width, symbols, stacking, coloured transfer
   arrows and the compact or expanded panel. Save the current settings under
   **Laptop**, **Desktop** or **External Display**. Apply these layouts
   manually. **Restore Previous** swaps back after a layout or preset change.
   Layouts leave your device choices, alerts and privacy settings alone.
5. The strip can stack and temporarily use a smaller format when space is
   tight. **Compact before hiding readings** controls the last step before
   overflow. Find hidden items under **Reading details** or **View › Inspect
   Reading**. macOS can still hide the entire item on a crowded menu bar.
6. Close the last window, press **⌘Q** or choose **Quit** in the Dock to
   keep Upkeep in the menu bar and hide its Dock icon. Right-click the menu
   bar item and choose **Open Upkeep** to return. To exit, choose **Quit
   Upkeep Completely** or press **⌥⌘Q**. Turn off **Close to menu bar** in
   **Settings › General** to keep the Dock icon visible and have **⌘Q** quit.
7. **Menu bar only** hides the Dock icon and starts Upkeep without opening
   a window after setup. Right-click and choose **Show Dock Icon** to undo
   it. Opening Upkeep again from Finder brings back the window.

**Read the numbers**

- Click a reading to see its history. Hover over a graph for a sample.
  Miniature graphs in the strip cover the last minute.
  The arrows mean download and upload. **R** and **W** mean disk reads
  and writes. In rates, **K** means KB/s and **M** means MB/s. A transfer
  widget’s miniature graph shows the faster direction at each point.
- Expand **CPU** to see logical processors and the core groups macOS
  identifies. If a complete mapping is unavailable, Upkeep shows individual
  cores only. Expand **Memory** for wired, compressed and cached memory.
  GPU activity and GPU memory follow the busiest reporting GPU.
- **Sources** chooses the primary network connection, all Wi-Fi and
  Ethernet, or one listed interface. Totals count transfers observed while
  monitoring, including local traffic. Changing the connection starts a
  new session. Network and disk panels list active devices. Expand the list
  to include idle ones. Disk images can also generate activity on the host
  drive. Upkeep does not inspect packets or run an online speed check.
- Choose the startup disk or a mounted local drive that supplies a volume
  ID. Pin free bytes or percentage used. A disconnected selection stays
  unavailable until it returns. The separate reclaimable estimate comes
  from macOS and can overlap Cleaner results. **Open Storage Explorer**
  opens the storage view without starting a scan. Disk activity always
  covers all reporting block devices.
- On laptops, inspect battery charge, time remaining or time to full,
  condition, maximum capacity, cycles and power where available. An
  estimated capacity uses full-charge and design values. **Battery time**
  shows **AC** while plugged in and holding charge. **Battery rate** shows
  positive watts when charging and negative watts when discharging. Charger
  input and system draw are separate. Desktops can show the power source.
- **Monitor › Sources › Save daily battery health** stores up to 365 daily
  capacity and cycle readings locally. Recording is optional and works
  with the menu hidden. See the trend in Sources or the Dashboard.
  **Clear History** removes these entries and turns off recording.
- Turn on **Bluetooth accessory batteries** in Sources for devices that
  publish a battery level to macOS. The pin shows the lowest charge.
  The detail view lists each reporting accessory.
- Enable **Read temperature and fan sensors** in Sources to request
  read-only hardware values. Hardware support varies. The pins show the
  hottest reported CPU or GPU zone and the fastest fan. Turning sensors
  off also removes their pins and the temperature alert. Unsupported
  readings do not count as zero.
- **Alerts** lets you enable local notifications for sustained CPU usage,
  memory use, temperature or low free space. Each rule requires 20 seconds
  outside its limit, then recovery and a 15-minute cooldown before repeating.
  Allow notifications first. Hiding the menu bar item pauses these alerts.

Open the full **Dashboard** in the sidebar or press **⇧⌘D**.

- See CPU use by logical processor, RAM and memory pressure, Wi-Fi and Ethernet
  transfer rates, disk activity, startup disk capacity, power and thermal state.
  Click **Cores** or the memory pressure reading for details and a shortcut
  to the apps using the most CPU or memory.
- Hover over a chart to read a sample or click to compare all four charts
  at that time. Use **←** or **→** to step through samples and **Esc** to
  return to the latest readings. Choose one or five minutes of recent
  readings, one hour of 10-second snapshots or 24 hours of two-minute
  snapshots. The long views show the samples collected so far. Gaps mark
  missing data. Turn off **Keep 24 hours of trends in memory** in Sources
  to discard the longer history. Quitting also clears chart samples.
- The activity summary highlights sustained CPU or GPU use, spikes, thermal
  load, memory pressure, swap growth, low space and rapid drops in free
  space. Follow a suggestion to inspect apps, graphics or storage.
  **Review in Cleaner** opens Cleaner and waits for you to start a scan.
- Expand **Running apps** to rank five apps by CPU, physical memory footprint
  or estimated CPU power. Upkeep includes helpers it can match to the app
  bundle. Here 100% CPU means one logical processor. The main CPU chart
  covers the whole Mac. **Energy** estimates average CPU power from
  [Apple’s CPU energy counters](https://github.com/apple-oss-distributions/xnu/blob/main/doc/observability/recount.md#energy)
  when available. It excludes graphics and display power. **Activity Monitor**
  opens Apple’s full list.
- Set the Dashboard refresh to 1, 2 or 5 seconds from its sliders menu.
  The open panel shares that interval or refreshes every two seconds on
  its own. **Pause** freezes the Dashboard while the panel stays live.
  A covered Dashboard pauses automatically until it becomes visible.
- With both dashboards closed, only pins and enabled alerts request ongoing
  readings. Both are off by default. **Adaptive refresh** uses one second
  on power and five seconds on battery or in Low Power Mode. Turn it off
  to choose 1, 2, 5 or 10 seconds and optional battery saving. Upgrades use
  adaptive refresh for the previous five-second battery-saving default.
  Other existing intervals stay manual. Sampling pauses during sleep and
  restarts with fresh counters on wake.

RAM use is an estimate based on physical memory minus free and cached pages.
macOS reports memory pressure independently. The dashboard never clears memory,
changes fan speeds, stops processes or removes files.

### Storage Explorer

Open **Storage** in the sidebar or choose **Explore** on the Dashboard.
**Scan Storage** measures common locations including Applications, caches,
logs, Xcode data, simulator devices, package stores and Upkeep backups.
Upkeep measures up to two areas at once, or one in Low Power Mode.
**Measured so far** shows each size as it becomes available. A plus sign
marks an incomplete estimate. **Stop** discards the work in progress and
keeps the last completed view and history.

When the scan finishes, choose a row to see its largest entries. Upkeep
reuses the folder breakdown from the scan when available, including any
warnings. **Refresh Folder** measures just that folder. **Scan Again**
updates the overview and storage history if enabled. Use the folder button
to reveal a location in Finder.

- **Choose Folder** can explore a local folder in your home directory.
  **Measure Project Output** looks for installed dependencies, Next.js
  development output and caches in a JavaScript project or its direct children.
- **Explore Temporary Folder** accepts a name, path or folder dropped from
  Finder. It measures one private folder you own directly inside `/private/tmp`.
  This is useful for checking large build folders.
  They can contain running apps and are always outside Cleaner.
- In Applications, choose **Review** beside an app to open Uninstaller. Its
  identity is checked again and optional app data starts unselected.
- **What grew?** compares fully measured categories from the last two storage
  scans. Pause recording or clear up to 12 saved summaries here. The dashboard
  shows available space across recent scans. Custom folders stay out of history.
- **Manage storage** explains how to handle device backups, iCloud downloads,
  duplicate photos, simulator devices, shared runtimes and Upkeep backups.
  A shut-down simulator can still contain work.

The estimates use allocated disk blocks. Files can share blocks and a **+**
marks a partial measurement. Explorer offers no delete action. A shortcut into
Cleaner opens scan options for a fresh review.

### Mac Cleaner

Open **Cleaner** in the sidebar or from **Startup disk** on the Dashboard.

1. Choose the locations to check or use **Scan Presets** to set up a scan.
   Review the settings, then choose **Scan My Mac**. A scan never deletes files.
   **Scan Again** rechecks ownership and activity. Only unchanged, eligible
   items stay selected. Temporary unlocks expire.
2. Open **Suggested**, **Review**, **Protected** or **Selected**. Filter by category,
   minimum size and time since the last change. Sort by size, last change
   or name. Expand a group to inspect individual paths. Use the folder
   button to check them in Finder.
3. **Select** in **Suggested** shows the count and size of visible standard
   caches and logs. In **Review**, choose personal files, project and game
   caches, workflow logs, leftovers and unlocked folders individually.
   The selected total includes items hidden by a filter.
4. Choose **Review Selection** to see every path. **Delete Permanently** is a
   separate confirmation. The files don’t go to Trash, so the space comes back
   right away and you can’t put them back. History lists what was deleted.

Developer tools often clone files, so several folders can share the same disk
space. For developer and project caches, Cleaner counts only the space that
belongs to one item. The row also says how much it shares with other copies.
Other sizes are estimates from allocated disk blocks.

The nine standard categories cover app and web caches, game caches, logs and
reports, package caches, Xcode caches, simulators, Claude scratch files,
temporary folders and leftovers. You can turn each off. **Project caches** is also on when Upkeep finds a folder such as
`~/Github` or `~/Developer`.
Cleaner checks up to four independent locations at a time, or one in Low Power
Mode. For large folders it can read metadata in batches.
Before deleting an item, Cleaner checks every entry again and keeps the folder if the
contents have changed or cannot be verified.

- **App & web caches** checks bundle IDs and verifies the publisher for
  specific profile folders, including Chrome, Brave, Firefox, Edge, Claude,
  T3 Code and Docker Desktop. It skips bookmarks, passwords, browsing history and
  Docker images. **Game caches** checks Steam artwork and web caches. It
  skips games and saves.
- Open **App Coverage** after a cache or log scan to search the apps in
  `/Applications` and `~/Applications` and their subfolders. Choose a count to
  see that app’s matches. **No matches** means no eligible locations were found
  in this scan. **Skipped** explains exclusions, unreadable apps, Apple apps
  and missing or unsupported identifiers. Private containers stay out of scope.
- Standard cache and log matching uses installed bundle IDs across publishers.
  Additional matches such as `<bundle-id>.noindex` cache folders, standalone
  `<bundle-id>.log` files and IDs with underscores require individual review.
  A different capitalization must resolve to the same file on that disk.
  A display name or an app filename alone only enables Finder review.
- For other signed Electron apps, Upkeep checks the signed product name,
  profile ownership and the layout of individual web, compiled code and graphics
  caches. These items need individual review. The profile, settings, sessions
  and databases stay in place. A shared or unverified profile stays protected.
- **Logs & reports** includes app logs. Diagnostic reports and npm debug logs
  must be at least seven days old, and cached GitHub Actions logs must be at
  least 30 days old. Keep any copies you need. Online logs may expire.
- **Package caches** includes npm, pnpm registry metadata, Bun, pip, Yarn,
  SwiftPM, CocoaPods, Go, Cargo, Gradle, Electron, Playwright browsers,
  downloaded app updates, Homebrew’s catalog and completed Homebrew downloads
  at least 30 days old. The pnpm store and npx environments stay in place
  because installed commands can depend on them.
- **Xcode caches** covers compiler caches, build intermediates, indexes, Swift
  package checkouts, built apps, device support files and `dd` or `DerivedData`
  folders one level inside `~/.cache`. Upkeep skips archives and installed tools.
- **Simulators** covers system logs, caches, downloaded system assets and
  wallpaper snapshots inside shut-down simulators. iOS makes or downloads
  what it needs after the next boot. Installed apps, their data, accounts and
  photos stay in place. Removing wallpaper snapshots can reset the wallpaper.
  It also lists the Quick Boot state of closed Android emulators. The emulator
  does a full start next time and keeps its apps and files. Snapshots you named
  stay in place.
- **Claude scratch files** covers the temporary folder Claude Code makes for
  each chat, and the saved output of commands it ran. Upkeep lists folders and
  output files of 10 MB or more when the chat is closed, no process is using
  them and nothing has changed for 24 hours. Each one needs your review because
  it can hold work Claude never copied out. Folders with a Git repository appear
  separately so you can check for unpushed commits. Chat transcripts, smaller
  output files and settings stay in place.
- **Temporary folders** covers folders that scripts and tools leave directly in
  `/tmp`. Upkeep lists your own folders of 10 MB or more when nothing has
  changed for 24 hours and none of your processes are using them. Each one
  needs your review, and folders with a Git repository are labelled. Loose
  files, other people’s folders and macOS’s own folders stay in place.

**Scan Presets** can find the most space or focus on app caches and logs,
developer files, old downloads, large videos in Downloads or screen captures on
the Desktop. Presets replace the scan settings. They never start a scan or select files.

- **Project caches** looks up to five folders inside the chosen folder for
  JavaScript, Swift, Android and Rust projects. It covers Next.js, Webpack,
  Vite, Rspack, Turborepo, Brotli, ArkType and TypeScript caches, Swift
  `.build` folders, Android intermediates and Rust build files. Finished
  APK, AAB and Rust release programs stay in place. Upkeep skips source files.
  It protects unfamiliar cache contents, active projects and caches changed in
  the last hour. **Include installed packages** adds `node_modules` in projects
  with a lockfile. This is off by default. Install the packages again before you
  next run the project. **Include Next.js development chunks** adds
  recognised Turbopack scripts, styles and source maps in the server and
  browser chunk folders under `.next/dev`. This is off by default. Stop the
  server first. A development lock keeps these folders protected. Select a
  whole project or expand it to choose folders. Expect a rebuild on the next run.

The six personal file categories are off by default.

- **Installers** finds DMG, PKG and XIP files. **Archives** finds ZIP, 7z,
  RAR, tar and other supported compressed files.
- **Partial downloads** finds .part and .crdownload files with a supported
  original extension. They must be unchanged for at least 30 days. Moving a
  partial file can prevent a download from resuming.
- **Screen captures** recognises dated English macOS screenshot and screen
  recording names. The Desktop preset looks for captures unchanged for 30
  days. If your Desktop syncs to the cloud, choose another local folder.
- **Large files** starts at 100 MB. Narrow it to videos, audio, images,
  documents or archives and ISO files.
- **Duplicate files** starts at 1 MB. Upkeep compares equal-size files locally
  with SHA-256, up to 8 GB automatically. **Review** lists larger groups
  separately. Choose **Compare** to check a whole group or cancel to leave
  it protected. Upkeep reserves the oldest matching copy across all categories.
  **Compare Copies** shows the two local previews. **Keep This File Instead**
  changes the reserved copy for this scan and clears selections for that set.
  Both files are checked again before one is deleted. Dates and tags can differ.

The six personal file categories start in Downloads. **Choose Folder** lets
you check another local folder in your home directory. **Include one level
of subfolders** covers up to 100 direct subfolders with a total limit of
10,000 entries. Upkeep skips projects, packages, links, known backup folders
and cloud locations. When it recognises projects, **Review Project Caches**
opens a separate scan setup.

A partial scan keeps independently checked results and explains what was
skipped. Unverified groups of possible duplicates stay out of other categories.
Choose a smaller folder or review Files & Folders access in System Settings.

Use the **…** menu beside a file to exclude that location, its app or its
project where available. **Exclusions** also lets you choose a folder.
Choose **Include Again** and rescan to see the location again. Cleaner
exclusions don’t change Storage Explorer, update checks or Uninstaller.

Set the minimum time since the last change to 24 hours or 7, 14, 30 or 90
days. The default is seven days. Large files and duplicates have independent
size limits from 1 MB to 1 GB. Results explain which limits excluded files.
Each match counts once, even if it fits several categories.

**Protected** filters by activity, recent changes, ownership, access and incomplete
checks. An incomplete tool check keeps the affected caches locked.
If Upkeep cannot finish reading the app inventory, it protects app data and
leaves other categories available. Check the warning before scanning again.
**Quit & Rescan** asks one app to quit
normally. Save your work first. Quit Steam, Docker Desktop and T3 Code
yourself after finishing games, container work or active sessions.
**Review Anyway** is available for a recently
changed developer cache when no use is detected, or an unverified cache or
log folder with a bundle-style name and no known owner. **Unlock & Select**
applies to that folder for this scan and requires another acknowledgement at
confirmation. Deselecting or rescanning locks it again. Other app data needs
a matching Upkeep uninstall record and file identity. Files that change after
review, shared copies, active apps and helpers, links and inaccessible folders
stay protected. Cleaner skips system locations, shared containers and Upkeep
backups, but links to them when they use 100 MB or more. It never runs
automatically.

**See Large Items** appears above the results when Upkeep finds iMovie or Final
Cut Pro libraries, virtual machines, Docker’s disk image, simulator systems, the
Android SDK, Android emulators, the pnpm store, Xcode archives or iPhone backups
of 1 GB or more. It shows each size and how to free the space in the app or tool
that owns it. Simulator systems also show which simulators use them. Upkeep
never deletes these. If macOS hides a video library’s size, choose **Measure**.
macOS may then ask you to allow access.

### Update review

Skip one release without hiding later ones, or ignore an update until you restore
it in Settings. Skipped and ignored updates are left out of every count and
notification. Batch review separates recommended updates from manual actions,
major releases, prereleases, dependencies, and developer-environment changes.
Updates that would close an app, may ask for a password, or roll a Homebrew
package back to an older version start unchecked.

Once you start a batch, you can keep using Upkeep. The progress bar stays
visible as you switch pages. **Details** shows running and waiting items.
**Stop After Current** lets the current update finish and skips the rest.
Choose **View Results** to see what changed or needs attention.

<details>
<summary>More about update sources</summary>

- A Homebrew cask that matches an installed app appears once, as the app update.
- iPhone and iPad apps installed from the App Store on Apple silicon are listed
  with your Mac apps. Their updates open in the App Store. iPhone and iPad apps
  installed another way have no update source.
- Sparkle appcasts that declare a package installer open the app's built-in
  updater instead of downloading the package.
- Apps with an embedded updater stay labelled as such even when the publisher sets
  the feed at runtime. Some of these, such as ChatGPT, are checked through the
  feed packaged in the app.
- Publisher version services and Electron update servers report available
  releases. The app's updater or the publisher's installer handles installation.
  Electron prereleases are hidden
  from stable installs unless you include prereleases, and staged rollouts are
  shown once they reach everyone.
- JetBrains IDEs and Zoom are compared by build number, so patch releases with
  the same marketing version are found.
- In advanced app details you can attach an `owner/project` GitHub repo. Upkeep
  checks it has published releases before saving the mapping.
- External update actions stay pending until the installed app reports the
  expected version. Steam download progress is read from local manifests.
- Settings cover every source and developer manager, launch and background
  checks, beta visibility, and notifications.
- "Upkeep found updates" notifications have **Review** and **Update
  Recommended** buttons. Update Recommended opens the review instead when an
  update would quit a running app or ask for a password.
- When the [`mas`](https://github.com/mas-cli/mas) command-line tool is
  installed, App Store updates install with `sudo mas update` in Terminal, which
  asks for your password, instead of opening the App Store.
- GitHub allows 60 API requests an hour without signing in. When the GitHub CLI
  is signed in, Upkeep uses that sign-in for `api.github.com` only, raising the
  limit to 5,000. If the limit is reached, GitHub checks pause until it resets
  instead of failing one by one.

</details>

### Automatic updates

**Automatic updates** in Settings › General is off by default. It can install
Homebrew formulae only, or all recommended updates (stable, non-major versions
Upkeep can finish itself), after each scheduled check. Running apps, Homebrew
casks (which may ask for a password), and major versions always wait for you.
Nothing installs while the Mac is on battery, in Low Power Mode, offline, or on a
metered or Low Data Mode network; Upkeep tries again every 30 minutes.

### What's new and what it is

Lists and details panels show a one-line description of each app, package, and
model, from its package registry, the App Store, Homebrew, Steam, or Hugging
Face, or from Upkeep's own descriptions of runtimes, Apple apps, and common model
families. Homebrew and developer packages also show **What's New**: the GitHub
release notes for the version being offered, found through the package's
registry metadata or homepage.

### Reviewing an update

Open **Operations** in the toolbar to see running updates and up to 100 recent
operations from this session. **Command log** opens the captured output when
available. Use **⌘F** to search it, **⌘G** for the next match and **⇧⌘G** for
the previous one. Choose **Operations** to return to the list.

Each log holds up to 32 KiB. Long output can be shortened before it reaches that
limit. Check the installed and requested versions on the operation card to see
whether the update reached its target.

### Backups and recovery

Before a supported app update, Upkeep backs up the app and adds a History entry
that can restore it. Choose **Can Restore** in History to see available app backups
and uninstalled items you can put back from the Trash. For formulae and macOS,
History explains the Time Machine, versioned-formula, or macOS Recovery route.

**Recovery Storage** shows backup sizes, largest first. Use **Protected** to see
copies excluded from automatic cleanup. Refreshing this view only reads storage.
Upkeep checks retention at launch and after saving an app backup. It normally
keeps up to 3 backups per app and 20 overall, with a 5 GiB storage target.
Copies needed for pending or interrupted updates can take storage above that
target. If a backup cannot be measured, Upkeep keeps it.

Choose **History** in Cleaner or Uninstaller to see **Cleanups and uninstalls**. **Put Back** or
**Details** checks each original location and the corresponding Trash item.
Select only the items you want back. A reinstalled app or a file already
restored won’t block the others. Existing files are never overwritten.
If Upkeep can’t verify an item or its original folder, check Finder’s Trash.
Package-manager removals require reinstalling the package. Files that Cleaner
deleted can’t be put back. **Details** lists them.

### Uninstall

Open **Uninstaller** in the sidebar or choose **Show Uninstaller** from the
View menu. Find an app by name, path or bundle ID, filter running, App Store or
protected apps, or sort by installation date. **Largest first** shows sizes
as it measures apps, then sorts the list when it finishes. Choose **Stop**
to pause and **Largest first** to resume while the list is open.
**Refresh Apps** clears the previous sizes. In Low Power Mode, Upkeep
measures one app at a time.

Choose **Review** to see the app and optional files before confirming.
The review opens as soon as the checks finish, even if the size still
says **Measuring…**. Upkeep reuses a completed estimate for the same
installation while the list is open. No Cleaner scan or update check is
required.

You can also drop a single installed app onto **Uninstaller** or use Finder’s
**Services › Review Uninstall in Upkeep**. Either route opens the same review.
If Upkeep finds a signed removal tool from the same publisher, you can reveal
it in Finder. Upkeep never runs it for you.

For a Homebrew app, review declared deletions, services and other actions from
the installed receipt. Uninstaller disables automatic removal of unused
dependencies for this command. If the review says Terminal will open, expect
a possible administrator prompt. Upkeep never retries that command on its own.
Some scripts can have additional effects. Homebrew changes cannot be undone
with **Put Back**. If the receipt changes, reopen the review before proceeding.

Apps, Homebrew formulae and casks, developer packages, and local AI models can be
uninstalled from their details panel, options menu, or context menu:

- **Apps** move to the Trash after a running app is quit. Apps installed with a
  Homebrew cask use `brew uninstall --cask`. Administrator-owned apps, such as App
  Store apps, are moved by Finder, which asks for your password. Apps macOS
  protects, such as Safari, can't be removed.
- **App data** stays unchecked by default. Review each optional cache, log,
  preference, saved state, web store or Application Support item separately.
  Settings, sessions and local work can be lost. Sensitive items require an
  extra acknowledgement. Name-only matches are for Finder review. Upkeep
  rechecks the app and selected files before moving them and keeps anything
  it can’t verify. For a Homebrew cask, the review shows the exact command
  and requires a separate acknowledgement. Upkeep never adds `--zap`. The
  cask’s own uninstall scripts may remove files outside Trash.
- **Packages and models** use their own tool (`brew uninstall`, `npm uninstall
  -g`, `ollama rm`, and so on), or move a self-contained install such as Bun or
  Deno to the Trash. Remove any lines a tool added to your shell profile yourself.

### Duplicates

**Duplicates** in the Library sidebar lists apps installed in more than one place,
command-line tools installed more than once (for example the same npm package
under Homebrew's npm and under nvm), tools managed by two installers, and runtimes
with several versions installed.

- The copy in use is marked: for tools, the one that runs first on the `PATH`
  your Terminal uses (including folders nvm and similar tools add); for apps, the
  copy macOS opens by default.
- **Keep** rechecks the app you want to keep before moving each reviewed copy
  to Trash. It skips open apps and Homebrew casks and leaves app data alone.
  Review an individual copy to see all its uninstall options. Each removal
  appears in History. Runtime versions are removed one at a time.
- With nvm, each Node.js version has its own global packages, so a copy only runs
  while its version is active. For JavaScript tools that Homebrew also packages,
  such as pnpm, **Use Homebrew Instead** installs the tool once for every Node.js
  version and then removes the copies; nothing is removed if the install fails.
- **Not a Duplicate** hides a group; **Show Hidden Groups** brings it back.
- npm and corepack bundled with each Node.js, Python and Ruby packages (each
  environment needs its own), and Upkeep itself are never listed.

### Homebrew

Browse installed formulae and casks, with requested packages separated from
dependencies. **Pin Version** runs `brew pin`, so a formula stays at its installed
version. Automatic updates skip it until you unpin it.

For standalone apps without a release feed, Upkeep can compare the installed
version with Homebrew's public catalog even if Homebrew isn't installed. A
notice needs an exact filename and bundle ID plus a comparable version for
this Mac. If several apps share a filename, each must have a distinct,
verified ID. **View Listing** opens the cask page. For Spotify,
**Open App** lets Spotify check whether the release has reached your account.
These notices never install an update or transfer control to Homebrew.

Adoption is a separate action for eligible apps in `/Applications`. Upkeep
backs up the app before using Homebrew's `--adopt` workflow. Self-updating
casks, downloads without a usable version, versioned or preview channels,
suites, package installer targets and ambiguous matches can't be adopted.

Homebrew normally reports casks that update themselves (`auto_updates`) as
current, and its recorded version goes stale once the app updates. Upkeep
compares those casks with the version of the app actually installed, so an app
that is behind its cask is reported and one that updated itself is not. A cask
whose app isn't installed keeps Homebrew's answer. For command-line casks such
as GitHub Copilot CLI, Upkeep checks the linked Caskroom version. Adoption
requires a single matching app destination in the catalog. Similar names and
conflicting targets do not qualify.

`brew info` never refreshes Homebrew's cached catalog, so before reading your
packages Upkeep runs `brew update --auto-update`, the refresh Homebrew runs
before installs, at most once an hour (or every `HOMEBREW_AUTO_UPDATE_SECS`). It
skips the refresh when `HOMEBREW_NO_AUTO_UPDATE` is set in the environment or in
a Homebrew `brew.env` file. Nothing is installed or upgraded.

### Developer packages

Upkeep lists global packages for the managers you have installed:

- **JavaScript:** Node.js, nvm itself, Bun, Deno, npm, pnpm, Yarn, Volta, and fnm
- **Python:** Python/pip, pipx, uv, pyenv Python versions, Poetry (official
  installer), Conda base environments, and pixi global packages
- **Ruby and Rust:** RubyGems, rbenv Ruby versions, Rustup, and Cargo
- **Other tools** include Go, Composer, .NET tools, GitHub CLI, and extensions for
  VS Code, Cursor, VSCodium, Windsurf, Devin Desktop, Grok Build,
  Antigravity IDE, Kiro, Positron and RSCode.
- **Language toolchains:** Flutter, Dart global packages, swiftly (Swift),
  juliaup (Julia), GHCup (Haskell), opam (OCaml), and SDKMAN! (Java and JVM tools)
- **Kubernetes and cloud:** Krew kubectl plugins, the Google Cloud CLI, and Azure
  CLI extensions
- **Xcode:** simulator runtimes for the selected Xcode
- **Android SDK** includes the installed Android CLI and components in the
  active SDK. Upkeep uses `ANDROID_HOME`, `ANDROID_SDK_ROOT` or
  `~/Library/Android/sdk`, in that order. It runs `android sdk list` through an
  existing CLI installation. Each update targets one installed component on
  the stable channel with downgrades disabled. The CLI has its own update.
- **AI tools:** Claude Code installed with its native installer, on the release
  channel set in its settings (npm and Homebrew copies update with those managers)
- **System managers:** MacPorts, Nix, mise, and asdf
- **Containers:** Docker images pulled from a public registry

It keeps the executable path it found (such as an NVM Node install) when
updating, and lets you pick a specific release where supported. pnpm keeps global
packages in one folder whichever Node.js runs it, so they are listed once.

nvm is checked as a git checkout against its latest GitHub release and updated
with nvm's documented steps, only when the checkout is clean and on a release
tag. Some managers have their own update rules. swiftly toolchains update within
their minor release, GHCup tools are compared with GHCup's recommended version,
SDKMAN! candidates keep their vendor (a Temurin JDK is not offered Zulu), and
opam packages follow your last `opam update`. pyenv and rbenv versions are
grouped by release line (Python 3.12, Ruby 3.4) and offered the newest patch the
tool can install; the new patch is installed beside the old one, which you can
then remove. RubyGems checks the active rbenv or Homebrew Ruby and separately
checks user-installed gems for macOS Ruby. When macOS Ruby is the only Ruby,
its system gems appear as read-only. With rubygems.org as the sole
source, Upkeep checks each release’s Ruby, RubyGems and platform requirements.
npm is offered the newest release that supports the Node.js beside it. A
simulator runtime is offered an update only when it is a beta or release
candidate for the version the selected Xcode now ships; the update downloads the
matching runtime with `xcodebuild -downloadPlatform`. MacPorts warns when its
ports list has not been refreshed for two weeks, since only `sudo port
selfupdate` can refresh it. Poetry is checked only when the
official installer put it there; Homebrew and pipx copies update with those
managers.

Upkeep reads each editor's `product.json` and checks extension versions and
descriptions against that gallery. The same extension ID can refer to different
software on the Visual Studio Marketplace and Open VSX. For Grok Build,
Antigravity IDE, Kiro, Positron and RSCode, Upkeep checks the app's bundle ID
and bundled CLI commands before reading extensions. It leaves managed gallery
overrides in those editors to the editor itself.

Docker images are compared by content digest and updated with `docker pull`.
Upkeep only lists an image when its registry recognises the local digest, so
local builds are never flagged or overwritten, even when they share a public
image's name. Unqualified names are checked only when they are on Docker's
official image list, so local project names are not sent to Docker Hub.
Upkeep uses HEAD requests, which do not count toward Docker Hub's pull limit.
It doesn't sign in to registries, so private images aren't listed, and a
stopped Docker daemon is skipped quietly.

**Cleanup** for Homebrew, npm, pnpm, and uv starts with a dry run, shows the
estimated size (or says when a manager can't predict it), asks before cleaning,
and reports the space reclaimed.

### CVE Checker

Open **CVE Checker** in the System sidebar and choose **Check CVEs**. Checks also
run after launch, scheduled, and manual refreshes while **Automatically check CVEs**
is on (the default). No API key is needed.

| Software | Advisory source |
| --- | --- |
| Developer packages | [OSV](https://osv.dev) |
| Homebrew core formulae | [Homebrew advisory feed](https://formulae.brew.sh/api/advisories.json) |
| Selected apps and official casks | [NVD](https://nvd.nist.gov/developers/vulnerabilities) |

Apps and updates with known advisories get a CVE badge that links to the results.
**Review Updates…** reviews every affected item that has an update available.

> [!NOTE]
> An empty result means the source returned no known advisories for that version,
> not that the software is safe. A badge does not claim the available update fixes
> the advisory.

<details>
<summary>Coverage and limits</summary>

- NVD mappings currently cover stable Chrome, Firefox, Thunderbird, Safari, VLC,
  and Visual Studio Code. NVD matches are *potential* CVEs; check the linked
  record for platform applicability.
- Homebrew's feed has limited coverage. Third-party taps, unusual version schemes,
  unknown identities, and prereleases are marked **not covered**.
- Cask results use Homebrew's receipt version, which can lag an app's own updater.
- Advisories show the highest available source severity (CVSS where supported) and
  any fixed releases listed for the package. Missing ratings show as **Unrated**;
  missing fix data does not mean no fix exists.
- Records sharing CVE/GHSA aliases are grouped as one issue.
- Unavailable, rate-limited, or partial sources produce an **incomplete** check.
  NVD requests are paced at least 6.1 seconds apart.
- Results are kept for the app session. A changed version, or a result older than
  24 hours, needs a new check.
- Checks never install updates, and do not scan project lockfiles, embedded
  libraries, unlisted transitive dependencies, or macOS itself.

</details>

### Post-Quantum Readiness

**Post-Quantum** in the System sidebar checks whether software on this Mac uses
NIST post-quantum key exchange (ML-KEM, FIPS 203), which CISA, the NSA and major
technology companies urged everyone to adopt in December 2026. Traffic recorded
today with classical key exchange could be decrypted once large quantum computers
exist.

| Component | Ready when |
| --- | --- |
| macOS networking and Safari | macOS 26 or later, without Apple's `AllowPQTLSFallback` workaround |
| Chrome, Edge, Brave and Chromium | Based on Chromium 131 or later, with no policy turning it off |
| Firefox | Version 132 or later, with no policy or `about:config` setting turning it off |
| SSH client | It supports `mlkem768x25519-sha256` **and** your SSH config offers it first |
| SSH hosts | Each `Host` block in `~/.ssh/config` that changes key exchange still offers ML-KEM first |
| OpenSSL and curl | Built with OpenSSL 3.5 or later (or LibreSSL 4.3 or later) |
| Node.js, Python and Ruby | Linked to OpenSSL 3.5 or later. Covers Homebrew, nvm, Volta, fnm, uv, pyenv, python.org, Conda and rbenv copies |
| Go | 1.24 or later |
| GnuPG | 2.5 or later, which can use Kyber (ML-KEM) encryption keys |
| Electron apps | Built on Electron 34 or later, read from the app's bundled Electron Framework |
| Caddy | 2.10 or later |
| nginx | Runs with OpenSSL 3.5 or later, and no `ssl_ecdh_curve` line in its Homebrew config that leaves ML-KEM out |
| FileVault | On. AES-256 is already quantum-safe |
| Database dumps | No `.sql`, `.sql.gz`, `.dump` or `.pgdump` files of 10 MB or more left unencrypted in your home folder |

**Fixing what it finds:**

- **Updates:** when Upkeep has an update that helps (a browser, or a Homebrew
  formula such as `openssl@3`, which Homebrew's Python, Ruby and curl link to),
  **Review Updates…** opens the usual update review, then checks again.
- **SSH:** **Apply Fix…** adds a `Host *` block with the `KexAlgorithms` line
  to the end of `~/.ssh/config` after you confirm, so your own `Host` blocks keep
  their settings. Upkeep saves a backup first, and **Undo** removes only its lines.
- **macOS:** opens the macOS page or Software Update.
- **FileVault:** opens Privacy & Security in System Settings.
- **Database dumps:** lists each file with **Show in Finder**, so you can delete
  or encrypt it.
- **Everything else:** a command or setting to copy. When macOS's own curl or
  OpenSSL can't be updated but a ready Homebrew copy is installed, Upkeep points
  to that copy.

**Test Server** (toolbar) checks whether a server actually uses post-quantum key
exchange: HTTPS, SSH, and PostgreSQL, MySQL, SMTP and IMAP over STARTTLS. Each
test reports what the server picks when a client offers ML-KEM first, and whether
it accepts ML-KEM at all, with the TLS version, cipher and signature. Like
[Cloudflare Radar's post-quantum checker](https://radar.cloudflare.com/post-quantum),
HTTPS tests also look for three server bugs that break post-quantum clients: a
ClientHello split across packets that the server drops, a HelloRetryRequest the
server can't complete, and a key share the server doesn't know. Upkeep builds
these ClientHellos itself and reads only the server's first reply, so HTTPS
tests need no OpenSSL, and SMTP on port 465 and IMAP on 993 are tested the same
way. Enter
several hosts separated by spaces or commas, test every `Host` in
`~/.ssh/config` at once, and save servers to test again later. SSH tests stop
after key exchange: they never log in or save the host key. STARTTLS tests never
log in or send a query. STARTTLS tests need OpenSSL 3.5 or later from Homebrew.

> [!NOTE]
> macOS's default SSH policy (`/etc/ssh/crypto.conf`) offers classical
> `ecdh-sha2-nistp256` before ML-KEM, so most servers never use post-quantum key
> exchange. Upkeep can add a `Host *` block with a `KexAlgorithms` line to the
> end of `~/.ssh/config` once you confirm, with a backup and Undo.

The readiness check is local: Upkeep reads version output, preferences, app
version files, `ssh -G` and `fdesetup status`, finds dumps with Spotlight (names
and sizes only), and connects to nothing. Only Test Server connects, to the
servers you name. A ready result means the software offers post-quantum key
exchange; the server must support it too.

Symmetric encryption and hashes (AES-256, ChaCha20-Poly1305, SHA-256, HMAC) are
already quantum-safe. Signatures on certificates, SSH keys and code still use
RSA, ECDSA or Ed25519; they can't be used to read recorded traffic, so moving to
ML-DSA is a medium-term change. Source code, VPNs, and apps with their own TLS
libraries are not checked.

### Apple Silicon migration

In **Applications**, open the filter menu and choose **Intel-only**. This lists
apps with a confirmed Intel-only executable and excludes unknown architectures.
On an Apple Silicon Mac, select an app and choose **Move to Apple Silicon** to
find its update manager, Homebrew cask or developer releases.

If a native edition is available, install it at the same location yourself.
Choose **Verify Installed App** to check the main executable for ARM support,
including Universal builds, even when the version stays the same. Upkeep skips
helper executables. The result stays visible when the app leaves the filtered list.

### Local AI models

Upkeep finds installed Ollama and LM Studio models and compares them with their
registry or Hugging Face source. Updates run through `ollama pull` or `lms get`,
so credentials and storage stay with your runtime.

Models in the Hugging Face cache (`~/.cache/huggingface/hub`, or `HF_HUB_CACHE`
and `HF_HOME`), such as MLX models, are compared with their repository's `main`
branch. Updates run `hf download` for the files already cached, so the Hugging
Face CLI must be installed. Models downloaded at a pinned revision are left
alone, and gated or private models can't be checked without signing in.

## Links

`upkeep://` links open a section or start a check, for example from a script or
Shortcuts' **Open URL** action. Links never install or remove anything.

| Link | Opens |
| --- | --- |
| `upkeep://updates` | Updates (also `upkeep://`) |
| `upkeep://dashboard` | Mac Dashboard |
| `upkeep://monitor` | Menu bar layout, sources and monitor alerts |
| `upkeep://storage` | Storage Explorer, without starting a scan |
| `upkeep://cleaner` | Mac Cleaner, without starting a scan or moving files |
| `upkeep://uninstaller` | Uninstaller, without starting a removal |
| `upkeep://applications`, `homebrew`, `developer`, `models`, `macos`, `history`, `duplicates`, `cve`, `post-quantum`, `adoptable` | That section |
| `upkeep://search?q=firefox` | Search results |
| `upkeep://review` | Update review |
| `upkeep://check` | Starts a full check |

## Privacy and permissions

Update checks contact the publishers and registries for the sources you enable,
and descriptions and release notes are looked up from the same registries and
GitHub. Preferences, diagnostics, history, and backups stay on your Mac, and Upkeep
runs no analytics service of its own. See [PRIVACY.md](PRIVACY.md) for exactly
what is read, sent, and kept.

macOS may ask for App Management access, notifications, permission to control
Terminal (for Homebrew and `mas` commands that need your password) or Finder (to
move administrator-owned apps to the Trash), or authentication for a specific
action. Review updates, uninstalls, and cleanup before confirming them. App
backups are limited and do not replace a system backup.

## Limitations

- Some apps only update through their publisher's updater or the App Store.
- Unavailable, blocked, or rate-limited sources can leave a check incomplete.
- Package-manager changes can affect your development environment. Arbitrary
  downgrades and automatic system rollback are not supported.
- Homebrew historical versions follow its versioned-formula model; old cask
  releases are only available when the cask exposes them.
- macOS 14 is the deployment target. The current universal build has run on
  Apple silicon with macOS 27, including the Intel executable under Rosetta.
  Native Intel hardware and earlier macOS releases remain unverified.

## Build from source

You need **Xcode 26.6+ (Swift 6.3+)** or matching Command Line Tools with the
**macOS 26 SDK or newer**. No Apple Developer account or signing secrets are needed.

```sh
git clone https://github.com/dyd4dsh7/UpKeep.git
cd UpKeep
swift test
./script/build_and_run.sh
```

<details>
<summary>Toolchain notes and benchmarks</summary>

The SDK is newer than the macOS 14 target because newer SwiftUI APIs sit behind
availability checks. Tests use the toolchain's bundled Swift Testing, so no extra
package, backend override, or linker paths are needed. `UpkeepState` selects
SwiftUI's native State property wrapper without the macOS 27 SDK's macro plugin.

For offline performance measurements, run
`./scripts/benchmark-performance.sh outputs/performance/current.log`. It uses an
optimized build and fixtures, and never runs package managers or applies updates.
Add `services` or `search` after the log path to benchmark diagnostics and release
sorting, or global search. The [live scan benchmark](docs/performance/2026-11-22-live-scan.md)
measures a real full scan and the effect of its caches.

</details>

## Contributing and security

- Setup, project layout, and PR guidance: [CONTRIBUTING.md](CONTRIBUTING.md)
- Bugs and proposals: [GitHub Issues](https://github.com/dyd4dsh7/UpKeep/issues)
- Vulnerabilities (report privately): [SECURITY.md](SECURITY.md)
- Maintainer releases: [release guide](docs/releasing.md)

## Licence

Upkeep's original code and artwork are [MIT licensed](LICENSE). Third-party logos
in `Sources/Upkeep/Resources/ThirdPartyLogos/` belong to their owners and are
**not** covered by the MIT licence. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
for each logo's source and terms. Third-party names and logos do not imply
endorsement.
