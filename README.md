# mac-update

A Mac that updates itself once a day with nobody at the keyboard: Homebrew formulae and casks, command-line tools, macOS updates that need no restart. It never calls `sudo` unattended, never opens a dialog, and tells a [TofsDevOps](https://github.com/morgunovtech/Tofs_DevOps_bot) heartbeat how the day went. Apps that come as an installer (`.pkg`) need root: an optional [root helper](#the-root-helper), which the owner installs once, runs the vendor's signed installer for the casks on its allowlist; without it they wait for a terminal.

One zsh script and a LaunchAgent; the helper is a second script and a LaunchDaemon. Needs macOS on Apple Silicon or Intel, [Homebrew](https://brew.sh), [topgrade](https://github.com/topgrade-rs/topgrade) and `jq` (ships with macOS). The helper also needs the system's own `/usr/bin/timeout`: macOS 27 has it, and where it is missing `sudo … install` refuses — a `timeout` from Homebrew does not count, since the helper runs nothing from there as root.

## Install

```bash
gh repo clone morgunovtech/mac-update ~/mac-update
```

```bash
~/mac-update/bin/mac-update install
```

`install` copies the script to `~/.local/bin/mac-update`, writes `~/Library/LaunchAgents/tech.morgunov.mac-update.plist` and loads it; when there is no `~/.config/topgrade.toml` it writes the starter one from `share/`. From then on a scheduled run pulls this checkout (when it is on `main` and clean) and takes a newer script from it, so a merged change reaches every Mac by itself on its next run.

| Command | What it does |
|---|---|
| `mac-update status` | the last run and what is waiting; whether the root helper is installed and what it did last |
| `mac-update` | the same run from a terminal, plus what needs Touch ID: casks with an installer — an app that updates itself and has fallen behind included — apps another account owns, the App Store (`mas`) |
| `mac-update install` / `uninstall` | set the schedule up / take it down |
| `sudo ~/mac-update/bin/mac-update-helper install` / `sudo ~/mac-update/bin/mac-update-helper uninstall` | set the [root helper](#the-root-helper) up / take it down — the owner's own step, in his terminal |
| `mac-update drill` | sends the bot a report of a failed run, to see what it shows; `mac-update resend` puts the real one back |

## What a run does

launchd calls `mac-update --scheduled` every hour at :07 and on wake. The script does one full run a day — up to three tries while a step keeps failing — and leaves at once on every other call. On battery below 30 % it waits for the charger.

| What | Who updates it | Without the owner |
|---|---|---|
| Homebrew formulae and whatever else `~/.config/topgrade.toml` lists | `topgrade` | yes |
| Homebrew casks | `brew upgrade --cask`, skipping an app that is open (next day). They go in one command; when it fails, Homebrew's list says which apps did not make it, and only those are reported | yes |
| Homebrew casks of apps that update themselves | the app; Homebrew steps in when the version on disk is behind the cask and the app is closed. It is left to its own updater, and listed in `mac-update status`, while it is open — in any run — and, unattended, where replacing it needs Touch ID | yes |
| Homebrew casks with an installer (`.pkg`) whose app updates itself (Garmin Express, Tailscale, Zoom) | **With the root helper**, for a cask on its allowlist: the helper, in the first scheduled run that finds the app behind and closed — as for any other app that updates itself. An open app is left to its own updater. **Without it:** the app, for the first 5 days it is behind; then `mac-update` in a terminal, which upgrades it at once unless the app is open. Open is asked of the app found by bundle id and of any `.app` the cask's `uninstall` deletes straight from an Applications folder (a helper app elsewhere, which launchd keeps running, is not the app the owner has open); a cask that names no app cannot be asked and, from a terminal, is upgraded. Homebrew does not see these by itself: the run asks for its greedy list (`brew outdated --cask --greedy-auto-updates`) and, since that goes by the version recorded at install, reads the version on disk of the app whose bundle id the cask names as the one to quit — at the cask's version or past it, the cask is not behind. Where that cannot be read, Homebrew's record stands | with the helper: yes, once the app is closed — after 5 days behind and still open it is reported, with the name of the open app, and all it asks is to close it. Without: no — listed in `mac-update status` from the first day, reported as waiting — without the «alive» mark — after 5 days behind. The days are counted anew once the version on disk has changed, and a failed upgrade from a terminal does not reset them |
| Apps installed by hand that Homebrew also has | taken under Homebrew as they stand (`brew install --cask --adopt`: the app on disk is not touched). The cask is looked up in Homebrew's list of every cask by the app's file name and bundle id, whatever the cask is called. Of several casks that name one app the first that Homebrew can adopt is taken — never a channel (`name@beta`), never an installer that merely removes the app — and when it fails no other is tried. An app named by an installed cask that is an installer is taken to be what that installer put there and is passed by (a line in the log, none in status). App Store and Setapp apps and casks with an installer are left alone, and so is an app that sits under another name or folder than the cask keeps it; a failed takeover (an older version of an app that does not update itself) is tried again in 7 days. What was found and not taken over is listed in `mac-update status` | yes |
| Casks pinned in Homebrew (`brew pin --cask`) | nobody: they stay at their version, in a run from a terminal too. `mac-update status` names them while they are behind; they are no warning | no |
| Other casks with a `.pkg` installer | with the root helper, for a cask on its allowlist: the helper, once the app is closed (an open app waits and is named in `mac-update status`). Otherwise `mac-update` in a terminal — the installer needs Touch ID | with the helper: yes. Without: no — reported as waiting, brought up after 7 days |
| Apps owned by another account (root, a user deleted long ago), and casks whose `uninstall` deletes a file that is on disk (Proton Mail's own uninstaller) | `mac-update` in a terminal — replacing them needs Touch ID: Homebrew deletes such files with `sudo` whoever owns them | no: reported as waiting, brought up after 7 days |
| Apps with their own updater | the app; silent updates are switched on in every app that carries Sparkle and has no choice made | yes, on the app's next restart |
| Setapp apps | Setapp, once the app is closed. A menu-bar app is never closed (Swish starts at login), so its update would wait for ever: when Setapp's log says an app waits only because it is running, `mac-update` asks it to quit, has Setapp's own agent update it (`SetappAgent --mcp-stdio`) and opens it again, whatever came of the update. An app that a run did not live to open again, or that closed late, is opened by the next hourly call. Only an app that lives in the menu bar and has no window — another desktop, minimised and hidden included — is closed; any other stays the owner's to close and is named in `mac-update status` | yes |
| App Store apps | the App Store; `mas` needs root, so it runs only from a terminal | yes |
| macOS updates that need no restart | `softwareupdate --install` | yes |
| macOS updates that restart the Mac | macOS itself, if it finds a night to do it; otherwise the owner: a restart needs the password | not to be counted on: listed in `mac-update status` from the first day, brought up — without the «alive» mark — after 2 days |

A scheduled run sets `HOMEBREW_NO_SUDO`: Homebrew falls back to `sudo` when it cannot change an app, and unattended that is a password dialog.

## The root helper

Optional. A vendor's installer (`.pkg`) runs as root, and Homebrew refuses to run as root itself, so unattended such a cask can only wait. The helper is the one step done as root: a LaunchDaemon that runs the installer of a cask on its allowlist. There is no change to `sudoers` and no passwordless `sudo`.

```bash
sudo ~/mac-update/bin/mac-update-helper install
```

The owner runs it himself, in his terminal; no scheduled run and no agent ever does. It copies the script to `/Library/PrivilegedHelperTools/tech.morgunov.mac-update-helper` and the allowlist to `/var/db/tech.morgunov.mac-update-helper/allowlist` — both root's, nothing the helper runs or reads as policy is writable by the account — writes `/Library/LaunchDaemons/tech.morgunov.mac-update-helper.plist` and loads it. Then it looks at the socket launchd made: when that is not the installing account's alone (mode 600), the daemon is switched off again and the command fails. It prints every cask it will serve with its Team ID and the date its packages are held to, and names any cask it does not serve yet. Safe to run twice: an unchanged daemon is not reloaded. Run it again after a pull that changed the helper or the allowlist — `mac-update status` says when the installed one is not the one in the checkout; read what changed first, that script becomes root's. To take it all down (the log stays):

```bash
sudo ~/mac-update/bin/mac-update-helper uninstall
```

Like `install`, it refuses while the helper is installing a package: run it again in a few minutes.

**What it does.** launchd listens on `/var/run/tech.morgunov.mac-update-helper.sock`, which belongs to the account that installed the helper (mode 600), and starts the helper as root for each connection. A request is one line — `v1 <cask> <bytes>` — followed by the package itself. When the helper has verified the package it says `ready` and waits for one word, `go` or `stop` — `mac-update` uses that moment to look once more whether the app has been opened; without `go` nothing is installed. Its answer is one line. There is no path, command or option to give: the bytes land in a folder only root can read, and that copy is what is checked and then installed, so nothing can be swapped in between. It installs a package only when all of this holds:

- the cask is in the allowlist;
- Gatekeeper is switched on (`spctl --status`) and accepts the copy as a notarized Developer ID installer (`spctl --assess --type install`);
- its signature is valid (`pkgutil --check-signature`), and both tools name the Team ID the allowlist pins for that cask;
- its signature's timestamp is later than the date the helper keeps for the cask. That date is the signing time of the newest package the helper itself installed, or of the installer Homebrew keeps in its Caskroom, read when `sudo … install` runs. So a package is run once — asked for again, or signed at the very second on record, it is not run, and the helper says so — and nothing older than that date is installed. Once holds whatever came of the installer: the date goes on record before the installer starts, so a package whose installer failed or ran out of time is not run a second time either — that version is upgraded from a terminal. The date does not follow an app that updates itself, or an upgrade from a terminal, until `sudo … install` runs again: a release between that date and the version on disk would still be taken. A cask Homebrew keeps no installer of has no date and is not served: upgrade it once from a terminal (`brew reinstall --cask NAME` when it is current), then run `sudo … install` again (`mac-update status` names such a cask);
- the date this package sets was written down before the installer started;
- no other package is being installed.

Anything else is refused, written to `/Library/Logs/tech.morgunov.mac-update-helper.log`, and counted as a failed step of the run. The log is opened by name as root, so the helper writes it only while `/Library/Logs` belongs to root and is closed to everybody else, and never through a link; `sudo … install` refuses otherwise. A version the helper did not install is not sent to it again the same day.

**The allowlist** is `share/helper-allowlist`: a cask and the Team ID its installer must be signed with. The IDs were read from the vendors' installers, not from the installed apps:

| Cask | Team ID | Vendor, as its certificate names it |
|---|---|---|
| `garmin-express` | `72ES32VZUA` | Garmin International |
| `amneziavpn` | `X7UJ388FXK` | Privacy Technologies OU |
| `engine-dj` | `XV2563R65Q` | inMusic LLC |
| `tailscale-app` | `W5364U7YZB` | Tailscale Inc. |
| `zoom` | `BJ4HAAB9B3` | Zoom Communications, Inc. |

To add a cask: read the ID from its installer (`pkgutil --check-signature <file>.pkg`, the bracket after «Developer ID Installer»), add the line, merge, pull, and run `sudo … install` again.

**What the owner trusts by installing it.** Whatever runs under his account can make the helper install, once each, a notarized package of one of these vendors signed after the date kept for the cask — any package of that vendor, not only the app's, and not only the newest. The helper itself does nothing else as root; the vendor's install scripts do run as root, told the owner's account name and home folder as under Homebrew's `sudo` (some of them clean up under the home folder). He also trusts the checkout at the moment he runs `sudo … install` (that script becomes the helper), and Apple's `spctl`, `pkgutil` and `installer`, which read the package as root.

**Which casks go to it.** Only in a scheduled run — from a terminal `brew upgrade` asks for Touch ID as before. The cask must be in the allowlist, and installing it must be no more than running one `.pkg`: no options to the installer, no script of the cask's own (closing an app by name afterwards, as Zoom's cask does, is done by `mac-update` under the account), and nothing else for Homebrew to put in place — a cask that also links a command or copies an app stays with Homebrew. It must be known which app is the cask's — from the cask, or from the package's receipt — that app must be found in an Applications folder, and it must be closed: an app found open is not replaced. It is asked three times — when the run sorts the casks, right before the package is sent, and once more when the helper has verified the package and is about to run the installer; an app opened before that makes the cask wait, and nothing is installed. What nobody can prevent is an app opened while the installer itself is running: it is replaced under the open app, as it would be under `brew upgrade`. The installer is fetched by Homebrew (`brew fetch --cask`, which checks the download against the cask's checksum where the cask has one) and, when it sits in a disk image, taken out of it. It runs over the installed version, as the vendor's own updater would; the `uninstall` steps Homebrew runs before an upgrade are not run. Afterwards the app is looked at, whatever the helper answered: one that is gone, still at the old version, or at a version that cannot be compared and did not change, makes the step fail and nothing is recorded. Where the helper gave no «ok» — its answer was lost, or the installer failed after it had replaced the app — and the app is at the cask's version, the step still counts as failed and Homebrew's record is set to that version. Where the two versions cannot be compared, a readable version on disk that changed since the package was sent counts as that; what was on disk is noted before the installer starts and kept until the helper has answered, so a run cut short is made good by the next one.

**Homebrew's record.** Homebrew did not run the installer, so it would go on calling the cask outdated. Its record of a cask's version is the name of two folders in the Caskroom (`<cask>/<version>` and `<cask>/.metadata/<version>`) and a line in the receipt beside them; Homebrew renames them itself for an app that updated itself, except where the installer's file name carries the version. `mac-update` does the same under the account — no root, no second run of the installer — then asks `brew list --cask --versions` and, when that does not say the new version, puts the folders back. With the folders it rewrites what Homebrew's own code rewrites in the receipt: the version and the cask's current `uninstall` and `zap` steps, so a later `brew uninstall` removes this version's files. Where the record could not follow, the run that installed it counts that as a failed step, later runs — from a terminal too — try the record again and `mac-update status` lists the cask until it follows; the installer is not run again for that version. `brew reinstall --cask NAME` in a terminal sets the record right.

## Report to TofsDevOps

Optional. Create a heartbeat job in the bot (rhythm «раз в сутки») and put its address into `~/.config/mac-update/tofs-heartbeat-url`, mode 600. The address is a secret: it never goes into a repository. Every run posts three lines — packages, casks, macOS — and a fourth while an app from an installer has been behind for 5 days. A clean run marks the job alive; a run with a failed step, or with something that has waited for the owner past its limit, reports without the mark. The bot calls a job silent 25 % past its rhythm, so a Mac that stays off for more than 30 hours gets one note. Only an address of the TofsDevOps deployment is ever requested; no file — no report.

## Checks

```bash
zsh -n bin/mac-update && zsh -n bin/mac-update-helper
```

```bash
zsh tests/smoke.zsh
```

The smoke test runs the script in a throwaway home against stand-ins for `brew`, `topgrade`, `softwareupdate` and `curl`, and the root helper as the account that runs the test, under a throwaway root, with stand-ins for `spctl`, `pkgutil` and `installer`: nothing is updated or installed. It needs macOS, so CI (Linux) runs only the syntax check and the secret scan.

## What it creates outside the repo

| What | Where | How to remove |
|---|---|---|
| The script | each Mac, `~/.local/bin/mac-update` | `mac-update uninstall` |
| The LaunchAgent `tech.morgunov.mac-update` | each Mac, `~/Library/LaunchAgents/` and launchd | `mac-update uninstall` |
| Logs and state | each Mac, `~/Library/Logs/mac-update/`, `~/.local/state/mac-update/` | delete both folders |
| The starter `~/.config/topgrade.toml`, when there was none | each Mac | delete the file |
| Silent updates switched on in apps that carry Sparkle and had no choice made (`SUAutomaticallyUpdate`, and `SUEnableAutomaticChecks` where unset, in each app's preferences) | each Mac | `defaults delete <bundle id> SUAutomaticallyUpdate` for an app; `sparkle-seen` in the state folder lists every Sparkle app looked at, switched on or not |
| The heartbeat job and its address (a secret), when the report is on | the TofsDevOps bot; `~/.config/mac-update/tofs-heartbeat-url` | delete the job in the bot and the file |
| The root helper, when the owner installed it: the script, the LaunchDaemon `tech.morgunov.mac-update-helper`, its folder (allowlist, the account it answers to, the date of the last package per cask, a work folder), its socket | each Mac, `/Library/PrivilegedHelperTools/tech.morgunov.mac-update-helper`, `/Library/LaunchDaemons/tech.morgunov.mac-update-helper.plist`, `/var/db/tech.morgunov.mac-update-helper/`, `/var/run/tech.morgunov.mac-update-helper.sock` | `sudo ~/mac-update/bin/mac-update-helper uninstall` |
| The helper's log | each Mac, `/Library/Logs/tech.morgunov.mac-update-helper.log` | `sudo rm` the file |
| What the helper installed, per cask (in the state folder above) | each Mac, `~/.local/state/mac-update/helper/` | goes with the state folder |
| Homebrew's record of the apps it took over, and of the versions the helper installed | each Mac, `/opt/homebrew/Caskroom/` | `brew uninstall --cask NAME` removes the app too; nothing to do if the apps stay |

## Removing the project

1. `mac-update uninstall` on every Mac — and `sudo ~/mac-update/bin/mac-update-helper uninstall` where the helper is installed — then delete the folders and the job from the table above.
2. Delete the repository on GitHub and `~/mac-update`.
3. Remove the project from `~/PROJECTS.md` and `~/CLAUDE.md`, drop its entry from `land` in claude-kit, run `projects-map --update ~/PROJECTS.md`.
