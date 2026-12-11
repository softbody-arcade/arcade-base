#!/usr/bin/env bash
set -Eeuo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

fail() {
  printf 'Discovery test failed: %s\n' "$*" >&2
  exit 1
}

source "$here/../lib/clients-common.sh"
[[ -f $here/../lib/discovery.sh ]] || fail 'missing discovery.sh (discover_game, discover_launcher, steam_launch_route)'
source "$here/../lib/discovery.sh"

export ARCADE_TEST_MODE=1 ARCADE_PASSWD_HOME="$tmp/account home" SPAWN_SENTINEL="$tmp/process-started"
unset BEAMNG_GAME_DIR
home=$ARCADE_PASSWD_HOME
steam=$home/.local/share/Steam
catalog=$steam/steamapps/libraryfolders.vdf

make_executable() {
  mkdir -p -- "${1%/*}"
  printf '#!/usr/bin/env bash\ntouch -- "$SPAWN_SENTINEL"\n' > "$1"
  chmod +x -- "$1"
}

app() {
  local lib=$1 install=${2:-BeamNG.drive} id=${3:-284160}
  make_executable "$lib/steamapps/common/$install/BinLinux/BeamNG.drive.x64"
  cat > "$lib/steamapps/appmanifest_284160.acf" <<VDF
"AppState" {
    "appid" "$id"
    "installdir" "$install"
    "StateFlags" "4"
}
VDF
}

expect() {
  local expected=$1 actual
  shift
  actual=$("$@") || fail "$* exited with an error"
  [[ $actual == "$expected" ]] || fail "$* yielded '$actual', expected '$expected'"
}

expect_error() {
  local expected=$1
  shift
  if "$@" > "$tmp/stdout" 2> "$tmp/stderr"; then fail "$* succeeded"; fi
  [[ ! -s $tmp/stdout ]] || fail "$* printed a result on failure"
  grep -Fq -- "$expected" "$tmp/stderr" || fail "$* error did not contain '$expected'"
}

with_path() (
  PATH=$1
  shift
  "$@"
)

snapshot() {
  rm -rf -- "$tmp/snapshot"
  cp -a -- "$home" "$tmp/snapshot"
}

unchanged() {
  diff -r --no-dereference -- "$tmp/snapshot" "$home" ||
    fail 'Steam or account fixture files changed'
  [[ ! -e $SPAWN_SENTINEL ]] || fail 'discovery launched an executable'
}

app "$steam"
mkdir -p -- "$home/.steam"
ln -s -- "$steam" "$home/.steam/root"
ln -s -- "$steam" "$home/.steam/steam"
snapshot
expect "$steam/steamapps/common/BeamNG.drive/BinLinux/BeamNG.drive.x64" discover_game
unchanged

secondary=$home/'Games "SSD" \ $(touch "$SPAWN_SENTINEL")'
app "$secondary" 'BeamNG Custom'
encoded=${secondary//\\/\\\\}
encoded=${encoded//\"/\\\"}
cat > "$catalog" <<VDF
"libraryfolders"
{
    "0" { "path" "$steam" "apps" { "284160" "1" } }
    "1"
    {
        "path" "$encoded" // VDF-escaped path
        "apps" { "284160" "1" }
    }
}
VDF
snapshot
expect_error 'ambiguous' discover_game
unchanged
rm -- "$steam/steamapps/common/BeamNG.drive/BinLinux/BeamNG.drive.x64"
snapshot
expect "$secondary/steamapps/common/BeamNG Custom/BinLinux/BeamNG.drive.x64" discover_game
unchanged

app "$steam" BeamNG.drive 999999
snapshot
expect "$secondary/steamapps/common/BeamNG Custom/BinLinux/BeamNG.drive.x64" discover_game
unchanged

explicit="$home/manual install"
make_executable "$explicit/BinLinux/BeamNG.drive.x64"
snapshot
BEAMNG_GAME_DIR="$explicit" expect "$explicit/BinLinux/BeamNG.drive.x64" discover_game
BEAMNG_GAME_DIR="$explicit/missing dir" expect_error "$explicit/missing dir" discover_game
BEAMNG_GAME_DIR='' expect_error 'BEAMNG_GAME_DIR' discover_game
unchanged

toolbin="$tmp/tools"
mkdir -- "$toolbin"
launcher="$home/.local/bin/beammp-launcher"
path_launcher="$home/other bin/beammp-launcher"
make_executable "$launcher"
make_executable "$path_launcher"
snapshot
expect "$path_launcher" with_path "${path_launcher%/*}:$toolbin" discover_launcher
expect "$launcher" with_path "$toolbin" discover_launcher
unchanged
chmod -x -- "$launcher"
snapshot
expect_error 'beammp-launcher' with_path "$toolbin" discover_launcher
unchanged

account_one=$steam/userdata/111111/config/localconfig.vdf
account_two=$steam/userdata/222222/config/localconfig.vdf
mkdir -p -- "${account_one%/*}" "${account_two%/*}" "$steam/config"
cat > "$steam/config/loginusers.vdf" <<'VDF'
"users"
{
    "76561197960376839" { "MostRecent" "1" }
    "76561197960487950" { "MostRecent" "0" }
}
VDF

config() {
  local dest=$1 options_line=${2:-}
  cat > "$dest" <<VDF
"UserLocalConfigStore"
{
    "Software" { "Valve" { "Steam" { "apps"
    {
        "42" { "LaunchOptions" "other-app-wrapper %command%" }
        "284160" {
            "LastPlayed" "123"
            $options_line
        }
    }
    } } }
    "Ignored" "path with a quote \" and backslash \\\\"
}
VDF
}

config "$account_one"
config "$account_two" '"LaunchOptions" ""'
snapshot
expect steam steam_launch_route confined
expect native steam_launch_route unconfined
expect native steam_launch_route
unchanged

for options in \
  '"LaunchOptions" "~/.local/bin/beammp-steam %command%"' \
  '"launchoptions" "%command% -userpath \"/some path/Data\\ Drive\""' \
  '"LaunchOptions" "env SOMETHING=yes %command%"' \
  '"LaunchOptions" "" "LaunchOptions" "unknown %command%"' \
  '"LaunchOptions" { "other" "" }'; do
  config "$account_two" "$options"
  snapshot
  expect native steam_launch_route confined
  unchanged
done

config "$account_two" '"LaunchOptions" "unknown %command%"'
snapshot
(
  set -f
  expect native steam_launch_route confined
)
unchanged

printf '"UserLocalConfigStore" { "Software" {' > "$account_two"
snapshot
expect native steam_launch_route confined
unchanged

config "$account_two"
rm -- "$account_one"
snapshot
expect steam steam_launch_route confined
unchanged

printf 'Discovery tests passed\n'
