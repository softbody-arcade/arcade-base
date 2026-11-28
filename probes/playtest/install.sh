#!/usr/bin/env bash
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
remove=false suites=
while (($#)); do
  case $1 in
    --remove) remove=true; shift ;;
    --suites) (($# >= 2)) || exit 1; suites=$2; shift 2 ;;
    --*) exit 1 ;;
    *) break ;;
  esac
done
(($# == 1)) || { echo 'usage: install.sh [--suites DIR | --remove] <user folder>' >&2; exit 1; }
root=$1
[[ -d $root/settings && ! -L $root && ! -L $root/settings ]] || { echo 'not a plausible user folder' >&2; exit 1; }
root=$(cd "$root" && pwd -P)
record=$root/arcade-playtest-installed
[[ ! -L $record ]] || exit 1
old=()
declare -A seen=()
valid() {
  case $1 in
    lua/ge/extensions/arcadePlaytest.lua|lua/ge/extensions/arcadePlaytest/runner.lua|ui/modules/apps/ArcadePlaytest/app.json|ui/modules/apps/ArcadePlaytest/app.vue) return 0 ;;
    lua/ge/extensions/arcadePlaytest/suites/*.lua) local n=${1##*/}; [[ $n =~ ^[a-zA-Z0-9_]+\.lua$ ]] ;;
    *) return 1 ;;
  esac
}
checkpath() {
  local p=$1 part cur=$root
  IFS=/ read -ra parts <<< "$p"
  for part in "${parts[@]}"; do cur=$cur/$part; [[ ! -L $cur ]] || { echo "symlink: $p" >&2; return 1; }; done
}
if [[ -e $record ]]; then
  [[ -f $record ]] || exit 1
  mapfile -t old < "$record"
  for p in "${old[@]}"; do valid "$p" && [[ -z ${seen[$p]:-} ]] && checkpath "$p" || exit 1; seen[$p]=1; done
fi
if $remove; then
  [[ -f $record && -z $suites ]] || exit 1
  for p in "${old[@]}"; do rm -f -- "$root/$p"; done
  rm -f -- "$record"
  exit 0
fi
paths=(lua/ge/extensions/arcadePlaytest.lua lua/ge/extensions/arcadePlaytest/runner.lua ui/modules/apps/ArcadePlaytest/app.json ui/modules/apps/ArcadePlaytest/app.vue)
sources=(); for p in "${paths[@]}"; do sources+=("$here/client/$p"); done
if [[ -n $suites ]]; then
  [[ -d $suites ]] || exit 1
  shopt -s nullglob
  for f in "$suites"/*.lua; do p=lua/ge/extensions/arcadePlaytest/suites/${f##*/}; valid "$p" || exit 1; paths+=("$p"); sources+=("$f"); done
fi
for p in "${paths[@]}"; do
  checkpath "$p" || exit 1
  if [[ -e $root/$p && -z ${seen[$p]:-} ]]; then echo "foreign file: $p" >&2; exit 1; fi
  [[ ! -d $root/$p ]] || exit 1
done
backup=$(mktemp -d "$root/.arcade-playtest.XXXXXX")
rollback() {
  for p in "${paths[@]}"; do rm -f -- "$root/$p"; done
  for p in "${old[@]}"; do if [[ -f $backup/$p ]]; then mkdir -p "$root/$(dirname "$p")"; mv -- "$backup/$p" "$root/$p"; fi; done
  if [[ -f $backup/record ]]; then mv -- "$backup/record" "$record"; else rm -f -- "$record"; fi
  rm -rf -- "$backup"
}
for p in "${old[@]}"; do if [[ -f $root/$p ]]; then mkdir -p "$backup/$(dirname "$p")"; cp -p -- "$root/$p" "$backup/$p"; fi; done
if [[ -f $record ]]; then cp -p -- "$record" "$backup/record"; fi
trap 'rollback; exit 1' ERR
trap 'rollback; exit 130' INT TERM
for p in "${old[@]}"; do rm -f -- "$root/$p"; done
for i in "${!paths[@]}"; do p=${paths[$i]}; mkdir -p "$root/$(dirname "$p")"; cp -- "${sources[$i]}" "$root/$p"; done
printf '%s\n' "${paths[@]}" > "$record"
trap - ERR INT TERM
rm -rf -- "$backup"
