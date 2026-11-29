# Multi-client Playtests Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One command stages the local test server, starts the maintainer's game and up to two extra guest clients, runs each client's part of a suite inside that client, carries out the suite's requests and signals between clients, and reports one merged result; another command just starts and joins the maintainer's game (cops-and-robbers#137).

**Architecture:** Game side: today's runner gains outcomes, timestamps, roles and multi-client helpers; a client kit (startup script and extension) validates the join request, joins only on the conductor's go, runs the client's part through the real `arcadePlaytest` extension, and talks to the conductor through small JSON files. PC side: a bash client manager creates, isolates, starts and stops clients; a LuaJIT conductor runs as a transient user service with a recovery action, takes the lock, stages, starts clients without blocking its heartbeat loop, checks launcher and server ownership, issues gos, answers requests, relays signals and the store, and merges results; a bash `run` entry script validates inputs and starts the service.

**Tech Stack:** LuaJIT (game and PC, with `ffi` for process control and file creation on the PC), bash 4.4+, jq, util-linux (`unshare`, `flock`, `findmnt`), iproute2 `ss`, coreutils, systemd user services, BeamMP client mod `MPCoreNetwork`, BeamNG GE Lua.

**Spec:** [docs/superpowers/specs/2026-11-29-multi-client-playtests-design.md](../specs/2026-11-29-multi-client-playtests-design.md) (approved at 8692de6). Tickets: arcade-base#43, cops-and-robbers#137.

**Repos and branches:** Tasks 1 to 13 are in arcade-base on `feature/multi-client-playtests` (PR #59). Task 14 is in cops-and-robbers on a branch from `gh issue develop 137 --name feature/multi-client-playtests --base develop`, PR into `develop` with `Fixes #137`. Task 15 starts on its own branch (`gh issue develop 83 --name feature/latejoin-suite --base develop`) after Task 14's PR is merged, because its watched check runs `make playtest` from the maintainer's `develop` checkout. #110's gap suite moves onto this tooling in #110's own work.

## Global Constraints

- Follow each repo's `AGENTS.md`. No source comments unless the maintainer asks.
- Game-side Lua passes `luajit -bl <file> >/dev/null`. Every new arcade-base test is added to `make playtest-check` (Makefile lines 31 to 37). Finish every task with that repo's `make test` and `make privacy`.
- The only server address is exactly `127.0.0.1`.
- Ports: own client launcher `4444`, second port `4445`, MCP `29292`. Extra client `k` (1 or 2): launcher `4444 + 2k`, second port `4445 + 2k`, MCP `29400 + 20(k − 1)`. At most two extra clients (`ARCADE_PLAYTEST_MAX_EXTRA=2`), named `slot1`, `slot2`.
- Folders: extra clients in `${ARCADE_CLIENTS_HOME:-~/.local/share/BeamNG-arcade}/<name>/{current,launcher}`. The maintainer's `BeamNG.drive` folder is always protected at its **production path**, `<home from getent passwd $(id -u)>/.local/share/BeamNG/BeamNG.drive`; tests replace the home lookup with `ARCADE_PASSWD_HOME`, which is honoured only when `ARCADE_TEST_MODE=1`; `probes/playtest/run` unsets both before doing anything, so a real run always protects the production path. `ARCADE_OWN_USER` (default the production `current`) only selects the own client's folder, and when it differs from the production path both are protected.
- Time: every timestamp exchanged in files (`heartbeat`, `expires`, `go.until`, `at`) is Unix epoch seconds, fractional where needed; durations on the PC use a monotonic clock (`sys.mono()`).
- Timeouts: conducted step default 120 s, ask 300 s, request 240 s; go valid 15 s; heartbeat every 1 s, lease 10 s; launcher retry 180 s; account login wait 30 s; second-port connection after join 120 s; own request expiry 300 s; startup deadline 900 s until every part has published its metadata, then the sum of published step timeouts + 600 s.
- Log tags: `arcade-kit`, `arcade-pump`, `arcade-playtest` (as today).
- PC-side commands run as argument vectors: in bash `"$@"`, in Lua only through `sys.spawn`/`sys.run` (Task 10). Values passed to `systemd-run` have every `$` doubled (systemd expands `$` in command lines).
- Write for a public repo: no home paths other than `~`, no IP other than `127.0.0.1` (test fixtures may use the documentation ranges the privacy check allows).

### Shared file protocol (`settings/arcade-playtest/` in each client's user folder)

The conductor creates every file below fresh and empty before each launch of a client (own and extra), and writes `join.json` and `mailbox.json` atomically (exclusive temporary file, then rename; Task 10). The kit and runner only write into files the conductor created. Every record carries `run`, `launch` and, where a part runs, `invocation`; readers ignore records that don't match the current run and launch. JSONL readers keep a line cursor per file and leave a last line without a newline for the next read.

- `join.json` (conductor → kit): `{run, role, kind ("own"|"extra"), launch, launcherPort, serverPort, serverName (display name for BeamMP), suite (string|null), invocation (string|null), late (bool), start ("synced"|<extension name>), resumeAt (string|null), expires (unix seconds; 0 = valid while the mailbox's lease holds), once (bool)}`.
- `mailbox.json` (conductor → kit): `{run, launch, heartbeat (unix seconds), go ({attempt, until}|null), joinNow (bool), startNow (bool), leaveNow (bool), over (bool), signals ({<role>: {<name>: true}}), store (object), requests ({<id>: {state: "done"|"failed", error}})}`. `startNow`, `joinNow` and `leaveNow` are per client.
- `status.json` (kit → conductor): `{run, launch, attempt, phase, player (BeamMP nickname seen this launch), session (bool), server ("127.0.0.1:<port>"|null), part ("none"|"waiting"|"running"|"done"), ready (bool), fps (number|null), at}`. Phases: `idle`, `refused`, `waitLauncher`, `login`, `waitGo`, `joining`, `joined`, `left`, `failed`, `lost`.
- `meta.json` (kit → conductor), written when the part's suite has loaded: `{run, launch, invocation, required ({<role>: [names]}), timeoutSum (seconds)}`.
- `requests.jsonl` (kit → conductor): `{run, launch, id, kind, at, …}`; `kind` `leave`/`join`/`rejoin` (+ `role`, `opts`), `signal` (+ `name`), `store` (+ `key`, `value`). `id` is `<launch>-<counter>`.
- `outcome.json` (kit → conductor): `{run, launch, invocation, outcome: "completed"|"stopped", reason}`.
- `<suite>.lines.jsonl` (runner → conductor): `{run, launch, invocation, at (unix seconds, milliseconds), kind ("pass"|"fail"|"skip"|"note"|"look"|"summary"), name, detail, shot}`.
- Screenshots: `screenshots/arcade-playtest/<run>/<launch>-<n>.png`, with `<n>` a counter; the human-readable check name stays in the `look` record. The `<run>` folder is created once per client and run (on its first launch) and re-validated, not recreated, on later launches.

### Client manager CLI (`probes/playtest/clients`)

`ports <k>`, `create <name> <k>`, `check <name>`, `prepare <name> <run> [<suite>]` (fresh protocol files, Task 7), `start <name> --slot <k> --launch <id> --unit-prefix <p> [--bind-to <unit>]`, `stop <name> --unit-prefix <p>`, `stop-all`, `own-check`, `own-start --launch <id>`, `own-stop`. Every subcommand that writes into an extra client's folder runs `check_tree` first. Exit 1 with a message on stderr on any refusal; machine-readable results go to stdout as `key=value` lines.

## Review Focus

1. **Steam doesn't start the game within 60 s**: `own-start` exits 1 naming what it waited for. Test in Task 9.
2. **A stale launcher or game holds an extra client's ports**: `start` refuses and names the port and its process. Test in Task 8.
3. **A half-made extra client folder**: `create` repairs it; `start` refuses a folder without the marker. Test in Task 7.
4. **The test server isn't running, or its listener isn't the staged service's**: the run stops before any client starts. Test in Task 12.
5. **The suite name is invalid, the suite file is missing from the kept snapshot, or its `.clients.json` is malformed**: the run fails before any client starts or anything is installed into the maintainer's folder. A suite without `.clients.json` runs as role `you`. Test in Task 12.

---

### Task 1: Runner and extension: outcomes, timestamps, context, progress

**Files:**
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/runner.lua`, `probes/playtest/client/lua/ge/extensions/arcadePlaytest.lua`
- Test: `probes/playtest/tests/runner_test.lua`, `probes/playtest/tests/extension_test.lua`

**Interfaces:**
- Runner:
  - `r.outcome`: `"completed"` when the run passed its last step by itself and cleanup ran without error, else `"stopped"`; `r.stopReason`; `r:stop(reason)` (default `"stop"`).
  - `r:start(suite, steps, opts)`, `opts = {from (step name), defaults ({step, ask}), context (function(ctx, api))}`. `from`: earlier steps skipped without lines; unknown name → FAIL `resume: no step <name>`, outcome `stopped`. `defaults` fill missing timeouts (ask steps get `ask`). `context` is called once after `ctx` is built, with `api = {result=function(kind, name, detail, extra)}`; `extra.shot` is carried into the line record.
  - `env.now()` (optional): when present, `env.line(text, record)` gets `record = {at, kind, name, detail, shot}`.
  - `r:progress() -> {index, total, running, outcome, firstDone}`; `firstDone` turns true when the first entered step completes (its `poll` returned true, or it ended with a result), also for a one-step suite.
- Extension:
  - `M.run(name, opts) -> started, err`, `opts = {invocation, run, launch, from, defaults, context}`; without opts exactly today's behaviour and files. With `invocation`: first results-file line ends ` invocation <id>`; each line record is appended to `<name>.lines.jsonl` with `run`, `launch`, `invocation`; at the end `outcome.json` gets `{run, launch, invocation, outcome, reason}`; after the suite factory has run, `meta.json` gets `{run, launch, invocation, required = steps.required or {}, timeoutSum}` (sum of effective step timeouts).
  - `M.stop(reason)`, `M.progress()`, and `M.onExtensionUnloaded` ending a run with reason `unloaded`.

- [ ] **Step 1: Extend `runner_test.lua`**: natural end → `completed`; `r:stop('lease')` → `stopped`, reason `lease`; stop before the first check → `stopped`; erroring cleanup → `stopped`; with `env.now` → `record.at` set; `opts.context` called once and `api.result('look','sky',nil,{shot='a.png'})` produces a record with `shot='a.png'`; `opts.from` skip and unknown-name FAIL; `opts.defaults` applied (120 for a plain step, 300 for an ask); `progress()` index advances, and `firstDone` turns true after the first step in a one-step suite too; all existing assertions unchanged.
- [ ] **Step 2: Extend `extension_test.lua`**: `run('demo', {invocation='i1', run='r', launch='L'})` returns `true`, writes the three new files with `run`/`launch`/`invocation`, and `meta.json` lists a suite's `steps.required` and the timeout sum; `run('missing', {invocation='i2'})` returns `false, err` and leaves existing files untouched; `M.stop('lease')` → outcome `stopped` reason `lease` and cleanup ran once; unload → reason `unloaded`; `run('demo')` without opts writes none of the new files.
- [ ] **Step 3: Run** `luajit probes/playtest/tests/runner_test.lua && luajit probes/playtest/tests/extension_test.lua`. Expected: new assertions fail.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** `make test`. Expected: pass, including `app_test.sh`.
- [ ] **Step 6: Commit** `Playtest: runner outcomes, timestamps and conducted options`.

### Task 2: Join request validation

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/joinkit.lua`
- Test: `probes/playtest/tests/joinkit_test.lua`; `Makefile`

**Interfaces:**
- `validate(req, ctx) -> ok, reason`, `ctx = {now, args (from Engine.getStartingArgs()), launcherIp, launcherPort, leaseOk (bool)}`. Reasons in order: `no request`, `malformed request` (any header field missing or of the wrong type, `kind` not `own`/`extra`), `expired` (`expires > 0` and `now >= expires`, or `expires == 0` and not `leaseOk`), `launch mismatch`, `mcpremote`, `launcherIp` (set and not exactly `127.0.0.1`), `launcherPort` (unset means 4444; must equal `req.launcherPort`).
- `argValue(args, flag)`.

- [ ] **Step 1: Write the test**: one case per reason; `expires=0` valid with `leaseOk` and `expired` without; `launcherPort` unset with request 4444 valid, with 4446 refused; `kind='guest'` malformed.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/joinkit_test.lua`. Expected: module not found.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: validate join requests`.

### Task 3: Mailbox, go, lease and the kit's files

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/mailbox.lua`
- Test: `probes/playtest/tests/mailbox_test.lua`; `Makefile`

**Interfaces:**
- `require('arcadePlaytest/mailbox').new(fs, ident)`, `fs = {read(path), write(path, text), now(), encode, decode}`, `ident = {run, launch}`:
  - `:poll()` (at most every 0.5 s) ignores a mailbox for another run or launch;
  - `:leaseOk()`, `:goFor(attempt)`, `:joinNow()`, `:startNow()`, `:leaveNow()`, `:over()`, `:signaled(role, name)`, `:store()`, `:requestState(id)`;
  - `:append(entry) -> id` (adds `run`, `launch`, `id`, `at`; writes the whole file back with one more line);
  - `:writeStatus(fields)`, `:writeOutcome(fields)`, `:writeMeta(fields)` (add `run`, `launch`).

- [ ] **Step 1: Write the test** with an in-memory `fs`: other run or launch ignored; `leaseOk` true at heartbeat age 9 s, false at 10 s; `goFor(1)` true only for a matching unexpired go with a live lease, false for attempt 2, after `until`, with an old heartbeat; two `append`s give ids `L1-1`, `L1-2` and two lines each with `run`/`launch`; `poll` twice within 0.5 s reads once.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/mailbox_test.lua`. Expected: module not found.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: client mailbox, go and lease`.

### Task 4: Multi-client suite helpers

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/multi.lua`
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/runner.lua` (`M.helpers` gets the helpers through `multi.install(helpers)`)
- Test: `probes/playtest/tests/multi_test.lua`; `Makefile`

**Interfaces:**
- `multi.context(mailbox, info)`, `info = {run, launch, role, own}` → a function for `opts.context(ctx, api)` adding `ctx.run`, `ctx.launch`, `ctx.role`, `ctx.isOwn`, `ctx.request(kind, role, opts) -> id` (error for an unknown kind), `ctx.signal(name)`, `ctx.store.get(key)`, `ctx.store.set(key, value)` (appended as a `store` request and kept locally until the mailbox reflects it), and `ctx.result(kind, name, detail, extra)` (= `api.result`).
- Helpers: `h.on(role, step)`; `h.request(name, kind, role, opts, timeout)` (default 240 s; true on `done`, raises the error on `failed`); `h.waitFor(name, role, signal, timeout)`; `h.ask` fails at `enter` with `no person at this client` when `ctx.isOwn` is false.
- `multi.missingRequired(meta, lines) -> array` of `role: name` entries without a `pass` or `fail` line (used by Task 12).

- [ ] **Step 1: Write the test** with a fake mailbox and the real runner: `h.on('second', s)` runs only with role `second` and leaves no line otherwise; `h.request` appends `{kind='rejoin', role='second'}`, passes on `done`, fails with the error on `failed`, times out at 240 s; `h.waitFor` passes once the signal appears; `store.set`/`get`; an ask in a non-own part fails with the reason; `missingRequired` reports `second: check 2` when only a note exists.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/multi_test.lua`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: roles, requests, signals and the store for suites`.

### Task 5: Input and screenshot checks

**Files:**
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/multi.lua`
- Test: extend `probes/playtest/tests/multi_test.lua`

**Interfaces:**
- `h.input(name, action)`: looks the action up in the game's action definitions (`lua/ge/extensions/core/input/actions/*.json`, through the game's action list at runtime; for example `switch_next_vehicle` has `"ctx": "tlua"` and `"onDown": "extensions.core_input_vehicleSwitching.switchCycleVehicle(PLAYER, 1)"`), fails with `blocked: <action>` when `core_input_actionFilter.isActionBlocked(action)` is true, and otherwise runs its `onDown` the way the input system does for that `ctx`, with `PLAYER` as the local player (0).
- `h.look(name, question)`: builds the path `screenshots/arcade-playtest/<ctx.run>/<ctx.launch>-<n>.png` from a counter (never from `name`), calls `createScreenshotTracked` (`lua/ge/screenshot.lua`, around line 1352), polls `getScreenshotCompletion(id)`; success → `ctx.result('look', name, question, {shot=path})`; failure or 15 s → FAIL.

- [ ] **Step 1: Extend the test** with a stub action list containing the real `switch_next_vehicle` definition and a stub `core_input_vehicleSwitching`: `h.input('cycle', 'switch_next_vehicle')` calls `switchCycleVehicle(0, 1)` once; when the filter blocks it, the step fails with `blocked: switch_next_vehicle` and nothing is called; an unknown action fails. `h.look('sky / check', '?')` uses the counter path (no `/` from the name), stays pending while completion is pending, writes one `look` record with that `shot` on success, a FAIL on failure and after 15 s; two looks get two paths.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/multi_test.lua`. Expected: fail.
- [ ] **Step 3: Implement.** Confirm against the game Lua how the input system runs an action's `onDown` for `tlua` and `vlua` contexts.
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: input actions and screenshot checks in suites`.

### Task 6: The client kit, the pump and the installer

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytestKit.lua`, `probes/playtest/client/lua/ge/extensions/arcadePlaytestPump.lua`, `probes/playtest/client/scripts/arcadePlaytest/modScript.lua`
- Modify: `probes/playtest/install.sh` (`valid()` and `paths` gain the two extensions, `arcadePlaytest/joinkit.lua`, `mailbox.lua`, `multi.lua` and `scripts/arcadePlaytest/modScript.lua`; the install record must be a regular file with one hard link, else refuse; the record is rewritten through a new temporary file and `mv`, never by redirecting onto the existing file)
- Test: `probes/playtest/tests/kit_test.lua`, `probes/playtest/tests/pump_test.lua`; extend `probes/playtest/tests/install_test.sh`; `Makefile`

**Interfaces:**
- `modScript.lua`: loads `arcadePlaytest` and `arcadePlaytestKit`, both with unload mode `manual`.
- `arcadePlaytestPump`: `M.arm(port)`, `M.disarm()`, `M.onUpdate(…)`; calls BeamMP's original `mcp_server.onUpdate` (the upvalue `extensions_mcp_server_onUpdate` of the global `extensions_mcp_server_onUpdate_overwrite`, as in the maintainer's `cnrMcpPump.lua`) only when armed, in an MP session, with `getCurrentServer()` exactly `127.0.0.1` and the armed port.
- `arcadePlaytestKit`: `M.identity() -> {run, launch, role, phase, player}` (for MCP checks); an `onUpdate` state machine:
  1. Read `join.json`; no file → `idle`; `joinkit.validate` (with `leaseOk` from the mailbox) failure → `refused`, log the reason, nothing else.
  2. `waitLauncher`: `connectToLauncher(true)` every 5 s until `isLauncherConnected()`, up to 180 s, then `failed`.
  3. `login`: authenticated means `getAuthResult()` has `success == true` or `Auth == 1`. `kind == "extra"`: call `MPCoreNetwork.login()` once when not authenticated, wait up to 30 s. `kind == "own"`: never call `login()`; wait up to 30 s for authentication, then `failed`.
  4. `waitGo`: attempt starts at 1; a late role first waits for `joinNow()`; then `goFor(attempt)`.
  5. `joining`: `connectToServer('127.0.0.1', serverPort, serverName, true)`; arm the pump; remove `join.json` when `once`; `joined` when the session is on `127.0.0.1:<serverPort>`; keep refreshing `player` from `MPConfig.getNickname()` in the status until it is non-empty (BeamMP sets the session flag before the nickname arrives).
  6. Part: when `suite` is set, at the start point (`"synced"`: `startNow()`; an extension name: `extensions.isExtensionLoaded(name)`), call `arcadePlaytest.run(suite, {invocation, run, launch, from=resumeAt, defaults={step=120, ask=300}, context=multi.context(mailbox, {run, launch, role, own = kind == "own"})})`; `ready = true` once `arcadePlaytest.progress().firstDone` is true.
  7. `leaveNow()` → `MPCoreNetwork.leaveServer(false)`, phase `left`.
  8. Lease: once past `waitGo`, `not leaseOk()` → `arcadePlaytest.stop('lease')`, phase `lost`, no further join; `over()` → `arcadePlaytest.stop('over')`.
  9. Status on every change, `fps` every 5 s once joined; one log line `launch <id>` at start; every stage logged under `arcade-kit`.

- [ ] **Step 1: Write `pump_test.lua`**: unarmed, port 30815, address `127.0.0.2`, no session → no call; matching → one call per update.
- [ ] **Step 2: Write `kit_test.lua`** running the **real** `arcadePlaytest` extension, runner and `multi` against stubbed engine APIs (`jsonReadFile`/`readFile`/`writeFile`, `FS:removeFile`, `Engine.getStartingArgs`, `settings.getValue`, `os.time`, `MPCoreNetwork`, `MPConfig`, `extensions`, event registration) and a fake clock:
  - no `join.json` → `idle`, no `MPCoreNetwork` call; `-mcpremote` → `refused`, pump never armed;
  - extra flow: `connectToLauncher` at 5 s intervals; one `login()`; no join without a go, with an expired go, or with a go for attempt 2 or another launch; a join within a valid go uses `serverName`; pump armed; `joined` only with the matching session; `player` recorded;
  - the nickname stub returning `''` while the session is on, then a name: `player` empty first, then the name; own flow: `login()` never called; `Auth == 1` and `success == true` each accepted; neither within 30 s → `failed`;
  - launcher never connecting → `failed` at 180 s;
  - late role: no join before `joinNow`;
  - `start="synced"`: the suite starts only after `startNow`; `start="copsAndRobbers"`: a suite whose first action registers a listener starts as soon as the stub reports the extension loaded, before `joined`, and a stub event fired on the next frame is captured; `ready` turns true after that first step;
  - lease ageing past 10 s during the part → cleanup runs exactly once, outcome `stopped` reason `lease`, phase `lost`;
  - `leaveNow` → `leaveServer(false)` and phase `left`.
- [ ] **Step 3: Extend `install_test.sh`**: new files installed, recorded and removed (including the empty `scripts/arcadePlaytest`); a foreign `modScript.lua` refused; a hard-linked install record refused, and the file it is linked to keeps its contents.
- [ ] **Step 4: Run** `luajit probes/playtest/tests/pump_test.lua && luajit probes/playtest/tests/kit_test.lua && bash probes/playtest/tests/install_test.sh`. Expected: fail.
- [ ] **Step 5: Implement.**
- [ ] **Step 6: Run** `make test`. Expected: pass.
- [ ] **Step 7: Commit** `Playtest: client kit that joins on the conductor's go`.

### Task 7: Client manager: ports, folders, isolation and protocol files

**Files:**
- Create: `probes/playtest/clients`, `probes/playtest/lib/clients-common.sh`
- Test: `probes/playtest/tests/clients_test.sh`; `Makefile` (`bash -n` of both scripts and the test)

**Interfaces:**
- `ports <k>` → `launcher=<n>`, `second=<n+1>`, `mcp=<m>`.
- `create <name> <k>`: runs `check_tree` on the client root (when it exists) before any write; makes `<root>/{current/settings,launcher}`; writes `launcher/Launcher.cfg` (`Port`, `Build: "Default"`, `CachingDirectory: "./Resources"`); seeds `current/settings/` from the other slot (without `cloud/` and `arcade-playtest/`) or prints that the first start shows the intro; merges with jq `launcherPort`, `enableMcp: true`, `GraphicDisplayModes: "Window"`, `GraphicDisplayResolutions: "1280 720"`, the six `Graphic*Quality` keys `"Lowest"`, `GraphicAntialias: 0`, `fpsLimitBackgroundEnabled: true`, `fpsLimitBackground: 20`, deletes `launcherIp`; writes `current/settings/beammp/config.json` `{"tos": true}` and the marker `current/.arcade-client`; repairs a half-made folder; every write goes through `check_destination`.
- `check <name>` → `ok` or the offending path (`check_tree`).
- `prepare <name> <run> [<suite>]`: `check_tree`, then recreates the protocol files of the header empty (the suite's `.txt` and `.lines.jsonl` when a suite is given) in `current/settings/arcade-playtest/`; creates `current/screenshots/arcade-playtest/<run>/` with `mkdir` when absent, and when present (a later launch of the same run) only accepts it as a real directory inside the client root.
- `clients-common.sh`: `protected_root` (production `BeamNG.drive` path from `getent passwd`, or `ARCADE_PASSWD_HOME` in tests, plus `$ARCADE_OWN_USER/..` when different); `check_destination <path>` (no symlink component; resolved path outside every protected root; its and its parent's `stat -c %d:%i` differ from every directory under the protected roots); `check_tree <root>` (`check_destination <root>`, then `find <root> -type l` and `find <root> -type f -links +1` empty; `findmnt -rn -o TARGET` lists nothing under `<root>`; `Launcher.cfg` `CachingDirectory` exactly `./Resources`).

- [ ] **Step 1: Write the test** with a temp home, `ARCADE_PASSWD_HOME=$tmp/home`, a protected folder `$tmp/home/.local/share/BeamNG/BeamNG.drive/current` holding `settings/` and a sentinel `mods/multiplayer/sentinel.zip` with known contents, `ARCADE_CLIENTS_HOME=$tmp/arcade`: port lines for 1 and 2, refusal for 3, MCP ranges `[29292,29311]`, `[29400,29419]`, `[29420,29439]` disjoint; `create` values (jq), `launcherIp` removed, marker written; slot 2 seeded from slot 1 with its own port; repairs after deleting the marker, `launcher/` or `settings/` (Review Focus 3); `create`, `prepare` and `check` each refuse, naming the path, for a symlink anywhere in the tree, a regular file hard-linked to one outside, a stub `findmnt` listing a mount under the tree, `CachingDirectory: "/tmp/x"`, and `ARCADE_CLIENTS_HOME` inside the protected folder; an `ARCADE_OWN_USER` pointing elsewhere still leaves the production folder protected; after every refusal the sentinel's contents are unchanged; `prepare` twice for the same run (two launches) succeeds and keeps the capture folder, but a capture folder replaced by a symlink is refused.
- [ ] **Step 2: Run** `bash probes/playtest/tests/clients_test.sh`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: client manager folders, ports and isolation`.

### Task 8: Client manager: extra clients

**Files:**
- Modify: `probes/playtest/clients`, `probes/playtest/lib/clients-common.sh`
- Create: `probes/playtest/lib/clients-ns.sh`
- Test: extend `probes/playtest/tests/clients_test.sh`; create `probes/playtest/tests/clients_ns_test.sh`; `Makefile`

**Interfaces:**
- `start <name> --slot <k> --launch <id> --unit-prefix <p> [--bind-to <unit>]`: `check_tree`; refuse without the marker; refuse when the launcher port, the second port or any MCP port of the slot has a listener (`ss -ltnpH`), naming port and process (Review Focus 2); start `<p>-<name>-launcher` (`systemd-run --user --collect --unit=… [-p BindsTo=<unit> -p After=<unit>] <clients-ns.sh> launcher <root> <port>`); wait up to 90 s until the core-port listener's pid is the unit's `MainPID` or a descendant, else stop the unit and exit 1; start `<p>-<name>-game` the same way with `--setenv` `DISPLAY`, `WAYLAND_DISPLAY`, `XDG_SESSION_TYPE`, running `<clients-ns.sh> game <root> <mcp> <launch>`; wait up to 60 s for a `BeamNG.drive.x64` descendant of that unit; print `launcher_pid=…`, `game_pid=…`.
- `stop <name> --unit-prefix <p>`; `stop-all` (every `arcade-*-slot*-*` unit).
- `clients-ns.sh <mode> <root> <port> [launch]`: `unshare --user --map-root-user --mount --propagation private`, then `mount --bind <root>/current <production BeamNG.drive>/current`, then a nested `unshare --user --map-user=<uid> --map-group=<gid>`; inside, the production path must hold `.arcade-client` with the client's name, else exit 1 before running anything; `launcher` runs `beammp-launcher --port <port> --no-launch --no-update` with `BEAMMP_DIR=<root>/launcher`; `game` runs `<game dir>/BinLinux/BeamNG.drive.x64 -nosteam -mcpport <port> -arcadeLaunch <launch>`. Test overrides: `ARCADE_UNSHARE`, `ARCADE_MOUNT`, `ARCADE_LAUNCHER`, `ARCADE_GAME`, `BEAMNG_GAME_DIR`, `ARCADE_PASSWD_HOME`.

- [ ] **Step 1: Extend `clients_test.sh`** with a stateful `ss` stub (listener and connection lines in real `ss -tnpH`/`-ltnpH` format, from a file the test edits), recording stubs for `systemd-run`/`systemctl`, and a fake process tree: a successful `start` records the launcher unit with `BindsTo`, then the game unit with the three `--setenv` after the test adds a core listener owned by the unit's pid, and prints both pids; a pre-existing 4446 listener → exit 1 naming `4446` and its process, no `systemd-run`; a core listener never owned by the unit → launcher unit stopped, no game unit; `stop` records both stops.
- [ ] **Step 2: Write `clients_ns_test.sh`**, always runnable: with a pass-through `ARCADE_UNSHARE` and a failing `ARCADE_MOUNT`, the `ARCADE_LAUNCHER` stub never runs and the exit is 1; with a succeeding mount stub but no marker at the production path, exit 1 and the stub never runs. When `unshare --user --map-root-user true` works, a real-namespace case shows the client's files at the production path and not the sentinel; otherwise it prints `SKIP real namespace`.
- [ ] **Step 3: Run** `bash probes/playtest/tests/clients_test.sh && bash probes/playtest/tests/clients_ns_test.sh`. Expected: fail.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** `make test`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: start extra clients in their own namespace`.

### Task 9: Client manager: the own client

**Files:**
- Modify: `probes/playtest/clients`, `probes/playtest/lib/clients-common.sh`
- Test: extend `probes/playtest/tests/clients_test.sh`

**Interfaces:**
- `own-check`: read only; refuses, naming the setting, unless the own folder and its `settings/` exist, `launcherPort` is absent or 4444, `launcherIp` absent or `127.0.0.1`, `enableMcp` true.
- `own-stop`: `arcade_signal TERM` every `BeamNG.drive.x64` process without `-nosteam`, 20 s, then `KILL`; then up to 10 s for no listener on 4444. `arcade_signal` is a function tests override.
- `own-start --launch <id>`: `own-check`; a running own game → print `Closing the running game to restart it for the playtest.` and `own-stop`; refuse when 4444 or 4445 has a listener; record `Launcher.log`'s size (`~/.local/share/BeamMP-Launcher/Launcher.log`, 0 if absent); `steam -applaunch 284160 -arcadeLaunch <id>`; up to 60 s for a game with `-arcadeLaunch <id>` in its command line, else exit 1 with `The game did not start through Steam within 60 seconds.` (Review Focus 1); up to 90 s until the 4444 listener's process has the same parent as the game and the game's established connection to 4444 has that process as its peer, else `own-stop` and exit 1; print `game_pid=`, `launcher_pid=`, `launcher_log_offset=`. `ARCADE_OWN_TIMEOUT` shortens waits in tests.

- [ ] **Step 1: Extend the test** with stubs for `steam`, `pgrep`, `ps`, the stateful `ss` and `arcade_signal`: each `own-check` refusal with the settings checksum unchanged and no `steam` call; a running own game gets the message and a recorded TERM, a `-nosteam` game never; a 4445 listener before start → exit 1; `steam` starting nothing → the 60-second message; a 4444 listener with another parent → `own-stop` and exit 1; a matching launcher and connection tuple → the three output lines.
- [ ] **Step 2: Run** `bash probes/playtest/tests/clients_test.sh`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: start the maintainer's game through Steam`.

### Task 10: Conductor foundations

**Files:**
- Create: `probes/playtest/conductor/json.lua`, `probes/playtest/conductor/sys.lua`, `probes/playtest/conductor/state.lua`, `probes/playtest/conductor/files.lua`
- Test: `probes/playtest/tests/conductor_base_test.lua`; `Makefile`

**Interfaces:**
- `json.encode`, `json.decode -> v|nil, err`, `json.null`.
- `sys`: `now()` (epoch seconds with milliseconds, the unit of every exchanged timestamp), `mono()` (monotonic seconds), `spawn(argv, outPath) -> pid` (LuaJIT `ffi` `fork`/`execvp` with stdout and stderr to `outPath`; no shell); `wait(pid, block) -> done, code` (`waitpid`, `WNOHANG` when not blocking; `code` is the real exit status, 128+signal when killed); `run(argv, limit) -> ok, stdout, code` (= spawn + wait; when `limit` seconds pass, `TERM`, then `KILL` after 5 s, and `code = 'timeout'`); `sleep(s)`; `systemdQuote(s)` (doubles every `$` and quotes for a systemd command line).
- `state.new(dir, run)`: file `<dir>/<run>.state` (dir `${XDG_RUNTIME_DIR}/arcade-playtest/`); `:record(kind, value)` journals **before** the resource is created (kinds `unit`, `file`, `client`); `:finish()`; `state.unfinished(dir) -> array of runs`.
- `files`: `prepareOwn(ownRoot, run, suite)` (checks `settings/arcade-playtest/` is a real directory with no symlink on the way and each protocol file absent or a regular single-link file; recreates them empty; refuses when `screenshots` or `screenshots/arcade-playtest` is a symlink; creates `screenshots/arcade-playtest/<run>/` when absent, otherwise accepts it only as a real directory inside `ownRoot`); `writeAtomic(path, text)` (opens `<path>.tmp.<random>` with `O_CREAT|O_EXCL|O_NOFOLLOW`, writes, renames); `readJsonl(path, cursor) -> records, newCursor`.

- [ ] **Step 1: Write the test**: JSON round trip with escapes and `\u`; `sys.run({'sh','-c','echo out; exit 3'})` returns `false, 'out\n', 3`; a spawned `sleep 5` is not done with `wait(pid,false)` and a killed one reports 128+9; `sys.run({'printf','%s',"a b'$(x)"})` returns the literal; `systemdQuote('a$b c')` gives `"a$$b c"`; `state` journals before creation, `finish` and `unfinished` work; `prepareOwn` refuses a symlinked `arcade-playtest`, a hard-linked `mailbox.json`, a symlinked `screenshots` or `screenshots/arcade-playtest`, a run folder that is a symlink, and otherwise creates everything empty; a second `prepareOwn` for the same run (a rejoin) succeeds and keeps the run folder; `sys.run` with `limit = 1` on `sleep 30` returns `code = 'timeout'` and the process is gone; `sys.now()` is within a second of `os.time()`; `writeAtomic` refuses an existing temporary name and never leaves a partial file; `readJsonl` keeps a trailing partial line for the next read.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/conductor_base_test.lua`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: conductor foundations`.

### Task 11: Conductor: roles, ownership and client control

**Files:**
- Create: `probes/playtest/conductor/roles.lua`, `probes/playtest/conductor/ownership.lua`, `probes/playtest/conductor/clientctl.lua`
- Test: `probes/playtest/tests/conductor_clients_test.lua`; `Makefile`

**Interfaces:**
- `roles.parse(jsonText|nil, maxExtra) -> list|nil, err`: entries `{role, kind, late, start, name ("own"|"slot<k>"), slot}`; exactly one own role; at most `maxExtra` extras (slots by role-name order); `start` default `"synced"`; role names `^[a-z][a-z0-9_]*$`; `nil` → `{ {role="you", kind="own", late=false, start="synced", name="own"} }`; malformed JSON → error.
- `ownership.new{sys}`: `:listener(port) -> pid|nil`; `:connection(pid, port) -> peerPid|nil` (the process's established connection to `127.0.0.1:<port>`, from both ends of `ss -tnpH` tuples); `:serverOk(unit, port)`.
- `clientctl.new{sys, files, ownership, state, run, invocation, suite, serverPort, serverUnit, serverLog, clientsBin, roles, ownRoot, clientsHome}`. Every client action is **non-blocking**: it spawns the clients CLI with `sys.spawn` and `tick` collects the result, so the heartbeat continues. Per role:
  - `:start(r)`: first runs `clients prepare` (extra) or `files.prepareOwn` (own), then writes the first mailbox (heartbeat now) into the prepared folder, then writes `join.json` (new launch ID, attempt 1, `kind`, `serverName` `"arcade playtest"`), spawns `clients start … --bind-to arcade-playtest-<run>.service` or `clients own-start`, journals units and files first;
  - `:tick(now)`: every mailbox gets `heartbeat = now`, signals, store, request states, `over`, and per client: `startNow` (true when every non-late role is joined and, for a late role, itself joined), `joinNow`, `leaveNow`; new `requests.jsonl` records are read by cursor; a client in `waitGo` gets `go = {attempt, until = now + 15}` only when its core connection's peer is its launcher pid, its second port has no listener of another process, and `serverOk`; after `joined`, a listener on the second port that isn't its launcher, or an established game connection to the second port whose peer isn't its launcher, fails the run at once, and without the game's connection to it within 120 s the run fails too; on failure an extra client is stopped and the own client gets `leaveNow` (its game stays open);
  - `:joined(r)`: status for the current launch with phase `joined`, session `127.0.0.1:<serverPort>`, a non-empty `player`, and a line in the server log after this attempt began whose player name equals `player` exactly, followed by ` is now synced`;
  - requests: `signal`, `store` update shared state; `leave` → `leaveNow`, done when the client's game process has ended, or when the server log has `<player> Connection Terminated` after the request and the status says phase `left`; `join` for a late role sets `joinNow`, and for a role that left starts a new launch (as below); `rejoin` → stop the client (extra: `clients stop`; own: `clients own-stop`), after it stopped copy its protocol files and logs into the run folder, record `restarted` for that launch, start a new launch with `resumeAt`, done when it is joined and `ready`; undeclared role or a request while one runs for that role → `failed`; a game gone without a request → outcome `ended` recorded by the conductor.

- [ ] **Step 1: Write the test** with a fake `sys` (scripted `ss` output in real tuple format, a scripted clients CLI whose `start` takes 30 s of fake time, files): `parse` cases (two own roles, three extras, bad name, malformed JSON, `nil` default); heartbeats keep arriving in a running role's mailbox while another role's `start` is still in progress and while a rejoin runs; no go while the core connection's peer is foreign, the second port has a foreign listener, or the server listener isn't the unit's; a valid go with `until = now + 15`; the real sequence core-only → joined → second-port connection after 40 s succeeds; a foreign second-port listener after join fails at once; no second-port connection within 120 s fails; for the own client both failures send `leaveNow` and never `own-stop`; `joined` false with only the session flag, and an old attempt's synced line ignored; a renamed guest after rejoin is matched by its new `player`; an empty `player` (the nickname arrives after the session flag) is never matched, and the client counts as joined once the kit refreshes it; a game connection on the second port with a foreign peer fails at once; a signal appended to `second`'s real `requests.jsonl` appears in `first`'s written `mailbox.json`; a store value set by `second` before its rejoin is in the replacement launch's first mailbox; the first mailbox of every launch is written only after preparation succeeded; a mailbox written by `clientctl` and read through the real `arcadePlaytest/mailbox` module (Task 3) gives `leaseOk` true 9.9 s after the heartbeat and false at 10.1 s, and `goFor` true 14.9 s after the go and false at 15.1 s; a late role with default start gets `startNow` only after its own join; `leave` completes on process exit without a log line; a request for an undeclared role fails; a rejoin copies logs only after the stop and records `restarted`; a killed game without a request records `ended`; records from another run or launch in a reused extra folder are ignored.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/conductor_clients_test.lua`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: conductor ownership checks, gos and requests`.

### Task 12: Conductor main, report, recovery and the `run` entry

**Files:**
- Create: `probes/playtest/conductor/main.lua`, `probes/playtest/conductor/report.lua`, `probes/playtest/run`, `probes/playtest/lib/service-run` (production adapter: `systemd-run`)
- Test: `probes/playtest/tests/conductor_main_test.lua`, `probes/playtest/tests/run_test.sh`, `probes/playtest/tests/fake-service-run` (test adapter); `Makefile`

**Interfaces:**
- `run suite --suite <name> --checkout <dir> --keep <dir> --report <dir> --server-port <p> --server-unit <u> --server-log <path> --stage <path> [--stage-arg <a>]… [--sha <sha>]`; `run game --checkout <dir> --server-port … --server-unit … --server-log …`; `run stop` (runs `clients own-stop` directly, no service; extra clients are stopped with `clients stop-all`).
  - Before anything: suite name `^[A-Za-z0-9_]+$`; `--sha` 40 hex or `v[0-9][0-9A-Za-z.+-]*`; server port an integer 1–65535; unit `^[A-Za-z0-9_.-]+$`; `--checkout` an existing directory; stage, keep, report and log paths resolve inside `--checkout`; no argument contains `$(`; the script's own resolved path is `$ARCADE_BASE/probes/playtest/run`.
  - Then `"${ARCADE_SERVICE_RUN:-<base>/probes/playtest/lib/service-run}" <run> <checkout> -- <absolute luajit> <absolute main.lua> <args…>`; the production adapter runs `systemd-run --user --collect --pty --wait --unit=arcade-playtest-<run> --working-directory=<checkout> --setenv=ARCADE_BASE=<path> --setenv=PLAYTEST=1 [--setenv=SHA=<sha>] -p ExecStopPost=<recover command> -- <command argv>`. Quoting differs by position: `--working-directory` and `--setenv` values are separate argv elements and passed as they are; the `ExecStopPost=` property value is one command line that systemd parses, so each of its words goes through `systemdQuote` (doubled `$`, quoted); the service command after `--` is an argv whose words systemd still expands, so each word has its `$` doubled. The exit status is the service's.
- `main.lua` (mode `suite` or `game`):
  1. `flock -n` the lock; on failure print `Another playtest run is active.`, exit 1, no state file.
  2. Recover every `state.unfinished()` run first (the lock holder is the only one who recovers).
  3. Journal the run; check inputs again.
  4. The overall deadline starts here, before staging: the stage command runs through `sys.run` with a limit of 900 s, and a stage that times out or fails ends the run as failed (lock released, nothing installed). `suite` mode: run the stage command (with `PLAYTEST_KEEP=<keep>`; the stage keeps the snapshot and does **not** install, Task 14); require `<keep>/<suite>.lua`, parse `<keep>/<suite>.clients.json` if present (malformed → exit 1), read `<keep>/COMMIT` (Review Focus 5); `serverOk` (Review Focus 4); `clients own-check`; only then `install.sh --suites <keep>` into the own folder and each extra folder (`clients check` first).
  5. `game` mode: `serverOk` (an unavailable server stops here, before the open game is closed), `clients own-check`, `install.sh` (no suites) into the own folder, one own role without a suite.
  6. Start the roles (`clientctl:start`), tick every 0.5 s.
  7. Deadline: 900 s until every part published `meta.json`, then the sum of `timeoutSum` + 600 s.
  8. End: `suite` — every role's latest launch has an outcome for the invocation; `game` — the own client is joined and an MCP `run_lua` of `return arcadePlaytestKit.identity().launch` on `http://127.0.0.1:29292/mcp` (`curl --max-time 5` through `sys.run`; BeamNG returns the result as a string) returns exactly this launch ID; another launch's answer doesn't count.
  9. Cleanup: `over = true` in every mailbox, up to 30 s for outcomes; for an own client with a pending `leaveNow`, keep publishing it (heartbeat included) until its status for the current launch shows no session or 30 s pass; then `clients stop` each extra, copy logs, remove the `join.json` and `mailbox.json` it wrote, `report:write`, `state:finish()`. In `game` mode the own client's mailbox stays until the game has joined, then is removed; the kit then sits at phase `lost` with no part.
- `main.lua --recover <run>`: takes the lock without waiting; if another process holds it, exits without action (that holder recovers at its start); without a state file or with a finished one, does nothing; otherwise stops the journalled units, removes the journalled files, writes an `interrupted` report from the saved records, marks the state finished.
- `report.new{dir, suite, commit, roles}`: `:addLaunch(role, launch, records, outcome, meta, logsDir)`, `:fps(n)`, `:write()` (`report.txt`: lines ordered by `at`, tagged `[<role>/<launch>]`, each launch's outcome, per-role and overall `PASS`/`FAIL`/`SKIP`/`LOOK` summaries, commit, fps, `For the maintainer to skim:` with each LOOK `not reviewed`), `:exitCode()` (spec **Exit status**: every latest launch `completed`, earlier launches `completed` or `restarted`, no `fail` record anywhere, `multi.missingRequired(meta, records)` empty; `game` mode: joined and identity matched), `:collectShots(clientRoot, run)` (requires the report folder and its `shots/` to be real directories, not symlinks; requires the resolved `screenshots/arcade-playtest/<run>/` to lie inside the resolved `clientRoot`; moves only files listed in `look` records whose resolved source is inside that folder and whose capture completed, into `shots/<role>-<launch>-<n>.png`).
  - Logs per launch into `logs/<role>-<launch>/`: extra clients' `beamng.log` and `Launcher.log` after their processes stopped; own game log from the `launch <id>` line; own launcher log from the recorded offset, or from the start when the file is now shorter than that offset (the launcher rewrote it), copied before the next own launch.

- [ ] **Step 1: Write `conductor_main_test.lua`** with fake clients, clock and files: a held lock → exit 1, no state; a lock holder recovers an unfinished earlier state before starting; `--recover` while another run holds the lock changes nothing of that run's files and units; invalid suite name, missing `<suite>.lua`, malformed `.clients.json` → exit 1 before any install or client action; a suite without `.clients.json` runs as role `you`; inactive or foreign server → exit 1 before any client action; a two-role run, both `completed` → 0, lines ordered by `at` across roles; a part stopped before its first check → 1; a FAIL in a restarted launch → 1 although its replacement passed; `restarted` then `completed` → 0; `ended` → 1; a required check with only a note (from a published `meta.json` with a non-default timeout) → 1, and the deadline uses that timeout; old records from another invocation in a reused extra folder are ignored and a missing current outcome → 1; `game` mode → 0 only after the identity of this launch, not another; a LOOK file is moved to `shots/`, an uncompleted capture, a symlink in the capture folder, a symlinked `shots/` and a capture folder resolving outside the client root are refused, two same-named checks give two files, nothing is written outside `shots/`; logs: each launch's final lines (written during shutdown) are kept separately across a rejoin, and the own launcher log from its offset, including a fixture where the previous log was longer than the new one; a stage command that never exits is killed at its limit and the run fails with the lock released; `game` mode with an inactive server never calls `own-start`; on a post-join ownership failure in `game` mode, `leaveNow` is published until the status shows no session before the mailbox is removed.
- [ ] **Step 2: Write `run_test.sh`** with `ARCADE_SERVICE_RUN` pointing at `fake-service-run`, which runs the command in the given working directory under `env -i` plus the passed variables, and runs the recover command after the main process ends, also when the test kills it: each input refusal happens before the adapter runs; a valid call (valid suite name) from another directory whose checkout path and a `--stage-arg` contain a space and a `$` reaches the conductor stub unchanged; the production adapter, run against a recording `systemd-run` stub, passes `--working-directory` and `--setenv` values unchanged, doubles every `$` in the command words, and quotes the `ExecStopPost=` words; killing the conductor stub runs `--recover`, which writes `interrupted`, removes the request files and stops the recorded extra units (stub); `run stop` calls `own-stop` only; the adapter's exit status is returned.
- [ ] **Step 3: Run** `luajit probes/playtest/tests/conductor_main_test.lua && bash probes/playtest/tests/run_test.sh`. Expected: fail.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** `make test`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: conductor run, report and recovery`.

### Task 13: Docs

**Files:**
- Create: `docs/multi-client-playtests.md`
- Modify: `probes/playtest/README.md`, `docs/README.md`, `docs/DEVELOPMENT.md` (prerequisites: `jq`, `flock`, `findmnt`, `ss`, `unshare` with unprivileged user namespaces, systemd user services, Steam launch options that start a BeamMP launcher on 4444, the game's MCP setting on)

**Content:** for a game author: what the tooling does and its safety rules; `clients create`; `run game`, `run suite`, `run stop`; the `.clients.json` declaration (`own`/`extra`, `late`, `start`) and the default role `you`; `ctx.role`, `h.on`, `h.request`, `ctx.signal`/`h.waitFor`, `ctx.store`, `h.input`, `h.look`, `steps.required`; sit-out as the suite's job; questions only in the own role; default timeouts; the report, exit status and "checked by agent" (the agent writes each verdict after the run with a one-line reason; without an agent they stay "not reviewed"); the launcher facts behind the namespace and the one-minute port wait; troubleshooting by the `arcade-kit` tag. The README keeps the single-client instructions and links the page.

- [ ] **Step 1: Write** the page and README changes.
- [ ] **Step 2: Run** `make test`, `make privacy` and, when lychee is installed, `lychee --offline --include-fragments AGENTS.md CONTRIBUTING.md README.md SECURITY.md docs`. Expected: no findings.
- [ ] **Step 3: Commit** `Docs: multi-client playtests`.

### Task 14 (cops-and-robbers): `make game`, `make playtest` and the kept snapshot

**Files:**
- Modify: `scripts/server` (with `PLAYTEST=1` and `PLAYTEST_KEEP=<dir>`: copy `$snapshot/probes/playtest/suites/*.lua` and `*.clients.json` into `<dir>`, write the resolved commit to `<dir>/COMMIT`, and **skip** the playtest installer call (the conductor installs after its checks); `PLAYTEST=1` without `PLAYTEST_KEEP` keeps today's behaviour, installer included; `PLAYTEST_KEEP` without `PLAYTEST=1` exits 1)
- Modify: `Makefile` (targets `game`, `game-stop`, `playtest`, `clients-stop`), `.gitignore` (`.playtest/`)
- Test: extend `tests/server_test.sh`; create `tests/playtest_targets_test.sh`, added to `make test`

**Interfaces:**
- Recipes reference only exported variables, quoted: `export SUITE SHA ARCADE_BASE` with `$(value …)` as `start-test` does, and the entry script validates them.
  - `playtest`: `"$$ARCADE_BASE/probes/playtest/run" suite --suite "$$SUITE" --checkout "$$PWD" --keep "$$RUN_DIR/suites" --report "$$RUN_DIR" --server-port "$$PORT" --server-unit cnr-testserver --server-log .testserver/server-run.out --stage ./scripts/server --stage-arg start-test` plus `--sha "$$SHA"` when set; `PORT` from `.testserver/ServerConfig.toml`; `RUN_DIR=.playtest/$$SUITE-<YYYYmmdd-HHMMSS>-<4 random hex>`;
  - `game`: `run game --checkout "$$PWD" --server-port "$$PORT" --server-unit cnr-testserver --server-log .testserver/server-run.out`;
  - `game-stop`: `run stop` (the own game only); `clients-stop`: `"$$ARCADE_BASE/probes/playtest/clients" stop-all`;
  - each fails with the existing `ARCADE_BASE` message when unset.

- [ ] **Step 1: Extend `tests/server_test.sh`**: with `PLAYTEST=1 PLAYTEST_KEEP=<tmp> SHA=<commit A>` while HEAD has different `probes/playtest/suites/x.lua`, `x.clients.json` and a helper `x_lib.lua`, `<tmp>` holds commit A's versions, `COMMIT` contains A, and the stub installer is **not** called; with `PLAYTEST=1` alone the stub installer is called as today; `PLAYTEST_KEEP` alone exits 1.
- [ ] **Step 2: Write `tests/playtest_targets_test.sh`** with a stub `ARCADE_BASE` whose `run` and `clients` record their arguments and environment: each target's argument list; `make playtest SUITE='a b'` and `SUITE='$(touch pwned)'` reach the stub literally and no `pwned` file exists; a missing `ARCADE_BASE` fails; `make game-stop` calls `run stop`.
- [ ] **Step 3: Run** `make test`. Expected: new cases fail.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** `make test` and `make privacy`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: make game, make playtest and kept suites`.

### Task 15 (cops-and-robbers): late-joiner suite (#83)

**Files:**
- Create: `probes/playtest/suites/cnr_83_latejoin.lua`, `probes/playtest/suites/cnr_83_latejoin.clients.json`
- Modify: `tests/playtest_suites_test.lua`

**Declaration:** `{"you": {"kind": "own", "late": true, "start": "copsAndRobbers"}, "runner": "extra", "cop": "extra"}`; `steps.required = {you = {"spectates the running round"}}`.

**Steps, in order:**
1. `h.on('you', …)` **first step, one action**: register a `cnr_spectate` listener that records the first event with its time, and record whether the client owns a round car at that moment.
2. `h.on('runner', …)`: open the host panel and subscribe to `cnr_panelState` as `cnr_lib.lua` does (around lines 643 and 692); start a **normal** round with `runner` as runner and `cop` as cop through the panel's `command` actions (`cnr_110_gaps.lua` lines 32 to 34 and around 750); when prep is reached, send `go` the way `cnr_110_gaps.lua`'s GO step does (around line 844); wait until `cnr_panelState` reports the round running (`server/CopsAndRobbers/cnr/round.lua` around line 381 shows the transition).
3. `h.on('runner', h.request('join you', 'join', 'you'))`.
4. `h.on('you', …)`: check `spectates the running round`: a `cnr_spectate` arrived within 60 s of the join, its payload's `phase` is `running` (`server/CopsAndRobbers/cnr/game.lua` around line 313 builds it), and the client owns no round car (read `client/lua/ge/extensions/copsAndRobbers/spectator.lua` for what spectating sets); FAIL when the event's phase isn't `running`, when the client owns a round car, or when no event came.
5. `h.on('you', h.look('spectator view', 'Does the late joiner see the running round from the spectator camera?'))`, then `ctx.signal('observed')`.
6. `h.on('runner', h.waitFor('own observed', 'you', 'observed', 300))`; cleanup in the `runner` part ends the round with the panel command `cnr_lib.lua` uses.

- [ ] **Step 1: Extend `tests/playtest_suites_test.lua`** (Lua 5.3, plain checkout): a repository-local check of every `.clients.json` (exactly one own role, valid role names, valid `kind`, `late`, `start`), without any arcade-base code; for `cnr_83_latejoin`, run the `you` and `runner` parts in the existing harness with local stubs for `ctx.role`, `ctx.signal`, `h.on`, `h.request`, `h.waitFor`, `h.look`: a `cnr_spectate` fired on the first frame after the listener step is captured and the check passes; an event while the stub reports an owned round car fails it; an event with `phase = 'prep'` fails it; no event fails it; the `runner` part waits for `observed` before its cleanup. Run `make test`. Expected: fail.
- [ ] **Step 2: Write** the suite and declaration.
- [ ] **Step 3: Run** `make test` and `luajit -bl probes/playtest/suites/cnr_83_latejoin.lua >/dev/null`. Expected: pass.
- [ ] **Step 4: Commit** `Playtest: late joiner suite for #83` and push the branch.
- [ ] **Step 5: Verify in game (maintainer, watched)**, from the maintainer's `develop` checkout (which has Task 14's targets): `make playtest SUITE=cnr_83_latejoin SHA=<full commit ID of Step 4> ARCADE_BASE=…`. Expected: `[you/<launch>] PASS spectates the running round`, one LOOK for the agent, exit 0, the maintainer's game still joined, the extra clients gone.


## In-game checks (maintainer, after Task 14)

From the spec's **In-game checks**, on the local test server:

1. `make game` with the game closed: joined within two minutes. With the game open: the message, the restart and the join. Then start the game from Steam normally: it doesn't join.
2. A conducted run with two extra clients and a question in the maintainer's client: the answer reaches the report.
3. A rejoin of an extra client and of the own client during a round: each back within three minutes with its part running; the round survives.
4. Ctrl-C mid-run, and separately `kill -9` of the conductor's main process: extra clients stop, the maintainer's game keeps running with its part stopped and cleanup run, no join later, an `interrupted` report.
5. A rejoin while the previous launcher port is still blocked: joined within three minutes.
6. Task 15's suite, and #110's gap suite on its branch, pass or fail with lines naming the role.

Engine assumptions to confirm during these runs (spec, **Engine assumptions to check**): `-arcadeLaunch` reaching `Engine.getStartingArgs()` through Steam and `beammp-steam`; the early part start before the first server event; `h.input` behaving like the key; tracked screenshots in a background window; `BindsTo=` and `ExecStopPost=` on transient user services; `Launcher.log` restarting at each launcher start; the maintainer's frame rate with two extras.
