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
mkdir -p "$root/outside"
printf victim > "$root/outside/victim.lua"
printf '%s\n' 'lua/ge/extensions/arcadePlaytest/suites/../../../../../../outside/victim.lua' > "$root/user/arcade-playtest-installed"
for args in '--remove' ''; do
 if bash "$installer" $args "$root/user" 2>"$root/error"; then exit 1; fi
 test -s "$root/error"; test "$(cat "$root/outside/victim.lua")" = victim
done
rm "$root/user/arcade-playtest-installed"
rm -rf "$root/user/lua" "$root/user/ui"
bash "$installer" --suites "$root/suites" "$root/user"
cp -a "$root/user" "$root/before"
mkdir -p "$root/bin"
cat > "$root/bin/cp" <<'SCRIPT'
#!/bin/bash
case "${*: -1}" in */user/ui/modules/apps/ArcadePlaytest/app.json) exit 1;; esac
exec /usr/bin/cp "$@"
SCRIPT
chmod +x "$root/bin/cp"
if PATH="$root/bin:$PATH" bash "$installer" --suites "$root/suites" "$root/user" 2>"$root/error"; then exit 1; fi
diff -r "$root/before" "$root/user"
test -z "$(find "$root/user" -maxdepth 1 -name '.arcade-playtest.*' -print)"
bash "$installer" --remove "$root/user"
test ! -e "$root/user/lua/ge/extensions/arcadePlaytest"
test ! -e "$root/user/ui/modules/apps/ArcadePlaytest"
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
ln -s "$root/user" "$root/link"
if bash "$installer" "$root/link/" 2>"$root/error"; then exit 1; fi
test -s "$root/error"
echo 'installer tests passed'
