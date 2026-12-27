# Privacy and local data

Upkeep does not require an Upkeep account. The application has no Upkeep-operated
analytics or telemetry endpoint. Update checks still contact the selected
publishers, Apple services, package registries, and model hosts; this is not an
offline-only application.

## What it reads and sends

Upkeep reads installed app bundles and update metadata, running app state,
selected package-manager inventories, and local model metadata. Depending on the
sources you enable, checks send app identifiers, repository names, package names
and version queries, or model identifiers/digests to the relevant service.
Those services also receive normal connection metadata such as your IP address.

**Settings › Sources › Browse Catalog** can check public releases for apps
you haven't installed. Publisher and Homebrew searches filter the lists on
your Mac. A publisher check contacts the matching channels, including enabled
Sparkle or GitHub entries. A normal scan only requests publisher updates for
installed items. Homebrew catalog lookups fetch a shared public list and
compare app filenames and bundle IDs on your Mac. Opening **Formulae** or
running the `formulae` export fetches Homebrew Core's public index on demand.
Upkeep caches the filtered listings for six hours. These lookups send neither
your installed app list nor your search terms to Homebrew. Fleet, IntuneBrew,
Installomator and Installomator Metadata were used to review public catalog
entries during development. Upkeep doesn't query those services.

Opening **App Store** in the catalog, switching charts or clearing the
search field requests the selected regional Mac chart and the Mac listings
for its public IDs. Apple receives the category and the free or paid selection.
Submitting a search sends the name, bundle ID or numeric app ID and your
region to Apple. For an App Store link, Upkeep extracts the numeric ID
locally. It doesn't request the pasted URL or forward its query string.
Upkeep doesn't save a catalog search history or cache App Store searches.

The `--catalog` CSV export uses the same public release services, search
filters and response caches. It sends output to the terminal and includes
no local app inventory. An unfiltered publisher export contacts all enabled
channels. It uses GitHub CLI sign-in only when that setting is saved as on.

Examples include Apple App Store and Software Update services, developer Sparkle
feeds and Electron update servers, GitHub, Mozilla, Google's Chrome version
service (which receives only the platform and release channel), the Microsoft
Edge, JetBrains, Zoom, Slack and 1Password release services, Microsoft AutoUpdate's public update manifests
(which receive an app ID and channel), Claude Desktop and Claude Code release
services, Docker Desktop and Discord release manifests, the Ports and Thincast
download pages, WhatsApp and Tailscale update feeds, Homebrew,
language package registries (including pub.dev, the Krew plugin index on GitHub,
Flutter's release list, SDKMAN!'s version service, and the Google Cloud CLI
release channel), Apple's simulator runtime list, editor extension
galleries (the Visual Studio Marketplace, Open VSX, and Cursor's and Windsurf's
marketplaces, which receive extension IDs), Docker image registries (which
receive image names and digests, and only official names for unqualified
images), GitHub's copy of Docker's official image list, Ollama's registry, and
Hugging Face. Opening an external updater or a project page invokes that
service's own privacy policy. Package managers and model runtimes continue to
manage their own authentication and storage. Tools Upkeep runs to check for
updates contact their own services under your settings for that tool; for
example, `az extension list-available` reads Microsoft's extension index and
follows your Azure CLI telemetry setting.

Upkeep reads local channel preferences for standalone Tailscale, Thincast and
OneDrive. Microsoft AutoUpdate registrations provide the app ID and channel.
Custom company manifests stay with Microsoft AutoUpdate. Upkeep checks
OneDrive's public update manifests, Dropbox's public desktop build notices
and Google's Drive for desktop release notes. It doesn't read synced files.

For Steam, Upkeep checks the active client channel, local package records
and the executable's size and modification date. It reads Valve's corresponding
public Mac client manifest. The client check sends no account or game data.
Mozilla and Zen channel and build information comes from files inside the app.
For Defold, Upkeep reads the editor version, channel and release host from
the app's configuration. It checks only the official Defold release service.
WhatsApp's configuration comes from the app bundle. Public Electron and
Squirrel.Mac manifests can also be hosted on Amazon S3, DigitalOcean Spaces
or Cloudflare R2. Upkeep reads versions and Mac archive names. It never
downloads an installer during a catalog search.

Upkeep also reads public release pages and download directory listings.
For example, it selects the matching macOS section on Titanium Software's
website and checks for the appropriate Mac file in MKVToolNix's release
directory. It selects the operating system and processor locally for these checks.

For some publishers the Mac version appears in a download filename. Upkeep
requests only HTTP headers from the publisher and its download hosts. It
keeps the version in the response cache for up to 30 minutes. The manual
update link opens a predefined publisher website. Temporary download URLs
and their query strings are discarded.

For GitHub apps with predictable Mac filenames, Upkeep requests headers for
the repository's latest release and the expected archive on that tag. This
can contact GitHub's release asset host. Upkeep caches the confirmed tag
for up to an hour. The update link goes to the public release page.

For installed copies of Claude Desktop, Upkeep reads the local ShipIt update
request and the downloaded app's bundle ID and version. These details stay on
your Mac. Claude handles installation.

Tauri release checks read public update metadata from the publisher, GitHub
Releases or CrabNebula. They select the Mac architecture locally or include
it in the request. GitKraken also receives the Darwin kernel's major version.
Unclutter receives the macOS version to choose the correct release. The
1Password beta check sends the macOS version, processor type and beta channel
to the vendor's public updater. These requests include no account details.
Rogue Amoeba checks send the app identifier, macOS major and minor version
and a fixed version for the selected edition. Bare Bones publishes the
editions together, so Upkeep selects the matching major version locally.

To choose the Positron release channel, Upkeep reads its bundled product
version and the local `update.positron.channel` preference. The editor
settings file stays on this Mac.

Android SDK checks use the installed Android CLI to list components and contact Google's
SDK repositories under the CLI's settings. Upkeep reads the CLI release version
for your Mac's architecture from `dl.google.com`. The SDK path stays local.

To show what each item is, Upkeep looks up a one-line description for the apps,
packages, and models it lists. Package names go to their registry (for example
npm, PyPI, RubyGems, crates.io, pub.dev, Packagist, Anaconda, NuGet, Docker Hub,
the editor's extension gallery, and GitHub for GitHub CLI extensions and Go tools),
model repository names go to Hugging Face, App Store bundle identifiers go to
Apple's App Store lookup, and Steam app IDs go to the Steam store. Descriptions are
cached in `~/Library/Caches/Upkeep/item-descriptions.json` for up to 30 days.

When you open a Homebrew or developer package's details, Upkeep looks for its
release notes: the package name goes to its registry (npm, PyPI, RubyGems, or
crates.io) to find its GitHub repository, and the repository name and version go
to `api.github.com` for that release. These results are kept in memory for the app
session only.

To mark which duplicate copy is in use, Upkeep runs your login shell at most once
every ten minutes, when you open Duplicates (`$SHELL -lic`, which runs your shell
startup files), and reads only the `PATH` it prints. Nothing from it is sent anywhere.
**Use Homebrew Instead** asks your local Homebrew whether a formula exists
(`brew info --formula`), which may contact Homebrew's servers as Homebrew
normally does.

GitHub allows 60 API requests an hour without signing in. When the GitHub CLI
(`gh`) is installed and signed in, Upkeep reads its token with `gh auth token`
and sends it only to `api.github.com`, which raises the limit to 5,000 requests
an hour. The token is kept in memory, never written to disk or diagnostics, and
not sent to any other host, including after a redirect. Turn off **Use GitHub CLI
sign-in** in Settings › Sources to stop this.

CVE checks run after launch, scheduled, and manual inventory refreshes when
**Automatically check CVEs** is enabled in Settings (enabled by default). They
also run when you choose **Check CVEs**. Turning off automatic CVE checks leaves
manual checks available. Registry package names, ecosystems, and installed
versions go to `api.osv.dev`. Curated application product/vendor identities,
installed versions, and a macOS CPE target go to `services.nvd.nist.gov`. Homebrew
formula matching downloads the shared advisory index from `formulae.brew.sh`;
individual formula names are matched locally. Local paths, bundle identifiers,
and installation contexts are not sent. The index is downloaded to a temporary
file that is deleted once it is read, and is used only during a check;
displayed results remain in memory for the app session, shared by the CVE Checker
and list badges. Opening advisory links contacts OSV, NVD, or GitHub.

Post-Quantum Readiness checks run when you open the page or choose **Check
Again**. They read version output from local tools (`ssh`, `openssl`, `curl`, `node`,
`python3`, `ruby`, `go`, `gpg`, including copies from version managers),
installed browser versions, browser policies and Firefox's `prefs.js`, Apple's
`com.apple.network.tls` preference, your effective SSH configuration
(`ssh -G`, which connects to nothing), the Electron version inside installed
apps, `caddy` and `nginx` version output and nginx's `ssl_ecdh_curve` lines,
and `fdesetup status`. Spotlight (`mdfind`) looks for database dump files in
your home folder; Upkeep reads only their names and sizes, never their
contents. Nothing is sent off your Mac, and results stay in memory for the app
session.

**Test Server** connects only to the hosts you enter: `openssl s_client` for
HTTPS, and for PostgreSQL, MySQL, SMTP and IMAP using STARTTLS without logging in
or sending a query, or `ssh` for SSH, which stops after key exchange with every
login method off and the host key neither checked nor saved. Each server gets up
to two connections. Servers you save are kept in Upkeep's preferences on this
Mac. **Apply Fix…** changes
`~/.ssh/config` only after you confirm, and saves a backup beside it.

Upkeep checks for its own updates at most every six hours while it is open, and
whenever you choose **Check for Upkeep Updates…**. Each check asks
`api.github.com` for this project's published releases; it sends no app, package,
or personal data beyond normal connection metadata. An update is downloaded from
GitHub only when you choose to install it. Turn off **Check for Upkeep updates**
in Settings › General to stop the automatic checks; the menu item still works.

## What stays on the Mac

The Dashboard and menu bar read local CPU, GPU and memory counters, disk
and network byte counts, volume capacities, uptime, power and thermal
status. Upkeep reads interface, storage and volume names for display.
It does not inspect packets or contact a speed service. Optional
temperature and fan readings are read-only. Upkeep never sets fan speeds.

With **Bluetooth accessory batteries** enabled, Upkeep reads battery levels
and product names already published by connected Bluetooth input devices
in the Mac’s hardware registry. It does not initiate discovery, pair
devices or save accessory names or addresses. This option starts off.

Expanding **Running apps** or inspecting CPU or memory reads app names,
process IDs, executable paths and resource counters. Upkeep matches helpers
to app bundles using the executable paths of the current user’s processes.
It does not request command arguments, window titles or document names.
Closing the list or detail view stops those reads. App lists and process
details stay out of chart history.

Chart samples and network totals stay in memory. The short history covers
up to five minutes. **Keep 24 hours of trends in memory** adds 10-second
snapshots for the past hour and two-minute snapshots for the past day.
Disabling the option discards both longer histories. Quitting clears all
three. When the dashboards are closed, pins and enabled alerts can keep
sampling. Both start off. Hiding the menu item pauses those ongoing reads
and alerts. Local notifications can include your chosen thresholds.

On laptops, Upkeep reads battery charge, time estimates, power, cycles and
condition. It can request the local System Information power report while a
dashboard is open or when recording a daily entry. It discards the report,
including device identifiers. **Save daily battery health** starts off.
When enabled, Upkeep can record once a day while running, including when
the menu is hidden. It keeps up to 365 dates with maximum capacity, whether
the value was estimated, and the cycle count when available. Turning the
option off preserves existing entries. **Clear History** in the battery
health panel removes them and stops recording.

These readings stay on your Mac and are excluded from diagnostics. Upkeep
saves pins, custom labels, layouts, refresh settings, expanded cards, alert
thresholds and selected sources in local preferences. Source selections use
an interface code or volume identifier without storing Wi-Fi names or mount
paths.

Storage Explorer measures file metadata on request. It reads local Simulator
device descriptions to show names, runtimes and recorded state. It does not
launch simulators or read the contents of their apps. Folder listings stay in
memory. **What grew?** keeps up to 12 summary snapshots in local preferences
with scan times, available disk space and totals for known categories. It
does not store filenames, device names or custom folder paths in the snapshots.
You can pause recording and clear these summaries separately from recovery
history. Exploring temporary storage requires you to choose a private folder
that you own. Upkeep skips other users’ files and never adds temporary paths
to storage history. Only the shortcuts you choose open Finder, Photos, Xcode
or Settings.

Cleaner runs on request. It compares local application identifiers,
signatures, installation paths, Homebrew receipts and file metadata. App
Coverage shows the inventory for this scan in memory. For supported Electron
apps, Cleaner checks signed product information, the presence of profile
markers and the names and metadata of generated cache entries. It does not
read the contents of preferences, cookies, logs or cached web pages. It
checks executable paths for background helpers. For developer caches it also
checks whether known runtimes have a file open inside the cache. For Claude
scratch files it reads the IDs of open Claude Code chats, the dates of
transcripts and which scratch files your processes have open. It does not
read transcripts. For temporary folders it checks which files in `/tmp` your
processes have open. The optional project scan checks the chosen folder and its
direct children. It checks for a package.json file and compares build tools’
working directories and open cache paths with the projects. It does not read
command arguments, source code, log contents or package manifests.
Uninstaller lists local apps and measures bundle sizes when requested.
Scanning and cancelling delete nothing.

After a scan, Cleaner looks for large iMovie and Final Cut Pro libraries,
virtual machines, Docker’s disk image, simulator systems, the Android SDK and
emulators, the pnpm store, Xcode archives and device backups. It reads names
and sizes only. For simulator systems it also reads Xcode’s list of them and the
name of each simulator, to show which are in use. Video library sizes come from Spotlight when
Upkeep has access. Otherwise Upkeep opens a video library only after you
choose **Measure**, and macOS may ask for your permission first.

Finder’s uninstall service reads the selected app URL from the service
pasteboard. A drag into Uninstaller likewise supplies the selected app URL.
Both open a review. For Homebrew apps, Upkeep reads the installed receipt to
describe removal actions and checks it again before uninstalling. Cleaner
exclusions save the app identifier or location you choose in local preferences
until you include it again.

All six personal file categories are off by default. Upkeep checks names
and metadata in Downloads or a local folder you choose. You can include one
level of subfolders. macOS may ask for access. A personal file scan skips app
discovery. Upkeep checks whether partial downloads are open and looks for
project markers to exclude source folders. Only **Duplicate files** reads
personal file contents. It compares same-size candidates locally with SHA-256
and discards the digests. Larger same-size groups require a separate action.
Choosing **Compare Copies** asks macOS Quick Look for thumbnails of those
two local files. Files and scan results are never uploaded by Upkeep.

Only confirmed operations create recovery receipts. For personal files,
receipts include the chosen folder path and identity and whether subfolders
were included. Recovery checks the original folder and parent before restoring
an item. An unlock applies to one folder and expires on deselection or rescan.

Preferences, source selections, exclusions, repository mappings, and duplicate
groups you marked **Not a Duplicate** use macOS UserDefaults. History records of
uninstalls include where the item was and where it went in the Trash, so it can be
put back. Each confirmed Cleaner or app removal saves a local receipt under
`~/Library/Application Support/Upkeep/TrashReceipts/`. Receipts include paths,
app identifiers, file identities and the outcome for each item. Cleaner deletes
files permanently, so its receipts are a record only. For an Electron
cache, the receipt also records the verified product, signing team and profile
folder identity so recovery can check the destination. Receipts also
identify matching data left behind during an uninstall. An interrupted move
can be checked against the same file identity in Trash. Diagnostics, update
history, and app backups are stored under
`~/Library/Application Support/Upkeep/`. Diagnostics retain up to 2,000 entries;
regular backups have a 5 GiB storage target with up to three per app and twenty
in total. Protected recovery copies can exceed these limits. Installing an Upkeep
update keeps the previous version in `Self Update Backup` in the same folder.

Upkeep caches results in `~/Library/Caches/` to speed up later checks. It reuses
developer inventory fingerprints and outdated package results for up to 30 minutes,
macOS update and installer lists for up to six hours, Mac App Store charts
and their listings for up to 15 minutes, and Docker's official image list for up
to a day. Publisher feeds and release details are reused for up to 30 minutes.
GitHub release metadata for checks of specific Mac archives is reused for up
to an hour to reduce requests against GitHub's hourly limit.
Upkeep reuses a compressed copy of Homebrew's public cask names, versions,
app targets, bundle identifiers, platform eligibility, update flags and
descriptions for up to six hours.

Upkeep can ask GitHub to confirm that an older cached release list is still current.
Upkeep compresses large publisher responses when this saves at least 10% of
their size. The cache targets 64 MiB. During cache writes, periodic cleanup
removes responses older than seven days and makes room by removing the oldest
responses first. These limits apply only to publisher responses. Downloaded Upkeep
updates are staged separately until installation. macOS may clear caches at any time.

Diagnostics redact common credential patterns, URL queries, and the home-directory
prefix before storage/export. Redaction cannot guarantee that every sensitive
value is removed. Review exported logs before sharing them. Exports include app
and macOS versions and may include installed application names and source hosts.
Nothing automatically uploads diagnostic exports to the project.

The Operations window keeps up to 100 recent operations in memory for the
current session. Each command log holds up to 32 KiB of output. Searching a log
does not put the search term on the shared macOS Find pasteboard. Review any
text you copy before sharing it, as automatic redaction can miss sensitive data.

## Automatic updates, uninstalls, and links

**Automatic updates** in Settings › General is off by default. When turned on,
Upkeep installs the updates you allowed after each scheduled check, using the
same sources and backups as a manual update. It waits while the Mac is on battery,
in Low Power Mode, offline, or on a metered network. The **Update Recommended**
button on a notification installs the same kind of updates, and opens the review
instead when an update would quit an app or ask for a password. `upkeep://` links
only open views or start a check; installing or removing always needs a click in
Upkeep.

When the `mas` tool is installed, App Store updates run `sudo mas update` in a
Terminal window, where macOS asks for your password; Upkeep never sees it.

Uninstalling moves apps to Trash or runs the package manager's own uninstall
command. The latter can run its own scripts and may require reinstalling the
package. Upkeep only requests moving the app data you selected and confirmed.
It skips uncertain matches, system locations, containers and shared folders.
History lets you put back individual items when they can be verified and the
original locations are free. Upkeep never empties Trash.

## Permissions and changes

macOS may request App Management access, notification permission, permission to
access Desktop, Documents or Downloads for a scan you choose, or permission to
control Terminal (used for Homebrew or `mas` commands that may need your password) or
Finder (used to move administrator-owned apps to the Trash), or authentication for
an operation. Grant only what you want to use. Homebrew, developer tooling,
and local-model checks are optional. Updates, uninstalls, package adoption,
restores, and cleanup can modify your applications or development environment; review the
operation before confirming it. Backups do not cover every package manager or
replace a system backup.

Removing Upkeep does not automatically remove its preferences, logs, history,
backups, or caches. Quit the app before removing its local data; deleting the
backup directory also removes Upkeep's ability to restore those versions.
