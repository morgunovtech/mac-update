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
case "$*" in
  "outdated --cask --json=v2") print "{\"casks\":[]}" ;;
  "info --cask --json=v2 --installed") print "{\"casks\":[]}" ;;
esac'
stub topgrade 'print -r -- "$*" >> $STUB_LOG/topgrade
[[ "$*" == *--dry-run* ]] && exit 0
print "── 12:00:00 - Summary ──────"
if [[ -n $STUB_TOPGRADE_FAIL ]]; then print "Brew: OK"; print "uv: FAILED"; exit 1; fi
print "Brew: OK"; print "tldr: OK"'
stub softwareupdate 'print "Software Update Tool"; print "No new software available."'
stub curl 'print -r -- "$*" >> $STUB_LOG/curl
if [[ "$*" == *"-K -"* ]]; then cat > $STUB_LOG/curl-stdin; print -n 200; fi'
stub defaults 'exit 1'
stub launchctl 'print -r -- "$*" >> $STUB_LOG/launchctl'
stub pmset "print \"Now drawing from 'AC Power'\""
stub sw_vers 'print 27.0'
stub git 'exit 1'

fails=0
check() {  # description, then a test command
  local what=$1; shift
  if "$@" >/dev/null 2>&1; then print "ok    $what"; else print "FAIL  $what"; (( fails++ )); fi
}

run_in() {  # a fresh home → runs the script there with the stand-ins first on PATH
  local home=$1; shift
  mkdir -p $home/log
  HOME=$home XDG_STATE_HOME= HOMEBREW_CACHE=$home/no-cache STUB_LOG=$home/log \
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

print
if (( fails )); then print "$fails check(s) failed"; exit 1; fi
print "all checks passed"
