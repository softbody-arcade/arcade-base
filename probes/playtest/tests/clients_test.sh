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
one=$ARCADE_CLIENTS_HOME/slot1
two=$ARCADE_CLIENTS_HOME/slot2
settings=$one/current/settings
cfg=$one/launcher/Launcher.cfg
game=$settings/settings.json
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
echo 'client manager tests passed'
