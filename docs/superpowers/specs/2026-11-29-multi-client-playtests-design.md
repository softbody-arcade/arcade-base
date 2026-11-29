# Multi-client playtests: one command, several local clients, one suite

Tickets: [arcade-base#43](https://github.com/softbody-arcade/arcade-base/issues/43) (play multi-player scenarios without a second person) and [cops-and-robbers#137](https://github.com/softbody-arcade/cops-and-robbers/issues/137) (start the game, join the local server and load the MCP pump with one command), built together ([decision on #137](https://github.com/softbody-arcade/cops-and-robbers/issues/137#issuecomment-7256478154)). Experiment that proved the route: [findings on #43](https://github.com/softbody-arcade/arcade-base/issues/43#issuecomment-7256474506).

## Why

A playtest round trip still takes the maintainer's hands: stage the server, start the game, open the multiplayer menu, join the local test server, and type the line that loads the MCP pump. Checks that need more than one player can't run at all without a second person and a second device, so they are deferred as In-game checks ([cops-and-robbers#83](https://github.com/softbody-arcade/cops-and-robbers/issues/83)) or wait for a session with a friend. Every game on the base has such checks: joins, leaves, rejoins, several roles in one round.

On 2026-11-29 three clients joined the local test server from the maintainer's machine at once: the maintainer's account and two guests, each in its own user folder and launcher, started and joined by scripts. This design turns that experiment into tooling: one command stages the server, starts the clients a suite needs, joins them, and runs a suite that drives all of them and reports one result. The maintainer watches, and is asked only what a person has to judge.

## Goals

- **One command** starts a playtest: it stages the local test server, starts the extra clients the suite needs, starts the maintainer's own game, joins every client to the local test server, loads the MCP pump in each, and runs the suite.
- **One command without a suite** does the same for the maintainer's game alone: start, join, pump ([cops-and-robbers#137](https://github.com/softbody-arcade/cops-and-robbers/issues/137)). Another stops it.
- **Multi-client suites** in today's suite format: a suite names its clients by role, says what each one does, lets steps wait on each other, and treats leave, join and rejoin of any client, the maintainer's included, as ordinary steps.
- **One report per run**: PASS, FAIL and SKIP lines as today, each naming the role whose client saw it, plus a list of the screenshot checks the agent judged, for the maintainer to skim.
- **Watched runs**: questions a person must answer appear in the Arcade Playtest app in the maintainer's game, as today.
- **The first real suite**: the gap run of [cops-and-robbers#110](https://github.com/softbody-arcade/cops-and-robbers/issues/110) with real clients in the roles, then the late joiner of [cops-and-robbers#83](https://github.com/softbody-arcade/cops-and-robbers/issues/83).
- **Docs** that tell a game how to add its own multi-client suites.

## Non-goals

- **Unattended runs.** The maintainer is at the PC; the suite may ask them things. Starting the maintainer's game while they are away is possible with this design but isn't a goal.
- **Converting today's questions.** About 25 questions in the Cops and Robbers suites ask the maintainer to drive, read a state or look at something. Most can be scripted or judged from a screenshot (see **What stays with the maintainer**), but each suite is converted in its own ticket later.
- **A bot that speaks the BeamMP protocol** without a game. Real game clients are the route; #43's bot option is dropped.
- **Other machines.** Every client runs on the machine that runs the command. A second device or a remote client is out of scope.
- **Second BeamMP accounts.** Extra clients are guests. A check where the same player comes back uses the maintainer's account.
- **Windows support.** The tooling targets the maintainer's Linux machine. The launcher trap it works around is Linux-only.

## Anti-goals

Outcomes that would make this a failure even if the code worked:

- **A client reaches the live server.** Every join targets the local test server on the loopback address. Nothing in this tooling accepts another address.
- **Starting the game to play joins the test server.** The maintainer's game auto-joins only when the tooling asked for it, once, and never on a normal start from Steam.
- **The maintainer's own user folder is damaged.** Nothing writes to it beyond the files the playtest installer already records, plus a one-time join request that is removed when used. The BeamMP launcher's habit of clearing `mods/multiplayer` must never reach the maintainer's folder from an extra client (see **Launcher facts**).
- **Leftovers.** A finished, failed or interrupted run leaves no extra clients, launchers or join requests behind. The maintainer's game stays running.
- **A run that hangs.** Every wait has a timeout; a question nobody answers is skipped when its time runs out.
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

## How it works

### The parts

| Part | Where | What it does |
|---|---|---|
| Client manager | arcade-base `probes/playtest/clients` | Creates, starts, stops and rejoins extra clients; starts and stops the maintainer's game through Steam |
| Join and pump kit | arcade-base `probes/playtest/client/` (installed by `install.sh`) | In each client: loads at startup, logs in (a guest logs in as a guest), joins the requested loopback server, keeps the MCP server running in the BeamMP session |
| Conductor | arcade-base `probes/playtest/conductor/` | Runs a suite on the PC under LuaJIT with today's runner, drives every client over MCP, handles lifecycle steps, collects screenshots, writes the report |
| In-game runner and app | arcade-base `probes/playtest/client/` (exists) | Still runs single-client suites as today; in a conducted run it shows the status and questions in the maintainer's game and passes the answers back |
| Make targets and suites | each game (Cops and Robbers first) | `make playtest SUITE=…`, `make game`, `make game-stop`; the game's multi-client suites |

The conductor and client manager use the `ARCADE_BASE` checkout, as `make start-test PLAYTEST=1` already does, so none of this waits for a base release or a pin move.

### Clients

A run has one **own** client (the maintainer's game, signed in to their BeamMP account) and up to two **extra** clients (guests). Three clients in total fit the maintainer's GPU (16 GB VRAM: about 14 GB used with three); the limit is a setting with a default of three.

**Extra clients** are kept between runs, so their setup cost is paid once:

- Each has a user folder `~/.local/share/BeamNG-arcade/<name>/current/` and a launcher folder `~/.local/share/BeamNG-arcade/<name>/launcher/` (folder names: builder's choice; the layout is the one proven on 2026-11-29).
- Ports per extra client `k` (1, 2, …): launcher `4444 + 2k` (the launcher also takes the next port), MCP `29292 + k`. The own client keeps 4444 and 29292.
- The client manager runs each extra launcher and game in a private user and mount namespace that bind-mounts the client's folder over the path the launcher hardcodes (see **Launcher facts**). The game runs straight from `BinLinux` with `-nosteam -mcpport <port>`.
- Settings the manager writes before the first start: `launcherPort`, `enableMcp`, Lowest graphics, windowed 1280×720, a 20 fps limit while in the background, and BeamMP's terms accepted. A new folder is seeded from an existing extra client's `settings/` when one exists, which skips the game's first-drive intro. Without one, the first start shows the intro once and the manager says so.
- Each extra client runs as a user service (`systemd-run --user`), named after its client, so it outlives the shell that started it and can be stopped by name.

**The own client** is the maintainer's normal game:

- Started with `steam -applaunch 284160`, so Steam's launch options apply: on the maintainer's machine these run `~/.local/bin/beammp-steam`, which starts the launcher next to the game and stops it when the game quits. The client manager checks that a launcher answers on port 4444 after the start, and stops with a clear message if none does.
- Joined through a **one-time join request**: a small file in the user folder naming the loopback port. The join kit uses it once and deletes it. Without the file, the kit does nothing, so a normal start from Steam is a normal game.
- Stopped by ending the game process. The `beammp-steam` wrapper takes its launcher down with it.

### Joining

The join kit is a startup script (`scripts/arcadePlaytest/modScript.lua`, loaded by the game from any user folder) plus a small extension, both installed by `install.sh`:

1. Load the MCP pump (today's `cnrMcpPump`, moved into the base under a base name).
2. Read the join request. Extra clients have a permanent one; the own client's is one-time. No request, no join.
3. Wait for the launcher connection. Retry `MPCoreNetwork.connectToLauncher()` every few seconds for up to two minutes, because a freshly restarted launcher can't bind its port for about a minute while the game gives up after about 20 seconds.
4. Log in when not logged in: an account client is logged in by its launcher's saved key; a guest calls `MPCoreNetwork.login()` with no arguments.
5. Call `MPCoreNetwork.connectToServer(<loopback>, <port>, <name>, true)`. The kit refuses any address that isn't loopback.
6. Log every stage with one tag, so the conductor and a person reading `beamng.log` can see where a join stopped.

### The conductor

The conductor is a LuaJIT program on the PC. It loads the suite file from the game's suite folder and runs it with **today's `runner.lua`, unchanged**. The runner already takes its game hooks from outside (`engine.new(env)`), so the conductor gives it a host `env`:

| Runner hook | In the game today | In the conductor |
|---|---|---|
| `line` | log and results file | report file on the PC, and the same line in the own client's log and results file |
| `status` | `guihooks.trigger('ArcadePlaytestStatus', …)` | the same call in the own client over MCP, at most a few times a second |
| `send` | `TriggerServerEvent` | `TriggerServerEvent` in the own client |
| `listen` / `remove` | `AddEventHandler` | an event recorder in the own client, read by polling |
| `toast` | `ui_message` | the same in the own client |

The conductor ticks about ten times a second and passes the real elapsed time as `dt`.

**Roles.** A suite declares its clients next to its steps, for example:

```lua
steps.clients = { you = 'own', runner = 'extra', cop = 'extra' }
```

`ctx.client(role)` returns a handle with:

- `lua(code)`: run GE Lua in that client and return its result (MCP `run_lua`);
- `send(event, payload)` and `listen(event)` / `events(event)`: the same as `ctx.send` and `ctx.listen`, in that client;
- `shot(label)`: a screenshot, copied into the run's folder (MCP `screenshot`);
- `leave()`, `join()`, `rejoin()`: lifecycle, through the client manager; `rejoin` restarts the game and its launcher, then joins again;
- `joined()`: true once the client is synced on the server and its MCP answers;
- `name()`: the client's current BeamMP name, which for a guest changes on every rejoin.

Helpers build steps from these, in the style of today's helpers: for example `h.rejoin('cop')` (one step that waits until the cop is back) and `h.look(name, role, question)` (a screenshot check, below). Today's `ctx.send` and `ctx.listen` keep working and mean the own client.

**Watchers.** A check that needs frame timing (a flash, a catch, a reset) loads a small watcher into the client with `lua()`. The watcher records what it saw with game timestamps, and the conductor reads the record. Precision then doesn't depend on the conductor's tick.

**Questions.** An ask step works as today: its status shows in the Arcade Playtest app in the maintainer's game, with Pass, Fail and Skip. The in-game extension gets a **relay mode** for conducted runs: it doesn't run a suite itself, it shows the status the conductor sends, and it keeps the maintainer's answer until the conductor collects it and passes it to the runner. While the own client is rejoining, a pending question waits; its timeout still counts.

**Screenshot checks.** `h.look(name, role, question)` takes a screenshot in that client and writes a `LOOK` line with the question and the screenshot path, counting as neither a pass nor a fail. After the run, the agent session that started it reviews each `LOOK`, writes its verdict next to it as **checked by agent: PASS** or **checked by agent: FAIL** with a one-line reason, and lists them under **For the maintainer to skim** at the end of the report. The conductor never decides a `LOOK` itself.

**Start and finish.** At the start the conductor checks that the local test server's service is active and that every address is loopback. It then starts the clients the suite declares, waits until each has joined and its MCP answers, records the own client's frame rate, and runs the steps. At the end, on a fatal error and on Ctrl-C, it runs the suite's cleanup, stops the extra clients it started, removes any unused join request, and writes the summary. The maintainer's game stays running.

### The report

Each run gets a folder on the PC (inside the game checkout, git-ignored; location: builder's choice) holding:

- the report: the runner's lines, each prefixed with the role whose client the step drove, the summary, the frame rate seen at the start, and **For the maintainer to skim**;
- the screenshots;
- the tail of each client's `beamng.log` and launcher log from the run, for diagnosis.

The own client's `settings/arcade-playtest/<suite>.txt` gets the same lines as today, so the app and existing habits still work.

### What stays with the maintainer

From the current Cops and Robbers suites, sorted on 2026-11-29:

- **Can be scripted** (the maintainer only drove or positioned): hitching, bending and pulling the rig; driving downtown, to a straight road or a side street; crossing from streetlight to darkness; spawning a car after the reload check.
- **Can be read from state**: the weather-change notice, sight acquired or lost, Gridmap free of weather and errors, the saved layout, errors after the storm.
- **Can be judged from a screenshot, as checked by agent**: HUD and host panel visible, no clipped text, sky and HUD line changed, lightning present, storm gone.
- **Stays with the maintainer**: sound (rain under cover, thunder), motion and timing (the helicopter clearing roofs smoothly, the searchlight brightening over a second), clicks being swallowed, and any overall "does it feel right".

Converting these is later work (see **Non-goals**); the conductor provides everything it needs.

### Cops and Robbers

- `make playtest SUITE=<name>` runs `make start-test PLAYTEST=1` (with `ARCADE_BASE` and an optional `SHA`, as today), installs the suites into every client, and runs the conductor.
- `make game` starts the maintainer's game with a one-time join request and the pump; `make game-stop` ends it. This is #137.
- `make clients-stop` stops any extra clients left running.
- The first multi-client suite runs #110's gap checks with a real runner and a real cop. Its steps come from the gap suite `cnr_110_gaps` on the #110 branch, and the four gaps listed on #110 are its checks. The second suite is #83's late joiner: two clients play a round, a third joins during it, and it must spectate the running round.

## Launcher facts (proven 2026-11-29)

BeamMP-Launcher 2.8.1, native Linux build, BeamNG.drive 0.40.6, BeamMP Server 3.9.3:

- On Linux the launcher ignores `--user-path` and always uses `~/.local/share/BeamNG/BeamNG.drive/current/`. At startup it deletes every file except `beammp.zip` in that folder's `mods/multiplayer`, and on join it copies the server's mods there. A user and mount namespace that bind-mounts another folder over that path isolates an extra client completely: `unshare --user --map-root-user --mount`, then a nested `unshare --user --map-user=<uid> --map-group=<gid>`, so the launcher still resolves the normal home folder.
- The launcher listens on its port and the next one. Its `--port` overrides `Launcher.cfg`; the game's matching setting is `launcherPort`.
- A game restarted against a launcher that already had a server session hangs ("Connection still alive terminating"); restart the launcher too.
- A restarted launcher can't bind its port for about 60 seconds (no address reuse), and the game stops trying after about 20 seconds (10 attempts).
- Guest login is `MPCoreNetwork.login()` with no arguments. Without a login the launcher sends no key and the server kicks the client "during authentication". A guest's name changes every time its launcher starts.
- The server drops the older of two sessions with the same name and guest flag ("Stale Client"), so one account can't be on twice.
- The game takes `-nosteam` and `-mcpport <port>`; a loose `scripts/<name>/modScript.lua` in the user folder loads at startup and its extension stays loaded into the BeamMP session.
- A fresh user folder starts with the game's first-drive intro; copying an existing `settings/` folder skips it.

## Engine assumptions to check

- **MCP in every client**: the pump keeps MCP answering in a BeamMP session on each extra client with its own `-mcpport`, and `run_lua` and `screenshot` work there. Only the own client's MCP was used so far.
- **`steam -applaunch` while Steam is running** starts the game with its launch options and returns at once.
- **The relay-mode app** receives status from Lua sent by MCP the same way as from the in-game runner.
- **Screenshots of a background window** are taken correctly while it is unfocused and limited to 20 fps.
- **Frame rate**: the own client's frame rate with two extra clients running at Lowest stays playable on the maintainer's machine. Measured so far: GPU at 98% with three clients, but no frame rate.

## Order of work

1. **Client manager and join kit**: extra clients start, join, leave, rejoin and stop by command; the own client starts through Steam and joins once. Delivers `make game` and `make game-stop` (#137).
2. **Conductor core**: the host env for `runner.lua`, the MCP client, roles and handles, start and finish, the report.
3. **Lifecycle steps and relay-mode questions**: `leave`, `join`, `rejoin` for any client, and questions answered in the maintainer's app.
4. **Screenshot checks** (`h.look`) and the review section of the report.
5. **Cops and Robbers**: `make playtest`, then the #110 gap suite with real clients, then #83's late joiner.
6. **Docs**: a page on writing multi-client suites, and updates to the playtest README.

## Automated acceptance

- The conductor's host env passes the same runner tests as the in-game env (`tests/runner_test.lua` run against both).
- Role handles, lifecycle steps and `LOOK` lines are tested with a fake MCP client and a fake client manager: each lifecycle step calls the manager once, waits for `joined()`, and times out with a FAIL.
- The join kit refuses a non-loopback address, does nothing without a join request, deletes a one-time request after use, and logs in a guest before connecting (tested with stubbed `MPCoreNetwork`).
- The client manager refuses to start an extra client whose folder is the maintainer's own user folder, computes ports without collisions, and writes its settings only into the extra client's folder (tested with a temporary home).
- The installer records the new files and refuses foreign ones, as today.
- `make test` and `make privacy` in arcade-base; `make test` in Cops and Robbers.

## In-game checks

Run by the maintainer, watched:

1. `make game` from a closed game: within two minutes the game is on the local test server, with MCP answering. Then start the game from Steam normally: it does not join.
2. A conducted run with two extra clients: the app shows each step; one question appears and the maintainer's answer reaches the report.
3. A rejoin of an extra client and of the own client during a round: each comes back within two minutes, and the round survives because the other two clients stay.
4. Ctrl-C in the middle of a run: the extra clients stop, the maintainer's game keeps running, no join request is left behind.
5. The #110 gap suite and the #83 late-joiner suite pass with real clients, or fail with a clear line saying which role saw what.

## Choices left to the builder

- The conductor's MCP client: `curl` as a subprocess (LuaJIT on the machine has no socket library) or another way that adds no dependency the doctor can't check.
- Folder names for extra clients and run reports, the join request's file name and format, and the log tag.
- How the client manager detects "synced": the server log, the client's MCP, or both.
- How often status is sent to the app, as long as the app stays current within half a second.
- Whether `make clients-stop` lives in the game or only in the base's client manager.

## Approaches considered

1. **Conductor outside the game, today's suite format (chosen).** The runner runs on the PC and drives every client over MCP; lifecycle lives in the same program. It survives the own client leaving and rejoining, keeps one suite format and one runner, and lets the agent drive any client by hand while writing a suite. Cost: new host-side code, and every step talks to the clients over MCP, the channel #137 needs anyway.
2. **The own client's runner conducts.** The in-game runner grows roles and reaches the guests through their MCP from inside the game, with a helper outside for lifecycle. Rejected by the maintainer: when the own client has to leave and rejoin, the conductor quits with it.
3. **A runner in every client, coordinated through the server.** A playtest-only server plugin relays commands as BeamMP events. Exact timing everywhere, but test code on the server that must never ship, a lost runner whenever a guest disconnects, and lifecycle still needs a helper outside.
4. **A bot client that speaks the BeamMP protocol** (#43's first idea). Dropped: real clients joined on the first day, and a bot can't show what a player sees.
