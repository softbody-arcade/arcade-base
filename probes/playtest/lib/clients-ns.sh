#!/usr/bin/env bash
set -Eeuo pipefail
unset CDPATH
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
source "$here/clients-common.sh"
source "$here/discovery.sh"
self=$here/clients-ns.sh

unshare_command=unshare
mount_command=mount
launcher_override=
game_override=
if [[ ${ARCADE_TEST_MODE:-} == 1 ]]; then
  unshare_command=${ARCADE_UNSHARE:-unshare}
  mount_command=${ARCADE_MOUNT:-mount}
  launcher_override=${ARCADE_LAUNCHER:-}
  game_override=${ARCADE_GAME:-}
fi

usage() {
  refuse "${1:-clients-ns}" 'usage: clients-ns.sh launcher <root> <port> [<auth>] | game <root> <port> <launch>'
}

validate() {
  local mode=$1 root=$2 port=$3 argument=$4 name=${2##*/}
  [[ $mode == launcher || $mode == game ]] || refuse "$mode" 'expected launcher or game'
  [[ $root == /* && $name =~ ^(primary|slot[12])$ ]] || refuse "$root" 'expected an absolute primary, slot1 or slot2 folder'
  [[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) || refuse "$port" 'invalid port'
  if [[ $mode == game ]]; then
    [[ $argument =~ ^[A-Za-z0-9_.-]+$ && $argument != . && $argument != .. ]] || refuse "$argument" 'invalid launch id'
  elif [[ $name == primary ]]; then
    [[ $argument == guest || $argument == account ]] || refuse "$argument" 'expected guest or account authentication'
  else
    [[ -z $argument ]] || usage "$mode"
  fi
}

launcher_dir() {
  local dir=$1/launcher auth=$2
  if [[ $auth == guest ]]; then
    dir=$dir/guest
    [[ ! -e $dir/key && ! -L $dir/key ]] || refuse "$dir/key" 'saved account login in the guest launcher directory'
  fi
  printf '%s\n' "$dir"
}

missing_target() (
  local mode=$1 root=$2 port=$3 argument=$4 production=$5
  local home ancestor=$production resolved scratch
  home=$(account_home) || exit 1
  while [[ ! -e $ancestor && ! -L $ancestor && $ancestor == "$home"/* ]]; do ancestor=${ancestor%/*}; done
  [[ -d $ancestor && ( $ancestor == "$home" || $ancestor == "$home"/* ) ]] ||
    refuse "$ancestor" 'no existing directory for the private game folder'
  IFS= read -r -d '' resolved < <(realpath -ez -- "$ancestor") || refuse "$ancestor" 'cannot resolve the game folder parent'
  [[ $resolved == "$ancestor" ]] || refuse "$ancestor" 'symbolic link in the game folder parent'
  [[ /tmp != "$ancestor" && /tmp != "$ancestor"/* ]] || refuse "$ancestor" 'the private workspace would be hidden'
  check_mounts "$ancestor" 'mount below the private game folder parent' descendants
  scratch=$(mktemp -d -- /tmp/arcade-client-ns.XXXXXXXX) || refuse "$production" 'cannot allocate private workspace'
  trap 'rmdir -- "$scratch"' EXIT
  trap 'exit 130' INT TERM
  "$unshare_command" --user --map-root-user --mount --propagation private -- \
    "$self" __mounted "$(id -u)" "$(id -g)" "$production" "$mode" "$root" "$port" "$argument" "$ancestor" "$scratch"
)

mount_missing_target() {
  local production=$1 root=$2 ancestor=$3 scratch=$4
  "$mount_command" -t tmpfs -o mode=0700 tmpfs "$scratch" && mountpoint -q -- "$scratch" ||
    refuse "$production" 'cannot create private workspace'
  mkdir -- "$scratch/lower" "$scratch/upper" "$scratch/work" "$scratch/client"
  "$mount_command" --bind "$root" "$scratch/client" || refuse "$root" 'cannot preserve the managed client folder'
  "$mount_command" --bind "$ancestor" "$scratch/lower" || refuse "$ancestor" 'cannot preserve the game folder parent'
  "$mount_command" -t overlay overlay \
    -o "userxattr,lowerdir=$scratch/lower,upperdir=$scratch/upper,workdir=$scratch/work" "$ancestor" &&
    [[ $(findmnt -rn -o FSTYPE --mountpoint "$ancestor") == overlay ]] ||
    refuse "$ancestor" 'cannot create private game folder parent (overlayfs with userxattr is required)'
  if [[ $root == "$ancestor"/* ]]; then
    "$mount_command" --bind "$scratch/client" "$root" || refuse "$root" 'cannot restore the managed client folder'
  fi
  [[ $root -ef $scratch/client ]] || refuse "$root" 'managed client folder changed in the private namespace'
  mkdir -p -- "$production" || refuse "$production" 'cannot create private game folder'
}

client_marker_ok() {
  local marker=$1 name=$2
  [[ -f $marker && ! -L $marker ]] && [[ $(cat -- "$marker") == "$name" ]]
}

stage=${1:-}
case $stage in
  launcher|game)
    (( $# == 3 || $# == 4 )) || usage
    mode=$1 root=$2 port=$3 argument=${4-}
    validate "$mode" "$root" "$port" "$argument"
    check_tree "$root" run
    root=$(realpath -e -- "$root") || refuse "$root" 'cannot resolve the managed client folder'
    name=${root##*/}
    production=$(protected_root)/current
    client_marker_ok "$root/current/.arcade-client" "$name" || refuse "$root/current/.arcade-client" 'missing client marker'
    if [[ $mode == launcher ]]; then launcher_dir "$root" "$argument" >/dev/null; fi
    if [[ ! -e $production && ! -L $production ]]; then
      missing_target "$mode" "$root" "$port" "$argument" "$production"
      exit
    fi
    [[ -d $production ]] || refuse "$production" 'expected a production directory'
    exec "$unshare_command" --user --map-root-user --mount --propagation private -- \
      "$self" __mounted "$(id -u)" "$(id -g)" "$production" "$mode" "$root" "$port" "$argument" ;;
  __mounted)
    (( $# == 8 || $# == 10 )) || usage
    uid=$2 gid=$3 production=$4 mode=$5 root=$6 port=$7 argument=$8
    if (( $# == 10 )); then mount_missing_target "$production" "$root" "$9" "${10}"; fi
    "$mount_command" --bind "$root/current" "$production" || refuse "$production" 'cannot mount the client folder'
    exec "$unshare_command" --user --map-user="$uid" --map-group="$gid" -- \
      "$self" __run "$mode" "$root" "$port" "$argument" ;;
  __run)
    (( $# == 5 )) || usage
    mode=$2 root=$3 port=$4 argument=$5
    validate "$mode" "$root" "$port" "$argument"
    name=${root##*/}
    production=$(protected_root)/current
    client_marker_ok "$production/.arcade-client" "$name" ||
      refuse "$production/.arcade-client" "production folder does not show client $name"
    if [[ $name == primary ]]; then
      [[ $production -ef $root/current ]] || refuse "$production" 'not bound to the managed client'
      umask 077
    fi
    if [[ $mode == launcher ]]; then
      launcher=$launcher_override
      if [[ -z $launcher ]]; then launcher=$(discover_launcher) || exit 1; fi
      BEAMMP_DIR=$(launcher_dir "$root" "$argument") || exit 1
      export BEAMMP_DIR
      cd -- "$BEAMMP_DIR" || refuse "$BEAMMP_DIR" 'missing launcher data folder'
      exec "$launcher" --port "$port" --no-launch --no-update
    fi
    if [[ $name == primary ]]; then
      game=${game_override:-$(discover_game)}
      [[ -n $game ]] || exit 1
      cd -- "${game%/*}" || refuse "$game" 'missing game folder'
      export DBUS_SESSION_BUS_ADDRESS=unix:path=/dev/null
      exec "$game" -nosteam -mcpport "$port" -arcadeLaunch "$argument" -userpath "$root"
    fi
    game_dir=${BEAMNG_GAME_DIR:-$(account_home)/.local/share/Steam/steamapps/common/BeamNG.drive}
    game=${game_override:-$game_dir/BinLinux/BeamNG.drive.x64}
    cd -- "$game_dir/BinLinux" || refuse "$game_dir/BinLinux" 'missing game folder'
    exec "$game" -nosteam -mcpport "$port" -arcadeLaunch "$argument" ;;
  '') usage ;;
  *) refuse "$stage" 'unknown mode, expected launcher or game' ;;
esac
