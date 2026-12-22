# Changelog

## [Unreleased]

### Added
- `scripts/update-agent.sh <agent> [version]`: updates an installed agent by hand on Linux. It only replaces the binary (checks the `.sha256`, keeps the previous binary as `.bak`, restarts the service and rolls back if it does not start); configuration, token and systemd unit are left alone, unlike the install script. For agents that cannot update themselves, such as those built before the 2026-12-19 key rotation.

### Fixed
- `install-lib.sh`: `sb_fetch_latest_version` reads the `releases/latest` redirect instead of the GitHub API, as `install-lib.ps1` already did. The API sometimes returns its JSON on a single line, which broke the parsing: the download URL came out wrong and the install failed halfway (`curl: (3) bad range specification in URL`). It also avoids the API limit of 60 requests per hour and IP.

## [0.5.1] - 2026-12-19

### Security
- **Release signing keys rotated.** `updater::VERIFYING_KEYS` now holds a new `sb-release-primary` and `sb-release-backup`. Both previous private keys were lost at the same time (not leaked), so there was nothing left to sign a handover release with. Agents built with the old pair reject every new release and must be reinstalled once with their install script, which checks the `.sha256` and not the signature; from then on they update themselves again. The old public keys are removed.
- `install-lib.sh`: the systemd units written by `sb_write_systemd_unit` get per-agent hardening from `sb_systemd_hardening` (a table keyed by service name). `UMask=0077` for titanvault, oxipulse, cupraflow, securyblack-agent and any unknown agent; `StateDirectory=` with `StateDirectoryMode=0700` for ferro-sentry, titanvault and cromoforge; `NoNewPrivileges=yes` for titanvault, oxipulse, cupraflow and securyblack-agent; `PrivateTmp=yes` for titanvault, cupraflow and securyblack-agent. ferro-sentry and cromoforge keep `UMask=0022` because their child processes (package managers, docker build contexts) create files other users must read. No `ProtectSystem`/`ProtectHome`: every agent writes its config under `/etc` and some read the whole system. Applies on the next (re)install; the units of running servers are not rewritten.
- `SB_SYSTEMD_UNIT_DIR` overrides where the unit is written (default `/etc/systemd/system`), for tests.

## [0.5.0] - 2026-11-16

### Changed
- **Breaking:** `REQUIRE_SIGNED_COMMANDS` is gone. Each agent now decides in its own code whether to require signed orders, with the new `SigningContext::require_signature` field. With `true`, the intake rejects orders that are unsigned, badly signed or expired; with `false` it keeps accepting them with a warning, as before. This lets signatures be turned on one agent at a time. Agents that build a `SigningContext` must add the field (`false` keeps the current behaviour).

## [0.4.3] - 2026-11-13

### Security
- `self_update` 0.42 -> 1.3: brings `zip` 9.5 (was 2.4; GHSA-m665-v7pm-7grj critical, GHSA-q7v9-x93c-xqv3 high, GHSA-8hxf-qr8p-62x4 medium). Releases are still verified with zipsign (`verify_tar`/`verify_zip`, asset name as context) against `VERIFYING_KEYS`.

### Changed
- The updater sets `no_confirm(true)`: `self_update` 1.x treats a closed stdin (systemd or Windows service) as "no" and would abort every update.
- HTTP goes through reqwest 0.13 with rustls on aws-lc-rs (was ring).

## [0.4.2] - 2026-10-23

### Added
- The command intake sends a `sig:ok` or `sig:<reason>` progress line before running each order (`missing_signature`, `missing_expiry`, `expired`, `malformed_signature`, `invalid_signature`, `no_keys`). edge-gateway stamps it in `server_commands.stage_times`, so the fleet can be measured before `REQUIRE_SIGNED_COMMANDS` is turned on. It is not a phase: the panel does not show it.
- `command_signing::verification_stage` and `VerifyError::code`, for agents that verify their own orders outside the intake (Nexus).

## [0.4.1] - 2026-10-23

### Fixed
- Old log files were never deleted: rotated files are named `<agent>.log.YYYY-MM-DD`, and the cleanup only looked at the `.log` extension. `logging::init` now keeps the last 7 files with the appender's `max_log_files`, pruning at startup and on every daily rotation.

## [0.4.0] - 2026-10-16

### Added
- `command_signing` (S4): `verify_command`, `enforce`, `canonical_json`, `build_message`, `SIGNING_KEYS` (slot 0: the production key generated on the API server on 2026-10-16; slot 1 free for rotation) and `REQUIRE_SIGNED_COMMANDS = false`.
- `CommandEnvelope.signature` (base64 ed25519) and `CommandEnvelope.expires_at` (Unix secs), both optional; `CommandEnvelope` now derives `Default`.

### Changed
- **Breaking:** `command_intake::spawn_server` takes a third argument, `SigningContext { server_token, target_agent }`. While `REQUIRE_SIGNED_COMMANDS` is `false` the intake accepts any verification failure (unsigned, invalid, expired) with a warning, so a token that does not match the server's shows up in the log instead of breaking the agent; with `true` it rejects them.
- A `command_id` already seen is never executed again: finished ones return the cached result, in-flight or timed-out ones are rejected (`IntakeError::Duplicate`).
- Updater anti-rollback: never installs a release whose semver is less than or equal to the current version.

### Fixed
- The command timeout restarted on every progress message, and never fired if a handler dropped its progress sender.
