# Multi-client playtests

Playtest checks that need more than one player, without a second person or device. One command stages the local test server, starts the maintainer's game and up to two extra guest clients on the same machine, runs each client's part of a suite inside that client, and reports one merged result. Design: [spec](superpowers/specs/2026-11-29-multi-client-playtests-design.md); work: [arcade-base#43](https://github.com/softbody-arcade/arcade-base/issues/43) and [cops-and-robbers#137](https://github.com/softbody-arcade/cops-and-robbers/issues/137).

Single-client suites work as before: see [probes/playtest/README.md](../probes/playtest/README.md).

## Safety rules

- **Local test server only.** Every client joins exactly `127.0.0.1` on the staged server's port through its own launcher. Before allowing a join, the conductor checks the launcher identity and verifies that the expected server unit holds both the loopback TCP and UDP listeners. A game joins only with a fresh, matching join request, the `-arcadeLaunch` argument from this start, a go for this launch and attempt, and a live lease.
- **The maintainer's game folder is only read**, apart from the installer's files, the files in `settings/arcade-playtest/` and screenshots under `screenshots/arcade-playtest/<run>/`. Extra clients live in their own folders under `~/.local/share/BeamNG-arcade/`, and their launcher and game run in a private namespace, so the BeamMP launcher (which ignores `--user-path` on Linux and clears `mods/multiplayer`) never sees the maintainer's folder.
- **One run at a time.** A run holds a lock per user account (in `~/.local/state/arcade-playtest/`). The conductor's recovery action stops its managed server and clients, removes the requests it created and writes an `interrupted` report.
- **Nothing hangs.** Every step, request and command has a deadline, and the whole run has one.

## One-time setup

- The tools in [DEVELOPMENT.md](DEVELOPMENT.md#prerequisites): the first group (including LuaJIT) and "Needed only to run multi-client playtests".
- Steam's launch options for BeamNG.drive are `~/.local/bin/beammp-steam %command%`: a wrapper script named `beammp-steam` that starts `beammp-launcher --no-launch` on port 4444, waits for it, runs the game and stops the launcher when the game exits. The client manager requires this: it accepts the game's launcher only when both share a parent whose command line runs `beammp-steam`.
- Steam may be closed or open: the client manager starts the game through a separate transient `systemd-run --user --scope` unit named `arcade-own-steam-<launch>`, so Steam and the game stay up when the run's service ends. The own client's join request is valid for 300 seconds after it was written, which covers closing an open game, the launcher's one-minute port wait, the wrapper's 30-second wait and the game's boot.
- The game's MCP setting is on, and the game has been started once (its user folder and `settings/` exist).
- Extra client folders are created on their first run; to create one ahead of time, run `probes/playtest/clients create slot1 1` (and `slot2 2`). A new folder copies the other extra client's settings when one exists; otherwise its first start shows the game's first-drive intro once.

## Private test server

Run `probes/playtest/provision-server <test-directory>` with an existing parent directory. The helper prints two lines, `port=<decimal>` and `managed=<yes|no>`. A missing directory gets a private, guest-enabled BeamMP server with a local placeholder key and a loopback bind. The helper publishes the binary, config and resource folders together. On reuse, it checks the recorded digest and validates downloaded binaries against the current pin.

Automatic provisioning supports Linux x86-64 on systems that can run the pinned BeamMP release. Use Python 3.11 or newer, or a Python 3.9+ installation with `tomli` available. Set `ARCADE_BEAMMP_SERVER` to an installed executable of the pinned version to use it. The helper also checks for that version on `PATH` and uses `curl` to download the pinned release if no compatible installation is available. The [server asset manifest](../probes/playtest/server-assets.json) records the release, platform and SHA-256 digest.

A caller-provided fixture needs an executable `BeamMP-Server` and a `ServerConfig.toml` with a `[General]` section containing `IP = "127.0.0.1"`, the port and a nonempty `AuthKey`. Keep the resource folder at its default, `Resources`. The provisioning helper validates the fixture in place and reports its configured port with `managed=no`. An incomplete directory or a config without an explicit loopback bind produces an error before staging.

When the helper reports `managed=yes`, use `--managed-server` in place of `--server-unit` on `run suite`. The stager receives `PLAYTEST_SERVER_UNIT`, `PLAYTEST_SERVER_BIND_TO` and `PLAYTEST_SERVER_OWNER`. Start that exact unit as a transient user service with these `systemd-run --user` options.

```bash
--unit="$PLAYTEST_SERVER_UNIT" --remain-after-exit \
--description="Arcade playtest server $PLAYTEST_SERVER_OWNER" \
-p "BindsTo=$PLAYTEST_SERVER_BIND_TO" -p "After=$PLAYTEST_SERVER_BIND_TO"
```

Use systemd's default collection policy so the conductor can verify the service's ownership through cleanup. Start the managed BeamMP executable with a clean environment, for example through `env -i`. BeamMP settings inherited from the user manager can override the private config before the conductor checks the sockets. Keep the existing staging invocation and unit lifecycle when the managed variables are absent. The conductor stops only the managed unit whose recorded identity it can verify.

## Commands

A game wraps these in its own `make` targets (planned for Cops and Robbers in [cops-and-robbers#137](https://github.com/softbody-arcade/cops-and-robbers/issues/137): `make playtest SUITE=<name> [SHA=<commit>]`, `make game`, `make game-stop`, `make clients-stop`). From the base, with `ARCADE_BASE` exported as the absolute path of this checkout (`export ARCADE_BASE="$(pwd -P)"` from its root); `run` refuses to start otherwise:

- `probes/playtest/run suite --suite <name> --checkout <dir> --keep <dir> --report <dir> --server-port <port> --server-unit <unit> --server-log <path> --stage <path> [--stage-arg <arg>]… [--sha <commit>]` stages the server, keeps the staged commit's suites, starts the clients, runs the suite and writes the report.
- `probes/playtest/run game --checkout <dir> --server-port <port> --server-unit <unit> --server-log <path>` starts the maintainer's game (closing an open one first), joins it, and checks that MCP answers. On success, MCP stays usable for that local session; it switches off when the game leaves the session or moves to another server, when a new join request arrives, or when that handoff mailbox disappears or changes.
- `probes/playtest/run stop` closes the maintainer's game.
- `probes/playtest/clients stop-all` stops any extra clients left running.
- `probes/playtest/clients check <name>` explains why an extra client folder is refused.

## Writing a multi-client suite

A suite is a normal suite file. Next to it, `<suite>.clients.json` declares its clients:

```json
{ "first": "own", "second": { "kind": "extra", "start": "copsAndRobbers" } }
```

- Exactly one role is `own` (the maintainer's game); at most two are `extra` (guests). Role names match `^[a-z][a-z0-9_]*$`.
- `"late": true`: the client starts and waits; it joins only when a step requests it.
- `"start"`: when the role's part starts. The default, `"synced"`, waits until every non-late client is synced. A game extension name starts the part as soon as that extension loads during the join, for a part that must catch what happens during its own join; its first step must install everything it needs, in one action.
- Without a `.clients.json`, the suite runs in the maintainer's game as role `you`.

Every client runs the whole suite with its own `ctx.role`. Helpers, besides today's `h.action`, `h.wait` and `h.ask`:

| Helper | What it does |
|---|---|
| `h.on(role, step)` | runs the step only in that role's client |
| `h.request(name, kind, role, opts, timeout)` | asks the conductor to `leave`, `join` or `rejoin` a role's client (any role, the own one included); `opts.resumeAt` names the step a restarted part resumes at; default timeout 240 s |
| `ctx.signal(name)` / `h.waitFor(name, role, signal, timeout)` | one client signals, another waits for it; a signal stays set for its role for the whole run, so after a restart the part signals under a new name, or a waiter sees the old one |
| `ctx.store.set(key, value)` / `ctx.store.get(key)` | JSON values kept for the whole run, across restarts |
| `h.input(name, action)` | triggers a player input action (for example `switch_next_vehicle`) through the game's own dispatch; an action the game blocks stays blocked |
| `h.look(name, question)` | takes a screenshot for a check the agent judges after the run |

- `steps.required = { <role> = { <check names> } }` makes those checks mandatory: a run fails if one ends without a PASS or FAIL line.
- Questions (`h.ask`) belong to the own role; an ask in an extra client's part fails.
- Spectating is the suite's job: when the maintainer's game only watches, its part puts it in the game's sit-out state and signals that before another part starts a round.
- Default timeouts in a conducted run: 120 s per step, 300 s per question, 240 s per request.

## The report

Each run gets a folder (in Cops and Robbers: `.playtest/<suite>-<date>-<time>-<random>/`) with `report.txt`, `shots/` and the game and launcher logs of every launch. The report lists every line in observation order, tagged `[<role>/<launch>]`, each launch's outcome, per-role and overall counts, the staged commit and the maintainer's frame rate.

**Exit status:** zero only when every role's latest launch completed, earlier launches completed or were restarted on request, no line is a FAIL, and every required check has a verdict.

**For the maintainer to skim** lists the `LOOK` lines. After the run, the agent that started it judges each screenshot and writes **checked by agent: PASS** or **checked by agent: FAIL** with a one-line reason; without an agent they stay **not reviewed**.

## Launcher facts behind the design

- The BeamMP launcher (2.8.1, native Linux) always uses `~/.local/share/BeamNG/BeamNG.drive/current/` and clears its `mods/multiplayer` at start: hence the namespace per extra client.
- A game restarted against a launcher that already had a session hangs: a rejoin restarts both.
- A restarted launcher can't bind its port for about a minute, and the game stops trying after about 20 seconds: the client kit keeps retrying for up to three minutes.
- A guest gets a new BeamMP name each time its launcher starts; the same account can't be on twice. A check where the same player returns uses the maintainer's account.

## Troubleshooting

- Every client logs its join stages under the tag `arcade-kit` in its `beamng.log`; the run folder keeps a copy per launch.
- An extra client folder is refused when it contains a symbolic link (other than the game's own browser lock links), a hard-linked file or a mount: `clients check <name>` names the path.
- A run that keeps failing to recover (`Playtest run refused: recovering the interrupted run <run> failed`) leaves its state in `~/.local/state/arcade-playtest/runs/<run>.state`. After checking that no `arcade-*` services run (`systemctl --user list-units --type=service 'arcade-*'`) and that no game or launcher of that run is left, move that file out of the folder; the next run then starts normally. Leave any `arcade-own-steam-*` scope alone: that scope is Steam itself, started outside the run's service so it survives the run, and it is not part of the run's state.
- A refused `own-check` names the setting to change (`launcherPort`, `launcherIp` or `enableMcp`); the tool never changes the maintainer's settings.
