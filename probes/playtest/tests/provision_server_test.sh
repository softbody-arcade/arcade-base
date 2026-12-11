#!/usr/bin/env bash
set -Eeuo pipefail

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { printf 'provision server: %s\n' "$1" >&2; exit 1; }
source_path=probes/playtest/provision-server
[[ -x $source_path ]] || fail 'the provision-server entry point is missing'
mkdir -p "$work/helper" "$work/bin" "$work/checkout with spaces"
cp "$source_path" "$work/helper/provision-server"
helper=$work/helper/provision-server
manifest=$work/helper/server-assets.json
export TEST_RELEASE=$work/upstream-server
export TEST_DOWNLOAD_LOG=$work/download.log
unset ARCADE_BEAMMP_SERVER
cat > "$TEST_RELEASE" <<'SERVER'
#!/bin/sh
[ "$1" = --version ] || exit 10
printf '%s\n' 'BeamMP-Server v3.9.3'
SERVER
chmod +x "$TEST_RELEASE"
cat > "$work/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -eu
printf 'called\n' >> "$TEST_DOWNLOAD_LOG"
while [[ $1 != --output ]]; do shift; done
out=$2
[[ ${*: -1} == https://release.example/BeamMP-Server ]] || exit 97
case ${TEST_DOWNLOAD:-ok} in
  early) head -c 10 "$TEST_RELEASE" > "$out"; exit 18 ;;
  digest) head -c 10 "$TEST_RELEASE" > "$out"; exit 0 ;;
  race) mkdir -p "$TEST_DESTINATION"; printf 'foreign\n' > "$TEST_DESTINATION/owned-by-caller" ;;
  wait) sleep 0.3 ;;
esac
cp "$TEST_RELEASE" "$out"
CURL
chmod +x "$work/bin/curl"
export PATH="$work/bin:$PATH"
make_manifest() {
  local digest
  digest=$(sha256sum "$TEST_RELEASE")
  printf '{"version":"3.9.3","system":"%s","machine":"%s","url":"https://release.example/BeamMP-Server","sha256":"%s"}\n' \
    "$(uname -s)" "$(uname -m)" "${digest%% *}" > "$manifest"
}
make_manifest

provision() { "$helper" "$1"; }
refuse() {
  if provision "$1" > "$work/output" 2> "$work/error"; then fail "accepted $1"; fi
  [[ ! -s $work/output && -s $work/error ]] || fail 'refusal must report its error without publishing readiness'
}

fresh="$work/checkout with spaces/.testserver"
[[ $(provision "$fresh") == $'port=30814\nmanaged=yes' ]] || fail 'fresh defaults'
cmp "$TEST_RELEASE" "$fresh/BeamMP-Server"
[[ -x $fresh/BeamMP-Server && -d $fresh/Resources/Server && -d $fresh/Resources/Client && -f $fresh/.arcade-playtest-server ]] || fail 'incomplete managed layout'
python3 - "$fresh/ServerConfig.toml" <<'PY'
import sys
try:
    import tomllib
except ModuleNotFoundError:
    import tomli as tomllib
with open(sys.argv[1], 'rb') as config:
    general = tomllib.load(config)['General']
assert general['IP'] == '::ffff:127.0.0.1'
assert general['Port'] == 30814
assert general['AllowGuests'] is True
assert general['Private'] is True
assert general['AuthKey'] == 'local-playtest'
PY
[[ $(stat -c '%a' "$fresh") == 700 && $(stat -c '%a' "$fresh/ServerConfig.toml") == 600 ]] || fail 'the managed setup must be private'
[[ $(provision "$fresh") == $'port=30814\nmanaged=yes' && $(wc -l < "$TEST_DOWNLOAD_LOG") == 1 ]] || fail 'verified reuse downloaded again'
printf '\nmodified\n' >> "$fresh/BeamMP-Server"
refuse "$fresh"

fixture=$work/fixture
mkdir -p "$fixture/Resources/Server"
cp "$TEST_RELEASE" "$fixture/BeamMP-Server"
printf 'game fixture\n' > "$fixture/Resources/Server/settings.json"
cat > "$fixture/ServerConfig.toml" <<'TOML'
[General]
Name = "Test #1"
IP = '127.0.0.1'
Port = 30923 # different from the default
AuthKey = 'fixture-placeholder'
AllowGuests = false
TOML
cp "$fixture/ServerConfig.toml" "$work/config-copy"
[[ $(provision "$fixture") == $'port=30923\nmanaged=no' ]] || fail 'caller port and ownership'
cmp "$fixture/ServerConfig.toml" "$work/config-copy"
[[ $(<"$fixture/Resources/Server/settings.json") == 'game fixture' && ! -e $fixture/.arcade-playtest-server ]] || fail 'caller fixture changed'
sed "s/^IP = .*/IP = '::ffff:127.0.0.1'/" "$work/config-copy" > "$fixture/ServerConfig.toml"
cp "$fixture/ServerConfig.toml" "$work/mapped-copy"
[[ $(provision "$fixture") == $'port=30923\nmanaged=no' ]] || fail 'caller fixture with mapped loopback'
cmp "$fixture/ServerConfig.toml" "$work/mapped-copy"
for bad in '0.0.0.0' '::' '192.0.2.1' '::ffff:192.0.2.1'; do
  sed "s/^IP = .*/IP = '$bad'/" "$work/config-copy" > "$fixture/ServerConfig.toml"
  cp "$fixture/ServerConfig.toml" "$work/bad-copy"
  refuse "$fixture"
  cmp "$fixture/ServerConfig.toml" "$work/bad-copy"
done
sed '/^IP = /d' "$work/config-copy" > "$fixture/ServerConfig.toml"
refuse "$fixture"
cp "$work/config-copy" "$fixture/ServerConfig.toml"
ln -s "$fixture" "$work/alias"
refuse "$work/alias"
ln -s "$work" "$work/parent-alias"
refuse "$work/parent-alias/missing"
[[ ! -e $work/missing ]] || fail 'symlinked parent received a server'
rm "$fixture/ServerConfig.toml"
ln "$work/config-copy" "$fixture/ServerConfig.toml"
refuse "$fixture"
rm "$fixture/ServerConfig.toml"
refuse "$fixture"
[[ ! -e $fixture/.arcade-playtest-server && ! -e $fixture/ServerConfig.toml ]] || fail 'partial fixture was repaired'
mkdir "$work/empty"
refuse "$work/empty"
[[ -z $(ls -A "$work/empty") ]] || fail 'empty caller directory was modified'

installed="$work/installed binary"
cp "$TEST_RELEASE" "$installed"
printf '\n' >> "$installed"
count=$(wc -l < "$TEST_DOWNLOAD_LOG")
[[ $(ARCADE_BEAMMP_SERVER="$installed" provision "$work/from-installed") == $'port=30814\nmanaged=yes' ]] || fail 'compatible installed source was not used'
cmp "$installed" "$work/from-installed/BeamMP-Server"
[[ $(wc -l < "$TEST_DOWNLOAD_LOG") == "$count" ]] || fail 'installed source unexpectedly downloaded'

[[ $(provision "$work/pinned-cache") == $'port=30814\nmanaged=yes' ]] || fail 'cache did not use the initial pin'
cp "$manifest" "$work/initial-manifest"
sed -E 's/"sha256":"[0-9a-f]{64}"/"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"/' \
  "$work/initial-manifest" > "$manifest"
refuse "$work/pinned-cache"
cmp "$TEST_RELEASE" "$work/pinned-cache/BeamMP-Server"
[[ $(provision "$work/from-installed") == $'port=30814\nmanaged=yes' ]] || fail 'the upstream digest change invalidated a compatible installed source'
cp "$work/initial-manifest" "$manifest"

for failure in early digest; do
  TEST_DOWNLOAD=$failure refuse "$work/retry"
  [[ ! -e $work/retry ]] || fail 'a partial download became visible as a server'
  [[ -z $(find "$work" -maxdepth 1 -name '.retry.arcade-provision.*' -type d -print) ]] || fail 'failed download left temporary stage'
done
[[ $(provision "$work/retry") == $'port=30814\nmanaged=yes' ]] || fail 'retry did not publish a complete server'

TEST_DESTINATION=$work/race TEST_DOWNLOAD=race refuse "$work/race"
[[ $(ls -A "$work/race") == 'owned-by-caller' && $(<"$work/race/owned-by-caller") == 'foreign' ]] || fail 'publication replaced or populated a concurrently created directory'

count=$(wc -l < "$TEST_DOWNLOAD_LOG")
TEST_DOWNLOAD=wait provision "$work/concurrent" > "$work/first" &
first=$!
TEST_DOWNLOAD=wait provision "$work/concurrent" > "$work/second" &
second=$!
wait "$first"
wait "$second"
[[ $(cat "$work/first" "$work/second") == $'port=30814\nmanaged=yes\nport=30814\nmanaged=yes' ]] || fail 'concurrent runs did not consume the same verified setup'
[[ $(wc -l < "$TEST_DOWNLOAD_LOG") == "$((count + 1))" ]] || fail 'concurrent provisioners both downloaded'

printf '\nexit 12\n' > "$TEST_RELEASE"
make_manifest
refuse "$work/unusable"
[[ ! -e $work/unusable ]] || fail 'a verified digest made a non-runnable download ready'

printf '%s\n' 'provision server checks passed'
