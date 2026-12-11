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
  -tnpH)
    [[ -z ${SS_CONN_FAILS:-} ]] || { echo 'ss: connection query failed' >&2; exit 1; }
    # The first pairing check happens after own-start selects the game.
    if [[ -f $WORLD/rewrite-6300 ]]; then mv -- "$WORLD/rewrite-6300" "$WORLD/args-6300"; fi
    cat -- "$WORLD/connections" ;;
  *) echo "unexpected ss $*" >&2; exit 2 ;;
esac
STUB
cat > "$tmp/world-bin/ps" <<'STUB'
#!/usr/bin/env bash
[[ $* == '-eo pid=,ppid=,comm=' ]] || { echo "unexpected ps $*" >&2; exit 2; }
[[ -z ${PS_FAILS:-} ]] || { echo 'ps: process listing failed' >&2; exit 1; }
if [[ -n ${PS_FAILS_ONCE_AFTER_STEAM:-} && -e $WORLD/steam-ran && ! -e $WORLD/ps-failed-once ]]; then
  : > "$WORLD/ps-failed-once"
  echo 'ps: process listing failed after steam' >&2
  exit 1
fi
cat -- "$WORLD/processes"
STUB
cat > "$tmp/world-bin/systemd-run" <<'STUB'
#!/usr/bin/env bash
(IFS=$'\t'; printf 'systemd-run\t%s\n' "$*") >> "$WORLD/calls"
unit=
scope=false
description= binder= retained=no
command_args=()
after=false
for argument in "$@"; do
  if $after; then command_args+=("${argument//\$\$/\$}")
  elif [[ $argument == -- ]]; then after=true
  fi
  [[ $argument != --unit=* ]] || unit=${argument#--unit=}
  [[ $argument != --scope ]] || scope=true
  [[ $argument != --description=* ]] || description=${argument#--description=}
  [[ $argument != BindsTo=* ]] || binder=${argument#BindsTo=}
  [[ $argument != --remain-after-exit ]] || retained=yes
done
[[ -n $unit ]] || exit 2
if $scope; then
  [[ ! -e $WORLD/scopes/$unit ]] || { echo "Unit $unit.scope was already loaded" >&2; exit 1; }
  mkdir -p -- "$WORLD/scopes"
  : > "$WORLD/scopes/$unit"
  WORLD_SCOPE=$unit exec "${command_args[@]}"
fi
unit=${unit%.service}
[[ ! -e $WORLD/units/$unit ]] || { echo "Unit $unit.service was already loaded" >&2; exit 1; }
pid=$(<"$WORLD/nextpid")
echo $((pid + 1000)) > "$WORLD/nextpid"
echo "$pid" > "$WORLD/units/$unit"
printf '%s 1 unshare\n' "$pid" >> "$WORLD/processes"
if [[ -n ${MANAGED_SCENARIO:-} ]]; then
  printf 'Description=%s\nBindsTo=%s\nRemainAfterExit=%s\n' "$description" "$binder" "$retained" > "$WORLD/properties-$unit"
  mode=${command_args[1]}
  if [[ $MANAGED_SCENARIO == "$mode-exited" ]]; then
    printf 'ActiveState=active\nSubState=exited\nResult=success\nExecMainCode=1\nExecMainStatus=0\n' > "$WORLD/exit-$unit"
    exit 0
  fi
  if [[ $MANAGED_SCENARIO == "$mode-failed-before-ready" ]]; then
    printf 'ActiveState=failed\nSubState=failed\nResult=exit-code\nExecMainCode=1\nExecMainStatus=7\n' > "$WORLD/exit-$unit"
    exit 0
  fi
  if [[ $mode == launcher ]]; then
    listener=$((pid + 1))
    [[ $MANAGED_SCENARIO != unrelated ]] || listener=7200
    printf '%s %s BeamMP-Launcher\n' "$listener" "$pid" >> "$WORLD/processes"
    [[ $MANAGED_SCENARIO == unrelated ]] || printf '/test/%s.service\n' "$unit" > "$WORLD/group-$listener"
    printf 'LISTEN 0 128 127.0.0.1:%s 0.0.0.0:* users:(("BeamMP-Launcher",pid=%s,fd=3))\n'       "${command_args[3]}" "$listener" >> "$WORLD/listeners"
  else
    grep -Fq $'\t-p\tControlGroup' "$WORLD/calls" || exit 6
    [[ $MANAGED_SCENARIO != game-fails ]] || exit 7
    game=$((pid + 1))
    [[ $MANAGED_SCENARIO != timeout ]] || exit 0
    printf '%s %s BeamNG.drive.x6\n' "$game" "$pid" >> "$WORLD/processes"
    printf '/test/%s.service\n' "$unit" > "$WORLD/group-$game"
    profile=${command_args[2]} launch=${command_args[4]}
    [[ $MANAGED_SCENARIO != wrong-profile ]] || profile="$ARCADE_OWN_USER"
    [[ $MANAGED_SCENARIO != wrong-launch ]] || launch=wrong
    game_exe=${command_args[5]}
    printf '%s\n' "$game_exe" > "$WORLD/exe-$game"
    if [[ $MANAGED_SCENARIO == rewrite ]]; then
      printf '%s\0\0\0' "$game_exe -nosteam -mcpport -arcadelaunch -userpath ${command_args[3]} $launch $profile" > "$WORLD/args-$game"
    else
    printf '%s\0' "$game_exe" -nosteam -mcpport "${command_args[3]}" -arcadeLaunch "$launch" -userpath "$profile" > "$WORLD/args-$game"
    fi
    if [[ $MANAGED_SCENARIO == replaced ]]; then sed -i 's/pid=5001,/pid=7200,/' "$WORLD/listeners"; fi
  fi
fi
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
    unit=${4%.service}
    case $2 in
      LoadState)
        unit=${@: -1}
        unit=${unit%.service}
        if [[ ! -e $WORLD/units/$unit ]]; then
          printf 'LoadState=not-found\nTransient=no\n'
        elif [[ -f $WORLD/properties-$unit ]]; then
          printf 'LoadState=loaded\nTransient=yes\nControlGroup=/test/%s.service\n' "$unit"
          cat -- "$WORLD/properties-$unit"
          if [[ -f $WORLD/exit-$unit ]]; then cat -- "$WORLD/exit-$unit"
          else printf 'ActiveState=active\nSubState=running\n'; fi
        else
          printf 'LoadState=loaded\nTransient=yes\nDescription=foreign fixture\n'
        fi ;;

      MainPID) if [[ -e $WORLD/units/$unit ]]; then cat -- "$WORLD/units/$unit"; else echo 0; fi ;;
      ControlGroup) [[ -e $WORLD/units/$unit ]] && printf '/test/%s.service\n' "$unit" ;;
      *) exit 2 ;;
    esac ;;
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
      elif ! grep -Fxq 'ActiveState=failed' "$WORLD/exit-$unit" 2>/dev/null; then
        rm -f -- "$WORLD/units/$unit"
      fi
    done
    exit $status ;;
  reset-failed)
    [[ $# == 2 && $1 == -- ]] || exit 2
    unit=${2%.service}
    [[ -e $WORLD/units/$unit ]] && grep -Fxq 'ActiveState=failed' "$WORLD/exit-$unit" || exit 1
    rm -f -- "$WORLD/units/$unit" ;;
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
export XDG_DATA_HOME="$tmp/XDG data"
steam="$XDG_DATA_HOME/Steam"
library="$tmp/Steam library"
game_dir="$library/steamapps/common/BeamNG test game"
discovered_game=$game_dir/BinLinux/BeamNG.drive.x64
discovered_launcher="$tmp/launcher bin/beammp-launcher"
mkdir -p "$steam/steamapps" "${discovered_game%/*}" "${discovered_launcher%/*}"
printf '"libraryfolders" { "0" { "path" "%s" } }\n' "$library" > "$steam/steamapps/libraryfolders.vdf"
printf '"AppState" { "appid" "284160" "installdir" "BeamNG test game" }\n' > "$library/steamapps/appmanifest_284160.acf"
for executable in "$discovered_game" "$discovered_launcher"; do
  printf '#!/bin/sh\nexit 1\n' > "$executable"
  chmod +x "$executable"
done
export PATH="${discovered_launcher%/*}:$PATH"
proc_args() {
  local line
  local -a words
  grep -q "^$1 " "$WORLD/processes" || return 1
  [[ $1 != "${ARGS_VANISHED_PID:-}" ]] || return 1
  [[ $1 != "${ARGS_UNREADABLE_PID:-}" ]] || return 2
  if [[ -f $WORLD/args-$1 ]]; then cat "$WORLD/args-$1"; return 0; fi
  line=$(grep -m1 "^$1 " "$WORLD/cmdlines") || return 0
  line=${line#"$1 "}
  read -ra words <<< "$line"
  printf '%s\0' "${words[@]}"
}
proc_uid() {
  grep -q "^$1 " "$WORLD/processes" || return 1
  [[ $1 != "${UID_VANISHED_PID:-}" ]] || return 1
  [[ $1 != "${UID_UNREADABLE_PID:-}" ]] || return 2
  if [[ -f $WORLD/uid-$1 ]]; then cat "$WORLD/uid-$1"; else id -u; fi
}
proc_exe() {
  [[ -f $WORLD/exe-$1 ]] || return 1
  cat "$WORLD/exe-$1"
}
export -f proc_args proc_uid proc_exe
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
primary=$ARCADE_CLIENTS_HOME/primary
primary_game=$primary/current/settings/settings.json
primary_account=$primary/launcher
primary_guest=$primary_account/guest
fresh_home=$tmp/fresh-home
mkdir "$fresh_home"
ARCADE_PASSWD_HOME=$fresh_home "$clients" primary-prepare --port 4450
[[ ! -e $fresh_home/.local ]]
[[ $(cat "$primary/current/.arcade-client") == primary ]]
[[ -d $primary/current/settings/BeamMP && ! -e $primary/current/settings/BeamMP/config.json ]]
[[ ! -e $primary/current/settings/beammp/config.json ]]
jq -e '.launcherPort == 4450 and .launcherIp == "127.0.0.1" and .enableMcp == true' "$primary_game" >/dev/null
for dir in "$primary_account" "$primary_guest"; do
  jq -e '.Port == 4450 and .CachingDirectory == "./Resources"' "$dir/Launcher.cfg" >/dev/null
done
printf '%s\n' '{"ordinary":true}' > "$production/current/settings/settings.json"
mkdir -p "$ARCADE_PASSWD_HOME/.local/share/BeamMP-Launcher"
printf 'ordinary account sentinel\n' > "$ARCADE_PASSWD_HOME/.local/share/BeamMP-Launcher/key"
printf 'managed account sentinel\n' > "$primary_account/key"
printf '%s\n' '{"tos":true}' > "$primary/current/settings/BeamMP/config.json"
jq '.testSetting = 42' "$primary_game" > "$tmp/game"
cp "$tmp/game" "$primary_game"
"$clients" primary-prepare --port 4452
jq -e '.launcherPort == 4452 and .enableMcp == true and .testSetting == 42 and (has("ordinary") | not)' "$primary_game" >/dev/null
[[ $(cat "$production/current/settings/settings.json") == '{"ordinary":true}' ]]
[[ $(cat "$primary/current/settings/BeamMP/config.json") == '{"tos":true}' ]]
[[ $(cat "$primary_account/key") == 'managed account sentinel' && ! -e $primary_guest/key ]]
[[ $(cat "$ARCADE_PASSWD_HOME/.local/share/BeamMP-Launcher/key") == 'ordinary account sentinel' ]]
[[ ! -e $primary/current/mods ]]
[[ $("$clients" check primary) == ok ]]
"$clients" prepare primary new-run demo
[[ -f $primary/current/settings/arcade-playtest/join.json && -f $primary/current/settings/arcade-playtest/demo.lines.jsonl ]]
cmp "$tmp/expected" "$sentinel"
refused 'invalid launcher port' primary-prepare --port 65535
ln -s "$production/current/settings" "$primary/current/alias"
refused "$primary/current/alias" primary-prepare
rm "$primary/current/alias"
ln "$sentinel" "$primary/current/linked"
refused "$primary/current/linked" primary-prepare
rm "$primary/current/linked"
REAL_STAT=$(command -v stat) ALIAS_DIRECTORY=$primary PROTECTED_DIRECTORY=$production/current/settings \
  PATH="$tmp/bin:$PATH" refused "$primary" primary-prepare
REAL_STAT=$(command -v stat) MOUNT_TARGET=${primary// /\\x20}/launcher PATH="$tmp/bin:$PATH" refused "$primary/launcher" primary-prepare
ARCADE_CLIENTS_HOME=$ARCADE_PASSWD_HOME/.local/share/BeamMP-Launcher \
  refused 'inside protected folder' primary-prepare

interrupted=$tmp/interrupted
mkdir "$tmp/interruption-bin"
cat > "$tmp/interruption-bin/jq" <<'STUB'
#!/usr/bin/env bash
if [[ $* == *CachingDirectory* && $1 == -n ]]; then kill -KILL "$PPID"; exit 1; fi
exec "$REAL_JQ" "$@"
STUB
chmod +x "$tmp/interruption-bin/jq"
status=0
ARCADE_CLIENTS_HOME=$interrupted REAL_JQ=$(command -v jq) PATH="$tmp/interruption-bin:$PATH" \
  "$clients" primary-prepare >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 137 'interrupted primary preparation'
[[ -f $interrupted/primary/current/settings/settings.json && ! -e $interrupted/primary/current/.arcade-client ]]
ARCADE_CLIENTS_HOME=$interrupted "$clients" primary-prepare
[[ $(cat "$interrupted/primary/current/.arcade-client") == primary ]]
jq -e '.Port == 4444' "$interrupted/primary/launcher/Launcher.cfg" >/dev/null

concurrent=$tmp/concurrent
mkdir "$tmp/concurrency-bin"
cat > "$tmp/concurrency-bin/jq" <<'STUB'
#!/usr/bin/env bash
if [[ $* == *CachingDirectory* && $1 == -n && $4 == 4450 && ! -e $READY ]]; then
  touch "$READY"
  for ((try=0; try<500; try++)); do [[ ! -e $ALLOW ]] || break; sleep 0.01; done
  [[ -e $ALLOW ]] || exit 1
fi
exec "$REAL_JQ" "$@"
STUB
chmod +x "$tmp/concurrency-bin/jq"
ARCADE_CLIENTS_HOME=$concurrent READY=$tmp/ready ALLOW=$tmp/allow REAL_JQ=$(command -v jq) \
  PATH="$tmp/concurrency-bin:$PATH" "$clients" primary-prepare --port 4450 &
first_prep=$!
for ((try=0; try<500; try++)); do [[ ! -e $tmp/ready ]] || break; sleep 0.01; done
[[ -e $tmp/ready ]]
ARCADE_CLIENTS_HOME=$concurrent "$clients" primary-prepare --port 4452 &
second_prep=$!
exec {prepared_dir}<"$concurrent/primary"
if flock -n "$prepared_dir"; then
  flock -u "$prepared_dir"
  touch "$tmp/allow"
  wait "$first_prep" "$second_prep"
  fail 'the active primary preparation did not lock its directory'
fi
exec {prepared_dir}<&-
touch "$tmp/allow"
wait "$first_prep" "$second_prep"
jq -e '.launcherPort == 4452' "$concurrent/primary/current/settings/settings.json" >/dev/null
for dir in "$concurrent/primary/launcher" "$concurrent/primary/launcher/guest"; do
  jq -e '.Port == 4452' "$dir/Launcher.cfg" >/dev/null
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
  : > "$world/cmdlines"
  : > "$world/signals"
  rm -rf -- "$world/pair"
  rm -f -- "$world"/args-* "$world"/exe-* "$world"/rewrite-* "$world"/uid-*
  rm -f -- "$world"/group-* "$world"/properties-* "$world"/exit-*
  rm -f -- "$world"/start-* "$world"/startcalls-* "$world/direct-steam" "$world/steam-ran" "$world/ps-failed-once"
  rm -rf -- "$world/scopes"
  mkdir -p "$world/pair"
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
slot_game_process() {
  local pid=$1 parent=$2 executable=$3 game_port=${4:-29400} launch_id=${5:-L1}
  process "$pid" "$parent" '===>>> BeamNGMa'
  printf '%s\n' "$executable" > "$world/exe-$pid"
  printf '%s\0' "$executable -nosteam -mcpport -arcadelaunch -userpath $game_port $launch_id $one" "${6:-}" > "$world/args-$pid"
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
start_bg env "${fast[@]}"
await_call 'slot1-launcher'
listen 127.0.0.1 4446 BeamMP-Launcher 5001
process 5001 5000 BeamMP-Launcher
await_call 'slot1-game'
slot_game_process 7777 1 "$discovered_game"
slot_game_process 6002 6000 "$discovered_game" 29400 wrong-launch
slot_game_process 6003 6000 "$discovered_game" 29401
slot_game_process 6004 6000 "$discovered_game" 29400 L1 foreign-argument
slot_game_process 6001 6000 "$discovered_game"
finish_start
exit_is "$start_status" 0 'start'
[[ $(cat "$tmp/output") == $'launcher_pid=5001\ngame_pid=6001' ]]
has $'\tlauncher\t'"$one"$'\t4446\t\t'"$discovered_launcher" "$world/calls"
has $'\tgame\t'"$one"$'\t29400\tL1\t'"$discovered_game" "$world/calls"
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
mkdir -p "$gamedir/BinLinux"
cp "$discovered_game" "$gamedir/BinLinux/BeamNG.drive.x64"
start_bg env "${fast[@]}" BEAMNG_GAME_DIR="$gamedir"
await_call 'slot1-launcher'
listen 127.0.0.1 4446 BeamMP-Launcher 5000
await_call 'slot1-game'
slot_game_process 6000 1 "$gamedir/BinLinux/BeamNG.drive.x64"
finish_start
exit_is "$start_status" 0 'start with a game folder'
[[ $(cat "$tmp/output") == $'launcher_pid=5000\ngame_pid=6000' ]]
has $'--setenv=XDG_SESSION_TYPE=wayland\t' "$world/calls"
has $'\tgame\t'"$one"$'\t29400\tL1\t'"${gamedir//\$/\$\$}/BinLinux/BeamNG.drive.x64" "$world/calls"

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
[[ ${argv[position - 1]} == "${copy//\$/\$\$}/lib/clients-ns.sh" ]]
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

cat > "$tmp/world-bin/steam" <<'STUB'
#!/usr/bin/env bash
(IFS=$'\t'; printf 'steam\t%s\n' "$*") >> "$WORLD/calls"
[[ -n ${WORLD_SCOPE:-} ]] || { echo "$*" >> "$WORLD/direct-steam"; exit 2; }
[[ $1 == -applaunch && $2 == 284160 && $3 == -arcadeLaunch && $# == 4 ]] || exit 2
scenario=${STEAM_SCENARIO:-ok}
if [[ $scenario == shaders ]]; then sleep 2.18; fi
[[ $scenario != none ]] || exit 0
launcher_parent=6290
[[ $scenario != other-parent ]] || launcher_parent=6999
peer=50000
wrapper_command='bash /fixture/bin/beammp-steam'
[[ $scenario != bad-wrapper ]] || wrapper_command='bash /fixture/bin/other-script'
[[ $scenario != substring-wrapper ]] || wrapper_command='bash /fixture/bin/not-beammp-steam-at-all'
[[ $scenario != data-wrapper ]] || wrapper_command='bash other-script --data /x/beammp-steam'
[[ $scenario != bad-tuple ]] || peer=50001
game_tail="-arcadeLaunch $4"
[[ $scenario != split-launch ]] || game_tail="-arcadeLaunch OTHER $4"
if [[ -n ${STEAM_STRANGER:-} ]]; then
  printf '6500 1 BeamNG.drive.x6\n' >> "$WORLD/processes"
  printf '6500 /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch OTHER\n' >> "$WORLD/cmdlines"
  [[ -z ${STEAM_STRANGER_SEP:-} ]] || printf '%s\0' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 "-arcadeLaunch"$'\037'"OTHER" > "$WORLD/args-6500"
fi
game_parent=6290
game_comm=BeamNG.drive.x6
game_exe=/games/BeamNG.drive/BinLinux/BeamNG.drive.x64
if [[ -n ${STEAM_SPACED_EXE:-} ]]; then
  game_exe='/mnt/Games - SSD/steamapps/common/BeamNG.drive/BinLinux/BeamNG.drive.x64'
  printf '%s\n' "$game_exe" > "$WORLD/exe-6300"
  printf '%s\0' "$game_exe" -arcadeLaunch "$4" > "$WORLD/args-6300"
fi
if [[ -n ${STEAM_REWRITE_AFTER_SELECTION:-} ]]; then
  printf '%s\0' "$game_exe -forcecloud -arcadelaunch on ${4,,}" > "$WORLD/rewrite-6300"
fi
if [[ -n ${STEAM_TWIN:-} ]]; then
  twin_parent=1
  [[ $STEAM_TWIN != wrapped ]] || twin_parent=6290
  printf '6310 %s BeamNG.drive.x6\n' "$twin_parent" >> "$WORLD/processes"
  printf '6310 /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch %s\n' "$4" >> "$WORLD/cmdlines"
fi
if [[ -n ${STEAM_CONTAINER:-} ]]; then
  printf '6293 6290 reaper\n6294 6293 srt-bwrap\n6295 6294 pv-adverb\n' >> "$WORLD/processes"
  printf '6293 /steam/reaper SteamLaunch AppId=284160\n6294 /steam/srt-bwrap --args 26\n6295 /usr/lib/pv-adverb --prefix=/usr\n' >> "$WORLD/cmdlines"
  game_parent=6295
fi
[[ -z ${STEAM_REWRITE:-} ]] || game_comm='===>>> BeamNGMa'
[[ -z ${STEAM_NEUTRAL_COMM:-} ]] || game_comm=GameThread
{
  printf '6290 1 beammp-steam\n6999 1 other-wrapper\n6300 %s %s\n6301 %s BeamMP-Launcher\n' "$game_parent" "$game_comm" "$launcher_parent"
} >> "$WORLD/processes"
if [[ -n ${STEAM_HELPERS:-} ]]; then
  printf '6305 6300 BeamNG.drive.x6\n6306 6305 BeamNG.drive.x6\n' >> "$WORLD/processes"
  printf '%s\0' "$game_exe --type=zygote --no-sandbox" > "$WORLD/args-6305"
  printf '%s\0' "$game_exe --TYPE=renderer" > "$WORLD/args-6306"
  printf '%s\n' "$game_exe" > "$WORLD/exe-6305"
  printf '%s\n' "$game_exe" > "$WORLD/exe-6306"
fi
{
  printf '6290 %s /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 %s\n' "$wrapper_command" "$game_tail"
  printf '6300 /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 %s\n' "$game_tail"
} >> "$WORLD/cmdlines"
[[ -z ${STEAM_FOREIGN_WRAPPER:-} ]] || echo 99999 > "$WORLD/uid-6290"
[[ -z ${STEAM_FOREIGN_LAUNCHER:-} ]] || echo 99999 > "$WORLD/uid-6301"
case ${STEAM_ARG:-} in
  us) printf '%s\0' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 "-arcadeLaunch"$'\037'"$4" > "$WORLD/args-6300" ;;
  tab) printf '%s\0' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch "$4" $'-x\ty' > "$WORLD/args-6300" ;;
  nl) printf '%s\0' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch "$4" $'-x\ny' > "$WORLD/args-6300" ;;
  sep) printf '%s\0' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch "$4" $'-x\037y' > "$WORLD/args-6300" ;;
esac
if [[ -n ${STEAM_REWRITE:-} ]]; then
  printf '%s\n' "$game_exe" > "$WORLD/exe-6300"
  printf '%s\0' "$game_exe -forcecloud -arcadelaunch on ${4,,}" > "$WORLD/args-6300"
fi
[[ $scenario != embedded-launch ]] || printf '%s\0' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -userpath "/x -arcadeLaunch $4" > "$WORLD/args-6300"
[[ $scenario != embedded-launch ]] || printf '%s\0' bash /fixture/bin/beammp-steam /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -userpath "/x -arcadeLaunch $4" > "$WORLD/args-6290"
[[ $scenario != spaced-wrapper ]] || printf '%s\0' bash '/fixture/a b/beammp-steam' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch "$4" > "$WORLD/args-6290"
[[ $scenario != dir-wrapper ]] || printf '%s\0' bash '/fixture/beammp-steam/other-script' > "$WORLD/args-6290"
printf 'LISTEN 0      4096       127.0.0.1:4444       0.0.0.0:*    users:(("BeamMP-Launcher",pid=6301,fd=3))\n' >> "$WORLD/listeners"
printf 'ESTAB 0      0        127.0.0.1:50000    127.0.0.1:4444 users:(("BeamNG.drive.x6",pid=6300,fd=40))\n' >> "$WORLD/connections"
printf 'ESTAB 0      0        127.0.0.1:4444     127.0.0.1:%s users:(("BeamMP-Launcher",pid=6301,fd=9))\n' "$peer" >> "$WORLD/connections"
echo 6301 > "$WORLD/pair/6300"
touch "$WORLD/steam-ran"
STUB
chmod +x "$tmp/world-bin/steam"
world_die() {
  local pid=$1 partner
  sed -i "/^$pid /d" "$WORLD/processes" "$WORLD/cmdlines"
  sed -i "/pid=$pid,/d" "$WORLD/listeners" "$WORLD/connections"
  if [[ -f $WORLD/pair/$pid ]]; then
    partner=$(<"$WORLD/pair/$pid")
    rm -f -- "$WORLD/pair/$pid"
    world_die "$partner"
  fi
}
arcade_signal() {
  printf '%s %s\n' "$1" "$2" >> "$WORLD/signals"
  [[ -z ${SIGNAL_FAILS:-} ]] || return 1
  if [[ -n ${TERM_REUSES:-} ]]; then echo 2000 > "$WORLD/start-$2"; return 0; fi
  if [[ $1 == KILL && -n ${SURVIVE_KILL:-} ]]; then return 0; fi
  if [[ $1 == KILL || -z ${STUBBORN:-} ]]; then world_die "$2"; fi
}
proc_start() {
  local count
  grep -q "^$1 " "$WORLD/processes" || return 1
  [[ $1 != "${START_VANISHED_PID:-}" ]] || return 1
  [[ $1 != "${START_UNREADABLE_PID:-}" ]] || return 2
  count=$(( $(cat "$WORLD/startcalls-$1" 2>/dev/null || echo 0) + 1 ))
  echo "$count" > "$WORLD/startcalls-$1"
  if [[ $1 == "${START_FLIP_PID:-}" ]] && (( count >= ${START_FLIP_CALL:-1000000} )); then echo 2000; return 0; fi
  if [[ -f $WORLD/start-$1 ]]; then cat "$WORLD/start-$1"; else echo 1000; fi
}
proc_group() { cat -- "$WORLD/group-$1" 2>/dev/null; }
export -f world_die arcade_signal proc_start proc_group
own=$ARCADE_OWN_USER
own_settings=$own/settings/settings.json
own_fast=(ARCADE_OWN_TIMEOUT=1 ARCADE_CLIENTS_POLL=0.05)
mkdir -p "$own/settings"
write_own() { printf '%s\n' "$1" > "$own_settings"; }
no_signals() { [[ ! -s $world/signals ]]; }
own_game() {
  process 6099 1 beammp-steam
  process 6100 6099 BeamNG.drive.x6
  process 6101 6099 BeamMP-Launcher
  printf '6099 bash /fixture/bin/beammp-steam /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch OLD\n' >> "$world/cmdlines"
  printf '6100 /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch OLD\n' >> "$world/cmdlines"
  listen 127.0.0.1 4444 BeamMP-Launcher 6101
  echo 6101 > "$world/pair/6100"
}
bare_game() {
  process 6100 1 BeamNG.drive.x6
  printf '6100 /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch OLD\n' >> "$world/cmdlines"
}
extra_game() {
  process 6200 1 BeamNG.drive.x6
  printf '6200 /games2/BeamNG.drive/BinLinux/BeamNG.drive.x64 -nosteam -userpath /somewhere\n' >> "$world/cmdlines"
}
own_refused() {
  local text=$1 command=$2 status=0 before after
  before=$(cksum -- "$own_settings" 2>&1) || true
  if [[ $command == own-start ]]; then
    env "${own_fast[@]}" "$clients" own-start --launch L9 >"$tmp/output" 2>"$tmp/error" || status=$?
  else
    env "${own_fast[@]}" "$clients" own-check >"$tmp/output" 2>"$tmp/error" || status=$?
  fi
  after=$(cksum -- "$own_settings" 2>&1) || true
  cmp "$tmp/expected" "$sentinel"
  if [[ $status != 1 ]] || ! grep -Fq -- "$text" "$tmp/error"; then
    printf 'expected own refusal for %s from %s (exit %s): ' "$text" "$command" "$status" >&2
    cat "$tmp/error" >&2
    exit 1
  fi
  [[ $before == "$after" ]] || fail "$command changed the own settings"
  [[ ! -s $tmp/output ]] || fail "$command printed on a refusal: $(cat "$tmp/output")"
  no_calls
  no_signals
}
own_check_refusals() {
  reset_world
  own_game
  extra_game
  write_own '{"enableMcp":true,"launcherPort":4445}'
  own_refused launcherPort "$1"
  write_own '{"enableMcp":true,"launcherPort":"4444x"}'
  own_refused launcherPort "$1"
  write_own '{"enableMcp":true,"launcherIp":"localhost"}'
  own_refused launcherIp "$1"
  write_own '{"launcherPort":4444,"launcherIp":"127.0.0.1"}'
  own_refused enableMcp "$1"
  write_own '{"enableMcp":false}'
  own_refused enableMcp "$1"
  write_own '{"enableMcp":"true"}'
  own_refused enableMcp "$1"
  write_own 'broken json'
  own_refused settings.json "$1"
  write_own '[1]'
  own_refused settings.json "$1"
  rm -- "$own_settings"
  own_refused enableMcp "$1"
  rmdir "$own/settings"
  own_refused "$own/settings" "$1"
  local real=$ARCADE_OWN_USER
  ARCADE_OWN_USER=$tmp/nowhere/current own_refused "$tmp/nowhere/current" "$1"
  ARCADE_OWN_USER=$real
  mkdir -p "$own/settings"
}
own_check_refusals own-check
own_check_refusals own-start
write_own '{"enableMcp":true}'
[[ $("$clients" own-check) == ok ]]
write_own '{"enableMcp":true,"launcherPort":4444,"launcherIp":"127.0.0.1","other":1}'
[[ $("$clients" own-check) == ok ]]
refused usage own-check extra
refused usage own-stop extra
refused usage own-start
refused usage own-start --launch
refused usage own-start --other L9
refused usage own-start --launch L9 extra
refused launch own-start --launch '../x'
refused launch own-start --launch 'a b'
no_calls

reset_world
write_own '{"enableMcp":true}'
own_game
extra_game
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6100' ]]
[[ ! -s $tmp/output ]]
lacks 6200 "$world/signals"
has 6200 "$world/cmdlines"
lacks 6101 "$world/listeners"
reset_world
own_game
extra_game
STUBBORN=1 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error"
[[ $(cat "$world/signals") == $'TERM 6100\nKILL 6100' ]]
lacks 6200 "$world/signals"
reset_world
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error"
no_signals
reset_world
extra_game
listen 127.0.0.1 4444 BeamMP-Launcher 6400
status=0
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'own-stop with a listener that stays'
has 4444 "$tmp/error"
has 6400 "$tmp/error"
no_signals

own_start() {
  start_status=0
  env "${own_fast[@]}" "$@" "$clients" own-start --launch L9 >"$tmp/output" 2>"$tmp/error" || start_status=$?
}
launcher_log=$ARCADE_PASSWD_HOME/.local/share/BeamMP-Launcher/Launcher.log
mkdir -p "${launcher_log%/*}"
head -c 123 /dev/zero > "$launcher_log"
reset_world
own_game
extra_game
own_start STEAM_SCENARIO=ok
exit_is "$start_status" 0 'own-start with a running game'
[[ $(cat "$tmp/output") == $'game_pid=6300\nlauncher_pid=6301\nlauncher_log_offset=123' ]]
has 'Closing the running game to restart it for the playtest.' "$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6100' ]]
grep -Fxq $'steam\t-applaunch\t284160\t-arcadeLaunch\tL9' "$world/calls"
[[ $(grep -c '^steam' "$world/calls") == 1 ]]
has 6200 "$world/cmdlines"
cmp "$tmp/expected" "$sentinel"
reset_world
rm -- "$launcher_log"
own_start STEAM_SCENARIO=ok
exit_is "$start_status" 0 'own-start without a launcher log'
[[ $(cat "$tmp/output") == $'game_pid=6300\nlauncher_pid=6301\nlauncher_log_offset=0' ]]
lacks Closing "$tmp/error"
no_signals
head -c 7 /dev/zero > "$launcher_log"

for port in 4445 4444; do
  reset_world
  listen 127.0.0.1 "$port" stale-holder 7001
  own_start STEAM_SCENARIO=ok
  exit_is "$start_status" 1 "listener on $port before start"
  has "$port" "$tmp/error"
  has stale-holder "$tmp/error"
  has 7001 "$tmp/error"
  lacks steam "$world/calls"
  no_signals
  [[ ! -s $tmp/output ]]
done
reset_world
own_game
listen 127.0.0.1 4445 second-holder 7002
own_start STEAM_SCENARIO=ok
exit_is "$start_status" 1 'own-start with a running game and a held second port'
has 4445 "$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6100' ]]
lacks steam "$world/calls"

reset_world
mkdir -p "$tmp/scaled-time"
cat > "$tmp/scaled-time/awk" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -v && $2 =~ ^seconds=([0-9]+)$ && $3 == *'seconds * 1000'* ]]; then
  printf '%s\n' "${BASH_REMATCH[1]}" >> "$WORLD/scaled-waits"
  printf '%d' "$((BASH_REMATCH[1] * 20))"
else
  exec "$REAL_AWK" "$@"
fi
STUB
chmod +x "$tmp/scaled-time/awk"
own_start ARCADE_OWN_TIMEOUT= STEAM_SCENARIO=shaders REAL_AWK="$(command -v awk)" PATH="$tmp/scaled-time:$PATH"
exit_is "$start_status" 0 'own client paired after delayed Steam shader startup'
grep -Fxq 150 "$world/scaled-waits"
has 'game_pid=6300' "$tmp/output"

reset_world
own_start STEAM_SCENARIO=none
exit_is "$start_status" 1 'steam starting nothing'
grep -Fxq 'The game did not start through Steam within 1s (launch L9). Check Steam shader processing before retrying.' "$tmp/error"
grep -Fxq $'steam\t-applaunch\t284160\t-arcadeLaunch\tL9' "$world/calls"
[[ ! -s $tmp/output ]]
no_signals

reset_world
own_start STEAM_SCENARIO=other-parent
exit_is "$start_status" 1 'launcher with another parent'
has 4444 "$tmp/error"
has 6301 "$tmp/error"
has 6999 "$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6300' ]]
[[ ! -s $tmp/output ]]

reset_world
own_start STEAM_SCENARIO=bad-tuple
exit_is "$start_status" 1 'connection tuple that does not match'
has connection "$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6300' ]]
[[ ! -s $tmp/output ]]
cmp "$tmp/expected" "$sentinel"

reset_world
bare_game
status=0
PS_FAILS=1 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'own-stop when the process list fails'
has 'process listing failed' "$tmp/error"
no_signals
status=0
ARGS_UNREADABLE_PID=6100 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'own-stop with unreadable process arguments'
has 'process arguments' "$tmp/error"
no_signals
own_start PS_FAILS=1
exit_is "$start_status" 1 'own-start when the process list fails'
lacks steam "$world/calls"
no_signals
status=0
SIGNAL_FAILS=1 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'own-stop when signals fail'
has 'pid 6100: cannot send TERM' "$tmp/error"
has 'pid 6100: cannot send KILL' "$tmp/error"
: > "$world/signals"
status=0
SURVIVE_KILL=1 STUBBORN=1 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'own-stop with a game that survives KILL and a free port'
has 'pid 6100: still running after KILL' "$tmp/error"
[[ $(cat "$world/signals") == $'TERM 6100\nKILL 6100' ]]
lacks 6100 "$world/listeners"

reset_world
bare_game
status=0
START_FLIP_PID=6100 START_FLIP_CALL=2 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with a PID reused before TERM'
has 'pid 6100: process identity changed, not sending TERM' "$tmp/error"
no_signals
status=0
TERM_REUSES=1 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with a PID reused after TERM'
[[ $(cat "$world/signals") == 'TERM 6100' ]]
reset_world
bare_game
status=0
STUBBORN=1 START_FLIP_PID=6100 START_FLIP_CALL=3 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with a PID reused while waiting'
[[ $(cat "$world/signals") == 'TERM 6100' ]]

reset_world
own_start STEAM_SCENARIO=ok SS_CONN_FAILS=1
exit_is "$start_status" 1 'connection query failing after the launch'
has 'connection query failed' "$tmp/error"
has 'cannot list connections' "$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6300' ]]
[[ ! -s $tmp/output ]]

reset_world
own_start STEAM_SCENARIO=bad-wrapper
exit_is "$start_status" 1 'game and listener under an unrelated parent'
has 'The game did not start through Steam' "$tmp/error"
no_signals
[[ ! -s $tmp/output ]]
cmp "$tmp/expected" "$sentinel"
reset_world
own_start STEAM_SCENARIO=ok
exit_is "$start_status" 0 'own-start outside the service'
grep -Fxq $'systemd-run\t--user\t--scope\t--collect\t--unit=arcade-own-steam-L9\t--\tsteam\t-applaunch\t284160\t-arcadeLaunch\tL9' "$world/calls"
[[ ! -e $world/direct-steam ]] || fail "steam was started directly: $(cat "$world/direct-steam")"
[[ -e $world/scopes/arcade-own-steam-L9 ]]
[[ $(grep -c '^steam' "$world/calls") == 1 ]]
[[ $(cat "$tmp/output") == $'game_pid=6300\nlauncher_pid=6301\nlauncher_log_offset=7' ]]

reset_world
bare_game
status=0
START_UNREADABLE_PID=6100 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'own-stop with an unreadable start time'
has 6100 "$tmp/error"
has 'start time' "$tmp/error"
no_signals
own_start STEAM_SCENARIO=ok START_UNREADABLE_PID=6100
exit_is "$start_status" 1 'own-start with an unreadable start time'
has 'start time' "$tmp/error"
lacks steam "$world/calls"
no_signals
status=0
START_VANISHED_PID=6100 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with a process that vanished'
no_signals

reset_world
own_start STEAM_SCENARIO=substring-wrapper
exit_is "$start_status" 1 'a parent whose script only contains the name'
has 'The game did not start through Steam' "$tmp/error"
no_signals

reset_world
own_start STEAM_SCENARIO=ok PS_FAILS_ONCE_AFTER_STEAM=1 STEAM_TWIN=1
exit_is "$start_status" 1 'the process list failing right after Steam started'
has 'process listing failed' "$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6300' ]] || fail "cleanup did not stop the launched game: $(cat "$world/signals")"
[[ ! -s $tmp/output ]]

reset_world
own_start STEAM_SCENARIO=bad-tuple STEAM_STRANGER=1
exit_is "$start_status" 1 'a pairing failure next to another game'
[[ $(cat "$world/signals") == 'TERM 6300' ]] || fail "more than the launched game was signalled: $(cat "$world/signals")"
has 6500 "$world/cmdlines"
has 6500 "$world/processes"
reset_world
own_start STEAM_SCENARIO=bad-tuple TERM_REUSES=1
exit_is "$start_status" 1 'the launched game PID reused after TERM'
[[ $(cat "$world/signals") == 'TERM 6300' ]]
reset_world
mkdir -p "$world/scopes"
: > "$world/scopes/arcade-own-steam-L9"
own_start STEAM_SCENARIO=ok
exit_is "$start_status" 1 'a scope that cannot be started'
has 'Unit arcade-own-steam-L9.scope was already loaded' "$tmp/error"
no_signals

reset_world
own_start STEAM_SCENARIO=split-launch
exit_is "$start_status" 1 'a launch id that is not right after -arcadeLaunch'
grep -Fxq 'The game did not start through Steam within 1s (launch L9). Check Steam shader processing before retrying.' "$tmp/error"
no_signals

reset_world
own_start STEAM_SCENARIO=embedded-launch
exit_is "$start_status" 1 'a launch id inside another argument'
grep -Fxq 'The game did not start through Steam within 1s (launch L9). Check Steam shader processing before retrying.' "$tmp/error"
no_signals

reset_world
own_start STEAM_SCENARIO=spaced-wrapper
exit_is "$start_status" 0 'a wrapper whose path has a space and whose basename is beammp-steam'
no_signals

reset_world
own_start STEAM_SCENARIO=dir-wrapper
exit_is "$start_status" 1 'a wrapper script that only has beammp-steam as a folder'
has 'The game did not start through Steam' "$tmp/error"
no_signals

reset_world
own_start STEAM_SCENARIO=data-wrapper
exit_is "$start_status" 1 'a shell process with beammp-steam in a data argument'
has 'The game did not start through Steam' "$tmp/error"
no_signals

reset_world
own_start STEAM_TWIN=wrapped
exit_is "$start_status" 1 'two wrapped games with the same launch id'
has 'The game did not start through Steam' "$tmp/error"
no_signals

reset_world
own_start STEAM_TWIN=wrapped PS_FAILS_ONCE_AFTER_STEAM=1
exit_is "$start_status" 1 'cleanup with two wrapped games with the same launch id'
has 'process listing failed' "$tmp/error"
no_signals

reset_world
own_start STEAM_TWIN=1
exit_is "$start_status" 0 'a wrapped game after an unwrapped twin with the same launch id'
has 'game_pid=6300' "$tmp/output"
no_signals

reset_world
own_start STEAM_SCENARIO=bad-tuple STEAM_TWIN=1
exit_is "$start_status" 1 'a pairing failure next to a second game with the same launch id'
[[ $(cat "$world/signals") == 'TERM 6300' ]] || fail "more than the selected game was signalled: $(cat "$world/signals")"
has 6310 "$world/processes"

reset_world
own_start STEAM_SCENARIO=ok STEAM_CONTAINER=1 STEAM_REWRITE=1 STEAM_HELPERS=1
exit_is "$start_status" 0 'a game inside the Steam runtime container with a rewritten name and command line'
[[ $(cat "$tmp/output") == $'game_pid=6300\nlauncher_pid=6301\nlauncher_log_offset=7' ]] || fail "wrong game or launcher selected: $(cat "$tmp/output")"
no_signals

reset_world
own_start STEAM_SCENARIO=bad-tuple STEAM_CONTAINER=1 STEAM_REWRITE=1 STEAM_HELPERS=1
exit_is "$start_status" 1 'a pairing failure inside the Steam runtime container'
[[ $(cat "$world/signals") == 'TERM 6300' ]] || fail "cleanup must stop the main game only, not its helpers: $(cat "$world/signals")"

reset_world
own_start STEAM_CONTAINER=1 STEAM_REWRITE=1 STEAM_NEUTRAL_COMM=1
exit_is "$start_status" 0 'a game with rewritten arguments and a neutral comm'
has 'game_pid=6300' "$tmp/output"

for rewrite in '' 1; do
  reset_world
  own_start STEAM_SPACED_EXE=1 STEAM_REWRITE="$rewrite"
  exit_is "$start_status" 0 "a game executable under Games - SSD (rewrite=${rewrite:-off})"
  has 'game_pid=6300' "$tmp/output"
done

reset_world
own_start STEAM_SCENARIO=bad-tuple STEAM_CONTAINER=1 STEAM_SPACED_EXE=1 STEAM_REWRITE_AFTER_SELECTION=1 STEAM_HELPERS=1
exit_is "$start_status" 1 'cleanup after the selected game rewrites its arguments'
has 'no established connection' "$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6300' ]] || fail "cleanup signalled the wrong processes: $(cat "$world/signals")"
has 6305 "$world/processes"
has 6306 "$world/processes"

reset_world
process 6090 1 beammp-steam
process 6093 6090 reaper
process 6095 6093 pv-adverb
process 6100 6095 '===>>> BeamNGMa'
process 6105 6100 BeamNG.drive.x6
process 6101 6090 BeamMP-Launcher
process 6200 1 '===>>> BeamNGMa'
printf '6090 bash /fixture/bin/beammp-steam /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch OLD\n' >> "$world/cmdlines"
printf '6093 /steam/reaper SteamLaunch\n6095 /usr/lib/pv-adverb --prefix=/usr\n' >> "$world/cmdlines"
printf '%s\0' '/games/BeamNG.drive/BinLinux/BeamNG.drive.x64 --TYPE=gpu-process' > "$world/args-6105"
printf '%s\n' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 > "$world/exe-6105"
printf '%s\0' '/games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -forcecloud -arcadelaunch on old' > "$world/args-6100"
printf '%s\0' '/games2/BeamNG.drive/BinLinux/BeamNG.drive.x64 -NoSteam -mcpport 4447 -arcadelaunch on x' > "$world/args-6200"
status=0
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with a rewritten game whose executable is unreadable'
no_signals || fail "own-stop signalled a process without a recognized main game: $(cat "$world/signals")"
printf '%s\n' /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 > "$world/exe-6100"
printf '%s\n' /games2/BeamNG.drive/BinLinux/BeamNG.drive.x64 > "$world/exe-6200"
status=0
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with a rewritten game, its helpers and a rewritten extra client'
[[ $(cat "$world/signals") == 'TERM 6100' ]] || fail "own-stop must stop only the main own game: $(cat "$world/signals")"

reset_world
bare_game
process 6105 6100 BeamNG.drive.x6
process 6200 1 BeamNG.drive.x6
game_exe=/games/BeamNG.drive/BinLinux/BeamNG.drive.x64
printf '%s\0' "$game_exe -forcecloud -arcadelaunch on old" '' '' > "$world/args-6100"
printf '%s\0' "$game_exe --type=zygote" '' '' > "$world/args-6105"
printf '%s\0' "$game_exe -NoSteam -mcpport 4447" '' '' > "$world/args-6200"
for pid in 6100 6105 6200; do printf '%s\n' "$game_exe" > "$world/exe-$pid"; done
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error"
[[ $(cat "$world/signals") == 'TERM 6100' ]] || fail "own-stop with NUL-padded titles must stop only the main game: $(cat "$world/signals")"

reset_world
process 6400 1 indexer
printf '%s\0' 'indexing /games/BeamNG.drive.x64' > "$world/args-6400"
printf '%s\n' /usr/bin/indexer > "$world/exe-6400"
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error"
[[ ! -s $world/signals ]] || fail "own-stop signalled the indexer: $(cat "$world/signals")"

reset_world
process 6400 1 indexer
printf '%s\0' 'indexing /games/BeamNG.drive.x64' > "$world/args-6400"
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error"
no_signals || fail "own-stop signalled the indexer with an unreadable executable: $(cat "$world/signals")"

reset_world
process 6400 1 indexer
printf '%s\n' /usr/bin/indexer > "$world/exe-6400"
own_start STEAM_SCENARIO=ok ARGS_UNREADABLE_PID=6400
exit_is "$start_status" 0 'own-start with unreadable arguments for an unrelated executable'
has 'game_pid=6300' "$tmp/output"
no_signals
status=0
ARGS_UNREADABLE_PID=6400 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with unreadable arguments for an unrelated executable'
[[ $(cat "$world/signals") == 'TERM 6300' ]] || fail "own-stop must stop only the launched game: $(cat "$world/signals")"

reset_world
own_start STEAM_SCENARIO=bad-tuple START_FLIP_PID=6300 START_FLIP_CALL=2
exit_is "$start_status" 1 'the selected game PID reused before cleanup'
no_signals
has 'process identity changed, not sending TERM' "$tmp/error"

reset_world
bare_game
printf '%s\n' "$game_exe" > "$world/exe-6100"
status=0
ARGS_UNREADABLE_PID=6100 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'own-stop with unreadable arguments'
has 6100 "$tmp/error"
no_signals
own_start STEAM_SCENARIO=ok ARGS_UNREADABLE_PID=6100
exit_is "$start_status" 1 'own-start with unreadable arguments'
lacks steam "$world/calls"
no_signals
status=0
ARGS_VANISHED_PID=6100 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with a process whose arguments vanished'
no_signals

foreign_game() {
  process 6700 1 BeamNG.drive.x6
  printf '6700 /games/BeamNG.drive/BinLinux/BeamNG.drive.x64 -arcadeLaunch L9\n' >> "$world/cmdlines"
  echo 99999 > "$world/uid-6700"
}
reset_world
foreign_game
own_start STEAM_SCENARIO=ok
exit_is "$start_status" 0 'own-start next to a game owned by another user'
lacks 'Closing' "$tmp/error"
no_signals
[[ $(cat "$tmp/output") == $'game_pid=6300\nlauncher_pid=6301\nlauncher_log_offset=7' ]]
has 6700 "$world/processes"
reset_world
foreign_game
env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error"
no_signals
[[ ! -s $tmp/output ]]
reset_world
bare_game
status=0
UID_UNREADABLE_PID=6100 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'own-stop with an unreadable process owner'
has 'owner' "$tmp/error"
no_signals
status=0
UID_VANISHED_PID=6100 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with a process that vanished before its owner was read'
no_signals

reset_world
own_start STEAM_SCENARIO=ok STEAM_FOREIGN_WRAPPER=1
exit_is "$start_status" 1 'a Steam wrapper owned by another user'
has 'The game did not start through Steam' "$tmp/error"
no_signals
reset_world
own_start STEAM_SCENARIO=ok STEAM_FOREIGN_LAUNCHER=1
exit_is "$start_status" 1 'a launcher owned by another user'
[[ $(cat "$world/signals") == 'TERM 6300' ]]

for variant in us tab nl sep; do
  reset_world
  own_start STEAM_SCENARIO=ok STEAM_ARG=$variant
  exit_is "$start_status" 1 "a game argument with a control character ($variant)"
  has 'control character' "$tmp/error"
  lacks '6300' "$world/signals"
done

reset_world
own_start STEAM_SCENARIO=ok STEAM_FOREIGN_LAUNCHER=1 STEAM_STRANGER=1 STEAM_STRANGER_SEP=1
exit_is "$start_status" 1 'a failed pairing next to an unrelated game with a control character'
if [[ $(cat "$world/signals" 2>/dev/null) != 'TERM 6300' ]]; then
  echo 'FAIL: cleanup must still stop the selected game when an unrelated game has a control character' >&2
  exit 1
fi

reset_world
own_game
status=0
my_uid=99999 env "${own_fast[@]}" "$clients" own-stop >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'own-stop with an inherited my_uid'
if ! grep -qx 'TERM 6100' "$world/signals" 2>/dev/null; then
  echo 'FAIL: an inherited my_uid must not replace the account id' >&2
  exit 1
fi

reset_world
own_start STEAM_SCENARIO=ok START_FLIP_PID=6300 START_FLIP_CALL=2
exit_is "$start_status" 1 'the selected game replaced before pairing is accepted'
no_signals
has 'process identity changed' "$tmp/error"
[[ ! -s $tmp/output ]]

real_probe=$(env -u ARCADE_TEST_MODE bash -c 'source probes/playtest/lib/clients-common.sh
status=0; proc_start 999999999 >/dev/null || status=$?; printf "start-absent=%s\n" "$status"
status=0; proc_start $$ >/dev/null || status=$?; printf "start-self=%s\n" "$status"
status=0; proc_uid 999999999 >/dev/null || status=$?; printf "uid-absent=%s\n" "$status"
status=0; uid=$(proc_uid $$) || status=$?; printf "uid-self=%s\n" "$status"; [[ $uid == $(id -u) ]] && echo uid-own
status=0; proc_args 999999999 >/dev/null || status=$?; printf "args-absent=%s\n" "$status"
status=0; first=$(proc_args $$ | tr "\\0" " ") || status=$?; printf "args-self=%s\n" "$status"
case $first in bash*) echo args-own;; esac')
for expectation in start-absent=1 start-self=0 uid-absent=1 uid-self=0 uid-own args-absent=1 args-self=0 args-own; do
  grep -Fxq -- "$expectation" <<< "$real_probe" || fail "real process probes: expected $expectation in: $real_probe"
done
# This Steam handoff drops the profile argument and writes into the ordinary folder.
cat > "$tmp/world-bin/steam" <<'STUB'
#!/usr/bin/env bash
: > "$WORLD/steam-ran"
printf 'unconfined Steam write\n' > "$ARCADE_PASSWD_HOME/.local/share/BeamNG/BeamNG.drive/current/mods/multiplayer/sentinel.zip"
STUB
# An ordinary Steam game and launcher can stay open while we preflight the native route.
reset_world
own_game
listen 127.0.0.1 4444 beammp-launcher 6101
"$clients" primary-preflight --port 4450 || fail 'native preflight refused with the ordinary game open'
no_signals
[[ ! -e $world/steam-ran ]]
cmp "$tmp/expected" "$sentinel"
listen 127.0.0.1 4450 unrelated 7200
refused 'port 4450' primary-preflight --port 4450
no_signals

reset_world
own_game
"$clients" primary-prepare --port 4450
owner=0123456789abcdef01234567
managed=(primary-start --launch R-you-1 --owner "$owner" --port 4450 --auth account --bind-to arcade-playtest-R.service)
export MANAGED_SCENARIO=ok
absolute_clients=$(realpath -e -- "$clients")
(cd "$tmp" && ARCADE_CLIENTS_HOME='arcade [clients]///' MANAGED_SCENARIO=rewrite env "${fast[@]}" "$absolute_clients" "${managed[@]}") >"$tmp/output" 2>"$tmp/error" || { cat "$tmp/error" >&2; fail 'managed native launch'; }
for result in game_pid=6001 game_start=1000 launcher_pid=5001 launcher_start=1000 launcher_log_offset=0; do
  grep -Fxq -- "$result" "$tmp/output" || fail "managed start omitted $result"
done
[[ ! -e $world/steam-ran ]]
no_signals
cmp "$tmp/expected" "$sentinel"
has $'\tlauncher\t'"$ARCADE_CLIENTS_HOME/primary"$'\t4450\taccount\t'"$discovered_launcher" "$world/calls"
has $'\tgame\t'"$ARCADE_CLIENTS_HOME/primary"$'\t29440\tR-you-1\t'"$discovered_game" "$world/calls"
for part in launcher game; do
  has 'RemainAfterExit=yes' "$world/properties-arcade-playtest-R-you-1-primary-$part"
done
lacks '--collect' "$world/calls"
status_args=(primary-status --launch R-you-1 --owner "$owner" --game-pid 6001 --game-start 1000 --launcher-pid 5001 --launcher-start 1000)
"$clients" "${status_args[@]}"
printf '2000\n' > "$world/start-6001"
refused 'process identity changed' "${status_args[@]}"
"$clients" primary-stop --launch R-you-1 --owner "$owner"
[[ ! -e $world/units/arcade-playtest-R-you-1-primary-game && ! -e $world/units/arcade-playtest-R-you-1-primary-launcher ]]
no_signals

for scenario in unrelated replaced wrong-profile wrong-launch timeout game-fails launcher-exited game-exited game-failed-before-ready; do
  reset_world
  own_game
  case $scenario in
    unrelated|replaced) expected='launcher listener' ;;
    wrong-profile|wrong-launch|timeout) expected='no matching BeamNG process' ;;
    game-fails) expected='cannot start unit' ;;
    launcher-exited) expected='unit stopped before the launcher listener opened (state active/exited' ;;
    game-exited) expected='unit stopped before the game started (state active/exited' ;;
    game-failed-before-ready) expected='result exit-code, status 7' ;;
  esac
  MANAGED_SCENARIO=$scenario start_refused "$expected" "${managed[@]}"
  [[ ! -e $world/units/arcade-playtest-R-you-1-primary-launcher && ! -e $world/units/arcade-playtest-R-you-1-primary-game ]]
  if [[ $scenario == unrelated || $scenario == launcher-exited ]]; then lacks 'R-you-1-primary-game' "$world/calls"; fi
  no_signals
  [[ ! -e $world/steam-ran ]]
done
for part in launcher game; do
  reset_world
  own_game
  collision=arcade-playtest-R-you-1-primary-$part
  printf '9200\n' > "$world/units/$collision"
  start_refused 'cannot start unit' "${managed[@]}"
  [[ -e $world/units/$collision ]] || fail "failed submission stopped the foreign $part unit"
  "$clients" primary-stop --launch R-you-1 --owner "$owner"
  [[ -e $world/units/$collision ]] || fail "normal cleanup stopped the foreign $part unit"
  no_signals
done

reset_world
own_game
env "${fast[@]}" "$clients" "${managed[@]}" --sign-in >"$tmp/output" 2>"$tmp/error"
game_unit=arcade-playtest-R-you-1-primary-game
has 'RemainAfterExit=yes' "$world/properties-$game_unit"
world_die 6001
status=0
"$clients" "${status_args[@]}" --sign-in || status=$?
exit_is "$status" 4 'PID exited before systemd published its result'
printf 'ActiveState=active\nSubState=exited\nResult=success\nExecMainCode=1\nExecMainStatus=0\n' > "$world/exit-$game_unit"
status=0
"$clients" "${status_args[@]}" --sign-in || status=$?
exit_is "$status" 3 'clean sign-in game shutdown'
printf 'ActiveState=failed\nSubState=failed\nResult=exit-code\nExecMainCode=1\nExecMainStatus=7\n' > "$world/exit-$game_unit"
refused 'managed game exited unsuccessfully (result exit-code, status 7)' "${status_args[@]}" --sign-in
"$clients" primary-stop --launch R-you-1 --owner "$owner"
[[ ! -e $world/units/$game_unit ]]
has $'systemctl\t--user\treset-failed\t--\t'"$game_unit.service" "$world/calls"

unset MANAGED_SCENARIO

echo 'client manager tests passed'
