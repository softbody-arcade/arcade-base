#!/usr/bin/env bash
set -Eeuo pipefail
unset CDPATH
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
source "$here/clients-common.sh"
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
  refuse "${1:-clients-ns}" 'usage: clients-ns.sh launcher|game <root> <port> [<launch>]'
}

validate() {
  local mode=$1 root=$2 port=$3 launch=${4-}
  [[ $mode == launcher || $mode == game ]] || refuse "$mode" 'expected launcher or game'
  [[ $root == /* && ${root##*/} =~ ^slot[12]$ ]] || refuse "$root" 'expected an absolute slot1 or slot2 folder'
  [[ $port =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || refuse "$port" 'invalid port'
  if [[ $mode == game ]]; then
    [[ $launch =~ ^[A-Za-z0-9_.-]+$ && $launch != . && $launch != .. ]] || refuse "$launch" 'invalid launch id'
  fi
}

client_marker_ok() {
  local marker=$1 name=$2
  [[ -f $marker && ! -L $marker ]] && [[ $(cat -- "$marker") == "$name" ]]
}

stage=${1:-}
case $stage in
  launcher|game)
    (( $# == 3 || $# == 4 )) || usage
    mode=$1 root=$2 port=$3 launch=${4-}
    [[ $mode == launcher && $# == 3 || $mode == game && $# == 4 ]] || usage
    validate "$mode" "$root" "$port" "$launch"
    check_tree "$root" run
    name=${root##*/}
    production=$(protected_root)/current
    [[ -d $production ]] || refuse "$production" 'missing production folder'
    client_marker_ok "$root/current/.arcade-client" "$name" || refuse "$root/current/.arcade-client" 'missing client marker'
    exec "$unshare_command" --user --map-root-user --mount --propagation private -- \
      "$self" __mounted "$(id -u)" "$(id -g)" "$production" "$mode" "$root" "$port" "$launch" ;;
  __mounted)
    (( $# == 8 ))
    uid=$2 gid=$3 production=$4 mode=$5 root=$6 port=$7 launch=$8
    "$mount_command" --bind "$root/current" "$production" || refuse "$production" 'cannot mount the client folder'
    exec "$unshare_command" --user --map-user="$uid" --map-group="$gid" -- \
      "$self" __run "$mode" "$root" "$port" "$launch" ;;
  __run)
    (( $# == 5 ))
    mode=$2 root=$3 port=$4 launch=$5
    validate "$mode" "$root" "$port" "$launch"
    name=${root##*/}
    production=$(protected_root)/current
    client_marker_ok "$production/.arcade-client" "$name" ||
      refuse "$production/.arcade-client" "production folder does not show client $name"
    if [[ $mode == launcher ]]; then
      launcher=$launcher_override
      if [[ -z $launcher ]]; then
        launcher=$(command -v beammp-launcher) || launcher=$(account_home)/.local/bin/beammp-launcher
      fi
      export BEAMMP_DIR=$root/launcher
      exec "$launcher" --port "$port" --no-launch --no-update
    fi
    game_dir=${BEAMNG_GAME_DIR:-$(account_home)/.local/share/Steam/steamapps/common/BeamNG.drive}
    game=${game_override:-$game_dir/BinLinux/BeamNG.drive.x64}
    cd -- "$game_dir/BinLinux" || refuse "$game_dir/BinLinux" 'missing game folder'
    exec "$game" -nosteam -mcpport "$port" -arcadeLaunch "$launch" ;;
  '') usage ;;
  *) refuse "$stage" 'unknown mode, expected launcher or game' ;;
esac
