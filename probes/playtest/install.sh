#!/usr/bin/env bash
set -Eeuo pipefail
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
remove=false suites=
while (($#)); do
  case $1 in
    --remove) remove=true; shift ;;
    --suites) (($# >= 2)) && [[ $2 != --* ]] || { echo "missing --suites directory" >&2; exit 1; }; suites=$2; shift 2 ;;
    --*) echo "unknown flag: $1" >&2; exit 1 ;;
    *) break ;;
  esac
done
(($# == 1)) || { echo 'usage: install.sh [--suites DIR | --remove] <user folder>' >&2; exit 1; }
given=$1
[[ -n $given && $given != - ]] || { echo 'not a plausible user folder' >&2; exit 1; }
while [[ $given == ?*/ || $given == ?*/. ]]; do given=${given%/}; given=${given%/.}; done
[[ ! -L $given ]] || { echo 'refusing a symlinked user folder' >&2; exit 1; }
root=$(cd -P -- "$1" 2>/dev/null && pwd -P && printf x) || { echo 'not a plausible user folder' >&2; exit 1; }
root=${root%$'\n'x}
[[ -d $root/settings && ! -L $root/settings ]] || { echo 'not a plausible user folder' >&2; exit 1; }
record=$root/arcade-playtest-installed
[[ ! -L $record ]] || { echo "bad install record: symlink" >&2; exit 1; }
old=()
declare -A seen=()
paths=(
  lua/ge/extensions/arcadePlaytest.lua
  lua/ge/extensions/arcadePlaytestKit.lua
  lua/ge/extensions/arcadePlaytestPump.lua
  lua/ge/extensions/arcadePlaytest/{runner,joinkit,mailbox,multi}.lua
  scripts/arcadePlaytest/modScript.lua
  ui/modules/apps/ArcadePlaytest/{app.json,app.vue}
)
valid() {
  local path
  for path in "${paths[@]}"; do [[ $1 != "$path" ]] || return 0; done
  case $1 in
    lua/ge/extensions/arcadePlaytest/suites/*.lua) local n=${1#lua/ge/extensions/arcadePlaytest/suites/}; [[ $n =~ ^[a-zA-Z0-9_]+\.lua$ ]] ;;
    *) return 1 ;;
  esac
}
checkpath() {
  local p=$1 part cur=$root
  IFS=/ read -ra parts <<< "$p"
  for part in "${parts[@]}"; do cur=$cur/$part; [[ ! -L $cur ]] || { echo "symlink: $p" >&2; return 1; }; done
}
if [[ -e $record ]]; then
  [[ -f $record ]] || { echo "bad install record: not a file" >&2; exit 1; }
  [[ $(stat -c %h -- "$record") == 1 ]] || { echo "bad install record: multiple hard links" >&2; exit 1; }
  mapfile -t old < "$record"
  for p in "${old[@]}"; do valid "$p" && [[ -z ${seen[$p]:-} ]] && checkpath "$p" || { echo "bad install record: $p" >&2; exit 1; }; seen[$p]=1; done
fi
if $remove; then
  [[ -z $suites ]] || { echo "--remove cannot be combined with --suites" >&2; exit 1; }
  [[ -f $record ]] || { echo "no install record" >&2; exit 1; }
  for p in "${old[@]}"; do rm -f -- "$root/$p"; done
  rm -f -- "$record"
  rmdir -- "$root/scripts/arcadePlaytest" "$root/ui/modules/apps/ArcadePlaytest" "$root/lua/ge/extensions/arcadePlaytest/suites" "$root/lua/ge/extensions/arcadePlaytest" 2>/dev/null || true
  exit 0
fi
sources=(); for p in "${paths[@]}"; do sources+=("$here/client/$p"); done
if [[ -n $suites ]]; then
  [[ -d $suites ]] || { echo "suite directory does not exist: $suites" >&2; exit 1; }
  shopt -s nullglob
  for f in "$suites"/*.lua; do p=lua/ge/extensions/arcadePlaytest/suites/${f##*/}; valid "$p" || { echo "invalid suite name: ${f##*/}; use letters, digits and underscores followed by .lua" >&2; exit 1; }; paths+=("$p"); sources+=("$f"); done
fi
for p in "${paths[@]}"; do
  checkpath "$p" || exit 1
  [[ ! -d $root/$p ]] || { echo "target is a directory: $p" >&2; exit 1; }
  if [[ -e $root/$p && -z ${seen[$p]:-} ]]; then echo "foreign file: $p" >&2; exit 1; fi
done
backup=$(mktemp -d "$root/.arcade-playtest.XXXXXX")
mutating=false
rollback() {
  if $mutating; then
  for p in "${paths[@]}"; do rm -f -- "$root/$p"; done
  for p in "${old[@]}"; do if [[ -f $backup/$p ]]; then mkdir -p "$root/$(dirname "$p")"; mv -- "$backup/$p" "$root/$p"; fi; done
  if [[ -f $backup/record ]]; then mv -- "$backup/record" "$record"; else rm -f -- "$record"; fi
  fi
  rm -rf -- "$backup"
}
trap 'rollback; exit 1' ERR
trap 'rollback; exit 130' INT TERM
for p in "${old[@]}"; do if [[ -f $root/$p ]]; then mkdir -p "$backup/$(dirname "$p")"; cp -p -- "$root/$p" "$backup/$p"; fi; done
if [[ -f $record ]]; then cp -p -- "$record" "$backup/record"; fi
mutating=true
for p in "${old[@]}"; do rm -f -- "$root/$p"; done
for i in "${!paths[@]}"; do p=${paths[$i]}; mkdir -p "$root/$(dirname "$p")"; cp -- "${sources[$i]}" "$root/$p"; done
printf '%s\n' "${paths[@]}" > "$backup/new-record"
mv -T -- "$backup/new-record" "$record"
trap - ERR INT TERM
rm -rf -- "$backup"
