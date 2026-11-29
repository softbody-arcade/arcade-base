# Multi-client Playtests Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One command stages the local test server, starts the maintainer's game and up to two extra guest clients on the same machine, joins them all, and runs a suite that drives every client and reports one result; a second command just starts and joins the maintainer's game (cops-and-robbers#137).

**Architecture:** Game-side Lua in each client (a join kit with an event recorder and the MCP pump) is installed by the existing playtest installer. A bash client manager creates, isolates, starts and stops clients (extra clients in a user and mount namespace, the own client through Steam). A LuaJIT conductor on the PC runs today's `runner.lua` with a host `env`, drives every client over MCP (curl), and writes the report; a bash `run` script takes the machine-wide lock, stages through the game's command and starts the conductor as a transient user service.

**Tech Stack:** LuaJIT (game side and host side), bash 4.4+, jq, curl, util-linux (`unshare`, `flock`, `findmnt`), coreutils `stat`, systemd user services, BeamNG's MCP server, BeamMP client mod `MPCoreNetwork`.

**Spec:** [docs/superpowers/specs/2026-11-29-multi-client-playtests-design.md](../specs/2026-11-29-multi-client-playtests-design.md). Tickets: arcade-base#43, cops-and-robbers#137.

**Repos and branches:** Tasks 1 to 14 are in arcade-base on `feature/multi-client-playtests` (PR #59). Tasks 15 to 17 are in cops-and-robbers on a branch made with `gh issue develop 137 --name feature/multi-client-playtests --base develop`, PR into `develop` with `Fixes #137`; they use the arcade-base checkout through `ARCADE_BASE`, as `make start-test PLAYTEST=1` does today.

## Global Constraints

- Follow each repo's `AGENTS.md` (arcade-base's own, and cops-and-robbers' `base/AGENTS.md` then `AGENTS.md`). No source comments unless the maintainer asks.
- Every game-side Lua file passes `luajit -bl <file> >/dev/null`; host-side Lua runs under `luajit`. Add every new test to `make playtest-check` in arcade-base (Makefile lines 31 to 37), so `make test` runs it.
- The only server address anywhere is exactly `127.0.0.1`. No hostnames, no other loopback forms.
- Own client: launcher port `4444`, MCP port `29292`. Extra client `k` (1 or 2): launcher port `4444 + 2k`, MCP port `29400 + 20(k − 1)`. At most three clients in total by default (`ARCADE_PLAYTEST_MAX_EXTRA=2`).
- Extra clients live in `${ARCADE_CLIENTS_HOME:-~/.local/share/BeamNG-arcade}/<name>/current` (user folder) and `…/<name>/launcher` (launcher folder). The own user folder is `${ARCADE_OWN_USER:-~/.local/share/BeamNG/BeamNG.drive/current}`; the tooling only reads it, apart from installer files, the join request and screenshots moved out at once.
- Join request: `settings/arcade-playtest/join.json` in the client's user folder (Task 1 defines its fields). The own client's request expires 120 seconds after it is written.
- Join kit launcher retry window: 120 seconds. Conducted-run defaults: a step without `timeout` gets 120 seconds, an ask without `timeout` 300 seconds. Every MCP call has a 5-second deadline.
- Log tags: `arcade-join` (join kit), `arcade-pump` (pump), `arcade-playtest` (runner, as today).
- Extra clients run with `-nosteam -mcpport <port>`; the own client is started with `steam -applaunch 284160 -arcadeLaunch <launch ID>`.
- The maintainer's game is closed and restarted when `make game` or `make playtest` finds it open (maintainer's decision); the command prints that it does so.
- Write commits, files and messages as for a public repo: no home paths other than `~`, no IP other than `127.0.0.1`. `make privacy` must pass before each push.

## Review Focus

1. **Steam doesn't start the game** (Steam closed, or the launch options changed): `own-start` gives up after 60 seconds with a message naming what it waited for, and deletes the join request. Test in Task 6.
2. **A stale launcher or game from an earlier session holds an extra client's port** (4446/4447 or its MCP range): `start` refuses and names the port and its process, instead of starting a client that talks to the wrong launcher. Test in Task 5.
3. **An extra client folder is half-made** (missing `settings/` or `launcher/`, or no marker file after a crash during `create`): `create` completes it and `start` refuses a folder without the marker. Test in Task 4.
4. **The test server isn't running, or its port differs from the one given**: the conductor stops before starting any client, with a message. Test in Task 10.
5. **The suite name is invalid or the suite is missing from the kept snapshot**: the run fails before any client starts, without touching the maintainer's game. Test in Task 10.

---

### Task 1: Join request validation

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/joinkit.lua`
- Test: `probes/playtest/tests/joinkit_test.lua`
- Modify: `Makefile` (add `luajit probes/playtest/tests/joinkit_test.lua` to `playtest-check`)

**Interfaces:**
- Produces: module `arcadePlaytest/joinkit` with
  - `M.validate(req, ctx) -> ok:boolean, reason:string|nil`, where `req` is the decoded join request and `ctx = {now=number (unix seconds), args=table (the game's argument list), launcherIp=string|nil, launcherPort=number|nil}`;
  - `M.argValue(args, flag) -> string|nil` (the value after `flag` in the argument list);
  - `M.isServerAddress(ip) -> boolean` (true only for the exact string `127.0.0.1`).
- Join request fields (JSON object): `run` (string), `role` (string), `launch` (string), `launcherPort` (integer), `serverIp` (string), `serverPort` (integer), `expires` (unix seconds; 0 means "valid while its run lasts"), `once` (boolean; true for the own client), `joined` (boolean; false = wait for a join command), `record` (array of event names), `name` (server display name).

- [ ] **Step 1: Write the failing test** `joinkit_test.lua` with these cases against a base valid request `{run='r1', role='cop', launch='L1', launcherPort=4446, serverIp='127.0.0.1', serverPort=30814, expires=0, once=false, joined=true, record={}, name='local test'}` and ctx `{now=1000, args={'-nosteam','-arcadeLaunch','L1'}, launcherIp=nil, launcherPort=4446}`:
  - the base case returns `true`;
  - `req=nil` → `false, 'no request'`; a missing or wrongly typed field → `false, 'malformed request'`;
  - `expires=999` with `now=1000` → `false, 'expired'`; `expires=1001` → `true`;
  - args without `-arcadeLaunch`, or with `-arcadeLaunch L2` → `false, 'launch mismatch'`;
  - args containing `-mcpremote` → `false, 'mcpremote'`;
  - `launcherIp='192.0.2.1'` → `false, 'launcherIp'`; `launcherIp='127.0.0.1'` → `true`;
  - `launcherPort=4444` in ctx (request says 4446) → `false, 'launcherPort'`; `launcherPort=nil` in ctx with request 4444 → `true`, with request 4446 → `false, 'launcherPort'` (an unset setting means 4444);
  - `serverIp` of `'localhost'`, `'127.0.0.2'`, `'127.example'`, `'::1'` → `false, 'server address'`.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/joinkit_test.lua`. Expected: fails with `module 'arcadePlaytest/joinkit' not found`.
- [ ] **Step 3: Implement** `joinkit.lua` with the three functions above; checks run in the order of the reasons listed, and the first failing one is returned.
- [ ] **Step 4: Run** the test and `luajit -bl probes/playtest/client/lua/ge/extensions/arcadePlaytest/joinkit.lua >/dev/null`. Expected: both pass silently.
- [ ] **Step 5: Commit** `Playtest: validate join requests`.

### Task 2: Event recorder and the MCP pump

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/recorder.lua`
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytestPump.lua`
- Test: `probes/playtest/tests/recorder_test.lua`, `probes/playtest/tests/pump_test.lua`
- Modify: `Makefile` (`playtest-check`)

**Interfaces:**
- Produces:
  - `require('arcadePlaytest/recorder').new(env)` with `env = {listen=function(event, fn), now=function() -> number}`; the recorder has `:watch(event)` (idempotent), `:take(event) -> array of {at=number, session=integer, data=any}` (returns and clears), `:newSession()` (increments the session counter; entries carry the counter value at arrival).
  - Extension `arcadePlaytestPump` with `M.arm(ip:string, port:integer)`, `M.disarm()`, `M.onUpdate(dtReal, dtSim, dtRaw)`. It calls BeamMP's original `mcp_server.onUpdate` only when armed, `MPCoreNetwork.isMPSession()` is true, and `MPCoreNetwork.getCurrentServer()` has `ip == armed ip` and `tonumber(port) == armed port`. The original is found as in the maintainer's `cnrMcpPump.lua`: the upvalue `extensions_mcp_server_onUpdate` of the global wrapper `extensions_mcp_server_onUpdate_overwrite`. Log state changes once each under `arcade-pump`.

- [ ] **Step 1: Write the failing tests.**
  - `recorder_test.lua`: with a fake `listen` that stores handlers, `watch('a')` twice registers one handler; two `a` events in session 0, then `newSession()`, then one more: `take('a')` returns three entries with sessions `0,0,1` and `at` from `env.now`; a second `take('a')` returns `{}`; an event for an unwatched name is not stored.
  - `pump_test.lua`: with stubbed globals (`extensions.mcp_server.onUpdate == wrapper`, a wrapper whose upvalue `extensions_mcp_server_onUpdate` is a counting function, a stub `MPCoreNetwork`): not armed → 0 calls; armed `('127.0.0.1', 30814)` in a session on `127.0.0.1:30814` → 1 call per update; current server port `30815`, ip `127.0.0.2`, or not in a session → 0 calls; after `disarm()` → 0 calls.
- [ ] **Step 2: Run** both tests. Expected: module not found.
- [ ] **Step 3: Implement** `recorder.lua` and `arcadePlaytestPump.lua` to the interfaces above.
- [ ] **Step 4: Run** both tests and `luajit -bl` on both files. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: event recorder and armed MCP pump`.

### Task 3: Join kit extension and installer

**Files:**
- Create: `probes/playtest/client/lua/ge/extensions/arcadePlaytestJoin.lua`
- Create: `probes/playtest/client/scripts/arcadePlaytest/modScript.lua`
- Modify: `probes/playtest/install.sh` (`valid()` and `paths`: add `lua/ge/extensions/arcadePlaytestJoin.lua`, `lua/ge/extensions/arcadePlaytestPump.lua`, `lua/ge/extensions/arcadePlaytest/joinkit.lua`, `lua/ge/extensions/arcadePlaytest/recorder.lua`, `scripts/arcadePlaytest/modScript.lua`)
- Test: `probes/playtest/tests/join_test.lua`; extend `probes/playtest/tests/install_test.sh`
- Modify: `Makefile` (`playtest-check`)

**Interfaces:**
- Consumes: Task 1 `validate`, `argValue`; Task 2 recorder and `arcadePlaytestPump.arm`.
- Produces: extension `arcadePlaytestJoin` with
  - `M.phase() -> string`, one of `idle`, `refused`, `waitLauncher`, `login`, `waitLogin`, `waiting` (late role), `joining`, `joined`, `failed`;
  - `M.identity() -> {run, role, launch, userPath, phase, name}` (`name` from `MPConfig.getNickname()`), or `nil` when the phase is `idle` or `refused`;
  - `M.join()` (starts the join of a late role; ignored in other phases);
  - `M.watch(event)` and `M.take(event) -> array` (the recorder's, see Task 2);
  - `M.inSession() -> boolean` (`MPCoreNetwork.isMPSession()` with the requested server);
  - `M.shot(label) -> token|nil` and `M.shotResult(token) -> 'pending' | {ok=true, path=string} | {ok=false, err=string}` (Task 13 fills these in; here they return `nil` and `{ok=false, err='not implemented'}`).
- `modScript.lua` contents: load `arcadePlaytestJoin` and set its unload mode to `manual`.
- Behaviour at extension load: read `/settings/arcade-playtest/join.json` with `jsonReadFile`; call `validate` with `ctx.now = os.time()`, `ctx.args = args`, `ctx.launcherIp = settings.getValue('launcherIp')`, `ctx.launcherPort = settings.getValue('launcherPort')`. On failure log `refused: <reason>` and do nothing else. On success: watch the request's `record` events, arm the pump with `serverIp, serverPort`, then in `onUpdate` follow: wait for `MPCoreNetwork.isLauncherConnected()`, calling `MPCoreNetwork.connectToLauncher(true)` every 5 seconds for at most 120 seconds (then `failed`); when not logged in (`getAuthResult()` lacks `success == true` and `Auth == 1`) call `MPCoreNetwork.login()` once and wait up to 30 seconds; when `joined == false` stop in `waiting` until `M.join()`; then `MPCoreNetwork.connectToServer(serverIp, serverPort, name, true)`; if `once`, delete the request file; `joined` once `isMPSession()` is true. On every MP session start, call the recorder's `newSession()`. Log each phase change under `arcade-join`.

- [ ] **Step 1: Write the failing test** `join_test.lua`, with stubs for `jsonReadFile`, `FS:removeFile`, `settings.getValue`, `args`, `os.time`, `MPCoreNetwork`, `MPConfig`, `extensions.load`, `log`, and `arcadePlaytestPump`:
  - no request file → phase `idle`, no `MPCoreNetwork` call, pump not armed;
  - request with `launch='L1'`, args without `-arcadeLaunch` → phase `refused`, pump not armed;
  - valid guest request, launcher not connected for 6 simulated seconds → `connectToLauncher` called at 5 s; launcher connects → `login()` called once (auth empty); auth becomes `{success=true}` → `connectToServer('127.0.0.1', 30814, 'local test', true)` called once; `isMPSession` true → phase `joined`;
  - launcher never connects → after 120 simulated seconds phase `failed` and no more `connectToLauncher` calls;
  - account request (`auth = {Auth=1}`) → no `login()` call;
  - `joined=false` → phase `waiting`, no `connectToServer` until `M.join()`, then one call;
  - `once=true` → the request file is removed after `connectToServer`;
  - `identity()` returns `run`, `role`, `launch` from the request.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/join_test.lua`. Expected: fails, module not found.
- [ ] **Step 3: Implement** `arcadePlaytestJoin.lua` and `modScript.lua` as specified; then the installer changes.
- [ ] **Step 4: Extend** `install_test.sh`: an install puts `scripts/arcadePlaytest/modScript.lua` and the four new Lua files in the user folder and records them; `--remove` deletes them and removes the empty `scripts/arcadePlaytest` folder; a foreign `scripts/arcadePlaytest/modScript.lua` makes the install refuse.
- [ ] **Step 5: Run** `make playtest-check`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: join kit loaded at game start`.

### Task 4: Client manager: ports, folders and isolation

**Files:**
- Create: `probes/playtest/clients` (bash, executable)
- Create: `probes/playtest/lib/clients-common.sh` (sourced helpers)
- Test: `probes/playtest/tests/clients_test.sh`
- Modify: `Makefile` (`bash probes/playtest/tests/clients_test.sh` and `bash -n` of both scripts in `playtest-check`)

**Interfaces:**
- Produces CLI (all output on stdout, errors on stderr with exit 1):
  - `clients ports <k>` → prints `launcher=<n> mcp=<n>` for k in 1..`ARCADE_PLAYTEST_MAX_EXTRA`; refuses others;
  - `clients create <name> <k>` → makes `$ARCADE_CLIENTS_HOME/<name>/{current/settings,launcher}`, writes `launcher/Launcher.cfg` (`Port` = launcher port, `Build` `Default`, `CachingDirectory` `./Resources`), merges into `current/settings/settings.json` with jq: `launcherPort`, `enableMcp: true`, `GraphicDisplayModes: "Window"`, `GraphicDisplayResolutions: "1280 720"`, `GraphicOverallQuality`, `GraphicMeshQuality`, `GraphicLightingQuality`, `GraphicShadowsQuality`, `GraphicTerrainQuality`, `GraphicTextureQuality` all `"Lowest"`, `GraphicAntialias: 0`, `fpsLimitBackgroundEnabled: true`, `fpsLimitBackground: 20`, and deletes `launcherIp`; writes `current/settings/beammp/config.json` with `tos: true`; seeds `current/settings/` from another existing client's `settings/` (excluding `cloud/` and `arcade-playtest/`) before merging, when one exists, and otherwise prints that the first start will show the game's intro; writes the marker `current/.arcade-client` containing `<name>`. Running it again repairs a half-made folder;
  - `clients check <name>` → runs the isolation checks below; prints `ok` or the offending path.
- Isolation checks (in `clients-common.sh`, function `check_isolation <client root>`): with `realpath -e`, the client root and each of `current`, `current/mods`, `current/mods/multiplayer`, `current/settings`, `current/lua`, `current/scripts`, `current/screenshots`, `launcher` (each checked when it exists) contains no symlink component and doesn't resolve inside `$ARCADE_OWN_USER/..` (the own `BeamNG.drive` folder); the own folder doesn't resolve inside the client root; `stat -c %d:%i` of each of those paths differs from that of every directory under the own `BeamNG.drive` folder to depth 3; `findmnt -rn -o TARGET` lists no mount point under the client root.
- Environment for tests: `ARCADE_CLIENTS_HOME`, `ARCADE_OWN_USER`, `ARCADE_PLAYTEST_MAX_EXTRA`, and PATH stubs.

- [ ] **Step 1: Write the failing test** `clients_test.sh` with a temporary `HOME`, `ARCADE_OWN_USER=$tmp/own/BeamNG.drive/current` (containing `settings/` and a sentinel `mods/multiplayer/sentinel.zip`), `ARCADE_CLIENTS_HOME=$tmp/arcade`:
  - `ports 1` prints `launcher=4446 mcp=29400`, `ports 2` prints `launcher=4448 mcp=29420`, `ports 3` exits 1; the MCP ranges `[29292,29311]`, `[29400,29419]`, `[29420,29439]` don't overlap;
  - `create a 1` writes the settings values above (checked with jq), removes a pre-existing `launcherIp`, and writes the marker; `create b 2` copies `a`'s other settings keys but keeps its own `launcherPort`;
  - after `rm` of `b`'s marker, `create b 2` restores it (Review Focus 3);
  - `check a` prints `ok`;
  - replacing `a/current/mods` with a symlink into the own folder → `check a` exits 1 naming the path, and the sentinel still exists;
  - a bind mount can't be made in the test without privileges, so `findmnt` is a PATH stub that lists `$ARCADE_CLIENTS_HOME/a/current/mods/multiplayer` → `check a` exits 1 naming it;
  - `ARCADE_CLIENTS_HOME` inside the own folder → `create` exits 1 before writing anything.
- [ ] **Step 2: Run** `bash probes/playtest/tests/clients_test.sh`. Expected: fails, `clients` not found.
- [ ] **Step 3: Implement** `clients` (subcommand dispatch) and `clients-common.sh` (`ports`, `check_isolation`, `create`).
- [ ] **Step 4: Run** the test and `make playtest-check`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: client manager folders, ports and isolation`.

### Task 5: Client manager: start and stop extra clients

**Files:**
- Modify: `probes/playtest/clients`, `probes/playtest/lib/clients-common.sh`
- Create: `probes/playtest/lib/clients-ns.sh` (runs inside the namespace)
- Test: extend `probes/playtest/tests/clients_test.sh`

**Interfaces:**
- Consumes: Task 4 `ports`, `check_isolation`, `create`; Task 1 request fields; the installer.
- Produces CLI:
  - `clients start <name> --slot <k> --run <id> --role <role> --launch <id> --server-port <p> [--late] [--record <a,b>] [--bind-to <unit>] [--suites <dir>]` → runs `check_isolation`; refuses when the launcher port, the next port, or any port of the MCP range is in use (`ss -ltnpH`), naming the port and process (Review Focus 2); runs `install.sh [--suites <dir>] <client>/current`; writes the join request (`expires: 0`, `once: false`, `joined` false with `--late`); starts two user services with `systemd-run --user --collect --unit=arcade-client-<name>-launcher` and `--unit=arcade-client-<name>-game`, each with `-p BindsTo=<unit> -p After=<unit>` when `--bind-to` is given, the game service with `DISPLAY`, `WAYLAND_DISPLAY`, `XDG_SESSION_TYPE` passed through `--setenv`; the launcher service runs `clients-ns.sh launcher <client root> <launcher port>` and the game service `clients-ns.sh game <client root> <mcp port> <launch id>`; the game starts only after the launcher's port is listening (wait up to 30 s);
  - `clients stop <name>` → `systemctl --user stop` both services; succeeds when they're already gone;
  - `clients stop-all` → stops every `arcade-client-*` service.
- `clients-ns.sh` behaviour: `unshare --user --map-root-user --mount --propagation private` then `mount --bind <client root>/current <own BeamNG.drive>/current` (the path the launcher hardcodes, from `ARCADE_OWN_USER`), then a nested `unshare --user --map-user=<uid> --map-group=<gid>`; inside, it checks that `<own BeamNG.drive>/current/.arcade-client` exists and contains the client's name, and exits 1 before running anything otherwise; `launcher` mode runs `beammp-launcher --port <p> --no-launch --no-update` with `BEAMMP_DIR=<client root>/launcher` (`beammp-launcher` from `PATH`, overridable with `ARCADE_LAUNCHER`); `game` mode runs `<game dir>/BinLinux/BeamNG.drive.x64 -nosteam -mcpport <port> -arcadeLaunch <id>` (`<game dir>` from `BEAMNG_GAME_DIR`, default `~/.local/share/Steam/steamapps/common/BeamNG.drive`).

- [ ] **Step 1: Extend the test** with PATH stubs that record their arguments: `systemd-run`, `systemctl`, `ss` (prints nothing by default), `unshare` and `mount` are not run by `start` itself (they run inside the services), so assert on the recorded `systemd-run` lines:
  - `start a --slot 1 --run r1 --role cop --launch L1 --server-port 30814 --bind-to arcade-playtest-r1.service` writes `a/current/settings/arcade-playtest/join.json` with the expected fields (jq), and records two `systemd-run` calls with `--unit=arcade-client-a-launcher` / `--unit=arcade-client-a-game`, both with `BindsTo=arcade-playtest-r1.service`;
  - `--late --record cnr_spectate` writes `joined: false` and `record: ["cnr_spectate"]`;
  - an `ss` stub that lists `127.0.0.1:4446` with `users:(("BeamMP-Launcher",pid=42,…))` makes `start` exit 1 with a message containing `4446` and `BeamMP-Launcher`, with no `systemd-run` call;
  - a failing `check_isolation` (the Task 4 symlink case) stops before `install.sh` and `systemd-run`;
  - `stop a` records `systemctl --user stop arcade-client-a-game.service arcade-client-a-launcher.service`.
- [ ] **Step 2: Add a namespace test** `probes/playtest/tests/clients_ns_test.sh`, skipped with a printed `SKIP` when `unshare --user --map-root-user true` fails: with `ARCADE_LAUNCHER` a script that prints `ls` of the hardcoded path, `clients-ns.sh launcher` shows the client's files and not the own folder's sentinel; with a client root missing its marker it exits 1 without running the stub.
- [ ] **Step 3: Run** both tests. Expected: fail.
- [ ] **Step 4: Implement** `start`, `stop`, `stop-all` and `clients-ns.sh`.
- [ ] **Step 5: Run** both tests and `make playtest-check`. Expected: pass (the namespace test may print SKIP in CI).
- [ ] **Step 6: Commit** `Playtest: start and stop extra clients in their own namespace`.

### Task 6: Client manager: the maintainer's own client

**Files:**
- Modify: `probes/playtest/clients`, `probes/playtest/lib/clients-common.sh`
- Test: extend `probes/playtest/tests/clients_test.sh`

**Interfaces:**
- Produces CLI:
  - `clients own-start --run <id> --launch <id> --server-port <p> [--late] [--record <a,b>]` → reads (never writes) `$ARCADE_OWN_USER/settings/settings.json`: refuses unless `launcherPort` is absent or 4444 and `launcherIp` absent or `127.0.0.1`; if a game process is running (`pgrep -f 'BinLinux/BeamNG.drive.x64'` whose command line lacks `-nosteam`), prints `Closing the running game to restart it for the playtest.` and runs `own-stop`; writes the join request (`once: true`, `expires: now + 120`, `launcherPort: 4444`); runs `steam -applaunch 284160 -arcadeLaunch <id>`; waits up to 60 s for a game process whose command line contains `-arcadeLaunch <id>`, else deletes the request and exits 1 with `The game did not start through Steam within 60 seconds.` (Review Focus 1); if that command line contains `-mcpremote`, runs `own-stop`, deletes the request and exits 1; waits up to 30 s for a listener on 4444 whose process has the same parent process as the game, else `own-stop` and exit 1; prints `pid=<game pid>`;
  - `clients own-stop` → sends SIGTERM to the own game process, waits up to 20 s, then SIGKILL; then waits up to 10 s for no listener on 4444; succeeds when no game runs;
  - `clients own-clear` → deletes the own join request if present.

- [ ] **Step 1: Extend the test** with PATH stubs for `steam`, `pgrep`, `ps`, `kill`, `ss`, driven by files in the temp folder:
  - settings with `launcherPort: 4446` → exit 1 naming `launcherPort`, no `steam` call, settings file unchanged (checksum);
  - `launcherIp: "192.0.2.1"` → exit 1 naming `launcherIp`;
  - a running own game (stub `pgrep` lists it, its command line without `-nosteam`) → the message above, a recorded `kill` of its pid, then the `steam -applaunch 284160 -arcadeLaunch L1` call;
  - a running extra-client game (command line with `-nosteam`) is never killed;
  - `steam` that starts nothing → exit 1 with the 60-second message, request file gone (use `ARCADE_OWN_TIMEOUT=2` to shorten the wait in tests);
  - a started game whose command line contains `-mcpremote` → `kill` recorded, exit 1, request gone;
  - a started game and a 4444 listener with the same parent → prints `pid=`, request present with `once: true` and `expires` between now+115 and now+120.
- [ ] **Step 2: Run** the test. Expected: fail.
- [ ] **Step 3: Implement** `own-start`, `own-stop`, `own-clear` (timeouts overridable with `ARCADE_OWN_TIMEOUT` for tests only).
- [ ] **Step 4: Run** the test and `make playtest-check`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: start the maintainer's game through Steam`.

### Task 7: Conductor transport: JSON and the MCP client

**Files:**
- Create: `probes/playtest/conductor/json.lua`, `probes/playtest/conductor/mcp.lua`
- Test: `probes/playtest/tests/conductor_mcp_test.lua`, with a fake curl `probes/playtest/tests/fake_curl.sh`
- Modify: `Makefile` (`playtest-check`)

**Interfaces:**
- Produces:
  - `json.encode(value) -> string` and `json.decode(text) -> value|nil, err` (objects, arrays, strings with escapes and `\u` codes, numbers, booleans, null as `json.null`);
  - `require('mcp').new{port=integer, deadline=number (default 5), curl=string (default 'curl')}` → client with:
    - `:call(tool, args) -> result|nil, err` (JSON-RPC `tools/call` over HTTP POST to `http://127.0.0.1:<port>/mcp`, after a lazy `initialize` plus `notifications/initialized`; keeps the `Mcp-Session-Id` header; accepts a JSON body or an SSE body with `data:` lines; every curl call uses `--max-time <deadline>`; `err` is `'timeout'`, `'http <code>'` or the JSON-RPC error message; on any error the session is dropped so the next call initializes again);
    - `:lua(code) -> value|nil, err`: calls the `run_lua` tool with `local __f = function() <code> end; return jsonEncode({v = __f()})` and decodes `.v` (so `false`, numbers, strings and tables arrive as values);
    - `:shot() -> path|nil, err`: the `screenshot` tool (Task 13 uses the join kit's own call instead; this one is for ad-hoc use).
- Check the exact tool argument names, the result envelope and SSE use against `~/.local/share/Steam/steamapps/common/BeamNG.drive/lua/ge/extensions/mcp/server.lua` and `tools/system.lua` before writing the fake.

- [ ] **Step 1: Write the failing test.** `fake_curl.sh` reads the request body file, answers from a scenario directory (`FAKE_MCP_DIR`) and records every call. Cases: `json` round trips `{a={1,2,'x'}, b=false, c='é"\n'}`; `:lua('return false')` → `false` (not the string); `:lua('return {x=1}')` → table with `x == 1`; an `initialize` then two calls reuse one session ID; a scenario that sleeps past the deadline → `nil, 'timeout'` and the next call initializes again; an HTTP 500 → `nil, 'http 500'`; an SSE-framed answer decodes like a JSON one; every recorded curl call contains `--max-time 5` and the URL host `127.0.0.1`.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/conductor_mcp_test.lua`. Expected: fail.
- [ ] **Step 3: Implement** `json.lua` and `mcp.lua` (curl through `io.popen`, request bodies through a temporary file, never through the shell command line).
- [ ] **Step 4: Run** the test. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: conductor MCP client`.

### Task 8: Runner context hook, host env and the report

**Files:**
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytest/runner.lua` (`r:start`: after `ctx` is built, call `env.context(ctx, api)` when `env.context` exists, with `api = {result=function(kind, name, detail)}` wrapping the local `result`)
- Create: `probes/playtest/conductor/env.lua`, `probes/playtest/conductor/report.lua`
- Test: extend `probes/playtest/tests/runner_test.lua`; create `probes/playtest/tests/conductor_env_test.lua`
- Modify: `Makefile` (`playtest-check`)

**Interfaces:**
- Consumes: Task 7 client (`:lua`).
- Produces:
  - `require('report').new{dir=string, suite=string, commit=string|nil, invocation=string}` → `:line(role, text)` (appends `[<role>] <text>`), `:look(role, name, question, shot)`, `:review()` (the `LOOK` entries), `:finish(counts, fps)` (summary line `Summary: <p> PASS, <f> FAIL, <s> SKIP, <l> LOOK`, the `fps` line, then `For the maintainer to skim:` and one line per LOOK), `:text() -> string`, `:write()` (writes `<dir>/report.txt`), `:mirror() -> string` (the text the own client's results file gets);
  - `require('env').new{own=mcpClient, report=report, now=function() -> number}` → a runner env with `line`, `status`, `send`, `listen`, `remove`, `decode`, `toast`, `context`, plus `:tick()` (sends throttled status, polls the own client's recorder for listened events, rewrites the mirror) and `:setRole(role|nil)` (role for the next lines; default `you`).
  - Behaviour of the hooks: `line` → `report:line(currentRole, text)`; `status` → keeps the latest status and sends it on `tick` at most every 0.25 s, or at once when `question` changes, as `own:lua('arcadePlaytest.relayStatus(' .. <quoted JSON> .. ')')`; `send(e, p)` → `own:lua('TriggerServerEvent(...)')` with JSON-quoted arguments; `listen(e, fn)` → `own:lua('arcadePlaytestJoin.watch(...)')` once, then `tick` calls `fn(entry.data)` for each entry from `arcadePlaytestJoin.take(e)`; `toast` → `ui_message` in the own client; the mirror is rewritten in full with `writeFile('settings/arcade-playtest/<suite>.txt', …)` whenever the report has new lines and the own client answers; a failed MCP call leaves the mirror dirty for the next tick.

- [ ] **Step 1: Extend `runner_test.lua`:** an env with `context` receives `ctx` and `api` once per `start`; `api.result('pass', 'x')` counts a pass and produces the line `PASS x`; an env without `context` behaves exactly as before (the existing assertions stay unchanged).
- [ ] **Step 2: Write `conductor_env_test.lua`** with a fake own client that records `lua` calls and returns scripted values: lines reach the report as `[you] PASS a` and, after `setRole('cop')`, `[cop] FAIL b`; three `status` calls within 0.1 s send one status on `tick`; a status with a new `question` is sent at the next tick even inside 0.25 s; `listen('e', fn)` sends one `watch`, and two recorded entries call `fn` twice in order; a mirror write fails once (fake returns error) and succeeds on the next tick with the full text, so no line is lost or doubled; `report:finish` produces the summary line format above.
- [ ] **Step 3: Run** both tests. Expected: the new assertions fail.
- [ ] **Step 4: Implement** the runner hook, `report.lua`, `env.lua`.
- [ ] **Step 5: Run** `make playtest-check`. Expected: pass, existing runner tests unchanged.
- [ ] **Step 6: Commit** `Playtest: host env and report for the conductor`.

### Task 9: Roles, handles, identity and default timeouts

**Files:**
- Create: `probes/playtest/conductor/roles.lua`, `probes/playtest/conductor/manager.lua`
- Test: `probes/playtest/tests/conductor_roles_test.lua`
- Modify: `Makefile` (`playtest-check`)

**Interfaces:**
- Consumes: Task 7 `mcp.new`, `:lua`; Task 8 env (`setRole`, `context`); Tasks 5 and 6 CLI.
- Produces:
  - `roles.parse(decl, maxExtra) -> roles|nil, err`. `decl` is `steps.clients`; a value is `'own'`, `'extra'`, or `{'own'|'extra', joined=boolean (default true), record=array}`. Result: array of `{role=string, kind='own'|'extra', joined=boolean, record=array, slot=integer|nil, name=string|nil}`, own first, extras in role-name order with `slot` 1.. and `name` `slot1`, `slot2`. Errors: more than one own role, more extras than `maxExtra`, unknown kind, role names not matching `^[%a][%w_]*$`;
  - `manager.new{bin=path, exec=function(argv) -> ok, stdout}`: `:create(r)` (`clients create <r.name> <r.slot>`), `:start(r, run, launch, serverPort, bindTo, suitesDir)` (uses `r.name`, `r.slot`, `r.role`, `r.joined` for `--late`, `r.record` for `--record`), `:stop(r)`, `:ownStart(r, run, launch, serverPort)` (`--late` and `--record` from `r`), `:ownStop()`, `:ownClear()`, `:stopAll()`, where `r` is a record from `roles.parse`; each builds the Task 5/6 argument list;
  - `roles.handles(list, deps) -> map role -> handle`, with `deps = {env, report, manager, mcpFor=function(role) -> client, run=string, launches=table role -> launch ID}`. A handle has `lua(code)`, `send(e, p)`, `listen(e)`, `events(e)`, `check(name, ok, detail)`, `pass`, `fail`, `skip`, `identify() -> ok, err`, `joined() -> boolean`, `name() -> string|nil`, plus the lifecycle and `shot` methods added in Tasks 11 and 13. `check`/`pass`/`fail`/`skip` call `env:setRole(role)`, then the runner's `api.result`, then `env:setRole(nil)`. `lua()` errors and MCP errors raise a Lua error, so the runner fails the step.
  - `identify()` asks `arcadePlaytestJoin.identity()` and accepts only `run`, `role` and `launch` equal to `deps.run`, the handle's role and `deps.launches[role]`; it reports the mismatch otherwise. `joined()` is `identify()` plus phase `joined` plus `arcadePlaytestJoin.inSession()`.
  - `roles.defaultTimeouts(steps)`: sets `timeout = 120` on every step without one, `300` on steps with `ask = true`; leaves set timeouts alone.

- [ ] **Step 1: Write the failing test:** `parse` cases from the rules above, including `{runner='extra', cop='extra', you={'own', joined=false, record={'cnr_spectate'}}}` giving `you` first with `joined=false`, and `cop` slot 1, `runner` slot 2; three extras with `maxExtra=2` → error; a handle whose fake client answers identity `{run='r1', role='cop', launch='OLD'}` while `launches.cop='NEW'` → `identify()` false with a message naming `launch`; `cop:check('x', true)` produces `[cop] PASS x` in the report; `lua()` with a fake MCP error raises; `defaultTimeouts` on `{ {name='a'}, h.ask('q','?'), {name='b', timeout=5} }` gives 120, 300, 5; manager calls produce the exact argv of Tasks 5 and 6 for each method.
- [ ] **Step 2: Run** `luajit probes/playtest/tests/conductor_roles_test.lua`. Expected: fail.
- [ ] **Step 3: Implement** `roles.lua` and `manager.lua`.
- [ ] **Step 4: Run** `make playtest-check`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: conductor roles and identity`.

### Task 10: Conductor main loop and the `run` command

**Files:**
- Create: `probes/playtest/conductor/main.lua`, `probes/playtest/run` (bash, executable)
- Test: `probes/playtest/tests/conductor_main_test.lua`, `probes/playtest/tests/run_test.sh`
- Modify: `Makefile` (`playtest-check`)

**Interfaces:**
- Consumes: Tasks 7 to 9; `runner.lua`.
- Produces:
  - `luajit conductor/main.lua --run <id> --suite <name> --suites <dir> --report <dir> --server-port <p> --server-unit <unit> --server-log <path> --manager <path to clients> [--commit <sha>] [--game-only]`. Exit code 0 when no step failed, 1 when any step failed or the run couldn't start, 2 on bad arguments.
  - Start sequence: validate the suite name (`^[%w_]+$`) and that `<suites>/<name>.lua` exists (Review Focus 5), before any client action; `systemctl --user is-active <unit>` and the server port given must match the port in the join requests it writes (it writes them, so it checks the unit is active and that `ss` shows a listener on `<p>`; Review Focus 4); load the suite with `package.path` set to `<suites>/?.lua` first (so helper modules come from the snapshot); `roles.parse`; generate one launch ID per role; `manager:ownStart`, then for each extra `manager:create` (repairs or makes its folder) and `manager:start` with `--bind-to arcade-playtest-<run>.service --suites <suites>`; wait up to 180 s per joined role for `joined()` (a late role: for `phase() == 'waiting'` and identity); record the own client's frame rate through MCP (read how in `mcp/tools/perf.lua`) into the report; `roles.defaultTimeouts`; run the runner, calling `runner:update(dt)` and `env:tick()` every 0.1 s (sleep with LuaJIT `ffi` `nanosleep`).
  - Finish sequence (also on SIGINT/SIGTERM, which `run` forwards as service stop, and on a Lua error): stop the runner (cleanup runs), `manager:stop` each extra, `manager:ownClear`, copy the last 200 lines of each client's `beamng.log` and launcher log into `<report>/logs/`, `report:finish`, `report:write`, final mirror write.
  - `--game-only`: no suite; own start and join, wait up to 180 s for `joined()`, print `Joined the local test server.`, exit 0, leaving the game running; on a timeout or error, `manager:ownClear()` and exit 1 with the join kit's last phase (from `identity()`) in the message.
  - `probes/playtest/run suite --stage <command> --suites-keep <dir> --suite <name> --report <dir> --server-port <p> --server-unit <unit> --server-log <path>` and `probes/playtest/run game --server-port <p> --server-unit <unit> --server-log <path>`: takes `flock -n` on `${XDG_RUNTIME_DIR:-/tmp}/arcade-playtest.lock` (else `Another playtest run is active.` and exit 1) before anything else; `suite` runs the stage command with `PLAYTEST_KEEP=<dir>` in its environment, reads `<dir>/COMMIT` when present, then runs the conductor as `systemd-run --user --collect --pty --wait --unit=arcade-playtest-<run>` and returns its exit code; `game` runs the conductor with `--game-only` the same way; `run stop` runs `clients stop-all` and `clients own-stop`.

- [ ] **Step 1: Write `conductor_main_test.lua`** with fake manager, fake MCP clients and a fake clock: an invalid suite name or a missing suite file → exit 1 and no manager call; inactive server unit → exit 1, no manager call; a two-role suite whose steps pass → exit 0, report contains both roles' lines, the summary, the fps line, and `stop` was called for the extra; a failing step → exit 1; a Lua error inside a step after clients started → extras stopped, `ownClear` called, report written; a snapshot `<suites>/helper.lua` shadows a different `helper.lua` earlier on `package.path`.
- [ ] **Step 2: Write `run_test.sh`** with stubs for `systemd-run`, `systemctl`, `luajit`: a second `run suite` while the first holds the lock prints the message and exits 1 before the stage command runs; the stage command sees `PLAYTEST_KEEP`; the conductor's exit code is returned.
- [ ] **Step 3: Run** both tests. Expected: fail.
- [ ] **Step 4: Implement** `main.lua` and `run`.
- [ ] **Step 5: Run** `make playtest-check`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: conductor run loop and run command`.

### Task 11: Lifecycle steps and late roles

**Files:**
- Modify: `probes/playtest/conductor/roles.lua`, `probes/playtest/conductor/main.lua`
- Create: `probes/playtest/conductor/helpers.lua` (host helpers added to the runner's helpers table)
- Test: extend `probes/playtest/tests/conductor_roles_test.lua`

**Interfaces:**
- Consumes: Task 9 handles and manager; Task 3 `arcadePlaytestJoin.join()`.
- Produces handle methods, each returning immediately and completing through `handle:busy() -> 'leaving'|'joining'|nil` and `handle:lastError() -> string|nil`:
  - `leave()`: extra → `lua('MPCoreNetwork.leaveServer(false)')`; own → same. Done when the server log (`--server-log`) has a line containing `<name> Connection Terminated` after the call, and the client reports `inSession() == false` or is unreachable;
  - `join()`: when the game is running and `phase() == 'waiting'` (a late role that has never joined) → `lua('arcadePlaytestJoin.join()')`; otherwise (after a `leave`) a restart: new launch ID; extra → `manager:stop(r)` then `manager:start(r, run, newLaunch, serverPort, bindTo, suitesDir)`; own → `manager:ownStop()` then `manager:ownStart(r, run, newLaunch, serverPort)`. Done when `joined()` is true for the new launch ID;
  - `rejoin()`: `leave()` then `join()`.
  - helpers: `h.leave(role, timeout)`, `h.join(role, timeout)`, `h.rejoin(role, timeout)` (default timeout 180 s), each a step that calls the method in `enter` and returns `true` from `poll` when `busy()` is nil without error, or raises `lastError()`.
  - After any restart, the conductor re-sends `watch` for every event the suite listened to on that role, and identity is checked against the new launch ID.

- [ ] **Step 1: Extend the test** with fake clock, fake manager and a fake server log: `h.leave('cop')` passes only after the log line appears and `inSession` is false, and fails with a timeout line after 180 s otherwise; `h.join('you')` on a late own role calls `arcadePlaytestJoin.join()` and no manager method; `h.rejoin('cop')` calls `stop` then `start` with a new launch ID, and an answer from the old launch ID doesn't count as joined; after the rejoin, a listened event is watched again; `h.rejoin('you')` calls `ownStop` then `ownStart`.
- [ ] **Step 2: Run** the test. Expected: fail.
- [ ] **Step 3: Implement** the methods, the helpers and the re-watch in `main.lua`.
- [ ] **Step 4: Run** `make playtest-check`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: leave, join and rejoin as suite steps`.

### Task 12: Questions in relay mode and conducted single-client suites

**Files:**
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytest.lua`, `probes/playtest/conductor/main.lua`, `probes/playtest/conductor/env.lua`
- Test: extend `probes/playtest/tests/extension_test.lua`, `probes/playtest/tests/conductor_main_test.lua`

**Interfaces:**
- Produces in the in-game extension:
  - `M.relayStatus(json)`: switches to relay mode (stops any local run), and triggers `ArcadePlaytestStatus` with the decoded status;
  - `M.answer(answer, note, index)`: in relay mode stores `{answer, note, index}` (the latest only) instead of calling the local runner;
  - `M.takeAnswer() -> {answer, note, index}|nil`: returns and clears the stored answer;
  - `M.relayEnd()`: leaves relay mode;
  - `M.run(name, opts) -> started:boolean, err:string|nil`: `opts = {invocation=string, askTimeout=number}` optional; with `opts`, every step with `ask = true` and no `timeout` gets `askTimeout`, and the results file's first line becomes `Suite <name> started <date> invocation <id>` and the summary line ends with ` invocation <id>`. Without `opts` the behaviour and file format are exactly today's.
- In the conductor: each `tick` calls `takeAnswer()` and passes it to `runner:answer`; at the end it calls `relayEnd()`. A suite without `steps.clients` is run in-game: own start and join, `arcadePlaytest.run(name, {invocation=<run id>, askTimeout=300})`; a `false` answer is a FAIL `suite did not start: <err>`; then poll `readFile('settings/arcade-playtest/<name>.txt')` every second for a summary line with ` invocation <run id>`; it ends with a FAIL when the game process is gone, or after the sum of the suite's step timeouts plus 60 s; the in-game lines are copied into the report under role `you`.

- [ ] **Step 1: Extend `extension_test.lua`:** `relayStatus` triggers the hook; `answer('pass','n',3)` in relay mode doesn't reach a runner, and `takeAnswer()` returns it once; `run('demo', {invocation='i1', askTimeout=7})` returns `true`, the file's first line ends with `invocation i1`, an ask without timeout times out after 7 simulated seconds, and the summary ends with ` invocation i1`; `run('missing', {invocation='i2'})` returns `false` and leaves an existing results file with an earlier PASS untouched; today's `run('demo')` output is unchanged.
- [ ] **Step 2: Extend `conductor_main_test.lua`:** an ask step's answer, stored in the fake own client, reaches the runner and the report; a single-client suite whose fake results file already holds `Summary: 1 PASS, 0 FAIL, 0 SKIP` without the invocation, and whose `run` answers `false`, ends in exit 1 with `suite did not start`; a fake file that gains the matching summary ends in exit 0 with the copied lines.
- [ ] **Step 3: Run** both tests. Expected: fail.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** `make playtest-check`, including `app_test.sh` (the app still calls `arcadePlaytest.answer` with the index). Expected: pass.
- [ ] **Step 6: Commit** `Playtest: questions in the app during conducted runs`.

### Task 13: Screenshots and screenshot checks

**Files:**
- Modify: `probes/playtest/client/lua/ge/extensions/arcadePlaytestJoin.lua` (`shot`, `shotResult`)
- Modify: `probes/playtest/conductor/roles.lua`, `probes/playtest/conductor/helpers.lua`, `probes/playtest/conductor/report.lua`
- Test: extend `probes/playtest/tests/join_test.lua`, `probes/playtest/tests/conductor_roles_test.lua`

**Interfaces:**
- Join kit: `shot(label)` starts a capture into `screenshots/mcp/` the way `mcp/tools/system.lua` `M.screenshot` does, and tracks that capture's save result from `lua/ge/screenshot.lua` (read around line 1014 for the per-job callback, and use it rather than polling the file); `shotResult(token)` returns `'pending'` until the save result arrives, then `{ok=true, path=<path relative to the user folder>}` or `{ok=false, err=…}`.
- Conductor: handle `shot(label) -> path` (blocking up to 15 s through repeated `shotResult`): maps the relative path to the client's real folder (own: `ARCADE_OWN_USER`; extra: `$ARCADE_CLIENTS_HOME/<name>/current`), checks the file is complete (PNG ends with the `IEND` chunk, JPEG with `FF D9`), copies it to `<report>/shots/<role>-<label>.<ext>` and removes the original; a failed save, a timeout or an incomplete file raises.
- Helper `h.look(name, role, question)`: a step whose `enter` takes `shot(name)` and calls `report:look(role, name, question, path)`; it counts as neither pass nor fail.
- Report: `LOOK` lines print as `[<role>] LOOK <name>: <question> (shots/<file>)`; `finish` lists them under `For the maintainer to skim:` with `not reviewed` until the agent adds a verdict; the exit code ignores LOOK.

- [ ] **Step 1: Extend the tests:** the join kit returns `'pending'` until a stubbed save callback fires for its job, and a failure result when the callback reports failure; the conductor moves a complete PNG from a fake extra folder to `shots/cop-sky.png` and the original is gone; two fake clients producing the same file name at once give two correct files; a truncated PNG raises and stays in place; `h.look` adds a LOOK line and a skim entry and leaves the exit code 0.
- [ ] **Step 2: Run** the tests. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `make playtest-check`. Expected: pass.
- [ ] **Step 5: Commit** `Playtest: screenshot checks for the agent to review`.

### Task 14: Docs

**Files:**
- Create: `docs/multi-client-playtests.md`
- Modify: `probes/playtest/README.md`, `docs/README.md` (link the new page), `docs/DEVELOPMENT.md` (prerequisites: `curl`, `flock`, `findmnt`, `unshare` with unprivileged user namespaces, systemd user services)
- Test: CI's `links` job; `make privacy`

**Content:** for a game author: what the tooling does and its safety rules (loopback only, the own folder is only read, one run at a time); one-time setup (`clients create`); `run game` and `run suite`; a suite with `steps.clients`, roles, `ctx.client(role)` methods, `h.leave`/`h.join`/`h.rejoin`/`h.look`, `record`, default timeouts; how the report looks and what "checked by agent" means; the launcher facts that explain the namespace and the one-minute port wait; troubleshooting by the `arcade-join` log tag. The README keeps the single-client instructions and links the new page.

- [ ] **Step 1: Write** the page and the README changes.
- [ ] **Step 2: Run** `make privacy` and, when lychee is installed, `lychee --offline --include-fragments AGENTS.md CONTRIBUTING.md README.md SECURITY.md docs`. Expected: no findings.
- [ ] **Step 3: Commit** `Docs: multi-client playtests`.

### Task 15 (cops-and-robbers): `make game`, `make playtest` and the kept snapshot

**Files:**
- Modify: `scripts/server` (`start-test`: when `PLAYTEST_KEEP` is set, copy `$snapshot/probes/playtest/suites` into it and write the resolved commit ID to `$PLAYTEST_KEEP/COMMIT`; requires `PLAYTEST=1`)
- Modify: `Makefile` (targets `game`, `game-stop`, `playtest`, `clients-stop`), `.gitignore` (`.playtest/`)
- Test: extend `tests/server_test.sh`; create `tests/playtest_targets_test.sh` and add it to `make test`

**Interfaces:**
- Consumes: arcade-base `probes/playtest/run` (Task 10).
- Produces:
  - `make game [ARCADE_BASE=…]` → `$(ARCADE_BASE)/probes/playtest/run game --server-port <Port from .testserver/ServerConfig.toml> --server-unit cnr-testserver --server-log .testserver/server-run.out`;
  - `make game-stop` → `$(ARCADE_BASE)/probes/playtest/run stop`;
  - `make playtest SUITE=<name> [SHA=…] ARCADE_BASE=…` → `run suite --stage "./scripts/server start-test" --suites-keep .playtest/<run>/suites --suite <name> --report .playtest/<run> --server-port … --server-unit cnr-testserver --server-log .testserver/server-run.out`, with `PLAYTEST=1` and `SHA` passed to the stage command; `<run>` is `<suite>-<YYYYmmdd-HHMMSS>`;
  - `make clients-stop` → `$(ARCADE_BASE)/probes/playtest/clients stop-all`.
  - Each target fails with the existing `ARCADE_BASE` message when it is unset.

- [ ] **Step 1: Extend `tests/server_test.sh`:** with `PLAYTEST=1 PLAYTEST_KEEP=<tmp>` and `SHA=<commit A>` while the checkout's HEAD has a different `probes/playtest/suites/x.lua`, `<tmp>/x.lua` has commit A's content and `<tmp>/COMMIT` contains A; `PLAYTEST_KEEP` without `PLAYTEST=1` exits 1.
- [ ] **Step 2: Write `tests/playtest_targets_test.sh`** with a stub `ARCADE_BASE` whose `run` and `clients` record their arguments: each target passes the arguments above, the port read from a fake `ServerConfig.toml`, and fails without `ARCADE_BASE`.
- [ ] **Step 3: Run** `make test`. Expected: the new cases fail.
- [ ] **Step 4: Implement** the `scripts/server` change, the targets and the ignore line.
- [ ] **Step 5: Run** `make test` and `make privacy`. Expected: pass.
- [ ] **Step 6: Commit** `Playtest: make game, make playtest and kept suites`.

### Task 16 (cops-and-robbers): late-joiner suite (#83)

**Files:**
- Create: `probes/playtest/suites/cnr_83_latejoin.lua`
- Modify: `tests/playtest_suites_test.lua` (it must accept a suite with `steps.clients` without running its steps in-game)

**Suite:** `steps.clients = { runner = 'extra', cop = 'extra', you = {'own', joined = false, record = {'cnr_spectate'}} }`. Steps:
1. `cop` and `runner` start a round the way `cnr_lib.lua` starts one (the same server events, sent with `ctx.client(role):send`), and the suite waits for both to receive `cnr_state` with a running round (listen on both roles).
2. `h.join('you')`.
3. `you:check('spectates the running round', …)`: a `cnr_spectate` entry recorded in the session of this join, within 30 s of the join completing.
4. `you:check('no own round car', …)`: `you:lua` finds no own vehicle while the round runs (`be:getPlayerVehicleID(0) == -1` or the vehicle isn't the player's round car; read `client/lua/ge/extensions/copsAndRobbers/spectator.lua` for what spectating sets).
5. `h.look('spectator view', 'you', 'Does the late joiner see the running round from the spectator camera?')`.
6. Cleanup: end the round through the same events `cnr_lib.lua` uses.

- [ ] **Step 1: Make `tests/playtest_suites_test.lua`** load `cnr_83_latejoin` and check its declaration (`steps.clients` valid per Task 9's rules) without executing steps; run `make test`. Expected: fail until the suite exists.
- [ ] **Step 2: Write** the suite.
- [ ] **Step 3: Run** `make test` and `luajit -bl probes/playtest/suites/cnr_83_latejoin.lua >/dev/null`. Expected: pass.
- [ ] **Step 4: Verify in game (maintainer, watched):** `make playtest SUITE=cnr_83_latejoin ARCADE_BASE=…`. Expected: the report shows `[you] PASS spectates the running round` and one LOOK entry; the maintainer's game stays on the server; the extra clients are gone afterwards.
- [ ] **Step 5: Commit** `Playtest: late joiner suite for #83`.

### Task 17 (cops-and-robbers): #110 gap run with real clients

**Blocked by:** the gap suite `cnr_110_gaps` reaching `develop` (it lives on #110's branch `feature/client-split-3b`). Start this task only after that merge, on a branch off the new `develop`.

**Files:**
- Create: `probes/playtest/suites/cnr_110_gaps_mc.lua`
- Modify: `tests/playtest_suites_test.lua`

**Suite:** `steps.clients = { runner = 'extra', cop = 'extra', you = 'own' }` with `you` sitting out (`copsAndRobbers.ui({action="sitOut", on=true})` through `you:lua`). Reuse `cnr_110_gaps`' checks for the four gaps listed on #110 (a runner's light-bar signal at round end, the seat after camera cycling, `isTraffic` on the own car, the recovery patch on other cars), each driven in the client that has the role the gap concerns and checked with that role's `check`, so every report line names the role that observed it. Arm every event a check needs through `record` on its role.

- [ ] **Step 1: Extend `tests/playtest_suites_test.lua`** for `cnr_110_gaps_mc` as in Task 16. Run `make test`. Expected: fail.
- [ ] **Step 2: Write** the suite.
- [ ] **Step 3: Run** `make test` and `luajit -bl` on the suite. Expected: pass.
- [ ] **Step 4: Verify in game (maintainer, watched):** `make playtest SUITE=cnr_110_gaps_mc ARCADE_BASE=…`. Expected: four results, each with its role, and the gap results posted on #110 by the agent.
- [ ] **Step 5: Commit** `Playtest: #110 gap run with real clients`.

## In-game checks (maintainer, after Task 15)

From the spec's **In-game checks**, each run on the local test server:

1. `make game` with the game closed: on the server with MCP answering within two minutes. `make game` again with the game open: the message, the game closes and comes back on the server. Then start the game from Steam normally: it doesn't join.
2. A conducted run with two extra clients (Task 16's suite): the app shows each step; a question's answer reaches the report.
3. A rejoin of an extra client and of the own client during a round (a two-step test suite using `h.rejoin`): each back within two minutes; the round survives.
4. Ctrl-C in the middle of a run, and separately `systemctl --user stop arcade-playtest-<run>`: extra clients stop, the maintainer's game keeps running, no join request is used later.
5. A rejoin while the previous launcher port is still blocked: joined within two minutes.
6. Tasks 16 and 17's suites pass, or fail with a line naming the role.

Engine assumptions to confirm during these runs (spec, **Engine assumptions to check**): MCP in every client with its own port; `steam -applaunch … -arcadeLaunch <id>` reaching the game's `args`; relay status in the app; background-window screenshots; `BindsTo=` stopping namespaced processes; the own client's frame rate with two extras.
