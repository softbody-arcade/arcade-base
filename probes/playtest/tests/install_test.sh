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
bash "$installer" --remove "$root/user"
test ! -e "$root/user/lua/ge/extensions/arcadePlaytest.lua"
printf foreign > "$root/user/lua/ge/extensions/arcadePlaytest.lua"
if bash "$installer" "$root/user"; then exit 1; fi
test "$(cat "$root/user/lua/ge/extensions/arcadePlaytest.lua")" = foreign
rm "$root/user/lua/ge/extensions/arcadePlaytest.lua"
mkdir -p "$root/bin"
printf '#!/bin/sh\nexit 1\n' > "$root/bin/cp"
chmod +x "$root/bin/cp"
if PATH="$root/bin:$PATH" bash "$installer" "$root/user"; then exit 1; fi
test ! -e "$root/user/arcade-playtest-installed"
test ! -e "$root/user/lua/ge/extensions/arcadePlaytest.lua"
echo 'installer tests passed'
