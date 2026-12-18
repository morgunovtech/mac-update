#!/bin/zsh
# Runs bin/mac-update against stand-ins for brew, topgrade, softwareupdate, curl and the rest,
# in a throwaway home: nothing on this Mac is updated and nothing is sent anywhere.
#   zsh tests/smoke.zsh
# macOS only: the script leans on the system's date, stat and timeout.
emulate -L zsh
setopt pipe_fail

here=${0:A:h}
script=${here:h}/bin/mac-update
work=$(mktemp -d) || exit 1
trap 'command rm -rf -- "$work"' EXIT
stubs=$work/stubs
mkdir -p $stubs

stub() { print -r -- "#!/bin/zsh"$'\n'"$2" > $stubs/$1; chmod +x $stubs/$1 }

stub brew 'print -r -- "$*" >> $STUB_LOG/brew
print -r -- "${HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS:-unset}" >> $STUB_LOG/brew-switch
case "$*" in
  "outdated --cask --json=v2") cat $STUB_FIX/outdated.json 2>/dev/null || print "{\"casks\":[]}" ;;
  "outdated --cask --greedy-auto-updates --json=v2")
    [[ -z $STUB_GREEDY_FAIL ]] || exit 1
    cat $STUB_FIX/outdated-greedy.json 2>/dev/null || cat $STUB_FIX/outdated.json 2>/dev/null || print "{\"casks\":[]}" ;;
  "info --cask --json=v2 --installed") cat $STUB_FIX/installed.json 2>/dev/null || print "{\"casks\":[]}" ;;
  "upgrade --cask "*) [[ -z $STUB_UPGRADE_FAIL ]] ;;
  "info --cask --json=v2 "*) [[ -z $STUB_INFO_FAIL ]] || exit 1; shift 3; jq --args ".casks |= map(select(.token as \$t | \$ARGS.positional | index(\$t)))" "$@" < $STUB_FIX/info.json ;;
  "install --cask --adopt "*) [[ -z $STUB_ADOPT_FAIL ]] ;;
esac'
stub topgrade 'print -r -- "$*" >> $STUB_LOG/topgrade
[[ "$*" == *--dry-run* ]] && exit 0
print "── 12:00:00 - Summary ──────"
if [[ -n $STUB_TOPGRADE_FAIL ]]; then print "Brew: OK"; print "uv: FAILED"; exit 1; fi
print "Brew: OK"; print "tldr: OK"'
stub softwareupdate 'print "Software Update Tool"; print "No new software available."'
stub curl 'print -r -- "$*" >> $STUB_LOG/curl
if [[ "$*" == *"-K -"* ]]; then cat > $STUB_LOG/curl-stdin; print -n 200; fi'
stub defaults '# A stand-in app answers from files in its Contents: Contents/CFBundleIdentifier and so on.
if [[ $1 == read && -r "${2%/Info}/$3" ]]; then cat "${2%/Info}/$3"; exit 0; fi
case "$*" in
  "read "*"/Applications/Mac Update Demo.app/Contents/Info CFBundleIdentifier") print tech.morgunov.demo ;;
  "read "*"/Applications/Mac.Update.Renamed.app/Contents/Info CFBundleIdentifier") print tech.morgunov.renamed ;;
  "read "*"/Applications/Mac Update Namesake.app/Contents/Info CFBundleIdentifier") print tech.morgunov.namesake ;;
  "read "*"/Applications/Mac Update Channel.app/Contents/Info CFBundleIdentifier") print tech.morgunov.channel ;;
  *) exit 1 ;;
esac'
stub pgrep 'print -r -- "$*" >> $STUB_LOG/pgrep; [[ "$*" == *"/Open "* ]]'
stub launchctl 'print -r -- "$*" >> $STUB_LOG/launchctl'
stub pmset "print \"Now drawing from 'AC Power'\""
stub sw_vers 'print 27.0'
stub git 'exit 1'
stub mas 'exit 0'    # a run from a terminal asks the App Store; here it has nothing
stub sudo 'exit 1'

fails=0
check() {  # description, then a test command
  local what=$1; shift
  if "$@" >/dev/null 2>&1; then print "ok    $what"; else print "FAIL  $what"; (( fails++ )); fi
}

run_in() {  # a fresh home → runs the script there with the stand-ins first on PATH
  local home=$1; shift
  mkdir -p $home/log
  HOME=$home XDG_STATE_HOME= HOMEBREW_CACHE=$home/no-cache STUB_LOG=$home/log STUB_FIX=$home/fix \
    MAC_UPDATE_TEST_BIN=$stubs zsh $script "$@"
}

today=$(date +%F)

# 1. A clean scheduled run: the day is marked, the report carries the «alive» mark and goes out.
h=$work/clean; mkdir -p $h/.config/mac-update
print "https://devops-bot-production.up.railway.app/api/heartbeat/TESTTOKEN/mac-update" > $h/.config/mac-update/tofs-heartbeat-url
chmod 600 $h/.config/mac-update/tofs-heartbeat-url
run_in $h --scheduled; rc=$?
s=$h/.local/state/mac-update
check "clean run exits 0" test $rc -eq 0
check "clean run marks the day" test "$(cat $s/day)" = "$today 1 1"
check "clean report: alive, three lines, all ok" jq -e '.heartbeat == true and (.items | length == 3) and all(.items[]; .level == "ok")' $s/report.json
check "the address reaches curl on stdin, not in its arguments" zsh -c "grep -q TESTTOKEN $h/log/curl-stdin && ! grep -q TESTTOKEN $h/log/curl"
check "the log says the report was sent" grep -q "report: sent" $h/Library/Logs/mac-update/$today.log

# 2. The same day again: the gate leaves at once, topgrade is not called a second time.
before=$(wc -l < $h/log/topgrade)
run_in $h --scheduled
check "a second call the same day does nothing" test "$(wc -l < $h/log/topgrade)" -eq "$before"

# 3. A failed step: no «alive» mark, the first line is a warning, the day stays open.
h=$work/failed; mkdir -p $h
STUB_TOPGRADE_FAIL=1 run_in $h --scheduled; rc=$?
s=$h/.local/state/mac-update
check "failed run exits non-zero" test $rc -ne 0
check "failed run leaves the day open" test "$(cat $s/day)" = "$today 1 0"
check "failed report: no mark, a warning naming the step" jq -e '.heartbeat == false and .items[0].level == "warning" and (.items[0].text | contains("uv"))' $s/report.json
check "no address file — nothing is sent" test ! -e $h/log/curl-stdin

# 4. A file that is not a TofsDevOps heartbeat address is refused.
h=$work/badurl; mkdir -p $h/.config/mac-update
print "https://example.com/api/heartbeat/x/y" > $h/.config/mac-update/tofs-heartbeat-url
chmod 600 $h/.config/mac-update/tofs-heartbeat-url
run_in $h --scheduled
check "a foreign address is not requested" test ! -e $h/log/curl-stdin

# 5. A drill posts a failed-run report and leaves the real one alone.
h=$work/clean
: > $h/log/curl-stdin
out=$(run_in $h drill)
check "drill is sent" test "$out" = "drill report: sent"
check "drill report has no mark" jq -e '.heartbeat == false' $h/.local/state/mac-update/drill.json
check "the real report is untouched" jq -e '.heartbeat == true' $h/.local/state/mac-update/report.json

# 6. An unknown argument is a usage error.
run_in $work/clean nonsense 2>/dev/null; rc=$?
check "unknown argument exits 2" test $rc -eq 2

# 7. install: the script, a valid LaunchAgent, the starter topgrade config; twice is once.
h=$work/install
run_in $h install >/dev/null
check "install copies the script" cmp -s $script $h/.local/bin/mac-update
check "install writes a valid LaunchAgent that runs that copy" zsh -c "plutil -lint $h/Library/LaunchAgents/tech.morgunov.mac-update.plist && grep -q '<string>$h/.local/bin/mac-update</string>' $h/Library/LaunchAgents/tech.morgunov.mac-update.plist"
check "install loads it" grep -q "^bootstrap " $h/log/launchctl
check "install remembers the checkout" test "$(cat $h/.local/state/mac-update/source)" = "${script:h:h}"
check "install writes the starter topgrade config" cmp -s ${here:h}/share/topgrade.toml $h/.config/topgrade.toml
n=$(grep -c "^bootstrap " $h/log/launchctl)
print "# mine" > $h/.config/topgrade.toml
run_in $h install >/dev/null
check "a second install does not reload an unchanged job" test "$(grep -c '^bootstrap ' $h/log/launchctl)" -eq "$n"
check "a second install keeps an existing topgrade config" test "$(cat $h/.config/topgrade.toml)" = "# mine"
run_in $h uninstall >/dev/null
check "uninstall removes the script and the LaunchAgent" zsh -c "[[ ! -e $h/.local/bin/mac-update && ! -e $h/Library/LaunchAgents/tech.morgunov.mac-update.plist ]]"

# 8. An app that updates itself: upgraded when Homebrew lists it and it is closed; open, or with
#    an installer, it is left to its own updater and waits for nobody. The owner's shell switch
#    that hides such apps from Homebrew does not reach a run. A name with signs of a regular
#    expression in it is still looked for as plain text.
h=$work/selfupdate; mkdir -p $h/fix
print '{"casks":[{"name":"closed-self"},{"name":"open-self"},{"name":"open-odd"},{"name":"pkg-self"},{"name":"plain"},{"name":"open-plain"}]}' > $h/fix/outdated.json
jq -n '{casks: [
  {token: "closed-self", auto_updates: true,  artifacts: [{app: ["Closed Self.app"], target: "/Applications/Closed Self.app"}]},
  {token: "open-self",   auto_updates: true,  artifacts: [{app: ["Open Self.app"],   target: "/Applications/Open Self.app"}]},
  {token: "open-odd",    auto_updates: true,  artifacts: [{app: ["Open C++ (Beta).app"], target: "/Applications/Open C++ (Beta).app"}]},
  {token: "pkg-self",    auto_updates: true,  artifacts: [{pkg: ["Self.pkg"]}]},
  {token: "plain",       auto_updates: null,  artifacts: [{app: ["Plain.app"],       target: "/Applications/Plain.app"}]},
  {token: "open-plain",  auto_updates: false, artifacts: [{app: ["Open Plain.app"],  target: "/Applications/Open Plain.app"}]}]}' > $h/fix/info.json
HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS=1 run_in $h --scheduled; rc=$?
s=$h/.local/state/mac-update
check "self-updating: the run is clean" test $rc -eq 0
check "self-updating: the closed app is upgraded with the ordinary one" grep -qx "upgrade --cask closed-self plain" $h/log/brew
check "self-updating: open or with an installer, left to its own updater" grep -qx "behind, left to their own updater: open-self open-odd pkg-self" $s/last
check "an app's name is looked for as plain text" grep -qxF -- '-aqf /Open C\+\+ \(Beta\)\.app/Contents/MacOS/' $h/log/pgrep
check "self-updating: nothing waits for Touch ID" zsh -c "! grep -q '^waiting for Touch ID' $s/last"
check "an ordinary open app still waits to be closed" grep -qx "waiting for the app to be closed: open-plain" $s/last
check "the shell's switch does not reach Homebrew" zsh -c "! grep -qx 1 $h/log/brew-switch"
# From a terminal an ordinary open app is upgraded, and so is the one with an installer (Touch ID
# is at hand); an open one that updates itself is still left alone.
t=$work/selfupdate-terminal; mkdir -p $t; cp -R $h/fix $t/fix
run_in $t >/dev/null
check "from a terminal: the ordinary open app and the installer one are upgraded too" grep -qx "upgrade --cask closed-self pkg-self plain open-plain" $t/log/brew
check "from a terminal: an open app is still left to its own updater" grep -qx "behind, left to their own updater: open-self open-odd" $t/.local/state/mac-update/last

# 9. An app that updates itself and came from an installer. Homebrew lists it only in the greedy
#    list, by the version it recorded: the version on disk decides where the cask names the
#    app's bundle id. Unattended it is never upgraded; it is reported once it has been behind
#    for LAG_DAYS, and the wait is not a failure. One-app casks of the greedy list stay as
#    Homebrew's plain list judged them.
h=$work/installer; mkdir -p $h/fix
app() {  # home, name, bundle id, short version, build
  mkdir -p "$1/Applications/$2.app/Contents"
  print -r -- $3 > "$1/Applications/$2.app/Contents/CFBundleIdentifier"
  print -r -- $4 > "$1/Applications/$2.app/Contents/CFBundleShortVersionString"
  print -r -- $5 > "$1/Applications/$2.app/Contents/CFBundleVersion"
}
app $h "Lag Behind"  tech.morgunov.lag    8.0.0.0         8000000
app $h "Lag Current" tech.morgunov.cur    1.106.7         101.106.7
app $h "Lag Ahead"   tech.morgunov.ahead  2.10.0          77
app $h "Lag Build"   tech.morgunov.build  "7.2.5 (90525)" 7.2.5.90525
app $h "Open Lag"    tech.morgunov.openlag 3.0.0          300
print '{"casks":[{"name":"plain"}]}' > $h/fix/outdated.json
print '{"casks":[{"name":"plain"},{"name":"lag-behind"},{"name":"lag-current"},{"name":"lag-ahead"},{"name":"lag-build"},{"name":"lag-open"},{"name":"lag-unknown"},{"name":"lag-gone"},{"name":"stale-record"}]}' > $h/fix/outdated-greedy.json
jq -n '{casks: [
  {token: "plain",        auto_updates: null, version: "2.0", artifacts: [{app: ["Plain.app"], target: "/Applications/Plain.app"}]},
  {token: "lag-behind",   auto_updates: true, version: "8.0.1.0", artifacts: [{uninstall: [{quit: ["tech.morgunov.lag", "tech.morgunov.lag.service"], pkgutil: "tech.morgunov.lag"}]}, {pkg: ["Lag.pkg"]}]},
  {token: "lag-current",  auto_updates: true, version: "1.106.7", artifacts: [{uninstall: [{quit: "tech.morgunov.cur"}]}, {pkg: ["Cur.pkg"]}]},
  {token: "lag-ahead",    auto_updates: true, version: "2.9.4",   artifacts: [{uninstall: [{quit: "tech.morgunov.ahead"}]}, {pkg: ["Ahead.pkg"]}]},
  {token: "lag-build",    auto_updates: true, version: "7.2.5.90525", artifacts: [{uninstall: [{signal: ["KILL", "tech.morgunov.build"]}]}, {pkg: ["Build.pkg"]}]},
  {token: "lag-open",     auto_updates: true, version: "3.0.1",   artifacts: [{uninstall: [{signal: [["TERM", "tech.morgunov.openlag"], ["KILL", "tech.morgunov.openlag"]]}]}, {installer: [{script: {executable: "install.sh"}}]}]},
  {token: "lag-unknown",  auto_updates: true, version: "5.0",     artifacts: [{uninstall: [{pkgutil: "tech.morgunov.unknown"}]}, {pkg: ["Unknown.pkg"]}]},
  {token: "lag-gone",     auto_updates: true, version: "4.0",     artifacts: [{uninstall: [{pkgutil: "tech.morgunov.gone", delete: ["/Applications/Open Gone.app", "/Library/Gone"]}]}, {pkg: ["Gone.pkg"]}]},
  {token: "stale-record", auto_updates: true, version: "9.0",     artifacts: [{app: ["Stale Record.app"], target: "/Applications/Stale Record.app"}]}]}' > $h/fix/info.json
run_in $h --scheduled; rc=$?
s=$h/.local/state/mac-update
check "installer: Homebrew is asked for the greedy list too" grep -qx "outdated --cask --greedy-auto-updates --json=v2" $h/log/brew
check "installer: unattended none is upgraded, the ordinary cask is" grep -qx "upgrade --cask plain" $h/log/brew
check "installer: the first days it is left to its own updater; current, ahead or one-app is not named" grep -qx "behind, left to their own updater: lag-behind lag-open lag-unknown lag-gone" $s/last
check "installer: the first days the run is clean and nothing is reported" zsh -c "(( $rc == 0 )) && jq -e '.heartbeat == true and (.items | length == 3)' $s/report.json && ! grep -q 'did not catch up' $s/last"
check "installer: the day it fell behind is kept, with the version on disk" test "$(cat $s/since/lag-lag-behind)" = "$today 8.0.0.0/8000000"
# Five days on: it waits for the owner — a line in status and in the report, no «alive» mark, and
# still no failure. An app that caught up in the meantime drops out and its count starts anew.
old=$(date -v-5d +%F)
print "$old 8.0.0.0/8000000" > $s/since/lag-lag-behind
print "$old 3.0.0/300" > $s/since/lag-lag-open
print "$old -" > $s/since/lag-lag-unknown
app $h "Open Lag" tech.morgunov.openlag 3.0.1 301
print "$today 0 0" > $s/day
run_in $h --scheduled; rc=$?
check "installer: after five days status says what to run" grep -qx "behind, their own updater did not catch up (close the app, run mac-update in a terminal): lag-behind (5 d), lag-unknown (5 d)" $s/last
check "installer: and the report brings it up without the mark" jq -e '.heartbeat == false and (.items | length == 4) and any(.items[]; .level == "warning" and (.text | contains("lag-behind (5 дн.)")) and (.text | contains("mac-update в терминале")))' $s/report.json
check "installer: waiting is not a failure" zsh -c "(( $rc == 0 )) && grep -q '^result: clean' $s/last && [[ \"\$(cat $s/day)\" == '$today 1 1' ]]"
check "installer: still never upgraded unattended" zsh -c "! grep -q 'upgrade --cask.*lag-' $h/log/brew"
check "installer: the app that caught up is forgotten" test ! -e $s/since/lag-lag-open
# The app updated itself and the cask moved on again: it is behind anew, not for five days.
app $h "Lag Behind" tech.morgunov.lag 8.0.0.5 8000005
print "$today 0 0" > $s/day
run_in $h --scheduled
check "installer: the count starts anew once the app has updated itself" zsh -c "[[ \"\$(cat $s/since/lag-lag-behind)\" == '$today 8.0.0.5/8000005' ]] && grep -q '^behind, left to their own updater: lag-behind' $s/last && grep -qx 'behind, their own updater did not catch up (close the app, run mac-update in a terminal): lag-unknown (5 d)' $s/last"
app $h "Lag Behind" tech.morgunov.lag 8.0.0.0 8000000
print "$old 8.0.0.0/8000000" > $s/since/lag-lag-behind
# From a terminal: upgraded — the one whose version cannot be read too — except the open app.
app $h "Open Lag" tech.morgunov.openlag 3.0.0 300
# An app is open whether the cask names it by bundle id or as what its `uninstall` deletes. A
# failed upgrade does not start the count of days anew; a good one ends it.
t=$work/installer-terminal; mkdir -p $t/.local/state/mac-update; cp -R $h/fix $h/Applications $t/; cp -R $s/since $t/.local/state/mac-update/
STUB_UPGRADE_FAIL=1 run_in $t >/dev/null
check "installer, from a terminal: upgraded, but not while the app is open" grep -qx "upgrade --cask plain lag-behind lag-unknown" $t/log/brew
check "installer, from a terminal: the open ones are left to their own updater" grep -qx "behind, left to their own updater: lag-open lag-gone" $t/.local/state/mac-update/last
check "installer, from a terminal: a failed upgrade keeps the days it has been behind" test "$(cat $t/.local/state/mac-update/since/lag-lag-behind)" = "$old 8.0.0.0/8000000"
run_in $t >/dev/null
check "installer, from a terminal: a good upgrade ends the count" zsh -c "[[ ! -e $t/.local/state/mac-update/since/lag-lag-behind && ! -e $t/.local/state/mac-update/since/lag-lag-unknown ]]"
# Homebrew gives no greedy list: the step says so, the ordinary cask is still upgraded.
t=$work/installer-nolist; mkdir -p $t/.local/state/mac-update/since; cp -R $h/fix $t/
print "$old 8.0.0.0/8000000" > $t/.local/state/mac-update/since/lag-lag-behind
STUB_GREEDY_FAIL=1 run_in $t --scheduled; rc=$?
check "installer: no greedy list is a failed step" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — Homebrew: нет списка приложений с установщиком' $t/.local/state/mac-update/last"
check "installer: the ordinary cask is upgraded all the same" grep -qx "upgrade --cask plain" $t/log/brew
check "installer: and the days an app has been behind are not forgotten" test "$(cat $t/.local/state/mac-update/since/lag-lag-behind)" = "$old 8.0.0.0/8000000"

# 10. Adoption: the cask is found by the app's file and bundle id, whatever it is called and
#    wherever the app lies in its archive; a cask that keeps the app elsewhere is named and left
#    alone; a namesake with another id is not a match; a channel cask is never taken — neither
#    in place of the release cask that failed nor when it is the only match. Of several casks
#    that name one app the first Homebrew can adopt is chosen — not an installer that merely
#    removes the app — and when it fails no other is tried. An app that an installed installer
#    cask names is passed by in silence; an installed cask that keeps another app and merely
#    mentions this one decides nothing.
h=$work/adopt; mkdir -p $h/fix $h/no-cache/api/internal
for app in "Mac Update Demo" "Mac.Update.Renamed" "Mac Update Namesake" "Mac Update Channel"; do mkdir -p "$h/Applications/$app.app/Contents"; done
app $h "Mac Update Kept" tech.morgunov.kept 1.0 1
jq -n '{payload: ({casks: {
  "a-zapper": {raw_artifacts: [[":app", ["Zapper.app"]], [":zap", {":trash": ["~/Library/Preferences/tech.morgunov.demo.plist", "/Applications/Mac Update Demo.app"]}]]},
  "a-suite":  {raw_artifacts: [[":pkg", ["Suite.pkg"]], [":uninstall", {":quit": "tech.morgunov.demo", ":delete": "/Applications/Mac Update Demo.app"}]]},
  "mud-twin": {raw_artifacts: [[":app", ["Mac Update Demo.app"]], [":zap", {":trash": "~/Library/Preferences/tech.morgunov.demo.plist"}]]},
  "kept":     {raw_artifacts: [[":app", ["Mac Update Kept.app"]], [":uninstall", {":quit": "tech.morgunov.kept"}]]},
  "kept-pkg": {raw_artifacts: [[":pkg", ["Kept.pkg"]], [":uninstall", {":quit": "tech.morgunov.kept", ":delete": "/Applications/Mac Update Kept.app"}]]},
  "mud":      {raw_artifacts: [[":app", ["Mac-Update-1.0/Mac Update Demo.app"]], [":zap", {":trash": "~/Library/Preferences/tech.morgunov.demo.plist"}]]},
  "mud@beta": {raw_artifacts: [[":app", ["Mac Update Demo.app"]], [":zap", {":trash": "~/Library/Preferences/tech.morgunov.demo.plist"}]]},
  "muc@nightly": {raw_artifacts: [[":app", ["Mac Update Channel.app"]], [":uninstall", {":quit": "tech.morgunov.channel"}]]},
  "mur":      {raw_artifacts: [[":app", ["Mac.Update.Renamed.app", {":target": "Mac Update Renamed.app"}]], [":uninstall", {":quit": "tech.morgunov.renamed"}]]},
  "namesake": {raw_artifacts: [[":app", ["Mac Update Namesake.app"]], [":uninstall", {":quit": "com.someone.else"}]]}}} | tojson)}' \
  > $h/no-cache/api/internal/packages.test.jws.json
print '{"casks":[{"token":"kept-pkg","artifacts":[{"pkg":["Kept.pkg"]},{"uninstall":[{"quit":"tech.morgunov.kept"}]}]},{"token":"a-zapper","artifacts":[{"app":["Zapper.app"],"target":"/Applications/Zapper.app"}]}]}' > $h/fix/installed.json
jq -n --arg apps $h/Applications '{casks: [
  {token: "a-suite", artifacts: [{pkg: ["Suite.pkg"]}, {uninstall: [{quit: "tech.morgunov.demo", delete: "/Applications/Mac Update Demo.app"}]}]},
  {token: "mud-twin", artifacts: [{app: ["Mac Update Demo.app"], target: "\($apps)/Mac Update Demo.app"}, {zap: [{trash: "~/Library/Preferences/tech.morgunov.demo.plist"}]}]},
  {token: "kept", artifacts: [{app: ["Mac Update Kept.app"], target: "\($apps)/Mac Update Kept.app"}, {uninstall: [{quit: "tech.morgunov.kept"}]}]},
  {token: "mud", artifacts: [{app: ["Mac Update Demo.app"], target: "\($apps)/Mac Update Demo.app"}, {zap: [{trash: "~/Library/Preferences/tech.morgunov.demo.plist"}]}]},
  {token: "mur", artifacts: [{app: ["Mac.Update.Renamed.app", {target: "Mac Update Renamed.app"}], target: "\($apps)/Mac Update Renamed.app"}, {uninstall: [{quit: "tech.morgunov.renamed"}]}]}]}' > $h/fix/info.json
STUB_ADOPT_FAIL=1 run_in $h --scheduled
s=$h/.local/state/mac-update
check "adoption: the cask is found by file and bundle id" grep -qx "install --cask --adopt mud" $h/log/brew
check "adoption: a namesake with another id is not looked up" zsh -c "! grep -q namesake $h/log/brew"
check "adoption: Homebrew is asked about every cask that names the app" grep -qx "info --cask --json=v2 a-suite mud mud-twin mur" $h/log/brew
check "adoption: an installer that names the app does not win over its own cask" zsh -c "! grep -q -- '--adopt a-suite' $h/log/brew && ! grep -q 'Mac Update Demo (a-suite' $s/last"
check "adoption: no other cask is tried when the chosen one fails" zsh -c "! grep -q -- '--adopt mud-twin' $h/log/brew"
check "adoption: an app that an installed installer cask names is passed by, silent in status" zsh -c "! grep -q -- '--adopt kept' $h/log/brew && ! grep -q 'info .*kept' $h/log/brew && ! grep -q 'Mac Update Kept' $s/last && grep -q 'adopt: Mac Update Kept.app passed by' $h/Library/Logs/mac-update/$today.log"
check "adoption: an installed cask that merely mentions the app does not hide it" zsh -c "! grep -q 'a-zapper' $h/log/brew"
check "adoption: a cask that keeps the app elsewhere is not adopted" zsh -c "! grep -q -- '--adopt mur' $h/log/brew"
check "adoption: a channel cask is not tried when the release cask fails" zsh -c "! grep -q 'mud@beta' $h/log/brew"
check "adoption: a channel cask alone is not taken" zsh -c "! grep -q 'muc@nightly' $h/log/brew"
check "adoption: status names the failed takeover" grep -q "^in Homebrew, not taken over: .*Mac Update Demo (mud: Homebrew could not take it over on $today)" $s/last
check "adoption: status names the app its cask keeps elsewhere" grep -q "^in Homebrew, not taken over: .*Mac.Update.Renamed (mur: Homebrew keeps it at $h/Applications/Mac Update Renamed.app)" $s/last
check "adoption: status names the app only a channel matches" grep -q "^in Homebrew, not taken over: .*Mac Update Channel (muc@nightly: a channel of the app" $s/last
check "adoption: a failure is remembered" test "$(cat $s/adopt/mud)" = "$today"
print "$today 0 0" > $s/day
run_in $h --scheduled
check "adoption: a failed one is not tried again the same week" test "$(grep -c -- '--adopt mud' $h/log/brew)" -eq 1
check "adoption: nor is its channel or another cask tried in the meantime" zsh -c "! grep -q 'mud@beta' $h/log/brew && ! grep -q -- '--adopt mud-twin' $h/log/brew"
check "adoption: and is still named" grep -q "not taken over: .*Mac Update Demo (mud: Homebrew could not take it over on $today)" $s/last
print "$today 0 0" > $s/day
STUB_INFO_FAIL=1 run_in $h --scheduled
check "adoption: with no details from Homebrew the cask is named in full" grep -q "Mac.Update.Renamed (mur: Homebrew gave no details of the cask)" $s/last
command rm -f $s/adopt/mud; print "$today 0 0" > $s/day
run_in $h --scheduled
check "adoption: taken over once Homebrew can" grep -qx "taken under Homebrew: mud" $s/last
check "adoption: what was taken over is no longer listed as left" zsh -c "! grep -q 'not taken over: Mac Update Demo' $s/last"

print
if (( fails )); then print "$fails check(s) failed"; exit 1; fi
print "all checks passed"
