# mac-update

A Mac that updates itself once a day with nobody at the keyboard: Homebrew formulae and casks, command-line tools, macOS updates that need no restart. It never calls `sudo` unattended, never opens a dialog, and tells a [TofsDevOps](https://github.com/morgunovtech/Tofs_DevOps_bot) heartbeat how the day went.

One zsh script and a LaunchAgent. Needs macOS on Apple Silicon or Intel, [Homebrew](https://brew.sh), [topgrade](https://github.com/topgrade-rs/topgrade) and `jq` (ships with macOS).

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
| `mac-update status` | the last run and what is waiting |
| `mac-update` | the same run from a terminal, plus what needs Touch ID: casks with an installer — an app that updates itself and has fallen behind included — apps another account owns, the App Store (`mas`) |
| `mac-update install` / `uninstall` | set the schedule up / take it down |
| `mac-update drill` | sends the bot a report of a failed run, to see what it shows; `mac-update resend` puts the real one back |

## What a run does

launchd calls `mac-update --scheduled` every hour at :07 and on wake. The script does one full run a day — up to three tries while a step keeps failing — and leaves at once on every other call. On battery below 30 % it waits for the charger.

| What | Who updates it | Without the owner |
|---|---|---|
| Homebrew formulae and whatever else `~/.config/topgrade.toml` lists | `topgrade` | yes |
| Homebrew casks | `brew upgrade --cask`, skipping an app that is open (next day) | yes |
| Homebrew casks of apps that update themselves | the app; Homebrew steps in when the version on disk is behind the cask and the app is closed. It is left to its own updater, and listed in `mac-update status`, while it is open — in any run — and, unattended, where replacing it needs Touch ID | yes |
| Homebrew casks with an installer (`.pkg`) whose app updates itself (Garmin Express, Tailscale, Zoom) | the app, for the first 5 days it is behind; then `mac-update` in a terminal, which upgrades it at once unless the app is open (asked of the app found by bundle id and of any `.app` the cask's `uninstall` deletes; a cask that names no app cannot be asked and is upgraded). Homebrew does not see these by itself: the run asks for its greedy list (`brew outdated --cask --greedy-auto-updates`) and, since that goes by the version recorded at install, reads the version on disk of the app whose bundle id the cask names as the one to quit — at the cask's version or past it, the cask is not behind. Where that cannot be read, Homebrew's record stands | no: listed in `mac-update status` from the first day, reported as waiting — without the «alive» mark — after 5 days behind; the days are counted anew once the version on disk has changed, and a failed upgrade from a terminal does not reset them |
| Apps installed by hand that Homebrew also has | taken under Homebrew as they stand (`brew install --cask --adopt`: the app on disk is not touched). The cask is looked up in Homebrew's list of every cask by the app's file name and bundle id, whatever the cask is called. Of several casks that name one app the first that Homebrew can adopt is taken — never a channel (`name@beta`), never an installer that merely removes the app — and when it fails no other is tried. An app named by an installed cask that is an installer is taken to be what that installer put there and is passed by (a line in the log, none in status). App Store and Setapp apps and casks with an installer are left alone, and so is an app that sits under another name or folder than the cask keeps it; a failed takeover (an older version of an app that does not update itself) is tried again in 7 days. What was found and not taken over is listed in `mac-update status` | yes |
| Casks with a `.pkg` installer, and apps owned by another account (root, a user deleted long ago) | `mac-update` in a terminal — replacing them needs Touch ID | no: reported as waiting, brought up after 7 days |
| Apps with their own updater | the app; silent updates are switched on in every app that carries Sparkle and has no choice made | yes, on the app's next restart |
| App Store apps | the App Store; `mas` needs root, so it runs only from a terminal | yes |
| macOS updates that need no restart | `softwareupdate --install` | yes |
| macOS updates that restart the Mac | macOS itself, at night on power | yes, when the Mac sleeps on power; brought up after 14 days |

A scheduled run sets `HOMEBREW_NO_SUDO`: Homebrew falls back to `sudo` when it cannot change an app, and unattended that is a password dialog.

## Report to TofsDevOps

Optional. Create a heartbeat job in the bot (rhythm «раз в сутки») and put its address into `~/.config/mac-update/tofs-heartbeat-url`, mode 600. The address is a secret: it never goes into a repository. Every run posts three lines — packages, casks, macOS — and a fourth while an app from an installer has been behind for 5 days. A clean run marks the job alive; a run with a failed step, or with something that has waited for the owner past its limit, reports without the mark. The bot calls a job silent 25 % past its rhythm, so a Mac that stays off for more than 30 hours gets one note. Only an address of the TofsDevOps deployment is ever requested; no file — no report.

## Checks

```bash
zsh -n bin/mac-update
```

```bash
zsh tests/smoke.zsh
```

The smoke test runs the script in a throwaway home against stand-ins for `brew`, `topgrade`, `softwareupdate` and `curl`; it needs macOS, so CI (Linux) runs only the syntax check and the secret scan.

## What it creates outside the repo

| What | Where | How to remove |
|---|---|---|
| The script | each Mac, `~/.local/bin/mac-update` | `mac-update uninstall` |
| The LaunchAgent `tech.morgunov.mac-update` | each Mac, `~/Library/LaunchAgents/` and launchd | `mac-update uninstall` |
| Logs and state | each Mac, `~/Library/Logs/mac-update/`, `~/.local/state/mac-update/` | delete both folders |
| The starter `~/.config/topgrade.toml`, when there was none | each Mac | delete the file |
| The heartbeat job and its address (a secret), when the report is on | the TofsDevOps bot; `~/.config/mac-update/tofs-heartbeat-url` | delete the job in the bot and the file |
| Homebrew's record of the apps it took over | each Mac, `/opt/homebrew/Caskroom/` | `brew uninstall --cask NAME` removes the app too; nothing to do if the apps stay |

## Removing the project

1. `mac-update uninstall` on every Mac, then delete the folders and the job from the table above.
2. Delete the repository on GitHub and `~/mac-update`.
3. Remove the project from `~/PROJECTS.md` and `~/CLAUDE.md`, drop its entry from `land` in claude-kit, run `projects-map --update ~/PROJECTS.md`.
