# Multi-client playtests: one command, several local clients, one suite

Tickets: [arcade-base#43](https://github.com/softbody-arcade/arcade-base/issues/43) (play multi-player scenarios without a second person) and [cops-and-robbers#137](https://github.com/softbody-arcade/cops-and-robbers/issues/137) (start the game, join the local server and load the MCP pump with one command), built together ([decision on #137](https://github.com/softbody-arcade/cops-and-robbers/issues/137#issuecomment-7256478154)). Experiment that proved the route: [findings on #43](https://github.com/softbody-arcade/arcade-base/issues/43#issuecomment-7256474506).

## Why

A playtest round trip still takes the maintainer's hands: stage the server, start the game, open the multiplayer menu, join the local test server, and type the line that loads the MCP pump. Checks that need more than one player can't run at all without a second person and a second device, so they are deferred as In-game checks ([cops-and-robbers#83](https://github.com/softbody-arcade/cops-and-robbers/issues/83)) or wait for a session with a friend. Every game on the base has such checks: joins, leaves, rejoins, several roles in one round.

On 2026-11-29 three clients joined the local test server from the maintainer's machine at once: the maintainer's account and two guests, each in its own user folder and launcher, started and joined by scripts. This design turns that experiment into tooling: one command stages the server, starts the clients a suite needs, joins them, and runs a suite that drives all of them and reports one result. The maintainer watches, and is asked only what a person has to judge.

## Goals

- **One command** starts a playtest: it stages the local test server, starts the extra clients the suite needs, starts the maintainer's own game, joins every client to the local test server, loads the MCP pump in each, and runs the suite.
- **One command without a suite** does the same for the maintainer's game alone: start, join, pump ([cops-and-robbers#137](https://github.com/softbody-arcade/cops-and-robbers/issues/137)). Another stops it.
- **Multi-client suites** in today's suite format: a suite names its clients by role, says what each one does, lets steps wait on each other, and treats leave, join and rejoin of any client, the maintainer's included, as ordinary steps. A role can also start the suite not yet joined, to test a first join during a round.
- **One report per run**: PASS, FAIL and SKIP lines as today, each naming the role whose client observed it, plus a list of the screenshot checks the agent judged, for the maintainer to skim.
- **Watched runs**: questions a person must answer appear in the Arcade Playtest app in the maintainer's game, as today.
- **The first real suites**: the gap run of [cops-and-robbers#110](https://github.com/softbody-arcade/cops-and-robbers/issues/110) with real clients in the roles, then the late joiner of [cops-and-robbers#83](https://github.com/softbody-arcade/cops-and-robbers/issues/83).
- **Docs** that tell a game how to add its own multi-client suites.

## Non-goals

- **Unattended runs.** The maintainer is at the PC; the suite may ask them things. Starting the maintainer's game while they are away is possible with this design but isn't a goal.
- **Converting today's questions.** About 25 questions in the Cops and Robbers suites ask the maintainer to drive, read a state or look at something. Most can be scripted or judged from a screenshot (see **What stays with the maintainer**), but each suite is converted in its own ticket later.
- **A bot that speaks the BeamMP protocol** without a game. Real game clients are the route; #43's bot option is dropped.
- **Other machines.** Every client runs on the machine that runs the command. A second device or a remote client is out of scope.
- **Second BeamMP accounts.** Extra clients are guests. A check where the same player comes back uses the maintainer's account.
- **Windows support.** The tooling targets the maintainer's Linux machine. The launcher trap it works around is Linux-only.
- **Two runs at once.** One conducted run at a time per machine.

## Anti-goals

Outcomes that would make this a failure even if the code worked:

- **A client reaches the live server, or a launcher other than its own.** Every join targets the staged local test server at `127.0.0.1` and its configured port, through a launcher on the same machine. Nothing in this tooling accepts another address, hostname or launcher.
- **Starting the game to play joins the test server.** The maintainer's game auto-joins only when the tooling asked for it, once, within minutes, and never on a normal start from Steam.
- **The maintainer's own user folder is damaged.** Nothing writes to it beyond the files the playtest installer records, a join request that is removed when used or expired, and MCP screenshots that are moved out at once (see **Screenshots**). The BeamMP launcher's habit of clearing `mods/multiplayer` must never reach the maintainer's folder from an extra client (see **Isolation**).
- **Leftovers.** A finished, failed, interrupted or killed run leaves no extra clients, launchers or join requests behind. The maintainer's game stays running.
- **A run that hangs.** Every wait and every call to a client has a deadline; a question nobody answers is skipped when its time runs out.
- **Results that lie about who checked them.** A screenshot judged by the agent is never reported as a plain PASS; it carries its own mark until the maintainer decides otherwise.
- **Extra clients that slow the maintainer's game so much that what they watch isn't real.** The run reports the frame rate of the maintainer's game, and the extra clients run at low settings.

## Decisions (the maintainer's, 2026-11-29)

- Build #137 and #43's "second game instance" route together as one playtest-clients workflow.
- **Full multi-client suites**: one suite drives every client and reports one result. Not just extra bodies, and not only ad-hoc control.
- **Watched**: the maintainer is at the PC, the way playtests work now. As much as possible is automated; what truly needs eyes, ears or feel stays with the maintainer.
- **Screenshot checks judged by the agent are marked "checked by agent"** with their screenshot, for the maintainer to skim after the run, until the agent's calls have proven reliable.
- **The conductor runs outside the game** and keeps today's suite format. The maintainer rejected running it inside their own client because their client may itself have to leave and rejoin.
- **Rejoin checks use three clients**, because a round only starts with two players. For "the same player comes back", the maintainer's account leaves and rejoins while the guests keep the round going.
- **The maintainer's client spectates by default.** A suite gives it a role only when the check needs the account or a human. This was proposed in the conversation and accepted.
- **An open game is restarted:** when `make game` or `make playtest` starts while the maintainer's game is open, the tool closes it and starts it again through Steam, rather than reusing it or asking the maintainer to close it.

## How it works

### The parts

| Part | Where | What it does |
|---|---|---|
| Client manager | arcade-base `probes/playtest/clients` | Creates, checks, starts, stops and rejoins extra clients; starts and stops the maintainer's game through Steam |
| Join kit | arcade-base `probes/playtest/client/` (installed by `install.sh`) | In each client, at startup: validates a join request, loads the event recorder and the MCP pump, logs in (a guest logs in as a guest), joins the staged server, and answers who it is |
| Conductor | arcade-base `probes/playtest/conductor/` | Runs a suite on the PC under LuaJIT with today's runner, drives every client over MCP, handles lifecycle steps, collects screenshots, writes the report |
| In-game runner and app | arcade-base `probes/playtest/client/` (exists) | Runs single-client suites as today; in a conducted run it shows the status and questions in the maintainer's game and passes the answers back |
| Make targets and suites | each game (Cops and Robbers first) | `make playtest SUITE=…`, `make game`, `make game-stop`; the game's multi-client suites |

The conductor and client manager use the `ARCADE_BASE` checkout, as `make start-test PLAYTEST=1` already does, so none of this waits for a base release or a pin move.

### Clients

A run has one **own** client (the maintainer's game, signed in to their BeamMP account) and up to two **extra** clients (guests). Three clients in total fit the maintainer's GPU (16 GB VRAM: about 14 GB used with three); the limit is a setting with a default of three.

**Extra clients** are kept between runs, so their setup cost is paid once:

- Each has a user folder `~/.local/share/BeamNG-arcade/<name>/current/` and a launcher folder `~/.local/share/BeamNG-arcade/<name>/launcher/` (folder names: builder's choice; the layout is the one proven on 2026-11-29).
- Ports per extra client `k` (1, 2, …): launcher `4444 + 2k` (the launcher also takes the next port); MCP `29400 + 20(k − 1)`. BeamNG treats `-mcpport` as the first of 20 ports it tries, so these ranges never overlap each other or the own client's 29292 to 29311. A client is still only trusted after it identifies itself (see **Identity**).
- The client manager runs each extra launcher and game in a private user and mount namespace that bind-mounts the client's folder over the path the launcher hardcodes (see **Launcher facts**). A failed bind mount stops the start before the launcher or game runs. The game runs straight from `BinLinux` with `-nosteam -mcpport <port>`.
- Settings the manager writes before the first start: `launcherPort`, no `launcherIp` (removed if present), `enableMcp`, Lowest graphics, windowed 1280×720, a 20 fps limit while in the background, and BeamMP's terms accepted. A new folder is seeded from an existing extra client's `settings/` when one exists, which skips the game's first-drive intro. Without one, the first start shows the intro once and the manager says so.

**The own client** is the maintainer's normal game:

- Started with `steam -applaunch 284160 -arcadeLaunch <launch ID>`, so Steam's launch options apply: on the maintainer's machine these run `~/.local/bin/beammp-steam`, which starts the launcher next to the game and stops it when the game quits. The extra argument reaches the game and ties the start to its join request (see **Joining**).
- Before the start, the client manager reads, without changing them, the own user folder's `launcherPort` (must be unset or 4444) and `launcherIp` (unset or `127.0.0.1`), and stops with a clear message otherwise. After the start it checks that the launcher answering on 4444 belongs to the game it just started (a child of the same Steam launch), and that the game's command line has no `-mcpremote`; if either check fails, it closes the game again and stops.
- Joined through a **join request** (see **Joining**) that the join kit uses once and deletes. Without a valid request and the matching `-arcadeLaunch` argument, the kit does nothing, so a normal start from Steam is a normal game.
- Stopped by ending the game process. The `beammp-steam` wrapper takes its launcher down with it.
- **An already-running game** is closed and started again through Steam by `make game` and `make playtest`, whatever it was doing. The maintainer chose this over reusing it or asking first, so back-to-back runs need no hands. The command says so before it closes the game. `make game-stop` ends the game whether or not the tool started it.

### Isolation

Before any write into an extra client's folder, before installing into it, and before starting its launcher, the client manager checks, with fully resolved paths:

- the extra client's folder, and each path the launcher or installer writes (`mods`, `mods/multiplayer`, `settings`, `lua`, `scripts`, `screenshots`), contains no symbolic link and resolves outside the maintainer's user folder `~/.local/share/BeamNG/BeamNG.drive/`;
- the maintainer's user folder doesn't resolve inside the extra client's folder either.

Resolved paths can hide a bind mount, so the manager also compares device and inode numbers: no writable destination of an extra client may be the same directory as, or sit on a mount of, any directory in the maintainer's folder, and no mount point may exist anywhere under the extra client's folder before the manager's own bind mount.

Any failure stops the start with the offending path. Inside the namespace, the manager checks that the bind mount took effect before running the launcher: the hardcoded path must show the extra client's folder, identified by a marker file the manager wrote there.

### Joining

The join kit is a startup script (`scripts/arcadePlaytest/modScript.lua`, which the game loads from any user folder) plus a small extension, both installed by `install.sh`. At game start it:

1. **Reads the join request.** A file in the user folder with the run ID, the role, a launch ID, the launcher port, the server port, an expiry time, and the events to record. The client manager writes a new one, with a new launch ID, right before each start of a game. The game must have been started with `-arcadeLaunch <launch ID>` naming the same launch ID; a normal start from Steam has no such argument. The own client's request also expires two minutes after it was written, and the client manager deletes it if the game hasn't used it by then. No request, an expired request, a malformed one, or a launch ID that doesn't match the game's argument: the kit stops here and does nothing else, not even loading the pump.
2. **Checks the setup, failing closed:** the game was not started with `-mcpremote` (which would expose MCP on all interfaces); `launcherIp` is unset or exactly `127.0.0.1`; `launcherPort` equals the request's launcher port; the request names `127.0.0.1`. Hostnames are not accepted.
3. **Loads the event recorder** (see **Recording**) and **the MCP pump** (today's `cnrMcpPump`, moved into the base under a base name). The pump keeps MCP answering only while the client is in a BeamMP session with the requested server, at exactly `127.0.0.1` and the requested port.
4. **Waits for the launcher connection,** retrying `MPCoreNetwork.connectToLauncher()` every few seconds for up to two minutes: a freshly restarted launcher can't bind its port for about a minute, and the game itself gives up after about 20 seconds.
5. **Logs in** when not logged in: an account client is logged in by its launcher's saved key; a guest calls `MPCoreNetwork.login()` with no arguments.
6. **Joins:** `MPCoreNetwork.connectToServer('127.0.0.1', <port>, <name>, true)`. For the own client it then deletes the request.
7. **Logs every stage** with one tag, so the conductor and a person reading `beamng.log` can see where a join stopped.

A role that starts the suite **not yet joined** still has its game running with the kit loaded, but its request says to wait: the kit stays connected to the launcher and records events, and joins when the conductor tells it to over MCP.

### Identity

Every MCP answer is checked before it is trusted. The join kit exposes the client's run ID, role, launch ID and user folder. After each connect and each restart, the conductor asks for them and refuses a client whose answer doesn't match the run, the role and the launch ID of the start it just made. A previous game of the same role has an older launch ID, so it can't pass for the new one. That covers an MCP port that fell back to a neighbouring port, an old game still running, and a client from an earlier run.

### Recording

A watcher that lives in a client is lost when that client restarts, and a late joiner's first events arrive while it joins. So the join kit loads an **event recorder** at game start, before any join, recording the events the join request lists (with the game time and the BeamMP session they arrived in). A suite declares those events per role, for example `joiner = {'extra', joined = false, record = {'cnr_spectate'}}`; the conductor writes them into each request it issues. An event a role didn't declare is only seen from the moment the suite calls `listen` for it. The conductor reads and clears the record over MCP. After a restart the kit loads it again before joining, so the first events of a rejoin are never missed. Suite-specific watchers for frame timing (a flash, a catch, a reset) are loaded with `lua()` and report the same way, and a suite reloads them after a restart.

### The conductor

The conductor is a LuaJIT program on the PC. It runs as a transient user service (`systemd-run --user`) named for the run, so a second run is refused while one is active, and so the extra clients can be bound to it (see **Start and finish**). It loads the suite and its helper modules from the run's snapshot (see **The suite source**) and runs it with today's `runner.lua`, given a host `env`:

| Runner hook | In the game today | In the conductor |
|---|---|---|
| `line` | log and results file | the report file on the PC, which is authoritative; the own client's results file is a mirror (below) |
| `status` | `guihooks.trigger('ArcadePlaytestStatus', …)` | the same call in the own client over MCP, at most a few times a second |
| `send` | `TriggerServerEvent` | `TriggerServerEvent` in the own client |
| `listen` / `remove` | `AddEventHandler` | the own client's event recorder, read by polling |
| `decode` | `jsonDecode` | a JSON decoder on the PC |
| `toast` | `ui_message` | the same in the own client |

**The mirror.** The conductor rewrites the own client's `settings/arcade-playtest/<suite>.txt` in full from the host report, and logs the new lines there, whenever lines were added and the own client answers. While the own client is away (during its rejoin) nothing is sent; when it is back the next rewrite catches it up. Nothing is lost or written twice, because the host report is the only source.

The runner gets one small addition: an optional `env.context(ctx)` hook, called when a run starts, through which the conductor adds `ctx.client` and the role-aware checks. Everything else in `runner.lua` stays as it is, and the in-game runner simply doesn't provide the hook.

The conductor ticks about ten times a second and passes the real elapsed time as `dt`. **Deadlines:** in a conducted run, a step without a timeout gets a default (two minutes; five for a question), and every call to a client has its own short deadline, cleanup calls included, so a client that is away (for example the own client during its rejoin) can't stall the conductor.

**Roles.** A suite declares its clients next to its steps, with their starting state:

```lua
steps.clients = { runner = 'extra', cop = 'extra', you = {'own', joined = false, record = {'cnr_spectate'}} }
```

`ctx.client(role)` returns a handle with:

- `lua(code)`: run GE Lua in that client. The code's result is JSON-encoded in the client and decoded on the PC, so booleans, numbers, strings and plain tables arrive intact; anything else, or an error, fails the step;
- `send(event, payload)`, `listen(event)` and `events(event)`: the same as `ctx.send` and `ctx.listen`, in that client, through its recorder;
- `check(name, ok, detail)`, `pass`, `fail`, `skip`: a result observed in that client, reported with its role;
- `shot(label)`: a screenshot (see **Screenshots**);
- `leave()`, `join()`, `rejoin()`: lifecycle, through the client manager. `leave` is done when the server has dropped the client and the client reports no session; `join` when the client is synced on the server and identifies itself; `rejoin` restarts the game and its launcher, then joins;
- `joined()`: true once the client is synced and identified;
- `name()`: the client's current BeamMP name, which for a guest changes on every rejoin.

Helpers build steps from these, in the style of today's helpers: for example `h.rejoin('cop')` (one step that waits until the cop is back) and `h.look(name, role, question)` (a screenshot check). Today's `ctx.send`, `ctx.listen` and `ctx.check` keep working and mean the own client; their lines carry the role `you`.

**Single-client suites.** A suite without `steps.clients` runs the way it does today: the conductor starts and joins the own client and starts the suite in the in-game runner. Today's suites call game globals directly, so they keep running inside the game. For a conducted start, `arcadePlaytest.run` takes an invocation ID and a default question timeout (five minutes, applied to an ask without one). It answers whether the suite started, and writes the invocation ID into the results file's first line and into its summary. The conductor accepts only a summary with its own invocation ID, so a results file left from an earlier run can't pass as this one. The wait ends with a FAIL when the suite didn't start, when the game process is gone, or after an overall deadline from the suite's steps.

**Questions.** An ask step works as today: its status shows in the Arcade Playtest app in the maintainer's game, with Pass, Fail and Skip. The in-game extension gets a **relay mode** for conducted runs: it doesn't run a suite itself, it shows the status the conductor sends, and it keeps the maintainer's answer until the conductor collects it and passes it to the runner. While the own client is rejoining, a pending question waits; its timeout still counts.

### Screenshots

`shot(label)` takes a screenshot in that client the way MCP `screenshot` does, but through the join kit, which waits for the game's own save result for that capture. The game writes the file asynchronously under `screenshots/mcp/` in that client's user folder; this is the one write into the maintainer's folder beyond the installer's files and the join request. Once the kit reports the save as done, the conductor maps the path to the client's real folder (for an extra client, the folder behind its namespace), checks that the file is a complete image, moves it into the run's folder under the role and label, and deletes the original. A failed or missing save result fails the step. Two clients capturing at the same moment can't mix up their files, because each is read from its own folder.

**Screenshot checks.** `h.look(name, role, question)` takes a screenshot and writes a `LOOK` line with the question and the screenshot, counting as neither a pass nor a fail. The conductor never decides a `LOOK` itself.

### Start and finish

**Ownership comes first.** `make playtest` and `make game` take a machine-wide lock (a lock file held for the whole run) before anything else, staging included, so a second command stops before it can touch the server or any client.

At the start the conductor checks that the local test server's service is active and that its configured port is the one in every join request. It then starts the clients the suite declares, each as a user service bound to the conductor's own service (`BindsTo=`), so **systemd stops every extra client when the conductor stops for any reason**, killed included. It waits until each client that starts joined has joined and identified itself, records the own client's frame rate, and runs the steps.

At the end, on a fatal error and on Ctrl-C, it runs the suite's cleanup, stops the extra clients, removes any join request that wasn't used, and writes the summary. A join request left behind after a kill is harmless: it expires within two minutes, and a normal Steam start never carries the `-arcadeLaunch` argument it would need. The maintainer's game stays running.

**Exit status:** `make playtest` fails when any step failed. `LOOK` lines don't change the exit status; they are listed as waiting for review.

### The suite source

`make start-test SHA=…` installs suites from a temporary archive of the selected commit. For a conducted run the game's command keeps that snapshot's suite folder (with its helper modules) in the run's folder, installs it into every client from there, and points the conductor at the same files. The report records the commit. The conductor never reads suites from the working checkout.

### The report

Each run gets a folder on the PC (inside the game checkout, git-ignored; location: builder's choice) holding:

- the report: the runner's lines, each with the role that observed it; the summary; the commit; the frame rate seen at the start; and **For the maintainer to skim**, the `LOOK` lines;
- the screenshots;
- the tail of each client's `beamng.log` and launcher log from the run, for diagnosis.

After the run, the agent session that started it reviews each `LOOK`, and writes **checked by agent: PASS** or **checked by agent: FAIL** next to it, with a one-line reason. When a person runs the command without an agent, the `LOOK` lines stay listed as not reviewed. The own client's `settings/arcade-playtest/<suite>.txt` gets the same lines as today, so the app and existing habits still work.

### What stays with the maintainer

From the current Cops and Robbers suites, sorted on 2026-11-29:

- **Can be scripted** (the maintainer only drove or positioned): hitching, bending and pulling the rig; driving downtown, to a straight road or a side street; crossing from streetlight to darkness; spawning a car after the reload check.
- **Can be read from state**: the weather-change notice, sight acquired or lost, Gridmap free of weather and errors, the saved layout, errors after the storm.
- **Can be judged from a screenshot, as checked by agent**: HUD and host panel visible, no clipped text, sky and HUD line changed, lightning present, storm gone.
- **Stays with the maintainer**: sound (rain under cover, thunder), motion and timing (the helicopter clearing roofs smoothly, the searchlight brightening over a second), clicks being swallowed, and any overall "does it feel right".

Converting these is later work (see **Non-goals**); the conductor provides everything it needs.

### Cops and Robbers

- `make playtest SUITE=<name>` runs `make start-test PLAYTEST=1` (with `ARCADE_BASE` and an optional `SHA`, as today), keeps the snapshot's suites for the run, and runs the conductor.
- `make game` starts the maintainer's game with a join request and the pump; `make game-stop` ends it. This is #137.
- `make clients-stop` stops any extra clients left running.
- The first multi-client suite runs #110's gap checks with a real runner and a real cop. Its steps come from the gap suite `cnr_110_gaps` on the #110 branch, and the four gaps listed on #110 are its checks. The second suite is #83's late joiner: the two extra clients play a round, the maintainer's client (`joined = false`) joins during it, and it must spectate the running round; its recorder catches the first spectator event.

## Launcher facts (proven 2026-11-29)

BeamMP-Launcher 2.8.1, native Linux build, BeamNG.drive 0.40.6, BeamMP Server 3.9.3:

- On Linux the launcher ignores `--user-path` and always uses `~/.local/share/BeamNG/BeamNG.drive/current/`. At startup it deletes every file except `beammp.zip` in that folder's `mods/multiplayer`, and on join it copies the server's mods there. A user and mount namespace that bind-mounts another folder over that path isolates an extra client completely: `unshare --user --map-root-user --mount`, then a nested `unshare --user --map-user=<uid> --map-group=<gid>`, so the launcher still resolves the normal home folder.
- The launcher listens on its port and the next one. Its `--port` overrides `Launcher.cfg`; the game's matching setting is `launcherPort`, and the game also reads `launcherIp`.
- A game restarted against a launcher that already had a server session hangs ("Connection still alive terminating"); restart the launcher too.
- A restarted launcher can't bind its port for about 60 seconds (no address reuse). It keeps retrying every second (its core network loop never returns) and binds once the port is free. The game stops trying after about 20 seconds (10 attempts), and the `beammp-steam` wrapper starts the game after waiting 30 seconds for the port. The join kit's retries bridge the gap.
- Guest login is `MPCoreNetwork.login()` with no arguments. Without a login the launcher sends no key and the server kicks the client "during authentication". A guest's name changes every time its launcher starts.
- The server drops the older of two sessions with the same name and guest flag ("Stale Client"), so one account can't be on twice.
- The game takes `-nosteam` and `-mcpport <port>` (the first of 20 ports it tries); `-mcpremote` makes MCP listen on all interfaces. A loose `scripts/<name>/modScript.lua` in the user folder loads at startup, and its extension stays loaded into the BeamMP session.
- MCP `run_lua` returns its result as a string, and `screenshot` writes asynchronously under `screenshots/mcp/` in the user folder.
- A fresh user folder starts with the game's first-drive intro; copying an existing `settings/` folder skips it.

## Engine assumptions to check

- **MCP in every client**: the pump keeps MCP answering in a BeamMP session on each extra client with its own `-mcpport`, and `run_lua` and `screenshot` work there. Only the own client's MCP was used so far.
- **`steam -applaunch` while Steam is running** starts the game with its launch options and returns at once, and the extra `-arcadeLaunch <id>` reaches the game's argument list (`args` in GE Lua) through the `beammp-steam` wrapper. If it doesn't, the fallback is the two-minute expiry alone, and the maintainer decides whether that window is acceptable.
- **The game's screenshot save result** can be observed per capture from GE Lua (`screenshot.lua` already receives it).
- **The relay-mode app** receives status from Lua sent by MCP the same way as from the in-game runner.
- **Screenshots of a background window** are taken correctly while it is unfocused and limited to 20 fps.
- **`BindsTo=` between two transient user services** stops the extra clients' game and launcher processes inside their namespaces when the conductor's service stops.
- **Frame rate**: the own client's frame rate with two extra clients running at Lowest stays playable on the maintainer's machine. Measured so far: GPU at 98% with three clients, but no frame rate.

## Order of work

1. **Client manager and join kit**: isolation checks, join requests, identity, extra clients that start, join, leave, rejoin and stop by command; the own client started through Steam and joined once. Delivers `make game` and `make game-stop` (#137).
2. **Conductor core**: the host env and `env.context` hook, the MCP client with deadlines, identity checks, roles and handles, start and finish under its service, the suite snapshot, the report.
3. **Lifecycle steps, recording and relay-mode questions**: `leave`, `join`, `rejoin` and late roles; the recorder; questions answered in the maintainer's app.
4. **Screenshots and screenshot checks** (`h.look`) and the review section of the report.
5. **Cops and Robbers**: `make playtest`, then the #110 gap suite with real clients, then #83's late joiner.
6. **Docs**: a page on writing multi-client suites, and updates to the playtest README.

## Automated acceptance

- **Runner:** the existing runner tests still pass; new tests cover the `env.context` hook and the conductor's env (its `line`, `status`, `send`, `listen`, `decode` and `toast` against a fake MCP client), and the in-game env's relay mode.
- **Join kit**, with stubbed `MPCoreNetwork` and settings: it does nothing without a request, with an expired or malformed one, without the matching `-arcadeLaunch` argument, or when started with `-mcpremote`; it refuses a `launcherPort` that differs from the request; it refuses a `launcherIp` that isn't `127.0.0.1`, a request naming a hostname or another address, and a misleading name such as `127.example`; it logs in a guest before connecting; it deletes a one-time request after use; it keeps retrying the launcher connection for its full window.
- **Client manager**, with a temporary home: ports for clients 1 to 3 don't overlap, MCP fallback ranges included; it writes settings only into the extra client's folder and removes `launcherIp`; it refuses an extra folder whose root, or a linked `mods/multiplayer` or other descendant, resolves into the maintainer's folder, or a bind mount of a maintainer directory placed under the extra folder; a sentinel file in a fake maintainer folder survives every refused start; a failed bind mount stops the start before the launcher runs; a second `make playtest` or `make game` stops at the lock before staging.
- **Conductor**, with a fake MCP client and a fake client manager: each lifecycle step calls the manager once, `leave` waits for "dropped", `join` and `rejoin` wait for "synced and identified", and each times out with a FAIL; a client answering with the wrong run, role or launch ID is refused, including the previous game of the same role; an event a role declared and that arrives before the conductor's first poll is delivered; a single-client suite that fails to load, with a PASS results file from an earlier run present, ends in a FAIL; the own client's results file catches up after its rejoin without lost or doubled lines; a step without a timeout gets the default; a stalled call hits its deadline; `lua()` returns `false` as false and tables intact.
- **Suite source:** with different contents for the same suite at the checkout's HEAD and at the staged `SHA`, the run uses the staged one and the report names its commit.
- **Screenshots:** two fake clients producing the same file name at once end up as two correct files in the run's folder, and the originals are gone; a file whose save result hasn't arrived is never moved.
- The installer records the new files and refuses foreign ones, as today.
- `make test` and `make privacy` in arcade-base; `make test` in Cops and Robbers.

## In-game checks

Run by the maintainer, watched:

1. `make game` from a closed game: within two minutes the game is on the local test server, with MCP answering. `make game` again with the game open: it says so, closes the game and brings it back on the server. Then start the game from Steam normally: it does not join.
2. A conducted run with two extra clients: the app shows each step; one question appears and the maintainer's answer reaches the report.
3. A rejoin of an extra client and of the own client during a round: each comes back within two minutes, and the round survives because the other two clients stay.
4. Ctrl-C in the middle of a run, and separately killing the conductor's service: in both cases the extra clients stop, the maintainer's game keeps running, and no join request is used later.
5. A rejoin while the previous launcher port is still blocked: the client still joins, within two minutes.
6. The #110 gap suite and the #83 late-joiner suite pass with real clients, or fail with a clear line saying which role saw what.

## Choices left to the builder

- The conductor's MCP client: `curl` as a subprocess (LuaJIT on the machine has no socket library) or another way that adds no dependency the doctor can't check.
- Folder names for extra clients and run reports, the join request's file name and format, the service names, and the log tag.
- How the client manager detects "synced" and "dropped": the server log, the client's MCP, or both.
- How often status is sent to the app, as long as the app stays current within half a second.
- Whether `make clients-stop` lives in the game or only in the base's client manager.

## Approaches considered

1. **Conductor outside the game, today's suite format (chosen).** The runner runs on the PC and drives every client over MCP; lifecycle lives in the same program. It survives the own client leaving and rejoining, keeps one suite format and one runner, and lets the agent drive any client by hand while writing a suite. Cost: new host-side code, a small hook in the runner, and every step talks to the clients over MCP, the channel #137 needs anyway.
2. **The own client's runner conducts.** The in-game runner grows roles and reaches the guests through their MCP from inside the game, with a helper outside for lifecycle. Rejected by the maintainer: when the own client has to leave and rejoin, the conductor quits with it.
3. **A runner in every client, coordinated through the server.** A playtest-only server plugin relays commands as BeamMP events. Exact timing everywhere, but test code on the server that must never ship, a lost runner whenever a guest disconnects, and lifecycle still needs a helper outside.
4. **A bot client that speaks the BeamMP protocol** (#43's first idea). Dropped: real clients joined on the first day, and a bot can't show what a player sees.
