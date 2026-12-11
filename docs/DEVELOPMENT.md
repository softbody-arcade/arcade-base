# Developing Arcade Base

Setting up a machine and running the checks. How to contribute is in [CONTRIBUTING.md](../CONTRIBUTING.md); the full rules for people and coding agents are in [AGENTS.md](../AGENTS.md).

## Prerequisites

Needed to contribute today (`make test`, the hooks and the board script):

- `python3` for the privacy check and its tests
- `git` 2.41 or newer (the privacy check uses `--attr-source`)
- `ssh-keygen` for SSH commit signing
- Bash 4.4+, `jq` and `gh` 2.106+ for `scripts/board` and its tests
- `luajit` 2.1 (with `ffi`) for the playtest checks in `make test` (`make playtest-check`) and the multi-client conductor

Needed for the engine probe checks (`make probes-check`), and for the rest once game code moves here from Cops and Robbers:

- `lua5.3` for tests and Lua checks (used by `make probes-check` today)
- Node 22 with npm for UI checks
- `zip`, `unzip`, `rsync`, `gzip`, `sha256sum` (GNU coreutils) and GNU tar for packaging

`make doctor` checks these two groups and your contributor setup, so until you install the second group it reports those tools as missing. Everything in the first group must pass.

### Managed multi-client playtests

These prerequisites apply when you [run a managed playtest](multi-client-playtests.md#one-time-setup) and fall outside the checks in `make doctor`.

- `flock`, `findmnt`, `mount`, `mountpoint` and `unshare` (util-linux), with unprivileged user and mount namespaces enabled. Creating an absent ordinary profile path in a private namespace uses OverlayFS with `userxattr`.
- `ss` (iproute2) and systemd user services (`systemd-run --user`)
- A native Steam installation of BeamNG.drive, and the BeamMP launcher as `beammp-launcher` on `PATH` or in `~/.local/bin`
- For automatic local server provisioning, `curl` and Python 3.11+ (or Python 3.9+ with `tomli`)

The legacy [personal session](multi-client-playtests.md#personal-game-sessions) started by `make game` uses the `beammp-steam` Steam launch wrapper and requires MCP enabled in the ordinary game profile.

## Checks

- `make test` runs the tests of the privacy check, the board script, the doctor and the release scripts.
- `make privacy` scans the tree for personal data and private server details.
- CI's `links` job checks relative links and heading anchors in `AGENTS.md`, the root docs and `docs/` with [lychee](https://github.com/lycheeverse/lychee) 0.24.2, offline; CI downloads it and checks its SHA-256 before running it. To run it locally, install lychee and run `lychee --offline --include-fragments AGENTS.md CONTRIBUTING.md README.md SECURITY.md docs`.
- `make version V=x.y.z` starts a release (see below).
- `make hooks` turns on the pre-push privacy check (once per clone, from a checkout of `develop` you trust).

The `docs/` folder is also an [Obsidian](https://obsidian.md) vault: open `docs/` with **Open folder as vault**. The shared `docs/.obsidian/app.json` keeps links in the plain Markdown format GitHub shows. Workspace layout, themes and plugins stay local.

### One vault for every repo (optional)

To read every repo's docs in one Obsidian vault, make a folder outside the checkouts with a link to each checkout's `docs/`, and open that folder as a vault:

```sh
mkdir -p ~/softbody-docs
ln -s ~/Projects/beammp-arcade-base/docs ~/softbody-docs/arcade-base
ln -s ~/Projects/beammp-cops-and-robbers/docs ~/softbody-docs/cops-and-robbers
```

Add a `README.md` at the top of `~/softbody-docs` that says what the vault is: each folder links to a repo's `docs/`, `arcade-base/README.md` is the starting point, and edits change the checkouts, so they go through a branch and PR. Adjust the paths to where your checkouts are. Links inside each repo's docs keep working; links that leave a repo's `docs/` (to its README or source files) point outside the vault. Each repo's own `docs/` stays a vault of its own too.

## Releases

The version lives in `VERSION`. Feature branches never change it. To release, run `make version V=x.y.z`: it builds the version commit on top of `origin/develop` (not your local branch), pushes it as `release/x.y.z` and opens the **Release x.y.z** PR into `main`, without touching your checkout. Merging that PR publishes the release, and the release workflow then opens a PR that merges `main` back into `develop`. For a hotfix, `make version V=x.y.z FROM=main` starts the release branch from `main` instead. A repo's first release always comes from `develop`: before it, `main` holds only the first commit, without CI or the release workflow. A release is the tag and a GitHub Release with generated notes; it has no assets until the base ships a mod.
