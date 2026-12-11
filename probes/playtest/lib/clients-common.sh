#!/usr/bin/env bash
set -Eeuo pipefail

refuse() {
  printf '%s: %s\n' "$1" "$2" >&2
  exit 1
}

account_home() {
  local account home
  if [[ ${ARCADE_TEST_MODE:-} == 1 && -n ${ARCADE_PASSWD_HOME:-} ]]; then
    home=$ARCADE_PASSWD_HOME
  else
    account=$(getent passwd "$(id -u)") || refuse passwd 'cannot resolve the account home'
    IFS=: read -r _ _ _ _ _ home _ <<< "$account"
  fi
  [[ $home == /* ]] || refuse "${home:-passwd}" 'invalid account home'
  printf '%s\n' "${home%/}"
}

protected_root() {
  local home
  home=$(account_home) || exit 1
  printf '%s/.local/share/BeamNG/BeamNG.drive\n' "$home"
}

own_user() {
  local production
  production=$(protected_root) || exit 1
  printf '%s\n' "${ARCADE_OWN_USER:-$production/current}"
}

own_launcher_dir() {
  local home
  home=$(account_home) || exit 1
  printf '%s/.local/share/BeamMP-Launcher\n' "$home"
}

own_launcher_log() {
  local dir
  dir=$(own_launcher_dir) || exit 1
  printf '%s/Launcher.log\n' "$dir"
}

if [[ ${ARCADE_TEST_MODE:-} == 1 ]] && declare -F arcade_signal >/dev/null; then
  :
else
  arcade_signal() { kill -s "$1" -- "$2" 2>/dev/null; }
fi

if [[ ${ARCADE_TEST_MODE:-} == 1 ]] && declare -F proc_start >/dev/null; then
  :
else
  proc_start() {
    local stat rest
    local -a fields
    if ! stat=$(cat -- "/proc/$1/stat" 2>/dev/null); then
      [[ -e /proc/$1 ]] || return 1
      return 2
    fi
    rest=${stat##*) }
    read -ra fields <<< "$rest"
    [[ ${fields[19]-} =~ ^[0-9]+$ ]] || return 2
    printf '%s\n' "${fields[19]}"
  }
fi

if [[ ${ARCADE_TEST_MODE:-} == 1 ]] && declare -F proc_uid >/dev/null; then
  :
else
  proc_uid() {
    local uid
    if ! uid=$(stat -c %u -- "/proc/$1" 2>/dev/null); then
      [[ -e /proc/$1 ]] || return 1
      return 2
    fi
    [[ $uid =~ ^[0-9]+$ ]] || return 2
    printf '%s\n' "$uid"
  }
fi

if [[ ${ARCADE_TEST_MODE:-} == 1 ]] && declare -F proc_args >/dev/null; then
  :
else
  proc_args() {
    if cat -- "/proc/$1/cmdline" 2>/dev/null; then return 0; fi
    [[ -e /proc/$1 ]] || return 1
    return 2
  }
fi

declare -a protected_dirs=()
declare -A protected_ids=()
protection_loaded=false

load_protection() {
  local production launcher own path resolved ids id
  production=$(protected_root) || exit 1
  launcher=$(own_launcher_dir) || exit 1
  local paths=("$production" "$launcher")
  if [[ ${XDG_DATA_HOME:-} == /* ]]; then
    paths+=("$XDG_DATA_HOME/BeamMP-Launcher" "$XDG_DATA_HOME/BeamNG/BeamNG.drive")
  fi
  for own in "$production/current" "${ARCADE_OWN_USER:-$production/current}"; do
    IFS= read -r -d '' resolved < <(realpath -mz -- "$own/..") || refuse "$own" 'cannot resolve own folder'
    paths+=("$resolved")
  done
  for path in "${paths[@]}"; do
    IFS= read -r -d '' resolved < <(realpath -mz -- "$path") || refuse "$path" 'cannot resolve protected folder'
    local existing
    for existing in "${protected_dirs[@]}"; do [[ $resolved != "$existing" ]] || continue 2; done
    protected_dirs+=("$resolved")
    [[ $resolved != / ]] || refuse "$resolved" 'protected folder covers all destinations'
    if [[ -e $resolved ]]; then
      [[ -d $resolved ]] || refuse "$resolved" 'expected a protected directory'
      ids=$(find "$resolved" -type d -printf '%D:%i\n') || refuse "$resolved" 'cannot inspect protected directories'
      while IFS= read -r id; do protected_ids[$id]=1; done <<< "$ids"
    fi
  done
  protection_loaded=true
}

check_destination() {
  local given=$1 path parent id protected
  [[ /$given/ != */../* ]] || refuse "$given" 'parent traversal in destination'
  IFS= read -r -d '' path < <(realpath -msz -- "$given") || refuse "$given" 'cannot resolve destination'
  if ! $protection_loaded; then load_protection; fi
  for protected in "${protected_dirs[@]}"; do
    [[ $path != "$protected" && $path != "$protected"/* ]] || refuse "$path" 'inside protected folder'
  done
  parent=$path
  while [[ -n $parent ]]; do
    [[ ! -L $parent ]] || refuse "$parent" 'symbolic link'
    if [[ -e $parent ]]; then
      id=$(stat -c %d:%i -- "$parent") || refuse "$parent" 'cannot identify destination'
      [[ ! ${protected_ids[$id]+found} ]] || refuse "$parent" 'aliases a protected directory'
      if [[ $parent != "$path" ]]; then
        [[ -d $parent && -x $parent ]] || refuse "$parent" 'inaccessible parent directory'
      fi
    fi
    parent=${parent%/*}
  done
  if [[ -f $path ]]; then
    [[ $(stat -c %h -- "$path") == 1 ]] || refuse "$path" 'multiple hard links'
  fi
}

check_launcher_config() {
  local cfg=$1
  if [[ ${2:-} == create && ! -e $cfg ]]; then return 0; fi
  [[ -f $cfg ]] && jq -es 'length == 1 and .[0].CachingDirectory == "./Resources"' "$cfg" >/dev/null ||
    refuse "$cfg" 'expected CachingDirectory ./Resources'
}

check_mounts() {
  local root=$1 reason=$2 mounts encoded target
  mounts=$(findmnt -rn -o TARGET) || refuse "$root" 'cannot inspect mount table'
  while IFS= read -r encoded; do
    printf -v target '%b' "$encoded"
    if [[ $target == "$root"/* || $target == "$root" && ${3:-} != descendants ]]; then
      refuse "$target" "$reason"
    fi
  done <<< "$mounts"
}

check_tree() {
  local root protected bad
  check_destination "$1"
  IFS= read -r -d '' root < <(realpath -msz -- "$1") || refuse "$1" 'cannot resolve client folder'
  for protected in "${protected_dirs[@]}"; do
    [[ $root != / && $protected != "$root"/* ]] || refuse "$root" 'contains a protected folder'
  done
  check_mounts "$root" 'mount in client folder'
  if [[ ! -e $root ]]; then
    [[ ${2:-} == create ]] || refuse "$root" 'missing client folder'
    return 0
  fi
  [[ -d $root ]] || refuse "$root" 'expected a client directory'
  local cef
  cef=$(printf '%s' "$root" | sed 's/[][*?\\]/\\&/g')/current/temp/html/cef_*
  bad=$(find "$root" \( \( -type l ! \( \( -path "$cef/SingletonLock" -o -path "$cef/SingletonSocket" -o -path "$cef/SingletonCookie" \) ! -path "$cef/*/*" \) \) -o \( -type f -links +1 \) \) -printf '%p.' -quit) || refuse "$root" 'cannot inspect client tree'
  [[ -z $bad ]] || refuse "${bad%.}" 'symbolic link or multiple hard links'
  check_launcher_config "$root/launcher/Launcher.cfg" "${2:-}"
  if [[ ${root##*/} == primary ]]; then check_launcher_config "$root/launcher/guest/Launcher.cfg" "${2:-}"; fi
}
