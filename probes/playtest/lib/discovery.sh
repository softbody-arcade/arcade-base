#!/usr/bin/env bash

discovery_steam_roots() {
  local -n roots_result=$1
  local home path resolved existing
  home=$(account_home) || return 1
  local -a locations=("$home/.local/share/Steam" "$home/.steam/steam" "$home/.steam/root"
    "$home/.steam/debian-installation" "$home/Steam")
  if [[ ${XDG_DATA_HOME-} == /* ]]; then locations+=("$XDG_DATA_HOME/Steam"); fi
  for path in "${locations[@]}"; do
    [[ -d $path ]] || continue
    IFS= read -r -d '' resolved < <(realpath -ez -- "$path") || return 1
    for existing in "${roots_result[@]}"; do
      [[ $resolved != "$existing" ]] || continue 2
    done
    roots_result+=("$resolved")
  done
}

discovery_vdf_values() {
  local file=$1
  local -n values_result=$2
  shift 2
  local -a query=("$@") prefix=(1)
  local quoted='^"(([^"\\]|\\.)*)"'
  local text line value key depth=0 pending=0 matches=0 root_seen=0
  [[ -f $file && -r $file ]] || return 1
  if IFS= read -r -d '' text < "$file"; then return 1; fi
  text=${text#$'\xef\xbb\xbf'}
  while IFS= read -r line; do
    while :; do
      line=${line#"${line%%[![:space:]]*}"}
      case $line in
        ''|'//'*)
          break ;;
        '{'*)
          (( pending )) || return 1
          if (( depth == 0 )); then
            (( matches && ! root_seen )) || return 1
            root_seen=1
          fi
          (( ! matches || depth + 1 < ${#query[@]} )) || return 1
          depth=$((depth + 1))
          prefix[depth]=$matches
          pending=0
          line=${line:1} ;;
        '}'*)
          (( depth > 0 && ! pending )) || return 1
          depth=$((depth - 1))
          line=${line:1} ;;
        '"'*)
          [[ $line =~ $quoted ]] || return 1
          value=${BASH_REMATCH[1]}
          line=${line:${#BASH_REMATCH[0]}}
          value=${value//\\\"/\"}
          value=${value//\\\\/\\}
          if (( pending )); then
            (( depth > 0 )) || return 1
            if (( matches )); then
              (( depth + 1 == ${#query[@]} )) || return 1
              values_result+=("$value")
            fi
            pending=0
          else
            key=${query[depth]-}
            matches=0
            if (( prefix[depth] )) &&
              [[ ${value,,} == "$key" || $key == '#' && $value =~ ^[0-9]+$ ]]; then
              matches=1
            fi
            pending=1
          fi ;;
        *)
          return 1 ;;
      esac
    done
  done <<< "$text"
  (( root_seen && depth == 0 && ! pending ))
}

discovery_executable() {
  local path=$1
  [[ -f $path && -x $path ]] || return 1
  if [[ $path != /* ]]; then path=$PWD/$path; fi
  printf '%s\n' "$path"
}

discover_game() {
  local native=BinLinux/BeamNG.drive.x64
  local root path catalog manifest candidate existing
  local -a roots=() libraries=() entries=() ids=() installs=() candidates=()
  if [[ ${BEAMNG_GAME_DIR+x} ]]; then
    if [[ -n $BEAMNG_GAME_DIR ]] && discovery_executable "$BEAMNG_GAME_DIR/$native"; then return 0; fi
    printf 'BEAMNG_GAME_DIR=%s: no executable %s\n' "$BEAMNG_GAME_DIR" "$native" >&2
    return 1
  fi

  discovery_steam_roots roots || return 1
  libraries=("${roots[@]}")
  for root in "${roots[@]}"; do
    catalog=$root/steamapps/libraryfolders.vdf
    [[ -e $catalog || -L $catalog ]] || continue
    entries=()
    if ! discovery_vdf_values "$catalog" entries libraryfolders '#' path; then
      printf '%s: cannot read Steam library paths\n' "$catalog" >&2
      return 1
    fi
    libraries+=("${entries[@]}")
  done

  for path in "${libraries[@]}"; do
    [[ $path == /* ]] || continue
    manifest=$path/steamapps/appmanifest_284160.acf
    ids=()
    installs=()
    discovery_vdf_values "$manifest" ids appstate appid &&
      discovery_vdf_values "$manifest" installs appstate installdir || continue
    [[ ${#ids[@]} == 1 && ${ids[0]} == 284160 && ${#installs[@]} == 1 ]] || continue
    [[ -n ${installs[0]} && ${installs[0]} != */* && ${installs[0]} != . && ${installs[0]} != .. ]] || continue
    path=$path/steamapps/common/${installs[0]}
    IFS= read -r -d '' candidate < <(realpath -ez -- "$path" 2>/dev/null) || continue
    [[ -f $candidate/$native && -x $candidate/$native ]] || continue
    for existing in "${candidates[@]}"; do [[ $candidate != "$existing" ]] || continue 2; done
    candidates+=("$candidate")
  done

  case ${#candidates[@]} in
    0)
      printf 'Native BeamNG.drive not found in Steam libraries (app 284160). Set BEAMNG_GAME_DIR to its installed directory.\n' >&2
      return 1 ;;
    1)
      printf '%s/%s\n' "${candidates[0]}" "$native" ;;
    *)
      printf 'Native BeamNG.drive installation is ambiguous. Set BEAMNG_GAME_DIR to one of these directories:\n' >&2
      printf '  %s\n' "${candidates[@]}" >&2
      return 1 ;;
  esac
}

discover_launcher() {
  local launcher home
  if launcher=$(
    hash -r 2>/dev/null || :
    type -P beammp-launcher
  ) && discovery_executable "$launcher"; then return 0; fi
  home=$(account_home) || return 1
  launcher=$home/.local/bin/beammp-launcher
  if discovery_executable "$launcher"; then return 0; fi
  printf 'BeamMP Launcher executable beammp-launcher not found on PATH or at %s\n' "$launcher" >&2
  return 1
}

discovery_steam_options_safe() (
  set +f
  unset GLOBIGNORE
  shopt -s nullglob
  shopt -u failglob
  local userdata=$1 account config
  local -a options=()
  [[ -e $userdata || -L $userdata ]] || return 0
  [[ -d $userdata && -r $userdata && -x $userdata ]] || return 1
  for account in "$userdata"/*; do
    [[ ${account##*/} =~ ^[0-9]+$ ]] || continue
    [[ -d $account && -x $account ]] || return 1
    config=$account/config
    [[ -e $config || -L $config ]] || continue
    [[ -d $config && -x $config ]] || return 1
    config=$config/localconfig.vdf
    [[ -e $config || -L $config ]] || continue
    options=()
    discovery_vdf_values "$config" options userlocalconfigstore software valve steam apps 284160 launchoptions || return 1
    [[ ${#options[@]} -le 1 && -z ${options[0]-} ]] || return 1
  done
)

steam_launch_route() {
  if [[ $# == 2 && $1 == confined && $2 == /* && -d $2 && -r $2 && -x $2 ]] &&
    discovery_steam_options_safe "$2/userdata"; then
    printf 'steam\n'
  else
    printf 'native\n'
  fi
}
