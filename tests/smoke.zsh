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
  "info --cask --json=v2 --installed") print "{\"casks\":[]}" ;;
  "info --cask --json=v2 "*) cat $STUB_FIX/info.json ;;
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
stub defaults 'case "$*" in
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
# From a terminal an ordinary open app is upgraded; one that updates itself is still left alone.
t=$work/selfupdate-terminal; mkdir -p $t; cp -R $h/fix $t/fix
run_in $t >/dev/null
check "from a terminal: the ordinary open app is upgraded too" grep -qx "upgrade --cask closed-self plain open-plain" $t/log/brew
check "from a terminal: open or with an installer, still left to its own updater" grep -qx "behind, left to their own updater: open-self open-odd pkg-self" $t/.local/state/mac-update/last

# 9. Adoption: the cask is found by the app's file and bundle id, whatever it is called and
#    wherever the app lies in its archive; a cask that keeps the app elsewhere is named and left
#    alone; a namesake with another id is not a match; a channel cask is never taken — neither
#    in place of the release cask that failed nor when it is the only match.
h=$work/adopt; mkdir -p $h/fix $h/no-cache/api/internal
for app in "Mac Update Demo" "Mac.Update.Renamed" "Mac Update Namesake" "Mac Update Channel"; do mkdir -p "$h/Applications/$app.app/Contents"; done
jq -n '{payload: ({casks: {
  "mud":      {raw_artifacts: [[":app", ["Mac-Update-1.0/Mac Update Demo.app"]], [":zap", {":trash": "~/Library/Preferences/tech.morgunov.demo.plist"}]]},
  "mud@beta": {raw_artifacts: [[":app", ["Mac Update Demo.app"]], [":zap", {":trash": "~/Library/Preferences/tech.morgunov.demo.plist"}]]},
  "muc@nightly": {raw_artifacts: [[":app", ["Mac Update Channel.app"]], [":uninstall", {":quit": "tech.morgunov.channel"}]]},
  "mur":      {raw_artifacts: [[":app", ["Mac.Update.Renamed.app", {":target": "Mac Update Renamed.app"}]], [":uninstall", {":quit": "tech.morgunov.renamed"}]]},
  "namesake": {raw_artifacts: [[":app", ["Mac Update Namesake.app"]], [":uninstall", {":quit": "com.someone.else"}]]}}} | tojson)}' \
  > $h/no-cache/api/internal/packages.test.jws.json
jq -n --arg apps $h/Applications '{casks: [
  {token: "mud", artifacts: [{app: ["Mac Update Demo.app"], target: "\($apps)/Mac Update Demo.app"}, {zap: [{trash: "~/Library/Preferences/tech.morgunov.demo.plist"}]}]},
  {token: "mur", artifacts: [{app: ["Mac.Update.Renamed.app", {target: "Mac Update Renamed.app"}], target: "\($apps)/Mac Update Renamed.app"}, {uninstall: [{quit: "tech.morgunov.renamed"}]}]}]}' > $h/fix/info.json
STUB_ADOPT_FAIL=1 run_in $h --scheduled
s=$h/.local/state/mac-update
check "adoption: the cask is found by file and bundle id" grep -qx "install --cask --adopt mud" $h/log/brew
check "adoption: a namesake with another id is not looked up" zsh -c "! grep -q namesake $h/log/brew"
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
check "adoption: nor is its channel tried in the meantime" zsh -c "! grep -q 'mud@beta' $h/log/brew"
check "adoption: and is still named" grep -q "not taken over: .*Mac Update Demo (mud: Homebrew could not take it over on $today)" $s/last
command rm -f $s/adopt/mud; print "$today 0 0" > $s/day
run_in $h --scheduled
check "adoption: taken over once Homebrew can" grep -qx "taken under Homebrew: mud" $s/last
check "adoption: what was taken over is no longer listed as left" zsh -c "! grep -q 'not taken over: Mac Update Demo' $s/last"

print
if (( fails )); then print "$fails check(s) failed"; exit 1; fi
print "all checks passed"
