# First-run Playtest Setup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A fresh native Linux checkout can run an existing guest-compatible suite through `make playtest` with the game, launcher, and development tools installed.

**Architecture:** Arcade Base owns dependency discovery, managed profiles, launcher and game supervision, and private-server provisioning. Cops and Robbers resolves the pinned runner, supplies its test-server directory and staging command, and provides a guest-compatible smoke suite. The current conductor still owns the run lock, journal, join checks, and report.

**Tech stack:** Bash, LuaJIT, native Linux and systemd user services, Steam, BeamNG.drive, BeamMP, and Make.

**Spec:** [First-run setup for local playtests](../specs/2026-12-11-playtest-fresh-setup-design.md).

## Global constraints

- The normal entry point stays `make playtest SUITE=<name> [SHA=<commit>]`. The run stages the trusted commit and uses the suite files from that snapshot. `ARCADE_BASE` remains an explicit maintainer override.
- Steam's saved launch options, the player's usual profiles, and existing server fixtures stay under the player's control. The local server binds only to loopback. Runtime and network ownership checks remain in force through each join and restart.
- Use the existing per-account run lock, destination checks, atomic writes, launch IDs, and recovery journal. Cleanup may stop only processes and units verified as belonging to the run.
- Cover native Linux with the installed game's normal Steam runtime. Validate the isolated native launch fallback before enabling it for existing Steam overrides.
- Keep authentication data in the managed launcher. Use guest login only where the suite declares it can use a guest. An account suite keeps a persistent BeamMP identity.

## Review focus

- A Steam library or profile path contains spaces, or multiple installed library manifests disagree. Discovery needs deterministic selection or a clear error without misquoting paths. Task 1.
- A new managed profile faces an onboarding prompt or an account-only suite starts without a saved login. Detect the interaction and keep its effects inside the managed profile. Task 2.
- A launcher or game PID is recycled, a listener is replaced, or the conductor dies during a partial start. Recovery only touches the recorded run and its isolated data. Task 3.
- Initial provisioning is interrupted after a binary download, or a partial directory belongs to a maintainer. Retry recovers the runner's state and preserves the maintainer's files. Task 4.
- The game pin lacks the runner or a release artifact fails verification. The game reports the missing dependency; it never runs the latest branch as an implicit fallback. Task 5.

## Task 1: Resolve the game, launcher, and launch route

**Files:** Add `probes/playtest/lib/discovery.sh` and `probes/playtest/tests/discovery_test.sh`. Update `Makefile`.

**Consumes:** The account's Steam library metadata, `BEAMNG_GAME_DIR` when explicitly provided, the native app manifest, `PATH`, and the account home helper in `clients-common.sh`.

**Produces:** `discover_game` and `discover_launcher` each print an absolute executable path or return an error. `steam_launch_route` prints `steam` or `native` based on the effective saved launch options and whether the actual game process can launch inside the managed mount namespace. Select `native` whenever the namespace cannot be guaranteed at spawn, including Steam IPC handoff to an existing unconfined client. Each value is one shell argument regardless of embedded spaces.

- [ ] **Write the discovery fixtures.** Assert a stock installation and a secondary library with spaces both find their native executable. Assert a valid explicit game directory overrides discovery, while an invalid explicit directory produces a nonzero result and includes the path in the error. Assert conflicting valid installs produce an ambiguity error. Assert a missing launcher fails before any process starts.
- [ ] **Write the route fixtures.** Assert clean Steam configuration returns `steam` only with a launcher that guarantees confinement before startup. A saved `beammp-steam` command, conflicting user path, unconfined Steam IPC, or unrecognized launch wrapper must return `native`. Include VDF fixtures with escaped path characters and more than one Steam account. Assert all fixture files are byte-for-byte unchanged.
- [ ] **Run** `bash probes/playtest/tests/discovery_test.sh` and verify the new assertions fail on the missing discovery interface.
- [ ] **Implement the discovery interface.** Validate the app manifest and native executable before selecting a library. Treat explicit supported paths and ordinary installed launcher locations as inputs, not commands. Inspect launch options read-only. Add syntax and discovery checks to `playtest-check`.
- [ ] **Run** `bash probes/playtest/tests/discovery_test.sh`. Commit after the fixtures pass.

## Task 2: Prepare the managed primary profile and authentication

**Files:** Update `probes/playtest/clients`, `probes/playtest/lib/clients-common.sh`, `probes/playtest/lib/clients-ns.sh`, `probes/playtest/conductor/roles.lua`, `probes/playtest/conductor/clientctl.lua`, and the playtest join validation and kit. Extend the client, namespace, role, and join tests in `probes/playtest/tests/`.

**Produces:** A managed primary client under the existing managed clients root, in `primary/current` with launcher data in `primary/launcher`. Add `clients primary-prepare` for idempotent first-time setup. Carry an explicit `auth` value of `guest` or `account` in the primary role and join request. An omitted `auth` on an existing own role resolves to `account`; extra roles remain guests. Existing `kind` values retain their ownership meaning.

- [ ] **Write profile and namespace tests.** Start with no normal game folder, and separately with a normal folder containing sentinel settings and multiplayer mods. Assert the managed profile has MCP enabled, uses the selected launcher port, and never modifies either normal case. Exercise a symlink, hard link, alias to the normal user folder, and unexpected mount. Assert an invalid destination fails before the launcher executes. Include a second preparation and an interrupted first preparation.
- [ ] **Write role and join tests.** Assert an old own declaration uses account login and a new `auth = "guest"` declaration authorizes guest login only for that role. Assert invalid auth values are rejected and account identity never silently falls back to guest. Use fake engine status to exercise a first-drive prompt and a timeout with actionable output.
- [ ] **Run** `bash probes/playtest/tests/clients_test.sh && bash probes/playtest/tests/clients_ns_test.sh && luajit probes/playtest/tests/joinkit_test.lua`. Verify the new cases fail against the existing primary setup.
- [ ] **Implement managed preparation and auth resolution.** Reuse profile writers and tree checks. When the launcher's ordinary bind destination is absent, create a usable destination inside its private mount namespace while keeping the profile source visible. Reuse an existing managed launcher login only in account mode. Clip profile seeding to known noncredential test data; leave engine prompts for the player when they require consent.
- [ ] **Run** the task tests and `make playtest-check`. Commit the profile and protocol changes.

## Task 3: Start, supervise, and recover the primary client

**Files:** Update `probes/playtest/clients`, `probes/playtest/run`, `probes/playtest/lib/service-run`, `probes/playtest/conductor/main.lua`, `probes/playtest/conductor/clientctl.lua`, and the existing run journal and recovery code. Update the client, conductor, and run tests in `probes/playtest/tests/`.

**Consumes:** The discovered game, launcher, route, managed profile, and resolved authentication from Tasks 1–2.

**Produces:** An own-role launch tied to a run ID, a launcher unit, and a verified game PID and start time. Preserve `game_pid`, `launcher_pid`, and `launcher_log_offset` in the start result. Add runner mode `sign-in` to open the managed launcher and game for account onboarding, with no server staging or join request. The game recipe will expose it as `make playtest-sign-in`.

- [ ] **Write ordered start tests.** Assert the launcher unit is recorded before it starts and its core listener is verified before starting the game. With a confined Steam route, observe `-userpath` and `-arcadeLaunch` as separate arguments. Test an unconfined Steam stub that would drop the profile argument and write into the normal folder. Assert it is never invoked and the native launch preserves the normal-profile sentinel. Cover the existing wrapper on the same fallback path. An ordinary BeamNG instance must stop a conflicting Steam-route attempt before staging, without a signal to that game.
- [ ] **Write failure and recovery tests.** Exercise failed partial start, replaced listener, unrelated listener, PID reuse, wrong launch ID and folder, timeout, normal completion, rejoin, and forced conductor exit. Assert cleanup signals only a matching managed game, stops the recorded units, and removes only that run's requests. Assert a sign-in launch exposes no server join request and leaves reusable login state only in managed launcher data.
- [ ] **Run** `bash probes/playtest/tests/clients_test.sh && luajit probes/playtest/tests/conductor_clients_test.lua && luajit probes/playtest/tests/conductor_main_test.lua && bash probes/playtest/tests/run_test.sh`. Verify the new expectations fail.
- [ ] **Implement supervision.** Reuse the transient unit helper, per-run journal, PID start-time checks, connection matching, stage preflight, and post-join checks. Replace shared-wrapper ancestry with service and live endpoint verification. Launch the native binary inside the managed namespace. Enable the Steam branch only after proving how the game process inherits that confinement. A post-launch check does not enable the branch. Preserve the existing `make game` behavior by selecting its legacy lifecycle explicitly.
- [ ] **Run** the task tests and `make playtest-check`. Commit the process changes.

## Task 4: Provision and reuse the private server

**Files:** Add `probes/playtest/provision-server`, a pinned server asset manifest alongside it, and `probes/playtest/tests/provision_server_test.sh`. Update `probes/playtest/run`, its conductor and ownership checks, the run and conductor tests, `Makefile`, and [the runner guide](../../multi-client-playtests.md).

**Produces:** `probes/playtest/provision-server <test-directory>` sets up the existing server directory layout and prints `port=<decimal>` and `managed=<yes|no>` after validation. If the caller supplies a complete fixture, the helper reports its actual port with `managed=no`. A managed directory carries a marker. Tests use synthetic asset and installed-server sources.

**Managed server handoff:** In `--managed-server` mode `run` derives a unique `arcade-<run>-server.service` and the conductor records it before starting stage. Provide that unit name to the stager through `PLAYTEST_SERVER_UNIT`; the stager binds the server unit to the conductor's service. The conductor verifies loopback TCP and UDP bindings and service ownership. Normal staging uses the caller's existing unit and excludes it from owned server cleanup.

- [ ] **Write provisioning tests.** Assert a blank checkout yields a guest-enabled, private, loopback-only config and a verified executable. A provided test server keeps its contents and port. Invalid binds and incomplete user directories produce errors without a write. Exercise a download ending early, a digest mismatch, unusable binary, a concurrent directory appearing before publication, and a retry. Assert no run consumes a partial artifact.
- [ ] **Write the handoff tests.** With a fake stager, abort immediately after it starts the managed unit and verify journal recovery stops it, including on a second invocation. Exercise a wildcard bind or mismatched unit and verify that no join follows. Assert a caller's server retains its existing unit lifecycle.
- [ ] **Run** `bash probes/playtest/tests/provision_server_test.sh && luajit probes/playtest/tests/conductor_main_test.lua`. Verify the new interfaces and acceptance checks fail.
- [ ] **Implement provisioning.** Verify an installed compatible binary or a supported upstream release asset as specified by the manifest. Record exact version, platform, source URL, and SHA-256 for downloaded assets. Prove the selected asset runs on the target Linux setup. Use a per-directory lock and a verified same-filesystem staging directory, then publish with no replacement. Add the provisioning test to `playtest-check`.
- [ ] **Implement the managed server handoff.** Keep unit validation and journal entry before the staging subprocess. Check the bound endpoints after the stager returns and before allowing a join. Use the existing recovery path for a unit started by a stager that later failed.
- [ ] **Run** `bash probes/playtest/tests/provision_server_test.sh && make test`. Commit the provisioner and docs. Place the runner in the game's pin only through the existing Arcade Base release process.

## Task 5: Connect Cops and Robbers to the released runner

**Files in Cops and Robbers:** `Makefile`, `scripts/server`, `tests/playtest_targets_test.sh`, `tests/server_test.sh`, `docs/DEVELOPMENT.md`, `probes/playtest/README.md`, the new `probes/playtest/suites/cnr_playtest_smoke.lua` and its role declaration, and the existing base pin links updated by the pin procedure.

**Consumes:** The released runner from Arcade Base. Use a trusted explicit `ARCADE_BASE` during pre-release integration. Default resolution verifies the allowed Arcade Base URL, the actual submodule checkout, its clean status, and that its HEAD equals the trusted `HEAD:base` gitlink before executing the runner. Existing callers can still select their reviewed SHA and their configured test fixture.

**Consumes the server handoff:** The game passes provisioner output to the runner through `--managed-server` when appropriate, along with `--server-port` and `--server-log`. In the managed path, the game stager starts exactly the unit supplied in `PLAYTEST_SERVER_UNIT`, with the conductor service binding defined by Task 4.

- [ ] **Write the target tests.** Simulate a fresh clone with only a trusted pinned runner available. Assert `make playtest SUITE=cnr_playtest_smoke` resolves that runner, uses the provisioned port, and passes the staged suite and selected commit. Cover caller overrides, paths with spaces, and a half-configured existing server. Assert refusal with a missing, dirty, mismatched, or wrong-URL submodule, even when it contains an executable runner. Assert `make playtest-sign-in` starts the managed sign-in mode without staging a server. Assert the game stager starts the exact managed unit with its service binding and preserves the caller's unit path for existing test fixtures.
- [ ] **Run** `bash tests/playtest_targets_test.sh && bash tests/server_test.sh`. Verify the new first-run cases fail against the current Make targets.
- [ ] **Implement the game entry points and managed server handoff.** Wire trusted pinned-runner resolution and the provisioner into the normal playtest path before stage. Reuse the existing server script to stage the reviewed commit in the selected unit. Land the shared runner handoff first and verify it with a fake stager; then pin that release and exercise the real game stager. Preserve existing config and fixture handling. Provide a guest smoke suite that checks a synced local session and a Cops and Robbers client observation. Add it to the staged suite tests and include a clean-checkout command in the playtest guide.
- [ ] **Run** `make test` in both repositories. Verify relative links and privacy checks. Capture the verified changes in the game's integration PR after the appropriate Arcade Base release is pinned.
- [ ] **Run the live acceptance from the spec.** Use a fresh checkout with ordinary Steam launch options and an empty managed profile. Record the chosen game, launcher, and server versions, smoke report, two-client results, cancellation and retry, old-wrapper fallback, and stable account behavior. Observe any first-drive or consent prompt and verify whether the runner can identify it before the kit loads. Verify that #74 can still reach its host settings with the saved fixture. A desktop startup or game behavior that only passed a stub remains unverified until this step passes.
