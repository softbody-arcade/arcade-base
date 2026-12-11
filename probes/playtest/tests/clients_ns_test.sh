#!/usr/bin/env bash
set -Eeuo pipefail
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp/environment-home ARCADE_TEST_MODE=1 ARCADE_PASSWD_HOME=$tmp/home
export ARCADE_CLIENTS_HOME="$tmp/arcade [clients]" ARCADE_OWN_USER=$tmp/other/current
production=$ARCADE_PASSWD_HOME/.local/share/BeamNG/BeamNG.drive
sentinel=$production/current/mods/multiplayer/sentinel.zip
mkdir -p "$production/current/settings" "${sentinel%/*}" "$ARCADE_OWN_USER" "$HOME" "$tmp/bin" "$tmp/game dir/BinLinux"
printf 'original contents\n' > "$tmp/expected"
cp "$tmp/expected" "$sentinel"
cp "$tmp/expected" "$production/current/settings/sentinel"
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
has() {
  if ! grep -Fq -- "$1" "$2"; then fail "expected '$1' in $2: $(cat -- "$2")"; fi
}
lacks_line() {
  if grep -Fxq -- "$1" "$2"; then fail "unexpected line '$1' in $2: $(cat -- "$2")"; fi
}
exit_is() {
  if [[ $1 != "$2" ]]; then fail "$3: exit $1, expected $2"; fi
}
never_ran() {
  if [[ -e $ran ]]; then fail "$1: the stub ran: $(cat -- "$ran")"; fi
}
clients=probes/playtest/clients
ns=probes/playtest/lib/clients-ns.sh
root=$ARCADE_CLIENTS_HOME/slot1
"$clients" create slot1 1 >/dev/null 2>&1
export BEAMNG_GAME_DIR="$tmp/game dir"
ran=$tmp/ran
cat > "$tmp/bin/unshare" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$UNSHARE_LOG"
while [[ $# -gt 0 && $1 != -- ]]; do shift; done
shift
exec "$@"
STUB
cat > "$tmp/bin/launcher" <<'STUB'
#!/usr/bin/env bash
[[ $PWD == "$BEAMMP_DIR" ]] || { echo 'launcher working directory is outside its data directory' >&2; exit 1; }
printf 'launcher %s dir=%s\n' "$*" "$BEAMMP_DIR" > "$RAN"
STUB
cat > "$tmp/bin/game" <<'STUB'
#!/usr/bin/env bash
printf 'game %s cwd=%s\n' "$*" "$PWD" > "$RAN"
STUB
cat > "$tmp/bin/mount-fails" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOUNT_LOG"
exit 1
STUB
cat > "$tmp/bin/mount-noop" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOUNT_LOG"
STUB
cat > "$tmp/bin/mount-copies" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOUNT_LOG"
cp -- "$2/.arcade-client" "$3/.arcade-client"
STUB
chmod +x "$tmp/bin/"*
export ARCADE_UNSHARE=$tmp/bin/unshare ARCADE_LAUNCHER=$tmp/bin/launcher ARCADE_GAME=$tmp/bin/game
export RAN=$ran UNSHARE_LOG=$tmp/unshare.log MOUNT_LOG=$tmp/mount.log
reset() { rm -f -- "$ran" "$UNSHARE_LOG" "$MOUNT_LOG" "$production/current/.arcade-client"; }
failed() {
  local text=$1 mount=$2 status=0
  shift 2
  reset
  ARCADE_MOUNT=$tmp/bin/$mount "$ns" "$@" >"$tmp/output" 2>"$tmp/error" || status=$?
  if [[ $status != 1 ]] || ! grep -Fq -- "$text" "$tmp/error" || [[ -e $ran ]]; then
    printf 'expected exit 1 with %s from %s (exit %s, ran=%s): ' "$text" "$*" "$status" "$([[ -e $ran ]] && echo yes || echo no)" >&2
    cat "$tmp/error" >&2
    exit 1
  fi
  cmp "$tmp/expected" "$sentinel"
}

failed mount mount-fails launcher "$root" 4446
grep -Fxq -- "--bind $root/current $production/current" "$MOUNT_LOG"
failed .arcade-client mount-noop launcher "$root" 4446
failed 'cannot mount the private BeamNG data folder' mount-noop game "$root" 29400 L1
grep -Fxq -- "-t tmpfs -o mode=0755 tmpfs ${production%/*}" "$MOUNT_LOG"
reset
printf 'slot2\n' > "$production/current/.arcade-client"
status=0
ARCADE_MOUNT=$tmp/bin/mount-noop "$ns" launcher "$root" 4446 >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'marker naming another client'
never_ran 'marker naming another client'
has .arcade-client "$tmp/error"
failed mode mount-copies walk "$root" 4446
failed slot mount-copies launcher "$ARCADE_CLIENTS_HOME/other" 4446
failed port mount-copies launcher "$root" 99999
failed launch mount-copies game "$root" 29400
failed launch mount-copies game "$root" 29400 '../x'
failed usage mount-copies launcher "$root"
failed 'inside protected folder' mount-copies launcher "$production/current/slot1" 4446
ln -s nowhere "$root/current/dangling"
failed dangling mount-copies launcher "$root" 4446
rm "$root/current/dangling"
mv "$production/current" "$tmp/production-current"
reset
status=0
ARCADE_MOUNT=$tmp/bin/mount-fails "$ns" launcher "$root" 4446 >"$tmp/output" 2>"$tmp/error" || status=$?
mv "$tmp/production-current" "$production/current"
exit_is "$status" 1 'unsupported private mount'
never_ran 'unsupported private mount'
has 'cannot create private workspace' "$tmp/error"

failed 'not bound to the managed client' mount-copies launcher "$root" 4446
grep -Fxq -- "--bind $root/current $production/current" "$MOUNT_LOG"
[[ $(sed -n 1p "$UNSHARE_LOG") == '--user --map-root-user --mount --propagation private --'* ]]
[[ $(sed -n 2p "$UNSHARE_LOG") == "--user --map-user=$(id -u) --map-group=$(id -g) --"* ]]
cmp "$tmp/expected" "$sentinel"

primary=$ARCADE_CLIENTS_HOME/primary
"$clients" primary-prepare --port 4450
printf 'account cache\n' > "$primary/launcher/key"
reset
printf 'primary\n' > "$production/current/.arcade-client"
status=0
ARCADE_MOUNT=$tmp/bin/mount-noop "$ns" launcher "$primary" 4450 guest >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 1 'matching marker outside a mount'
never_ran 'matching marker outside a mount'
has 'not bound to the managed client' "$tmp/error"
failed 'expected guest or account' mount-copies launcher "$primary" 4450 anonymous
failed 'expected guest or account' mount-copies launcher "$primary" 4450
[[ ! -e $MOUNT_LOG ]]
ln -s "$production/current/settings" "$primary/current/alias"
failed "$primary/current/alias" mount-copies launcher "$primary" 4450 guest
[[ ! -e $MOUNT_LOG ]]
rm "$primary/current/alias"
ln "$sentinel" "$primary/current/linked"
failed "$primary/current/linked" mount-copies launcher "$primary" 4450 guest
[[ ! -e $MOUNT_LOG ]]
rm "$primary/current/linked"
mkdir "$tmp/check-bin"
cat > "$tmp/check-bin/findmnt" <<'STUB'
#!/usr/bin/env bash
[[ $* == '-rn -o TARGET' ]]
printf '%s\n' "$MOUNT_TARGET"
STUB
cat > "$tmp/check-bin/stat" <<'STUB'
#!/usr/bin/env bash
if [[ ${!#} == "$ALIASED_ROOT" && $2 == %d:%i ]]; then
  exec "$REAL_STAT" -c %d:%i -- "$NORMAL_SETTINGS"
fi
exec "$REAL_STAT" "$@"
STUB
chmod +x "$tmp/check-bin/"*
REAL_STAT=$(command -v stat) ALIASED_ROOT= \
  MOUNT_TARGET=${primary// /\\x20}/launcher PATH="$tmp/check-bin:$PATH" \
  failed 'mount in client folder' mount-copies launcher "$primary" 4450 guest
[[ ! -e $MOUNT_LOG ]]
REAL_STAT=$(command -v stat) ALIASED_ROOT= \
  MOUNT_TARGET=$production.ini PATH="$tmp/check-bin:$PATH" \
  failed 'mount in the ordinary BeamNG data folder' mount-copies game "$primary" 29440 L1
[[ ! -e $MOUNT_LOG ]]
REAL_STAT=$(command -v stat) ALIASED_ROOT=$primary NORMAL_SETTINGS=$production/current/settings \
  MOUNT_TARGET=/ PATH="$tmp/check-bin:$PATH" failed 'aliases a protected directory' mount-copies launcher "$primary" 4450 guest
[[ ! -e $MOUNT_LOG ]]
printf 'stale account cache\n' > "$primary/launcher/guest/key"
failed 'saved account login' mount-copies launcher "$primary" 4450 guest
[[ ! -e $MOUNT_LOG ]]
rm "$primary/launcher/guest/key"
[[ $(cat "$primary/launcher/key") == 'account cache' ]]

reset
mkdir -p "$tmp/path-bin"
cat > "$tmp/path-bin/unshare" <<'STUB'
#!/usr/bin/env bash
echo path-unshare > "$RAN"
STUB
cat > "$tmp/path-bin/getent" <<'STUB'
#!/usr/bin/env bash
printf 'user:x:1:1::%s:/bin/bash\n' "$FIXTURE_HOME"
STUB
cp "$tmp/bin/launcher" "$tmp/path-bin/beammp-launcher"
chmod +x "$tmp/path-bin/unshare" "$tmp/path-bin/getent"
status=0
FIXTURE_HOME=$ARCADE_PASSWD_HOME ARCADE_TEST_MODE=0 PATH="$tmp/path-bin:$PATH" "$ns" launcher "$root" 4446 >"$tmp/output" 2>"$tmp/error" || status=$?
exit_is "$status" 0 'unshare found through PATH without test mode'
[[ $(cat "$ran") == path-unshare ]]
if [[ -e $UNSHARE_LOG ]]; then fail 'the unshare override was used without test mode'; fi

reset
probe=$tmp/probe
mkdir -p "$probe/from" "$probe/to"
if (unset ARCADE_UNSHARE ARCADE_MOUNT; unshare --user --map-root-user --mount --propagation private -- mount --bind "$probe/from" "$probe/to") >/dev/null 2>&1; then
  cat > "$tmp/bin/real-launcher" <<'STUB'
#!/usr/bin/env bash
{ ls -A "$ARCADE_PASSWD_HOME/.local/share/BeamNG/BeamNG.drive/current"; echo "uid=$(id -u)"; } > "$RAN"
STUB
  chmod +x "$tmp/bin/real-launcher"
  (unset ARCADE_UNSHARE ARCADE_MOUNT; ARCADE_LAUNCHER=$tmp/bin/real-launcher "$ns" launcher "$root" 4446)
  grep -Fxq .arcade-client "$ran"
  grep -Fxq "uid=$(id -u)" "$ran"
  lacks_line mods "$ran"
  lacks_line sentinel.zip "$ran"
  cmp "$tmp/expected" "$sentinel"
  [[ ! -e $production/current/.arcade-client ]]
  (unset ARCADE_UNSHARE ARCADE_MOUNT; "$ns" launcher "$primary" 4450 account)
  [[ $(cat "$ran") == "launcher --port 4450 --no-launch --no-update dir=$primary/launcher" ]]
  cmp "$tmp/expected" "$sentinel"
  cmp "$tmp/expected" "$production/current/settings/sentinel"

  # In the first user namespace getent sees uid 0. The ordinary bind path
  # must come from the caller's passwd entry, even without the test override.
  mkdir -p "$tmp/passwd-bin" "$tmp/mapped root"
  cat > "$tmp/passwd-bin/getent" <<'STUB'
#!/usr/bin/env bash
[[ $1 == passwd ]] || exit 1
entry=$FIXTURE_HOME
if [[ $2 != "$FIXTURE_UID" ]]; then entry=$FIXTURE_MAPPED_HOME; fi
printf 'fixture:x:%s:%s::%s:/bin/bash\n' "$2" "$2" "$entry"
STUB
  chmod +x "$tmp/passwd-bin/getent"
  (unset ARCADE_UNSHARE ARCADE_MOUNT ARCADE_PASSWD_HOME
   FIXTURE_HOME="${production%/.local/share/BeamNG/BeamNG.drive}" FIXTURE_UID=$(id -u) \
     FIXTURE_MAPPED_HOME="$tmp/mapped root" PATH="$tmp/passwd-bin:$PATH" "$ns" launcher "$root" 4446)
  [[ $(cat "$ran") == "launcher --port 4446 --no-launch --no-update dir=$root/launcher" ]]
  [[ ! -e "$tmp/mapped root/.local" ]]

  ini=$production.ini
  export XDG_DATA_HOME="$tmp/ordinary XDG data"
  mkdir -p "$XDG_DATA_HOME/BeamNG"
  xdg_ini=$XDG_DATA_HOME/BeamNG/BeamNG.drive.ini
  cp "$tmp/expected" "$xdg_ini"
  cp "$tmp/expected" "$ARCADE_OWN_USER/sentinel"
  cat > "$BEAMNG_GAME_DIR/BinLinux/BeamNG.drive.x64" <<'STUB'
#!/usr/bin/env bash
set -eu
production=$ARCADE_PASSWD_HOME/.local/share/BeamNG/BeamNG.drive
printf 'built-in version write\n' > "$production.ini"
mkdir -p "$XDG_DATA_HOME/BeamNG"
printf 'XDG version write\n' > "$XDG_DATA_HOME/BeamNG/BeamNG.drive.ini"
test "$DBUS_SESSION_BUS_ADDRESS" = unix:path=/dev/null
test "${@: -2:1}" = -userpath
profile=${@: -1}/current
test "$profile" -ef "$production/current"
printf '%s\n' "$@" > "$RAN"
printf 'managed game log\n' > "$profile/beamng.log"
STUB
  chmod +x "$BEAMNG_GAME_DIR/BinLinux/BeamNG.drive.x64"
  for version_file in regular symlink hardlink absent; do
    rm -f -- "$ini"
    case $version_file in
      regular) cp "$tmp/expected" "$ini" ;;
      symlink) ln -s "$ARCADE_OWN_USER/sentinel" "$ini" ;;
      hardlink) ln "$ARCADE_OWN_USER/sentinel" "$ini" ;;
    esac
    client=$primary port=29440
    if [[ $version_file == hardlink || $version_file == absent ]]; then client=$root port=29400; fi
    reset
    status=0
    (unset ARCADE_UNSHARE ARCADE_MOUNT ARCADE_GAME; "$ns" game "$client" "$port" L2) || status=$?
    cmp "$tmp/expected" "$xdg_ini" || fail 'ordinary XDG version file changed'
    case $version_file in
      regular) cmp "$tmp/expected" "$ini" || fail 'ordinary version file changed' ;;
      symlink) [[ -L $ini ]] || fail 'ordinary version symlink replaced' ;;
      hardlink) [[ $ini -ef $ARCADE_OWN_USER/sentinel ]] || fail 'ordinary version hard link replaced' ;;
      absent) [[ ! -e $ini ]] || fail 'ordinary version file created' ;;
    esac
    cmp "$tmp/expected" "$ARCADE_OWN_USER/sentinel"
    exit_is "$status" 0 'game version writes in the private namespace'
    [[ $(cat "$ran") == $'-nosteam\n-mcpport\n'"$port"$'\n-arcadeLaunch\nL2\n-userpath\n'"$client" ]]
    grep -Fxq 'managed game log' "$client/current/beamng.log"
  done
  cmp "$tmp/expected" "$sentinel"
  mkdir -p "$probe/lower" "$probe/upper" "$probe/work" "$probe/overlay"
  if unshare --user --map-root-user --mount --propagation private -- mount -t overlay overlay \
    -o "userxattr,lowerdir=$probe/lower,upperdir=$probe/upper,workdir=$probe/work" "$probe/overlay" >/dev/null 2>&1; then
    colocated_game="${production%/*}/library with spaces/BinLinux/BeamNG.drive.x64"
    mkdir -p "${colocated_game%/*}"
    cp "$BEAMNG_GAME_DIR/BinLinux/BeamNG.drive.x64" "$colocated_game"
    ln -s "$ARCADE_OWN_USER/sentinel" "$ini"
    (unset ARCADE_UNSHARE ARCADE_MOUNT ARCADE_GAME; "$ns" game "$primary" 29440 L3 "$colocated_game")
    [[ -L $ini ]] || fail 'ordinary version symlink replaced under the overlay'
    cmp "$tmp/expected" "$ARCADE_OWN_USER/sentinel"

    fresh="$tmp/fresh account"
    fresh_share=$fresh/.local/share
    fresh_clients="$fresh_share/arcade [clients]"
    fresh_game="$fresh_share/Steam/steamapps/common/game dir/BinLinux"
    mkdir -p "$fresh_game" "$fresh/.local/bin"
    cat > "$fresh/.local/bin/launcher" <<'STUB'
#!/usr/bin/env bash
set -eu
normal="$ARCADE_PASSWD_HOME/.local/share/BeamNG/BeamNG.drive/current"
[[ $(cat "$normal/.arcade-client") == primary && ! -e $normal/mods ]]
[[ $BEAMMP_DIR == "$ARCADE_CLIENTS_HOME/primary/launcher/guest" && $PWD == "$BEAMMP_DIR" && ! -e $BEAMMP_DIR/key ]]
[[ -f $FRESH_GAME/asset ]]
printf 'persistent game write\n' > "$normal/isolated"
printf 'persistent launcher write\n' > "$BEAMMP_DIR/isolated"
printf 'isolated launcher ran\n' > "$RAN"
STUB
    chmod +x "$fresh/.local/bin/launcher"
    touch "$fresh_game/asset"
    ARCADE_PASSWD_HOME=$fresh ARCADE_CLIENTS_HOME="$fresh_clients" "$clients" primary-prepare --port 4450
    (unset ARCADE_UNSHARE ARCADE_MOUNT; export FRESH_GAME="$fresh_game"; \
      ARCADE_PASSWD_HOME=$fresh ARCADE_CLIENTS_HOME="$fresh_clients" ARCADE_LAUNCHER="$fresh/.local/bin/launcher" \
      "$ns" launcher "$fresh_clients/primary" 4450 guest)
    [[ $(cat "$ran") == 'isolated launcher ran' ]]
    [[ $(cat "$fresh_clients/primary/current/isolated") == 'persistent game write' ]]
    [[ $(cat "$fresh_clients/primary/launcher/guest/isolated") == 'persistent launcher write' ]]
    [[ ! -e $fresh_share/BeamNG ]]
    cat > "$fresh_game/BeamNG.drive.x64" <<'STUB'
#!/usr/bin/env bash
set -eu
test -f asset
normal="$ARCADE_PASSWD_HOME/.local/share/BeamNG/BeamNG.drive"
printf 'fresh version write\n' > "$normal.ini"
test "$DBUS_SESSION_BUS_ADDRESS" = unix:path=/dev/null
printf '%s\n' "$@" > "$RAN"
profile=${@: -1}/current
mkdir -p "$profile"
printf 'managed game log\n' > "$profile/beamng.log"
STUB
    chmod +x "$fresh_game/BeamNG.drive.x64"
    (unset ARCADE_UNSHARE ARCADE_MOUNT ARCADE_GAME; ARCADE_PASSWD_HOME=$fresh BEAMNG_GAME_DIR="${fresh_game%/*}" \
      "$ns" game "$fresh_clients/primary" 29292 L1)
    [[ $(cat "$ran") == $'-nosteam\n-mcpport\n29292\n-arcadeLaunch\nL1\n-userpath\n'"$fresh_clients/primary" ]]
    grep -Fxq 'managed game log' "$fresh_clients/primary/current/beamng.log"
    ARCADE_PASSWD_HOME=$fresh ARCADE_CLIENTS_HOME="$fresh_clients" "$clients" create slot1 1 >/dev/null 2>&1
    (unset ARCADE_UNSHARE ARCADE_MOUNT; ARCADE_PASSWD_HOME=$fresh \
      "$ns" launcher "$fresh_clients/slot1" 4446)
    [[ $(cat "$ran") == "launcher --port 4446 --no-launch --no-update dir=$fresh_clients/slot1/launcher" ]]
    [[ ! -e $fresh_share/BeamNG ]]
    echo 'real namespace case passed'
  else
    echo 'SKIP fresh namespace overlayfs'
  fi
else
  echo 'SKIP real namespace'
fi
echo 'client namespace tests passed'
