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
- **Rejoin checks use three clients**, because a round only starts with two players. For "the same player comes back", the maintainer's account leaves and rejoins while the guests keep the round going. (Clarified 2026-11-29: a rejoin during prep, like #110's cop, works with two clients, because the server keeps a prep round going when a cop leaves. Three are needed when the round must keep running while a client is away.)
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
{ "first": "own", "second": { "kind": "extra", "start": "copsAndRobbers" } }
```

A role is `own` or `extra`, with two optional settings:

- `"late": true`: its game starts and its part waits, but the client doesn't join until a step asks for it;
- `"start"`: when its part starts. The default, `"synced"`, starts every part only once **all** non-late clients are synced, so a part can rely on the game's server-side extensions and on the other participants being present, as today's suites do. A game extension name, such as `"copsAndRobbers"`, starts the part as soon as that extension is loaded during the join, before the client is synced; a part that has to catch what happens during its own join (spectator entry, a cleanup call) uses it. On a fresh launch the game's mod only arrives during the join, so the main menu is never a start point.

A part that starts early must install everything it needs in its **first step**, which is one action: the runner enters one step per frame, and the server's first events for a joining client arrive only after the level has loaded. The kit reports the part as ready once that step has run.

A declaration must name exactly one `own` role; the maintainer's client always has a part. Without a `.clients.json` file the suite is a single-client suite (see **Single-client suites**). **Questions belong to the own role**: an ask in an extra client's part fails that step with `no person at this client`. **Spectating is the suite's job, not the tooling's:** when the maintainer's client is already joined and only watches, the own role's part puts it in its game's sit-out state (for Cops and Robbers, `copsAndRobbers.ui({action="sitOut", on=true})`) and signals that, and the part that starts the round waits for the signal. A suite where the own client plays (#110's runner) or joins late (#83) has no such step. Role names match `^[a-z][a-z0-9_]*$`.

A suite can name **required checks** (`steps.required`, a list of check names, per role). A run fails when a required check ended without a PASS or FAIL line, for example with only an inconclusive note.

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

Before every write into an extra client's folder (settings, launcher config, marker, installer files, join request) and before every start of its launcher and game, the client manager checks:

- each **actual destination path**: no component is a symbolic link, its fully resolved form lies outside the maintainer's `~/.local/share/BeamNG/BeamNG.drive/`, and its device and inode, and those of its parent, are not those of any directory in that folder;
- the **whole client tree**, because the launcher and the game write anywhere inside it (the launcher rewrites `mods/db.json` and `mods/multiplayer/` in place): no symbolic link anywhere in it, no regular file with more than one hard link, and no mount point under it before the manager's own bind mount;
- the **launcher's cache folder**: `Launcher.cfg`'s `CachingDirectory` must be `./Resources`, which resolves inside the client's launcher folder.

Inside the namespace, after the bind mount and before running anything, the manager checks the **production path** the launcher hardcodes (`~/.local/share/BeamNG/BeamNG.drive/current`, resolved from the account's home in `/etc/passwd`, not from overridable settings): it must show the extra client's marker file. A failed mount, or a missing or wrong marker, stops the start before the launcher or game runs. Any failed check names the offending path.

### Files in the maintainer's folder

The complete list of what the tooling writes into the maintainer's user folder:

- the installer's recorded files (today's runner and app, plus the client kit and its startup script);
- in `settings/arcade-playtest/`: the join request, the conductor's mailbox for this client, the client's status and request files, and the results files (as today);
- screenshots under `screenshots/arcade-playtest/<run ID>/`, which the conductor moves into the run's folder.

Before the run, the conductor checks every **final destination** in the own folder, not only its parent: `settings/arcade-playtest/` must be a real directory with no symbolic link on the way, and each file the run will write there (join request, mailbox, status, requests, the suite's results file) must be absent or a regular file with one hard link and no symbolic link, or the run stops before starting the game. It then creates those files itself, empty, so the game only ever writes into files the conductor just made. Screenshots go into a new folder `screenshots/arcade-playtest/<run ID>/` that the conductor creates for this run, so a capture can't land on a file prepared beforehand; the conductor checks the folder again before moving anything out of it. The join request and the mailbox are removed at the end of every run, including after a kill (see **The conductor**), and the client kit refuses them once their run is over (see **Joining**).

### Joining

The client kit is a startup script (`scripts/arcadePlaytest/modScript.lua`, which the game loads from any user folder) plus a small extension, installed by `install.sh`. `make game` and `make playtest` run the installer for the own folder first, so a fresh install of the kit works. The own user folder itself must exist with its `settings/` folder (the game creates both on its first start), and the own game's `enableMcp` setting must be on; otherwise the command stops with a message saying what to do, without changing the maintainer's settings.

**Launcher ownership follows the launcher's own order.** BeamMP connects to its launcher's core port (`launcherPort`) as soon as its extension loads, and its launcher may log in by itself. The launcher opens its second port (`launcherPort + 1`) only when it starts connecting to a server, and the game connects to that port after the map has loaded. So:

- **before the game starts**, both ports must be free of any other process. For an extra client, the manager then starts the launcher service and confirms that the core port is held by that service's launcher before it starts the game. For the own client, the launcher and game start together through `beammp-steam`, which starts the game when any listener appears on 4444; right after the start, the conductor confirms that the core listener belongs to the launcher started by the same `beammp-steam` process as the game, and that the game's core connection leads to it. Otherwise the game is closed before any join. Until that check, the maintainer's game may talk to whatever holds port 4444, exactly as it does in normal play; the check makes sure no join follows unless it is its own launcher;
- **before a go**, the core connection is checked again (see step 5 below);
- **after the join**, once the game has connected to the second port, the conductor confirms that the listener on `launcherPort + 1` belongs to the same launcher and that the game's connection to it leads there. If not, the client leaves at once and the run fails.

At game start the kit:

1. **Reads the join request** (`settings/arcade-playtest/join.json`): run ID, role, launch ID, launcher port, server port, suite name and invocation ID (or none), whether the role starts late, an optional step to resume at, and an expiry. The game must have been started with `-arcadeLaunch <launch ID>` naming the same launch ID, read with `Engine.getStartingArgs()`; a normal start from Steam has no such argument. The own client's request expires five minutes after it was written, because closing an open game, the launcher's one-minute port wait, the Steam wrapper's 30-second wait and the game's boot together can exceed two. No request, an expired or malformed one, or a launch ID that doesn't match: the kit stops here and does nothing else, not even loading the pump.
2. **Checks the setup, failing closed:** no `-mcpremote` among the starting arguments; `launcherIp` unset or exactly `127.0.0.1`; `launcherPort` equal to the request's; the server address exactly `127.0.0.1`. Hostnames are not accepted.
3. **Connects to its launcher**, retrying `MPCoreNetwork.connectToLauncher()` every few seconds for up to three minutes: a freshly restarted launcher can't bind its port for about a minute, and the game itself gives up after about 20 seconds.
4. **Logs in** when needed: a guest calls `MPCoreNetwork.login()` with no arguments; an account client waits up to 30 seconds for its launcher's saved-key login and is never logged in as a guest.
5. **Waits for the conductor's go** for this join attempt. A go names the run, the launch ID and the attempt number, and is valid for 15 seconds; the kit only uses a go that matches all three and is still valid, so a go left from an earlier launch or attempt of the same run doesn't count. Right before writing a go, the conductor checks again that the client's core launcher connection leads to its launcher, that the second launcher port is still free of any other process, and that the listener on the server port belongs to the staged server's service. A late role waits until a step asks for its join, then needs a go like any other.
6. **Joins:** `MPCoreNetwork.connectToServer('127.0.0.1', <port>, <name>, true)` within the go's validity, loads the MCP pump armed for exactly that address and port, and deletes a one-time request.
7. **Starts the client's part of the suite** at the role's start point (see **Clients and roles**).
8. **Reports** its phase, launch ID, attempt, BeamMP name and suite progress in its status file, and logs each stage with one tag.

**The lease.** The conductor refreshes a heartbeat in every mailbox each second. While a run is on, a kit that sees a heartbeat older than ten seconds treats the conductor as gone: it stops its part (the runner runs the suite's cleanup, so a suite can end its round and restore host settings), stays off any further join, and logs `conductor lost`.

**Joined** means the server has synced this client's current player for this launch: the conductor sees the server's "is now synced" line for the client's BeamMP name after the join started, and the client's status shows the same launch ID and an MP session with the requested server. BeamMP's session flag alone is not enough; it turns true before the map loads. **Left** means the server has logged the client's disconnect after the leave started and the client reports no session, or its game process has ended.

### Requests, signals and the store

A client's part talks to the conductor through two small JSON files in its `settings/arcade-playtest/` folder: the client appends to its **requests** file, and the conductor rewrites the client's **mailbox** (atomically, write then rename). Both sides poll every half second. Through them:

- `ctx.request(kind, role, opts)` asks the conductor to `leave`, `join` or `rejoin` a role's client (any role, the own client included). The helper `h.request(name, kind, role, opts, timeout)` is a step that waits for the outcome; its default timeout is 240 seconds, above the three minutes a rejoin may take. A `rejoin` stops the client's game and launcher, starts both again with a new launch ID, joins, starts the client's part again at its start point (from the top, or from `opts.resumeAt`, a step name), and completes when the client is synced and its part has reported ready. Before the restart, the conductor saves that client's results so far.
- `ctx.signal(name)` tells every other client; `h.waitFor(name, role, signal, timeout)` is a step that waits until that role has signalled.
- `ctx.store.set(key, value)` and `ctx.store.get(key)` keep JSON values for the whole run, across restarts. The conductor holds the store and copies it into every mailbox.

A request against a role the suite didn't declare, or a second request while one is running for the same role, fails the requesting step.

### Input, questions and screenshot checks

- `h.input(name, action)` triggers a player's input action in that client the way a key press would, through the game's own action definitions, and respects the action filter: an action the game currently blocks stays blocked. Moves made this way count as player-reachable.
- **Questions** work as today in the own role's part (see **Clients and roles**). In a conducted run, a step without a timeout gets 120 seconds, an ask 300 and a request 240.
- **Every result line is timestamped** when the runner emits it (wall clock with milliseconds), so lines from different clients merge in the order they were observed.
- **Every launch gets an outcome.** The kit writes `completed` only when the runner reached the end of the step list by itself and the suite's cleanup finished, and `stopped`, with the reason, when the part was stopped, unloaded or lost its lease; the runner tells these apart (today all three end with the same summary line). The conductor writes the outcome itself when it ends a launch for a request (`restarted`, expected) or sees a game process end without an outcome (`ended`, unexpected), since a killed game can't write anything.
- `h.look(name, question)` takes a screenshot in that client with the game's tracked screenshot call, waits for that capture's completion result, and writes a `LOOK` line with the question and the file name. The conductor moves the file from that client's `screenshots/arcade-playtest/<run ID>/` into the run's folder, accepting only a file whose completion was reported and whose resolved path stays inside that folder, and copying only into the run's `shots/` folder. A `LOOK` counts as neither pass nor fail; the agent that started the run judges it afterwards.

### The conductor

The conductor is a LuaJIT program run as a transient user service (`systemd-run --user`) for the whole run. The `make` command only starts the service and follows its output; Ctrl-C stops the service, and killing the shell leaves the service in charge of its own cleanup. The service has a **recovery action** (`ExecStopPost=`) that systemd runs whenever the service ends, also after a kill. It acts only on a run that took the lock: right after taking it, the conductor writes the run's state file (its run ID, and later each unit and file it creates), and the recovery action reads that file and nothing else. It stops the extra clients' units named there, removes the join requests and mailboxes listed there, and writes an `interrupted` report from the results saved so far, unless the conductor finished normally. An invocation that lost the lock has no state file, so its recovery does nothing and can't touch the active run.

**Inputs are checked before the service starts.** The `make` targets never paste a value into the recipe text: the recipe passes `SUITE`, `SHA` and `ARCADE_BASE` to the base's entry script as quoted shell variables exported from Make. The entry script refuses a suite name not matching `^[%w_]+$`, a `SHA` that isn't a full 40-character commit ID or a `v*` release tag (the same rule as `scripts/server`), any value containing `$(`, and an `ARCADE_BASE` whose `probes/playtest/run` isn't the script itself; it checks every path and unit name too, all before starting the service. Inside, every value reaches commands as a separate argument, never through a shell. Make's own expansion of what the maintainer types on the command line is outside the tooling's reach; that input is the maintainer's own.

In order, the service:

1. **Takes the machine-wide lock** before anything else, held by the service itself until it ends. A second run stops here.
2. **Checks its inputs again**, in the same way.
3. **Stages** through the game's command (for Cops and Robbers, `scripts/server start-test` with `PLAYTEST=1`), which keeps the staged commit's suites and their `.clients.json` files in the run's folder and records the commit. Nothing is read from the working checkout.
4. **Starts the clients**: installs the kit and the kept suites into each, writes join requests with a new launch ID each, starts the own client and the extra clients (each extra as a user service bound to the conductor's, `BindsTo=`, so systemd stops them whenever the conductor stops), and confirms launcher and server ownership before writing each go.
5. **Runs**: answers requests, relays signals and the store, refreshes heartbeats, and shows each client's progress in the terminal. It records the own client's frame rate once all clients have joined.
6. **Ends** when every role's latest launch has written its outcome for this run's invocation, or at the overall deadline (the sum of the suite's step timeouts plus ten minutes), or on a failure that leaves no way forward (a client that can't start or rejoin). For `make game`, which runs no suite, it ends once the own client is synced and its MCP server, through the pump, answers with this launch's identity.
7. **Cleans up** in every case: tells every kit the run is over (each stops its part, so cleanup runs), stops the extra clients, removes the join requests and mailboxes it wrote, writes the merged report, and leaves the maintainer's game running.

**Exit status of `make playtest`:** zero only when every role's latest launch ended `completed`, every earlier launch ended `completed` or `restarted`, no line from any launch of any role is a FAIL, and every required check has a PASS or FAIL line. A `stopped` or `ended` outcome, a missing outcome, or a run that couldn't start is a failure. `LOOK` lines don't change it.

**Exit status of `make game`:** zero when the own client is synced and its MCP server answers with this launch's identity; otherwise non-zero with the kit's last phase in the message.

### The report

Each run gets a unique folder (`.playtest/<suite>-<date>-<time>-<random>/`, git-ignored) holding:

- the report: every client's lines in the order of their timestamps, each tagged with its role and launch, including the lines saved before a restart; each launch's outcome; one summary per role and one overall (`PASS`, `FAIL`, `SKIP`, `LOOK` counts); the staged commit; the maintainer's frame rate; and **For the maintainer to skim**, the `LOOK` lines;
- the screenshots in `shots/`;
- each launch's game and launcher log, collected **per launch**: an extra client's when its game and launcher have stopped (before a restart, and at the end); the own client's game log from the line where the kit logged that launch's ID; the own launcher's log (`Launcher.log` in the `beammp-steam` launcher's folder) from the size it had when the conductor started that launch, copied before the next launch starts it again. The game renames `beamng.log` at its next start, so every log is copied before its client starts again.

After the run, the agent session that started it reviews each `LOOK` and writes **checked by agent: PASS** or **checked by agent: FAIL** next to it with a one-line reason. When a person runs the command without an agent, they stay listed as **not reviewed**.

### Single-client suites

A suite without a `.clients.json` file is a single-client suite: it runs in the own client with role `you`, starting once the client is synced, exactly as when the maintainer types the console line today, and gets the same staging, invocation ID, deadlines, outcome and report. Today's suites therefore run through `make playtest` unchanged, and `arcadePlaytest.run(name)` typed in the console keeps working as before.

### What stays with the maintainer

From the current Cops and Robbers suites, sorted on 2026-11-29:

- **Can be scripted**: hitching, bending and pulling the rig; driving to a place; crossing from streetlight to darkness; spawning a car after the reload check; cycling cars (through `h.input`).
- **Can be read from state**: the weather-change notice, sight acquired or lost, Gridmap free of weather and errors, the saved layout, errors after the storm.
- **Can be judged from a screenshot, as checked by agent**: HUD and host panel visible, no clipped text, sky and HUD line changed, lightning present, storm gone.
- **Stays with the maintainer**: sound (rain under cover, thunder), motion and timing (the helicopter clearing roofs smoothly, the searchlight brightening over a second), clicks being swallowed, and any overall "does it feel right".

### Cops and Robbers

- `make playtest SUITE=<name> [SHA=…] ARCADE_BASE=…` starts the conductor service with the staging command; `make game` starts and joins the maintainer's game (#137); `make game-stop` ends it; `make clients-stop` stops leftover extra clients.
- **#110's gap run** moves onto this tooling on #110's branch, owned by the #110 work, and runs with `make playtest SUITE=cnr_110_gaps SHA=<#110 commit>` once this tooling is on `develop`. Two clients suffice (see **Decisions**). The sequence this design has to support:
  1. `cnr_110_gaps.clients.json`: `first` own (start `synced`), `second` extra with `"start": "copsAndRobbers"`. `ctx.role` replaces the `CNR_110_CLIENT` global.
  2. Both join as participants. `first`'s part starts once both are synced and starts the normal round.
  3. At prep, `first` runs `h.request('rejoin second', 'rejoin', 'second')`. `second` restarts and rejoins; its part starts again from the top as soon as `copsAndRobbers` is loaded, and its first step installs the `removeOwn` and `removeTraffic` wrappers and the `cnr_spectate`, `cnr_roundCars`, `cnr_runnerGo` and `cnr_roundEnd` listeners at once, before spectator entry.
  4. `second` cycles into the runner's car with `h.input(…, 'switch_next_vehicle')` and signals `seated-runner-car`; `first` waits for it with `h.waitFor`, then presses New car through the host panel's own action.
  5. `second` cycles into the new car the same way and signals `seated-new-car`; `first` waits for it and sends GO. These two signals replace the "confirm the re-pick" question and the instruction it carried.
  6. Checks 2 and 3b are required checks of `second`, and checks 1, 3a and 4 of `first` (`steps.required`): each must end in a PASS or FAIL line, and a run where any of them only noted an inconclusive reading fails. #110 adapts its verdict code to that.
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
- **An early part start** (`"start": "<extension>"`): the extension is loaded, and the part's first step has run, before the server's first events for the joining client arrive (spectator entry comes after the level has loaded).
- **`ExecStopPost=` on a transient user service** runs after the main process is killed.
- **The launcher's `Launcher.log`** is rewritten from the start at each launcher start, so a launch's part begins at the size recorded when it started (or at zero).
- **`h.input`**: triggering an action through its definition from Lua behaves like the key press, including `switch_next_vehicle` reaching the game's cycle handling.
- **Tracked screenshots** (`createScreenshotTracked`, `getScreenshotCompletion`) work in a background window limited to 20 fps.
- **`BindsTo=` between two transient user services** stops the extra clients' processes inside their namespaces when the conductor's service stops.
- **Frame rate**: the own client stays playable with two extra clients at Lowest. Measured so far: GPU at 98% with three clients, but no frame rate.

## Order of work

1. **Client manager**: folders, ports, isolation, extra clients and the own client started and stopped.
2. **Client kit**: join requests, launcher ownership, the go and the lease, joining, status, outcomes, and starting a suite part at its start point. With the conductor's own-client path, this delivers `make game` and `make game-stop` (#137).
3. **Conductor**: the service, lock, staging, start, ownership checks, heartbeats, end, cleanup and the merged report; single-client suites through it.
4. **Requests, signals and the store**, including `leave`, `join`, `rejoin` with resume, and late roles.
5. **Input and screenshot checks**.
6. **Cops and Robbers**: the `make` targets; the #83 late-joiner suite. #110's gap suite moves over in #110's own work.
7. **Docs**.

## Automated acceptance

- **Isolation**, with a temporary home: every write destination and the whole client tree are checked; a symbolic link anywhere in the tree, a hard-linked regular file, an alias by bind mount (via a stubbed mount table), a `CachingDirectory` outside the launcher folder, and an override of the own-folder path all refuse; a sentinel file's contents in a fake maintainer folder survive every refused create, install and start. A failed-mount test runs in CI without user namespaces, with the mount step stubbed to fail, and shows that the launcher never runs.
- **Joining**, with stubbed game APIs: no request, an expired or malformed one, a missing or wrong `-arcadeLaunch`, `-mcpremote`, a wrong `launcherIp` or `launcherPort`, or a hostname: nothing happens, not even the pump. No go, an expired go, a go for another launch or attempt of the same run, or another run's mailbox: no join. A guest logs in before connecting; an account client never calls the guest login. The launcher retry lasts its full window. A late role waits for its join request and needs a go. A stale heartbeat during a part stops it with cleanup run.
- **Ownership**: a fresh client joins successfully with the launcher's real order (core port first, second port only after the server connect); a core listener that belongs to another process, a game connection that leads to another process, a second port held by another process before the go, a listener change during login, and a server listener that isn't the staged service's, each prevent the go and record zero joins; a second-port listener of another process after the join makes the client leave and the run fail.
- **Recovery**: a second run that loses the lock and ends runs a recovery that changes nothing of the active run; a kill followed at once by a new run leaves the new run's clients alone.
- **Outcomes across a rejoin**: a requested restart records `restarted` and the run can still pass when the new launch completes; a FAIL line from the restarted launch still fails it; a game process killed outside a request records `ended` and fails the run; a required check with only a note fails the run.
- **Start points**: a `synced` part starts only when every non-late client is synced; an early part starts once its extension is loaded, and its first step runs before a stubbed first server event.
- **Outcomes**: a part stopped before its first check, in the current invocation, ends `stopped` and fails the run; a FAIL saved before a restart still fails the run after a passing rerun.
- **Readiness**: a client with the session flag set but no "synced" line isn't joined; an old launch's "synced" line doesn't count for the new launch.
- **Requests, signals, store**: a rejoin restarts with a new launch ID, saves the earlier results, resumes at the named step, and completes only after "synced"; a signal reaches the waiting client; a stored value is still there after the storing client restarts; a request for an undeclared role fails the step.
- **Conductor**: a second run stops at the lock before staging; arguments with spaces and shell characters, given to `make playtest` itself, reach commands unchanged or are refused; the run uses the staged suites even when the checkout differs, including a helper the suite loads with `require`; a client whose results file holds an earlier run's PASS, or no outcome for this invocation, counts as not finished; one FAIL in any client fails the run; killing the conductor's main process runs the recovery action, which stops the extra clients, removes requests and mailboxes, and writes an `interrupted` report; `make game` ends only after the own client is synced and its MCP answers; the report holds each launch's own log, also across a restart that renamed the previous log; lines from two clients merge by their timestamps.
- **Screenshots**: a file whose completion wasn't reported is never moved; a link out of the capture folder and a destination outside `shots/` are refused; two clients' captures with the same name both arrive.
- `make test` and `make privacy` in arcade-base; `make test` in Cops and Robbers.

## In-game checks

Run by the maintainer, watched:

1. `make game` with the game closed: joined within two minutes. With the game open: the message, then the restart and the join. Then start the game from Steam normally: it does not join.
2. A conducted run with two extra clients and a question in the maintainer's client: the app shows the question and the answer reaches the report.
3. A rejoin of an extra client and of the own client during a round: each back within three minutes with its part running; the round survives.
4. Ctrl-C mid-run, and separately killing the conductor's main process: the extra clients stop, the maintainer's game keeps running with its part stopped and the suite's cleanup run, no join happens later, and an `interrupted` report is written.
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
