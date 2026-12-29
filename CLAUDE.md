# CLAUDE.md

General rules for every project (branches and PRs, worktrees, no twins, repos in `~`, secrets) live in `~/CLAUDE.md`. This file holds only what is specific to this project.

## Commands

- Check: `zsh -n bin/mac-update`, `zsh -n bin/mac-update-helper`, `zsh tests/smoke.zsh` (macOS only). CI runs the first two and the secret scan; `land` runs the first and the last.
- State on this Mac: `mac-update status`; the day's log is in `~/Library/Logs/mac-update/`.
- A full run started by launchd, for a check: write `<today> 0 0` into `~/.local/state/mac-update/day`, then `launchctl kickstart gui/$(id -u)/tech.morgunov.mac-update`.

## Deploy

No server. launchd runs the copy in `~/.local/bin/mac-update`, never the checkout. After a merge: `git -C ~/mac-update pull`, then `~/mac-update/bin/mac-update install` — or wait: the next scheduled run pulls the checkout (on `main`, clean) and takes the new script for the run after it. Proof of a deploy: `cmp ~/mac-update/bin/mac-update ~/.local/bin/mac-update` and a clean run in `mac-update status`. A change to `bin/mac-update-helper` or `share/helper-allowlist` reaches a Mac only when the owner runs `sudo ~/mac-update/bin/mac-update-helper install` again; `mac-update status` says when the installed helper is not the one in the checkout.

## Conventions

- Nothing in a scheduled run may ask a question, open a dialog or call `sudo`. The one thing done as root is the vendor's installer of a cask in the helper's allowlist, run by the root helper (`bin/mac-update-helper`) where the owner has installed it. Everything else that needs the owner is reported as waiting (`need_touch`, `lagging`, `os_waiting`), not attempted.
- The helper takes nothing from the account but a cask's name and a package's bytes: no path, no command, no option. Nothing it runs or reads as policy may be writable by the account. A cask is added to `share/helper-allowlist` with the Team ID read from the vendor's installer (`pkgutil --check-signature`), never from memory or from the installed app.
- An agent never runs `sudo` and never installs or removes the helper: `sudo ~/mac-update/bin/mac-update-helper install` is the owner's own step.
- A step that cannot do its work adds to `failures`; something that only waits does not. The «alive» mark says that the run reached its end: only a run cut short (`cut_short`: topgrade never came to its summary) reports without it. A warning in the report is for what needs the owner; a failed step is named in an `ok` line and in `mac-update status`, where `/repo-check` reads it every week.
- The heartbeat address is a secret: never print it, never pass it in a command line (it goes to `curl` on stdin), never commit it.
- Every text that reaches the report or the reasons in `status` has two languages: `$(words "по-русски" "in English")`, on one line; the smoke test fails on a Russian text without its English pair. The root helper's own answers («refused: …») are English only and are passed on as they are. English is the default, `~/.config/mac-update/lang` with `ru` gives Russian (this Mac's choice).
- README.md and README.ru.md say the same; the rules of a run and of the helper in detail are in `docs/how-it-works.md`, English only.
- `install` must stay safe to run twice: an unchanged plist is not reloaded.
- The owner's own `~/.config/topgrade.toml` lives in his dotfiles; `share/topgrade.toml` is only the starter for a Mac that has none. A step that needs a password belongs in its `disable` list.

## Outside the repo

Keep the "What it creates outside the repo" table in README.md current.
