# AppEnv

A native macOS app and CLI for selectable, persistent application environments.
Run Google Chrome, Visual Studio Code, and Codex concurrently with separate profile data.

## Build and open

AppEnv runs on macOS 14 or later. The default build includes FSKit and requires
the macOS 27 SDK or newer. For a profile-only build with Swift 5.10 or newer,
use `WITH_FSKIT=0 ./scripts/build.sh`. Both builds use the same AppEnv name,
bundle identifier, and environment registry.

```sh
./scripts/build.sh
open dist/AppEnv.app
```

The build creates `dist/AppEnv.app` with the CLI at `Contents/MacOS/appenv`,
plus a standalone copy at `dist/bin/appenv`. The CLI is signed before the enclosing
app bundle. After installation, run `/Applications/AppEnv.app/Contents/MacOS/appenv --help`.
Copy the app to your
Applications folder if desired. The default build is signed ad hoc for local use;
it is **not notarized or a distribution release**. Set `SIGN_IDENTITY` to a
Developer ID identity to sign a release candidate; notarization is a separate step.
Builds target the host architecture. The current artifact was tested on Apple silicon.

Run `bash scripts/release.sh` to build a local DMG (app and optional CLI), an app ZIP,
and SHA-256 checksums in `dist/releases`. The script verifies the disk image and
the extracted app signature. These packages are not notarized automatically.

## Desktop use

When an installed app updates, opening it shows the old and new versions. Choose
**Back Up and Open** to duplicate the stopped environment and then launch the update.
All apps in that environment must be stopped first. Backups appear as separate
environments named `Work Backup`, `Work Backup 2`, etc. Copy failures prevent launch;
successful backups remain available even if launch fails. Backups preserve profile
data, not the previous app executable. **Open Without Backup** is an explicit override.

Closing the AppEnv window keeps its menu bar controls running and hides its Dock
icon. Choose **Show AppEnv** from the menu bar to reopen the window and restore
the Dock icon. **Quit AppEnv** exits the manager.

1. Create an environment, such as Work or Personal.
2. Choose apps using **Add App → Browse for Apps…**. The file picker
   supports multiple selections and **Shift-Command-G** to enter a path. You can
   also drag `.app` files from Finder into the app list or onto any environment
   in the sidebar. Targets highlight while you hover. Drag an existing app's icon
   onto another environment to add it there with a separate profile; this does
   not copy its profile data or move the installed application.
   Both paths detect the adapter for each app. Chrome, VS Code and Codex use
   built-in adapters. Other compatible signed apps use the experimental generic
   adapter. Adding one automatically enables **Private HOME** for the entire
   environment. If it is off, stop running apps first. Failed additions leave
   the selection and setting unchanged.
3. Click Open. Switch environments and open the same app again to get a separate instance.
4. Open again to focus the existing instance. Stop quits only the tracked instance.

The environment menu supports rename, stopped-profile duplication, ZIP export,
Reveal in Finder, and deletion to Trash. App menus offer an explicit force-stop
action and approval for using a profile with a changed application version.
The menu-bar item provides quick launch/focus and stop actions. Quitting AppEnv
leaves launched applications running; reopening AppEnv recovers their state.

## CLI

```sh
dist/bin/appenv create Work
dist/bin/appenv create Personal
dist/bin/appenv run --env Work --app chrome
dist/bin/appenv run --env Personal --app chrome
dist/bin/appenv run --env Work --app vscode
dist/bin/appenv run --env Work --app codex
dist/bin/appenv list --json
dist/bin/appenv stop Work
dist/bin/appenv duplicate Work 'Work Backup'
dist/bin/appenv export 'Work Backup' "$HOME/Desktop/Work-Backup.zip"
```

`run` adds an installed supported app automatically if necessary. For a custom location:

```sh
dist/bin/appenv add --env Work --app vscode --path '/path/Visual Studio Code.app'
```

For a shell-local default, use `export APPENV=Work`, then `appenv run --app chrome`.
This affects only AppEnv commands, not unrelated Finder or shell launches.
Use `appenv --help` for rename, delete, force-stop, and version-change options.

## Storage and runtime

- Default root: `~/Library/Application Support/AppEnv`.
- `APPENV_HOME` overrides the root for development or portable setups.
- `registry.json` stores versioned metadata and launch receipts, written atomically.
- Profiles live under `environments/<UUID>/apps/<bundle-id>/`.
- A nonblocking filesystem lock coordinates GUI and CLI operations. A busy client
  receives a retry message rather than queuing destructive operations.
- PID, launch timestamp, executable path, bundle identity, and exact profile arguments
  identify managed processes and recover missing launch receipts.
- App bundles remain unchanged; publisher code signatures are validated before launch.
- Built-in adapter readiness requires a live registered application, matching profile arguments, and
  app-specific profile files. It does not attest to account authentication or network health.
- VS Code and Codex use deterministic private symlinks in `/tmp/appenv-<uid>/` to keep
  Unix-domain socket paths below macOS's limit. Persistent files remain in the storage
  root. Aliases are recreated after reboot; dangling aliases contain no profile data.
- VS Code portable installations are rejected because portable mode overrides the
  configured profile directories.

The initial design's SQLite database and resident coordinator were simplified to
an atomic JSON registry plus cross-process locking for this small local MVP. UI and
CLI share the same Swift library. A resident service is not needed for persistence.

## Codex profiles

Choose **Add App → Codex**, browse to the installed app, or run `appenv run --env Work --app codex`.
AppEnv recognizes official `Codex.app` and newer `ChatGPT.app` installations with the
`com.openai.codex` bundle identity and OpenAI's publisher signature. The older native
ChatGPT app with a different bundle identity is not supported by this adapter.

Each environment has two separate persistent directories:

- `codex-home/`: local Codex configuration, sessions, backend state, and file-based credentials.
- `user-data/`: desktop UI settings, cookies, and Electron storage.

AppEnv sets both `CODEX_HOME` and `CODEX_ELECTRON_USER_DATA_PATH`, plus the matching
`--user-data-dir` argument. It does not copy your default Codex configuration, chats,
or credentials. Fresh environments start signed out; sign in within each environment.
Recovered process ownership must match both environment variables and the argument.
Stop also terminates matching app-bundled background helpers after the main process
quits. Other profiles and the original Codex app are excluded. Duplication and export
omit transient IPC sockets and pipes, which cannot be backed up as ordinary files.

Verified with installed Codex version **26.1013.40934** on Apple silicon, including two
concurrent managed profiles alongside an existing Codex session. These desktop launch
overrides were verified against that installed build; future versions may change them.
The existing version-change confirmation applies. Authentication status was verified
as signed out using the bundled CLI; an authenticated workflow and UI inspection were
not tested (Codex blocks computer-use access to its own UI). Cloud accounts, macOS
Keychain, permissions, external repositories, and some diagnostics/system services
remain outside the native-profile isolation boundary.

## Isolation boundary and current scope

Native profiles separate supported application data; they are **not a security sandbox**.
The macOS user, Keychain, TCC permissions, filesystem access, network, and some vendor
services remain shared. Signing into the same cloud account can synchronize data
across profiles. Documents opened by apps remain in their original locations.
AppEnv does not promise independent Keychain credentials or independent app versions.

Chrome, VS Code and Codex have dedicated adapters. The generic adapter is
experimental. Per-instance network policy, import UI, automatic relaunch and
URL/file routing remain outside the scope of native profiles.
ZIP exports are backups for manual recovery;
they may contain signed-in sessions and should be kept private. Stop apps before
copying/exporting profiles, and back up before permitting version changes. Force stop
can lose unsaved work. Exported sessions may depend on the original user's Keychain.

## Private directories and signed apps

Adding a generic app enables **Private HOME** automatically, including from
the CLI. You can disable it after stopping all apps. This preserves the directory
on disk. Re-enable it before launching existing generic apps.

```sh
appenv probe /Applications/VLC.app
appenv add --env Work --app generic --path /Applications/VLC.app
appenv run --env Work --app org.videolan.vlc
appenv stop Work --app org.videolan.vlc
```

All apps in one environment receive the same private `Home/` with `TMPDIR`
and XDG config, cache, data, state and runtime paths. Built-in profile flags
still apply. Duplicate, version backup and ZIP staging try Darwin `clonefile`
for regular files and copy when cloning is unsupported or across volumes.
Copies retain the private-home setting. Keep archives private.

**Generic apps may change your real data.** On macOS 27.3 a Swift test process
received the variables while `NSHomeDirectory()` and `NSTemporaryDirectory()`
returned other paths. Preferences, Keychain and external files can remain shared.
The generic adapter
pins bundle ID and signing team, checks the signature, rejects App Sandbox and
declared single-instance apps, and checks the launched process's HOME and
environment ID. This verifies process identity only. Older AppEnv builds cannot
decode generic bindings. Quit older managers before using a new registry.

## Seatbelt experiment

```sh
appenv sandbox Work -- /bin/sh -c 'echo example > "$HOME/example"'
```

The command runs in the stopped environment's private Home with a small
environment and the registry lock held. Use short foreground commands only.
This test invokes the deprecated system `sandbox-exec` and fails if unavailable.
It restricts direct file writes to Home and /dev/null and denies direct reads
of other AppEnv storage. Network, most host reads, IPC and inherited descriptors
remain available. Do not use this experiment for untrusted programs. Desktop
launches do not use this policy.

## Optional FSKit volume

`appenv snapshot Work "$HOME/Work.appenvfs"` creates an independent writable
copy of a stopped environment's private Home. Choose a new path outside AppEnv
storage. The copy excludes the separate built-in `apps/` profiles. APFS supplies
copy-on-write where supported. Changes to the volume stay in the snapshot.

The default `dist/AppEnv.app` includes a macOS 26+ path-resource extension and a macOS 27+
mount client. Deployment requires authorized signing for the FSKit module
and mount client, applicable provisioning profiles and enabling the file
system extension in System Settings. Ad hoc signatures are for build checks.
Build with matching Developer ID profiles for the host (`im.bots.appenv`,
FSKit Mounter) and extension (`im.bots.appenv.fs`, FSKit Module).

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
HOST_PROFILE="$HOME/Downloads/AppEnv_Mounter_Developer_ID.provisionprofile" \
FS_PROFILE="$HOME/Downloads/AppEnv_Module_Developer_ID.provisionprofile" \
bash scripts/build.sh
```

Install and launch the signed app. Enable AppEnvFS in System Settings →
General → Login Items & Extensions → File System Extensions. Choose
Mount Snapshot in AppEnv or run the installed app's
`Contents/MacOS/appenv-mount` with the absolute snapshot path. The launcher
uses the signed host's `--mount` command. Eject the volume in Finder before
moving the snapshot.

This experimental volume handles regular files and directories on a
case-insensitive backing store. It excludes links, special files and extended
attributes. Use disposable copies only. It does not remap absolute paths in
other processes. Run `bash scripts/FSKitMountSmoke.sh` on macOS 27+ with the
installed extension enabled to verify deletion through a disposable mount and
after remounting. Test basic operations without mounting on macOS 26+ with

```sh
swiftc -parse-as-library -target "$(uname -m)-apple-macos26.0" \
  AppEnvFS/Volume.swift scripts/FSKitSmoke.swift -o .build/FSKitSmoke
.build/FSKitSmoke
```

## macOS virtual machines

On Apple silicon, open **Virtual Machines** from the AppEnv sidebar or menu bar.
Use the signed app built by `scripts/build.sh`, which gives both the GUI and CLI
the virtualization entitlement.

1. Choose **New VM**, enter a name, and choose a storage location. The default
   is `~/Virtual Machines/<name>.vm`. Creation reserves an empty folder.
2. Choose **Install macOS → Download Latest from Apple**. AppEnv checks
   which macOS release Apple supports on this Mac and shows the version,
   build, and download size when available. Choose **Download & Install**
   to fetch and verify the image and begin installation automatically.
   You can cancel during the download. Keep AppEnv open during installation.
   AppEnv removes the temporary IPSW after completion, cancellation, or error.
   To use an existing image, choose **Install macOS → Choose Local IPSW**.
   Allow space for the download and guest data. The sparse `Disk.img` can
   grow to 64 GiB.
3. Choose **Start** to boot the guest and complete macOS setup. **Show** brings
   the guest window forward. **Stop** requests shutdown. If necessary, respond
   to prompts inside the guest. Wait for **Stopped** before quitting AppEnv.

**Open Existing** adds an AppEnv VM folder, including one created with the CLI.
**Remove from List** forgets the path and preserves the files. If installation
fails, retry in the empty folder. If the folder contains partial files, inspect
it using **Show in Finder** and choose a fresh location.

The equivalent CLI commands require a new directory for installation.

```sh
dist/bin/appenv vm-install "$HOME/Work.vm" /path/to/restore.ipsw
dist/bin/appenv vm-run "$HOME/Work.vm"
```

The VM uses NAT networking, a virtual display and native keyboard and mouse
devices. Closing the window requests guest shutdown. Finish setup and install
apps inside the guest. VM directories are independent of the profile registry
and its backup/delete commands. This backend presents the entire guest desktop.
It does not integrate individual guest windows.

## Verification

```sh
swift test
python3 scripts/integration.py --cli dist/bin/appenv --run-apps
python3 scripts/integration.py --cli dist/bin/appenv --run-apps --apps codex
```

The integration test intentionally opens temporary Chrome and VS Code windows in a
logged-in macOS desktop session. It verifies four independent processes, focus reuse,
lost-receipt recovery, independent stop, restart persistence, protected running data,
duplication, and export. It stops its managed test instances and removes its profiles.
Both official apps must be installed in `/Applications` or `~/Applications`.
The optional Codex run checks separate desktop/backend state, credential non-inheritance,
two concurrent profiles, recovery, independent shutdown, restart, duplication, and export.

The socket-path regression is covered by unit tests. Tests also cover corrupted
registries, name collisions, independent copies, stale PIDs, publisher/app mismatch,
cross-client locking, invalid export destinations, target-specific app additions,
duplicate drops, and rejection of mixed valid/invalid selections without partial changes.
