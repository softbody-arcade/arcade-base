# Multi-client Playtests Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One command stages the local test server, starts the maintainer's game and up to two extra guest clients, runs each client's part of a suite inside that client, carries out the suite's requests and signals between clients, and reports one merged result; another command just starts and joins the maintainer's game (cops-and-robbers#137).

**Architecture:** Game side: today's runner gains roles, outcomes, timestamps and multi-client helpers; a client kit (startup script and extension) validates the join request, joins only on the conductor's go, starts the client's part and talks to the conductor through small JSON files in `settings/arcade-playtest/`. PC side: a bash client manager creates, isolates, starts and stops clients; a LuaJIT conductor runs as a transient user service with a recovery action, takes the lock, stages, starts clients, checks launcher and server ownership, issues gos and heartbeats, answers requests, relays signals and the store, and merges results; a bash `run` entry script validates inputs and starts the service.

**Tech Stack:** LuaJIT (game and PC), bash 4.4+, jq, util-linux (`unshare`, `flock`, `findmnt`), iproute2 `ss`, coreutils `stat`/`find`, systemd user services, BeamMP client mod `MPCoreNetwork`, BeamNG GE Lua.

**Spec:** [docs/superpowers/specs/2026-11-29-multi-client-playtests-design.md](../specs/2026-11-29-multi-client-playtests-design.md) (approved at 8692de6). Tickets: arcade-base#43, cops-and-robbers#137.

**Repos and branches:** Tasks 1 to 13 are in arcade-base on `feature/multi-client-playtests` (PR #59). Tasks 14 and 15 are in cops-and-robbers on a branch from `gh issue develop 137 --name feature/multi-client-playtests --base develop`, PR into `develop` with `Fixes #137`. #110's gap suite moves onto this tooling in #110's own work, not in this plan.

## Global Constraints

- Follow each repo's `AGENTS.md`. No source comments unless the maintainer asks.
- Game-side Lua passes `luajit -bl <file> >/dev/null`. Every new test is added to arcade-base's `make playtest-check` (Makefile lines 31 to 37); finish each arcade-base task with `make test` and `make privacy`, each cops-and-robbers task with `make test` and `make privacy`.
- The only server address is exactly `127.0.0.1`. No hostnames, no other loopback forms.
- Ports: own client launcher `4444` (second port `4445`), MCP `29292`. Extra client `k` (1 or 2): launcher `4444 + 2k` (second port `4445 + 2k`), MCP `29400 + 20(k − 1)`. At most two extra clients (`ARCADE_PLAYTEST_MAX_EXTRA=2`).
- Extra client folders: `${ARCADE_CLIENTS_HOME:-~/.local/share/BeamNG-arcade}/<name>/current` and `…/<name>/launcher`; names `slot1`, `slot2`. Own user folder: `${ARCADE_OWN_USER:-~/.local/share/BeamNG/BeamNG.drive/current}`, overridable for tests only; the namespace check always uses the production path from `/etc/passwd` (Task 8).
- Timeouts: conducted step default 120 s, ask 300 s, request 240 s; go valid 15 s; lease 10 s (heartbeat every 1 s); launcher retry 180 s; account login wait 30 s; own request expiry 120 s; overall run deadline = sum of the suite's step timeouts + 600 s.
- Log tags: `arcade-kit` (client kit), `arcade-pump` (pump), `arcade-playtest` (runner, as today).
- Commands are run with argument vectors (`exec`/`"$@"` in bash, `io.popen` only with arguments quoted by one shared function in Lua, Task 10); no value is pasted into a shell string unquoted.
- Write for a public repo: no home paths other than `~`, no IP other than `127.0.0.1`.

### Shared file protocol (`settings/arcade-playtest/` in each client's user folder)

All JSON. The conductor writes `join.json` and `mailbox.json` (atomically: write `<name>.tmp`, then rename); the kit writes `status.json`, `outcome.json`, appends lines to `requests.jsonl`, and the runner appends to `<suite>.lines.jsonl` next to today's `<suite>.txt`.

- `join.json`: `{run, role, launch, launcherPort, serverPort, suite (string|null), invocation (string|null), late (bool), start ("synced"|<extension name>), resumeAt (string|null), expires (unix seconds, 0 = run-bound), once (bool), name}`.
- `mailbox.json`: `{run, launch, heartbeat (unix seconds), go ({attempt, until}|null), joinNow (bool), startNow (bool), over (bool), signals ({<role>: {<name>: true}}), store (object), requests ({<id>: {state: "done"|"failed", error}})}`.
- `status.json`: `{run, launch, attempt, phase, name, session (bool), server ("127.0.0.1:<port>"|null), part ("none"|"waiting"|"running"|"done"), ready (bool), at}`. Phases: `idle`, `refused`, `waitLauncher`, `login`, `waitGo`, `joining`, `joined`, `failed`, `lost`.
- `requests.jsonl`: one object per line, `{id, kind, at, …}` with `kind` `leave`/`join`/`rejoin` (+ `role`, `opts`), `signal` (+ `name`), `store` (+ `key`, `value`).
- `outcome.json`: `{run, launch, invocation, outcome: "completed"|"stopped", reason}`.
- `<suite>.lines.jsonl`: `{at (unix seconds with milliseconds), kind ("pass"|"fail"|"skip"|"note"|"look"|"summary"), name, detail, shot}` per runner line.

### Client manager CLI (`probes/playtest/clients`)

`ports <k>`, `create <name> <k>`, `check <name>`, `start <name> --slot <k> --launch <id> --unit-prefix <p> [--bind-to <unit>]`, `stop <name> --unit-prefix <p>`, `stop-all`, `own-start --launch <id>`, `own-stop`, `own-check`. Exit 1 with a message on stderr on any refusal. Tasks 7 to 9 define each.

## Review Focus

1. **Steam doesn't start the game within 60 s**: `own-start` exits 1 naming what it waited for. Test in Task 9.
2. **A stale launcher or game holds an extra client's ports**: `start` refuses and names the port and its process. Test in Task 8.
3. **A half-made extra client folder** (missing `settings/`, `launcher/` or the marker): `create` repairs it; `start` refuses a folder without the marker. Test in Task 7.
4. **The test server isn't running, or its listener isn't the staged service's**: the run stops before any client starts. Test in Task 11.
5. **The suite name is invalid, or the suite or its `.clients.json` is missing from the kept snapshot**: the run fails before any client starts, without touching the maintainer's game. Test in Task 12.

---

### Task 1: Runner outcomes, timestamps, context and conducted options

**Files:**
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/runner.lua`, `probes/playtest/client/lua/ge/extensions/arcadePlaytest.lua`
- Test: `probes/playtest/tests/runner_test.lua`, `probes/playtest/tests/extension_test.lua`

**Interfaces:**
- Produces in the runner:
  - `r.outcome` after a run ends: `"completed"` when `advance()` ran past the last step by itself and cleanup finished without error, else `"stopped"`; `r.stopReason` (`"stop"`, `"error"`, a string given to `r:stop(reason)`).
  - `env.now()` (optional): when present, each `env.line` call receives a second argument `{at=env.now(), kind=…, name=…, detail=…}`.
  - `env.context(ctx, api)` (optional), called once in `r:start` after `ctx` is built, with `api = {result=function(kind, name, detail)}`.
  - `r:start(suite, steps, opts)`: `opts.from` (a step name: steps before it are skipped without lines; unknown name → FAIL `resume: no step <name>` and the run ends `stopped`); `opts.defaults = {step=number, ask=number}` fills missing timeouts.
- Produces in the extension:
  - `M.run(name, opts) -> started:boolean, err:string|nil`; `opts = {invocation, role, from, defaults}`; without `opts` behaviour and files are exactly today's;
  - with `opts.invocation`: the results file's first line ends with ` invocation <id>`, every line is also appended to `settings/arcade-playtest/<name>.lines.jsonl`, and at the end `settings/arcade-playtest/outcome.json` gets `{invocation, outcome, reason}` (Task 6 adds `run` and `launch`);
  - `M.onExtensionUnloaded` ends a running suite with reason `"unloaded"`.

- [ ] **Step 1: Extend `runner_test.lua`**: a suite that reaches its end → `outcome == "completed"`; `r:stop("lease")` mid-run → `"stopped"`, `stopReason == "lease"`; a stop before the first check → `"stopped"`; a cleanup that errors → `"stopped"`; with `env.now` returning 12.5, the second `line` argument is `{at=12.5, kind="pass", name="one", …}`; `env.context` is called once with `ctx` and `api`, and `api.result("fail","x")` counts a fail; `opts.from="second"` skips the first step without lines; `opts.from="nope"` ends `stopped` with the FAIL line; `opts.defaults={step=120, ask=300}` sets 120 on a plain step without timeout and 300 on an ask; the existing assertions stay unchanged.
- [ ] **Step 2: Extend `extension_test.lua`**: `run('demo', {invocation='i1'})` returns `true`, the first line ends `invocation i1`, `demo.lines.jsonl` gets one JSON line per result, and `outcome.json` says `completed`; `run('missing', {invocation='i2'})` returns `false, <err>` and leaves an existing results file untouched; unloading mid-run writes `stopped` with reason `unloaded`; `run('demo')` without opts writes no `.lines.jsonl` and no `outcome.json`.
- [ ] **Step 3: Run** `luajit probes/playtest/tests/runner_test.lua && luajit probes/playtest/tests/extension_test.lua`. Expected: the new assertions fail.
- [ ] **Step 4: Implement** the runner and extension changes.
- [ ] **Step 5: Run** `make test`. Expected: pass, `app_test.sh` included.
- [ ] **Step 6: Commit** `Playtest: runner outcomes, timestamps and conducted options`.

### Task 2: Join request validation

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/joinkit.lua`
- Test: `probes/playtest/tests/joinkit_test.lua`; `Makefile`

**Interfaces:**
- Produces module `arcadePlaytest/joinkit`:
  - `validate(req, ctx) -> ok, reason` with `ctx = {now, args (array from Engine.getStartingArgs()), launcherIp, launcherPort}`; reasons in check order: `no request`, `malformed request`, `expired`, `launch mismatch` (no `-arcadeLaunch` or a different value), `mcpremote`, `launcherIp` (set and not exactly `127.0.0.1`), `launcherPort` (an unset setting means 4444; must equal `req.launcherPort`), `server address` (the kit only ever joins `127.0.0.1`; a request field `serverIp`, if present, must be exactly that);
  - `argValue(args, flag) -> string|nil`.

- [ ] **Step 1: Write the test** with a valid base request and ctx (`args = {'-nosteam','-arcadeLaunch','L1'}`), one case per reason, plus: `expires = 0` never expires; `expires = now + 1` valid; `serverIp` values `'localhost'`, `'127.0.0.2'`, `'127.example'`, `'::1'` refused; `launcherPort` unset with request 4444 valid and with 4446 refused.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/joinkit_test.lua`. Expected: module not found.
- [ ] **Step 3: Implement** `joinkit.lua`.
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: validate join requests`.

### Task 3: Mailbox, go, lease and the requests file

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/mailbox.lua`
- Test: `probes/playtest/tests/mailbox_test.lua`; `Makefile`

**Interfaces:**
- Produces `require('arcadePlaytest/mailbox').new(fs, ident)` with `fs = {read=function(path)->string|nil, write=function(path, text), now=function()->number}`, `ident = {run, launch}`:
  - `:poll()` reads `settings/arcade-playtest/mailbox.json` (at most every 0.5 s of `now`), ignoring a mailbox whose `run` or `launch` differs;
  - `:leaseOk() -> boolean`: a mailbox has been read and its `heartbeat` is less than 10 s old;
  - `:goFor(attempt) -> boolean`: `go.attempt == attempt` and `now < go.until` and `leaseOk()`;
  - `:joinNow()`, `:startNow()`, `:over() -> boolean`;
  - `:signaled(role, name) -> boolean`, `:store() -> table`, `:requestState(id) -> nil|{state, error}`;
  - `:append(entry)`: appends one JSON line with a fresh `id` (`<launch>-<counter>`) and `at` to `requests.jsonl` and returns the `id`;
  - `:writeStatus(fields)`, `:writeOutcome(fields)`: write `status.json` / `outcome.json` with `run` and `launch` added.

- [ ] **Step 1: Write the test** with an in-memory `fs`: a mailbox for another run or launch is ignored; `leaseOk` true at heartbeat age 9 s and false at 10 s; `goFor(1)` true for a matching unexpired go, false for attempt 2, after `until`, or with an old heartbeat; `append` twice produces two lines with ids `L1-1`, `L1-2`; `poll` called twice within 0.5 s reads once; `writeStatus({phase='joined'})` includes `run` and `launch`.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/mailbox_test.lua`. Expected: module not found.
- [ ] **Step 3: Implement** `mailbox.lua` (JSON with the game's `jsonEncode`/`jsonDecode`, injected through `fs` as `encode`/`decode` for tests).
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: client mailbox, go and lease`.

### Task 4: Multi-client suite helpers

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/multi.lua`
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/runner.lua` (`M.helpers` gains the helpers below through `multi.install(helpers)`)
- Test: `probes/playtest/tests/multi_test.lua`; `Makefile`

**Interfaces:**
- Consumes: Task 1 `env.context`, `api.result`; Task 3 mailbox.
- Produces:
  - `multi.context(mailbox, info)` with `info = {run, role, own}` → a function for `env.context(ctx, api)` that adds: `ctx.run` (string), `ctx.role` (string), `ctx.isOwn` (boolean), `ctx.request(kind, role, opts) -> id` (refuses an unknown `kind`), `ctx.signal(name)`, `ctx.store.get(key)`, `ctx.store.set(key, value)` (set is appended as a `store` request and also kept locally until the mailbox reflects it);
  - helpers: `h.on(role, step)` (a step whose `enter`/`poll` run only when `ctx.role == role`, otherwise it passes at once without lines); `h.request(name, kind, role, opts, timeout)` (default 240 s; `poll` returns true on `done`, raises the error on `failed`); `h.waitFor(name, role, signal, timeout)` (true once `mailbox:signaled(role, signal)`); `h.ask` in a part whose `ctx.isOwn` is false fails at `enter` with `no person at this client`;
  - `multi.required(steps, role, lines) -> missing:array`: names in `steps.required[role]` without a `pass` or `fail` line.

- [ ] **Step 1: Write the test** with a fake mailbox and the real runner: `h.on('second', step)` runs only in a run with role `second` and leaves no line elsewhere; `h.request('rj','rejoin','second')` appends `{kind='rejoin', role='second'}` and passes when the fake mailbox reports `done`, fails with the error on `failed`, and times out at 240 s; `h.waitFor('w','second','seated')` passes once `signals.second.seated` appears; `ctx.store.set('k', 1)` appends a store entry and `get('k')` returns 1; an ask in a non-own part fails with `no person at this client`; `required` reports `check 2` when only a note exists for it.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/multi_test.lua`. Expected: fail.
- [ ] **Step 3: Implement** `multi.lua` and the helper installation.
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: roles, requests, signals and the store for suites`.

### Task 5: Input and screenshot checks

**Files:**
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/multi.lua`
- Test: extend `probes/playtest/tests/multi_test.lua`

**Interfaces:**
- Produces:
  - `h.input(name, action)`: a step that triggers the input action `action` the way a key press does, through the game's action definitions (find how `core_input_actions` and the action `onDown` handlers are reached; `switch_next_vehicle` is handled in `lua/ge/extensions/core/vehicles.lua`), and fails with `blocked: <action>` when `core_input_actionFilter.isActionBlocked(action)` is true;
  - `h.look(name, question)`: a step that takes a screenshot into `screenshots/arcade-playtest/<run>/<role>-<name>` with `createScreenshotTracked` (`lua/ge/screenshot.lua` around line 1352), polls `getScreenshotCompletion(id)` until it reports success (then a `look` line with `shot` set to the path relative to the user folder) or failure (a FAIL), with a 15 s limit. The run ID comes from `ctx.run` (Task 4).

- [ ] **Step 1: Extend the test** with stubs: `h.input` on an unblocked action calls the stub action handler once; on a blocked action it fails with `blocked: switch_next_vehicle`; `h.look` stays pending while the stubbed completion reports pending, writes one `look` line with the expected relative path on success, and a FAIL on failure or after 15 s.
- [ ] **Step 2: Run** the test. Expected: fail.
- [ ] **Step 3: Implement.** Confirm the input path against the game Lua before writing it, and note in the commit message which function triggers the action.
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: input actions and screenshot checks in suites`.

### Task 6: The client kit, the pump and the installer

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytestKit.lua`, `probes/playtest/client/lua/ge/extensions/arcadePlaytestPump.lua`, `probes/playtest/client/scripts/arcadePlaytest/modScript.lua`
- Modify: `probes/playtest/install.sh` (`valid()` and `paths`: the two extensions, `arcadePlaytest/joinkit.lua`, `arcadePlaytest/mailbox.lua`, `arcadePlaytest/multi.lua`, `scripts/arcadePlaytest/modScript.lua`)
- Test: `probes/playtest/tests/kit_test.lua`, `probes/playtest/tests/pump_test.lua`; extend `probes/playtest/tests/install_test.sh`; `Makefile`

**Interfaces:**
- Consumes: Tasks 1 to 5.
- `modScript.lua`: loads `arcadePlaytestKit` with unload mode `manual`.
- `arcadePlaytestPump`: `M.arm(port)`, `M.disarm()`, `M.onUpdate(…)`. Calls BeamMP's original `mcp_server.onUpdate` (the upvalue `extensions_mcp_server_onUpdate` of the global `extensions_mcp_server_onUpdate_overwrite`, as in the maintainer's `cnrMcpPump.lua`) only when armed, `MPCoreNetwork.isMPSession()` and `getCurrentServer()` is exactly `127.0.0.1` with the armed port.
- `arcadePlaytestKit` behaviour (an `onUpdate` state machine, phases from the header):
  1. Read `join.json`; `joinkit.validate` with `Engine.getStartingArgs()`, `os.time()`, `settings.getValue('launcherIp')`, `settings.getValue('launcherPort')`. Failure → phase `refused`, log the reason, nothing else.
  2. `waitLauncher`: until `MPCoreNetwork.isLauncherConnected()`, call `connectToLauncher(true)` every 5 s, up to 180 s, then `failed`.
  3. `login`: a request whose `role` is played by a guest (the kit knows from `join.json`: own → account, extra → guest) calls `MPCoreNetwork.login()` once when `getAuthResult()` lacks `success == true` and `Auth == 1`; an account client waits up to 30 s for its saved-key login and never calls `login()`; then `failed`.
  4. `waitGo`: attempt counter starts at 1; a late role waits for `mailbox:joinNow()` first; then waits for `mailbox:goFor(attempt)`.
  5. `joining`: `connectToServer('127.0.0.1', serverPort, name, true)`, arm the pump with `serverPort`, delete `join.json` when `once`; phase `joined` when `isMPSession()` and the current server matches.
  6. Part start: when `suite` is set, `arcadePlaytest.run(suite, {invocation, role, from=resumeAt, defaults={step=120, ask=300}})` with `env.context` from `multi.context(mailbox, {run, role, own = (the request's role is the own role, known from the request field `once`)})`, at the role's start point: `"synced"` → when `mailbox:startNow()`; an extension name → when `extensions.isExtensionLoaded(name)`; `ready = true` in the status once the first step has run.
  7. Lease: from `waitGo` on, when `mailbox:leaseOk()` turns false, or `mailbox:over()`, stop the part with reason `lease` or `over` (cleanup runs), phase `lost` (on lease) and no further join.
  8. Status: write `status.json` on every phase or part change; `outcome.json` gets `run` and `launch` added; log stages under `arcade-kit`, including one line `launch <id>` at start.

- [ ] **Step 1: Write `pump_test.lua`** (armed/unarmed, wrong port, wrong address `127.0.0.2`, no session → no call; matching → one call per update).
- [ ] **Step 2: Write `kit_test.lua`** with stubs for `jsonReadFile`/`readFile`/`writeFile`, `FS:removeFile`, `Engine.getStartingArgs`, `settings.getValue`, `os.time`, `MPCoreNetwork`, `extensions`, `arcadePlaytest` and a fake clock: no request → `idle` and no `MPCoreNetwork` call; `-mcpremote` → `refused`, pump never armed; guest flow → `connectToLauncher` at 5 s intervals, one `login()`, no join without a go, no join with an expired go or one for attempt 2 or another launch, join within a valid go, pump armed with the server port, `joined` only when the session matches; account flow → `login()` never called, `failed` after 30 s without auth; launcher never connecting → `failed` at 180 s; late role → no join before `joinNow`; `start="synced"` → `arcadePlaytest.run` only after `startNow`; `start="copsAndRobbers"` → run as soon as the stub reports it loaded, before `joined`; heartbeat ageing past 10 s during a part → part stopped with reason `lease`, phase `lost`; `once` → `join.json` removed after connecting.
- [ ] **Step 3: Extend `install_test.sh`**: the new files are installed and recorded, removed with `--remove` (including the empty `scripts/arcadePlaytest`), and a foreign `scripts/arcadePlaytest/modScript.lua` makes the install refuse.
- [ ] **Step 4: Run** the three tests. Expected: fail.
- [ ] **Step 5: Implement** the pump, the kit, `modScript.lua` and the installer changes.
- [ ] **Step 6: Run** `make test`. Expected: pass.
- [ ] **Step 7: Commit** `Playtest: client kit that joins on the conductor's go`.

### Task 7: Client manager: ports, folders and isolation

**Files:**
- Create: `probes/playtest/clients`, `probes/playtest/lib/clients-common.sh`
- Test: `probes/playtest/tests/clients_test.sh`; `Makefile` (`bash -n` of both scripts and the test)

**Interfaces:**
- `clients ports <k>` → `launcher=<n> second=<n+1> mcp=<m>`.
- `clients create <name> <k>`: makes `<root>/{current/settings,launcher}`; writes `launcher/Launcher.cfg` (`Port`, `Build: "Default"`, `CachingDirectory: "./Resources"`); seeds `current/settings/` from the other slot's `settings/` (without `cloud/` and `arcade-playtest/`) when it exists, else prints that the first start shows the intro; merges with jq: `launcherPort`, `enableMcp: true`, `GraphicDisplayModes: "Window"`, `GraphicDisplayResolutions: "1280 720"`, `GraphicOverallQuality`/`GraphicMeshQuality`/`GraphicLightingQuality`/`GraphicShadowsQuality`/`GraphicTerrainQuality`/`GraphicTextureQuality: "Lowest"`, `GraphicAntialias: 0`, `fpsLimitBackgroundEnabled: true`, `fpsLimitBackground: 20`, deletes `launcherIp`; writes `current/settings/beammp/config.json` `{"tos": true}`; writes the marker `current/.arcade-client` with `<name>`. Repeating it repairs a half-made folder. Every write goes through `check_destination`.
- `clients check <name>` → `ok` or the offending path; it runs `check_tree`.
- `clients-common.sh`:
  - `check_destination <path>`: no symlink component; resolved path outside the own `BeamNG.drive` folder (`$ARCADE_OWN_USER/..`); its and its parent's `stat -c %d:%i` differ from every directory under the own `BeamNG.drive` folder;
  - `check_tree <root>`: `find <root> -type l` empty; `find <root> -type f -links +1` empty; `findmnt -rn -o TARGET` lists nothing under `<root>`; `Launcher.cfg`'s `CachingDirectory` is exactly `./Resources`.

- [ ] **Step 1: Write the test** with a temp `HOME`, `ARCADE_OWN_USER=$tmp/own/BeamNG.drive/current` holding `settings/` and a sentinel `mods/multiplayer/sentinel.zip` with known contents, `ARCADE_CLIENTS_HOME=$tmp/arcade`: port lines for 1 and 2, refusal for 3, non-overlapping MCP ranges `[29292,29311]`, `[29400,29419]`, `[29420,29439]`; `create slot1 1` writes the values (jq), removes a seeded `launcherIp`, writes the marker; `create slot2 2` copies `slot1`'s other keys and keeps its own `launcherPort`; deleting `slot2`'s marker, `launcher/` or `settings/` and running `create` again repairs it (Review Focus 3); `check` refuses, naming the path, for: a symlink anywhere in the tree, a hard link of a regular file (`ln` a file inside the tree to one outside), a `findmnt` PATH stub listing a mount under the tree, `CachingDirectory` set to `/tmp/x`; `ARCADE_CLIENTS_HOME` inside the own folder → `create` exits 1 before writing; after every refusal the sentinel's contents are unchanged.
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
- `clients start <name> --slot <k> --launch <id> --unit-prefix <p> [--bind-to <unit>]`:
  1. `check_tree`; refuse without the marker;
  2. refuse when the launcher port, the second port or any port of the MCP range has a listener (`ss -ltnpH`), naming port and process (Review Focus 2);
  3. start `<p>-<name>-launcher` with `systemd-run --user --collect --unit=… [-p BindsTo=<unit> -p After=<unit>] <clients-ns.sh> launcher <root> <launcher port>`;
  4. wait up to 90 s until the core port's listener belongs to that unit's main process or its child (`systemctl --user show -p MainPID`, `/proc/<pid>/task/*/children`), else stop the unit and exit 1;
  5. start `<p>-<name>-game` the same way with `--setenv` for `DISPLAY`, `WAYLAND_DISPLAY`, `XDG_SESSION_TYPE`, running `<clients-ns.sh> game <root> <mcp port> <launch>`;
  6. print `launcher_pid=<pid> game_unit=<unit>`.
- `clients stop <name> --unit-prefix <p>`: stops both units; succeeds when they're gone. `clients stop-all`: stops every unit matching `arcade-*-slot*-*`.
- `clients-ns.sh <mode> <root> <port> [launch]`: `unshare --user --map-root-user --mount --propagation private`, `mount --bind <root>/current <production path>` (the production path is `<home from getent passwd $(id -u)>/.local/share/BeamNG/BeamNG.drive/current`, never `ARCADE_OWN_USER`), then a nested `unshare --user --map-user=<uid> --map-group=<gid>`; inside, require `<production path>/.arcade-client` to contain the client's name, else exit 1 before running anything; `launcher` mode runs `beammp-launcher --port <port> --no-launch --no-update` with `BEAMMP_DIR=<root>/launcher`; `game` mode runs `<game dir>/BinLinux/BeamNG.drive.x64 -nosteam -mcpport <port> -arcadeLaunch <launch>`. Overridable for tests: `ARCADE_UNSHARE`, `ARCADE_MOUNT`, `ARCADE_LAUNCHER`, `ARCADE_GAME` (commands), `BEAMNG_GAME_DIR`.

- [ ] **Step 1: Extend `clients_test.sh`** with a stateful `ss` stub (reads listener lines from a file the test edits), recording stubs for `systemd-run` and `systemctl`: a successful `start` records the launcher unit with `BindsTo`, waits until the test adds a 4446 listener owned by the stub unit's pid, then records the game unit with the three `--setenv`; a 4446 listener owned by another pid before start → exit 1 naming `4446` and the process, no `systemd-run`; a core listener that never belongs to the unit → launcher unit stopped, exit 1, no game unit; `stop` records `systemctl --user stop` for both units.
- [ ] **Step 2: Write `clients_ns_test.sh`**, always runnable: with `ARCADE_UNSHARE` a pass-through stub and `ARCADE_MOUNT` a stub that fails, `clients-ns.sh launcher` exits 1 and the `ARCADE_LAUNCHER` stub never runs; with the mount stub succeeding but the marker missing at the production path (point `HOME` resolution at a temp passwd entry through `ARCADE_PASSWD_HOME` for the test), exit 1 and the stub never runs. When `unshare --user --map-root-user true` works, an extra case with real `unshare` and `mount` shows the client's files at the production path and not the sentinel; otherwise it prints `SKIP real namespace`.
- [ ] **Step 3: Run** both tests. Expected: fail.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** `make test`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: start extra clients in their own namespace`.

### Task 9: Client manager: the own client

**Files:**
- Modify: `probes/playtest/clients`, `probes/playtest/lib/clients-common.sh`
- Test: extend `probes/playtest/tests/clients_test.sh`

**Interfaces:**
- `clients own-check`: reads only; refuses (naming the setting) unless the own folder and its `settings/` exist, `launcherPort` is absent or 4444, `launcherIp` absent or `127.0.0.1`, and `enableMcp` is true.
- `clients own-stop`: ends every `BeamNG.drive.x64` process whose command line lacks `-nosteam` (SIGTERM, 20 s, SIGKILL), then waits up to 10 s for no listener on 4444. The signal function is `arcade_signal <sig> <pid>` in `clients-common.sh`, which tests override.
- `clients own-start --launch <id>`: `own-check`; if a game runs, prints `Closing the running game to restart it for the playtest.` and runs `own-stop`; refuses when 4444 or 4445 has a listener; records the size of `~/.local/share/BeamMP-Launcher/Launcher.log` (or 0); runs `steam -applaunch 284160 -arcadeLaunch <id>`; waits up to 60 s for a game process with `-arcadeLaunch <id>` in its command line, else exits 1 with `The game did not start through Steam within 60 seconds.` (Review Focus 1); then up to 90 s until the 4444 listener's process has the same parent as the game, and the game has an established connection to 4444 whose peer is that process; else `own-stop` and exit 1; prints `game_pid=<pid> launcher_pid=<pid> launcher_log_offset=<n>`. Timeouts overridable with `ARCADE_OWN_TIMEOUT` (tests only).

- [ ] **Step 1: Extend the test** with stubs for `steam`, `pgrep`, `ps`, the stateful `ss`, and `arcade_signal` recording: each `own-check` refusal (missing `settings/`, `launcherPort: 4446`, `launcherIp: "192.0.2.1"`, `enableMcp: false`) with the settings file's checksum unchanged and no `steam` call; a running own game → the message and a recorded SIGTERM for its pid, while a `-nosteam` game is never signalled; a 4445 listener before start → exit 1; `steam` starting nothing → the 60-second message; a 4444 listener of a process with another parent → `own-stop` and exit 1; a matching launcher and connection → the `game_pid=` line.
- [ ] **Step 2: Run** the test. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: start the maintainer's game through Steam`.

### Task 10: Conductor foundations: JSON, commands, state, own-folder files

**Files:**
- Create: `probes/playtest/conductor/json.lua`, `probes/playtest/conductor/sys.lua`, `probes/playtest/conductor/state.lua`, `probes/playtest/conductor/files.lua`
- Test: `probes/playtest/tests/conductor_base_test.lua`; `Makefile`

**Interfaces:**
- `json.encode(v)`, `json.decode(s) -> v|nil, err` (`json.null` for null).
- `sys.quote(s)` (POSIX single-quote quoting), `sys.run(argv) -> ok, stdout, code` (runs `table.concat(map(quote, argv), ' ')` through `io.popen`, the only place a shell string is built), `sys.now()` (seconds with milliseconds via LuaJIT `ffi` `clock_gettime`), `sys.sleep(s)`.
- `state.new(path)`: `:record(kind, value)` appends and flushes (kinds `run`, `unit`, `file`, `client`), `:read() -> table`, `:finish()` marks a normal end; the file lives in `${XDG_RUNTIME_DIR}/arcade-playtest/<run>.state`.
- `files.prepareOwn(ownRoot, run, suite) -> ok, err`: checks `settings/arcade-playtest/` (real directory, no symlink on the way) and each final destination (`join.json`, `mailbox.json`, `status.json`, `requests.jsonl`, `outcome.json`, `<suite>.txt`, `<suite>.lines.jsonl`): absent, or a regular file with one hard link; then creates them empty and creates `screenshots/arcade-playtest/<run>/`. `files.writeAtomic(path, text)`, `files.readLines(path, fromLine) -> lines, nextLine`.

- [ ] **Step 1: Write the test**: JSON round trip with escapes and `\u` codes; `sys.run({'printf', '%s', "a b'$(x)"})` returns exactly `a b'$(x)`; `state` survives a reopen and `:finish()` is readable; `prepareOwn` refuses a symlinked `settings/arcade-playtest`, a hard-linked `mailbox.json`, a `status.json` that is a symlink, and creates all files empty otherwise; `writeAtomic` never leaves a half-written file (the `.tmp` is renamed).
- [ ] **Step 2: Run** `luajit probes/playtest/tests/conductor_base_test.lua`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: conductor foundations`.

### Task 11: Conductor: roles, ownership, gos, requests, signals and the store

**Files:**
- Create: `probes/playtest/conductor/roles.lua`, `probes/playtest/conductor/ownership.lua`, `probes/playtest/conductor/clientctl.lua`
- Test: `probes/playtest/tests/conductor_clients_test.lua`; `Makefile`

**Interfaces:**
- `roles.parse(jsonText, maxExtra) -> list|nil, err`: entries `{role, kind, late, start, name ('own' or 'slot<k>'), slot}`; exactly one own role; at most `maxExtra` extras (slot order = role-name order); `start` default `"synced"`; names `^[a-z][a-z0-9_]*$`. A missing file means `{ {role='you', kind='own', late=false, start='synced', name='own'} }`.
- `ownership.new{sys}`: `:listener(port) -> pid|nil`, `:connections(pid) -> {{localPort, peerPort, peerPid}}` (from `ss -tnpH`), `:parent(pid)`, `:serverOk(unit, port) -> bool` (the listener on `port` is the unit's `MainPID` or its descendant).
- `clientctl.new{sys, files, ownership, roles, run, serverPort, serverUnit, serverLog, suite, invocation, clientsBin}` with, per role:
  - `:start(r)`: writes `join.json` (new launch ID, `attempt` 1), starts the client (`clients own-start` / `clients start … --bind-to arcade-playtest-<run>.service`), records units and files in the state, records `launcher_pid`;
  - `:tick(now)`: rewrites every mailbox with `heartbeat = now`, the current `signals`, `store`, `requests`, `startNow` (true once all non-late roles are joined), `joinNow` per late role, `over`; reads each `status.json` and new `requests.jsonl` lines; issues a go (`{attempt, until=now+15}`) for a client in `waitGo` only when `ownership` shows its core connection leads to its launcher, its second port has no other listener, and `serverOk`; after a client is `joined`, checks the second-port listener belongs to its launcher and the game's connection leads there, else requests its leave and marks the run failed;
  - `:joined(r) -> bool`: the status shows the role's current launch, `joined`, the session on `127.0.0.1:<serverPort>`, and the server log has `<name> is now synced` after this attempt began;
  - requests: `signal` and `store` update the shared state; `leave` → `MPCoreNetwork.leaveServer` is not available from outside, so a leave stops the client's game (extra: `clients stop`; own: `clients own-stop`) and is done when the server log has `<name> Connection Terminated` after the request; `join` for a late role sets `joinNow`, and for a role whose game a `leave` stopped it starts the client again with a new launch ID (as the second half of `rejoin`); `rejoin` saves the client's `.txt`, `.lines.jsonl` and logs into the run folder, records `restarted` for the old launch, stops and starts the client with a new launch ID (`resumeAt` from `opts`), and is `done` when the new launch is joined and `ready`; a request for an undeclared role, or while one is running for that role, is `failed`; a game process gone without an outcome and without a request records `ended`.

- [ ] **Step 1: Write the test** with a fake `sys` that scripts `ss`, `systemctl`, the clients CLI and files: `parse` cases (two own roles, three extras, bad name, default start); a client in `waitGo` gets no go while its core connection leads to a foreign pid, while its second port has a foreign listener, or while the server listener isn't the unit's; with all three right it gets a go valid 15 s; a joined client whose second-port listener is foreign is left and the run marked failed; `joined` stays false with the session flag but no "synced" line, and an old attempt's line doesn't count; a `rejoin` request records `restarted`, saves files, starts a new launch with `resumeAt`, and is `done` only after "synced" and `ready`; a second request for the same role while one runs is `failed`; a signal from `second` appears in `first`'s mailbox; a store value survives the storing client's rejoin; a killed game without a request records `ended`; `startNow` becomes true only when every non-late role is joined.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/conductor_clients_test.lua`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make test`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: conductor ownership checks, gos and requests`.

### Task 12: Conductor main, report, recovery and the `run` entry

**Files:**
- Create: `probes/playtest/conductor/main.lua`, `probes/playtest/conductor/report.lua`, `probes/playtest/run`
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytestKit.lua` (status field `fps`, the game's current frame rate, refreshed every 5 s once joined), with a case in `probes/playtest/tests/kit_test.lua`
- Test: `probes/playtest/tests/conductor_main_test.lua`, `probes/playtest/tests/run_test.sh`; `Makefile`

**Interfaces:**
- `probes/playtest/run suite --suite <name> --keep <dir> --report <dir> --server-port <p> --server-unit <u> --server-log <path> --stage <command> [--stage-arg <a>]… [--sha <sha>]`, `run game --server-port … --server-unit … --server-log …`, `run stop`. Before anything: refuse a suite name not matching `^[A-Za-z0-9_]+$`, a `--sha` that isn't 40 hex characters or `v[0-9][0-9A-Za-z.+-]*`, any argument containing `$(`, a report or keep dir outside the current directory, and a `run` whose resolved path isn't `$ARCADE_BASE/probes/playtest/run`. Then `systemd-run --user --collect --pty --wait --unit=arcade-playtest-<run> -p ExecStopPost=<luajit conductor/main.lua --recover <run>> luajit conductor/main.lua <args…>`, and exit with its status.
- `main.lua` (service flow, spec **The conductor**): `flock` the machine-wide lock (`${XDG_RUNTIME_DIR}/arcade-playtest.lock`; on failure print `Another playtest run is active.` and exit 1 without writing a state file); `state:record('run', …)`; check inputs again; run the stage command with `PLAYTEST_KEEP=<keep>` (argument vector); require `<keep>/<suite>.lua` and read `<keep>/<suite>.clients.json` and `<keep>/COMMIT` (Review Focus 5); `serverOk` (Review Focus 4); `clients own-check`; `files.prepareOwn`; run `install.sh --suites <keep>` into the own folder and each extra folder; `clientctl:start` for each role; tick every 0.5 s; record the own client's frame rate from its status `fps` once all roles are joined; end per spec (all latest launches have outcomes for the invocation, the overall deadline, or a failure without way forward; for `run game`, once the own client is joined and `http://127.0.0.1:29292/mcp` answers a `run_lua` identity query, through `curl --max-time 5`); clean up: `over = true` in every mailbox, wait up to 30 s for outcomes, `clients stop` each extra, remove `join.json` and `mailbox.json` it wrote, `report:write`, `state:finish()`.
- `main.lua --recover <run>`: reads `<run>.state`; without it, does nothing; with a finished state, does nothing; else stops each recorded unit, removes each recorded file, and writes an `interrupted` report from the saved lines.
- `report.new{dir, suite, commit, roles}`: `:addLaunch(role, launch, linesJsonl, txt, outcome, logs)`, `:fps(n)`, `:write()` → `report.txt` with every line ordered by `at` and tagged `[<role>/<launch>]`, each launch's outcome, per-role and overall summaries (`PASS`, `FAIL`, `SKIP`, `LOOK`), the commit, the fps line, `For the maintainer to skim:` with each LOOK as `not reviewed`; `:exitCode() -> 0|1` per spec **Exit status**, including required checks (Task 4 `multi.required`); logs copied per launch into `logs/<role>-<launch>/` (own game log from its `launch <id>` line; own launcher log from the recorded offset; extras' whole files after their game stopped); screenshots moved from each client's `screenshots/arcade-playtest/<run>/` into `shots/` only when the resolved source is inside that folder and the destination inside `shots/`.

- [ ] **Step 1: Write `conductor_main_test.lua`** with fake clients and clock: a held lock → exit 1 and no state file, and its `--recover` changes nothing of a fake active run; an invalid suite or missing snapshot file → exit 1 before any client action; inactive server unit or foreign listener → exit 1 before any client action; a two-role run with both parts `completed` → exit 0, report lines ordered by `at` across roles; a part stopped before its first check → exit 1; a FAIL in a restarted launch → exit 1 although the new launch passed; a `restarted` launch followed by a `completed` one → exit 0; an `ended` launch → exit 1; a required check with only a note → exit 1; a `--recover` after a simulated kill stops the recorded units, removes the recorded files and writes `interrupted`; a recover after `finish()` does nothing; the report holds each launch's logs separately after a rejoin that renamed the game log; a LOOK file is moved into `shots/` and a symlink in the capture folder is refused.
- [ ] **Step 2: Write `run_test.sh`** with stubs for `systemd-run` and `luajit`: `--suite 'a b'`, `--sha main`, an argument with `$(`, and a report dir outside the cwd are each refused before `systemd-run`; a valid call passes every argument unchanged (including spaces) and sets `ExecStopPost` with `--recover`; the exit status of the stub conductor is returned.
- [ ] **Step 3: Run** both tests. Expected: fail.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** `make test`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: conductor run, report and recovery`.

### Task 13: Docs

**Files:**
- Create: `docs/multi-client-playtests.md`
- Modify: `probes/playtest/README.md`, `docs/README.md`, `docs/DEVELOPMENT.md` (prerequisites: `jq`, `flock`, `findmnt`, `ss`, `unshare` with unprivileged user namespaces, systemd user services, Steam launch options that start a BeamMP launcher on 4444)

**Content:** for a game author: what the tooling does and its safety rules; one-time setup (`clients create`); `run game` and `run suite`; the `.clients.json` declaration (`own`/`extra`, `late`, `start`), `ctx.role`, `h.on`, `h.request`, `ctx.signal`/`h.waitFor`, `ctx.store`, `h.input`, `h.look`, `steps.required`, sit-out as the suite's job, questions in the own role, default timeouts; how the report and its exit status read; what "checked by agent" means and that the agent writes the verdict after the run; the launcher facts behind the namespace and the one-minute port wait; troubleshooting by the `arcade-kit` log tag. The README keeps the single-client instructions and links the page.

- [ ] **Step 1: Write** the page and the README changes.
- [ ] **Step 2: Run** `make privacy` and, when lychee is installed, `lychee --offline --include-fragments AGENTS.md CONTRIBUTING.md README.md SECURITY.md docs`. Expected: no findings.
- [ ] **Step 3: Commit** `Docs: multi-client playtests`.

### Task 14 (cops-and-robbers): `make game`, `make playtest` and the kept snapshot

**Files:**
- Modify: `scripts/server` (with `PLAYTEST=1` and `PLAYTEST_KEEP` set: copy `$snapshot/probes/playtest/suites/*.lua` and `*.clients.json` into `$PLAYTEST_KEEP` and write the resolved commit to `$PLAYTEST_KEEP/COMMIT`; `PLAYTEST_KEEP` without `PLAYTEST=1` exits 1)
- Modify: `Makefile` (targets `game`, `game-stop`, `playtest`, `clients-stop`), `.gitignore` (`.playtest/`)
- Test: extend `tests/server_test.sh`; create `tests/playtest_targets_test.sh`, added to `make test`

**Interfaces:**
- Consumes: arcade-base `probes/playtest/run` and `clients` (Tasks 7 to 12).
- Targets (recipes reference only exported variables, quoted, never pasted values):
  - `make playtest SUITE=<name> [SHA=…] ARCADE_BASE=…` → `"$$ARCADE_BASE/probes/playtest/run" suite --suite "$$SUITE" --keep "$$RUN_DIR/suites" --report "$$RUN_DIR" --server-port "$$PORT" --server-unit cnr-testserver --server-log .testserver/server-run.out --stage ./scripts/server --stage-arg start-test [--sha "$$SHA"]`, with `PLAYTEST=1` exported, `PORT` read from `.testserver/ServerConfig.toml`, `RUN_DIR=.playtest/<suite>-<YYYYmmdd-HHMMSS>-<4 random hex>`;
  - `make game` → `run game --server-port "$$PORT" --server-unit cnr-testserver --server-log .testserver/server-run.out`;
  - `make game-stop` → `run stop`; `make clients-stop` → `"$$ARCADE_BASE/probes/playtest/clients" stop-all`;
  - each fails with the existing `ARCADE_BASE` message when it is unset.

- [ ] **Step 1: Extend `tests/server_test.sh`**: with `PLAYTEST=1 PLAYTEST_KEEP=<tmp> SHA=<commit A>` while HEAD has a different `probes/playtest/suites/x.lua` and `x.clients.json`, `<tmp>` holds commit A's versions and `COMMIT` contains A; `PLAYTEST_KEEP` alone exits 1.
- [ ] **Step 2: Write `tests/playtest_targets_test.sh`** with a stub `ARCADE_BASE` whose `run` and `clients` record their arguments: each target's argument list as above; `make playtest SUITE='a b'` and `SUITE='$(touch pwned)'` reach the stub as literal values (and no `pwned` file exists); a missing `ARCADE_BASE` fails.
- [ ] **Step 3: Run** `make test`. Expected: the new cases fail.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** `make test` and `make privacy`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: make game, make playtest and kept suites`.

### Task 15 (cops-and-robbers): late-joiner suite (#83)

**Files:**
- Create: `probes/playtest/suites/cnr_83_latejoin.lua`, `probes/playtest/suites/cnr_83_latejoin.clients.json`
- Modify: `tests/playtest_suites_test.lua`

**Declaration:** `{"you": {"kind": "own", "late": true, "start": "copsAndRobbers"}, "runner": "extra", "cop": "extra"}`. `steps.required = {you = {'spectates the running round'}}`.

**Steps:**
1. `h.on('runner', …)`: open the host panel and subscribe to `cnr_panelState` the way `cnr_lib.lua`'s panel helpers do (read around lines 643 and 692), start a **normal** round with `runner` as runner and `cop` as cop through the panel's `command` actions (`cnr_110_gaps.lua` lines 32 to 34 and 750 show the commands), wait until `cnr_panelState` reports the round running, then `ctx.signal('round-running')`.
2. `h.on('you', h.waitFor('round running', 'runner', 'round-running', 300))`, then `h.request('join you', 'join', 'you')` issued from the `runner` part after its signal.
3. `h.on('you', …)`: first step (the role starts at `copsAndRobbers`): listen to `cnr_spectate` and record the first one with its game time.
4. `h.on('you', …)`: check `spectates the running round`: a `cnr_spectate` arrived within 60 s of the join and the client has no own round car (read `client/lua/ge/extensions/copsAndRobbers/spectator.lua` for what spectating sets).
5. `h.on('you', h.look('spectator view', 'Does the late joiner see the running round from the spectator camera?'))`.
6. Cleanup in the `runner` part: end the round with the same panel command `cnr_lib.lua` uses.

- [ ] **Step 1: Extend `tests/playtest_suites_test.lua`** to load every suite with a `.clients.json` through `roles.parse` rules (one own role, valid names) and, for `cnr_83_latejoin`, run its `runner` and `you` parts against stubbed events: a `cnr_spectate` before the check passes it; no `cnr_spectate` fails it; the declaration-only case alone is not enough. Run `make test`. Expected: fail.
- [ ] **Step 2: Write** the suite and its declaration.
- [ ] **Step 3: Run** `make test` and `luajit -bl probes/playtest/suites/cnr_83_latejoin.lua >/dev/null`. Expected: pass.
- [ ] **Step 4: Verify in game (maintainer, watched):** `make playtest SUITE=cnr_83_latejoin ARCADE_BASE=…`. Expected: `[you/<launch>] PASS spectates the running round`, one LOOK for the agent, exit 0, the maintainer's game still on the server, the extra clients gone.
- [ ] **Step 5: Commit** `Playtest: late joiner suite for #83`.

## In-game checks (maintainer, after Task 14)

From the spec's **In-game checks**, on the local test server:

1. `make game` with the game closed: joined within two minutes. With the game open: the message, the restart and the join. Then start the game from Steam normally: it doesn't join.
2. A conducted run with two extra clients and a question in the maintainer's client: the answer reaches the report.
3. A rejoin of an extra client and of the own client during a round: each back within three minutes with its part running; the round survives.
4. Ctrl-C mid-run, and separately `kill -9` of the conductor's main process: the extra clients stop, the maintainer's game keeps running with its part stopped and its cleanup run, no join later, an `interrupted` report.
5. A rejoin while the previous launcher port is still blocked: joined within three minutes.
6. Task 15's suite, and #110's gap suite on its branch, pass or fail with lines naming the role.

Engine assumptions to confirm during these runs (spec, **Engine assumptions to check**): `-arcadeLaunch` reaching `Engine.getStartingArgs()` through Steam and `beammp-steam`; the early part start before the first server event; `h.input` behaving like the key; tracked screenshots in a background window; `BindsTo=` and `ExecStopPost=` on transient user services; `Launcher.log` restarting at each launcher start; the maintainer's frame rate with two extras.
