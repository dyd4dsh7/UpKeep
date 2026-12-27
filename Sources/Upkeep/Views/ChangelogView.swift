import SwiftUI

struct ChangelogView: View {
    @UpkeepState private var searchText = ""

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? UpkeepRelease.all : UpkeepRelease.all.compactMap { $0.matching(query) }
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsSearchField(prompt: "Search versions, dates or release notes", text: $searchText)
                Text(matches.count == 1 ? "1 release" : "\(matches.count) releases")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, UpkeepLayout.pageInset)
            .padding(.vertical, 12)
            Divider()

            if matches.isEmpty {
                WorkspaceEmptyState("No matching releases", systemImage: "list.bullet.rectangle",
                    description: Text("Try a version number, date or word from the release notes."))
            }
            ReleaseList(releases: matches, query: query)
        }
    }
}

private struct ReleaseList: View {
    let releases: [UpkeepRelease]
    let query: String
    @UpkeepState private var expandedVersions = Set(UpkeepRelease.all.prefix(1).map(\.id))

    var body: some View {
        if !releases.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(releases) { release in
                        releaseCard(release)
                    }
                    Link("Earlier releases are in the full changelog on GitHub",
                         destination: UpkeepRelease.fullChangelogURL)
                        .font(.callout)
                        .padding(.top, 4)
                }
                .padding(.horizontal, UpkeepLayout.pageInset)
                .padding(.vertical, 14)
            }
            .id(query)
        }
    }

    private func releaseCard(_ release: UpkeepRelease) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if query.isEmpty {
                DisclosureGroup(isExpanded: expansion(for: release.id)) {
                    changeList(release.changes)
                } label: {
                    releaseHeading(release)
                }
            } else {
                releaseHeading(release)
                changeList(release.changes)
            }
        }
        .padding(14)
        .upkeepSurface()
    }

    private func expansion(for version: String) -> Binding<Bool> {
        Binding(
            get: { expandedVersions.contains(version) },
            set: { expanded in
                if expanded { expandedVersions.insert(version) }
                else { expandedVersions.remove(version) }
            }
        )
    }

    private func releaseHeading(_ release: UpkeepRelease) -> some View {
        HStack(spacing: 9) {
            highlighted(release.version)
                .font(.headline.monospacedDigit())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Text(release.changes.count == 1 ? "1 change" : "\(release.changes.count) changes")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            highlighted(release.date)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 112, alignment: .trailing)
        }
    }

    private func highlighted(_ value: String) -> Text {
        guard !query.isEmpty else { return Text(verbatim: value) }
        var text = AttributedString(value)
        var start = text.startIndex
        while let range = text[start...].range(of: query, options: .caseInsensitive, locale: .current),
              range.upperBound > start {
            text[range].inlinePresentationIntent = .stronglyEmphasized
            text[range].backgroundColor = Color.accentColor.opacity(0.16)
            start = range.upperBound
        }
        return Text(text)
    }

    private func changeList(_ changes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            ForEach(changes.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 5))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    highlighted(changes[index])
                        .font(.callout)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.top, 10)
    }
}

private struct UpkeepRelease: Identifiable {
    var id: String { version }
    let version: String
    let date: String
    let changes: [String]

    func matching(_ query: String) -> UpkeepRelease? {
        if version.localizedCaseInsensitiveContains(query) || date.localizedCaseInsensitiveContains(query) {
            return self
        }
        let matches = changes.filter { $0.localizedCaseInsensitiveContains(query) }
        return matches.isEmpty ? nil : UpkeepRelease(version: version, date: date, changes: matches)
    }

    /// The app lists releases from 0.24.0; CHANGELOG.md keeps the full history.
    static let fullChangelogURL = URL(string: "https://github.com/\(SelfUpdate.repository)/blob/main/CHANGELOG.md")!

    static let all = [
        UpkeepRelease(version: "0.34.0", date: "27 December 2026", changes: [
            "Cleaner now deletes files permanently instead of moving them to Trash, so you get the space back right away. The confirmation says so before you delete, and History lists what went. You can’t put these files back. Uninstalling an app still moves it to Trash. Items cleaned by earlier versions can still be put back while they’re in Trash."
        ]),
        UpkeepRelease(version: "0.33.0", date: "27 December 2026", changes: [
            "Cleaner points out the large items it leaves alone. See Large Items lists video libraries, virtual machines, Docker’s disk image, simulator systems, the Android SDK and emulators, the pnpm store, Xcode archives and iPhone backups of 1 GB or more. Each one says how to free the space. Simulator systems also show which simulators use them and when they were last used.",
            "Claude scratch files now covers the saved output of commands from closed chats when it reaches 10 MB. A stuck command can leave gigabytes behind.",
            "Temporary folders is a new Cleaner category for folders that scripts and tools leave in /tmp. It lists folders of 10 MB or more once nothing has changed for 24 hours and nothing is using them. Folders with a Git repository are labelled so you can check for unpushed work.",
            "When files change after a scan, the cleanup summary now says Upkeep didn’t move them instead of saying it couldn’t confirm the move."
        ]),
        UpkeepRelease(version: "0.32.0", date: "27 December 2026", changes: [
            "Cleaner adds Claude scratch files, the temporary folders Claude Code leaves behind after each chat. It lists folders of 10 MB or more once the chat is closed and nothing has changed for 24 hours. Chat transcripts stay in place. Folders with a Git repository get their own row so you can check for unpushed work."
        ]),
        UpkeepRelease(version: "0.31.0", date: "27 December 2026", changes: [
            "Cleaner finds far more space. Simulators is a new category for system logs, caches, downloaded system assets and wallpaper snapshots in shut-down simulators. It also lists the Quick Boot state of closed Android emulators. Installed apps, accounts, photos and snapshots you named stay in place.",
            "Project caches is on by default when Upkeep finds your projects folder. It looks up to five folders down and now covers Swift, Android, Rust and Turborepo builds. Turn on Include installed packages to review node_modules in projects with a lockfile.",
            "Package caches adds Bun, Gradle, CocoaPods, Go, Cargo, Electron, Playwright and downloaded app updates. Homebrew downloads qualify after 30 days instead of 120. App & web caches covers T3 Code’s preview browser.",
            "Xcode caches adds built apps, Swift package checkouts, device support files and build folders in ~/.cache. Build caches containing links or app bundles no longer stay locked.",
            "Sizes for developer and project caches count only the space you get back. Bun and other tools share disk space between copies of node_modules, so a 1 GB folder can free almost nothing. Each row shows how much it shares.",
            "Choose Scan Presets › Find the most space to turn on every rebuildable category. Select a whole project or simulator with one checkbox. Results link to Upkeep’s own backups when they use 100 MB or more.",
            "Scans check up to four locations at once instead of two, and several projects at a time. Low Power Mode still uses one.",
            "Cleanups show which item is being checked. When they finish, you see how much moved. Choose Open Trash, then empty it to get the space back."
        ]),
        UpkeepRelease(version: "0.30.4", date: "27 December 2026", changes: [
            "Keep using Upkeep while updates run. The progress bar follows you between pages. Open Details to see what’s running and what’s waiting, or choose Stop After Current to skip the rest.",
            "Review Updates now preselects only recommended updates, including when you start from CVE Checker or Post-Quantum. Updates that may close an app, ask for a password or roll back a Homebrew package start unchecked.",
            "Switch between All and Selected to review your choices. After the batch finishes, open View Results to see what updated, failed, opened elsewhere or never started."
        ]),
        UpkeepRelease(version: "0.30.3", date: "27 December 2026", changes: [
            "⌘Q and Quit in the Dock now close Upkeep’s windows and keep the menu bar readings live when Close to menu bar or Menu bar only is on. This also works with Settings open or the main window minimized.",
            "To exit completely, press ⌥⌘Q or choose Quit Upkeep Completely from the menu bar. To restore the usual ⌘Q and Dock behaviour, turn off both options in Settings › General."
        ]),
        UpkeepRelease(version: "0.30.2", date: "27 December 2026", changes: [
            "Close the last window with the red button or ⌘W to hide the Dock icon and keep Upkeep running in the menu bar. Right-click the menu bar item and choose Open Upkeep to return. ⌘Q still quits Upkeep.",
            "Close to menu bar is on by default. Turn it off in Settings › General to keep the Dock icon visible. If the menu bar item is off, the Dock icon stays visible.",
            "Fixed Menu bar only so opening Upkeep from Finder keeps the Dock icon hidden."
        ]),
        UpkeepRelease(version: "0.30.1", date: "25 December 2026", changes: [
            "Fixed a false Rustup scan warning when a Rust toolchain update is available. Upkeep now shows the update in Developer Packages."
        ]),
        UpkeepRelease(version: "0.30.0", date: "25 December 2026", changes: [
            "Open Monitor to customise up to 18 menu bar readings. Use Mini Columns to fit CPU, GPU, RAM, disk usage, network speeds and battery together.",
            "Click a reading for details. Save separate layouts for your laptop, desktop and external display. Adaptive refresh slows on battery and in Low Power Mode.",
            "Explore activity trends, CPU cores, GPU memory, disks and network interfaces. Battery health history, Bluetooth batteries, temperature and fan readings, and local alerts are optional.",
            "Monitor updates live values without rebuilding the editor. Upkeep also reuses network buffers and avoids saving a full-window image for restoration.",
            "Cleaner shows which apps it checked and skipped. Review more browser and Electron caches individually. Incomplete scans keep unverified app data and duplicate files protected.",
            "Storage Explorer shows results as each area finishes. Stopping a rescan restores the previous view. Uninstaller opens reviews while it measures app sizes.",
            "Upkeep now includes native Apple silicon and Intel builds for macOS 14 or newer. The updater checks your processor and macOS version before installation."
        ]),
        UpkeepRelease(version: "0.29.0", date: "22 December 2026", changes: [
            "Mac Dashboard shows live CPU, memory, disk and network activity, running apps and a menu bar monitor you can turn on.",
            "Storage Explorer measures folders, project output and simulator devices on demand. What grew? compares completed measurements from the last two scans.",
            "Mac Cleaner has 13 scan categories. Review suggestions, filter protected items by reason and exclude apps, projects or folders from future scans.",
            "Check browser, Steam, package and Xcode caches, logs and app leftovers. Project caches and Next.js development chunks are optional.",
            "Look for old installers, archives, partial downloads, screen captures, large files and duplicates. Compare matching copies side by side and choose which one to keep.",
            "Uninstaller opens from the sidebar or Finder. Optional app data starts unchecked. Homebrew reviews list known removal actions and warn about changes outside Trash.",
            "History offers Put Back for individual items moved to Trash. Upkeep checks each original location and never replaces a file already there."
        ]),
        UpkeepRelease(version: "0.28.0", date: "22 December 2026", changes: [
            "Open Settings › Sources › Browse Catalog to look up Mac apps before installing them. Search publisher releases, Homebrew apps and formulae, or browse regional Mac App Store charts.",
            "Added 1,600 publisher channels across browsers, developer tools, design apps, cloud storage and more. Upkeep checks the installed edition, release channel, processor and macOS version when the publisher provides them.",
            "GitHub checks confirm that a Mac download exists. If the latest tag is missing its Mac archive, Upkeep can find an earlier compatible release. When GitHub pauses checks, Upkeep shows the reset time.",
            "Homebrew can flag a newer release for a standalone app when both the filename and bundle ID match. Preview builds, conflicting matches and unversioned downloads stay separate. Apple silicon Macs flag downloads that require Rosetta.",
            "Mac App Store searches distinguish Mac versions from iPhone and iPad versions. Search by app name, bundle ID, numeric ID or App Store link, and export catalog results as CSV from the command line.",
            "Added Android CLI and SDK component updates and extension checks for more editors, including Kiro, Positron and RSCode. RubyGems lists installations separately, and Homebrew distinguishes command-line tools from missing apps.",
            "Upkeep now checks the Steam client on its installed channel, shows Safari even when its Applications shortcut is hidden, and keeps nightly builds separate from stable releases."
        ]),
        UpkeepRelease(version: "0.27.11", date: "22 December 2026", changes: [
            "Upkeep now checks for Claude Desktop updates and shows a newer version already downloaded on your Mac, even when Claude’s public release feed is behind."
        ]),
        UpkeepRelease(version: "0.27.10", date: "20 December 2026", changes: [
            "Fixed a pnpm update failure when several Node.js installations share the same global packages. Upkeep now prefers the standalone pnpm launcher and skips automatic self-updates through Corepack."
        ]),
        UpkeepRelease(version: "0.27.9", date: "18 December 2026", changes: [
            "Upkeep now marks gems supplied by macOS as read-only. When rubygems.org is your only gem source, Upkeep checks Ruby, RubyGems and platform requirements before offering or installing a release.",
            "When building psych, Upkeep looks for Homebrew’s libyaml headers. RubyGems errors now highlight the cause in Update Results."
        ]),
        UpkeepRelease(version: "0.27.8", date: "18 December 2026", changes: [
            "Fixed a false failure after successful Node.js updates through nvm. Upkeep now checks the new version’s executable and records the update in History."
        ]),
        UpkeepRelease(version: "0.27.7", date: "18 December 2026", changes: [
            "Fixed an issue that could leave Upkeep waiting for you to quit manually during a self-update. Once the download is verified, Upkeep closes an idle Review Updates sheet and waits for you to finish with any other blocking dialogs before restarting automatically."
        ]),
        UpkeepRelease(version: "0.27.6", date: "18 December 2026", changes: [
            "Fixed an issue where Finder information on apps such as Vitals could block an update. Upkeep still checks both apps’ signatures and confirms they come from the same publisher.",
            "Update Results now shows app icons and the requested version for failed updates. A warning icon distinguishes partial success from a batch where every update failed.",
            "If a signature check fails, Upkeep tells you whether the problem is with the installed app or the download and suggests what to do next."
        ]),
        UpkeepRelease(version: "0.27.5", date: "15 December 2026", changes: [
            "When you uninstall an app and choose to remove its data, Upkeep asks macOS to retry any items it couldn’t move to the Trash because of permissions. It skips files that are already gone.",
            "If any data remains, Upkeep confirms the app was uninstalled. Choose Show in Finder to review the remaining files and folders."
        ]),
        UpkeepRelease(version: "0.27.4", date: "12 December 2026", changes: [
            "In Diagnostics, select the last scan, its warnings or its errors. You can search within the results.",
            "Press ⌘F in an Operations command log to find a message, then ⌘G to go to the next match.",
            "Filter History to items you can restore. Recovery Storage shows backup sizes and protected copies, with a 5 GiB target for regular backups.",
            "Filter Applications to Intel-only apps and verify a move to a native Apple silicon edition.",
            "Upkeep has a smaller download, reuses more results between checks and skips rewriting unchanged publisher feeds."
        ]),
        UpkeepRelease(version: "0.27.3", date: "4 December 2026", changes: [
            "Test Server checks whether clients trust each certificate, and shows its issuer and days until it expires.",
            "Mail and database servers get certificate expiry, issuer and trust too.",
            "Check daily notifies you when a saved server's certificate stops being trusted.",
            "Results are grouped into Key Exchange and Certificate, and saved servers are listed when Test Server opens."
        ]),
        UpkeepRelease(version: "0.27.2", date: "4 December 2026", changes: [
            "Test Server shows when a certificate expires, and warns when it's within two weeks.",
            "Check daily tests saved servers once a day and notifies you when one changes.",
            "A connection that fails by chance is retried before it's reported as a server bug.",
            "The Post-Quantum divider stays put, and settings to copy no longer break mid-word."
        ]),
        UpkeepRelease(version: "0.27.1", date: "4 December 2026", changes: [
            "Test Server checks HTTPS servers about three times faster.",
            "The Post-Quantum page redraws with far less work, and buttons stay on one row in a narrow window."
        ]),
        UpkeepRelease(version: "0.27.0", date: "4 December 2026", changes: [
            "Test Server checks HTTPS servers like Cloudflare Radar's post-quantum checker, finding split ClientHello, HelloRetryRequest and unknown key share bugs, with no OpenSSL needed.",
            "SSH tests recognise sntrup761 on Ubuntu and Debian servers and ignore RemoteCommand, and Host blocks in included files are checked.",
            "Apply Fix for SSH is only offered when it would work and can't stop another ssh on this Mac from running.",
            "Undo keeps settings added below Upkeep's block, and web-app shims are no longer listed as browsers."
        ]),
        UpkeepRelease(version: "0.26.3", date: "4 December 2026", changes: [
            "Test Server reports SSH servers behind a jump host correctly, and says when this Mac's ssh can't test for ML-KEM.",
            "Says when an earlier KexAlgorithms line in ~/.ssh/config overrides Upkeep's fix, and Undo puts back an earlier fix it moved.",
            "Judges nginx by the OpenSSL it runs with, shows Electron 34 apps as ready, and tests github.com and github.com:443 once.",
            "The database dump check looks only at files of 10 MB or more and says which folders it needs access to."
        ]),
        UpkeepRelease(version: "0.26.2", date: "3 December 2026", changes: [
            "Apply Fix for SSH adds a Host * block to the end of ~/.ssh/config, so Host blocks that set their own key exchange keep working, and Undo removes only Upkeep's lines.",
            "Judges Safari by the macOS version, and Test Server uses the Port from ~/.ssh/config, accepts IPv6 addresses and treats port 22 as SSH.",
            "The Post-Quantum check is about a third faster, and Test Server tests every server at once."
        ]),
        UpkeepRelease(version: "0.26.1", date: "3 December 2026", changes: [
            "Fixes Homebrew updates that failed every time for apps such as Discord that replace Homebrew's build with their own.",
            "Keeps checking for up to 30 minutes after opening an app's own updater, so restart-to-update apps no longer show false warnings.",
            "Says where Upkeep sent you to finish an update, such as the developer's download page."
        ]),
        UpkeepRelease(version: "0.26.0", date: "3 December 2026", changes: [
            "Adds Post-Quantum, which checks whether macOS, browsers, Electron apps, SSH, developer tools and web servers use NIST post-quantum key exchange (ML-KEM).",
            "Fixes macOS's SSH policy that offers classical key exchange first, with a backup and Undo, and offers the updates that help.",
            "Checks FileVault and lists large unencrypted database dumps in your home folder.",
            "Test Server shows whether websites, SSH, database and mail servers choose or support ML-KEM."
        ]),
        UpkeepRelease(version: "0.25.32", date: "2 December 2026", changes: [
            "Fixes Homebrew formula updates when a cask shares the same name and shows how to reinstall a missing cask app.",
            "Fixes pnpm self-updates and shows the newest installed uv-managed Python patch.",
            "Shows Hugging Face CLI setup when hf is missing and waits for it before batching model updates.",
            "Keeps GitHub and Sparkle prereleases on their channel and shows full version numbers on hover."
        ]),
        UpkeepRelease(version: "0.25.31", date: "24 November 2026", changes: [
            "Fixes Homebrew Adoption offering casks that conflict with an installed one, or apps outside /Applications."
        ]),
        UpkeepRelease(version: "0.25.30", date: "24 November 2026", changes: [
            "Fixes pnpm global packages being listed once per Node.js version.",
            "Adds Use Homebrew Instead for JavaScript tools installed in several Node.js versions."
        ]),
        UpkeepRelease(version: "0.25.29", date: "24 November 2026", changes: [
            "Redesigns Duplicates and marks the copy Terminal or macOS uses, so you keep the right one."
        ]),
        UpkeepRelease(version: "0.25.28", date: "24 November 2026", changes: [
            "Adds a Duplicates section to keep one copy of apps, tools and runtimes installed more than once.",
            "Shows release notes for Homebrew and developer packages, and lets you pin Homebrew formulae.",
            "Installs App Store updates with mas and adds buttons to update notifications."
        ]),
        UpkeepRelease(version: "0.25.27", date: "24 November 2026", changes: [
            "Records uninstalls in History, with Put Back for items in the Trash.",
            "Holds automatic updates while on battery, in Low Power Mode, or on a metered network."
        ]),
        UpkeepRelease(version: "0.25.26", date: "24 November 2026", changes: [
            "Uses your GitHub CLI sign-in and pauses GitHub checks at the hourly limit instead of failing.",
            "Can move an uninstalled app's settings and caches to the Trash.",
            "Adds optional automatic updates and upkeep:// links."
        ]),
        UpkeepRelease(version: "0.25.25", date: "24 November 2026", changes: [
            "Gives the details panel a clearer header with a larger icon, status chips and an easier-to-see close button."
        ]),
        UpkeepRelease(version: "0.25.24", date: "24 November 2026", changes: [
            "Shows a short description of what each app, package and model is."
        ]),
        UpkeepRelease(version: "0.25.23", date: "24 November 2026", changes: [
            "Clears the selection after an uninstall instead of jumping to another item."
        ]),
        UpkeepRelease(version: "0.25.22", date: "23 November 2026", changes: [
            "Lets you uninstall every app except those macOS protects, including Upkeep itself.",
            "Adds Uninstall for local AI models and for nearly every developer package."
        ]),
        UpkeepRelease(version: "0.25.21", date: "23 November 2026", changes: [
            "Adds Uninstall for Homebrew formulae and casks."
        ]),
        UpkeepRelease(version: "0.25.20", date: "23 November 2026", changes: [
            "Adds Uninstall for every app, using Homebrew for cask apps and the Trash for the rest."
        ]),
        UpkeepRelease(version: "0.25.19", date: "23 November 2026", changes: [
            "Lines up versions in app and source lists, whether or not a row has an update."
        ]),
        UpkeepRelease(version: "0.25.18", date: "23 November 2026", changes: [
            "Gives Settings more room and splits package managers into those found on this Mac and those not found.",
            "Makes the diagnostics log easier to read, with entries grouped by day and warnings and errors highlighted.",
            "Redesigns the About page with Upkeep's update status and project links."
        ]),
        UpkeepRelease(version: "0.25.17", date: "23 November 2026", changes: [
            "Gives the details panel a clearer layout, with one large Update button and quieter secondary actions.",
            "Checks pyenv and rbenv versions, the Google Cloud CLI, Azure CLI extensions, and Xcode simulator runtimes.",
            "Offers npm only releases that support the Node.js beside it, and warns when MacPorts' ports list is old.",
            "Stops reporting a quit Docker Desktop as a failed check."
        ]),
        UpkeepRelease(version: "0.25.16", date: "23 November 2026", changes: [
            "Stops showing App Store updates the Mac App Store doesn't offer, such as the iPhone version of TestFlight.",
            "Stops offering Node.js alpha and release-candidate builds to stable installs.",
            "Checks gems for the Ruby you installed with rbenv or Homebrew instead of macOS's built-in Ruby."
        ]),
        UpkeepRelease(version: "0.25.15", date: "23 November 2026", changes: [
            "Refreshes Homebrew's catalog before checking your packages, so Homebrew updates are no longer stale. Set HOMEBREW_NO_AUTO_UPDATE to turn this off.",
            "Shows every Software Update product, including Command Line Tools for Xcode and Safari.",
            "Checks nvm itself against its latest release."
        ]),
        UpkeepRelease(version: "0.25.14", date: "23 November 2026", changes: [
            "Checks Microsoft Office and Teams for updates on the channel Microsoft AutoUpdate uses, and opens AutoUpdate to install them.",
            "Adds Claude Code installed with its native installer to developer packages.",
            "Removes invisible characters from app names, and shows Apple utilities and Claude Code's helper app as managed."
        ]),
        UpkeepRelease(version: "0.25.13", date: "23 November 2026", changes: [
            "Adds pixi, Krew, juliaup, opam, Dart, Poetry, Flutter, GHCup, swiftly, Conda, and SDKMAN! to developer packages.",
            "Keeps SDKMAN! candidates on their vendor, so a Temurin JDK is never offered a different distribution."
        ]),
        UpkeepRelease(version: "0.25.12", date: "23 November 2026", changes: [
            "Compares Homebrew casks that update themselves with the installed app, so an app behind its cask is reported and one that updated itself shows its real version.",
            "Links casks to apps by the app bundles they install, such as Docker Desktop and Docker.app."
        ]),
        UpkeepRelease(version: "0.25.11", date: "23 November 2026", changes: [
            "Lists iPhone and iPad apps installed from the App Store on Apple silicon and checks them for App Store updates."
        ]),
        UpkeepRelease(version: "0.25.10", date: "23 November 2026", changes: [
            "Lists extensions for VSCodium and Windsurf (now Devin Desktop) alongside VS Code and Cursor.",
            "Checks each editor's extensions against the gallery it installs from, so Cursor no longer shows Visual Studio Marketplace versions it cannot install."
        ]),
        UpkeepRelease(version: "0.25.9", date: "23 November 2026", changes: [
            "Adds Docker Images: images pulled from a public registry are checked by digest and updated with docker pull. Local builds are never listed.",
            "Shows models from the Hugging Face cache, such as MLX models, and updates them with hf download."
        ]),
        UpkeepRelease(version: "0.25.8", date: "23 November 2026", changes: [
            "Checks Microsoft Edge, standalone JetBrains IDEs, Zoom, Slack, and 1Password against their publishers' release services.",
            "Checks Electron apps that update from their developer's own server, and ChatGPT through its packaged Sparkle feed.",
            "Checks UTM, PureMac, BlitzTree, and Spotifast against their GitHub releases.",
            "Fixes Chrome and Brave showing No update source in app details while up to date."
        ]),
        UpkeepRelease(version: "0.25.7", date: "23 November 2026", changes: [
            "Shows release notes with their formatting: headings, lists, tables, quotes, and HTML from Sparkle and GitHub appear as text instead of raw markup.",
            "Adds Check for Upkeep updates in Settings › General to turn off automatic update checks.",
            "Explains why Upkeep asks to control Terminal when a Homebrew command needs your password.",
            "Fixes externally managed apps repeating the same explanation under Managed by.",
            "Lists releases from 0.24.0 here, with a link to the full changelog on GitHub.",
            "Removes unused code."
        ]),
        UpkeepRelease(version: "0.25.6", date: "22 November 2026", changes: [
            "Explains Upkeep's own update checks and on-disk caches in the privacy policy.",
            "Removes unused code, including an unused command that would have upgraded every Homebrew package at once."
        ]),
        UpkeepRelease(version: "0.25.5", date: "22 November 2026", changes: [
            "Checks for Upkeep updates and installs them in place: Upkeep verifies each release's checksum and signature, then quits, replaces itself (keeping a backup), and reopens.",
            "Adds Upkeep › Check for Upkeep Updates…, an update banner, and update status in Settings › About.",
            "Matches the app's colours to its icon.",
            "Halves the app's size (20 MB to 10 MB) and lowers memory use, with peak memory down from about 550 MB to 355 MB."
        ]),
        UpkeepRelease(version: "0.25.4", date: "22 November 2026", changes: [
            "Uses about 40% less memory after an update check by caching a small summary of the Homebrew cask catalog instead of the full 19 MB catalog.",
            "Makes repeat checks steadier by reusing the macOS update list for up to an hour during automatic checks; the macOS page still checks Apple directly."
        ]),
        UpkeepRelease(version: "0.25.3", date: "22 November 2026", changes: [
            "Makes update checks faster, including the first check after opening Upkeep, by reusing RubyGems, npm, and Python results for up to 30 minutes while installed packages are unchanged.",
            "Keeps these results and the macOS full-installer list across launches; installing, updating, or removing a package always forces a fresh check."
        ]),
        UpkeepRelease(version: "0.25.2", date: "22 November 2026", changes: [
            "Makes full update checks about 25% faster by running independent macOS and developer-tool checks together and checking VS Code extensions in one request.",
            "Reuses the full macOS installer list for up to 6 hours during automatic checks; the macOS page still refreshes it on request."
        ]),
        UpkeepRelease(version: "0.25.1", date: "22 November 2026", changes: [
            "Shows official logos for package managers, model runtimes, and update sources, including Homebrew, npm, Node.js, Python, Rust, Go, GitHub, VS Code, Ollama, LM Studio, and Sparkle, with dark-mode versions.",
            "Shows the installed App Store, TestFlight, Steam, Setapp, and Microsoft AutoUpdate icons on their source pages.",
            "Lists every third-party logo with its owner, source, and terms in the third-party notices."
        ]),
        UpkeepRelease(version: "0.25.0", date: "22 November 2026", changes: [
            "Finds updates that were hidden before, including post-release versions such as 9.9p1 and 1.1.1w, Homebrew letter suffixes, -stable tags, and cask versions with a commit hash.",
            "Skipping or ignoring an app now also hides its Homebrew cask update, and a skipped release stays skipped whichever source reports it.",
            "Treats Sparkle canary, insider, and other named channels as prereleases, and compares Sparkle builds the way Sparkle does, removing phantom updates and false install failures.",
            "Reopens apps Upkeep quit for an update when the update fails but the original app is intact, and keeps the newest backup within the storage budget.",
            "Keeps a single main window that the menu bar, Dock icon, and notifications reopen; the menu bar count and Dock badge stay current while the window is closed.",
            "Adds pending updates and Update All Recommended to the menu bar, an Open at login setting, ⌘F for search, and Stop After Current Update for batch updates.",
            "Batch review shows every group the Updates header counts, with per-group selection and the apps it will quit; sidebar badges count pending updates only.",
            "Shows a checking state instead of empty lists during scans, and says Not checked yet or No update source instead of Up to date when nothing was checked.",
            "Redesigns workspaces, Settings, and dialogs, with a compact Updates header that adapts to light mode and update lists aligned into columns.",
            "Keeps update rows on one aligned line when the details panel opens, shortening long names and badges instead of reflowing rows.",
            "Improves responsiveness during scans and in large lists, runs CVE checks concurrently, batches App Store lookups, and briefly caches Sparkle feeds.",
            "Prepares the project for open source, with tests and signed releases run locally."
        ]),
        UpkeepRelease(version: "0.24.0", date: "2 September 2026", changes: [
            "Flags Intel-only apps on Apple Silicon Macs and guides replacement through their existing update manager, Homebrew cask, or developer releases. Native availability is not assumed.",
            "Verifies Apple Silicon and Universal replacements locally, including same-version installs, while leaving missing, unreadable, or differently identified apps unverified.",
            "Adds focused first-run profiles and persistent Basic and Advanced views, keeping developer tools, dependencies, prereleases, and technical details opt-in.",
            "Adopts native Liquid Glass navigation, toolbar search, shared resizable inspectors, clearer rows and actions, updated app artwork, and a reliable Dock update counter.",
            "Simplifies Settings, application filters, and batch review; only stable updates Upkeep can complete directly are selected by default.",
            "Adds targeted app and package refreshes with progress and Last checked times, richer technical details, and source diagnostics.",
            "Adds check-first cleanup for Homebrew, npm, pnpm, and uv with confirmation, available estimates, and reclaimed disk-space reporting.",
            "Distinguishes unchecked, disabled, failed, partial, and completed scans, and explains incomplete publisher checks in app details.",
            "Preserves Sparkle build-only updates through detection, download validation, source selection, and exclusions.",
            "Prevents conflicting updates, adoption, cleanup, and restores; stages and validates restore backups before replacement and preserves recovery copies on failure.",
            "Keeps successful installations recoverable when history cannot be saved, refreshes model history, and handles Upkeep self-updates externally.",
            "Deduplicates Homebrew casks in update lists and batch review without hiding same-named formulae.",
            "Hardens publisher destinations, redirects, downloads, archive extraction, staged app validation, and privileged Homebrew terminal handoffs.",
            "Fixes developer-package and pnpm cleanup failures caused by unavailable or read-only working and temporary directories.",
            "Speeds up library lookups, global search, diagnostics, and release menus, with repeatable offline benchmarks and regression coverage.",
            "Separates hover from selection, respects Reduce Motion, and fixes Settings and inspector constraint failures, progress-size faults, and search-selection state faults.",
            "Keeps test and standalone review diagnostics out of the app's persistent log.",
            "Automatically reopens applications that Upkeep temporarily quits after successful single or batch updates.",
            "Adds trusted GitHub release discovery for Stats and UniGetUI plus validated, user-supplied repository mappings.",
            "Finds runtime-configured Sparkle feeds and identifies apps that own their updater without incorrectly calling them unsupported.",
            "Routes Steam, Adobe Creative Cloud, JetBrains Toolbox, Epic Games, Spotify, Discord, standalone Tailscale, and macOS-managed apps to their publisher-owned updater.",
            "Reads Steam queue and download progress from local manifests and verifies external updates against the installed app bundle.",
            "Displays release provenance and Sparkle signature declarations, and matches Homebrew casks by their declared app artifacts.",
            "Adds signed and notarized release packaging with CI, release, and validation workflows.",
            "Rejects unrelated GitHub release tags from multi-product repositories and preserves installed prerelease channels.",
            "Scans every NVM installation, editor extensions, Python tool environments, Rust toolchains, GitHub CLI extensions, Go tools, Composer, .NET, MacPorts, Nix, mise, asdf, Volta, and fnm only when they are detected.",
            "Finds Bun and Yarn global packages and keeps packages from separate Node installations distinct.",
            "Parallelizes source work, caches Homebrew catalog data, and coalesces registry requests, reducing repeated full scans from about 18 seconds to roughly 2–3 seconds in local benchmarks.",
            "Includes recognizable artwork and safe manual-update handoffs for every newly supported manager.",
            "Groups Node.js, Bun, Deno, Yarn, npm, and pnpm in one JavaScript workspace with runtime and global-tool update checks.",
            "Moves Developer manager filtering into a compact, single-level toolbar menu that lists every detected ecosystem."
        ])
    ]
}
