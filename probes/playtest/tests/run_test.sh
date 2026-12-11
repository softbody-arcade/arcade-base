#!/usr/bin/env bash
set -Eeuo pipefail
unset CDPATH
repo=$(pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
fail() { echo "run_test: $*" >&2; exit 1; }

luajit=$(realpath -e -- "$(command -v luajit)")
base=$tmp/base
mkdir -p "$base/probes/playtest/lib" "$base/probes/playtest/conductor" "$tmp/bin" "$tmp/sysbin" "$tmp/other"
cp probes/playtest/run "$base/probes/playtest/run"
cp probes/playtest/lib/service-run "$base/probes/playtest/lib/service-run"
cp probes/playtest/conductor/sys.lua "$base/probes/playtest/conductor/sys.lua"
fake=$repo/probes/playtest/tests/fake-service-run
sha=0123456789abcdef0123456789abcdef01234567

cat > "$base/probes/playtest/clients" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == own-stop ]]; then
  printf '%s\n' "$*" >> "$CLIENTS_LOG"
else
  exec "$REPO_ROOT/probes/playtest/clients" "$@"
fi
STUB
chmod +x "$base/probes/playtest/clients"

cat > "$base/probes/playtest/conductor/main.lua" <<'STUB'
local mode = os.getenv('STUB_MODE')
local repo = os.getenv('REPO_ROOT')
if arg[1] == '--recover' and not repo then os.exit(0) end
if arg[1] == '--recover' or mode == 'hold' then
  package.path = repo .. '/probes/playtest/conductor/?.lua;' .. repo .. '/probes/playtest/client/lua/ge/extensions/?.lua;' .. package.path
  local real = require('main')
  if arg[1] == '--recover' then
    local list = {}
    for i = 1, #arg do list[i] = arg[i] end
    os.exit(real.run(list))
  end
  local state, sys, files, ffi = require('state'), require('sys'), require('files'), require('ffi')
  local stateRoot = os.getenv('ARCADE_PLAYTEST_STATE')
  local run
  for i = 1, #arg do if arg[i] == '--run' then run = arg[i + 1] end end
  assert(sys.run({'mkdir', '-p', stateRoot}))
  local handle = assert(real.lock(stateRoot .. '/lock'), 'the stub conductor takes the lock')
  local journal = state.new(stateRoot .. '/runs', run)
  local root, report = os.getenv('STUB_ROOT'), os.getenv('STUB_REPORT')
  local protocol = root .. '/settings/arcade-playtest'
  assert(sys.run({'mkdir', '-p', protocol, root .. '/launch'}))
  journal:record('run', {mode = 'suite', suite = 'demo', report = report, commit = 'abc'})
  local launch = run .. '-driver-1'
  local prefix = 'arcade-playtest-' .. launch .. '-primary-'
  local owner = '0123456789abcdef01234567'
  for _, part in ipairs({'launcher','game'}) do
    journal:record('unit', {type = 'primary', name = prefix .. part .. '.service', launch = launch, owner = owner, part = part})
  end
  for serial, part in ipairs({'launcher','game'}) do
    local collision = run .. '-driver-' .. (serial + 1)
    journal:record('unit', {type = 'primary', name = 'arcade-playtest-' .. collision .. '-primary-' .. part .. '.service',
      launch = collision, owner = owner, part = part})
  end
  for _, part in ipairs({'launcher','game'}) do
    journal:record('unit', 'arcade-playtest-' .. run .. '-driver-4-primary-' .. part .. '.service')
  end
  journal:record('unit', 'arcade-playtest-' .. run .. '-slot1-game.service')
  local launcherLog = root .. '/Launcher.log'
  journal:record('client', {role = 'driver', name = 'own', launch = launch, dir = root .. '/launch', root = root,
    launcherLog = launcherLog, launcherLogOffset = 4, gamePid = 6000, gameStart = 1000, launcherPid = 5000, launcherStart = 2000})
  files.writeAtomic(launcherLog, 'old\nmanaged launcher during run\n')
  files.writeAtomic(root .. '/beamng.log', 'launch ' .. launch .. '\nmanaged game during run\n')
  for _, name in ipairs({'join.json', 'mailbox.json'}) do
    local current = require('json').encode({run = run, launch = launch})
    if name == 'mailbox.json' then current = require('json').encode({run = 'later', launch = 'later-driver-1'}) end
    files.writeAtomic(protocol .. '/' .. name, current)
    journal:record('file', protocol .. '/' .. name)
    journal:record('created', protocol .. '/' .. name)
  end
  local line = require('json').encode({run = run, launch = launch, invocation = run, at = 1800000000,
    kind = 'pass', name = 'before the kill'})
  files.writeAtomic(protocol .. '/demo.lines.jsonl', line .. '\n')
  files.writeAtomic(os.getenv('STUB_DIR') .. '/run.id', run)
  files.writeAtomic(os.getenv('STUB_DIR') .. '/stub.pid', tostring(ffi.C.getpid()))
  files.writeAtomic(os.getenv('STUB_DIR') .. '/ready', 'ready')
  for _ = 1, 600 do sys.sleep(0.1) end
  os.exit(3)
end
local out = assert(io.open('argv.out', 'wb'))
for i = 1, #arg do out:write(arg[i], '\0') end
out:write('ARCADE_BASE=', os.getenv('ARCADE_BASE') or 'unset', '\0')
out:write('PLAYTEST=', os.getenv('PLAYTEST') or 'unset', '\0')
out:write('SHA=', os.getenv('SHA') or 'unset', '\0')
out:write('CWD=', io.popen('pwd -P'):read('*l'), '\0')
assert(out:close())
STUB

cat > "$tmp/record-adapter" <<'STUB'
#!/usr/bin/env bash
: > "$ADAPTER_LOG"
printf 'called\n' >> "$ADAPTER_LOG"
printf 'test-mode=%s\n' "${ARCADE_TEST_MODE-unset}" >> "$ADAPTER_LOG"
printf 'passwd-home=%s\n' "${ARCADE_PASSWD_HOME-unset}" >> "$ADAPTER_LOG"
printf 'sha=%s\n' "${SHA-unset}" >> "$ADAPTER_LOG"
printf 'base=%s\n' "${ARCADE_BASE-unset}" >> "$ADAPTER_LOG"
printf 'arg=%s\n' "$@" >> "$ADAPTER_LOG"
exit "${ADAPTER_EXIT:-0}"
STUB
chmod +x "$tmp/record-adapter"
export ADAPTER_LOG=$tmp/adapter.log CLIENTS_LOG=$tmp/clients.log

cat > "$tmp/sysbin/systemd-run" <<'STUB'
#!/usr/bin/env bash
printf '%s\0' "$@" > "$SYSTEMD_RUN_ARGS"
exit "${STUB_EXIT:-0}"
STUB
cat > "$tmp/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
if [[ $2 == show ]]; then
  unit=${@: -1}
  run=$(<"$STUB_DIR/run.id")
  printf 'LoadState=loaded\nTransient=yes\n'
  printf 'BindsTo=arcade-playtest-%s.service\n' "$run"
  if [[ $unit == "arcade-playtest-$run-driver-1-primary-"* ]]; then
    printf 'Description=Arcade playtest primary 0123456789abcdef01234567\n'
  else
    printf 'Description=Unrelated systemd service\n'
  fi
elif [[ $2 == stop ]]; then
  printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
else
  exit 1
fi
STUB
chmod +x "$tmp/sysbin/systemd-run" "$tmp/bin/systemctl"
export SYSTEMD_RUN_ARGS=$tmp/systemd-run.args SYSTEMCTL_LOG=$tmp/systemctl.log

co="$tmp/check out \$HOME"
mkdir -p "$co/scripts" "$co/.playtest"
valid=(suite --suite demo --checkout "$co" --keep "$co/.playtest/keep" --report "$co/.playtest/rep"
  --server-port 30814 --server-unit test-server --server-log "$co/.playtest/server.log"
  --stage "$co/scripts/server" --stage-arg 'start test' --stage-arg 'a $HOME' --sha "$sha")

invoke() {
  (cd "$tmp/other" && ARCADE_BASE=$base ARCADE_SERVICE_RUN=$tmp/record-adapter bash "$base/probes/playtest/run" "$@")
}

expect_refusal() {
  rm -f "$ADAPTER_LOG"
  if invoke "$@" 2> "$tmp/err"; then fail "accepted: $*"; fi
  if [[ -e $ADAPTER_LOG ]]; then fail "the adapter ran for: $*"; fi
  if [[ ! -s $tmp/err ]]; then fail "no message for: $*"; fi
}

with() {
  local name=$1 value=$2 i
  local copy=("${valid[@]}")
  for ((i = 0; i < ${#copy[@]} - 1; i++)); do
    if [[ ${copy[i]} == "$name" ]]; then copy[i + 1]=$value; printf '%s\0' "${copy[@]}"; return; fi
  done
  copy+=("$name" "$value")
  printf '%s\0' "${copy[@]}"
}

refuse_with() {
  local -a args
  mapfile -d '' -t args < <(with "$1" "$2")
  expect_refusal "${args[@]}"
}

invoke "${valid[@]}" || fail 'the valid call was refused'
[[ -e $ADAPTER_LOG ]] || fail 'the valid call did not reach the adapter'

managed=(suite --managed-server --suite demo --checkout "$co" --keep "$co/.playtest/keep" --report "$co/.playtest/rep"
  --server-port 30814 --server-log "$co/.playtest/server.log" --stage "$co/scripts/server")
invoke "${managed[@]}" || fail 'managed suite was refused'
managed_run=$(sed -n 's/^arg=\(demo-[0-9]\{8\}-[0-9]\{6\}-[0-9a-f]\{6\}\)$/\1/p' "$ADAPTER_LOG" | sort -u)
[[ -n $managed_run ]] || fail 'managed suite did not generate a run ID'
grep -Fxq 'arg=--managed-server' "$ADAPTER_LOG" || fail 'the managed flag did not reach the conductor'
grep -Fxq "arg=arcade-$managed_run-server.service" "$ADAPTER_LOG" || fail 'the managed unit did not derive from the run ID'
expect_refusal "${managed[@]}" --server-unit test-server
expect_refusal "${managed[@]}" --managed-server
expect_refusal sign-in --checkout "$co" --managed-server
expect_refusal game --checkout "$co" --managed-server --server-port 30814 --server-log "$co/.playtest/server.log"

for bad in 'a b' 'a-b' '' 'a/b'; do refuse_with --suite "$bad"; done
for bad in abc "${sha:0:39}" "${sha^^}" 'v' 'x1.0' "${sha}0"; do refuse_with --sha "$bad"; done
for bad in 0 65536 abc '' 1e3 '-1'; do refuse_with --server-port "$bad"; done
for bad in 'a b' 'a;b' ''; do refuse_with --server-unit "$bad"; done
refuse_with --stage-arg 'x$(id)'
refuse_with --keep /tmp/elsewhere
refuse_with --keep "$co"
refuse_with --report /tmp/elsewhere
refuse_with --stage /bin/true
refuse_with --server-log "$tmp/outside.log"
refuse_with --keep "$co/../outside"
refuse_with --checkout "$tmp/missing"
refuse_with --checkout ''
expect_refusal "${valid[@]}" --suite other
expect_refusal "${valid[@]}" --unknown x
expect_refusal "${valid[@]}" --server-port
expect_refusal bogus
expect_refusal suite
expect_refusal game --checkout "$co" --server-port 30814 --server-unit test-server --server-log "$co/.playtest/server.log" --suite demo
expect_refusal game --checkout "$co" --server-port 30814 --server-unit test-server
expect_refusal stop extra

for wrong in "$tmp/other" 'probes' ''; do
  rm -f "$ADAPTER_LOG"
  if (cd "$tmp/other" && ARCADE_BASE=$wrong ARCADE_SERVICE_RUN=$tmp/record-adapter bash "$base/probes/playtest/run" "${valid[@]}") 2> "$tmp/err"; then
    fail "accepted ARCADE_BASE=$wrong"
  fi
  if [[ -e $ADAPTER_LOG ]]; then fail "the adapter ran for ARCADE_BASE=$wrong"; fi
done
rm -f "$ADAPTER_LOG"
if (cd "$tmp/other" && env -u ARCADE_BASE ARCADE_SERVICE_RUN=$tmp/record-adapter bash "$base/probes/playtest/run" "${valid[@]}") 2> "$tmp/err"; then
  fail 'accepted a missing ARCADE_BASE'
fi
if [[ -e $ADAPTER_LOG ]]; then fail 'the adapter ran without ARCADE_BASE'; fi
mkdir -p "$tmp/elsewhere/probes/playtest"
cp probes/playtest/run "$tmp/elsewhere/probes/playtest/run"
if (cd "$tmp/other" && ARCADE_BASE=$base ARCADE_SERVICE_RUN=$tmp/record-adapter bash "$tmp/elsewhere/probes/playtest/run" "${valid[@]}") 2> "$tmp/err"; then
  fail 'accepted a copy of the script that ARCADE_BASE does not name'
fi
if [[ -e $ADAPTER_LOG ]]; then fail 'the adapter ran for a foreign copy of the script'; fi

rm -f "$ADAPTER_LOG"
(cd "$tmp/other" && ARCADE_TEST_MODE=1 ARCADE_PASSWD_HOME=/nowhere SHA=stale ARCADE_BASE=$base ARCADE_SERVICE_RUN=$tmp/record-adapter \
  bash "$base/probes/playtest/run" "${valid[@]}")
grep -Fxq 'test-mode=unset' "$ADAPTER_LOG" || fail 'ARCADE_TEST_MODE reached the adapter'
grep -Fxq 'passwd-home=unset' "$ADAPTER_LOG" || fail 'ARCADE_PASSWD_HOME reached the adapter'
grep -Fxq "sha=$sha" "$ADAPTER_LOG" || fail 'SHA did not reach the adapter'
grep -Fxq "base=$base" "$ADAPTER_LOG" || fail 'ARCADE_BASE did not reach the adapter'
grep -Fxq 'arg=--' "$ADAPTER_LOG" || fail 'the adapter call lacks the separator'
without_sha=("${valid[@]:0:${#valid[@]}-2}")
(cd "$tmp/other" && SHA=stale ARCADE_BASE=$base ARCADE_SERVICE_RUN=$tmp/record-adapter bash "$base/probes/playtest/run" "${without_sha[@]}")
grep -Fxq 'sha=unset' "$ADAPTER_LOG" || fail 'a stale SHA leaked into a run without --sha'

(cd "$tmp/other" && ADAPTER_EXIT=9 ARCADE_BASE=$base ARCADE_SERVICE_RUN=$tmp/record-adapter bash "$base/probes/playtest/run" "${valid[@]}") && status=0 || status=$?
[[ $status == 9 ]] || fail "the adapter's exit status was not returned: $status"

rm -f "$CLIENTS_LOG"
(cd "$tmp/other" && ARCADE_BASE=$base bash "$base/probes/playtest/run" stop)
[[ $(<"$CLIENTS_LOG") == own-stop ]] || fail 'run stop must call own-stop only'

mkdir -p "$co/scripts"
for case_name in absolute relative; do
  rm -f "$co/argv.out"
  if [[ $case_name == absolute ]]; then
    (cd "$tmp/other" && FAKE_SERVICE_ENV='STUB_MODE=argv' ARCADE_BASE=$base ARCADE_SERVICE_RUN=$fake bash "$base/probes/playtest/run" "${valid[@]}")
  else
    (cd "$co" && FAKE_SERVICE_ENV='STUB_MODE=argv' ARCADE_BASE=$base ARCADE_SERVICE_RUN=$fake bash "$base/probes/playtest/run" \
      suite --suite demo --checkout . --keep .playtest/keep --report .playtest/rep --server-port 30814 --server-unit test-server \
      --server-log .playtest/server.log --stage scripts/server --stage-arg 'start test' --stage-arg 'a $HOME' --sha "$sha")
  fi
  mapfile -d '' -t got < "$co/argv.out"
  expected=(suite --run RUN --checkout "$co" --server-port 30814 --server-unit test-server --server-log "$co/.playtest/server.log"
    --suite demo --keep "$co/.playtest/keep" --report "$co/.playtest/rep" --stage "$co/scripts/server"
    --stage-arg 'start test' --stage-arg 'a $HOME' --sha "$sha"
    "ARCADE_BASE=$base" PLAYTEST=1 "SHA=$sha" "CWD=$(realpath -e -- "$co")")
  ((${#got[@]} == ${#expected[@]})) || fail "$case_name: expected ${#expected[@]} words, got ${#got[@]}"
  for i in "${!expected[@]}"; do
    if [[ ${expected[i]} == RUN ]]; then
      [[ ${got[i]} =~ ^demo-[0-9]{8}-[0-9]{6}-[0-9a-f]{6}$ ]] || fail "$case_name: unexpected run id ${got[i]}"
    elif [[ ${got[i]} != "${expected[i]}" ]]; then
      fail "$case_name: word $i: expected '${expected[i]}', got '${got[i]}'"
    fi
  done
done
rm -f "$co/argv.out"
(cd "$tmp/other" && FAKE_SERVICE_ENV='STUB_MODE=argv' ARCADE_BASE=$base ARCADE_SERVICE_RUN=$fake bash "$base/probes/playtest/run" \
  game --checkout "$co" --server-port 30814 --server-unit test-server --server-log "$co/.playtest/server.log")
mapfile -d '' -t got < "$co/argv.out"
[[ ${got[0]} == game && ${got[1]} == --run && ${got[2]} =~ ^game-[0-9]{8}-[0-9]{6}-[0-9a-f]{6}$ ]] || fail 'game arguments'
[[ ${got[${#got[@]} - 4]} == "ARCADE_BASE=$base" && ${got[${#got[@]} - 2]} == SHA=unset ]] || fail 'game environment'

rm -f "$co/argv.out"
(cd "$tmp/other" && FAKE_SERVICE_ENV='STUB_MODE=argv' ARCADE_BASE=$base ARCADE_SERVICE_RUN=$fake bash "$base/probes/playtest/run"   sign-in --checkout "$co") || fail 'sign-in with only a checkout was refused'
mapfile -d '' -t got < "$co/argv.out"
[[ ${#got[@]} == 9 && ${got[0]} == sign-in && ${got[1]} == --run && ${got[2]} =~ ^sign-in-[0-9]{8}-[0-9]{6}-[0-9a-f]{6}$   && ${got[3]} == --checkout && ${got[4]} == "$co" ]] || fail 'sign-in received arguments beyond its run ID and checkout'
expect_refusal sign-in --checkout "$co" --server-port 30814
expect_refusal sign-in --checkout "$co" --stage "$co/scripts/server"

production_luajit=$luajit
special=/abs/ma\$in%x.lua
(unset DISPLAY WAYLAND_DISPLAY XDG_SESSION_TYPE XDG_DATA_HOME
 BEAMNG_GAME_DIR="$tmp/installed game" ARCADE_CLIENTS_HOME="$tmp/managed data" ARCADE_OWN_USER="$tmp/ordinary game" \
 ARCADE_BASE=$base SHA=$sha PATH=$tmp/sysbin:$PATH STUB_EXIT=7 bash "$base/probes/playtest/lib/service-run" run-1 "$co" -- \
  "$production_luajit" "$special" 'a$b' 'x y' '%h' '"q"' 'back\slash' '$HOME') && status=0 || status=$?
[[ $status == 7 ]] || fail "the production adapter must return the service status: $status"
mapfile -d '' -t got < "$SYSTEMD_RUN_ARGS"
expected=(--user --collect --pty --wait --unit=arcade-playtest-run-1 "--working-directory=$co"
  --setenv=ARCADE_TEST_MODE= --setenv=ARCADE_PASSWD_HOME= "--setenv=ARCADE_BASE=$base" --setenv=PLAYTEST=1 "--setenv=SHA=$sha"
  "--setenv=PATH=$tmp/sysbin:$PATH" "--setenv=BEAMNG_GAME_DIR=$tmp/installed game" "--setenv=ARCADE_CLIENTS_HOME=$tmp/managed data" "--setenv=ARCADE_OWN_USER=$tmp/ordinary game"
  -p "ExecStopPost=\"$production_luajit\" \"/abs/ma\$\$in%x.lua\" \"--recover\" \"run-1\"" --
  "$production_luajit" '/abs/ma$$in%x.lua' 'a$$b' 'x y' '%h' '"q"' 'back\slash' '$$HOME')
((${#got[@]} == ${#expected[@]})) || fail "systemd-run: expected ${#expected[@]} words, got ${#got[@]}"
for i in "${!expected[@]}"; do
  [[ ${got[i]} == "${expected[i]}" ]] || fail "systemd-run word $i: expected '${expected[i]}', got '${got[i]}'"
done
(ARCADE_BASE=$base PATH=$tmp/sysbin:$PATH bash "$base/probes/playtest/lib/service-run" run-2 "$co" -- "$production_luajit" /abs/main.lua x)
mapfile -d '' -t got < "$SYSTEMD_RUN_ARGS"
for word in "${got[@]}"; do
  if [[ $word == --setenv=SHA=* ]]; then fail 'SHA was set without a --sha'; fi
done
for bad_run in 'bad run' 'bad/run' '' 'a;b'; do
  rm -f "$SYSTEMD_RUN_ARGS"
  if (ARCADE_BASE=$base PATH=$tmp/sysbin:$PATH bash "$base/probes/playtest/lib/service-run" "$bad_run" "$co" -- "$production_luajit" /abs/main.lua) 2> /dev/null; then
    fail "the adapter accepted the run name '$bad_run'"
  fi
  if [[ -e $SYSTEMD_RUN_ARGS ]]; then fail "systemd-run was reached for the run name '$bad_run'"; fi
done

state=$tmp/state
home=$tmp/home
root=$tmp/stub-root
stubdir=$tmp/stub
report=$tmp/interrupted-report
mkdir -p "$stubdir" "$home" "$root"
(cd "$tmp/other" && PATH=$tmp/bin:$PATH ARCADE_BASE=$base ARCADE_SERVICE_RUN=$fake \
  FAKE_SERVICE_ENV="STUB_MODE=hold REPO_ROOT=$repo ARCADE_TEST_MODE=1 ARCADE_PASSWD_HOME=$home ARCADE_PLAYTEST_STATE=$state STUB_ROOT=$root STUB_DIR=$stubdir STUB_REPORT=$report SYSTEMCTL_LOG=$SYSTEMCTL_LOG" \
  bash "$base/probes/playtest/run" "${valid[@]}") 2> "$tmp/hold.err" &
runner=$!
for _ in $(seq 1 100); do
  [[ -e $stubdir/ready ]] && break
  sleep 0.1
done
[[ -e $stubdir/ready ]] || { cat "$tmp/hold.err" >&2; fail 'the stub conductor never became ready'; }
stub_pid=$(<"$stubdir/stub.pid")
run_id=$(<"$stubdir/run.id")
[[ -e $root/settings/arcade-playtest/join.json && -e $root/settings/arcade-playtest/mailbox.json ]] || fail 'the stub wrote no requests'
kill -KILL "$stub_pid"
wait "$runner" && status=0 || status=$?
[[ $status == 137 ]] || fail "the adapter must return the killed conductor's status: $status"
[[ ! -e $root/settings/arcade-playtest/join.json ]] || fail 'recovery left the managed join request'
[[ $(<"$root/settings/arcade-playtest/mailbox.json") == *'later-driver-1'* ]] || fail 'recovery removed a later run’s mailbox'
for service in game launcher; do
  grep -Fxq -- "--user stop arcade-playtest-$run_id-driver-1-primary-$service.service" "$SYSTEMCTL_LOG" || fail "recovery did not stop the recorded $service unit"
done
if grep -Fq -- "arcade-playtest-$run_id-driver-4-primary-" "$SYSTEMCTL_LOG"; then
  fail 'recovery stopped an unclaimed primary unit from an old journal'
fi
grep -Fxq -- "--user stop -- arcade-playtest-$run_id-slot1-game.service" "$SYSTEMCTL_LOG" || fail 'recovery skipped a legacy extra-client unit'
[[ $(wc -l < "$SYSTEMCTL_LOG") == 3 ]] || fail 'recovery stopped an unrecorded unit'
recovered_logs=$report/logs/driver-$run_id-driver-1
[[ $(<"$recovered_logs/Launcher.log") == 'managed launcher during run' ]] || fail 'recovery lost the launcher log or its offset'
grep -Fxq 'managed game during run' "$recovered_logs/beamng.log" || fail 'recovery lost the managed game log'
[[ -s $report/report.txt ]] || fail 'the recovery action wrote no report'
grep -Fq 'interrupted' "$report/report.txt" || fail 'the report does not say interrupted'
grep -Fq "[driver/$run_id-driver-1]" "$report/report.txt" || fail 'the report lacks the saved launch'
grep -Fq 'before the kill' "$report/report.txt" || fail 'the report lacks the saved line'
grep -Fq '"finished":true' "$state/runs/$run_id.state" || fail 'the recovery action did not finish the state'
[[ -e $state/lock ]] || fail 'the lock file is missing'

echo 'run entry checks passed'
