# Multi-client playtests: one command, several local clients, one suite

Tickets: [arcade-base#43](https://github.com/softbody-arcade/arcade-base/issues/43) (play multi-player scenarios without a second person) and [cops-and-robbers#137](https://github.com/softbody-arcade/cops-and-robbers/issues/137) (start the game, join the local server and load the MCP pump with one command), built together ([decision on #137](https://github.com/softbody-arcade/cops-and-robbers/issues/137#issuecomment-7256478154)). Experiment that proved the route: [findings on #43](https://github.com/softbody-arcade/arcade-base/issues/43#issuecomment-7256474506). Revised on 2026-11-29 after the plan review: suites run inside the games ([decision](https://github.com/softbody-arcade/arcade-base/issues/43#issuecomment-7257055997)).

## Why

A playtest round trip still takes the maintainer's hands: stage the server, start the game, open the multiplayer menu, join the local test server, and type the line that loads the MCP pump. Checks that need more than one player can't run at all without a second person and a second device, so they are deferred as In-game checks ([cops-and-robbers#83](https://github.com/softbody-arcade/cops-and-robbers/issues/83)) or run by hand with a second client the agent starts, as [cops-and-robbers#110](https://github.com/softbody-arcade/cops-and-robbers/issues/110)'s gap run would have needed: the maintainer restarting a guest game, typing its console line, and answering a question only because one client couldn't see the other's state. Every game on the base has such checks: joins, leaves, rejoins, several roles in one round.

On 2026-11-29 three clients joined the local test server from the maintainer's machine at once: the maintainer's account and two guests, each in its own user folder and launcher, started and joined by scripts. This design turns that experiment into tooling: one command stages the server, starts the clients a suite needs, runs each client's part of the suite inside that client, carries out what the suite asks of the clients (a rejoin, a signal from one client to another), and reports one merged result. The maintainer watches, and is asked only what a person has to judge.

## Goals

- **One command** starts a playtest: it stages the local test server, starts the extra clients the suite needs and the maintainer's own game, starts the suite in each client with its role, joins every client, and reports when all are done.
- **One command without a suite** does the same for the maintainer's game alone: start, join, pump ([cops-and-robbers#137](https://github.com/softbody-arcade/cops-and-robbers/issues/137)). Another stops it.
- **Multi-client suites in today's format**: one suite file, run in every client with today's runner. Each client knows its role and runs its part; existing helpers such as Cops and Robbers' `cnr_lib` keep working. A suite can ask the conductor for a lifecycle action on any client (leave, join, rejoin, the maintainer's own client included), wait for a signal from another client, keep values that survive a client's restart, and press a player's input action.
- **One report per run**: every client's PASS, FAIL and SKIP lines, merged and tagged with the role that observed them, plus the screenshot checks for the agent to judge, listed for the maintainer to skim.
- **Watched runs**: questions a person must answer appear in the Arcade Playtest app in the maintainer's game, as today.
- **The first real suites**: [cops-and-robbers#110](https://github.com/softbody-arcade/cops-and-robbers/issues/110)'s gap run, then the late joiner of [cops-and-robbers#83](https://github.com/softbody-arcade/cops-and-robbers/issues/83).
- **Docs** that tell a game how to add its own multi-client suites.

## Non-goals

- **Unattended runs.** The maintainer is at the PC; a suite may ask them things.
- **Converting today's questions.** About 25 questions in the Cops and Robbers suites could be scripted or judged from a screenshot (see **What stays with the maintainer**); each suite is converted in its own ticket later.
- **A bot that speaks the BeamMP protocol** without a game. Real game clients are the route.
- **Other machines.** Every client runs on the machine that runs the command.
- **Second BeamMP accounts.** Extra clients are guests. A check where the same player comes back uses the maintainer's account.
- **Windows support.** The tooling targets the maintainer's Linux machine.
- **Two runs at once.** One conducted run at a time per machine.
- **Running suite steps outside the game.** The conductor never executes suite code; see **Approaches considered**.

## Anti-goals

Outcomes that would make this a failure even if the code worked:

- **A client reaches the live server, or a launcher or server other than the ones the run owns.** Every join targets the staged local test server at `127.0.0.1` and its configured port, through the client's own launcher, and only after the conductor has confirmed both belong to this run.
- **Starting the game to play joins the test server.** The maintainer's game auto-joins only when the tooling started it for that purpose, while the run is alive, and never on a normal start from Steam.
- **The maintainer's own user folder is damaged.** Nothing writes to it beyond the files listed in **Files in the maintainer's folder**. The BeamMP launcher's habit of clearing `mods/multiplayer` must never reach the maintainer's folder from an extra client (see **Isolation**).
- **Leftovers.** A finished, failed, interrupted or killed run leaves no extra clients, launchers or usable join requests behind. The maintainer's game stays running.
- **A run that hangs.** Every wait has a deadline; a question nobody answers is skipped when its time runs out; the whole run has an overall deadline.
- **Results that lie.** A client whose suite didn't finish, or a results file from an earlier run, never counts as a pass. A screenshot judged by the agent is never reported as a plain PASS.
- **Extra clients that slow the maintainer's game so much that what they watch isn't real.** The run reports the maintainer's frame rate, and the extra clients run at low settings.

## Decisions (the maintainer's, 2026-11-29)

- Build #137 and #43's "second game instance" route together as one playtest-clients workflow.
- **Full multi-client suites**: one suite covers every client and the run reports one result.
- **Watched**: the maintainer is at the PC. As much as possible is automated; what truly needs eyes, ears or feel stays with the maintainer.
- **Screenshot checks judged by the agent are marked "checked by agent"** with their screenshot, for the maintainer to skim after the run, until the agent's calls have proven reliable.
- **The conductor runs outside the game.** Running it inside the maintainer's client was rejected: that client may itself have to leave and rejoin.
- **Suites run inside the games** (revised after the plan review): each client runs its part with today's runner; the conductor directs them. Running steps on the PC was dropped because real checks are game code and existing suites and helpers couldn't be reused. A rejoin can name the step to resume at, and a run-wide store keeps values across restarts, so nothing decided earlier is lost.
- **Rejoin checks use three clients**, because a round only starts with two players. For "the same player comes back", the maintainer's account leaves and rejoins while the guests keep the round going.
- **The maintainer's client spectates by default.** A suite gives it a role only when the check needs the account or a human.
- **An open game is restarted:** when `make game` or `make playtest` starts while the maintainer's game is open, the tool closes it and starts it again through Steam, rather than reusing it or asking first.

## How it works

### The parts

| Part | Where | What it does |
|---|---|---|
| Client manager | arcade-base `probes/playtest/clients` | Creates, checks, starts and stops extra clients; starts and stops the maintainer's game through Steam |
| Client kit | arcade-base `probes/playtest/client/` (installed by `install.sh`) | In each client, from game start: validates the join request, starts the client's part of the suite, joins when the conductor allows it, and carries the suite's requests, signals and store to and from the conductor through files |
| Runner and app | arcade-base `probes/playtest/client/` (exist) | Run each client's part of the suite, as today, with additions for roles, requests, signals, the store, input and screenshot checks |
| Conductor | arcade-base `probes/playtest/conductor/` | Runs on the PC as a user service: takes the lock, stages, starts the clients, answers their requests, relays signals and the store, merges the results, cleans up |
| Make targets and suites | each game (Cops and Robbers first) | `make playtest SUITE=…`, `make game`, `make game-stop`, `make clients-stop`; the game's suites and their client declarations |

The conductor and client manager come from the `ARCADE_BASE` checkout, as `make start-test PLAYTEST=1` already does, so none of this waits for a base release or a pin move. MCP and the pump stay available in every client for the agent to look at or drive a game by hand, but the conductor doesn't depend on them.

### Clients and roles

A run has one **own** client (the maintainer's game, signed in to their BeamMP account) and up to two **extra** clients (guests); the limit is a setting with a default of three clients in total.

A suite declares its clients in a small file next to it, `<suite>.clients.json`, so the conductor knows them without loading game code:

```json
{ "first": "own", "second": { "kind": "extra", "late": true } }
```

A role is `own` or `extra`, optionally with `"late": true` (its game starts and its suite runs, but it doesn't join until a step asks for it). No file means one role, `you`, on the own client. When the declaration names no own role, the own client still starts and joins with role `you` and runs no suite part, so the maintainer can watch and answer questions. Role names match `^[a-z][a-z0-9_]*$`.

Each client runs the whole suite file with `ctx.role` set to its role; steps for other roles are skipped (a helper `h.on(role, step)` makes that one line, as `cnr_110_gaps`' `onSide` does today).

**Extra clients** are kept between runs:

- Each has a user folder `~/.local/share/BeamNG-arcade/<name>/current/` and a launcher folder `~/.local/share/BeamNG-arcade/<name>/launcher/` (names: builder's choice; the layout was proven on 2026-11-29).
- Ports per extra client `k` (1, 2): launcher `4444 + 2k` (the launcher also takes the next port); MCP `29400 + 20(k − 1)`, so BeamNG's 20-port MCP fallback ranges never overlap each other or the own client's 29292 to 29311.
- The client manager runs each extra launcher and game in a private user and mount namespace that bind-mounts the client's folder over the path the launcher hardcodes (see **Launcher facts**). The game runs straight from `BinLinux` with `-nosteam -mcpport <port> -arcadeLaunch <launch ID>`.
- Settings written before the first start: `launcherPort`, no `launcherIp`, `enableMcp`, Lowest graphics, windowed 1280×720, a 20 fps limit in the background, BeamMP's terms accepted. A new folder is seeded from another extra client's `settings/` when one exists, which skips the game's first-drive intro; otherwise the first start shows the intro once and the manager says so.

**The own client** is the maintainer's normal game:

- Started with `steam -applaunch 284160 -arcadeLaunch <launch ID>`, so Steam's launch options apply (on the maintainer's machine `~/.local/bin/beammp-steam`, which starts the launcher next to the game and stops it when the game quits).
- Before the start, the client manager reads, without changing them, the own folder's `launcherPort` (unset or 4444) and `launcherIp` (unset or `127.0.0.1`), and stops with a message otherwise.
- An open game is closed first, with a message saying so.
- `make game-stop` ends the game whether or not the tool started it.

### Isolation

Before every write into an extra client's folder (settings, launcher config, marker, installer files, join request) and before starting its launcher, the client manager checks each **actual destination path**, not only its top folder:

- no component of the path is a symbolic link, and its fully resolved form lies outside the maintainer's `~/.local/share/BeamNG/BeamNG.drive/`;
- its device and inode, and those of its parent, are not those of any directory in the maintainer's `BeamNG.drive` folder, and no mount point exists anywhere under the extra client's folder before the manager's own bind mount.

Inside the namespace, after the bind mount and before running anything, the manager checks the **production path** the launcher hardcodes (`~/.local/share/BeamNG/BeamNG.drive/current`, resolved from the account's home in `/etc/passwd`, not from overridable settings): it must show the extra client's marker file. A failed mount, or a missing or wrong marker, stops the start before the launcher or game runs. Any failed check names the offending path.

### Files in the maintainer's folder

The complete list of what the tooling writes into the maintainer's user folder:

- the installer's recorded files (today's runner and app, plus the client kit and its startup script);
- in `settings/arcade-playtest/`: the join request, the conductor's mailbox for this client, the client's status and request files, and the results files (as today);
- screenshots under `screenshots/arcade-playtest/`, which the conductor moves into the run's folder.

The conductor removes the join request and the mailbox at the end of every run, and the client kit refuses them once their run is over (see **Joining**).

### Joining

The client kit is a startup script (`scripts/arcadePlaytest/modScript.lua`, which the game loads from any user folder) plus a small extension, installed by `install.sh`. `make game` and `make playtest` run the installer for the own folder first, so a fresh folder works.

At game start the kit:

1. **Reads the join request** (`settings/arcade-playtest/join.json`): run ID, role, launch ID, launcher port, server port, suite name and invocation ID (or none), whether the role starts late, an optional step to resume at, and an expiry. The game must have been started with `-arcadeLaunch <launch ID>` naming the same launch ID, read with `Engine.getStartingArgs()`; a normal start from Steam has no such argument. The own client's request expires two minutes after it was written. No request, an expired or malformed one, or a launch ID that doesn't match: the kit stops here and does nothing else, not even loading the pump.
2. **Checks the setup, failing closed:** no `-mcpremote` among the starting arguments; `launcherIp` unset or exactly `127.0.0.1`; `launcherPort` equal to the request's; the server address exactly `127.0.0.1`. Hostnames are not accepted.
3. **Starts the client's part of the suite** at the main menu, before any join, when the request names one, so the part's listeners are in place for whatever happens during the join (for example spectator entry).
4. **Waits for the conductor's go.** The conductor writes it into the client's mailbox only after confirming that the launcher on the request's port belongs to this launch (for the own client: a child of the same Steam launch as the game; for an extra: the launcher of its own service) and that the server listener on the server port belongs to the staged server's service. The mailbox carries the run ID and a heartbeat the conductor refreshes every second; the kit only joins while the heartbeat is less than ten seconds old. A late role waits until a step asks for its join; it then needs a fresh go as well.
5. **Connects to its launcher**, retrying `MPCoreNetwork.connectToLauncher()` every few seconds for up to three minutes: a freshly restarted launcher can't bind its port for about a minute, and the game itself gives up after about 20 seconds.
6. **Logs in** when needed: a guest calls `MPCoreNetwork.login()` with no arguments; an account client waits up to 30 seconds for its launcher's saved-key login and is never logged in as a guest.
7. **Joins:** `MPCoreNetwork.connectToServer('127.0.0.1', <port>, <name>, true)`, loads the MCP pump armed for exactly that address and port, and deletes a one-time request.
8. **Reports** its phase, launch ID, BeamMP name and suite progress in its status file, and logs each stage with one tag.

**Joined** means the server has synced this client's current player for this launch: the conductor sees the server's "is now synced" line for the client's BeamMP name after the join started, and the client's status shows the same launch ID and an MP session with the requested server. BeamMP's session flag alone is not enough; it turns true before the map loads. **Left** means the server has logged the client's disconnect after the leave started and the client reports no session, or its game process has ended.

### Requests, signals and the store

A client's part talks to the conductor through two small JSON files in its `settings/arcade-playtest/` folder: the client appends to its **requests** file, and the conductor rewrites the client's **mailbox** (atomically, write then rename). Both sides poll every half second. Through them:

- `ctx.request(kind, role, opts)` asks the conductor to `leave`, `join` or `rejoin` a role's client (any role, the own client included). The helper `h.request(name, kind, role, opts, timeout)` is a step that waits for the outcome. A `rejoin` stops the client's game and launcher, starts both again with a new launch ID, waits for the kit to start the client's part again (from the top, or from `opts.resumeAt`, a step name), and completes when the client has joined and its part is running. Before the restart, the conductor saves that client's results so far.
- `ctx.signal(name)` tells every other client; `h.waitFor(name, role, signal, timeout)` is a step that waits until that role has signalled.
- `ctx.store.set(key, value)` and `ctx.store.get(key)` keep JSON values for the whole run, across restarts. The conductor holds the store and copies it into every mailbox.

A request against a role the suite didn't declare, or a second request while one is running for the same role, fails the requesting step.

### Input, questions and screenshot checks

- `h.input(name, action)` triggers a player's input action in that client the way a key press would, through the game's own action definitions, and respects the action filter: an action the game currently blocks stays blocked. Moves made this way count as player-reachable.
- **Questions** work as today in the client that asks. Only the own client has a person at it: an ask in an extra client's part is skipped with the reason `no person at this client`. In a conducted run, a step without a timeout gets 120 seconds and an ask 300.
- `h.look(name, question)` takes a screenshot in that client with the game's tracked screenshot call, waits for that capture's completion result, and writes a `LOOK` line with the question and the file name. The conductor moves the file from that client's `screenshots/arcade-playtest/` into the run's folder, accepting only a file whose completion was reported and whose resolved path stays inside that folder, and copying only into the run's `shots/` folder. A `LOOK` counts as neither pass nor fail; the agent that started the run judges it afterwards.

### The conductor

The conductor is a LuaJIT program run as a transient user service (`systemd-run --user`) for the whole run. The `make` command only starts the service and follows its output; Ctrl-C stops the service, and killing the shell leaves the service in charge of its own cleanup.

In order, the service:

1. **Takes the machine-wide lock** before anything else, held by the service itself until it ends. A second run stops here.
2. **Checks its inputs**: the suite name (`^[%w_]+$`), the run's folder inside the game checkout, and every path and unit name it was given; it passes them to commands as separate arguments, never through a shell.
3. **Stages** through the game's command (for Cops and Robbers, `scripts/server start-test` with `PLAYTEST=1`), which keeps the staged commit's suites and their `.clients.json` files in the run's folder and records the commit. Nothing is read from the working checkout.
4. **Starts the clients**: installs the kit and the kept suites into each, writes join requests with a new launch ID each, starts the own client and the extra clients (each extra as a user service bound to the conductor's, `BindsTo=`, so systemd stops them whenever the conductor stops), and confirms launcher and server ownership before writing each go.
5. **Runs**: answers requests, relays signals and the store, refreshes heartbeats, and shows each client's progress in the terminal. It records the own client's frame rate once all clients have joined.
6. **Ends** when every client's part has written a summary with this run's invocation ID, or at the overall deadline (the sum of the suite's step timeouts plus ten minutes), or on a failure that leaves no way forward (a client that can't start or rejoin).
7. **Cleans up** in every case: stops the extra clients, removes the join requests and mailboxes it wrote, writes the merged report, and leaves the maintainer's game running.

**Exit status:** non-zero when any client reported a FAIL, a client's part didn't finish, or the run couldn't start. `LOOK` lines don't change it.

### The report

Each run gets a unique folder (`.playtest/<suite>-<date>-<time>-<random>/`, git-ignored) holding:

- the report: every client's lines in time order, each tagged with its role, including the parts saved before a restart; one summary per role and one overall (`PASS`, `FAIL`, `SKIP`, `LOOK` counts); the staged commit; the maintainer's frame rate; and **For the maintainer to skim**, the `LOOK` lines;
- the screenshots in `shots/`;
- each client's `beamng.log` and launcher log from this run only (from the position each log had when the run started).

After the run, the agent session that started it reviews each `LOOK` and writes **checked by agent: PASS** or **checked by agent: FAIL** next to it with a one-line reason. When a person runs the command without an agent, they stay listed as **not reviewed**.

### Single-client suites

A suite without a `.clients.json` file is a single-client suite: it runs in the own client with role `you`, exactly as today, and gets the same staging, invocation ID, deadlines and report. Today's suites therefore run through `make playtest` unchanged, and `arcadePlaytest.run(name)` typed in the console keeps working as before.

### What stays with the maintainer

From the current Cops and Robbers suites, sorted on 2026-11-29:

- **Can be scripted**: hitching, bending and pulling the rig; driving to a place; crossing from streetlight to darkness; spawning a car after the reload check; cycling cars (through `h.input`).
- **Can be read from state**: the weather-change notice, sight acquired or lost, Gridmap free of weather and errors, the saved layout, errors after the storm.
- **Can be judged from a screenshot, as checked by agent**: HUD and host panel visible, no clipped text, sky and HUD line changed, lightning present, storm gone.
- **Stays with the maintainer**: sound (rain under cover, thunder), motion and timing (the helicopter clearing roofs smoothly, the searchlight brightening over a second), clicks being swallowed, and any overall "does it feel right".

### Cops and Robbers

- `make playtest SUITE=<name> [SHA=…] ARCADE_BASE=…` starts the conductor service with the staging command; `make game` starts and joins the maintainer's game (#137); `make game-stop` ends it; `make clients-stop` stops leftover extra clients.
- **#110's gap run** moves onto this tooling on #110's branch, owned by the #110 work: `cnr_110_gaps.clients.json` (`first` own, `second` extra), `ctx.role` instead of the `CNR_110_CLIENT` global, `h.request('rejoin', 'second')` at prep instead of the manual restart and console line, `ctx.signal` and `h.waitFor` instead of the "confirm the re-pick" question, and `h.input` for cycling cars. It runs with `make playtest SUITE=cnr_110_gaps SHA=<#110 commit>` once this tooling is on `develop`.
- **#83's late joiner** becomes a new suite: two extra clients start a normal round with their roles through the host panel's events, and the own client, declared late, joins during it and must spectate the running round.

## Launcher facts (proven 2026-11-29)

BeamMP-Launcher 2.8.1, native Linux build, BeamNG.drive 0.40.6, BeamMP Server 3.9.3:

- On Linux the launcher ignores `--user-path` and always uses `~/.local/share/BeamNG/BeamNG.drive/current/`. At startup it deletes every file except `beammp.zip` in that folder's `mods/multiplayer`, and on join it copies the server's mods there. A user and mount namespace that bind-mounts another folder over that path isolates an extra client: `unshare --user --map-root-user --mount`, then a nested `unshare --user --map-user=<uid> --map-group=<gid>`, so the launcher still resolves the normal home folder.
- The launcher listens on its port and the next one. Its `--port` overrides `Launcher.cfg`; the game reads `launcherPort` and `launcherIp`.
- A game restarted against a launcher that already had a server session hangs ("Connection still alive terminating"); restart the launcher too.
- A restarted launcher can't bind its port for about 60 seconds (no address reuse). It retries every second (its core network loop never returns) and binds once the port is free. The game stops trying after about 20 seconds (10 attempts), and the `beammp-steam` wrapper starts the game after waiting 30 seconds for the port.
- BeamMP's session flag turns true when the mod list arrives, before the map loads and before the game network connects.
- Guest login is `MPCoreNetwork.login()` with no arguments. Without a login the launcher sends no key and the server kicks the client "during authentication". A guest's name changes every time its launcher starts.
- The server drops the older of two sessions with the same name and guest flag ("Stale Client").
- The game takes `-nosteam` and `-mcpport <port>` (the first of 20 ports it tries); `-mcpremote` makes MCP listen on all interfaces. Starting arguments are read with `Engine.getStartingArgs()`. A loose `scripts/<name>/modScript.lua` in the user folder loads at startup, and its extension stays loaded into the BeamMP session.
- A fresh user folder starts with the game's first-drive intro; copying an existing `settings/` folder skips it.

## Engine assumptions to check

- **`steam -applaunch` while Steam is running** starts the game with its launch options, and the extra `-arcadeLaunch <id>` reaches `Engine.getStartingArgs()` through the `beammp-steam` wrapper. If it doesn't, the own client's protection rests on the two-minute expiry and the live heartbeat, and the maintainer decides whether that is enough.
- **A suite started at the main menu** keeps running through the level load of the join.
- **`h.input`**: triggering an action through its definition from Lua behaves like the key press, including `switch_next_vehicle` reaching the game's cycle handling.
- **Tracked screenshots** (`createScreenshotTracked`, `getScreenshotCompletion`) work in a background window limited to 20 fps.
- **`BindsTo=` between two transient user services** stops the extra clients' processes inside their namespaces when the conductor's service stops.
- **Frame rate**: the own client stays playable with two extra clients at Lowest. Measured so far: GPU at 98% with three clients, but no frame rate.

## Order of work

1. **Client manager**: folders, ports, isolation, extra clients and the own client started and stopped.
2. **Client kit**: join requests, the go and heartbeat, joining, status, and starting a suite part at the main menu. With the conductor's own-client path, this delivers `make game` and `make game-stop` (#137).
3. **Conductor**: the service, lock, staging, start, ownership checks, heartbeats, end, cleanup and the merged report; single-client suites through it.
4. **Requests, signals and the store**, including `leave`, `join`, `rejoin` with resume, and late roles.
5. **Input and screenshot checks**.
6. **Cops and Robbers**: the `make` targets; the #83 late-joiner suite. #110's gap suite moves over in #110's own work.
7. **Docs**.

## Automated acceptance

- **Isolation**, with a temporary home: every write destination is checked; a linked descendant, a linked file, an alias by bind mount (via a stubbed mount table) and an override of the own-folder path all refuse; a sentinel file's contents in a fake maintainer folder survive every refused create, install and start. A failed-mount test runs in CI without user namespaces, with the mount step stubbed to fail, and shows that the launcher never runs.
- **Joining**, with stubbed game APIs: no request, an expired or malformed one, a missing or wrong `-arcadeLaunch`, `-mcpremote`, a wrong `launcherIp` or `launcherPort`, or a hostname: nothing happens, not even the pump. No go, a stale heartbeat, or another run's mailbox: no join. A guest logs in before connecting; an account client never calls the guest login. The launcher retry lasts its full window. A late role waits for its join request and needs a fresh go.
- **Ownership**: a launcher on the right port that belongs to another process, and a server listener that isn't the staged service's, each prevent the go; zero joins are recorded.
- **Readiness**: a client with the session flag set but no "synced" line isn't joined; an old launch's "synced" line doesn't count for the new launch.
- **Requests, signals, store**: a rejoin restarts with a new launch ID, saves the earlier results, resumes at the named step, and completes only after "synced"; a signal reaches the waiting client; a stored value is still there after the storing client restarts; a request for an undeclared role fails the step.
- **Conductor**: a second run stops at the lock before staging; arguments with spaces and shell characters reach commands unchanged; the run uses the staged suites even when the checkout differs, including a helper the suite loads with `require`; a client whose results file holds an earlier run's PASS, or no summary for this invocation, counts as not finished; one FAIL in any client fails the run; killing the conductor's service stops the extra clients; the report holds only this run's log lines.
- **Screenshots**: a file whose completion wasn't reported is never moved; a link out of the capture folder and a destination outside `shots/` are refused; two clients' captures with the same name both arrive.
- `make test` and `make privacy` in arcade-base; `make test` in Cops and Robbers.

## In-game checks

Run by the maintainer, watched:

1. `make game` with the game closed: joined within two minutes. With the game open: the message, then the restart and the join. Then start the game from Steam normally: it does not join.
2. A conducted run with two extra clients and a question in the maintainer's client: the app shows the question and the answer reaches the report.
3. A rejoin of an extra client and of the own client during a round: each back within three minutes with its part running; the round survives.
4. Ctrl-C mid-run, and separately stopping the conductor's service: the extra clients stop, the maintainer's game keeps running, no join happens later.
5. A rejoin while the previous launcher port is still blocked: joined within three minutes.
6. The #83 suite, and #110's gap suite on its branch, pass or fail with lines naming the role.

## Choices left to the builder

- The exact file names and JSON shapes of the join request, mailbox, status and requests files, and the log tag.
- Folder names for extra clients, service names, and how the terminal shows progress.
- How "synced" and "left" are read from the server log (the conductor gets the log's path from the game's command).

## Approaches considered

1. **Suites run in each game, conductor directs from outside (chosen, revised).** Each client runs its part with today's runner; the conductor handles lifecycle, signals, the store, results and cleanup through small files. Existing suites and helpers keep working, and checks run where the state is. Cost: a client that restarts loses what its part held in memory, so suites use the store or resume at a step; and parts coordinate through signals and server events instead of one shared step list.
2. **Conductor runs the steps on the PC (approved first, dropped).** Every check that reads game state, calls game modules, listens to events or samples per frame becomes Lua sent as text over MCP, and `cnr_lib` and the existing suites can't be loaded. The plan review's findings were largely about this translation layer.
3. **The own client's runner conducts.** Rejected by the maintainer: when the own client has to leave and rejoin, the conductor quits with it.
4. **A runner in every client, coordinated through the server.** A playtest-only server plugin relays commands as BeamMP events: test code on the server that must never ship, and lifecycle still needs a helper outside.
5. **A bot client that speaks the BeamMP protocol.** Dropped: real clients joined on the first day, and a bot can't show what a player sees.
