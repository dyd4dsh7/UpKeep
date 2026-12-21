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

Examples include Apple App Store and Software Update services, developer Sparkle
feeds and Electron update servers, GitHub, Mozilla, Google's Chrome version
service (which receives only the platform and release channel), the Microsoft
Edge, JetBrains, Zoom, Slack, and 1Password release services (which receive only
a product code or platform), Microsoft AutoUpdate's public update manifests
(which receive an app ID and channel), Claude Desktop and Claude Code release
services, Homebrew,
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

For installed copies of Claude Desktop, Upkeep reads the local ShipIt update
request and the downloaded app's bundle ID and version. These details stay on
your Mac. Claude handles installation.

To show what each item is, Upkeep looks up a one-line description for the apps,
packages, and models it lists. Package names go to their registry (for example
npm, PyPI, RubyGems, crates.io, pub.dev, Packagist, Anaconda, NuGet, Docker Hub,
the Visual Studio Marketplace, and GitHub for GitHub CLI extensions and Go tools),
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

Preferences, source selections, exclusions, repository mappings, and duplicate
groups you marked **Not a Duplicate** use macOS UserDefaults. History records of
uninstalls include where the item was and where it went in the Trash, so it can be
put back. Diagnostics, update history, and app backups are stored under
`~/Library/Application Support/Upkeep/`. Diagnostics retain up to 2,000 entries;
regular backups have a 5 GiB storage target with up to three per app and twenty
in total. Protected recovery copies can exceed these limits. Installing an Upkeep
update keeps the previous version in `Self Update Backup` in the same folder.

Upkeep caches results in `~/Library/Caches/` to speed up later checks. It reuses
developer inventory fingerprints and outdated package results for up to 30 minutes,
macOS update and installer lists for up to six hours, publisher feeds and release
details for up to 30 minutes, and Docker's official image list for up to a day.
Upkeep reuses a compressed copy of Homebrew's public cask names, versions,
app names, update flags and descriptions for up to six hours.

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

Uninstalling moves apps to the Trash or runs the package manager's own uninstall
command. If you choose to remove an app's data too, only the `~/Library` folders
listed in the confirmation are moved to the Trash. Anything moved to the Trash can
be restored from the Trash or with **Put Back** in History; package-manager
uninstalls can't be undone that way, so reinstall the package instead.

## Permissions and changes

macOS may request App Management access, notification permission, permission to
control Terminal (used when a Homebrew or `mas` command needs your password) or
Finder (used to move administrator-owned apps to the Trash), or authentication for
an operation. Grant only what you want to use. Homebrew, developer tooling,
and local-model checks are optional. Updates, uninstalls, package adoption,
restores, and cleanup can modify your applications or development environment; review the
operation before confirming it. Backups do not cover every package manager or
replace a system backup.

Removing Upkeep does not automatically remove its preferences, logs, history,
backups, or caches. Quit the app before removing its local data; deleting the
backup directory also removes Upkeep's ability to restore those versions.
