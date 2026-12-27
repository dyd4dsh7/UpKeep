# Changelog

All notable changes to Upkeep are documented here.

## Unreleased

## 0.34.0 — 2026-12-27

- Cleaner now deletes files permanently instead of moving them to Trash, so you get the space back right away. The confirmation says so before you delete, and History lists what went. You can’t put these files back. Uninstalling an app still moves it to Trash. Items cleaned by earlier versions can still be put back while they’re in Trash.

## 0.33.0 — 2026-12-27

- Cleaner points out the large items it leaves alone. **See Large Items** lists video libraries, virtual machines, Docker’s disk image, simulator systems, the Android SDK and emulators, the pnpm store, Xcode archives and iPhone backups of 1 GB or more. Each one says how to free the space. Simulator systems also show which simulators use them and when they were last used.
- **Claude scratch files** now covers the saved output of commands from closed chats when it reaches 10 MB. A stuck command can leave gigabytes behind.
- **Temporary folders** is a new Cleaner category for folders that scripts and tools leave in `/tmp`. It lists folders of 10 MB or more once nothing has changed for 24 hours and nothing is using them. Folders with a Git repository are labelled so you can check for unpushed work.
- When files change after a scan, the cleanup summary now says Upkeep didn’t move them instead of saying it couldn’t confirm the move.

## 0.32.0 — 2026-12-27

- Cleaner adds **Claude scratch files**, the temporary folders Claude Code leaves behind after each chat. It lists folders of 10 MB or more once the chat is closed and nothing has changed for 24 hours. Chat transcripts stay in place. Folders with a Git repository get their own row so you can check for unpushed work.

## 0.31.0 — 2026-12-27

- Cleaner finds far more space. **Simulators** is a new category for system logs, caches, downloaded system assets and wallpaper snapshots in shut-down simulators. It also lists the Quick Boot state of closed Android emulators. Installed apps, accounts, photos and snapshots you named stay in place.
- **Project caches** is on by default when Upkeep finds your projects folder. It looks up to five folders down and now covers Swift, Android, Rust and Turborepo builds. Turn on **Include installed packages** to review `node_modules` in projects with a lockfile.
- **Package caches** adds Bun, Gradle, CocoaPods, Go, Cargo, Electron, Playwright and downloaded app updates. Homebrew downloads qualify after 30 days instead of 120. **App & web caches** covers T3 Code’s preview browser.
- **Xcode caches** adds built apps, Swift package checkouts, device support files and build folders in `~/.cache`. Build caches containing links or app bundles no longer stay locked.
- Sizes for developer and project caches count only the space you get back. Bun and other tools share disk space between copies of `node_modules`, so a 1 GB folder can free almost nothing. Each row shows how much it shares.
- Choose **Scan Presets › Find the most space** to turn on every rebuildable category. Select a whole project or simulator with one checkbox. Results link to Upkeep’s own backups when they use 100 MB or more.
- Scans check up to four locations at once instead of two, and several projects at a time. Low Power Mode still uses one.
- Cleanups show which item is being checked. When they finish, you see how much moved. Choose **Open Trash**, then empty it to get the space back.

## 0.30.4 — 2026-12-27

- Keep using Upkeep while updates run. The progress bar follows you between pages. Open **Details** to see what’s running and what’s waiting, or choose **Stop After Current** to skip the rest.
- **Review Updates** now preselects only recommended updates, including when you start from CVE Checker or Post-Quantum. Updates that may close an app, ask for a password or roll back a Homebrew package start unchecked.
- Switch between **All** and **Selected** to review your choices. After the batch finishes, open **View Results** to see what updated, failed, opened elsewhere or never started.

## 0.30.3 — 2026-12-27

- **⌘Q** and **Quit** in the Dock now close Upkeep’s windows and keep the menu bar readings live when **Close to menu bar** or **Menu bar only** is on. This also works with Settings open or the main window minimized.
- To exit completely, press **⌥⌘Q** or choose **Quit Upkeep Completely** from the menu bar. To restore the usual **⌘Q** and Dock behaviour, turn off both options in **Settings › General**.

## 0.30.2 — 2026-12-27

- Close the last window with the red button or **⌘W** to hide the Dock icon and keep Upkeep running in the menu bar. Right-click the menu bar item and choose **Open Upkeep** to return. **⌘Q** still quits Upkeep.
- **Close to menu bar** is on by default. Turn it off in **Settings › General** to keep the Dock icon visible. If the menu bar item is off, the Dock icon stays visible.
- Fixed **Menu bar only** so opening Upkeep from Finder keeps the Dock icon hidden.

## 0.30.1 — 2026-12-25

- Fixed a false Rustup scan warning when a Rust toolchain update is available. Upkeep now shows the update in Developer Packages.

## 0.30.0 — 2026-12-25

### Monitor and the menu bar

- Open **Monitor** to customise up to 18 readings. Change labels, text size, spacing and graphs, colour the network arrows, or click a live value to see the details.
- Choose **Mini Columns** to fit CPU, GPU, RAM, disk usage, network speeds and battery into one strip. Readings can stack or shrink before moving into overflow. Save separate Laptop, Desktop and External Display layouts and undo a layout switch.
- Click the Upkeep icon for a compact dashboard. Expand CPU and memory together, check charging estimates or open Storage Explorer. Right-click for updates and settings, including an option to restore the Dock icon.
- Pinned readings stay live when you open the menu or pause the full dashboard. Changing the refresh rate keeps the running-app list in place. Adaptive refresh slows from one second to five on battery or in Low Power Mode, and sampling starts fresh after wake.

### Mac activity and performance

- Explore one-hour and 24-hour trends, CPU core groups, GPU memory, individual disks and network interfaces, battery time and charging power. Temperature and fan sensors, Bluetooth battery readings, daily battery health history and local alerts are optional.
- **Running Apps** groups matching helpers and ranks apps by CPU, memory or CPU power where available. Activity warnings link to the relevant apps, graphics, Storage Explorer or Cleaner.
- Monitor refreshes changing values without rebuilding the editor. Upkeep also reuses network buffers and avoids saving a full-window image for restoration.

### Cleaner, Uninstaller and Storage Explorer

- **App Coverage** shows matches and skipped apps by name or bundle ID. Review alternate bundle-ID paths and verified Electron caches individually. Browser scans recognise more profiles and graphics caches. Incomplete app inventories keep app data protected.
- Cleaner checks large caches in batches, rechecks individual files before moving them and skips incomplete duplicate comparisons. Cleaner and Storage Explorer can each measure two independent locations at once, or one in Low Power Mode.
- Storage Explorer shows each area as it finishes and reuses its breakdown and warnings. Stop a rescan to restore the last completed view.
- Uninstaller opens verified reviews while app sizes finish loading. It keeps completed sizes until you refresh the app list.

### Mac compatibility

- The universal app runs natively on Apple silicon and Intel Macs with macOS 14 or newer. The updater checks the processor and macOS requirements before replacing Upkeep.
- Dashboard and menu bar memory readings use the kernel’s page size when running under Rosetta.

## 0.29.0 — 2026-12-22

- Added a live Mac Dashboard with CPU, memory, storage, disk and network activity, running apps and optional menu bar monitoring.
- Added **Storage Explorer** with read-only folder breakdowns, project output, simulator sizes and a local view of what grew between scans.
- Added **Mac Cleaner** with 13 categories, scan presets, progress updates and separate Suggested, Review, Protected and Selected totals. Filter by category, size, age or protection reason.
- Cleaner keeps independently checked results from partial scans, remembers exclusions and offers separate large-file comparisons with side-by-side duplicate previews.
- Check browser, Steam, package and Xcode caches, logs and app leftovers. Optional project scans recognise Next.js, Webpack, Vite, Rspack, Brotli, ArkType and TypeScript caches. Next.js development chunks have a separate opt-in and require individual review.
- Look for installers, archives, partial downloads, screen captures, large files and duplicates in a chosen folder. Include direct subfolders, adjust age and size limits, narrow large files by type and choose which matching copy to keep.
- Protected results explain how to quit and rescan or review one eligible locked folder. Upkeep checks files again before moving them to Trash.
- Added **Uninstaller** with Finder review, app search, filters and size sorting. Optional files start unchecked. Review declared Homebrew removal actions before confirming separately.
- History records cleanup progress and offers per-item recovery from Trash. Put Back checks the original location and never replaces an existing file. Homebrew removals require reinstallation.

## 0.28.0 — 2026-12-22

- Open Settings › Sources › Browse Catalog to look up Mac apps before installing them. Search publisher releases, Homebrew apps and formulae, or browse regional Mac App Store charts.
- Added 1,600 publisher channels across browsers, developer tools, design apps, cloud storage and more. Upkeep checks the installed edition, release channel, processor and macOS version when the publisher provides them.
- GitHub checks confirm that a Mac download exists. If the latest tag is missing its Mac archive, Upkeep can find an earlier compatible release. When GitHub pauses checks, Upkeep shows the reset time.
- Homebrew can flag a newer release for a standalone app when both the filename and bundle ID match. Preview builds, conflicting matches and unversioned downloads stay separate. Apple silicon Macs flag downloads that require Rosetta.
- Mac App Store searches distinguish Mac versions from iPhone and iPad versions. Search by app name, bundle ID, numeric ID or App Store link, and export catalog results as CSV from the command line.
- Added Android CLI and SDK component updates and extension checks for more editors, including Kiro, Positron and RSCode. RubyGems lists installations separately, and Homebrew distinguishes command-line tools from missing apps.
- Upkeep now checks the Steam client on its installed channel, shows Safari even when its Applications shortcut is hidden, and keeps nightly builds separate from stable releases.

## 0.27.11 — 2026-12-22

- Upkeep now checks for Claude Desktop updates and shows a newer version already downloaded on your Mac, even when Claude’s public release feed is behind.

## 0.27.10 — 2026-12-20

- Fixed a pnpm update failure when several Node.js installations share the same global packages. Upkeep now prefers the standalone pnpm launcher and skips automatic self-updates through Corepack.

## 0.27.9 — 2026-12-18

- Upkeep now marks gems supplied by macOS as read-only. When rubygems.org is your only gem source, Upkeep checks Ruby, RubyGems and platform requirements before offering or installing a release.
- When building psych, Upkeep looks for Homebrew’s libyaml headers. RubyGems errors now highlight the cause in Update Results.

## 0.27.8 — 2026-12-18

- Fixed a false failure after successful Node.js updates through nvm. Upkeep now checks the new version’s executable and records the update in History.

## 0.27.7 — 2026-12-18

- Fixed an issue that could leave Upkeep waiting for you to quit manually during a self-update. Once the download is verified, Upkeep closes an idle **Review Updates** sheet and waits for you to finish with any other blocking dialogs before restarting automatically.

## 0.27.6 — 2026-12-18

- Fixed an issue where Finder information on apps such as Vitals could block an update. Upkeep still checks both apps’ signatures and confirms they come from the same publisher.
- **Update Results** now shows app icons and the requested version for failed updates. A warning icon distinguishes partial success from a batch where every update failed.
- If a signature check fails, Upkeep tells you whether the problem is with the installed app or the download and suggests what to do next.

## 0.27.5 — 2026-12-15

- When you uninstall an app and choose to remove its data, Upkeep asks macOS to retry any items it couldn’t move to the Trash because of permissions. It skips files that are already gone.
- If any data remains, Upkeep confirms the app was uninstalled. Choose **Show in Finder** to review the remaining files and folders.

## 0.27.4 — 2026-12-12

- **Diagnostics** lets you jump straight to the last completed scan, its warnings or its errors. You can search within the scan and remove the scan filter without losing your search.
- **Operations** shows recent updates and lets you search their command logs with ⌘F. Use ⌘G and ⇧⌘G to move between matches.
- **History** has a **Can Restore** filter. **Recovery Storage** lists backups by size and shows which copies are protected. Regular backups now have a 5 GiB storage target. Copies needed for interrupted or pending updates stay protected.
- **Applications** can show Intel-only apps. On Apple silicon, you can find a native edition and verify that you installed it, even if its version number stayed the same.
- Repeated checks reuse more cached results. Upkeep compresses large publisher responses, skips unchanged file writes and formats Sparkle release notes only for the selected update.
- The app download is smaller, and redirects and retries release temporary downloads sooner.

## 0.27.3 — 2026-12-04

- **Test Server** checks whether clients trust each certificate for the host name tested, and says why not: expired, a different host name, self-signed or from an unknown authority, or revoked. It also shows who issued the certificate and how many days are left before it expires.
- Certificate expiry, trust and issuer are shown for mail and database servers tested with STARTTLS too, not only HTTPS, and their signature names the certificate's key, such as ECDSA P-256, as HTTPS results do.
- **Check daily** also notifies you when clients stop trusting a saved server's certificate.
- Test Server results are grouped into Key Exchange and Certificate. Saved servers are listed when the sheet opens, with their last result and certificate expiry, a Test button and a way to remove them. **Clear** returns to that list, and Check daily shows when it last ran.
- Servers that use a NIST curve, such as Microsoft 365 mail, show P-384 or P-256 instead of "ECDH".
- A server that doesn't answer on its STARTTLS port says so, instead of "The TLS handshake did not finish."

## 0.27.2 — 2026-12-04

- **Test Server** shows when an HTTPS server's certificate expires, and warns when it has expired or expires within two weeks.
- **Check daily** in Test Server tests your saved servers once a day and sends a notification when one changes: a server that stops using post-quantum key exchange, a new server bug, or a certificate about to expire. It's off until you turn it on, and notifications need to be on in Settings.
- A connection that fails by chance, as a busy server or network can make happen, is tried again before Test Server reports a server bug. Before, one dropped connection could be reported as a split ClientHello bug.
- The divider on the Post-Quantum page no longer moves the first time you pick a component.
- A setting to copy, such as the SSH one, no longer breaks in the middle of a word. Copy moves below it when it doesn't fit beside it, and a long one scrolls.

## 0.27.1 — 2026-12-04

- **Test Server** checks HTTPS servers about three times faster, starting every check at once. Seven servers take about half a second.
- The Post-Quantum page does far less work each time it redraws, looking up available updates once instead of once per row.
- In a narrow window, a component's buttons stay on one row, and **Show in Finder** or **Show App** moves into the ⋯ menu.

## 0.27.0 — 2026-12-04

- **Test Server** checks HTTPS servers the way Cloudflare Radar's post-quantum checker does, from your Mac. It looks for three bugs that break post-quantum clients: a ClientHello split across packets that the server drops, a HelloRetryRequest it can't complete, and a key share it doesn't know. Each one found comes with what to fix.
- HTTPS tests no longer need Homebrew OpenSSL. Upkeep builds the ClientHellos itself and reads only the server's first reply, never sending a request. They also report TLS 1.2 servers, give up on an unreachable server after 8 seconds instead of 25, and test SMTP on port 465 and IMAP on 993 directly instead of with STARTTLS.
- Coverage & Privacy says Electron 34 apps are ready, matching the check, and links to Cloudflare Radar's post-quantum page.
- **Test Server** for SSH also offers sntrup761 by the name OpenSSH 8.5 to 9.8 use, so Ubuntu 22.04 and 24.04 and Debian 12 servers are no longer reported as classical. A `RemoteCommand` in `~/.ssh/config` no longer makes every test fail, and an older ssh earlier on the list no longer stops the test when a newer one is installed.
- **Apply Fix…** for SSH is no longer offered when another ssh on this Mac doesn't know ML-KEM, because that ssh would refuse to run with the setting, or when an earlier `KexAlgorithms` line in your own config would override it. Upkeep tries the fix on a temporary copy of the file first. When `~/.ssh/config` is a link, as into a dotfiles repository, the confirmation warns that every computer sharing the file gets the setting, and the backup stays in `~/.ssh`.
- **Undo** keeps the `Host *` line when settings were added below Upkeep's block, so they don't end up under the Host block above it.
- Host blocks in files that `~/.ssh/config` includes, such as OrbStack's or Colima's, are listed and checked.
- Chrome, Edge and Brave web-app shims are no longer listed as browsers.
- Go advice says to set `go 1.24` or later in each program's `go.mod`, since Go keeps classical key exchange for modules with an older `go` line.
- The **Copy** button says Copied only for the command just copied, and changes back after two seconds.

## 0.26.3 — 2026-12-04

- **Test Server** for SSH reports the server itself, not the jump host, for hosts that use `ProxyJump`. Before, the jump host's key exchange could make a classical server look post-quantum.
- When an earlier `KexAlgorithms` line in `~/.ssh/config` overrides Upkeep's block, SSH now says so and points to that line, instead of offering **Apply Fix…** again and saying it worked.
- nginx is judged by the OpenSSL it runs with, not the one it was built with, and a comment after `ssl_ecdh_curve` no longer counts as a setting.
- Apps built on Electron 34 are shown as ready, since its Chromium already offers ML-KEM.
- **Test Server** on Macs whose ssh doesn't know ML-KEM says to install a newer OpenSSH, instead of failing every test.
- `github.com` and `github.com:443` are the same server: tested once, and saved once.
- **Test Server** controls are disabled while a test runs, so a second request is no longer silently ignored.
- A comment on a `Host` line in `~/.ssh/config` is no longer listed as a host.
- **Undo** after moving an earlier Upkeep fix puts the old line back, so `~/.ssh/config` is as it was.
- The database dump check asks Spotlight only for files of 10 MB or more, so thousands of small `.sql` files can't make it fail, and it says that dumps in Documents, Desktop or Downloads are found only when Upkeep may read those folders.

## 0.26.2 — 2026-12-03

- **Apply Fix…** for SSH now adds a `Host *` block to the end of `~/.ssh/config` instead of a line at the top. ssh uses the first value it reads, so the top line overrode `Host` blocks that set their own key exchange, and older servers that needed them could stop connecting. A fix applied by 0.26.0 or 0.26.1 is flagged when it overrides a `Host` block, and applying again moves it.
- **Undo** removes only Upkeep's lines, so changes made to `~/.ssh/config` since are kept, and it says when there was nothing to remove.
- Safari is judged by the macOS version, since Apple ships Safari 26 to macOS 14 and 15, which still use classical key exchange.
- **Test Server** uses the `Port` from `~/.ssh/config` when you don't type one, accepts IPv6 addresses in brackets, treats port 22 as SSH, and only offers to save valid hosts.
- The Post-Quantum check runs each tool's versions at once and reads FileVault while Spotlight looks for database dumps, so it finishes in about two-thirds of the time (416 ms to 278 ms on a test Mac).
- **Test Server** tests every server at once and shows each result as it arrives, so one slow or unreachable server no longer holds up the rest. Six servers took 1.8 seconds instead of 3.4. Results stay in the order you entered them.

## 0.26.1 — 2026-12-03

- Upkeep no longer offers a Homebrew update for an app that updates itself when Homebrew already installed the newest version. Discord, for example, can replace Homebrew's newer build with its own, so `brew upgrade` had nothing to do and the update failed every time.
- After opening an app's own updater, Upkeep keeps checking for up to 30 minutes, because apps such as GitHub Desktop and VS Code install the update when they restart. It warns only if the update never arrives.
- Batch results say where Upkeep sent you, such as "Opened the developer’s download page", instead of "Opened Developer".

## 0.26.0 — 2026-12-03

- **Post-Quantum**, in the System sidebar, checks whether this Mac uses NIST post-quantum key exchange (ML-KEM), following the 2 December 2026 CISA, NSA and industry statements. It covers macOS networking and Safari, Chrome, Edge, Brave, Chromium and Firefox (including policies and settings that turn it off), Electron apps, the SSH client and each `Host` in `~/.ssh/config`, OpenSSL, curl, Node.js, Python, Ruby and Go (including copies from nvm, Volta, fnm, uv, pyenv, python.org, Conda and rbenv), GnuPG, Caddy and nginx. It also checks FileVault and lists large unencrypted database dumps in your home folder. All checks are local.
- macOS's default SSH policy offers classical `ecdh-sha2-nistp256` before ML-KEM, so most servers skip post-quantum key exchange. **Apply Fix…** adds one line to the top of `~/.ssh/config` after you confirm, saves a backup first, and can be undone.
- **Review Updates…** offers the browser, app and Homebrew updates that help, including `openssl@3` for the Homebrew tools that link to it, then checks again. Other findings come with a setting to open or a line to copy, and macOS's curl and OpenSSL point to a ready Homebrew copy when one is installed.
- **Test Server** checks HTTPS, SSH, and PostgreSQL, MySQL, SMTP and IMAP over STARTTLS. It shows what each server picks by default and whether it accepts ML-KEM at all, with the TLS version, cipher and signature. Test several hosts at once, every SSH host in your config, or servers you saved. SSH tests stop after key exchange and never log in.

## 0.25.32 — 2026-12-02

- Homebrew updates target the installed formula even when a cask shares its name. If Homebrew has a receipt for a missing app, Upkeep shows the reinstall command.
- pnpm can launch through its npm-installed shell script and updates its own global package with `pnpm self-update`.
- uv-managed Python shows the newest installed patch for each release line, even when uv keeps older patches for pinned projects.
- Hugging Face updates show a CLI setup link when `hf` is missing and wait for it before joining a batch.
- GitHub and Sparkle prereleases stay on their installed channel. Version transitions show full versions on hover, and Homebrew formula rollbacks are labelled “Older version.”

## 0.25.31 — 2026-11-24

- Homebrew Adoption no longer offers a cask that conflicts with one already installed. For example, UTM was offered as utm@beta while the utm cask was installed, and adopting it failed because both casks install UTM.app.
- Homebrew Adoption is only offered for apps directly in /Applications. Homebrew can only adopt an app there, and for an app elsewhere, such as ~/Applications, it installed a second copy instead.

## 0.25.30 — 2026-11-24

- Fixed pnpm global packages appearing once for every nvm Node.js version. pnpm keeps them in one shared folder, so Duplicates showed one install as several copies, and keeping one could have removed it. They are now listed once.
- Duplicates explains when copies belong to different nvm Node.js versions, where each copy only runs while its version is active, and warns that keeping one leaves the command available only with that version.
- JavaScript tools installed more than once that Homebrew also packages, such as pnpm, offer Use Homebrew Instead: Homebrew installs the tool once for every Node.js version, then the copies are removed. Nothing is removed if the install fails.

## 0.25.29 — 2026-11-24

- Duplicates has a clearer layout: groups are cards under one heading per kind, each copy shows where it lives instead of repeating its name, and Keep is the main button only on the recommended copy.
- The copy in use is marked: for tools, the one that runs first on the PATH your Terminal uses (including folders added by nvm and similar tools); for apps, the copy macOS opens by default. Upkeep recommends keeping that copy over the newest one, and warns before you remove it.

## 0.25.28 — 2026-11-24

- A new Duplicates section lists apps installed in more than one place, command-line tools installed more than once (for example the same npm package under Homebrew's npm and under nvm), tools managed by two installers, and runtimes with several versions installed. Keep Only This removes the other copies with the normal uninstall steps, so apps go to the Trash and every removal is recorded in History. Runtime versions are removed one at a time, and Not a Duplicate hides a group.
- Homebrew and developer packages show "What's New" from their GitHub releases for the version being installed, found through each package's registry.
- Homebrew formulae can be pinned. A pinned formula stays at its installed version, counts as up to date, and is skipped by automatic updates until you unpin it.
- When the mas command-line tool is installed, App Store updates install with sudo mas update in Terminal, which asks for your password, instead of opening the App Store.
- "Upkeep found updates" notifications have Review and Update Recommended buttons. Update Recommended opens the review instead when an update would quit a running app or ask for a password.

## 0.25.27 — 2026-11-24

- History now records uninstalls of apps, Homebrew packages, developer packages, and AI models. Items Upkeep moved to the Trash have a Put Back button that returns them, and any app data removed with them, to where they were. Homebrew and other package-manager uninstalls show the command that was run.
- Automatic updates wait while the Mac is on battery power, in Low Power Mode, offline, or on a metered or Low Data Mode network, and try again every 30 minutes.

## 0.25.26 — 2026-11-24

- GitHub checks no longer fail when GitHub's hourly limit runs out. When the GitHub CLI is signed in, Upkeep uses that sign-in for GitHub's API only, raising the limit from 60 to 5,000 requests an hour; turn it off in Settings › Sources. When the limit is reached, Upkeep pauses GitHub requests until it resets instead of failing each one, and nvm and other latest-release checks no longer count against it.
- Uninstalling an app can also move its settings and caches in your Library folder to the Trash. Upkeep finds them by the app's bundle identifier, leaves Apple apps and apps with more than one copy alone, and lists which folders it found before you choose.
- Automatic updates, in Settings › General, can install Homebrew formulae or all recommended updates after each scheduled check. It is off by default, and running apps, Homebrew casks, and major versions always wait for you.
- `upkeep://` links open a section, search, update review, or start a check, for example from Shortcuts' Open URL action. Links never install anything.
- Steam games and .NET tools show a description.

## 0.25.25 — 2026-11-24

- The details panel has a clearer header. The icon is larger, with the name and description beside it; the version, running state, update source and package kind sit together in one row of chips; and the close button is easier to see and lines up with the icon. Apps, Homebrew, developer packages and AI models now share the same header layout, and Homebrew casks show the icon of the app they install.

## 0.25.24 — 2026-11-24

- Apps, Homebrew packages, developer packages and local AI models show a short description of what they are, in the list under the name and in the details panel. Descriptions come from each package's registry, the App Store, Homebrew, Hugging Face, or Upkeep's own descriptions for runtimes, Apple apps and common model families, and are kept for 30 days. Where an item has no description, the list shows what it did before.

## 0.25.23 — 2026-11-24

- After an uninstall, nothing is selected instead of the list jumping to another app, package or model. Selecting an item or changing section works as before.

## 0.25.22 — 2026-11-23

- Almost everything Upkeep lists can now be uninstalled. Apps: every app except those macOS protects, such as Safari; Upkeep can move itself to the Trash and quit. Homebrew: every formula and cask.
- Local AI models can be uninstalled. Ollama models are removed with `ollama rm`; LM Studio model files and Hugging Face cache folders are moved to the Trash.
- Developer packages gain uninstall for npm, pnpm and Yarn themselves, mise, asdf, GHCup, swiftly, pixi, conda, SDKMAN, Docker images (refused while a container uses the image), Go tools, MacPorts (asks for an administrator password), Xcode simulator runtimes, and tools installed with Homebrew or the official Node.js and Go installers. Bun, Deno, Claude Code, Poetry, Flutter, nvm and the Google Cloud CLI installed in their own folder are moved to the Trash; remove any lines they added to your shell profile yourself. Tools whose installation Upkeep can't identify still have no Uninstall.

## 0.25.21 — 2026-11-23

- Homebrew formulae and casks can now be uninstalled from the package's details panel, its options menu, or by right-clicking it in the list. Upkeep runs `brew uninstall`, quits a cask's app first if it is running, and warns when other installed formulae depend on the package. Casks may ask for an administrator password in Terminal.

## 0.25.20 — 2026-11-23

- Every app can now be uninstalled from its details panel, its options menu, or by right-clicking it in the list. Apps installed with Homebrew are removed with `brew uninstall --cask`; other apps are moved to the Trash, so they can be restored. A running app is quit first, and settings in your Library folder are kept. App Store and other administrator-owned apps are moved through Finder, which asks for your password. Upkeep itself and apps that come with macOS can't be uninstalled.

## 0.25.19 — 2026-11-23

- Versions line up in app and source lists. A row without an update now shows its version in the same column as the current version of rows with one, instead of at the far right.

## 0.25.18 — 2026-11-23

- Settings has a smaller page header and a slightly larger window, so pages have more room. Developer settings split package managers into those found on this Mac and those not found, and say what each one is.
- The diagnostics log is easier to read. Entries are grouped by day; routine entries show a one-line summary and open on click; warnings and errors are highlighted with their details shown. Details use the full width, so long values are no longer cut off. Summary figures turn orange or red when the last scan had warnings or errors, and the level filter is a single row of buttons.
- The About page shows the app icon, version, and Upkeep's own update status with a clear state, plus links to release notes, source code, issue reporting, the privacy policy, third-party notices, and the developer's site.

## 0.25.17 — 2026-11-23

- The details panel has a clearer layout. Update is one large button, other actions sit in a quieter row of icons, the new version stands out in the header, the source is no longer repeated, and expandable sections are consistent full-width rows. The Homebrew, developer package and AI model panels share it.
- New developer sources: pyenv Python versions and rbenv Ruby versions (grouped by release line and offered the newest patch the tool can install), the Google Cloud CLI (checked against Google's release channel and updated with `gcloud components update`), Azure CLI extensions (preview releases are not offered to stable installs), and Xcode simulator runtimes (a beta or release-candidate runtime for the selected Xcode's version is offered the release build).
- npm is now offered the newest release that supports the Node.js it runs on. npm 12 needs Node 22.22.2, 24.15 or 26 and later, so an older Node is offered the newest npm 11 instead.
- MacPorts warns when its ports list hasn't been refreshed for two weeks; only `sudo port selfupdate` can refresh it, so newer versions may be missing until then.
- A stopped Docker Desktop no longer shows "Docker Images image inventory failed". Docker 28 and later describe a stopped daemon differently, and Upkeep now recognises that wording.
- RubyGems skips rbenv's shim when rbenv is set to the system Ruby, so gem updates never try to write to macOS's Ruby folder.

## 0.25.16 — 2026-11-23

- App Store apps no longer show updates the Mac App Store doesn't offer. Upkeep now asks for the Mac listing first; the general listing could return the iPhone version of a universal app, such as TestFlight 4.4.1 when the Mac version was 4.4.0. iPhone and iPad apps running on the Mac still use the general listing.
- Node.js no longer offers alpha or release-candidate builds to stable installs. nodejs.org lists Node 27's alphas first, so the default nvm Node was offered `27.0.0-alpha`. This also applies to Volta and fnm.
- RubyGems now checks the Ruby you installed (rbenv or Homebrew) before macOS's built-in Ruby, which is used only when there is no other. Gem updates for Homebrew and rbenv Rubies now install into that Ruby's own gem folder, so their commands stay current; system Ruby updates still go to your user gem folder.

## 0.25.15 — 2026-11-23

- Homebrew updates are no longer stale. `brew info` never refreshes Homebrew's cached catalog, so Upkeep now runs `brew update --auto-update` (the refresh Homebrew runs before installs) before reading your packages, at most once an hour or every `HOMEBREW_AUTO_UPDATE_SECS`. Setting `HOMEBREW_NO_AUTO_UPDATE`, in the environment or a `brew.env` file, turns it off; Homebrew's own command ignores that setting, so Upkeep checks it.
- macOS updates now include every product Software Update offers, such as Command Line Tools for Xcode and Safari. Upkeep used to ask only for macOS itself.
- nvm itself is now checked against its latest GitHub release and updated with nvm's documented steps when its checkout is clean and on a release tag.

## 0.25.14 — 2026-11-23

- Microsoft Office apps and Teams are now checked for updates. Upkeep reads the app ID and channel Microsoft AutoUpdate records for each app (Teams can follow a different channel from Office), compares the installed build with Microsoft's published manifest for that channel, and opens AutoUpdate to install. It never runs `msupdate`, which can start downloads.
- Claude Code installed with its native installer is now listed under developer packages and checked on the release channel set in its settings (`latest` unless changed). Updates run `claude install <version>`.
- App names no longer keep invisible formatting characters; WhatsApp's started with a hidden left-to-right mark.
- Apple utilities in `/Applications/Utilities`, such as Feedback Assistant, are shown as updated with macOS, and the helper app Claude Code creates is shown as managed by Claude Code instead of having no update source.

## 0.25.13 — 2026-11-23

- Added 11 developer package sources: pixi global packages, Krew kubectl plugins, juliaup Julia channels, opam packages, Dart global packages, Poetry (from the official installer), the Flutter SDK, GHCup Haskell tools, swiftly Swift toolchains, Conda base environments, and SDKMAN! candidates. Each lists what is installed, compares it with its own release source, and updates through the manager's own command.
- SDKMAN! candidates keep their vendor, so a Temurin JDK is never offered a different distribution, and their vendor-suffixed versions are not read as prereleases.

## 0.25.12 — 2026-11-23

- Homebrew casks that update themselves (`auto_updates`) are now compared with the installed app's real version. Homebrew reports them as current unless run with `--greedy`, and its recorded version goes stale once the app updates, so Upkeep could miss an app that was behind its cask. These casks now also show the installed app's version instead of Homebrew's stale one.
- Casks are matched to apps by the app bundles they install, so casks named differently from their app, such as Docker Desktop and `Docker.app`, are linked during scans.

## 0.25.11 — 2026-11-23

- iPhone and iPad apps installed from the App Store on Apple silicon now appear with your other apps and are checked for App Store updates. Upkeep used to skip them because their bundles have no `Contents` folder. App details show them as **iPhone and iPad app**, they are never matched to Homebrew casks, and those installed another way have no update source.

## 0.25.10 — 2026-11-23

- Extensions for VSCodium (and VSCodium Insiders) and Windsurf, including its renamed Devin Desktop app, are now listed with VS Code and Cursor extensions.
- Each editor's extensions are now checked against the gallery it installs from, read from its `product.json`. Cursor extensions were checked against the Visual Studio Marketplace, which can list versions Cursor's own marketplace does not offer.

## 0.25.9 — 2026-11-23

- Added **Docker Images** as a developer package source. Images pulled from a public registry are compared by content digest using HEAD requests, which do not count toward Docker Hub's pull limit, and updated with `docker pull`. Local builds are never listed, even when they share a public image's name, and unqualified names are only sent to Docker Hub when they are on Docker's official image list. A stopped Docker daemon is skipped without a warning.
- Models in the Hugging Face cache (such as MLX models) now appear under AI models. Upkeep compares each cached revision with the repository's `main` branch and updates the cached files with `hf download`.
- Upkeep's publisher requests can now use HEAD, for checks that only need response headers.

## 0.25.8 — 2026-11-23

- Microsoft Edge, standalone JetBrains IDEs (IntelliJ IDEA, PyCharm, WebStorm, GoLand, CLion, Rider, DataGrip, RubyMine, PhpStorm, and RustRover), Zoom, Slack, and 1Password installed outside the App Store are now checked against their publisher's release service. Updates open in the app's built-in updater. JetBrains and Zoom compare build numbers, so patch releases are found too.
- Electron apps that update from their developer's own server (electron-updater's generic provider) are now checked. Upkeep reads the app's release manifest (such as `latest-mac.yml`), hides prereleases from stable installs unless **Include prereleases** is on, waits for staged rollouts to finish, and hands the update to the app's built-in updater.
- ChatGPT is now checked through the Sparkle feed packaged in the app. It sets its feed at runtime, so Upkeep previously found no update source for it.
- UTM, PureMac, BlitzTree, and Spotifast installed from GitHub are now checked against their GitHub releases.
- Chrome and Brave no longer show **No update source** in app details while they are up to date.
- The README lists every update source, including publisher version services and Electron update servers, and the privacy policy names the release services Upkeep contacts.

## 0.25.7 — 2026-11-23

- Release notes in **What’s New** keep their formatting instead of showing raw markup. Markdown headings show as bold text and lists as bullets, table rows become bullets with labelled values, quote blocks get a bar, GitHub alerts such as `[!WARNING]` show as a bold title, and code blocks show without their ``` markers. Images, including badges inside links, are left out, and only web links are clickable.
- HTML in release notes is converted too: Sparkle feeds and GitHub releases keep their headings, paragraphs, line breaks, lists, collapsible `<details>` sections, bold and italic text, and links. Notes from the GitHub Atom fallback keep their headings and lists, and Windows line endings no longer add a blank line after every line.
- Added **Check for Upkeep updates** in Settings › General to turn off Upkeep's automatic update check; **Check for Upkeep Updates…** still works.
- macOS now explains why Upkeep asks to control Terminal (Homebrew commands that need your password), and Developer ID builds are signed with the entitlement the hardened runtime needs for it.
- Settings › Changelog now lists releases from 0.24.0 and links to the full changelog on GitHub for earlier ones.
- Fixed the app details for TestFlight, Setapp, and other externally managed apps repeating the same explanation twice under **Managed by**.
- Fixed building Upkeep with Command Line Tools on macOS 27 SDKs, and removed an old Swift Testing workaround from `Package.swift`.
- Removed unused code, including the old "update all Homebrew packages" path, whose button was removed in 0.24.0, and a one-time menu bar reset from 0.9.5. The app no longer bundles the unused `AppIcon.icon` source or the Swift Testing and SwiftSyntax licence texts.
- Tests and the UI preview build no longer leave settings files in `~/Library/Preferences` (tens of thousands had built up from test runs), and `./script/build_and_run.sh` no longer replaces a release archive in `outputs/`.
- Updated the README, privacy policy, SECURITY.md, CONTRIBUTING.md, and release guide. They list all 23 developer package managers, name the CVE Checker's **Review Updates…** button correctly, and cover Google's Chrome version service, the publisher feed cache, the Terminal permission, the caches left after removing Upkeep, and locally signed releases.

## 0.25.6 — 2026-11-22

- Documented Upkeep's own update checks and its on-disk caches in the privacy policy (PRIVACY.md).
- Turned on private vulnerability reporting, so the security report link in SECURITY.md and the issue templates now works.
- Removed unused code, including an unused command that would have upgraded every Homebrew package at once.
- Tests and the UI preview build no longer leave temporary folders behind.
- Removed old review reports, unused benchmarks and scripts, and duplicate icon artwork, and refreshed the README screenshot.

## 0.25.5 — 2026-11-22

- Added Upkeep self-updates: **Upkeep › Check for Upkeep Updates…**, an automatic check at launch and after scans (at most every 6 hours), a banner and notification when a newer version is available, and update status in Settings › About. **Update Now** downloads the release, verifies its SHA-256 checksum and Ed25519 release signature, checks the app's identity, version, architecture, and code signature, then quits, replaces Upkeep in place (keeping a backup), and reopens it. Releases without a signature open the release page instead.
- Matched the app's colours to its icon: the accent, Updates header, and backgrounds now use the icon's deep and light blues and warm off-white instead of green.
- Halved the app size (20 MB to 10 MB installed, 8.6 MB to 6.8 MB download) by stripping debug symbols from release builds and optimizing for size; symbols are kept separately for crash reports.
- Reduced memory use: the CVE check reads only installed formulae from Homebrew's 79 MB advisory feed via a memory-mapped download, and Upkeep returns freed memory after checks. Peak memory fell from about 550 MB to 355 MB and settled memory from about 264 MB to 192–205 MB.
- Added `./scripts/package-app.sh local-release` for optimized, locally signed builds.

## 0.25.4 — 2026-11-22

- Reduced memory use after an update check from about 340 MB to 214 MB and made repeat checks steadier (about 0.65 s): the Homebrew cask catalog is cached as a 0.5 MB summary instead of the 19 MB API response and kept decoded between checks, and automatic checks reuse the macOS update listing for up to an hour. The macOS page still checks Apple directly.

## 0.25.3 — 2026-11-22

- Made update checks faster, including the first check after opening Upkeep (about 2.6 s to 1.0–1.3 s on a typical Mac): RubyGems, npm, and Python reuse their outdated-package results for up to 30 minutes while the installed packages are unchanged, and these results and the macOS full-installer list are kept in Upkeep's Caches folder across launches. Installing, updating, or removing a package forces a fresh check.

## 0.25.2 — 2026-11-22

- Made full update checks about 25% faster (2.4 s to 1.8 s on a typical Mac, 3.7 s to 2.6 s for the first check after launch): macOS and developer-tool checks run their independent commands together, VS Code extensions are checked in one request, and the full macOS installer list is reused for up to 6 hours during automatic checks.
- Added a read-only live scan benchmark (`docs/performance/2026-11-22-live-scan.md`).

## 0.25.1 — 2026-11-22

- Restored package-manager, model-runtime, and update-source logos from official sources for every supported tool that publishes one (Homebrew, npm, Node.js, Bun, Deno, Yarn, pnpm, Volta, Python, pipx, uv, RubyGems, Rust, Cargo, Go, Composer, .NET, MacPorts, Nix, mise, GitHub, VS Code, Ollama, LM Studio, and Sparkle), with dark-mode variants and per-logo sources and terms in THIRD_PARTY_NOTICES.md.
- The App Store, TestFlight, Steam, Setapp, and Microsoft AutoUpdate source pages show the icon of the installed app, read at runtime rather than bundled.
- Made the public repository's licence boundary explicit: third-party logos are listed with their owners, sources, and terms, and are not covered by the MIT licence.

## 0.25.0 — 2026-11-22

### Updates and correctness
- Fixed hidden updates for post-release versions such as `9.9p1`, `1.1.1w`, Homebrew letter suffixes, `-stable`/`-final` tags, and cask versions with a commit hash.
- Skipping or ignoring an app now also hides its Homebrew cask update, and skips match the same release across sources.
- Sparkle items on named channels (such as canary or insider) are treated as prereleases, and Sparkle releases are compared by build like Sparkle itself, removing phantom updates and false install failures for build-only feeds.
- Apps quit for an update are reopened when the update fails but the original app is intact; a manual refresh can no longer overwrite a just-installed version; the newest backup is kept when protected backups use the size budget.
- App Store lookups use the local storefront and are batched; app details say “Not checked yet” or “No update source” instead of “Up to date” when nothing was checked.

### Window, menu bar and batch updates
- Made Upkeep a single main window that the menu bar, Dock icon, and update notifications reopen after it is closed; the menu bar item and Dock badge now stay current while the window is closed.
- Added pending updates and “Update All Recommended…” to the menu bar menu, an “Open at login” setting, ⌘F for search, and “Stop After Current Update” for batch updates.
- Batch review now shows every group the Updates header counts, with per-group selection, one “selected of total” count per group, and the list of apps it will quit; sidebar badges now count pending updates only.
- Fixed empty states during scans, Escape being taken by the inspector, unconfirmed “Restore All Updates”, and a previous session’s check date being shown as current results.

### Design
- Redesigned workspaces, Settings, and dialogs, with a more compact Updates header that has its own light-mode palette.
- Aligned update lists into columns: installed version, arrow, new version, and action line up on every row.
- Stopped update lists from shifting when the details panel opens: rows stay on one line with narrower aligned columns, long names truncate instead of wrapping only some rows, and security badges shrink to their shield icon before an app name is hidden.
- Left-aligned Settings explanations under their sections, showed each appearance option’s explanation on its own row, and matched sidebar and batch-review headings and links to the app’s style.
- Prevented a SwiftUI navigation crash by avoiding animation of outgoing native list and toolbar hierarchies.
- Kept item names visible in narrow inspectors by moving version/action controls below the name when space is limited.

### Performance
- Improved responsiveness during scans and in large lists, ran CVE checks concurrently with reuse of fresh results, gave network requests their own process pool, cached Sparkle appcasts briefly, and moved diagnostics and check-history writes off the hot path.

### Project
- Prepared the project for open-source contribution with an MIT licence, privacy and security guidance, contribution instructions, and issue templates.
- Added dependency notices to app packages and replaced bundled third-party logos with native system symbols.
- Removed the GitHub Actions workflows; tests and signed releases now run locally (see `docs/releasing.md`).
- Switched tests to toolchain-bundled Swift Testing, removing the duplicate Swift Testing/SwiftSyntax package builds and custom runtime linker paths.
- Kept default-backend builds compatible with Command Line Tools and the macOS 27 SDK, and fixed newer Swift compiler isolation warnings.
- Made packaged resource loading independent of temporary SwiftPM build directories, and kept the previous packaged archive intact when a new packaging or notarization attempt fails.
- Fixed main-actor isolation of app icon images and optional signature-status matching.

## 0.24.0 — 2026-09-02

- Added Intel-only app warnings on Apple Silicon Macs and a migration guide that preserves the existing update manager, Homebrew cask, or developer release source without assuming a native edition is available.
- Added local verification of Apple Silicon and Universal replacements, including same-version installations; missing, unreadable, or differently identified apps remain unverified.
- Distinguished unchecked, disabled, failed, partial, and completed update scans, and now show “Update check incomplete” when an app's publisher checks fail.
- Preserved Sparkle build-only releases through detection, download validation, source selection, and version exclusions.
- Prevented overlapping update, adoption, cleanup, and restore operations on the same application or package environment.
- Made restores stage and validate the backup before replacing the installed app, wait for running apps to quit, and preserve a recovery copy if replacement fails.
- Kept successful installations and their backups recoverable when history persistence fails, refreshed model history immediately, and routed Upkeep's own updates through an external replacement workflow.
- Deduplicated Homebrew casks across combined update lists and batch review without hiding same-named formulae.
- Hardened publisher requests with HTTPS-only destinations, validated and pinned public addresses, checked redirects, bounded responses, and clearer blocked-address diagnostics.
- Added archive traversal and expansion checks and revalidated staged app identity, version, and signing before replacement.
- Hardened privileged Homebrew terminal handoffs and stopped waiting when an authorization command exits or times out.
- Fixed developer-package and pnpm cleanup commands failing because temporary or working directories were unavailable or read-only.
- Improved library counts, exclusion and source lookups, diagnostics loading and redaction, developer release sorting, and global search, with repeatable offline benchmarks and regression coverage.
- Separated row hover from selection, refined transitions with Reduce Motion support, and fixed native progress-size faults and state-publication faults during search selection.
- Kept test and standalone review diagnostics in memory so they do not alter the packaged app's persistent log.
- Added check-first, confirmed native cleanup actions for Homebrew, npm, pnpm, and uv, with honest estimate availability, reclaimed disk-space reporting, and diagnostics.
- Automatically reopens applications that Upkeep temporarily quits after successful single or batch updates.
- Added trusted GitHub release discovery for Stats and UniGetUI, plus validated per-app repository mappings for advanced users.
- Discovered runtime-configured Sparkle feeds and distinguished built-in updater apps from unsupported update sources.
- Added publisher-managed update routing for Steam, Adobe Creative Cloud, JetBrains Toolbox, Epic Games, Spotify, Discord, standalone Tailscale, and macOS-managed apps.
- Added Steam download-progress reporting and post-handoff verification so external updates remain pending until the installed bundle reports the expected version.
- Added release provenance, Sparkle signature declarations, and Homebrew artifact matching to improve update-source transparency and cask identification.
- Added signed, notarized release packaging, CI and release workflows, and validation scripts for reproducible distribution builds.
- Added first-run profiles that default to focused application management and make Homebrew, global developer tooling, and local models explicit opt-ins.
- Redesigned onboarding with clearer source profiles, a recommended starting point, and card-based Basic or Advanced view selection.
- Added persistent Basic and Advanced views across onboarding, Settings, the sidebar, inspectors, Homebrew, macOS updates, and batch review; technical details, prereleases, dependencies, diagnostics, and developer tooling remain available in Advanced.
- Made Basic scans skip hidden advanced work such as developer managers, local AI models, prereleases, Homebrew adoption cataloguing, and full macOS installer discovery while preserving enabled app, Homebrew, and stable system updates.
- Reorganized Settings around appearance, checking behavior, and secondary surfaces; shortened redundant copy and tailored Sources to the selected view.
- Consolidated toolbar controls beside search with consistent tooltips, removed the Homebrew-specific Update All action, and kept bulk updates in the review workflow.
- Redesigned Review Updates with collapsible risk groups, aligned checkboxes, running-app indicators beside app names, and a focused summary of selected actions.
- Simplified the sidebar to task-level destinations and moved update-source and Homebrew-adoption browsing into the Applications filter.
- Focused the shared update count on applications, requested Homebrew packages, and macOS while keeping developer packages and dependencies in dedicated workspaces.
- Grouped batch actions by risk and now preselect only stable updates Upkeep can complete directly; major versions, prereleases, dependencies, developer tools, and external actions require an explicit choice.
- Rejected unrelated GitHub release tags from multi-product repositories and added regression coverage for repository tags such as TablePro's plug-in releases.
- Reduced inspector width and moved bundle, permission, signing, and Gatekeeper information into lazy-loaded Technical Details.
- Extracted update planning, workspace models, and sidebar composition from the central store and root view.
- Added fast, detection-based update scans for every NVM installation, VS Code and Cursor extensions, uv and pipx tools, uv-managed Python runtimes, Rustup toolchains, GitHub CLI extensions, Go tools and runtimes, Composer packages, .NET global tools, MacPorts, Nix profiles, mise, asdf, Volta, and fnm.
- Added global-package discovery for Bun and Yarn, plus npm, pnpm, and Yarn discovery across NVM, fnm, Volta, asdf, and mise installations.
- Grouped Node.js, Bun, Deno, Yarn, npm, and pnpm in one JavaScript workspace with runtime and global-tool update checks.
- Kept duplicate packages from separate runtime installations distinct, retained healthy results when one installation fails, and prevented non-default Node updates from changing the NVM default alias.
- Parallelized scan sources, cached Homebrew catalog data, batched registry lookups by package identity, and coalesced identical requests, reducing repeated full scans from about 18 seconds to roughly 2–3 seconds in local benchmarks.
- Added official project artwork for every new developer manager and manual-update handling for sources that require an external privileged installer.
- Replaced the overflowing Developer manager selector with a compact, single-level toolbar filter that lists every detected ecosystem without nested menus.
- Adopted the macOS Liquid Glass structure with system toolbar search, native inspectors, dynamic navigation titles, and contextual toolbar controls.
- Removed custom page chrome and in-content command strips so macOS can manage glass grouping, scroll-edge treatment, and window hierarchy.
- Improved narrow-window behavior, restored the user’s preferred Dynamic Type size, and added update, filter, inspector, and batch-review menu commands.
- Added a layered Icon Composer asset with default, dark, and tinted treatments while retaining the legacy ICNS fallback for macOS 14.
- Added a reliable native-style Dock update counter and synchronized the Dock icon with macOS icon appearance changes for the SwiftPM app bundle.
- Removed the Settings and update-count shortcuts from the main toolbar while retaining their standard menu and sidebar access.
- Refined Settings with grouped native navigation, clearer form sections, and a flatter diagnostics workspace that follows modern macOS conventions.
- Replaced the macOS 27-unstable Settings split view with standard Settings tabs to prevent AppKit constraint crashes when switching sections.
- Unified app, update, Homebrew, developer-package, and model details in one resizable inspector so a user-adjusted width carries across every section, and changed sidebar symbols to the native monochrome treatment.
- Rebuilt application, update, Homebrew, developer-package, and model rows with larger identity artwork, stronger typography, accent-coloured available versions, native selection, and trailing capsule actions that remain aligned in both Comfortable and Compact density modes.
- Moved secondary row controls into complete right-click menus and consolidated Skip and Ignore actions into the inspector’s trailing Options menu.
- Added targeted per-app and per-package refresh operations with live progress and a persisted Last checked time, without triggering an unrelated full scan.
- Expanded application and package inspectors with richer metadata, declared macOS permissions, signing and sandbox status, notarization and Gatekeeper details, and package provenance guidance.
- Moved detailed source-failure reporting into Diagnostics, with normalized and redacted entries; scan status and app details explain when checks are incomplete.
- Stabilized toolbar and inspector transitions across scans, selections, and settings changes to prevent macOS 27 AppKit constraint failures.

## 0.23.1 — 2026-07-22

- Prevented stale update candidates from surviving a failed source check after an app was updated elsewhere.
- Prevented Homebrew candidates from replacing TestFlight, Setapp, or Microsoft AutoUpdate-managed apps.
- Corrected prerelease detection for stable platform-qualified versions and restored them to version menus.
- Preserved scheduled-check timing across relaunches and restored Sparkle release notes delivered as CDATA.
- Added bounded rollback-backup retention, failed-update cleanup, corrupt-history protection, and accurate expired-backup states.
- Corrected the managed-updater launch error message and expanded regression coverage for every fix.

## 0.23.0 — 2026-07-22

- Added persistent diagnostics for scan timing, source requests, version decisions, Homebrew commands, and update results.
- Added an at-a-glance diagnostics dashboard, structured entry cards, searchable severity and category filters, plus export and clear controls in Settings.
- Made scan durations and status values easier to read, with warning and error totals scoped to the latest completed scan.
- Redacted credentials, authenticated URLs, URL queries, and the user's home-directory path before diagnostics are written to disk or exported.
- Bounded the local diagnostics history and added privacy and persistence test coverage.

## 0.22.0 — 2026-07-22

- Added compact icon menus for sorting, filtering, and list density, grouped with consistent spacing at the far-left edge of each list toolbar.
- Kept batch update actions on the far right and moved search into the sidebar.
- Replaced list-scoped search with global results across apps, packages, models, macOS, warnings, and update history.
- Added Default, A–Z, Z–A, install-date, recently-updated, source, and version sorting where applicable.
- Added app filters for available updates, source warnings, and unmapped applications, with warning-severity sorting and inline issue indicators.
- Added an Unmapped Homebrew filter for casks without a matching application bundle.
- Added persisted Comfortable and Compact list densities, available from list controls and Settings.
- Added a complete warnings-only view so every source failure remains inspectable beyond the summary banner.

## 0.21.0 — 2026-07-22

- Distinguished TestFlight builds from Mac App Store releases and routed them back to TestFlight for updates.
- Detected Setapp editions and Microsoft AutoUpdate registrations without misclassifying other Microsoft applications.
- Prevented externally managed editions from receiving incompatible App Store, Sparkle, GitHub, or Homebrew-adoption actions.
- Recognized Sparkle package installers and opened the app's built-in updater while retaining the developer download as a secondary action.
- Added update-management badges, explanations, and manager shortcuts to app details.
- Added dedicated TestFlight, Setapp, and Microsoft AutoUpdate categories with live counts to the sidebar.
- Added source-aware empty states with refresh and clear-search actions to application categories.
- Unified sidebar, page-header, empty-state, and update-action iconography with destination-specific SF Symbols.

## 0.20.0 — 2026-07-22

- Added a unified review sheet for selecting application, Homebrew, developer-package, and local-model updates.
- Runs selected updates sequentially, continues after individual failures, and presents a complete results summary.
- Clearly identifies actions that must be completed in the App Store, Sparkle, or GitHub and keeps macOS installation separate.
- Deduplicates Homebrew-backed application updates so the same cask cannot be selected twice.

## 0.19.0 — 2026-07-22

- Added one-to-six-day, one-week, and one-, three-, and six-month time frames for both Skip and Ignore actions.
- Timed skips remain version-specific, while timed ignores suppress every version until they expire.
- Automatically restores expired updates and shows temporary exclusion deadlines in Settings.
- Made application exclusions survive app moves and migrated existing path-based exclusions.

## 0.18.0 — 2026-07-22

- Added precise daily update checks with a user-selected time and a visible next-check date.
- Replaced periodic polling with an efficient single-run scheduler that immediately follows preference changes.
- Added a persistent option to hide the available-update count from the Dock icon.

## 0.17.0 — 2026-07-22

- Retained every App Store, Homebrew, Sparkle, and GitHub source that reports an available update instead of stopping at the first match.
- Added a deterministic preferred-source policy while keeping alternate source versions and actions available from app details.
- Checked GitHub releases alongside Sparkle feeds and displayed all detected sources throughout app lists and details.
- Preserved last-known candidates for individual sources when a later scan partially fails.
- Added coverage for multi-source merging, preferred-source ordering, Homebrew adoption priority, and duplicate-source version selection.

## 0.16.0 — 2026-07-21

- Added an opt-in prerelease setting for apps, packages, and macOS updates, with a confirmation warning before enabling potentially unstable releases.
- Added Alpha, Beta, RC, Preview, Nightly, Dev, and Prerelease badges throughout update and inventory lists, including recognition of an already-installed prerelease when the setting is off.
- Filtered prerelease and platform-specific package builds from version menus unless prereleases are enabled, while preserving the installed version for recovery or replacement.
- Improved GitHub and Sparkle channel detection, semantic and calendar version ordering, and deterministic package-version sorting.
- Fixed npm and pnpm discovery and commands when Upkeep launches outside a terminal, including NVM and pnpm environment paths.

## 0.15.0 — 2026-07-21

- Kept the Updates workspace selected when opening Homebrew, developer-package, or AI-model update details.
- Added update-specific package and model selection so the chosen row remains highlighted.
- Reused the complete package and model detail views as side inspectors beside the Updates list.

## 0.14.9 — 2026-07-21

- Removed the raw source URL bar from app details.
- Rebuilt app actions as a responsive grid of large capsule buttons.
- Promoted update and restore to a clear blue primary action while keeping Open App, Finder, source, skip, and ignore directly visible.

## 0.14.8 — 2026-07-21

- Tightened list version transitions into compact current → new groups while retaining aligned action columns.
- Refreshed the open-app inspector header with larger artwork, the version transition beneath the title, and the source directly below it.
- Removed the duplicated version transition from the status card.
- Added a full-width clickable source URL with a copy action.

## 0.14.7 — 2026-07-21

- Aligned current versions, arrows, new versions, and update actions into fixed columns across inventory and update lists.
- Reserved the action column for current package and model rows so version positions remain stable throughout each list.
- Corrected app source links to open the detected source, including Homebrew cask pages instead of unrelated fallback feeds.
- Renamed generic source actions to explicit Open Homebrew, Open GitHub, Open Sparkle Feed, and Open App Store labels.

## 0.14.6 — 2026-07-21

- Displayed update versions as a single current → new transition across app, Homebrew, developer package, and AI model inventories.
- Increased shared row title, subtitle, status, and version typography with more vertical breathing room.
- Applied a larger minimum Dynamic Type size throughout the interface while continuing to respect larger accessibility settings.

## 0.14.5 — 2026-07-21

- Removed the redundant Current label from installed app, Homebrew, developer package, and AI model rows.
- Sorted apps with detected updates to the top of All Apps, source, and Adoptable lists by default.
- Sorted outdated Homebrew, developer, and AI model packages above current items while preserving alphabetical order within each group.

## 0.14.4 — 2026-07-21

- Removed separators between list items across app, package, model, macOS, and history workspaces.
- Replaced the app inspector’s Controls menu with visible Open, Finder, source, skip, and ignore buttons.
- Shortened update status columns to display only the new version number.
- Left-aligned the selected app’s installed-to-new version transition instead of reserving list-column spacing.

## 0.14.3 — 2026-07-21

- Moved the Running state beside the app name in list rows and the inspector title.
- Added native app-row selection so the app shown in the inspector remains visibly highlighted, and closes stale details when switching workspaces.
- Unified installed app, Homebrew, developer package, AI model, macOS, and history rows with shared identity, status, and version columns.
- Synchronized package and model detail panes with their selected list row.

## 0.14.2 — 2026-07-21

- Standardized installed app, adoptable app, Homebrew, developer package, AI model, macOS, and history rows around the same compact detail hierarchy.
- Replaced technical bundle IDs, paths, prose descriptions, and oversized status badges with a single useful source or type line.
- Removed duplicate row menus where the adjacent detail pane already exposes the complete control set; advanced actions remain available from details and context menus.

## 0.14.1 — 2026-07-21

- Simplified update rows for the narrower inspector layout by removing release-note previews and repeated source badges.
- Reduced package and model rows to essential identity, type or runtime, version, and action information.
- Removed the redundant app-row More menu because the side inspector now contains the complete control set.

## 0.14.0 — 2026-07-21

- Replaced modal app details with a resizable side inspector that remains alongside app and update lists.
- Removed the small GroupBox legends and reorganized details around status, controls, What's New, Homebrew, and information sections.
- Automatically closes the app inspector when navigating to package, model, macOS, or history workspaces.

## 0.13.0 — 2026-07-21

- Redesigned app details as a larger native dialog with a clearer identity header, update-status summary, and structured sections.
- Consolidated every per-app action into the dialog: update, update and adopt, adopt, skip, ignore, restore, open, reveal in Finder, and source links.
- Added complete release notes and expanded technical and update-source metadata to app details.

## 0.12.1 — 2026-07-21

- Added a dismiss control for scan warnings; dismissed warnings return after the next full or targeted scan.
- Added Homebrew adoption to app details, including a clear Update & Adopt action when a newer cask is available.

## 0.12.0 — 2026-07-21

- Added live Running indicators to installed apps, available updates, app details, and adoptable apps.
- Added a confirmation step before Homebrew changes a running GUI app, with graceful app termination before the update begins.
- Added batch-update preflight that identifies and quits all affected running apps together.
- Stops the update with actionable guidance when an app does not quit cleanly.

## 0.11.3 — 2026-07-21

- Distinguished genuine “up to date” results from App Store, Sparkle, GitHub, Homebrew, macOS, developer-package, and AI-model scan failures.
- Preserved last-known updates only for the app or source that failed, while keeping disabled-source behavior unchanged.
- Added compact in-app scan warnings with actionable network, HTTP, timeout, malformed-data, and command failure messages.
- Added Homebrew lock-contention retries, post-update reconciliation, and separate inventory and cask-catalog health tracking.
- Refined the app icon with rounded, appearance-aware artwork and added developer details to About.
- Restored test-suite compatibility with standalone Apple Command Line Tools and added reliability regression coverage.

## 0.11.2 — 2026-07-21

- Removed the requirement for Ollama or LM Studio to be running during model update checks.
- Reads Ollama's installed manifest store directly and compares its exact content digest with the registry.
- Detects LM Studio's configured model directory from its settings, with support for standard legacy locations.
- Retains runtime CLI commands only for installing updates, with CLI discovery as a compatibility fallback.

## 0.11.1 — 2026-07-21

- Rebuilt every item list around one shared native row layout.
- Anchored versions, status labels, action buttons, and More menus to consistent right-side columns.
- Standardized 36-point icons, title and subtitle hierarchy, spacing, and control sizing across apps, packages, models, macOS updates, history, adoptable apps, and exclusions.
- Prevented long descriptions from shifting actions or producing mismatched row designs.

## 0.11.0 — 2026-07-21

- Standardized app, package, model, update, and history rows around a compact native macOS list layout.
- Aligned installed and available versions into a consistent, monospaced trailing column for faster scanning.
- Reduced oversized icons and repeated prominent buttons while consolidating secondary actions into a single More menu.
- Improved current, skipped, and ignored status presentation across installed-item lists.

## 0.10.1 — 2026-07-21

- Removed duplicate toolbar titles, the selectable sidebar branding row, and the persistent bottom status strip.
- Rebuilt Settings with standard sidebar navigation and restored the menu-bar visibility control.
- Reduced repetitive app status text and corrected the About screen to show the installed version dynamically.
- Converted macOS updates and installers to standard inset list sections and removed more custom bar and card backgrounds.

## 0.10.0 — 2026-07-21

- Refreshed the interface for Apple’s latest macOS design language and automatic Liquid Glass adoption.
- Replaced custom content chrome and card stacks with standard split-view, toolbar, sidebar, search, and inset-list patterns.
- Simplified toolbar actions, strengthened typography and section hierarchy, and improved icon accessibility.
- Reduced decorative color and custom backgrounds so system materials adapt to appearance and accessibility settings.

## 0.9.7 — 2026-07-21

- Fixed a 100% CPU launch hang on macOS 27 caused by recursive SwiftUI `NSHostingView` environment propagation in `MenuBarExtra`.
- Replaced the unstable menu-bar scene with a direct AppKit status item implemented in Swift.
- Preserved the menu-bar visibility and count settings, update actions, tooltip, and Dock badge.

## 0.9.6 — 2026-07-21

- Fixed a launch crash on macOS 27 caused by recursive SwiftUI scene updates in the custom application command block.
- Removed redundant Settings and refresh command overrides; Settings remains available through the system-generated app menu and the menu-bar extra.
- Simplified the SwiftUI scene graph while retaining the menu-bar update counter and Dock badge.

## 0.9.5 — 2026-07-21

- Rebuilt the menu-bar item as a native SwiftUI `MenuBarExtra` with a reliable system-symbol label, live count, tooltip, and controls.
- Restored the menu-bar item once for existing installations that had previously hidden it while preserving the user-controlled setting afterward.
- Simplified Dock badging to the smallest required `NSDockTile.badgeLabel` bridge because SwiftUI does not provide a macOS Dock-badge API.

## 0.9.4 — 2026-07-21

- Replaced the SwiftUI menu-bar extra with a direct AppKit status item containing the Upkeep icon, live count, tooltip, and app controls.
- Replaced the system-dependent Dock badge with a high-contrast count drawn directly onto the Dock icon.
- Kept all visible count surfaces synchronized to the filtered update total.

## 0.9.3 — 2026-07-21

- Added a prominent live available-update counter to the main toolbar.
- Made the toolbar counter open the Updates workspace and expose a descriptive tooltip.
- Unified the toolbar, sidebar, menu-bar, notification, and Dock counts.

## 0.9.2 — 2026-07-21

- Fixed Dock badge rendering by explicitly installing and redrawing the application Dock tile.
- Enforced regular-app activation so the Dock icon and its standard Upkeep hover label remain available.
- Refreshes the Dock tile whenever the app becomes active or the filtered update count changes.

## 0.9.1 — 2026-07-21

- Restored a standard unified macOS toolbar for the main app window.
- Added a live Dock icon badge for the filtered available-update count.
- Made the Dock badge react immediately to scans and exclusion changes, and clear automatically at zero.

## 0.9.0 — 2026-07-21

- Added official Ollama and LM Studio logos with a generic fallback icon.
- Added version-specific skipping and persistent update ignoring for apps, Homebrew packages, developer packages, and local models.
- Added an Ignored Settings section where exclusions can be restored individually or together.
- Removed skipped and ignored items from the Updates workspace and update counters.

## 0.8.0 — 2026-07-21

- Added update discovery for locally installed Ollama and LM Studio models.
- Added model details and native update actions through `ollama pull` and `lms get`.
- Moved the in-app changelog into Settings and removed Settings and Changelog from the sidebar.
- Removed the repository shortcut from the app and project documentation.

## 0.7.0 — 2026-07-21

- Added a new original Upkeep app icon across the Dock, sidebar, app bundle, and menu bar.
- Added a menu-bar status item with a live update count, tooltip, quick scan, Settings, and app controls.
- Added persistent General, Sources, Developer, notification, beta, and refresh settings.
- Replaced manual version entry with registry-backed version menus that default to the latest release.
- Added all-manager and individual package-manager refresh controls in the Developer view.

## 0.6.0 — 2026-07-21

- Added bundled package-manager artwork for Homebrew, npm, pnpm, Python, RubyGems, and Cargo.
- Made installed apps and developer packages clickable with complete detail views.
- Added explicit version installation for npm, pnpm, pip, RubyGems, and Cargo packages.
- Added an in-app changelog and complete local release history.

## 0.5.0 — 2026-07-21

- Added installed-only npm, pnpm, Python/pip, RubyGems, and Cargo sections.
- Kept current developer packages visible and included outdated packages in the update count.
- Counted newer Homebrew casks for matching unmanaged apps.

## 0.4.0 — 2026-07-21

- Added macOS stable updates, beta enrollment, and compatible full-installer discovery.
- Added update history, pre-update app backups, and direct app rollback where supported.
- Added recovery guidance for package and macOS updates that cannot be reverted automatically.

## 0.3.0 — 2026-07-21

- Added Homebrew formula and cask inventory, filters, package details, and batch updates.
- Added Homebrew adoption for compatible apps and dependency visibility.

## 0.2.0 — 2026-07-21

- Added GitHub Releases and Electron metadata checking.
- Added source filters, update counters, and automatic checking on app launch.

## 0.1.0 — 2026-07-21

- Created the native SwiftUI macOS app scanner.
- Added Mac App Store and Sparkle update discovery.
