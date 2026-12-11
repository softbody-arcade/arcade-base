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
  refuse "${1:-clients-ns}" 'usage: clients-ns.sh launcher <root> <port> [<auth> [<executable>]] | game <root> <port> <launch> [<executable>]'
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

directory_target() {
  local path=$1 resolved
  [[ -d $path ]] || refuse "$path" 'expected a production directory'
  IFS= read -r -d '' resolved < <(realpath -ez -- "$path") || refuse "$path" 'cannot resolve the game folder parent'
  [[ $resolved == "$path" ]] || refuse "$path" 'symbolic link in the game folder parent'
}

private_target() (
  local mode=$1 root=$2 port=$3 argument=$4 executable=$5 target=$6 profile=$7
  local home ancestor=$target scratch
  home=$(account_home) || exit 1
  while [[ ! -e $ancestor && ! -L $ancestor && $ancestor == "$home"/* ]]; do ancestor=${ancestor%/*}; done
  [[ $ancestor == "$home" || $ancestor == "$home"/* ]] ||
    refuse "$ancestor" 'no existing directory for the private game folder'
  directory_target "$ancestor"
  [[ /tmp != "$ancestor" && /tmp != "$ancestor"/* ]] || refuse "$ancestor" 'the private workspace would be hidden'
  check_mounts "$ancestor" 'mount below the private game folder parent' descendants
  scratch=$(mktemp -d -- /tmp/arcade-client-ns.XXXXXXXX) || refuse "$target" 'cannot allocate private workspace'
  trap 'rmdir -- "$scratch"' EXIT
  trap 'exit 130' INT TERM
  "$unshare_command" --user --map-root-user --mount --propagation private -- \
    "$self" __mounted "$(id -u)" "$(id -g)" "$mode" "$root" "$port" "$argument" "$executable" "$profile" "$ancestor" "$scratch"
)

mount_private_target() {
  local target=$1 root=$2 ancestor=$3 scratch=$4
  "$mount_command" -t tmpfs -o mode=0700 tmpfs "$scratch" && mountpoint -q -- "$scratch" ||
    refuse "$target" 'cannot create private workspace'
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
  mkdir -p -- "$target" || refuse "$target" 'cannot create private game folder'
}

client_marker_ok() {
  local marker=$1 name=$2
  [[ -f $marker && ! -L $marker ]] && [[ $(cat -- "$marker") == "$name" ]]
}

stage=${1:-}
case $stage in
  launcher|game)
    (( $# >= 3 && $# <= 5 )) || usage
    mode=$1 root=$2 port=$3 argument=${4-} executable=${5-}
    validate "$mode" "$root" "$port" "$argument"
    check_tree "$root" run
    root=$(realpath -e -- "$root") || refuse "$root" 'cannot resolve the managed client folder'
    name=${root##*/}
    profile=$(protected_root)
    production=$profile/current
    client_marker_ok "$root/current/.arcade-client" "$name" || refuse "$root/current/.arcade-client" 'missing client marker'
    if [[ $mode == launcher ]]; then
      launcher_dir "$root" "$argument" >/dev/null
      executable=${executable:-${launcher_override:-$(discover_launcher)}}
      target=$production
    else
      executable=${executable:-${game_override:-$(discover_game)}}
      target=${profile%/*}
    fi
    [[ -n $executable ]] || exit 1
    executable=$(discovery_executable "$executable") || refuse "$mode" 'expected an executable'
    if [[ ! -e $target && ! -L $target ]]; then
      private_target "$mode" "$root" "$port" "$argument" "$executable" "$target" "$profile"
      exit
    fi
    directory_target "$target"
    if [[ $mode == game ]]; then
      check_mounts "$target" 'mount in the ordinary BeamNG data folder'
      # Keep custom installations and managed profiles under the data parent visible.
      resolved_game=$(realpath -e -- "$executable") || refuse "$executable" 'cannot resolve the game executable'
      if [[ $root == "$target"/* || $executable == "$target"/* || $resolved_game == "$target"/* ]]; then
        private_target "$mode" "$root" "$port" "$argument" "$executable" "$target" "$profile"
        exit
      fi
    fi
    exec "$unshare_command" --user --map-root-user --mount --propagation private -- \
      "$self" __mounted "$(id -u)" "$(id -g)" "$mode" "$root" "$port" "$argument" "$executable" "$profile" ;;
  __mounted)
    (( $# == 9 || $# == 11 )) || usage
    uid=$2 gid=$3 mode=$4 root=$5 port=$6 argument=$7 executable=$8 profile=$9
    validate "$mode" "$root" "$port" "$argument"
    # The outer process resolved the account home before mapping the user to root.
    [[ $profile == /*/.local/share/BeamNG/BeamNG.drive && /$profile/ != */../* ]] ||
      refuse "$profile" 'invalid ordinary BeamNG folder'
    production=$profile/current
    target=$production
    if [[ $mode == game ]]; then target=${profile%/*}; fi
    if (( $# == 11 )); then
      ancestor=${10}
      [[ $ancestor == /* && ( $ancestor == "$target" || $target == "$ancestor"/* ) ]] ||
        refuse "$ancestor" 'private mount does not cover the game folder'
      mount_private_target "$target" "$root" "$ancestor" "${11}"
      if [[ $mode == game ]]; then
        # Hide any lower file without following its symlink or hard link.
        rm -f -- "$profile.ini" || refuse "$profile.ini" 'cannot hide the ordinary version file'
      fi
    elif [[ $mode == game ]]; then
      "$mount_command" -t tmpfs -o mode=0755 tmpfs "$target" &&
        [[ $(findmnt -rn -o FSTYPE --mountpoint "$target") == tmpfs ]] ||
        refuse "$target" 'cannot mount the private BeamNG data folder'
    fi
    if [[ $mode == game ]]; then
      [[ ! -L $profile && ! -L $production ]] || refuse "$production" 'symbolic link in the game folder'
      mkdir -p -- "$production" || refuse "$production" 'cannot create private game folder'
    fi
    "$mount_command" --bind "$root/current" "$production" || refuse "$production" 'cannot mount the client folder'
    exec "$unshare_command" --user --map-user="$uid" --map-group="$gid" -- \
      "$self" __run "$mode" "$root" "$port" "$argument" "$executable" ;;
  __run)
    (( $# == 6 )) || usage
    mode=$2 root=$3 port=$4 argument=$5 executable=$6
    validate "$mode" "$root" "$port" "$argument"
    name=${root##*/}
    production=$(protected_root)/current
    client_marker_ok "$production/.arcade-client" "$name" ||
      refuse "$production/.arcade-client" "production folder does not show client $name"
    [[ $production -ef $root/current ]] || refuse "$production" 'not bound to the managed client'
    if [[ $name == primary ]]; then umask 077; fi
    if [[ $mode == launcher ]]; then
      BEAMMP_DIR=$(launcher_dir "$root" "$argument") || exit 1
      export BEAMMP_DIR
      cd -- "$BEAMMP_DIR" || refuse "$BEAMMP_DIR" 'missing launcher data folder'
      exec "$executable" --port "$port" --no-launch --no-update
    fi
    cd -- "${executable%/*}" || refuse "$executable" 'missing game folder'
    export DBUS_SESSION_BUS_ADDRESS=unix:path=/dev/null XDG_DATA_HOME="$root"
    exec "$executable" -nosteam -mcpport "$port" -arcadeLaunch "$argument" -userpath "$root" ;;
  '') usage ;;
  *) refuse "$stage" 'unknown mode, expected launcher or game' ;;
esac
