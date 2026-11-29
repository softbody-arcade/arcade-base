#!/usr/bin/env bash
set -Eeuo pipefail
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp/environment-home ARCADE_TEST_MODE=1 ARCADE_PASSWD_HOME=$tmp/home
export ARCADE_CLIENTS_HOME="$tmp/arcade [clients]" ARCADE_OWN_USER=$tmp/other/current
production=$ARCADE_PASSWD_HOME/.local/share/BeamNG/BeamNG.drive
sentinel=$production/current/mods/multiplayer/sentinel.zip
mkdir -p "$production/current/settings" "${sentinel%/*}" "$ARCADE_OWN_USER" "$HOME" "$tmp/bin"
printf 'original contents\n' > "$tmp/expected"
cp "$tmp/expected" "$sentinel"
clients=probes/playtest/clients
ns_script=$(pwd -P)/probes/playtest/lib/clients-ns.sh
world=$tmp/world
mkdir -p "$world/units" "$tmp/world-bin"
export WORLD=$world
cat > "$tmp/world-bin/ss" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  -ltnpH) cat -- "$WORLD/listeners" ;;
  -tnpH) cat -- "$WORLD/connections" ;;
  *) echo "unexpected ss $*" >&2; exit 2 ;;
esac
STUB
cat > "$tmp/world-bin/ps" <<'STUB'
#!/usr/bin/env bash
[[ $* == '-eo pid=,ppid=,comm=' ]] || { echo "unexpected ps $*" >&2; exit 2; }
cat -- "$WORLD/processes"
STUB
cat > "$tmp/world-bin/systemd-run" <<'STUB'
#!/usr/bin/env bash
(IFS=$'\t'; printf 'systemd-run\t%s\n' "$*") >> "$WORLD/calls"
unit=
for argument in "$@"; do [[ $argument != --unit=* ]] || unit=${argument#--unit=}; done
[[ -n $unit ]] || exit 2
[[ ! -e $WORLD/units/$unit ]] || { echo "Unit $unit.service was already loaded" >&2; exit 1; }
pid=$(<"$WORLD/nextpid")
echo $((pid + 1000)) > "$WORLD/nextpid"
echo "$pid" > "$WORLD/units/$unit"
printf '%s 1 unshare\n' "$pid" >> "$WORLD/processes"
echo "Running as unit: $unit.service"
STUB
cat > "$tmp/world-bin/systemctl" <<'STUB'
#!/usr/bin/env bash
(IFS=$'\t'; printf 'systemctl\t%s\n' "$*") >> "$WORLD/calls"
[[ $1 == --user ]] || exit 2
shift
command=$1
shift
if [[ -n ${BUS_DOWN:-} ]]; then
  echo 'Failed to connect to bus: No such file or directory' >&2
  exit 1
fi
case $command in
  show)
    [[ $* == '-p MainPID --value '* ]] || exit 2
    unit=${4%.service}
    if [[ -e $WORLD/units/$unit ]]; then cat -- "$WORLD/units/$unit"; else echo 0; fi ;;
  is-active)
    if [[ $1 == --quiet ]]; then
      [[ -e $WORLD/units/${2%.service} ]]
    elif [[ -e $WORLD/units/${1%.service} ]]; then
      echo active
    else
      echo inactive
      exit 3
    fi ;;
  stop)
    status=0
    for unit; do
      unit=${unit%.service}
      if [[ ! -e $WORLD/units/$unit ]]; then
        echo "Failed to stop $unit.service: Unit $unit.service not loaded." >&2
        status=5
      elif [[ -n ${STOP_FAILS:-} ]]; then
        echo "Failed to stop $unit.service: Interactive authentication required." >&2
        status=1
      else
        rm -f -- "$WORLD/units/$unit"
      fi
    done
    exit $status ;;
  list-units)
    [[ $* == '--plain --no-legend --all --type=service '* ]] || exit 2
    for file in "$WORLD"/units/*; do
      [[ -e $file ]] || continue
      unit=${file##*/}.service
      [[ $unit != ${@: -1} ]] || printf '%s loaded active running Arcade test unit\n' "$unit"
    done ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$tmp/world-bin/"*
export PATH="$tmp/world-bin:$PATH"
one=$ARCADE_CLIENTS_HOME/slot1
two=$ARCADE_CLIENTS_HOME/slot2
settings=$one/current/settings
cfg=$one/launcher/Launcher.cfg
game=$settings/settings.json
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
has() {
  if ! grep -Fq -- "$1" "$2"; then fail "expected '$1' in $2: $(cat -- "$2")"; fi
}
lacks() {
  if grep -Fq -- "$1" "$2"; then fail "unexpected '$1' in $2: $(cat -- "$2")"; fi
}
exit_is() {
  if [[ $1 != "$2" ]]; then fail "$3: exit $1, expected $2"; fi
}
refused() {
  local path=$1 status=0
  shift
  "$clients" "$@" >"$tmp/output" 2>"$tmp/error" || status=$?
  cmp "$tmp/expected" "$sentinel"
  if [[ $status != 1 ]] || ! grep -Fq -- "$path" "$tmp/error"; then
    printf 'expected refusal for %s from %s (exit %s): ' "$path" "$*" "$status" >&2
    cat "$tmp/error" >&2
    exit 1
  fi
}
refuse_tree() {
  refused "$1" create slot1 1
  refused "$1" prepare slot1 run1
  refused "$1" check slot1
  refused "$1" start slot1 --slot 1 --launch L1 --unit-prefix arcade-t
  [[ ! -s $world/calls ]]
}
ports1=$("$clients" ports 1)
ports2=$("$clients" ports 2)
[[ $ports1 == $'launcher=4446\nsecond=4447\nmcp=29400' ]]
[[ $ports2 == $'launcher=4448\nsecond=4449\nmcp=29420' ]]
(( 29292 + 19 < ${ports1##*mcp=} && ${ports1##*mcp=} + 19 < ${ports2##*mcp=} && ${ports2##*mcp=} + 19 == 29439 ))
refused 3 ports 3
"$clients" create slot1 1 >"$tmp/message" 2>&1
grep -Fiq intro "$tmp/message"
[[ $("$clients" check slot1) == ok && $(cat "$one/current/.arcade-client") == slot1 ]]
jq -e '.Port == 4446 and .Build == "Default" and .CachingDirectory == "./Resources"' "$cfg" >/dev/null
jq -e '. == {"tos":true}' "$settings/beammp/config.json" >/dev/null
jq -e '.launcherPort == 4446 and .enableMcp == true and .GraphicDisplayModes == "Window"
  and .GraphicDisplayResolutions == "1280 720" and .GraphicAntialias == 0
  and .fpsLimitBackgroundEnabled == true and .fpsLimitBackground == 20
  and ([.GraphicOverallQuality,.GraphicMeshQuality,.GraphicTextureQuality,.GraphicLightingQuality,
    .GraphicShaderQuality,.GraphicPostfxQuality,.GraphicShadowsQuality,.GraphicTerrainQuality] | all(. == "Lowest"))' "$game" >/dev/null
mkdir -p "$settings/cloud" "$settings/arcade-playtest" "$settings/input maps"
touch "$settings/cloud/private" "$settings/arcade-playtest/private"
printf 'binding' > "$settings/input maps/.key"
jq '.launcherIp="localhost" | .custom=42 | .enableMcp=true' "$game" > "$tmp/game"
cp "$tmp/game" "$game"
"$clients" create slot2 2
jq -e '.launcherPort == 4448 and .enableMcp == true and .custom == 42 and (has("launcherIp") | not)' "$two/current/settings/settings.json" >/dev/null
cmp "$settings/input maps/.key" "$two/current/settings/input maps/.key"
[[ ! -e $two/current/settings/cloud && ! -e $two/current/settings/arcade-playtest ]]
for missing in current/.arcade-client launcher current/settings; do
  rm -rf -- "$one/$missing"
  if [[ $missing == launcher ]]; then
    refused "$cfg" check slot1
    refused "$cfg" prepare slot1 run1
  fi
  "$clients" create slot1 1
  [[ $(cat "$one/current/.arcade-client") == slot1 ]]
  jq -e '.Port == 4446' "$cfg" >/dev/null
  jq -e '.launcherPort == 4446 and .custom == 42 and (has("launcherIp") | not)' "$game" >/dev/null
done

capture=$one/current/screenshots/arcade-playtest/run1
protocol=$settings/arcade-playtest
"$clients" prepare slot1 run1 my_suite
files=(join.json mailbox.json status.json meta.json requests.jsonl outcome.json my_suite.txt my_suite.lines.jsonl)
for file in "${files[@]}"; do
  [[ -f $protocol/$file && ! -s $protocol/$file ]]
  printf stale > "$protocol/$file"
done
exec {previous}<"$protocol/status.json"
printf shot > "$capture/L1-1.png"
"$clients" prepare slot1 run1 my_suite
for file in "${files[@]}"; do [[ -f $protocol/$file && ! -s $protocol/$file ]]; done
[[ $(cat <&"$previous") == stale && $(cat "$capture/L1-1.png") == shot ]]
exec {previous}<&-
printf retained > "$protocol/my_suite.txt"
"$clients" prepare slot1 run2
[[ -d $one/current/screenshots/arcade-playtest/run2 && $(cat "$protocol/my_suite.txt") == retained ]]
refused '../outside' prepare slot1 ../outside
refused '../suite' prepare slot1 run1 ../suite
refused '../slot1' check ../slot1
mv "$capture" "$tmp/capture"
ln -s "$production/current" "$capture"
refused "$capture" prepare slot1 run1
rm "$capture"
touch "$capture"
refused "$capture" prepare slot1 run1
rm "$capture"
ln -s nowhere "$one/dangling"
refuse_tree "$one/dangling"
rm "$one/dangling"
cef=$one/current/temp/html/cef_150
mkdir -p "$cef"
for link in SingletonLock SingletonSocket SingletonCookie; do ln -s "/tmp/arcade-test-$link" "$cef/$link"; done
"$clients" check slot1 >/dev/null
"$clients" prepare slot1 run-cef >/dev/null
ln -s nowhere "$cef/Other"
refuse_tree "$cef/Other"
rm "$cef/Other"
mkdir -p "$cef/nested"
ln -s nowhere "$cef/nested/SingletonLock"
refuse_tree "$cef/nested/SingletonLock"
rm -r "$cef/nested"
ln -s nowhere "$one/current/SingletonLock"
refuse_tree "$one/current/SingletonLock"
rm "$one/current/SingletonLock"
rm -r "$one/current/temp"
ln "$sentinel" "$one/linked"
refuse_tree "$one/linked"
rm "$one/linked"
cat > "$tmp/bin/findmnt" <<'STUB'
#!/usr/bin/env bash
[[ $* == '-rn -o TARGET' ]]
printf '%s\n' "$MOUNT_TARGET"
STUB
chmod +x "$tmp/bin/findmnt"
mkdir "$one/mounted"
MOUNT_TARGET=${one// /\\x20}/mounted PATH="$tmp/bin:$PATH" refuse_tree "$one/mounted"
cp "$cfg" "$tmp/config"
printf '{"CachingDirectory":"/tmp/x"}' > "$cfg"
refuse_tree "$cfg"
mv "$tmp/config" "$cfg"
ARCADE_CLIENTS_HOME="$production/current/extra" refuse_tree "$production/current"
ARCADE_CLIENTS_HOME="${ARCADE_OWN_USER%/*}/extra" refuse_tree "${ARCADE_OWN_USER%/*}"
ln -s "$ARCADE_CLIENTS_HOME" "$tmp/alias"
ARCADE_CLIENTS_HOME="$tmp/alias" refuse_tree "$tmp/alias"

cat > "$tmp/bin/getent" <<'STUB'
#!/usr/bin/env bash
[[ $1 == passwd && $2 == "$(id -u)" ]] || exit 1
printf 'user:x:1:1::%s:/bin/bash\n' "$FIXTURE_PASSWD_HOME"
STUB
chmod +x "$tmp/bin/getent"
ARCADE_TEST_MODE=0 FIXTURE_PASSWD_HOME=$ARCADE_PASSWD_HOME ARCADE_PASSWD_HOME=$tmp/decoy \
  ARCADE_CLIENTS_HOME=$production/current/extra PATH="$tmp/bin:$PATH" refuse_tree "$production/current"
cat > "$tmp/bin/stat" <<'STUB'
#!/usr/bin/env bash
if [[ ${!#} == "$ALIAS_DIRECTORY" && $2 == %d:%i ]]; then
  exec "$REAL_STAT" -c %d:%i -- "$PROTECTED_DIRECTORY"
fi
exec "$REAL_STAT" "$@"
STUB
chmod +x "$tmp/bin/stat"
for alias in "$one" "$ARCADE_CLIENTS_HOME"; do
  REAL_STAT=$(command -v stat) ALIAS_DIRECTORY=$alias PROTECTED_DIRECTORY=$production/current/settings \
    PATH="$tmp/bin:$PATH" refuse_tree "$alias"
done
fifo=$protocol/status.json
rm -- "$fifo"
mkfifo -- "$fifo"
refused "$fifo" prepare slot1 run1 my_suite
printf 'broken json' > "$game"
refused "$game" create slot1 1
[[ $(cat "$game") == 'broken json' ]]
reset_world() {
  rm -f -- "$world/units/"*
  : > "$world/listeners"
  : > "$world/connections"
  : > "$world/processes"
  : > "$world/calls"
  echo 5000 > "$world/nextpid"
}
listen() {
  printf 'LISTEN 0      4096       %s:%s       0.0.0.0:*    users:(("%s",pid=%s,fd=3))\n' "$1" "$2" "$3" "$4" >> "$world/listeners"
}
process() { printf '%s %s %s\n' "$1" "$2" "$3" >> "$world/processes"; }
await_call() {
  local tries=0
  until grep -Eq -- "$1" "$world/calls"; do
    (( ++tries < 200 )) || { echo "no call matching $1" >&2; cat "$world/calls" >&2; exit 1; }
    sleep 0.05
  done
}
start_args=(start slot1 --slot 1 --launch L1 --unit-prefix arcade-t)
fast=(ARCADE_CLIENTS_POLL=0.05 ARCADE_CLIENTS_LAUNCHER_WAIT=1 ARCADE_CLIENTS_GAME_WAIT=1)
no_calls() { [[ ! -s $world/calls ]]; }
start_refused() {
  local text=$1 status=0
  shift
  env "${fast[@]}" "$clients" "$@" >"$tmp/output" 2>"$tmp/error" || status=$?
  cmp "$tmp/expected" "$sentinel"
  if [[ $status != 1 ]] || ! grep -Fq -- "$text" "$tmp/error"; then
    printf 'expected refusal containing %s from %s (exit %s): ' "$text" "$*" "$status" >&2
    cat "$tmp/error" >&2
    exit 1
  fi
}

reset_world
start_refused 'slot' start slot3 --slot 1 --launch L1 --unit-prefix arcade-t
start_refused 'disagree' start slot2 --slot 1 --launch L1 --unit-prefix arcade-t
start_refused 'launch' start slot1 --slot 1 --launch '../x' --unit-prefix arcade-t
start_refused 'unit prefix' start slot1 --slot 1 --launch L1 --unit-prefix 'bad prefix'
start_refused 'unit prefix' start slot1 --slot 1 --launch L1 --unit-prefix other-t
start_refused 'usage' start slot1 --slot 1 --launch L1
start_refused 'usage' start slot1 --slot 1 --launch L1 --unit-prefix arcade-t --bogus x
no_calls
cp "$one/current/.arcade-client" "$tmp/marker"
rm "$one/current/.arcade-client"
start_refused '.arcade-client' "${start_args[@]}"
no_calls
printf 'slot2\n' > "$one/current/.arcade-client"
start_refused '.arcade-client' "${start_args[@]}"
no_calls
cp "$tmp/marker" "$one/current/.arcade-client"
for row in '127.0.0.1 4446 stale-launcher 777' '0.0.0.0 4447 second-holder 778' '[::] 29400 old-game 779' '* 29419 last-mcp 780' '127.0.0.1%lo 29400 scoped 781'; do
  read -r address port holder pid <<< "$row"
  reset_world
  listen 192.0.2.1 80 unrelated 1
  listen "$address" "$port" "$holder" "$pid"
  start_refused "$port" "${start_args[@]}"
  has "$holder" "$tmp/error"
  has "$pid" "$tmp/error"
  no_calls
done
reset_world
printf 'LISTEN 0      4096       127.0.0.1:4446       0.0.0.0:*\n' >> "$world/listeners"
start_refused 4446 "${start_args[@]}"
has 'unknown process' "$tmp/error"
no_calls
reset_world
printf 'LISTEN 0      4096       127.0.0.1:4446       0.0.0.0:*    users:(("garbled\n' >> "$world/listeners"
start_refused 4446 "${start_args[@]}"
has 'unknown process' "$tmp/error"
no_calls
reset_world
printf 'LISTEN 0      4096       [::1]:4447       [::]:*    users:((\n' >> "$world/listeners"
start_refused 4447 "${start_args[@]}"
has 'unknown process' "$tmp/error"
no_calls
reset_world
printf 'ESTAB 0      0        127.0.0.1:4446     127.0.0.1:50000  users:(("peer",pid=888,fd=4))\n' >> "$world/connections"
listen 127.0.0.1 29439 outside-range 782
listen 127.0.0.1 29399 below-range 783
listen 127.0.0.1 4445 own-client 784
listen 127.0.0.1 29292 own-mcp 785
status=0
env "${fast[@]}" "$clients" "${start_args[@]}" >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'listeners outside the slot ports'
has '--unit=arcade-t-slot1-launcher' "$world/calls"

start_bg() {
  reset_world
  env DISPLAY=:7 WAYLAND_DISPLAY=wayland-7 XDG_SESSION_TYPE=wayland ARCADE_CLIENTS_POLL=0.05 "$@" \
    "$clients" "${start_args[@]}" --bind-to arcade-conductor.service >"$tmp/output" 2>"$tmp/error" &
  spid=$!
}
finish_start() {
  start_status=0
  wait "$spid" || start_status=$?
}
launcher_call=$'systemd-run\t--user\t--collect\t--unit=arcade-t-slot1-launcher\t-p\tUnsetEnvironment=ARCADE_TEST_MODE ARCADE_PASSWD_HOME\t-p\tBindsTo=arcade-conductor.service\t-p\tAfter=arcade-conductor.service\t'$ns_script$'\tlauncher\t'$one$'\t4446'
game_call=$'systemd-run\t--user\t--collect\t--unit=arcade-t-slot1-game\t-p\tUnsetEnvironment=ARCADE_TEST_MODE ARCADE_PASSWD_HOME\t-p\tBindsTo=arcade-conductor.service\t-p\tAfter=arcade-conductor.service\t--setenv=DISPLAY=:7\t--setenv=WAYLAND_DISPLAY=wayland-7\t--setenv=XDG_SESSION_TYPE=wayland\t'$ns_script$'\tgame\t'$one$'\t29400\tL1'
start_bg
await_call 'slot1-launcher'
listen 127.0.0.1 4446 BeamMP-Launcher 5001
process 5001 5000 BeamMP-Launcher
await_call 'slot1-game'
process 7777 1 BeamNG.drive.x6
process 6001 6000 BeamNG.drive.x6
finish_start
exit_is "$start_status" 0 'start'
[[ $(cat "$tmp/output") == $'launcher_pid=5001\ngame_pid=6001' ]]
grep -Fxq -- "$launcher_call" "$world/calls"
grep -Fxq -- "$game_call" "$world/calls"
[[ $(grep -c '^systemd-run' "$world/calls") == 2 ]]
lacks $'systemctl\t--user\tstop' "$world/calls"
cmp "$tmp/expected" "$sentinel"
"$clients" stop slot1 --unit-prefix arcade-t
grep -Fxq $'systemctl\t--user\tstop\tarcade-t-slot1-game' "$world/calls"
grep -Fxq $'systemctl\t--user\tstop\tarcade-t-slot1-launcher' "$world/calls"
[[ ! -e $world/units/arcade-t-slot1-game && ! -e $world/units/arcade-t-slot1-launcher ]]
"$clients" stop slot1 --unit-prefix arcade-t
STOP_FAILS=1 "$clients" stop slot1 --unit-prefix arcade-t
reset_world
echo 1 > "$world/units/arcade-t-slot1-game"
status=0
STOP_FAILS=1 "$clients" stop slot1 --unit-prefix arcade-t >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'stop of an active unit that will not stop'
has arcade-t-slot1-game "$tmp/error"
status=0
BUS_DOWN=1 "$clients" stop slot1 --unit-prefix arcade-t >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'stop with the bus down'
has arcade-t-slot1-game "$tmp/error"
refused 'unit prefix' stop slot1 --unit-prefix 'bad prefix'
refused slot3 stop slot3 --unit-prefix arcade-t

start_bg env "${fast[@]}"
await_call 'slot1-launcher'
listen 127.0.0.1 4446 BeamMP-Launcher 5001
process 5001 5000 BeamMP-Launcher
await_call 'slot1-game'
finish_start
exit_is "$start_status" 1 'game never appears'
has BeamNG.drive.x64 "$tmp/error"
grep -Fxq $'systemctl\t--user\tstop\tarcade-t-slot1-game' "$world/calls"
grep -Fxq $'systemctl\t--user\tstop\tarcade-t-slot1-launcher' "$world/calls"
[[ ! -s $tmp/output ]]

start_bg env "${fast[@]}"
await_call 'slot1-launcher'
listen 127.0.0.1 4446 BeamMP-Launcher 5900
process 5900 1 BeamMP-Launcher
finish_start
exit_is "$start_status" 1 'foreign listener'
has 4446 "$tmp/error"
has 5900 "$tmp/error"
grep -Fxq $'systemctl\t--user\tstop\tarcade-t-slot1-launcher' "$world/calls"
lacks 'slot1-game' "$world/calls"

start_bg env "${fast[@]}"
await_call 'slot1-launcher'
finish_start
exit_is "$start_status" 1 'no listener'
has 4446 "$tmp/error"
grep -Fxq $'systemctl\t--user\tstop\tarcade-t-slot1-launcher' "$world/calls"
lacks 'slot1-game' "$world/calls"

start_bg env "${fast[@]}"
await_call 'slot1-launcher'
rm "$world/units/arcade-t-slot1-launcher"
finish_start
exit_is "$start_status" 1 'launcher unit stops'
has arcade-t-slot1-launcher "$tmp/error"
lacks 'slot1-game' "$world/calls"

start_bg env "${fast[@]}"
await_call 'slot1-launcher'
listen 127.0.0.1 4446 BeamMP-Launcher 5001
process 5001 5000 BeamMP-Launcher
await_call 'slot1-game'
rm "$world/units/arcade-t-slot1-game"
finish_start
exit_is "$start_status" 1 'game unit stops'
has arcade-t-slot1-game "$tmp/error"
grep -Fxq $'systemctl\t--user\tstop\tarcade-t-slot1-launcher' "$world/calls"

gamedir=$tmp/game\ dir%\$x
start_bg env "${fast[@]}" BEAMNG_GAME_DIR="$gamedir"
await_call 'slot1-launcher'
listen 127.0.0.1 4446 BeamMP-Launcher 5000
await_call 'slot1-game'
process 6000 1 BeamNG.drive.x6
finish_start
exit_is "$start_status" 0 'start with a game folder'
[[ $(cat "$tmp/output") == $'launcher_pid=5000\ngame_pid=6000' ]]
has $'--setenv=XDG_SESSION_TYPE=wayland\t--setenv=BEAMNG_GAME_DIR='"$gamedir"$'\t' "$world/calls"

reset_world
dollar=$tmp/dollar\$home%x
ARCADE_CLIENTS_HOME=$dollar "$clients" create slot2 2 >/dev/null 2>&1
copy=$tmp/copy\$dir%y
mkdir -p "$copy"
cp -r probes/playtest/clients probes/playtest/lib "$copy/"
status=0
ARCADE_CLIENTS_HOME=$dollar env "${fast[@]}" "$copy/clients" start slot2 --slot 2 --launch L2 --unit-prefix arcade-t >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'start of a client with special characters'
IFS=$'\t' read -r -a argv < <(grep '^systemd-run' "$world/calls")
position=-1
for i in "${!argv[@]}"; do
  if [[ ${argv[i]} == launcher ]]; then position=$i; fi
done
if (( position < 1 )); then fail "no helper command in: ${argv[*]}"; fi
[[ ${argv[position - 1]} == "$copy/lib/clients-ns.sh" ]]
[[ ${argv[position + 1]} == "${dollar//\$/\$\$}/slot2" && ${argv[position + 1]//\$\$/\$} == "$dollar/slot2" ]]
[[ ${argv[position + 1]} == *%x/slot2 && ${argv[position + 1]} != *%%* ]]
[[ ${argv[position + 2]} == 4448 ]]

reset_world
for unit in arcade-t-slot1-game arcade-t-slot1-launcher arcade-run9-slot2-game arcade-run9-slot2-launcher arcade-x-slot9-extra arcade-y-slot1-helper.extra arcade-t-other-game other-slot1-game arcade-conductor-run1 arcade-slot1-game; do echo 1 > "$world/units/$unit"; done
"$clients" stop-all
for unit in arcade-t-slot1-game arcade-t-slot1-launcher arcade-run9-slot2-game arcade-run9-slot2-launcher arcade-x-slot9-extra arcade-y-slot1-helper.extra; do
  if [[ -e $world/units/$unit ]]; then fail "stop-all left $unit"; fi
done
for unit in arcade-t-other-game other-slot1-game arcade-conductor-run1 arcade-slot1-game; do
  if [[ ! -e $world/units/$unit ]]; then fail "stop-all stopped $unit"; fi
done
games=$(grep -n $'^systemctl\t--user\tstop\t' "$world/calls" | grep -n -- '-game' | head -1 | cut -d: -f2)
launchers=$(grep -n $'^systemctl\t--user\tstop\t' "$world/calls" | grep -n -- '-launcher' | head -1 | cut -d: -f2)
if (( games >= launchers )); then fail 'stop-all stopped a launcher before the games'; fi
refused usage stop-all extra
reset_world
echo 1 > "$world/units/arcade-t-slot1-game"
status=0
STOP_FAILS=1 "$clients" stop-all >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'stop-all with a unit that will not stop'
has arcade-t-slot1-game "$tmp/error"
status=0
BUS_DOWN=1 "$clients" stop-all >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'stop-all with the bus down'
reset_world
status=0
ARCADE_CLIENTS_POLL=bogus ARCADE_CLIENTS_LAUNCHER_WAIT=x "$clients" stop-all >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'stop-all with invalid timing overrides'
reset_world
status=0
ARCADE_CLIENTS_POLL=bogus "$clients" "${start_args[@]}" >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'invalid timing override in test mode'
has bogus "$tmp/error"
no_calls
listen 127.0.0.1 4446 stale-launcher 777
status=0
ARCADE_TEST_MODE=0 ARCADE_CLIENTS_POLL=bogus "$clients" "${start_args[@]}" >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'timing override outside test mode'
has 4446 "$tmp/error"
lacks bogus "$tmp/error"
no_calls
reset_world
refused '.service' start slot1 --slot 1 --launch L1 --unit-prefix arcade-t --bind-to arcade-conductor
refused '.service' start slot1 --slot 1 --launch L1 --unit-prefix arcade-t --bind-to 'bad unit.service'
no_calls
echo 'client manager tests passed'
