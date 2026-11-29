#!/usr/bin/env bash
set -Eeuo pipefail
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp/environment-home ARCADE_TEST_MODE=1 ARCADE_PASSWD_HOME=$tmp/home
export ARCADE_CLIENTS_HOME="$tmp/arcade [clients]" ARCADE_OWN_USER=$tmp/other/current
production=$ARCADE_PASSWD_HOME/.local/share/BeamNG/BeamNG.drive
sentinel=$production/current/mods/multiplayer/sentinel.zip
mkdir -p "${sentinel%/*}" "$ARCADE_OWN_USER" "$HOME" "$tmp/bin" "$tmp/game dir/BinLinux"
printf 'original contents\n' > "$tmp/expected"
cp "$tmp/expected" "$sentinel"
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
failed .arcade-client mount-noop game "$root" 29400 L1
grep -Fq -- "$production/current" "$MOUNT_LOG"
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
ARCADE_MOUNT=$tmp/bin/mount-copies "$ns" launcher "$root" 4446 >"$tmp/output" 2>"$tmp/error" || status=$?
mv "$tmp/production-current" "$production/current"
exit_is "$status" 1 'missing production folder'
never_ran 'missing production folder'
has "$production/current" "$tmp/error"
[[ ! -e $MOUNT_LOG ]]

reset
ARCADE_MOUNT=$tmp/bin/mount-copies "$ns" launcher "$root" 4446
[[ $(cat "$ran") == "launcher --port 4446 --no-launch --no-update dir=$root/launcher" ]]
grep -Fxq -- "--bind $root/current $production/current" "$MOUNT_LOG"
[[ $(sed -n 1p "$UNSHARE_LOG") == '--user --map-root-user --mount --propagation private --'* ]]
[[ $(sed -n 2p "$UNSHARE_LOG") == "--user --map-user=$(id -u) --map-group=$(id -g) --"* ]]
reset
ARCADE_MOUNT=$tmp/bin/mount-copies "$ns" game "$root" 29400 L1
[[ $(cat "$ran") == "game -nosteam -mcpport 29400 -arcadeLaunch L1 cwd=$tmp/game dir/BinLinux" ]]
cmp "$tmp/expected" "$sentinel"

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
  echo 'real namespace case passed'
else
  echo 'SKIP real namespace'
fi
echo 'client namespace tests passed'
