# First-run setup for local playtests

## Why

A fresh Cops and Robbers checkout can run the automated tests once its development tools are installed. Running a real playtest still assumes a maintainer's machine. The contributor needs a separate Arcade Base checkout, a populated test server directory, a game profile with MCP enabled, and a Steam launch option that invokes a private wrapper. The wrapper's parent process is also how the runner currently pairs the primary game with its launcher.

The maintainer approved moving that setup into `make playtest`. A contributor with native BeamNG.drive, BeamMP Launcher, and the project's Linux development prerequisites should be able to run a guest-compatible suite from a fresh checkout. The command should leave Steam's saved launch options and the player's normal BeamNG and BeamMP data as it found them.

## Goals

- Start an existing suite from the game's checkout with `make playtest SUITE=<name>`. An explicit suite name continues to identify what the command runs.
- Find the released Arcade Base runner through the game's trusted pin and locate the installed game and launcher. Keep the explicit trusted runner override for development and maintainers.
- Provision a private local test server and isolated game and launcher profiles when they are missing. Enable MCP in the test profile and leave the player's profile alone.
- Start the installed launcher under the runner's supervision. Give the primary game its test profile and launch ID as arguments for that launch. Use Steam when the child is confined to the managed profile from startup, and the isolated native launch elsewhere. Retain the namespace isolation already used for extra clients.
- Keep staged commit selection, suite role names, test reports, restart behavior, and server fixture handling available to existing callers.

## Non-goals

- Installing Steam, obtaining a game license, installing system packages, or supporting Windows and Proton in this change.
- Provisioning a public BeamMP server or automating a Steam or BeamMP sign-in.
- Redesigning `make game`, normal game launches, or deployment.

## Anti-goals

- An automated test writes to a player's ordinary saves, settings, mod cache, Steam launch options, or launcher credentials.
- A run claims another launcher or server, changes an existing test fixture implicitly, joins a live server, or kills a player's unrelated game.
- A failure before startup, a partial launch, or an interruption leaves processes or join requests that can affect another run.
- A suite that depends on a persistent BeamMP identity silently runs as a guest.

## Approaches

**Start the managed launcher independently and give the game per-launch arguments.** This is the chosen approach. The runner can verify launcher ownership using its service and the actual connection. BeamNG documents a per-launch user folder, so the primary client can use the same test data as its isolated launcher without a permanent change in Steam. Enable a Steam launch route only when the game and its children inherit confinement before their first write. Verify that both arguments reach the real engine. [BeamNG launch arguments](https://docs.beamng.com/modding/programming/launch_arguments/#user-folder-and-mods)

**Start every client directly from the native game executable.** The extra clients already use this path. It gives the runner more direct process control. Use it as a tested fallback for a Steam session with conflicting launch options. Starting all primary clients this way would lose their ordinary Steam runtime integration even when Steam can honor the test profile.

**Install a Steam wrapper automatically.** This would preserve the current parent-process check. It would also keep a per-account modification to ordinary Steam launches, which conflicts with the approved first-run behavior.

## Command behavior

### Discover and stage

1. Resolve the runner from the trusted game pin unless the caller supplied a trusted `ARCADE_BASE` checkout. Require an initialized clean submodule at the committed gitlink and the canonical Arcade Base URL. The current Cops and Robbers pin predates the runner, so the new default ships when the game pins an Arcade Base release that contains it.
2. Resolve a native Steam library and the BeamNG executable and locate BeamMP Launcher. Custom libraries and paths containing spaces are supported. A missing dependency or ambiguous path gets a specific error before staging or starting clients.
3. Use a configured local test server when one is already present and passes the existing staging checks plus the loopback binding check. Preserve its config and fixture. A partially configured directory is reported as such, with its files left in place.
4. On a fresh checkout, provision a test-only server config and a supported, verified release binary in one temporary sibling directory. Publish it atomically, without overwriting an existing directory, after validation. A marker identifies server directories created by the runner, so retry can recover its own interrupted setup while leaving unknown directories alone. Use a loopback bind and private guest-enabled server. Reuse an existing compatible server executable when available. First use may need network access for the binary and installation content the game or launcher normally obtains. Use the existing staging command to package the reviewed commit and keep the suite files from it. [BeamMP server configuration](https://docs.beammp.dev/en/server-owners/configuration.html)

BeamMP documents that a private server can start with a nonempty placeholder key. Validate that behavior on the supported server build and confirm a guest can actually join it before calling the clean-checkout setup complete. Keep real keys out of generated defaults, logs, and reports. [BeamMP AuthKey documentation](https://docs.beammp.dev/en/server-owners/authkey.html)

### Prepare and start

- For the primary client, create a managed profile separate from the player's ordinary BeamNG folder. The profile includes MCP configuration, the launcher address and port, and the playtest kit. Use a separate launcher data directory. Apply the existing destination and tree checks before writing. If the launcher needs a bind mount over its hardcoded game folder, handle an absent default folder inside the private namespace.
- A suite explicitly declares guest support when it can run with a guest primary client. Existing suite declarations keep their signed-in primary client semantics. Add a guest-compatible smoke suite to give a fresh user a supported first run. For suites that require an account, provide a sign-in mode that opens the managed profile and launcher without staging or joining a server. It lets the player sign in directly in BeamMP and check readiness without copying login data from their ordinary launcher or automating credential entry.
- Start the launcher as a tracked user service and verify its core listener before starting the game. Verify the primary game process by its fresh launch ID, effective profile, and process identity. Verify its actual connection to the recorded launcher and preserve the existing server and secondary-port checks before and after the join.
- Inspect the effective Steam launch options before starting a Steam process. Use the isolated native route for the known old `beammp-steam` override, conflicting profile options, settings the runner cannot safely interpret, or an unconfined Steam handoff. A Steam client receiving the command through IPC does not inherit the caller's mount namespace. Use that route only if the game itself is launched with a protected normal profile before initialization. Post-start argument or folder checks cannot supply that protection. Preserve normal Steam settings on both routes.
- An open ordinary primary game may prevent Steam from starting a second instance. Detect this before staging and report that the player needs to close that instance. Cleanup only targets game, launcher, and disposable server instances recorded for the run.
- Handle a blank game profile without requiring a separate setup run. If BeamNG's first-drive intro or a BeamMP consent prompt blocks startup, tell the player what the game is waiting for and continue when they finish. A timeout ends the run with that explanation and the usual cleanup.

### Finish and retry

- Keep reports, staged suite snapshots, game logs, and launcher logs under the run's report directory. Persistent test profiles and a verified server cache can be reused. A runner-provisioned disposable server uses a unique per-run unit recorded before staging starts. Verify that the actual loopback listener belongs to that unit. Remove the run's join requests and stop its managed processes on success, failure, interruption, or recovery. Leave a caller-supplied test fixture and its existing lifecycle intact.
- A retry after a failed first-time provision uses a complete verified binary and config or reports a precise error. A broken or partial setup must never be treated as ready. Keep the existing per-account run lock.

## Automated acceptance

- A fresh checkout with stub Steam, launcher, and release-server sources reaches the suite's start path without an explicit runner path, preexisting game profile, or manual server config. It passes the exact launch ID and profile as arguments and changes only managed paths.
- A checkout with a verified test server and fixture keeps their contents through provisioning. Missing or partial inputs, conflicting ports, symlink or mount aliases, the old Steam wrapper, and a running ordinary game take the specified recovery, fallback, or refusal path while preserving the player's data and processes.
- Simulated guest startup, account-required startup, rejoin, launcher replacement, cancellation, and recovery exercise the same ownership checks and process cleanup as the normal entry point.

## In-game acceptance

1. On native Linux with the game and launcher installed, use a fresh checkout and an account with normal Steam launch options. Start the guest-compatible smoke suite. Verify the staged commit, managed user folder, unchanged ordinary profile, server's loopback listener, expected client roles, and resulting report. Observe first-drive and account prompts from an empty managed profile and verify the runner either completes setup or explains any interaction the game requires.
2. Repeat a two-client suite, then cancel a later run while a client is starting. Verify that only the run's processes and join requests are cleaned up and a subsequent run succeeds.
3. Sign in through the managed profile and confirm an account-required suite uses the same identity after a restart. With the old Steam wrapper still saved, confirm the runner uses the isolated native launch and preserves the saved Steam options.
4. Verify that the existing maintainer fixture can still be selected for Cops and Robbers #74 and that its host-only steps retain the necessary permissions. The six checks on that ticket remain their own playtest.
