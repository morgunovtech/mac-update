# CLAUDE.md

General rules for every project (branches and PRs, worktrees, no twins, repos in `~`, secrets) live in `~/CLAUDE.md`. This file holds only what is specific to this project.

## Commands

- Check (what `land` runs; CI runs the first and the secret scan): `zsh -n bin/mac-update`, `zsh tests/smoke.zsh` (macOS only).
- State on this Mac: `mac-update status`; the day's log is in `~/Library/Logs/mac-update/`.
- A full run started by launchd, for a check: write `<today> 0 0` into `~/.local/state/mac-update/day`, then `launchctl kickstart gui/$(id -u)/tech.morgunov.mac-update`.

## Deploy

No server. launchd runs the copy in `~/.local/bin/mac-update`, never the checkout. After a merge: `git -C ~/mac-update pull`, then `~/mac-update/bin/mac-update install` — or wait: the next scheduled run pulls the checkout (on `main`, clean) and takes the new script for the run after it. Proof of a deploy: `cmp ~/mac-update/bin/mac-update ~/.local/bin/mac-update` and a clean run in `mac-update status`.

## Conventions

- Nothing in a scheduled run may ask a question, open a dialog or call `sudo`. What needs the owner is reported as waiting (`need_touch`, `lagging`, `os_waiting`), not attempted.
- A step that cannot do its work adds to `failures`; something that only waits does not. A failed run reports without the «alive» mark.
- The heartbeat address is a secret: never print it, never pass it in a command line (it goes to `curl` on stdin), never commit it.
- `install` must stay safe to run twice: an unchanged plist is not reloaded.
- The owner's own `~/.config/topgrade.toml` lives in his dotfiles; `share/topgrade.toml` is only the starter for a Mac that has none. A step that needs a password belongs in its `disable` list.

## Outside the repo

Keep the "What it creates outside the repo" table in README.md current.
