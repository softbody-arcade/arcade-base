#!/usr/bin/env bash
set -eu
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/user/settings" "$root/suites"
printf 'return {}\n' > "$root/suites/demo.lua"
installer=probes/playtest/install.sh
bash "$installer" --suites "$root/suites" "$root/user"
test -f "$root/user/lua/ge/extensions/arcadePlaytest/suites/demo.lua"
bash "$installer" --suites "$root/suites" "$root/user"
files=(lua/ge/extensions/arcadePlaytestKit.lua lua/ge/extensions/arcadePlaytestPump.lua lua/ge/extensions/arcadePlaytest/{joinkit,mailbox,multi}.lua scripts/arcadePlaytest/modScript.lua)
record=$root/user/arcade-playtest-installed
for p in "${files[@]}"; do
  test -f "$root/user/$p"
  grep -Fxq "$p" "$record"
done
(cd "$root/user" && luajit -e "package.path='lua/ge/extensions/?.lua'; assert(require('arcadePlaytest/runner').new)")
inode=$(stat -c %i "$record")
bash "$installer" --suites "$root/suites" "$root/user"
test "$(stat -c %i "$record")" != "$inode"
cp "$record" "$root/record-before"
ln "$record" "$root/linked-record"
for args in '--remove' ''; do
  if bash "$installer" $args "$root/user" 2>"$root/error"; then exit 1; fi
  grep -Fq 'bad install record' "$root/error"
  cmp "$root/record-before" "$root/linked-record"
done
rm "$root/linked-record"
mkdir -p "$root/outside"
printf victim > "$root/outside/victim.lua"
printf '%s\n' 'lua/ge/extensions/arcadePlaytest/suites/../../../../../../outside/victim.lua' > "$root/user/arcade-playtest-installed"
for args in '--remove' ''; do
 if bash "$installer" $args "$root/user" 2>"$root/error"; then exit 1; fi
 test -s "$root/error"; test "$(cat "$root/outside/victim.lua")" = victim
done
rm "$root/user/arcade-playtest-installed"
rm -rf "$root/user/lua" "$root/user/ui" "$root/user/scripts"
printf 'return {}\n' > "$root/suites/zzz.lua"
bash "$installer" --suites "$root/suites" "$root/user"
cp -a "$root/user" "$root/before"
mkdir -p "$root/bin"
real_cp=$(command -v cp)
export real_cp
printf "return { changed = true }\n" > "$root/suites/demo.lua"
cat > "$root/bin/cp" <<'SCRIPT'
#!/bin/bash
case "${*: -1}" in */user/lua/ge/extensions/arcadePlaytest/suites/zzz.lua) exit 1;; esac
exec "$real_cp" "$@"
SCRIPT
chmod +x "$root/bin/cp"
if PATH="$root/bin:$PATH" bash "$installer" --suites "$root/suites" "$root/user" 2>"$root/error"; then exit 1; fi
diff -r "$root/before" "$root/user"
test -z "$(find "$root/user" -maxdepth 1 -name '.arcade-playtest.*' -print)"
cat > "$root/bin/cp" <<'SCRIPT'
#!/bin/bash
if [[ ${1:-} == -p ]]; then exit 1; fi
exec "$real_cp" "$@"
SCRIPT
chmod +x "$root/bin/cp"
if PATH="$root/bin:$PATH" bash "$installer" --suites "$root/suites" "$root/user" 2>"$root/error"; then exit 1; fi
diff -r "$root/before" "$root/user"
test -z "$(find "$root/user" -maxdepth 1 -name '.arcade-playtest.*' -print)"
bash "$installer" --remove "$root/user"
test ! -e "$root/user/lua/ge/extensions/arcadePlaytest"
test ! -e "$root/user/ui/modules/apps/ArcadePlaytest"
for p in "${files[@]}"; do test ! -e "$root/user/$p"; done
test ! -e "$root/user/scripts/arcadePlaytest"
mkdir -p "$root/user/scripts/arcadePlaytest"
printf foreign > "$root/user/scripts/arcadePlaytest/modScript.lua"
if bash "$installer" "$root/user" 2>"$root/error"; then exit 1; fi
grep -Fq 'foreign file' "$root/error"
test "$(cat "$root/user/scripts/arcadePlaytest/modScript.lua")" = foreign
rm "$root/user/scripts/arcadePlaytest/modScript.lua"
mkdir -p "$root/user/lua/ge/extensions"
printf foreign > "$root/user/lua/ge/extensions/arcadePlaytest.lua"
if bash "$installer" "$root/user" 2>"$root/error"; then exit 1; fi
test -s "$root/error"
test "$(cat "$root/user/lua/ge/extensions/arcadePlaytest.lua")" = foreign
for args in '--bad' '--suites' '--remove' '--suites /nonexistent'; do
 if bash "$installer" $args "$root/user" 2>"$root/error"; then exit 1; fi
 test -s "$root/error"
done
mkdir -p "$root/bad-suites"
printf x > "$root/bad-suites/bad-name.lua"
if bash "$installer" --suites "$root/bad-suites" "$root/user" 2>"$root/error"; then exit 1; fi
test -s "$root/error"
if bash "$installer" --remove --suites "$root/suites" "$root/user" 2>"$root/error"; then exit 1; fi
test -s "$root/error"
mkdir -p "$root/clean/settings"
ln -s "$root/clean" "$root/link"
for path in "$root/link" "$root/link/" "$root/link//" "$root/link/."; do
 if bash "$installer" "$path" 2>"$root/error"; then exit 1; fi
 test -s "$root/error"
done
mkdir -p "$root/real/current/settings"
ln -s "$root/real" "$root/parent-link"
bash "$installer" "$root/parent-link/current"
test -f "$root/real/current/lua/ge/extensions/arcadePlaytest.lua"
bash "$installer" --remove "$root/parent-link/current"
test ! -e "$root/real/current/arcade-playtest-installed"
if bash "$installer" --suites 2>"$root/error"; then exit 1; fi
grep -Fq 'missing --suites directory' "$root/error"
ln -s target "$root/clean/arcade-playtest-installed"
if bash "$installer" "$root/clean" 2>"$root/error"; then exit 1; fi
grep -Fq 'bad install record: symlink' "$root/error"
rm "$root/clean/arcade-playtest-installed"
mkdir -p "$root/clean/lua/ge/extensions/arcadePlaytest.lua"
if bash "$installer" "$root/clean" 2>"$root/error"; then exit 1; fi
grep -Fq 'target is a directory' "$root/error"
installer_abs=$(pwd -P)/$installer
mkdir -p "$root/real" "$root/other/deep" "$root/real/current/settings" "$root/other/current/settings"
ln -s "$root/real" "$root/lib"
ln -s "$root/other/deep" "$root/real/slot"
bash "$installer" "$root/lib/slot/../current"
test -f "$root/other/current/lua/ge/extensions/arcadePlaytest.lua"
test ! -e "$root/real/current/arcade-playtest-installed"
bash "$installer" --remove "$root/lib/slot/../current"
test ! -e "$root/other/current/arcade-playtest-installed"
mkdir -p "$root/nltarget/settings"
ln -s "$root/nltarget" "$root/nl"$'\n'
if bash "$installer" "$root/nl"$'\n/' 2>"$root/error"; then exit 1; fi
test ! -e "$root/nltarget/arcade-playtest-installed"
mkdir -p "$root/work/current/settings" "$root/cdp/current/settings"
(cd "$root/work" && CDPATH="$root/cdp" bash "$installer_abs" current >/dev/null)
test -f "$root/work/current/arcade-playtest-installed"
test ! -e "$root/cdp/current/arcade-playtest-installed"
mkdir -p "$root/dash/-current/settings"
(cd "$root/dash" && bash "$installer_abs" -current)
test -f "$root/dash/-current/arcade-playtest-installed"
echo 'installer tests passed'
