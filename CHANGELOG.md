# Changelog

## [0.4.4] - 2026-12-19

### Security
- **Release signing keys rotated** (same change as 0.5.1, for agents still on 0.4). `updater::VERIFYING_KEYS` now holds a new `sb-release-primary` and `sb-release-backup`. Both previous private keys were lost at the same time (not leaked), so there was nothing left to sign a handover release with. Agents built with the old pair reject every new release and must be reinstalled once with their install script, which checks the `.sha256` and not the signature; from then on they update themselves again. The old public keys are removed.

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
