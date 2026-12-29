#!/bin/zsh
# Runs bin/mac-update against stand-ins for brew, topgrade, softwareupdate, curl and the rest,
# in a throwaway home: nothing on this Mac is updated and nothing is sent anywhere. The root
# helper (bin/mac-update-helper) runs here as the account that runs the tests, under a
# throwaway root, with stand-ins for pkgutil, spctl and installer: nothing is installed.
#   zsh tests/smoke.zsh
# macOS only: the script leans on the system's date, stat and timeout.
emulate -L zsh
setopt pipe_fail
# As root the helper would take the real system for its root, not the throwaway one.
(( EUID )) || { print -u2 "tests/smoke.zsh is never run as root"; exit 1 }

here=${0:A:h}
script=${here:h}/bin/mac-update
helper=${here:h}/bin/mac-update-helper
work=$(mktemp -d) || exit 1
short=$(mktemp -d /tmp/mu.XXXXXX) || exit 1   # a socket's path must fit in 104 bytes
listener=
trap '[[ -n $listener ]] && kill $listener 2>/dev/null; command rm -rf -- "$work" "$short"' EXIT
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
  "upgrade --cask "*)
    # Of a batch some fail and the others are upgraded: the list Homebrew gives from then on.
    [[ -n $STUB_UPGRADE_LEFT ]] && print -r -- "$STUB_UPGRADE_LEFT" > $STUB_FIX/outdated-greedy.json
    [[ -z $STUB_UPGRADE_FAIL ]] ;;
  "fetch --cask "*) [[ -z $STUB_FETCH_FAIL ]] && : > $STUB_LOG/fetched ;;
  "--cache --cask "*) print -r -- $STUB_FIX/downloads/$3.*(N[1]) ;;
  "--caskroom") print -r -- $STUB_FIX/Caskroom ;;
  "list --cask --versions "*)
    [[ -n $STUB_UNINSTALLED && $4 == $STUB_UNINSTALLED ]] && exit 1
    if [[ -n $STUB_RECORD_STUCK ]]; then print -r -- "$4 $STUB_RECORD_STUCK"   # Homebrew reads its record some other way
    else for d in $STUB_FIX/Caskroom/$4/.metadata/*(N/); do print -r -- "$4 ${d:t}"; done; fi ;;
  "info --cask --json=v2 "*) [[ -z $STUB_INFO_FAIL ]] || exit 1; shift 3; jq --args ".casks |= map(select(.token as \$t | \$ARGS.positional | index(\$t)))" "$@" < $STUB_FIX/info.json ;;
  "install --cask --adopt "*) [[ -z $STUB_ADOPT_FAIL ]] ;;
esac'
stub topgrade 'print -r -- "$*" >> $STUB_LOG/topgrade
[[ "$*" == *--dry-run* ]] && exit 0
sudo -n true 2>> $STUB_LOG/topgrade-sudo
[[ -z $STUB_TOPGRADE_CUT ]] || exit 1
print "── 12:00:00 - Summary ──────"
if [[ -n $STUB_TOPGRADE_FAIL ]]; then print "Brew: OK"; print "uv: FAILED"; exit 1; fi
print "Brew: OK"; print "tldr: OK"'
stub softwareupdate 'print -r -- "$*" >> $STUB_LOG/softwareupdate; print "Software Update Tool"
[[ -z $STUB_SU_FAIL ]] || exit 1
cat $STUB_FIX/softwareupdate 2>/dev/null || print "No new software available."'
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
# An app named in $STUB_FIX/opens-late is opened once Homebrew has fetched an installer.
stub pgrep 'print -r -- "$*" >> $STUB_LOG/pgrep; [[ "$*" == *"/Open "* ]] && exit 0
for f in $STUB_FIX/running/*(N); do [[ "$*" == *"/${f:t}"* ]] && exit 0; done
[[ -r $STUB_FIX/opens-late && -e $STUB_LOG/fetched && "$*" == *"/$(<$STUB_FIX/opens-late)"* ]] \
  || [[ -r $STUB_FIX/opens-on-check && -n $MAC_UPDATE_TEST_ROOT && -e $MAC_UPDATE_TEST_ROOT/assessed && "$*" == *"/$(<$STUB_FIX/opens-on-check)"* ]]'
# The system domain (the helper's daemon) is remembered: loaded after bootstrap, gone after bootout.
stub launchctl 'print -r -- "$*" >> $STUB_LOG/launchctl
case "$1 $2" in
  "bootstrap system") : > $STUB_LOG/daemon
    # launchd makes the socket the plist asks for.
    sock=$(sed -n "/SockPathName/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}" $3)
    if [[ -n $sock ]]; then
      command rm -f $sock
      zsh -fc "zmodload zsh/net/socket && zsocket -l \$1" - $sock && chmod ${STUB_SOCKET_MODE:-600} $sock
    fi ;;
  "bootout system/"*) [[ -e $STUB_LOG/daemon ]] || exit 3; command rm -f $STUB_LOG/daemon ;;
  "print system/"*) [[ -e $STUB_LOG/daemon ]] ;;
  # A bootstrap is refused as many times as $STUB_LOG/refusals says, as while the old job is going.
  "bootstrap gui/"*) left=$(cat $STUB_LOG/refusals 2>/dev/null)
    (( ${left:-0} )) && { print $(( left - 1 )) > $STUB_LOG/refusals; print -u2 "Bootstrap failed: 5: Input/output error"; exit 5 }
    exit 0 ;;
  "print gui/"*) [[ -z $STUB_NO_JOB ]] ;;
esac'
# The app asked to quit: $STUB_FIX/looks/<app> is what the look at it says («asked» and it closes).
stub osascript 'n=${${@[-1]}:t:r}; print -r -- "$n" >> $STUB_LOG/quit
look=$(cat "$STUB_FIX/looks/$n" 2>/dev/null || print asked)
[[ $look == asked && ! -e $STUB_FIX/will-not-close ]] && command rm -f "$STUB_FIX/running/$n"
print -r -- "$look"'
stub open 'n=${${@[-1]}:t:r}; print -r -- "$*" >> $STUB_LOG/open; [[ -n $STUB_OPEN_FAIL ]] || : > "$STUB_FIX/running/$n"'
stub pmset "print \"Now drawing from 'AC Power'\""
stub sw_vers 'print 27.0'
stub git 'exit 1'
stub mas 'exit 0'    # a run from a terminal asks the App Store; here it has nothing
stub sudo 'print -r -- "$*" >> $STUB_LOG/sudo; exit 1'
stub pkill 'print -r -- "$*" >> $STUB_LOG/pkill'
# A stand-in package is a text file: who signed it, how far Apple vouches for it, and when.
stub pkgutil 'f=$2
case $1 in
  --check-signature)
    print "Package \"${f:t}\":"
    [[ $(sed -n "s/^state=//p" $f) == unsigned ]] && { print "   Status: no signature"; exit 1 }
    print "   Status: signed by a developer certificate issued by Apple for distribution"
    [[ $(sed -n "s/^state=//p" $f) == notarized ]] && print "   Notarization: trusted by the Apple notary service"
    [[ -n $(sed -n "s/^stamp=//p" $f) ]] && print "   Signed with a trusted timestamp on: $(sed -n "s/^stamp=//p" $f)"
    print "   Certificate Chain:"
    print "    1. Developer ID Installer: $(sed -n "s/^name=//p" $f) ($(sed -n "s/^chain=//p" $f))"
    print "       Expires: 2028-12-12 15:02:21 +0000" ;;
  --pkg-info) [[ -r $STUB_FIX/receipts/$2 ]] || exit 1; print "package-id: $2"; print "volume: /"; print "location: $(cat $STUB_FIX/receipts/$2.location 2>/dev/null || print Applications)" ;;
  --only-dirs) cat $STUB_FIX/receipts/$3 2>/dev/null ;;
esac'
stub spctl 'if [[ $1 == --status ]]; then
  [[ -n $STUB_ASSESSMENTS_OFF ]] && { print "assessments disabled"; exit 1 }
  print "assessments enabled"; exit 0
fi
f=${@[-1]}
[[ -n $MAC_UPDATE_TEST_ROOT ]] && : > $MAC_UPDATE_TEST_ROOT/assessed   # a package has been looked at
case $(sed -n "s/^state=//p" $f) in
  notarized)
    print -u2 "$f: accepted"; print -u2 "source=Notarized Developer ID"
    [[ -n $STUB_GATEKEEPER_OFF ]] && print -u2 "override=security disabled"
    print -u2 "origin=Developer ID Installer: $(sed -n "s/^name=//p" $f) ($(sed -n "s/^team=//p" $f))" ;;
  unnotarized) print -u2 "$f: rejected"; print -u2 "source=Unnotarized Developer ID"; exit 3 ;;
  *) print -u2 "$f: rejected"; print -u2 "source=no usable signature"; exit 3 ;;
esac'
# The installer keeps what it was given, says who it was told the Mac belongs to, and may do to
# a stand-in app what a real one does: $STUB_FIX/on-install.
stub installer 'print -r -- "$* USER=$USER" >> $STUB_LOG/installer
cp "$2" $STUB_LOG/installed.pkg
[[ -r $STUB_FIX/on-install ]] && source $STUB_FIX/on-install
[[ -z $STUB_INSTALLER_FAIL ]]'
# A disk image here is a file that names the folder it «holds».
stub hdiutil 'print -r -- "$*" >> $STUB_LOG/hdiutil
if [[ $1 == attach ]]; then
  cp -R "$(<${@[-1]})"/. "${@[-2]}"/
else
  command rm -rf -- "$2"/*(DN)
fi'

fails=0
check() {  # description, then a test command
  local what=$1; shift
  if "$@" >/dev/null 2>&1; then print "ok    $what"; else print "FAIL  $what"; (( fails++ )); fi
}

run_in() {  # a fresh home → runs the script there with the stand-ins first on PATH
  # The reports are checked in Russian unless the home says otherwise; English is section 4a.
  local home=$1; shift
  mkdir -p $home/log $home/.config/mac-update
  [[ -e $home/.config/mac-update/lang ]] || print ru > $home/.config/mac-update/lang
  HOME=$home XDG_STATE_HOME= HOMEBREW_CACHE=$home/no-cache STUB_LOG=$home/log STUB_FIX=$home/fix \
    MAC_UPDATE_TEST_BIN=$stubs zsh $script "$@"
}

today=$(date +%F)

# 0. Where Homebrew is, on either kind of Mac: the script's own lines, with stand-ins for the two
# places. The stand-ins of a test always come first, or an Intel Mac would run the real brew here.
for kind in arm intel both; do
  r=$work/brew-$kind; mkdir -p $r/arm/bin $r/intel/bin
  [[ $kind == intel ]] || install -m 755 /dev/null $r/arm/bin/brew
  [[ $kind == arm ]] || install -m 755 /dev/null $r/intel/bin/brew
  sed -n '/^brew_home=/,/^export PATH=/p' $script | sed "s#/opt/homebrew#$r/arm#g; s#/usr/local#$r/intel#g" > $r/path.zsh
  want=$r/arm; [[ $kind == intel ]] && want=$r/intel
  check "Homebrew's place, $kind: after the stand-ins and ~/.local/bin" test \
    "$(HOME=/h MAC_UPDATE_TEST_BIN=/stubs zsh -fc "source $r/path.zsh; print -r -- \$PATH")" = "/stubs:/h/.local/bin:$want/bin:$want/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
done

# 1. A clean scheduled run: the day is marked, the report carries the «alive» mark and goes out.
h=$work/clean; mkdir -p $h/.config/mac-update
print "https://tofs.example.com/api/heartbeat/TESTTOKEN/mac-update" > $h/.config/mac-update/tofs-heartbeat-url
chmod 600 $h/.config/mac-update/tofs-heartbeat-url
run_in $h --scheduled; rc=$?
s=$h/.local/state/mac-update
check "clean run exits 0" test $rc -eq 0
check "clean run marks the day" test "$(cat $s/day)" = "$today 1 1"
check "clean report: alive, three days of silence allowed, three lines, all ok" jq -e '.heartbeat == true and .patience == 4320 and (.items | length == 3) and all(.items[]; .level == "ok")' $s/report.json
check "the address reaches curl on stdin, not in its arguments" zsh -c "grep -q TESTTOKEN $h/log/curl-stdin && ! grep -q TESTTOKEN $h/log/curl"
check "the log says the report was sent" grep -q "report: sent" $h/Library/Logs/mac-update/$today.log

check "topgrade: the steps that need root are off whatever its config says" grep -q -- '--disable system mas tailscale macports nix brew_cask' $h/log/topgrade
check "topgrade: a step that reaches for sudo is refused, the real one is not called" zsh -c "grep -q 'no sudo in a scheduled run' $h/log/topgrade-sudo && [[ ! -e $h/log/sudo ]]"

# 2. The same day again: the gate leaves at once, topgrade is not called a second time.
before=$(wc -l < $h/log/topgrade)
run_in $h --scheduled
check "a second call the same day does nothing" test "$(wc -l < $h/log/topgrade)" -eq "$before"

# 3. A failed step: the run still reached its end, so the mark is there and nobody is called for;
# the first line names the step and the day stays open.
h=$work/failed; mkdir -p $h
STUB_TOPGRADE_FAIL=1 run_in $h --scheduled; rc=$?
s=$h/.local/state/mac-update
check "failed run exits non-zero" test $rc -ne 0
check "failed run leaves the day open" test "$(cat $s/day)" = "$today 1 0"
check "failed report: the mark, no warning, the step is named" jq -e '.heartbeat == true and all(.items[]; .level == "ok") and (.items[0].text | contains("uv"))' $s/report.json
check "failed report: how many steps and where the whole story is" jq -e '.items[0].text | contains("(1)") and contains("mac-update status")' $s/report.json
check "no address file — nothing is sent" test ! -e $h/log/curl-stdin

# 3b. Homebrew does not answer: nothing is known of its apps, so nothing is called current and the
# days one has waited for Touch ID stay.
h=$work/silent-brew; s=$h/.local/state/mac-update; mkdir -p $s/since $h/fix; print "2026-01-01 x" > $s/since/touch
print '{"casks":[{"name":"plain"}]}' > $h/fix/outdated.json
STUB_INFO_FAIL=1 run_in $h --scheduled
check "Homebrew silent: its line is «could not check», the days of waiting stay" zsh -c "jq -e '.items[1].level == \"unknown\"' $s/report.json && [[ \"\$(cat $s/since/touch)\" == '2026-01-01 x' ]]"

# 3a. A run cut short: topgrade never came to its summary. That is not a finished run.
h=$work/cut; mkdir -p $h
STUB_TOPGRADE_CUT=1 run_in $h --scheduled
check "a run cut short: no mark, a warning" jq -e '.heartbeat == false and .items[0].level == "warning" and (.items[0].text | contains("topgrade остановился до итога"))' $h/.local/state/mac-update/report.json

# 4. A file that is not a TofsDevOps heartbeat address is refused, whoever hosts the bot.
n=0
for bad in "http://tofs.example.com/api/heartbeat/x/y" "https://me:pw@tofs.example.com/api/heartbeat/x/y" \
  "https://tofs.example.com/other/x/y" "https://tofs.example.com/api/heartbeat/x/y?to=z" "https://tofs.example.com/api/heartbeat/x" \
  "https://tofs.example.com/api/heartbeat/x/y\"
url = \"https://other.example.com"; do
  h=$work/badurl$(( ++n )); mkdir -p $h/.config/mac-update
  print -r -- $bad > $h/.config/mac-update/tofs-heartbeat-url
  chmod 600 $h/.config/mac-update/tofs-heartbeat-url
  run_in $h drill
  check "not a heartbeat address, not requested: ${bad%%$'\n'*}" test ! -e $h/log/curl-stdin
done

# 4a. English is what a Mac gets that was told nothing, and Russian only with «ru» in the file.
h=$work/english; mkdir -p $h/.config/mac-update; : > $h/.config/mac-update/lang
s=$h/.local/state/mac-update
STUB_TOPGRADE_FAIL=1 STUB_SU_FAIL=1 run_in $h --scheduled
check "english: a failed run reports and is shown without a Russian word" zsh -c "jq -e '.title == \"💻 Mac updates\" and .items[0].name == \"Packages and tools\" and (.items[0].text | startswith(\"not updated (2)\") and contains(\"uv\"))' $s/report.json && grep -q '^result: FAILED — uv; macOS: softwareupdate did not answer' $s/last"
check "english: nothing in either is Russian" zsh -c "! LC_ALL=en_US.UTF-8 perl -CSD -ne 'if (/\\p{Cyrillic}/) { \$f = 1 } END { exit !\$f }' $s/report.json $s/last"
run_in $h drill >/dev/null
check "english: so is the drill" jq -e '.title == "💻 Mac updates" and .items[0].name == "Drill"' $s/drill.json
print ru > $h/.config/mac-update/lang
run_in $h drill >/dev/null
check "russian: the same words as before there was a choice" jq -e '.title == "💻 Обновления Mac" and .items[0].name == "Учебная тревога"' $s/drill.json
check "every Russian text in the script stands in a pair, before its English one" perl -CSD -Mutf8 -ne '
  next if /^\s*lag_ru\+=/ || !/\p{Cyrillic}/;
  my $l = $_; $f = 1 unless $l =~ s/\$\(words "(?:[^"]*\p{Cyrillic}[^"]*)" "(?:[^"\p{Cyrillic}]*)"\)//g;
  $f = 1 if $l =~ /\p{Cyrillic}/;
  END { exit($f ? 1 : 0) }' $script

# 5. A drill posts a failed-run report and leaves the real one alone.
h=$work/clean
: > $h/log/curl-stdin
out=$(run_in $h drill)
check "drill is sent" test "$out" = "drill report: sent"
check "drill report has no mark, and is a run cut short" jq -e '.heartbeat == false and .patience == 4320 and (.items[0].text | contains("оборвался"))' $h/.local/state/mac-update/drill.json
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
# With the schedule off, status says how to switch it on — and does not do it.
stub mac-update 'print -r -- "$*" >> $STUB_LOG/mac-update'
out=$(STUB_NO_JOB=1 run_in $h status)
check "status with the schedule off names the command and does not run it" eval '[[ $out == *"schedule: OFF — run \`mac-update install\` from a checkout"* && ! -e $h/log/mac-update ]]'
command rm -f $stubs/mac-update
# launchd refuses a job while the old one is still going: install tries again, and says so when it never takes it.
stub sleep 'print -r -- "$*" >> $STUB_LOG/sleep'
h=$work/refused-twice; mkdir -p $h/log; print 2 > $h/log/refusals
out=$(STUB_NO_JOB=1 run_in $h install 2>&1); rc=$?
check "install: refused twice, launchd takes the job the third time" eval '(( rc == 0 )) && [[ $out == *"LaunchAgent: "*", loaded"* && $out != *"Bootstrap failed"* && $(grep -c "^bootstrap " $h/log/launchctl) == 3 && $(grep -c "^0.5$" $h/log/sleep) == 2 ]]'
h=$work/refused-always; mkdir -p $h/log; print 999 > $h/log/refusals
out=$(STUB_NO_JOB=1 run_in $h install 2>&1); rc=$?
check "install: always refused, it gives up after 20 tries, gives launchd's reason and fails" eval '(( rc == 1 )) && [[ $out == *"Bootstrap failed: 5"*"launchd did not take "* && $out != *", loaded"* && $(grep -c "^bootstrap " $h/log/launchctl) == 20 ]]'
command rm -f $stubs/sleep
h=$work/install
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
check "an ordinary open app still waits to be closed, and is named" grep -qx "waiting for the app to be closed: open-plain (Open Plain.app)" $s/last
check "the shell's switch does not reach Homebrew" zsh -c "! grep -qx 1 $h/log/brew-switch"
# From a terminal an ordinary open app is upgraded, and so is the one with an installer (Touch ID
# is at hand); an open one that updates itself is still left alone.
t=$work/selfupdate-terminal; mkdir -p $t; cp -R $h/fix $t/fix
run_in $t >/dev/null
check "from a terminal: the ordinary open app and the installer one are upgraded too" grep -qx "upgrade --cask closed-self pkg-self plain open-plain" $t/log/brew
check "from a terminal: an open app is still left to its own updater" grep -qx "behind, left to their own updater: open-self open-odd" $t/.local/state/mac-update/last

# 8a. Homebrew deletes the files of a cask's `uninstall` with sudo, so a cask that has such a file
#     on disk waits for a terminal; one whose files are not there is upgraded like any other.
h=$work/deletes; mkdir -p $h/fix "$h/Applications/Mail (Old) Uninstaller.app" $h/Library/Glob-1
print '{"casks":[{"name":"has-file"},{"name":"has-glob"},{"name":"no-file"}]}' > $h/fix/outdated.json
jq -n --arg h $h '{casks: [
  {token: "has-file", artifacts: [{uninstall: [{delete: "~/Applications/Mail (Old) Uninstaller.app"}]}, {app: ["Has File.app"]}]},
  {token: "has-glob", artifacts: [{uninstall: [{delete: ["/nonexistent/x", "\($h)/Library/Glob-*"]}]}, {app: ["Has Glob.app"]}]},
  {token: "no-file",  artifacts: [{uninstall: [{delete: ["~/Applications/Gone (1).app", "~/Library/None-*"]}]}, {app: ["No File.app"]}]}]}' > $h/fix/info.json
run_in $h --scheduled; rc=$?
check "uninstall deletes: the wait is not a failure" test $rc -eq 0
check "uninstall deletes: only the cask with nothing to delete is upgraded" grep -qx "upgrade --cask no-file" $h/log/brew
check "uninstall deletes: the others wait for a terminal" grep -q "^waiting for Touch ID.*has-file has-glob" $h/.local/state/mac-update/last
t=$work/deletes-terminal; mkdir -p $t; cp -R $h/fix $t/fix
run_in $t >/dev/null
check "uninstall deletes: from a terminal all are upgraded" grep -qx "upgrade --cask has-file has-glob no-file" $t/log/brew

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
# Five days on: it waits for the owner — a line in status and in the report, and
# still no failure. An app that caught up in the meantime drops out and its count starts anew.
old=$(date -v-5d +%F)
print "$old 8.0.0.0/8000000" > $s/since/lag-lag-behind
print "$old 3.0.0/300" > $s/since/lag-lag-open
print "$old -" > $s/since/lag-lag-unknown
app $h "Open Lag" tech.morgunov.openlag 3.0.1 301
print "$today 0 0" > $s/day
run_in $h --scheduled; rc=$?
check "installer: after five days status says what to run" grep -qx "behind, their own updater did not catch up (close the app, run mac-update in a terminal): lag-behind (5 d), lag-unknown (5 d)" $s/last
check "installer: and the report brings it up, the run being done" jq -e '.heartbeat == true and (.items | length == 4) and any(.items[]; .level == "warning" and (.text | contains("lag-behind (5 дн.)")) and (.text | contains("mac-update в терминале")))' $s/report.json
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
# One app of a batch fails: it alone is named, the others are upgraded and their count ends.
last=.local/state/mac-update/last
batch() {  # name, then VAR=value… → a fresh home $t, a run from a terminal
  t=$work/batch-$1; mkdir -p $t/.local/state/mac-update; cp -R $h/fix $h/Applications $t/; cp -R $s/since $t/.local/state/mac-update/
  ( export STUB_UPGRADE_FAIL=1 "${@:2}"; run_in $t >/dev/null )
}
batch one 'STUB_UPGRADE_LEFT={"casks":[{"name":"lag-behind"},{"name":"lag-open"}]}'
check "a batch: only the app that failed is named" grep -qx "result: FAILED — Homebrew, приложения: lag-behind" $t/$last
check "a batch: the failed one keeps its days, the upgraded one does not" zsh -c "[[ -e $t/.local/state/mac-update/since/lag-lag-behind && ! -e $t/.local/state/mac-update/since/lag-lag-unknown ]]"
batch gone 'STUB_UPGRADE_LEFT={"casks":[]}' STUB_UNINSTALLED=plain
check "a batch: an app that is not installed any more has failed" grep -qx "result: FAILED — Homebrew, приложения: plain" $t/$last
batch none 'STUB_UPGRADE_LEFT={"casks":[]}'
check "a batch: all upgraded, the command failed all the same" grep -qx "result: FAILED — Homebrew, приложения: обновлены, но команда закончилась ошибкой" $t/$last
batch nolist 'STUB_UPGRADE_LEFT=not a list'
check "a batch: no list to tell by — the whole batch is named" grep -qx "result: FAILED — Homebrew, приложения: plain, lag-behind, lag-unknown" $t/$last
# Homebrew gives no greedy list: the step says so, the ordinary cask is still upgraded.
t=$work/installer-nolist; mkdir -p $t/.local/state/mac-update/since; cp -R $h/fix $t/
print "$old 8.0.0.0/8000000" > $t/.local/state/mac-update/since/lag-lag-behind
STUB_GREEDY_FAIL=1 run_in $t --scheduled; rc=$?
check "installer: no greedy list is a failed step" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — Homebrew: нет списка приложений с установщиком' $t/.local/state/mac-update/last"
check "installer: no greedy list — its apps are «could not check»" jq -e 'any(.items[]; .name == "Приложения с установщиком" and .level == "unknown")' $t/.local/state/mac-update/report.json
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
check "adoption: what was taken over is no longer listed as left" zsh -c "grep -q '^in Homebrew, not taken over: ' $s/last && ! grep -q '^in Homebrew, not taken over: .*Mac Update Demo (' $s/last"

# 11. The root helper, on its own: what it is asked through its socket arrives here on a pipe.
#    It installs the vendor's own package and nothing else: the wrong Team ID, a cask outside
#    the allowlist, an unsigned or an unnotarized package, an older one than the last, a request
#    that is not a cask's name and a size — all refused, and the installer is not run.
label=tech.morgunov.mac-update-helper
as_root() {  # home, then the helper's arguments: the helper under that home's stand-in root
  local h=$1; shift
  HOME=$h STUB_LOG=$h/log STUB_FIX=$h/fix MAC_UPDATE_TEST_ROOT=${ROOT:-$h/root} MAC_UPDATE_TEST_BIN=$stubs zsh $helper "$@"
}
ask() {  # home, cask, package, the size to claim (its own by default) → the helper's answer
  # The whole talk at once: the request, the package, and the last word («go», or $ASK_SAYS)
  # the helper waits for once it is ready. Its answer is its last line.
  local out
  out=$({ print -r -- "v1 $2 ${4:-$(stat -f %z $3)}"; cat $3; print -r -- ${ASK_SAYS-go} } | as_root $1 serve)
  print -r -- ${out##*$'\n'}
}
package() {  # file, team, state, when it was signed; then the team in the certificate chain and the signer's name
  mkdir -p ${1:h}
  print -r -- "team=$2"$'\n'"state=$3"$'\n'"stamp=$4"$'\n'"chain=${5:-$2}"$'\n'"name=${6:-Test Vendor}" > $1
}
ran() { [[ -e $1/log/installer ]] && wc -l < $1/log/installer | tr -d ' ' || print 0 }   # times the installer ran
h=$work/helper; r=$short/alone; ROOT=$r; d=$r/var/db/$label; mkdir -p $h/log $h/fix $r/opt/homebrew/Caskroom/zoom/7.0
package $r/opt/homebrew/Caskroom/zoom/7.0/zoom.pkg BJ4HAAB9B3 notarized "2026-10-30 11:57:41 +0000"
package $r/opt/homebrew/Caskroom/tailscale-app/1.0/Tailscale.pkg W5364U7YZB notarized "2026-06-15 10:00:00 +0000"
package $r/opt/homebrew/Caskroom/garmin-express/8.0/Installer/Garmin.pkg 72ES32VZUA notarized "2026-12-16 08:00:00 +0000"
package $r/opt/homebrew/Caskroom/garmin-express/.metadata/8.0/stray.pkg 72ES32VZUA notarized "2027-01-01 00:00:00 +0000"
out=$(as_root $h install 2>&1)
check "helper install: the script and the allowlist are copied" zsh -c "cmp -s $helper $r/Library/PrivilegedHelperTools/$label && cmp -s ${here:h}/share/helper-allowlist $d/allowlist"
check "helper install: a valid LaunchDaemon that runs that copy, one run a connection" zsh -c "plutil -lint $r/Library/LaunchDaemons/$label.plist && grep -q '<string>$r/Library/PrivilegedHelperTools/$label</string>' $r/Library/LaunchDaemons/$label.plist && grep -q inetdCompatibility $r/Library/LaunchDaemons/$label.plist"
check "helper install: the socket is the installing account's alone" zsh -c "[[ \$(plutil -extract Sockets.Listeners.SockPathOwner raw $r/Library/LaunchDaemons/$label.plist) == $UID && \$(plutil -extract Sockets.Listeners.SockPathMode raw $r/Library/LaunchDaemons/$label.plist) == 384 ]]"
check "helper install: the work folder is closed to everybody else" test "$(stat -f %Lp $d/work)" = 700
check "helper install: it is loaded, says whom it trusts, and which cask it does not serve yet" eval 'grep -q "^bootstrap system " $h/log/launchctl && [[ $out == *"tailscale-app — team W5364U7YZB, only a package signed after 2026-06-15"* && $out == *"engine-dj — team XV2563R65Q, NOT served yet"* && ! -e $d/floor/engine-dj ]]'
check "helper install: the installer Homebrew kept sets the date nothing older passes" test "$(cat $d/floor/zoom)" = "$(date -j -u -f '%F %T %z' '2026-10-30 11:57:41 +0000' +%s)"
check "helper install: an installer kept in a folder of its own counts, Homebrew's own records do not" test "$(cat $d/floor/garmin-express)" = "$(date -j -u -f '%F %T %z' '2026-12-16 08:00:00 +0000' +%s)"
check "helper install: the socket launchd made is the installing account's alone" zsh -c "[[ -S $r/var/run/$label.sock && \$(stat -f '%u %Lp' $r/var/run/$label.sock) == '$UID 600' ]]"
mkdir -p $h/doorlog
out=$(STUB_SOCKET_MODE=666 HOME=$h STUB_LOG=$h/doorlog STUB_FIX=$h/fix MAC_UPDATE_TEST_ROOT=$short/door MAC_UPDATE_TEST_BIN=$stubs zsh $helper install 2>&1); rc=$?
check "helper install: a socket open to others is not left in place" eval '[[ $rc != 0 && $out == *"switched off again"* && ! -e $short/door/Library/LaunchDaemons/$label.plist && ! -e $short/door/var/run/$label.sock ]]'
n=$(grep -c '^bootstrap ' $h/log/launchctl)
as_root $h install >/dev/null 2>&1
check "helper install: a second one does not reload an unchanged daemon" test "$(grep -c '^bootstrap ' $h/log/launchctl)" -eq "$n"
p=$h/pkgs
package $p/good.pkg W5364U7YZB notarized "2026-11-12 22:43:46 +0000"
out=$(ask $h tailscale-app $p/good.pkg)
check "helper: the vendor's own package is installed" test "$out" = "ok tailscale-app W5364U7YZB $(date -j -u -f '%F %T %z' '2026-11-12 22:43:46 +0000' +%s)"
check "helper: the installer gets root's own copy, and the owner's name" grep -qx -- "-pkg $d/work/tailscale-app.pkg -target / USER=$(id -un)" $h/log/installer
check "helper: that copy is the package, byte for byte" cmp -s $p/good.pkg $h/log/installed.pkg
check "helper: nothing is left behind, and the date is remembered" zsh -c "[[ -z \$(ls -A $d/work) && -s $d/floor/tailscale-app ]]"
n=$(ran $h)
refused() {  # what the check is about, the words the answer must hold, then `ask`'s arguments after the home
  local what=$1 why=$2 out; shift 2
  out=$(ask $h "$@" 2>/dev/null)
  check "helper refuses $what" eval '[[ $out == refused:*$why* && $(ran $h) == $n ]]'
}
package $p/other-team.pkg ABCDE12345 notarized "2026-12-01 10:00:00 +0000"
refused "a package signed by another team" "signed by team ABCDE12345, the allowlist pins W5364U7YZB" tailscale-app $p/other-team.pkg
refused "the right package for the wrong cask" "the allowlist pins BJ4HAAB9B3" zoom $p/good.pkg
refused "a cask that is not in the allowlist" "not in the allowlist" some-other-cask $p/good.pkg
package $p/engine.pkg XV2563R65Q notarized "2026-12-01 10:00:00 +0000"
refused "a cask it keeps no date for" "no date is kept for this cask yet" engine-dj $p/engine.pkg
package $p/unsigned.pkg W5364U7YZB unsigned ""
refused "an unsigned package" "Gatekeeper does not accept" tailscale-app $p/unsigned.pkg
package $p/unnotarized.pkg W5364U7YZB unnotarized "2026-12-01 10:00:00 +0000"
refused "a signed package Apple has not notarized" "Gatekeeper does not accept" tailscale-app $p/unnotarized.pkg
package $p/named.pkg ABCDE12345 notarized "2026-12-01 10:00:00 +0000" ABCDE12345 "Tailscale Inc. (W5364U7YZB) Ltd"
refused "a signer whose name carries the pinned ID in brackets" "signed by team ABCDE12345" tailscale-app $p/named.pkg
package $p/two-faced.pkg W5364U7YZB notarized "2026-12-01 10:00:00 +0000" ABCDE12345
refused "a package the two signature checks read differently" "disagree" tailscale-app $p/two-faced.pkg
package $p/no-stamp.pkg W5364U7YZB notarized ""
refused "a package with no trusted timestamp" "no trusted timestamp" tailscale-app $p/no-stamp.pkg
package $p/older.pkg W5364U7YZB notarized "2026-06-01 10:00:00 +0000"
refused "a package older than the one installed before" "older than the package installed before" tailscale-app $p/older.pkg
STUB_GATEKEEPER_OFF=1 refused "everything while Gatekeeper is switched off" "Gatekeeper is switched off" tailscale-app $p/good.pkg
STUB_ASSESSMENTS_OFF=1 refused "everything while Gatekeeper says its assessments are disabled" "Gatekeeper is switched off" tailscale-app $p/good.pkg
# Path tricks. There is no path in a request, so they can only be tried on the cask's name
# and on the size.
for t in ../tailscale-app tailscale-app/../zoom /etc/tailscale-app '.' 'tailscale-app zoom' 'Tailscale-App' 'tailscale-app;id' '$(id)' "tailscale-app"$'\t'; do
  refused "a cask's name like «${t//$'\t'/<tab>}»" "" $t $p/good.pkg
done
refused "a path where the size belongs" "not a request" tailscale-app $p/good.pkg /etc/passwd
refused "a negative size" "not a request" tailscale-app $p/good.pkg -1
refused "an empty package" "no package of that size" tailscale-app $p/good.pkg 0
refused "a size beyond any installer" "no package of that size" tailscale-app $p/good.pkg 99999999999
refused "a package that stops short of its size" "did not arrive whole" tailscale-app $p/good.pkg 100000
out=$(print -r -- "v2 tailscale-app 10" | as_root $h serve)
check "helper refuses a request of another kind" test "$out" = "refused: not a request"
out=$({ print -n "v1 tailscale-app 5"; print -n '\0'; print " 7"; cat $p/good.pkg } | as_root $h serve)
check "helper refuses a request line with a zero byte in it" test "$out" = "refused: not a request"
out=$({ repeat 5000 print -n "tailscale-app "; print } | as_root $h serve)
check "helper refuses a request line that does not end" test "$out" = "refused: not a request"
out=$(as_root $h serve < /dev/null)
check "helper refuses silence" test "$out" = "refused: no request"
check "helper: no refusal ran the installer" test "$(ran $h)" = "$n"
# What lies at the place of root's copy beforehand — a link to somewhere else — is removed, not
# written through.
print keep > $h/target; ln -s $h/target $d/work/tailscale-app.pkg
package $p/newer.pkg W5364U7YZB notarized "2026-12-10 09:00:00 +0000"
out=$(ask $h tailscale-app $p/newer.pkg)
check "helper: a link planted where its copy goes is not followed" eval '[[ $out == "ok "* && $(<$h/target) == keep ]]'
# More bytes than the size says: only that many are taken, and that is what gets checked — the
# rest is no «go», so nothing is installed.
n=$(ran $h)
package $p/newer2.pkg W5364U7YZB notarized "2026-12-10 10:00:00 +0000"
{ cat $p/newer2.pkg; print "state=unsigned" } > $p/padded.pkg
out=$(ask $h tailscale-app $p/padded.pkg $(stat -f %z $p/newer2.pkg))
check "helper: bytes past the stated size are not part of the package, and no go-ahead either" eval '[[ $out == "refused: no go-ahead for the installer"* && $(ran $h) == $n ]]'
out=$(ASK_SAYS=stop ask $h tailscale-app $p/newer2.pkg)
check "helper: called off after the check, it installs nothing and keeps the date as it was" eval '[[ $out == "refused: called off"* && $(ran $h) == $n && $(<$d/floor/tailscale-app) == $(date -j -u -f "%F %T %z" "2026-12-10 09:00:00 +0000" +%s) ]]'
out=$(ask $h tailscale-app $p/newer2.pkg)
check "helper: with the go-ahead the same package is installed" eval '[[ $out == "ok "* ]] && cmp -s $p/newer2.pkg $h/log/installed.pkg'
n=$(ran $h)
( zmodload zsh/system; zsystem flock $d/lock && { : > $h/locked; sleep 20 } ) &
holder=$!
i=0; until [[ -e $h/locked ]] || (( ++i > 50 )); do sleep 0.1; done
refused "a second package while one is being installed" "busy with another package" tailscale-app $p/newer.pkg
: > $h/log/launchctl
out=$(HOME=$h STUB_LOG=$h/log MAC_UPDATE_TEST_ROOT=$r MAC_UPDATE_TEST_BIN=$stubs zsh $helper install 2>&1); rc=$?
check "helper install: not while a package is being installed — it says so and loads nothing" eval '(( rc )) && [[ $out == *"is installing a package right now"* ]] && ! grep -q "^bootstrap " $h/log/launchctl'
out=$(HOME=$h STUB_LOG=$h/log MAC_UPDATE_TEST_ROOT=$r MAC_UPDATE_TEST_BIN=$stubs zsh $helper uninstall 2>&1); rc=$?
check "helper uninstall: not while a package is being installed — it says so, stops and removes nothing" eval '(( rc )) && [[ $out == *"is installing a package right now"* ]] && ! grep -q "^bootout " $h/log/launchctl && [[ -e $r/Library/LaunchDaemons/$label.plist && -e $r/Library/PrivilegedHelperTools/$label && -d $d/work ]]'
kill $holder 2>/dev/null; wait $holder 2>/dev/null
package $p/newer3.pkg W5364U7YZB notarized "2026-12-10 11:00:00 +0000"
out=$(ask $h tailscale-app $p/newer3.pkg)
check "helper: the lock goes with the process that held it" eval '[[ $out == "ok "* ]]'
n=$(ran $h)
# A package is run once: asked for again, it is not run a second time.
out=$(ask $h tailscale-app $p/newer3.pkg)
check "helper: the same package again is answered, not run again" eval '[[ $out == "same tailscale-app W5364U7YZB "<-> && $(ran $h) == $n ]]'
# The date a package sets is written down before its installer runs.
package $p/newer4.pkg W5364U7YZB notarized "2026-12-10 12:00:00 +0000"
chmod 555 $d/floor
refused "a package whose date it cannot write down" "cannot be written down" tailscale-app $p/newer4.pkg
chmod 755 $d/floor
package $p/zoom.pkg BJ4HAAB9B3 notarized "2026-12-11 09:00:00 +0000"
out=$(STUB_INSTALLER_FAIL=1 ask $h zoom $p/zoom.pkg)
n=$(ran $h)
check "helper: an installer that fails is a failure" eval '[[ $out == "failed: the installer ended with code 1" && ! -e $d/floor/zoom.new ]]'
out=$(ask $h zoom $p/zoom.pkg)
check "helper: a package whose installer failed is not run a second time either" eval '[[ $out == "same zoom BJ4HAAB9B3 "<-> && $(ran $h) == $n ]]'
check "helper: its log says what it did and what it refused" zsh -c "grep -q '] tailscale-app: installed$' $r/Library/Logs/$label.log && grep -q '] refused tailscale-app: signed by team ABCDE12345' $r/Library/Logs/$label.log"
# An allowlist somebody else could write is not policy.
n=$(ran $h)
chmod 666 $d/allowlist
refused "everything when its allowlist is writable by others" "the allowlist is not root's own" tailscale-app $p/newer.pkg
chmod 644 $d/allowlist
mkdir -p $h/repo/bin $h/repo/share; cp $helper $h/repo/bin/
print "tailscale-app W5364U7YZB"$'\n'"tailscale-app ABCDE12345" > $h/repo/share/helper-allowlist
check "helper install: an allowlist that names a cask twice is not installed" zsh -c "! MAC_UPDATE_TEST_ROOT=$h/root2 MAC_UPDATE_TEST_BIN=$stubs STUB_LOG=$h/log zsh $h/repo/bin/mac-update-helper install && [[ ! -e $h/root2/var/db/$label/allowlist && ! -e $h/root2/Library/LaunchDaemons/$label.plist ]]"
as_root $h uninstall >/dev/null
check "helper uninstall: the daemon, the script and its folder are gone, the log stays" zsh -c "[[ ! -e $r/Library/LaunchDaemons/$label.plist && ! -e $r/Library/PrivilegedHelperTools/$label && ! -e $d && -e $r/Library/Logs/$label.log ]] && grep -q '^bootout system/$label' $h/log/launchctl"

# 12. A scheduled run with the root helper installed. launchd is played by a loop that hands
#    every connection to the socket over to `mac-update-helper serve`, as the daemon's plist
#    asks for. A cask from a .pkg in the helper's allowlist is fetched and handed over — one
#    whose app updates itself at once, not after LAG_DAYS; from a disk image too — and Homebrew's
#    record follows. An open app still waits; a cask outside the allowlist, or one that does
#    more than run a .pkg, waits for Touch ID as before; what the helper refuses is a failed
#    step, tried once a day. No step calls sudo.
h=$work/wired; r=$short/root; ROOT=$r; s=$h/.local/state/mac-update; mkdir -p $h/fix/downloads $h/fix/receipts $h/log
# The installers Homebrew keeps of the versions on this Mac: they give the helper its dates.
for t id in tailscale-app W5364U7YZB amneziavpn X7UJ388FXK engine-dj XV2563R65Q zoom BJ4HAAB9B3 garmin-express 72ES32VZUA; do
  package $r/opt/homebrew/Caskroom/$t/0.9/$t.pkg $id notarized "2026-06-01 00:00:00 +0000"
done
ROOT=$r as_root $h install >/dev/null 2>&1
command rm -f $r/var/run/$label.sock   # the stand-in launchd only made it; here it is listened on
( zmodload zsh/net/socket; zsocket -l $r/var/run/$label.sock || exit 1
  l=$REPLY
  while zsocket -a $l; do
    c=$REPLY
    ROOT=$r as_root $h serve <&$c >&$c 2>/dev/null
    exec {c}>&-
  done ) &
listener=$!
n=0; until [[ -S $r/var/run/$label.sock ]] || (( ++n > 50 )); do sleep 0.1; done
app $h "Tail"       io.tailscale.ipn.macsys 1.0 1
app $h "Open Zoom"  us.zoom.xos             7.0 7
app $h "Amnezia"    org.amnezia.app         5.0 5
app $h "Open Garmin" com.garmin.renu.client 8.0 8
app $h "Engine"     com.engine.dj           5.3 5
cask() {  # token, the version Homebrew recorded: a Caskroom entry with the installer of that version in it
  mkdir -p $h/fix/Caskroom/$1/$2 $h/fix/Caskroom/$1/.metadata/$2/20261201000000.000/Casks
  print old > $h/fix/Caskroom/$1/$2/$1-$2.pkg
  print '{"source":{"version":"'$2'","tap":"homebrew/cask"},"uninstall_artifacts":[{"uninstall":[{"pkgutil":"old.id"}]}],"time":1}' > $h/fix/Caskroom/$1/.metadata/INSTALL_RECEIPT.json
}
cask tailscale-app 1.0; cask amneziavpn 5.0; cask engine-dj 5.3; cask zoom 7.0
package $h/fix/downloads/tailscale-app.pkg W5364U7YZB notarized "2026-12-10 09:00:00 +0000"
mkdir -p $h/fix/image; package "$h/fix/image/Amnezia Setup.pkg" X7UJ388FXK notarized "2026-12-10 09:00:00 +0000"
print -r -- $h/fix/image > $h/fix/downloads/amneziavpn.dmg
package $h/fix/downloads/engine-dj.pkg ABCDE12345 notarized "2026-12-10 09:00:00 +0000"
print "Applications/Amnezia.app" > $h/fix/receipts/org.amnezia.pkg; print / > $h/fix/receipts/org.amnezia.pkg.location   # installed from the root of the disk
# What the vendor's installer does: the app on disk is the new version afterwards.
print 'case $2 in
  *tailscale-app.pkg) print 2.0 > ${STUB_FIX:h}/Applications/Tail.app/Contents/CFBundleShortVersionString ;;
  *amneziavpn.pkg) print 5.1 > ${STUB_FIX:h}/Applications/Amnezia.app/Contents/CFBundleShortVersionString ;;
  *engine-dj.pkg) print 5.4 > ${STUB_FIX:h}/Applications/Engine.app/Contents/CFBundleShortVersionString ;;
esac' > $h/fix/on-install
print '{"casks":[{"name":"amneziavpn"},{"name":"engine-dj"},{"name":"stranger"},{"name":"scripted"},{"name":"homeless"}]}' > $h/fix/outdated.json
print '{"casks":[{"name":"amneziavpn"},{"name":"engine-dj"},{"name":"stranger"},{"name":"scripted"},{"name":"homeless"},{"name":"tailscale-app"},{"name":"zoom"},{"name":"garmin-express"}]}' > $h/fix/outdated-greedy.json
jq -n '{casks: [
  {token: "tailscale-app", auto_updates: true, version: "2.0", artifacts: [{uninstall: [{quit: "io.tailscale.ipn.macsys", pkgutil: "com.tailscale.ipn.macsys", delete: ["/usr/local/bin/tailscale", "/Library/Helpers/Open Elsewhere.app"]}]}, {pkg: ["Tailscale-2.0.pkg"]},
    {postflight_steps: [{steps: [{type: "terminate_process", name: "/Applications/Tail.app", match: "full", attempts: 3}]}]}]},
  {token: "zoom",          auto_updates: true, version: "7.1", artifacts: [{uninstall: [{signal: ["KILL", "us.zoom.xos"], delete: ["/Applications/Open Zoom.app"]}]}, {pkg: ["zoomusInstallerFull.pkg"]}]},
  {token: "garmin-express", auto_updates: true, version: "8.1", artifacts: [{uninstall: [{quit: "com.garmin.renu.client"}]}, {pkg: ["Install Garmin Express.pkg"]}]},
  {token: "amneziavpn",    auto_updates: false, version: "5.1", artifacts: [{uninstall: [{pkgutil: ["org.amnezia.pkg", "org.amnezia.none"]}]}, {pkg: ["Amnezia Setup.pkg"]}]},
  {token: "engine-dj",     auto_updates: false, version: "5.4,abc", artifacts: [{uninstall: [{delete: "/Applications/Engine.app"}]}, {pkg: ["Engine Setup.pkg"]}]},
  {token: "stranger",      auto_updates: false, version: "1.1", artifacts: [{uninstall: [{delete: "/Applications/Stranger.app"}]}, {pkg: ["Stranger.pkg"]}]},
  {token: "scripted",      auto_updates: false, version: "1.1", artifacts: [{uninstall: [{delete: "/Applications/Scripted.app"}]}, {pkg: ["Scripted.pkg", {choices: []}]}]},
  {token: "homeless",      auto_updates: false, version: "1.1", artifacts: [{uninstall: [{delete: "/Applications/Homeless.app"}]}, {pkg: ["Homeless.pkg"]}]}]}' > $h/fix/info.json
print "scripted ABCDE12345" >> $r/var/db/$label/allowlist   # in the allowlist, and still not the helper's to install
print 1 > $r/var/db/$label/floor/scripted
print "undated ABCDE12345" >> $r/var/db/$label/allowlist    # in the allowlist, and the helper keeps no date for it
print "homeless ABCDE12345" >> $r/var/db/$label/allowlist   # in the allowlist, and its app is nowhere to be looked at
print 1 > $r/var/db/$label/floor/homeless
MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
lg=$h/Library/Logs/mac-update/$today.log
check "wired: the cask whose app updates itself goes to the helper at once, and so does the plain one" grep -qx "installed by the root helper: tailscale-app amneziavpn" $s/last
check "wired: the installers are fetched by Homebrew, never upgraded by it" zsh -c "grep -qx 'fetch --cask tailscale-app' $h/log/brew && grep -qx 'fetch --cask amneziavpn' $h/log/brew && ! grep -q '^upgrade --cask' $h/log/brew"
check "wired: the helper ran each installer once, from root's copy" zsh -c "[[ \$(grep -c . $h/log/installer) == 2 ]] && grep -q -- '-pkg $r/var/db/$label/work/tailscale-app.pkg -target /' $h/log/installer"
check "wired: a package inside a disk image is found by the name its cask gives it, and the image is let go" zsh -c "grep -q -- '-pkg $r/var/db/$label/work/amneziavpn.pkg' $h/log/installer && grep -q '^detach ' $h/log/hdiutil"
check "wired: Homebrew's record follows — the folders, the receipt, the installer it keeps" zsh -c "[[ -d $h/fix/Caskroom/tailscale-app/2.0 && -d $h/fix/Caskroom/tailscale-app/.metadata/2.0 && ! -e $h/fix/Caskroom/tailscale-app/1.0 && ! -e $h/fix/Caskroom/tailscale-app/.metadata/1.0 ]] && jq -e '.source.version == \"2.0\" and .source.tap == \"homebrew/cask\"' $h/fix/Caskroom/tailscale-app/.metadata/INSTALL_RECEIPT.json && cmp -s $h/fix/downloads/tailscale-app.pkg $h/fix/Caskroom/tailscale-app/2.0/Tailscale-2.0.pkg && [[ ! -e $h/fix/Caskroom/tailscale-app/2.0/tailscale-app-1.0.pkg ]]"
check "wired: the receipt gets the version and how to uninstall it" zsh -c "jq -e '.source.version == \"2.0\" and .uninstall_artifacts[0].uninstall[0].pkgutil == \"com.tailscale.ipn.macsys\" and (.uninstall_artifacts | length) == 1' $h/fix/Caskroom/tailscale-app/.metadata/INSTALL_RECEIPT.json >/dev/null"
check "wired: an app known only from the package's receipt is looked at after the installer too" zsh -c "grep -q 'casks: Homebrew now records amneziavpn at 5.1' $lg && [[ \$(<$h/Applications/Amnezia.app/Contents/CFBundleShortVersionString) == 5.1 ]]"
check "wired: the app its installer opens is closed again, as its cask asks" grep -qx -- "-f -- /Applications/Tail.app" $h/log/pkill
check "wired: an open app is not replaced — named, and left to its own updater" zsh -c "grep -qx 'behind, left to their own updater: zoom garmin-express' $s/last && grep -q 'casks: zoom waits — Open Zoom.app is open' $lg"
check "wired: an app outside the Applications folders does not count as the cask's open app" zsh -c "! grep -q 'Open Elsewhere' $lg"
check "wired: a cask outside the allowlist, or doing more than run a .pkg, waits for Touch ID" grep -qx "waiting for Touch ID (run mac-update in a terminal): stranger scripted homeless" $s/last
check "wired: a cask whose app is not in the Applications folders is not the helper's either" zsh -c "grep -q 'casks: homeless is not given to the helper — its app is not in the Applications folders' $lg && ! grep -q 'fetch --cask homeless' $h/log/brew"
check "wired: what the helper refuses is a failed step that says why" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — помощник, engine-dj: refused: signed by team ABCDE12345, the allowlist pins XV2563R65Q' $s/last"
check "wired: a refused cask keeps Homebrew's record as it was" test -d $h/fix/Caskroom/engine-dj/5.3
check "wired: no step called sudo" test ! -e $h/log/sudo
out=$(MAC_UPDATE_TEST_ROOT=$r run_in $h status)
check "wired: status says the helper is installed, for which casks, and what it last did" eval '[[ $out == *"root helper: installed — runs the vendor'"'"'s signed installer for: amneziavpn, engine-dj, garmin-express, homeless, scripted, tailscale-app, zoom"* && $out == *"] amneziavpn: installed"* ]]'
check "wired: status names the cask the helper does not serve yet" eval '[[ $out == *"root helper: not served yet (upgrade or reinstall once from a terminal, then install the helper again): undated"* ]]'
# The same day again: the failed step is tried again, the refused installer is not sent again;
# the casks the helper installed are no longer behind.
print '{"casks":[{"name":"engine-dj"},{"name":"stranger"},{"name":"scripted"}]}' > $h/fix/outdated.json
print '{"casks":[{"name":"engine-dj"},{"name":"stranger"},{"name":"scripted"},{"name":"zoom"},{"name":"garmin-express"}]}' > $h/fix/outdated-greedy.json
n=$(grep -c 'refused engine-dj' $r/Library/Logs/$label.log)
MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled
check "wired: a refused installer is not sent a second time the same day" zsh -c "[[ \$(grep -c 'refused engine-dj' $r/Library/Logs/$label.log) == $n ]] && grep -q '^result: FAILED — помощник, engine-dj: refused' $s/last && [[ \$(cat $s/day) == '$today 2 0' ]]"
# A download that failed is another matter: nothing was sent, so the next try downloads again.
t=$work/wired-fetch; mkdir -p $t/log; cp -R $h/fix $h/Applications $t/
print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated.json; print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated-greedy.json
command rm -rf $t/fix/Caskroom/amneziavpn; ( h=$t; cask amneziavpn 5.0 )
STUB_FETCH_FAIL=1 MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled
check "wired: a download that failed is a failed step, and is not held against the installer" zsh -c "grep -q '^result: FAILED — помощник, amneziavpn: установщик не скачался' $t/.local/state/mac-update/last && [[ ! -e $t/.local/state/mac-update/helper/amneziavpn.failed ]]"
# The app is opened while its installer is being fetched: nothing is sent, the cask waits.
t=$work/wired-late; mkdir -p $t/log; cp -R $h/fix $h/Applications $t/
print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated.json; print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated-greedy.json
command rm -rf $t/fix/Caskroom/amneziavpn; ( h=$t; cask amneziavpn 5.0 )
print Amnezia > $t/fix/opens-late
n=$(grep -c 'amneziavpn.pkg' $h/log/installer)
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "wired: an app opened while its installer was fetched is not replaced — the cask waits, nothing failed" zsh -c "(( $rc == 0 )) && [[ \$(grep -c 'amneziavpn.pkg' $h/log/installer) == $n ]] && grep -qx 'waiting for the app to be closed: amneziavpn (Amnezia.app)' $t/.local/state/mac-update/last && [[ -d $t/fix/Caskroom/amneziavpn/5.0 && ! -e $t/.local/state/mac-update/helper/amneziavpn.failed ]]"
# Opened later still — while the package was on its way to the helper and being checked: the
# helper asks before it runs the installer, and is called off.
command rm -f $t/fix/opens-late $r/assessed; print Amnezia > $t/fix/opens-on-check
print 5.0 > $t/Applications/Amnezia.app/Contents/CFBundleShortVersionString
package "$h/fix/image/Amnezia Setup.pkg" X7UJ388FXK notarized "2026-12-10 21:00:00 +0000"
print "$today 0 0" > $t/.local/state/mac-update/day
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "wired: an app opened while its package was being checked is not replaced — the helper is called off" zsh -c "(( $rc == 0 )) && [[ \$(grep -c 'amneziavpn.pkg' $h/log/installer) == $n ]] && grep -qx 'waiting for the app to be closed: amneziavpn (Amnezia.app)' $t/.local/state/mac-update/last && grep -q 'refused amneziavpn: called off' $r/Library/Logs/$label.log"
# A cask the owner pinned in Homebrew is nobody's to upgrade, and it waits for nothing: no
# Touch ID, no days counted, no warning. Status names it.
command rm -f $t/fix/opens-on-check
print '{"casks":[{"name":"amneziavpn","pinned":true}]}' > $t/fix/outdated.json
print '{"casks":[{"name":"amneziavpn","pinned":true},{"name":"garmin-express","pinned":true},{"name":"zoom","pinned":true}]}' > $t/fix/outdated-greedy.json
print 7.1 > "$t/Applications/Open Zoom.app/Contents/CFBundleShortVersionString"   # updated itself: only its record is old
mkdir -p $t/.local/state/mac-update/since; print "$(date -v-9d +%F) 8.0/8" > $t/.local/state/mac-update/since/lag-garmin-express
print "$today 0 0" > $t/.local/state/mac-update/day
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "pinned: not given to the helper, not waiting; named in status only while behind on disk; the run is clean" zsh -c "(( $rc == 0 )) && [[ \$(grep -c 'amneziavpn.pkg' $h/log/installer) == $n ]] && grep -qx 'pinned in Homebrew, left at their version: garmin-express amneziavpn' $t/.local/state/mac-update/last && ! grep -q '^waiting for Touch ID\|^behind' $t/.local/state/mac-update/last && jq -e '.heartbeat == true' $t/.local/state/mac-update/report.json"
run_in $t >/dev/null
check "pinned: a run from a terminal leaves them alone too" zsh -c "! grep -q 'upgrade --cask' $t/log/brew && grep -q '^pinned in Homebrew' $t/.local/state/mac-update/last"
# A cask that also puts something in place besides its .pkg (a link to a command) is Homebrew's.
t=$work/wired-linked; mkdir -p $t/log; cp -R $h/fix $h/Applications $t/
print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated.json; print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated-greedy.json
command rm -rf $t/fix/Caskroom/amneziavpn; ( h=$t; cask amneziavpn 5.0 )
jq '(.casks[] | select(.token == "amneziavpn") | .artifacts) += [{binary: ["/Applications/Amnezia.app/Contents/MacOS/amnezia"]}]' $t/fix/info.json > $t/fix/info.new && mv $t/fix/info.new $t/fix/info.json
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "wired: a cask that installs more than its one .pkg is not the helper's — it waits for Touch ID" zsh -c "(( $rc == 0 )) && grep -qx 'waiting for Touch ID (run mac-update in a terminal): amneziavpn' $t/.local/state/mac-update/last && ! grep -q 'fetch --cask' $t/log/brew"
# Homebrew's record does not follow (here: it does not go by the folders' names). The folders go
# back as they were, the run says so, and the installer is not run a second time for that
# version: later runs only try the record again, and status lists the cask until it follows.
# (The stand-in installer changes the apps of the home the listener serves, so that home's are used.)
t=$work/wired-stale; mkdir -p $t/log; cp -R $h/fix $t/; ln -s $h/Applications $t/Applications
print 5.0 > $h/Applications/Amnezia.app/Contents/CFBundleShortVersionString
print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated.json; print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated-greedy.json
command rm -rf $t/fix/Caskroom/amneziavpn; ( h=$t; cask amneziavpn 5.0 )
n=$(grep -c 'amneziavpn.pkg' $h/log/installer)
package "$h/fix/image/Amnezia Setup.pkg" X7UJ388FXK notarized "2026-12-11 09:00:00 +0000"   # a newer one than the helper ran before
STUB_RECORD_STUCK=5.0 MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "stale record: the install counts, the record is a failed step, the folders are back as they were" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — amneziavpn обновлён, а Homebrew помнит прежнюю версию' $t/.local/state/mac-update/last && grep -qx 'installed by the root helper: amneziavpn' $t/.local/state/mac-update/last && [[ -d $t/fix/Caskroom/amneziavpn/5.0 && -d $t/fix/Caskroom/amneziavpn/.metadata/5.0 && ! -e $t/fix/Caskroom/amneziavpn/5.1 && -e $t/fix/Caskroom/amneziavpn/5.0/amneziavpn-5.0.pkg ]]"
STUB_RECORD_STUCK=5.0 MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "stale record: the installer is not run again for that version, and status lists the cask" zsh -c "(( $rc == 0 )) && [[ \$(grep -c 'amneziavpn.pkg' $h/log/installer) == $(( n + 1 )) ]] && grep -q '^installed by the root helper earlier, Homebrew still records the version before .*: amneziavpn\$' $t/.local/state/mac-update/last"
print "$today 0 0" > $t/.local/state/mac-update/day
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled
check "stale record: a later run moves the record once Homebrew goes along" zsh -c "[[ -d $t/fix/Caskroom/amneziavpn/.metadata/5.1 && \$(grep -c 'amneziavpn.pkg' $h/log/installer) == $(( n + 1 )) ]] && ! grep -q 'Homebrew still records' $t/.local/state/mac-update/last"
# The app is closed and five days have passed for the other: the helper takes the closed one,
# the open one is reported with the app that holds it — and all it asks is to close it.
command rm -rf "$h/Applications/Open Zoom.app"; app $h "Zoom" us.zoom.xos 7.0 7
jq '(.casks[] | select(.token == "zoom") | .artifacts[0].uninstall[0].delete) = ["/Applications/Zoom.app"]' $h/fix/info.json > $h/fix/info.new && mv $h/fix/info.new $h/fix/info.json
package $h/fix/downloads/zoom.pkg BJ4HAAB9B3 notarized "2026-12-12 09:00:00 +0000"
print "$(date -v-5d +%F) 8.0/8" > $s/since/lag-garmin-express
print 'case $2 in
  *zoom.pkg) print 7.1 > ${STUB_FIX:h}/Applications/Zoom.app/Contents/CFBundleShortVersionString ;;
  *engine-dj.pkg) print 5.4 > ${STUB_FIX:h}/Applications/Engine.app/Contents/CFBundleShortVersionString ;;
esac' > $h/fix/on-install
command rm -f $s/helper/engine-dj.failed; package $h/fix/downloads/engine-dj.pkg XV2563R65Q notarized "2026-12-10 09:00:00 +0000"
print "$today 0 0" > $s/day
MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "wired: once its app is closed the cask is upgraded, and the corrected installer passes" zsh -c "(( $rc == 0 )) && grep -qx 'installed by the root helper: zoom engine-dj' $s/last"
check "wired: a version with a comma in it is recorded too" test -d "$h/fix/Caskroom/engine-dj/.metadata/5.4,abc"
check "wired: after five days the open app is reported — to be closed, no terminal needed" zsh -c "grep -qx 'behind, their own updater did not catch up (close the app, the next scheduled run upgrades it): garmin-express (5 d, Open Garmin.app is open)' $s/last && jq -e '.heartbeat == true and any(.items[]; .level == \"warning\" and (.text | contains(\"обновятся при следующем прогоне\")) and (.text | contains(\"открыто Open Garmin.app\")))' $s/report.json"
# The app is put back to an older version after the helper installed the new one: it is behind,
# whatever the helper's own note says, and goes to the helper again — which does not run the
# same package twice, so the run says the app is behind and leaves it to the owner.
print 1.0 > $h/Applications/Tail.app/Contents/CFBundleShortVersionString
print 'case $2 in *tailscale-app.pkg) print 2.0 > ${STUB_FIX:h}/Applications/Tail.app/Contents/CFBundleShortVersionString ;; esac' > $h/fix/on-install
print '{"casks":[{"name":"tailscale-app"}]}' > $h/fix/outdated-greedy.json; print '{"casks":[]}' > $h/fix/outdated.json
n=$(grep -c 'tailscale-app.pkg' $h/log/installer)
print "$today 0 0" > $s/day
MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "wired: an app put back to an older version is not taken for a stale record, and the same package is not run twice" zsh -c "(( $rc != 0 )) && [[ \$(grep -c 'tailscale-app.pkg' $h/log/installer) == $n ]] && grep -q '^result: FAILED — помощник, tailscale-app: помощник не запускает один пакет дважды, а приложение на 1.0/1' $s/last && grep -q 'tailscale-app: not newer than the package on record' $r/Library/Logs/$label.log"
check "wired: what only a terminal can upgrade is a warning, not «tried again»" jq -e '.heartbeat == true and any(.items[]; .level == "warning" and (.text | contains("tailscale-app") and contains("mac-update в терминале")))' $h/.local/state/mac-update/report.json
check "wired: and nothing in the report promises to try it again" jq -e 'all(.items[]; .text | contains("повторю сам") | not)' $h/.local/state/mac-update/report.json
# An installer that ran and left the app where it was is a failure, not an upgrade.
t=$work/wired-stuck; mkdir -p $t/log; cp -R $h/fix $h/Applications $t/
command rm -rf $t/fix/Caskroom/zoom; ( h=$t; cask zoom 7.0 )
print 7.0 > $t/Applications/Zoom.app/Contents/CFBundleShortVersionString
print ': nothing' > $t/fix/on-install
package $t/fix/downloads/zoom.pkg BJ4HAAB9B3 notarized "2026-12-13 09:00:00 +0000"
kill $listener 2>/dev/null; wait $listener 2>/dev/null; command rm -f $r/var/run/$label.sock
( zmodload zsh/net/socket; zsocket -l $r/var/run/$label.sock || exit 1
  l=$REPLY
  while zsocket -a $l; do
    c=$REPLY
    ROOT=$r as_root $t serve <&$c >&$c 2>/dev/null
    exec {c}>&-
  done ) &
listener=$!
n=0; until [[ -S $r/var/run/$label.sock ]] || (( ++n > 50 )); do sleep 0.1; done
print '{"casks":[{"name":"zoom"}]}' > $t/fix/outdated-greedy.json; print '{"casks":[]}' > $t/fix/outdated.json
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "wired: an installer that left the app at the old version is a failed step, and nothing is recorded" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — помощник, zoom: установщик отработал, а приложение осталось на 7.0/7' $t/.local/state/mac-update/last && [[ -d $t/fix/Caskroom/zoom/7.0 && ! -e $t/.local/state/mac-update/helper/zoom ]]"
check "wired: that is a warning from the first day" jq -e 'any(.items[]; .level == "warning" and (.text | contains("zoom") and contains("mac-update в терминале")))' $t/.local/state/mac-update/report.json
# The same for an app known only from the package's receipt; and an installer after which the
# app is not there at all is no upgrade either.
print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated.json; print '{"casks":[{"name":"amneziavpn"}]}' > $t/fix/outdated-greedy.json
command rm -rf $t/fix/Caskroom/amneziavpn; ( h=$t; cask amneziavpn 5.0 )
print 5.0 > $t/Applications/Amnezia.app/Contents/CFBundleShortVersionString
package "$h/fix/image/Amnezia Setup.pkg" X7UJ388FXK notarized "2026-12-12 09:00:00 +0000"
print "$today 0 0" > $t/.local/state/mac-update/day
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "wired: so is one that left an app known from its receipt at the old version" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — помощник, amneziavpn: установщик отработал, а приложение осталось на 5.0/5' $t/.local/state/mac-update/last && [[ -d $t/fix/Caskroom/amneziavpn/5.0 ]]"
print 'command rm -rf ${STUB_FIX:h}/Applications/Amnezia.app' > $t/fix/on-install
package "$h/fix/image/Amnezia Setup.pkg" X7UJ388FXK notarized "2026-12-13 09:00:00 +0000"
command rm -f $t/.local/state/mac-update/helper/amneziavpn.failed; print "$today 0 0" > $t/.local/state/mac-update/day
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "wired: an installer after which the app is gone is a failed step, and nothing is recorded" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — помощник, amneziavpn: установщик отработал, а приложения «Amnezia.app» после него нет' $t/.local/state/mac-update/last && [[ -d $t/fix/Caskroom/amneziavpn/5.0 && ! -e $t/.local/state/mac-update/helper/amneziavpn ]]"
# An app that is at the cask's version already — the answer to an earlier install was lost, say —
# is sent nothing: Homebrew's record is set right, and nothing is reported as upgraded.
app $t "Amnezia" org.amnezia.app 5.1 5
print ': nothing' > $t/fix/on-install
command rm -f $t/.local/state/mac-update/helper/amneziavpn.failed; print "$today 0 0" > $t/.local/state/mac-update/day
n=$(grep -c 'amneziavpn.pkg' $t/log/installer)
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "wired: an app already at the cask's version is sent nothing, and Homebrew's record is set right" zsh -c "(( $rc == 0 )) && [[ \$(grep -c 'amneziavpn.pkg' $t/log/installer) == $n ]] && [[ -d $t/fix/Caskroom/amneziavpn/5.1 && ! -e $t/fix/Caskroom/amneziavpn/5.0 ]] && ! grep -q '^installed by the root helper' $t/.local/state/mac-update/last"
# The helper's answer says nothing good, yet its installer had replaced the app, and the app's
# version cannot be compared with the cask's («5.4,abc»): what changed on disk counts. The step
# failed, Homebrew's record follows, and the next day there is nothing left to fail.
print '{"casks":[{"name":"engine-dj"}]}' > $t/fix/outdated.json; cp $t/fix/outdated.json $t/fix/outdated-greedy.json
engine_back() {  # Homebrew records 5.3 again, and a new day begins
  command rm -rf $t/fix/Caskroom/engine-dj; ( h=$t; cask engine-dj 5.3 )
  command rm -f $t/.local/state/mac-update/helper/engine-dj{,.failed}; print "$today 0 0" > $t/.local/state/mac-update/day
}
jq '(.casks[] | select(.token == "engine-dj") | .version) = "5.4-r2,abc"' $t/fix/info.json > $t/fix/info.new && mv $t/fix/info.new $t/fix/info.json
engine_back; app $t "Engine" com.engine.dj 5.3 5; command rm -f $t/.local/state/mac-update/helper/engine-dj.sent
package $t/fix/downloads/engine-dj.pkg XV2563R65Q notarized "2026-12-14 09:00:00 +0000"
print 'print 5.4 > ${STUB_FIX:h}/Applications/Engine.app/Contents/CFBundleShortVersionString; STUB_INSTALLER_FAIL=1' > $t/fix/on-install
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "lost answer: an app that changed is recorded though its version cannot be compared, the step failed" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — помощник, engine-dj: failed: the installer ended' $t/.local/state/mac-update/last && [[ -d '$t/fix/Caskroom/engine-dj/5.4-r2,abc' && ! -e $t/.local/state/mac-update/helper/engine-dj.sent ]]"
check "lost answer: an app that did change asks for no terminal" jq -e 'all(.items[]; .level != "warning")' $t/.local/state/mac-update/report.json
# The run itself was cut off after «go»: only its note is left. The helper answers «same».
engine_back; print "5.4-r2,abc 5.3/5" > $t/.local/state/mac-update/helper/engine-dj.sent
n=$(grep -c 'engine-dj.pkg' $t/log/installer)
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "lost answer: after a run cut short the note tells the app was installed — recorded, clean, not run again" zsh -c "(( $rc == 0 )) && [[ \$(grep -c 'engine-dj.pkg' $t/log/installer) == $n && -d '$t/fix/Caskroom/engine-dj/5.4-r2,abc' ]] && ! grep -q '^installed by the root helper' $t/.local/state/mac-update/last"
# Nothing on disk changed since «go»: that is a failure, and its words do not claim an installer ran now.
engine_back; print "5.4-r2,abc 5.4/5" > $t/.local/state/mac-update/helper/engine-dj.sent
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "lost answer: with nothing changed on disk the step fails, says why, and nothing is recorded" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — помощник, engine-dj: помощник уже запускал этот пакет и второй раз не запускает, а версию приложения (5.4/5) не сверить' $t/.local/state/mac-update/last && [[ -d $t/fix/Caskroom/engine-dj/5.3 ]]"
# A note of another version says nothing about this one.
engine_back; print "5.3-r9,abc 5.2/5" > $t/.local/state/mac-update/helper/engine-dj.sent
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "lost answer: a note of another version is not taken for this one" zsh -c "(( $rc != 0 )) && [[ -d $t/fix/Caskroom/engine-dj/5.3 ]]"
# An installer that failed and left an app whose version cannot be read: nothing is recorded. Nor
# is a note kept once the helper has answered — what the app's own updater does later is not
# the installer's work.
engine_back; app $t "Engine" com.engine.dj 5.3 5
package $t/fix/downloads/engine-dj.pkg XV2563R65Q notarized "2026-12-15 09:00:00 +0000"
print 'command rm -f ${STUB_FIX:h}/Applications/Engine.app/Contents/CFBundle*Version*; STUB_INSTALLER_FAIL=1' > $t/fix/on-install
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "bad answer: an app left with no readable version is not recorded, and no note is kept" zsh -c "(( $rc != 0 )) && [[ -d $t/fix/Caskroom/engine-dj/5.3 && ! -e $t/.local/state/mac-update/helper/engine-dj.sent ]]"
engine_back
package $t/fix/downloads/engine-dj.pkg XV2563R65Q notarized "2026-12-16 09:00:00 +0000"
print ': nothing' > $t/fix/on-install
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "good answer: an app with no readable version is a failed step all the same" zsh -c "(( $rc != 0 )) && grep -q '^result: FAILED — помощник, engine-dj: установщик отработал, а версию приложения после него не прочитать' $t/.local/state/mac-update/last && [[ -d $t/fix/Caskroom/engine-dj/5.3 ]]"
engine_back; app $t "Engine" com.engine.dj 5.3.1 6
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "after an answer: what the app's own updater did later is not taken for the installer's work" zsh -c "(( $rc != 0 )) && [[ -d $t/fix/Caskroom/engine-dj/5.3 ]]"
kill $listener 2>/dev/null; wait $listener 2>/dev/null; listener=
# Without the helper — no socket — the same casks are handled as before it existed.
t=$work/unwired; mkdir -p $t/log; cp -R $h/fix $h/Applications $t/
command rm -f $r/var/run/$label.sock
print '{"casks":[{"name":"amneziavpn"},{"name":"stranger"}]}' > $t/fix/outdated.json
print '{"casks":[{"name":"amneziavpn"},{"name":"stranger"},{"name":"zoom"}]}' > $t/fix/outdated-greedy.json
print 7.0 > $t/Applications/Zoom.app/Contents/CFBundleShortVersionString
MAC_UPDATE_TEST_ROOT=$r run_in $t --scheduled; rc=$?
check "without the helper: installer casks wait as before, and the run is clean" zsh -c "(( $rc == 0 )) && grep -qx 'waiting for Touch ID (run mac-update in a terminal): amneziavpn stranger' $t/.local/state/mac-update/last && grep -qx 'behind, left to their own updater: zoom' $t/.local/state/mac-update/last && ! grep -q 'fetch --cask' $t/log/brew"
out=$(MAC_UPDATE_TEST_ROOT=$r run_in $t status)
check "without the helper: status says it is not installed, and how to install it" eval '[[ $out == *"root helper: not installed"*"sudo "*"/bin/mac-update-helper install"* ]]'

# 13. Setapp does not update an app that is open. One in the menu bar with no window is closed for
# the update and opened again; one with a window, or up to date, is not touched.
h=$work/setapp; r=$h/root; fix=$h/fix
mkdir -p $fix/running $fix/looks $h/log $h/Library/Logs/Setapp
agent=$r/Applications/Setapp.app/Contents/Library/LaunchServices/Setapp.app/Contents/MacOS/SetappAgent
mkdir -p ${agent:h}
for n in Quiet Busy Current Shut Stray; do
  mkdir -p $r/Applications/Setapp/$n.app/Contents
  print com.example.${(L)n}-setapp > $r/Applications/Setapp/$n.app/Contents/CFBundleIdentifier
done
setapp_log() {  # app, why it was left alone → a line of Setapp's log
  print -r -- "2026/12/27 17:43:57:086     [com.setapp.agent] Finish checking instance update conditions: app(com.example.$1-setapp) will not be updated since $2 "
}
{
  setapp_log current "it is running"; setapp_log quiet "is up to date"
  setapp_log stray "it is running"; setapp_log quiet "it is running"; setapp_log busy "it is running"; setapp_log shut "it is running"
  setapp_log current "is up to date"
} > "$h/Library/Logs/Setapp/com.setapp 2026-12-27--09-23-50-664.log"
# The stand-in agent refuses an open app, as Setapp's does, and speaks out of turn once.
cat > $agent <<'EOF'
#!/bin/zsh
apps=${0:h:h:h:h:h:h:h:h}/Setapp
[[ -e $STUB_FIX/agent-dies ]] && exit 1
say() { jq -nc --argjson id $1 --arg t "$2" --argjson e $3 '{jsonrpc: "2.0", id: $id, result: {content: [{type: "text", text: $t}], isError: $e}}' }
while IFS= read -r line; do
  id=$(jq -r '.id // empty' <<< $line); [[ -n $id ]] || continue
  case $(jq -r '.params.name // .method' <<< $line) in
    initialize) print -r -- '{"jsonrpc":"2.0","id":0,"result":{}}' ;;
    list_available_apps) [[ -e $STUB_FIX/bad-list ]] && { say $id 'sign in first' false; continue }
      print -r -- '{"jsonrpc":"2.0","method":"notifications/message"}'
      say $id '{"apps":[{"name":"Quiet","app_id":"id-Quiet","access":{"has_access":true}},{"name":"Busy","app_id":"id-Busy","access":{"has_access":true}}]}' false ;;
    update_app) n=$(jq -r '.params.arguments.app_id' <<< $line); n=${n#id-}
      print -r -- $n >> $STUB_LOG/setapp-updates
      [[ -e $STUB_FIX/hang-up ]] && { kill -HUP $(<$HOME/.local/state/mac-update/lock/pid); sleep 2; exit 0 }
      if [[ -e $STUB_FIX/running/$n ]]; then say $id "$n is open" true
      elif [[ -e $STUB_FIX/update-fails ]]; then say $id "no space left" true
      else print 1.13.4 > $apps/$n.app/Contents/CFBundleShortVersionString; say $id '{"updated":true}' false; fi ;;
  esac
done
EOF
chmod +x $agent
setapp_fresh() {
  command rm -rf $h/log $h/.local $fix/running/*(N) $fix/agent-dies $fix/bad-list $fix/hang-up $fix/update-fails $fix/will-not-close; mkdir -p $h/log
  : > $fix/running/Quiet; : > $fix/running/Busy; : > $fix/running/Current; : > $fix/running/Stray
  print "a window is open" > $fix/looks/Busy
  for n in Quiet Busy Current Shut Stray; do print 1.13.3 > $r/Applications/Setapp/$n.app/Contents/CFBundleShortVersionString; done
}
last=$h/.local/state/mac-update/last
setapp_fresh; MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "setapp: a menu-bar app is closed, updated and opened again, and the run is clean" zsh -c "(( $rc == 0 )) && [[ \$(<$h/log/setapp-updates) == Quiet && -e $fix/running/Quiet ]] && grep -qx 'updated by Setapp: Quiet 1.13.3 → 1.13.4' $last"
check "setapp: it is opened in the background, once" test "$(cat $h/log/open)" = "-g $r/Applications/Setapp/Quiet.app"
check "setapp: an app with a window, or one Setapp does not list, stays open and is named" zsh -c "[[ -e $fix/running/Busy && -e $fix/running/Stray ]] && grep -qx 'Setapp updates it once it is closed: Busy, Stray' $last"
check "setapp: nothing is left on the list of closed apps" test ! -e $h/.local/state/mac-update/setapp-closed
check "setapp: an app that is up to date, or already closed, is not even asked" zsh -c "[[ \$(sort $h/log/quit | tr '\n' ' ') == 'Busy Quiet ' ]]"
setapp_fresh; : > $fix/update-fails; MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "setapp: a failed update is a failed step, and the app is opened again" zsh -c "(( $rc != 0 )) && [[ -e $fix/running/Quiet ]] && grep -q '^result: FAILED — Setapp: не обновилось Quiet' $last"
setapp_fresh; : > $fix/will-not-close; MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "setapp: an app that does not close is not updated" zsh -c "(( $rc == 0 )) && [[ ! -e $h/log/setapp-updates && ! -e $h/log/open ]] && grep -q '^Setapp updates it once it is closed: .*Quiet' $last"
MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled
check "setapp: still open an hour later, it is forgotten" test ! -e $h/.local/state/mac-update/setapp-closed
setapp_fresh; : > $fix/will-not-close; MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled
command rm $fix/running/Quiet; MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled
check "setapp: one that closed after the run is opened by the next call, on a day already done" zsh -c "[[ -e $fix/running/Quiet && \$(wc -l < $h/log/topgrade) -eq 2 ]]"
setapp_fresh; : > $fix/hang-up; MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "setapp: a run hung up in the middle of an update opens the app again" zsh -c "(( $rc != 0 )) && [[ -e $fix/running/Quiet && ! -e $last ]]"
setapp_fresh; : > $fix/bad-list; MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "setapp: a list that cannot be read closes nothing and is a failed step" zsh -c "(( $rc != 0 )) && [[ ! -e $h/log/quit ]] && grep -q '^result: FAILED — Setapp: непонятный ответ' $last"
setapp_fresh; STUB_OPEN_FAIL=1 MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "setapp: an app that does not open again is a failed step" zsh -c "(( $rc != 0 )) && grep -q 'Setapp: Quiet не открылось снова' $last"
setapp_fresh; : > $fix/agent-dies; MAC_UPDATE_TEST_ROOT=$r run_in $h --scheduled; rc=$?
check "setapp: an agent that dies closes nothing, and the run goes on to its report" zsh -c "(( $rc != 0 )) && [[ ! -e $h/log/quit ]] && grep -q '^result: FAILED — Setapp не ответил' $last"

# 14. A macOS update that restarts the Mac: never installed by a run, reported after two days.
command rm -rf $h/log $h/.local $fix/running/*(N) $fix/agent-dies; mkdir -p $h/log
print '* Label: macOS 27.3.1-26C91\n\tTitle: macOS 27.3.1, Version: 27.3.1, Size: 6300000KiB, Recommended: YES, Action: restart, ' > $fix/softwareupdate
s=$h/.local/state/mac-update
run_in $h --scheduled; rc=$?
check "restart: the first day the run is clean, status names the update" zsh -c "(( $rc == 0 )) && jq -e '.heartbeat == true' $s/report.json && grep -q '^waiting for a restart, 0 d .*: macOS 27.3.1$' $s/last"
command rm $s/day; print "$(date -v-1d +%F)" > "$s/since/restart-macOS 27.3.1"; run_in $h --scheduled
check "restart: a day later it is still no warning" jq -e '.heartbeat == true and all(.items[]; .level == "ok")' $s/report.json
command rm $s/day; print "$(date -v-2d +%F)" > "$s/since/restart-macOS 27.3.1"; run_in $h --scheduled
check "restart: after two days the report asks for it, whole, the run being done" jq -e '.heartbeat == true and any(.items[]; .level == "warning" and (.text | endswith("macOS 27.3.1 ждёт перезагрузки 2 дн.: Системные настройки → Основные → Обновление ПО")))' $s/report.json
check "restart: a run never installs it" zsh -c "! grep -q -- --install $h/log/softwareupdate"
command rm $s/day; STUB_SU_FAIL=1 run_in $h --scheduled; rc=$?
check "restart: a failed look is a failed step, says so, and keeps the count" zsh -c "(( $rc != 0 )) && [[ \$(<'$s/since/restart-macOS 27.3.1') == $(date -v-2d +%F) ]] && jq -e 'any(.items[]; .level == \"unknown\" and .text == \"проверить обновления не удалось\") and all(.items[]; .text != \"обновлений нет\")' $s/report.json"
sed -i '' 's/27\.3\.1/27.3.2/g' $fix/softwareupdate; command rm -f $s/day; run_in $h --scheduled
check "restart: the update that replaces it is counted from its own first day" zsh -c "jq -e '.heartbeat == true' $s/report.json && grep -q '^waiting for a restart, 0 d .*: macOS 27.3.2$' $s/last && [[ ! -e '$s/since/restart-macOS 27.3.1' ]]"
command rm -f $fix/softwareupdate $s/day; run_in $h --scheduled
check "restart: once it is installed the count is forgotten" zsh -c "! ls $s/since | grep -q restart && jq -e '.heartbeat == true' $s/report.json"

print
if (( fails )); then print "$fails check(s) failed"; exit 1; fi
print "all checks passed"
