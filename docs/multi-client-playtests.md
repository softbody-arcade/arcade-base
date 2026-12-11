# Multi-client playtests

One command stages the local test server, starts a primary client and up to two extra guests on the same machine, runs each client's part of the suite, and writes a combined report. The runner prepares separate playtest profiles for these clients. [First-run setup design](superpowers/specs/2026-12-11-playtest-fresh-setup-design.md)

Single-client suites work as before: see [probes/playtest/README.md](../probes/playtest/README.md).

## Safety rules

- **Local test server only.** Every client joins exactly `127.0.0.1` on the staged server's port through its own launcher. Before allowing a join, the conductor checks the launcher identity and verifies that the expected server unit holds both the loopback TCP and UDP listeners. A game joins only with a fresh, matching join request, the `-arcadeLaunch` argument from this start, a go for this launch and attempt, and a live lease.
- **Playtest profiles are separate.** A suite keeps its primary and extra clients under `~/.local/share/BeamNG-arcade/`. The launcher and game run in a private mount namespace so the launcher's writes to the default game path reach the managed profile.
- **One run at a time.** A run holds a lock per user account (in `~/.local/state/arcade-playtest/`). The conductor's recovery action stops its managed server and clients, removes the requests it created and writes an `interrupted` report.
- **Nothing hangs.** Every step, request and command has a deadline, and the whole run has one.

## One-time setup

- Install native BeamNG.drive and BeamMP Launcher as usual, along with the development and multi-client playtest tools in [DEVELOPMENT.md](DEVELOPMENT.md#prerequisites).
- Start a guest-compatible suite through your game's `make playtest` target. The runner finds the installed game and launcher, enables MCP in the managed profile, stages a local server, and launches the clients. Your saved Steam launch options stay in place.
- The game can ask you to complete or skip its first-drive intro and to review the BeamMP terms. Follow the prompt in the test window. The runner continues automatically once the game can proceed.
- For a suite that needs a persistent BeamMP identity, use your game's `make playtest-sign-in` target once. It opens the managed profile so you can sign in to BeamMP. Close that game when finished, then run the suite.

### Personal game sessions

`make game` still starts the maintainer's ordinary game through Steam. Its existing setup is the `~/.local/bin/beammp-steam %command%` Steam launch option, a default BeamMP launcher port of 4444, and MCP enabled in that profile. The Steam scope and the ordinary game can remain open after that command. Use `make game-stop` to close the personal session.

## Private test server

Run `probes/playtest/provision-server <test-directory>` with an existing parent directory. The helper prints two lines, `port=<decimal>` and `managed=<yes|no>`. A missing directory gets a private, guest-enabled BeamMP server with a local placeholder key and the IPv4-mapped loopback bind `::ffff:127.0.0.1`. This bind lets BeamMP Server 3.9.3 accept clients that connect to `127.0.0.1`. The helper publishes the binary, config and resource folders together. On reuse, it checks the recorded digest and validates downloaded binaries against the current pin.

Automatic provisioning supports Linux x86-64 on systems that can run the pinned BeamMP release. Use Python 3.11 or newer, or a Python 3.9+ installation with `tomli` available. Set `ARCADE_BEAMMP_SERVER` to an installed executable of the pinned version to use it. The helper also checks for that version on `PATH` and uses `curl` to download the pinned release if no compatible installation is available. The [server asset manifest](../probes/playtest/server-assets.json) records the release, platform and SHA-256 digest.

A caller-provided fixture needs an executable `BeamMP-Server` and a `ServerConfig.toml` with a `[General]` section containing `IP = "127.0.0.1"` or `IP = "::ffff:127.0.0.1"`, the port and a nonempty `AuthKey`. Use the mapped address for BeamMP Server 3.9.3. Keep the resource folder at its default, `Resources`. The provisioning helper validates the fixture in place and reports its configured port with `managed=no`. An incomplete directory or a config without an explicit loopback bind produces an error before staging.

When the helper reports `managed=yes`, use `--managed-server` in place of `--server-unit` on `run suite`. The stager receives `PLAYTEST_SERVER_UNIT`, `PLAYTEST_SERVER_BIND_TO` and `PLAYTEST_SERVER_OWNER`. Start that exact unit as a transient user service with these `systemd-run --user` options.

```bash
--unit="$PLAYTEST_SERVER_UNIT" --remain-after-exit \
--description="Arcade playtest server $PLAYTEST_SERVER_OWNER" \
-p "BindsTo=$PLAYTEST_SERVER_BIND_TO" -p "After=$PLAYTEST_SERVER_BIND_TO"
```

Use systemd's default collection policy so the conductor can verify the service's ownership through cleanup. Start the managed BeamMP executable with a clean environment, for example through `env -i`. BeamMP settings inherited from the user manager can override the private config before the conductor checks the sockets. Keep the existing staging invocation and unit lifecycle when the managed variables are absent. The conductor stops only the managed unit whose recorded identity it can verify.

## Commands

A game wraps these commands in its own Make targets. When invoking `run` directly, export `ARCADE_BASE` as the absolute path of the trusted Arcade Base checkout.

- `probes/playtest/run suite --suite <name> --checkout <dir> --keep <dir> --report <dir> --server-port <port> --server-unit <unit> --server-log <path> --stage <path> [--stage-arg <arg>]… [--sha <commit>]` stages the server, keeps the staged commit's suites, starts the clients, runs the suite and writes the report.
- `probes/playtest/run sign-in --checkout <dir>` opens the managed BeamMP account profile without staging or joining a server.
- `probes/playtest/run game --checkout <dir> --server-port <port> --server-unit <unit> --server-log <path>` starts the maintainer's game (closing an open one first), joins it, and checks that MCP answers. On success, MCP stays usable for that local session; it switches off when the game leaves the session or moves to another server, when a new join request arrives, or when that handoff mailbox disappears or changes.
- `probes/playtest/run stop` closes the maintainer's game.
- `probes/playtest/clients stop-all` stops any extra clients left running.
- `probes/playtest/clients check <name>` explains why an extra client folder is refused.

## Writing a multi-client suite

A suite is a normal suite file. Next to it, `<suite>.clients.json` declares its clients:

```json
{ "first": { "kind": "own", "auth": "guest" }, "second": { "kind": "extra", "start": "copsAndRobbers" } }
```

- Exactly one role is `own` (the primary client). At most two are `extra` (guests). Role names match `^[a-z][a-z0-9_]*$`.
- An own role uses its saved managed account by default. Declare `"auth": "guest"` when the suite can use a guest.
- `"late": true`: the client starts and waits; it joins only when a step requests it.
- `"start"`: when the role's part starts. The default, `"synced"`, waits until every non-late client is synced. A game extension name starts the part as soon as that extension loads during the join, for a part that must catch what happens during its own join; its first step must install everything it needs, in one action.
- Without a `.clients.json`, the suite runs in the managed account profile as role `you`.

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

The conductor claims the folder before starting clients. `report.txt` is a relative link to the retained report in that folder, and shows failure until finalization publishes the verdict. Move or archive the whole folder to keep the link, screenshots and logs together. To export the text alone, copy it with a command that follows the link, such as `cp -L report.txt saved-report.txt`. When recording screenshot checks in the original report, use an editor or command that follows the link.

**Exit status:** zero only when every role's latest launch completed, earlier launches completed or were restarted on request, no line is a FAIL, and every required check has a verdict.

**For the maintainer to skim** lists the `LOOK` lines. After the run, the agent that started it judges each screenshot and writes **checked by agent: PASS** or **checked by agent: FAIL** with a one-line reason; without an agent they stay **not reviewed**.

## Launcher facts behind the design

- The native BeamMP launcher always uses `~/.local/share/BeamNG/BeamNG.drive/current/` and clears its `mods/multiplayer` at startup. The runner mounts each managed client folder over that path inside its private namespace.
- Each native client receives its managed profile through `-userpath`. BeamNG adds `current` to that path and can write `BeamNG.drive.ini` separately. The game gets a private view of the ordinary BeamNG data parent and uses its managed profile for XDG data. It starts without the host session bus so its Chromium component stays in the systemd service that owns the client.
- A game restarted against a launcher that already had a session hangs: a rejoin restarts both.
- A restarted launcher can't bind its port for about a minute, and the game stops trying after about 20 seconds: the client kit keeps retrying for up to three minutes.
- A guest gets a new BeamMP name each time its launcher starts; the same account can't be on twice. A check where the same player returns uses the maintainer's account.

## Troubleshooting

- Every client logs its join stages under the tag `arcade-kit` in its `beamng.log`; the run folder keeps a copy per launch.
- An extra client folder is refused when it contains a symbolic link (other than the game's own browser lock links), a hard-linked file or a mount: `clients check <name>` names the path.
- A run that keeps failing to recover (`Playtest run refused: recovering the interrupted run <run> failed`) leaves its state in `~/.local/state/arcade-playtest/runs/<run>.state`. After checking that no `arcade-*` services run (`systemctl --user list-units --type=service 'arcade-*'`) and that no game or launcher of that run is left, move that file out of the folder; the next run then starts normally. Leave any `arcade-own-steam-*` scope alone: that scope is Steam itself, started outside the run's service so it survives the run, and it is not part of the run's state.
- A refused `own-check` names the setting to change (`launcherPort`, `launcherIp` or `enableMcp`); the tool never changes the maintainer's settings.
