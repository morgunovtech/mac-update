# mac-update

A Mac that updates itself once a day with nobody at the keyboard: Homebrew, casks, tools, macOS updates that need no restart; never sudo unattended; reports to a TofsDevOps heartbeat.

**Status:** in the author's own daily use since December 2026 · **License:** [MIT](LICENSE) · **Русская версия:** [README.ru.md](README.ru.md)

One zsh script and a LaunchAgent. An unattended run never calls `sudo`, never opens a dialog and leaves an app you have open alone: whatever needs you is listed as waiting. The one exception is a Setapp app that lives in the menu bar and has no window: it is closed for its update and opened again. Apps that come as an installer (`.pkg`) need root, so they wait for a terminal — or for the optional [root helper](docs/how-it-works.md#the-root-helper), which you install once and which runs only the signed installers on its allowlist.

## What you need

- macOS. The author runs it on Apple Silicon and macOS 27; on Intel it looks for Homebrew in `/usr/local`, which nobody has tried yet.
- [Homebrew](https://brew.sh), [topgrade](https://github.com/topgrade-rs/topgrade) and `jq` (ships with macOS).
- The `timeout` command. macOS 27 has it; elsewhere `brew install coreutils`. The root helper takes only the system's own `/usr/bin/timeout` and refuses to install without it.

## Install

```bash
git clone https://github.com/morgunovtech/mac-update.git ~/mac-update
```

```bash
~/mac-update/bin/mac-update install
```

`install` copies the script to `~/.local/bin/mac-update`, writes `~/Library/LaunchAgents/tech.morgunov.mac-update.plist` and loads it. When there is no `~/.config/topgrade.toml` it writes the starter one from `share/`. The first run starts at once.

`~/.local/bin` has to be in your `PATH` for the commands below. If `mac-update` is not found:

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile
```

**You already have a `topgrade.toml`?** It is used as it is. In a scheduled run the steps that need a password (`system`, `mas`, `tailscale`, `macports`, `nix`) and `brew_cask` are switched off whatever it says, and `sudo` refuses, so any other step that wants it fails and is reported. Commands of your own in that file run as you wrote them.

**It updates itself from the checkout.** A scheduled run pulls `~/mac-update` (when it is on `main` and clean) and takes a newer script from it, so what is merged into this repository runs on your Mac the next day. To decide that yourself, clone your own fork, or keep the checkout on a branch of your own. The root helper never updates itself.

| Command | What it does |
|---|---|
| `mac-update status` | the last run and what is waiting; whether the root helper is installed and what it did last |
| `mac-update` | the same run from a terminal, plus what needs Touch ID: casks with an installer, apps another account owns, the App Store (`mas`) |
| `mac-update install` / `uninstall` | set the schedule up / take it down |
| `sudo ~/mac-update/bin/mac-update-helper install` / `… uninstall` | set the [root helper](docs/how-it-works.md#the-root-helper) up / take it down |
| `mac-update drill` | sends the bot a report of a run cut short, to see what it shows; `mac-update resend` puts the real one back |

## What a run does

launchd calls the script every hour at :07 and on wake. It does one full run a day, with up to three tries while a step keeps failing, and leaves at once on every other call. On battery below 30 % it waits for the charger.

| What | Without you |
|---|---|
| Homebrew formulae and whatever else `~/.config/topgrade.toml` lists | yes |
| Homebrew casks | yes, once the app is closed |
| Apps installed by hand that Homebrew also has | taken under Homebrew as they stand, then updated with the rest |
| Apps with their own updater (Sparkle) | yes: silent updates are switched on where you had made no choice |
| Setapp apps | yes; a menu-bar app is closed for the update and opened again |
| Casks with a `.pkg` installer | with the root helper; otherwise `mac-update` in a terminal |
| Apps owned by another account | no: Touch ID, in a terminal |
| macOS updates that need no restart | yes |
| macOS updates that restart the Mac | no: you are reminded after 2 days |

Every rule and exception, and what exactly the root helper does and trusts: [docs/how-it-works.md](docs/how-it-works.md).

## Report to TofsDevOps

Optional. [TofsDevOps](https://github.com/morgunovtech/Tofs_DevOps_bot) is a monitoring bot for Telegram that you host yourself. Create a heartbeat job in it with a daily rhythm and put its address, `https://<your bot>/api/heartbeat/<token>/<job>`, into `~/.config/mac-update/tofs-heartbeat-url`, mode 600. The address is a secret: it never goes into a repository. Nothing that is not an https address of this shape is requested; no file, no report.

Every run posts three lines — packages, casks, macOS — and a fourth while an app from an installer has been behind for 5 days. A run that reached its end marks the job alive, even when one of its steps failed: the report names the step, the next run tries it again, and nobody is called for it. A warning is only what waits for you past its limit (Touch ID, an app to close, a restart), an app whose installer the helper ran in vain, or a run that was cut short — that one comes without the mark. The report also tells the bot to wait three days (`"patience"`, TofsDevOps 4.4.0 and later) before it calls the Mac silent, so a laptop shut for a weekend is not news.

The report and the reasons in `mac-update status` are in English. For Russian:

```bash
mkdir -p ~/.config/mac-update && echo ru > ~/.config/mac-update/lang
```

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
| Logs and state, the `sudo` that refuses among them | each Mac, `~/Library/Logs/mac-update/`, `~/.local/state/mac-update/` | delete both folders |
| The starter `~/.config/topgrade.toml`, when there was none | each Mac | delete the file |
| Silent updates switched on in apps that carry Sparkle and had no choice made (`SUAutomaticallyUpdate`, and `SUEnableAutomaticChecks` where unset, in each app's preferences) | each Mac | `defaults delete <bundle id> SUAutomaticallyUpdate` for an app; `sparkle-seen` in the state folder lists every Sparkle app looked at, switched on or not |
| The language of the reports | each Mac, `~/.config/mac-update/lang` | delete the file |
| The heartbeat job and its address (a secret), when the report is on | the TofsDevOps bot; `~/.config/mac-update/tofs-heartbeat-url` | delete the job in the bot and the file |
| The root helper, when you installed it: the script, the LaunchDaemon `tech.morgunov.mac-update-helper`, its folder (allowlist, the account it answers to, the date of the last package per cask, a work folder), its socket | each Mac, `/Library/PrivilegedHelperTools/tech.morgunov.mac-update-helper`, `/Library/LaunchDaemons/tech.morgunov.mac-update-helper.plist`, `/var/db/tech.morgunov.mac-update-helper/`, `/var/run/tech.morgunov.mac-update-helper.sock` | `sudo ~/mac-update/bin/mac-update-helper uninstall` |
| The helper's log | each Mac, `/Library/Logs/tech.morgunov.mac-update-helper.log` | `sudo rm` the file |
| What the helper installed, per cask (in the state folder above) | each Mac, `~/.local/state/mac-update/helper/` | goes with the state folder |
| Homebrew's record of the apps it took over, and of the versions the helper installed | each Mac, `/opt/homebrew/Caskroom/` | `brew uninstall --cask NAME` removes the app too; nothing to do if the apps stay |
| SonarQube Cloud: the project `morgunovtech_mac-update` (automatic analysis, no token here) and its GitHub App on this repository | sonarcloud.io; GitHub → Settings → Applications | delete the project on sonarcloud.io, remove the repository from the app's installation |

`mac-update uninstall` on every Mac — and `sudo ~/mac-update/bin/mac-update-helper uninstall` where the helper is installed — then the folders and the job from the table, then `~/mac-update` itself.

---
Built by [Semyon Morgunov](https://s.morgunov.tech) with Claude Code as pair programmer.
