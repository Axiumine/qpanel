# ADR-041 — The tests and the gates take a setting from Infisical when no file or shell holds it

**Status:** accepted · **Date:** 2026-12-01 · **Deciders:** owner · **Plan:** — · **Supersedes:** [ADR-040](./ADR-040-service-secrets-may-come-from-infisical.md) in part (the tests and `*_TEST` names stay on env files) · **Superseded by:** [ADR-055](./ADR-055-the-qodana-token-comes-from-infisical-alone-read-with-the-sdk.md) in part (the Qodana token, the gates' client), and in full by [ADR-057](./ADR-057-qodana-runs-once-per-release-in-ci-and-never-on-the-workstation.md)

## Context

ADR-040 kept the tests, every `*_TEST` name and a `qpanel-db-setup` run against the test database away from Infisical.
The owner then asked that the tests be able to contact Infisical when they need to, and wants to keep the Qodana token
there.

Forces: a gate must not come to depend on Infisical where nothing is missing; a mutation run starts the tests once per
mutant, so a load belongs in the process that starts the workers; the tests read the env files only after their
configuration is loaded, and the hooks and `qodana.sh` may run where direnv does not, so whoever loads has to find the
settings itself; Node reads `NODE_EXTRA_CA_CERTS` as it starts and no later; a hook never reads a secret's value into its
output; CI runners never use the LAN.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. One script, `.githooks/gate-env.mjs`, the same in every package repo, that asks only for names without a value | one rule for tests, Qodana and hooks; uses the shared client; nothing is written to disk | a copy in seven repos, kept equal by the drift check |
| B. A load in each test setup file | no hook changes | every worker of every mutant logs in; Qodana and the hooks' pre-flight stay as they were |
| C. `infisical run -- …` around each gate | no code | the CLI on every machine; every secret of a folder reaches the process |
| D. Leave the tests on env files | no gate depends on a service | what the owner asked for is not done |

## Decision

**A.**

- **Only what is missing.** The loader reads the shell and the env files in the order the tests do, and contacts
  Infisical only when a name it was asked for has no value and an `INFISICAL_*` setting is there. A value that is set
  wins. With nothing missing, or no setting, nothing is asked.
- **Names:** what each suite needs to reach its datastores (`DATABASE_URL_TEST`, `DATABASE_MIGRATOR_URL_TEST` in
  `qpanel-db-setup`, the `REDIS_*` names) and `QODANA_TOKEN`. Nothing else those folders hold reaches the process.
- **Folders:** `/shared` and `/<repo name>`, as for the services, in every package repo (`qpanel-common` and
  `qpanel-admin` too). A repo's Qodana token goes in its own folder. `INFISICAL_SECRET_PATHS` names others.
- **Where it runs:** the vitest configs and `stryker.config.mjs` (once, in the process that starts the workers, which
  inherit what it set), `qodana.sh`, and the hooks' pre-flight checks, which now let a missing value through when the
  settings are there.
- **`qpanel-db-setup --test`** asks when the `*_TEST` URL it reads has no value, and for that URL alone.
- **Fail closed:** a missing value that cannot be fetched ends the gate with the client's message, which names settings
  and statuses, never a value.
- **Certificate:** when an env file, not the shell, names `NODE_EXTRA_CA_CERTS`, the loader adds that file to the
  authorities its own process trusts. Verification is never switched off.
- **CI** sets no `INFISICAL_*` variable, so it asks nothing and runs as before.
- Everything else of ADR-040 stands: a service never takes a `*_TEST` name, `NODE_ENV` or `QODANA_TOKEN` as it boots,
  and the master key stays a file.

## Consequences

- **Easier:** a test setting or a Qodana token can be kept and rotated in one place; a new machine needs the five
  settings instead of every value.
- **Harder:** on a machine whose files have a gap, even a unit test run needs Infisical to answer. The hooks' pre-flight
  can no longer tell that a value is missing before the gate starts when the settings are there: the gate itself says so.
  The identity of a developer machine can read the test folders, so it is one more reason to give each machine its own.
- **Revisit when:** CI should take its settings from Infisical; a gate needs a value that must not reach a developer
  machine.

## Compliance

- `qpanel-common`'s `test/gateEnv.test.mts` pins the behaviour of the script; `./scripts/hooks-drift-check.sh` refuses a
  copy that differs from `qpanel-common`'s.
- Each repo's `test/support/gateEnv.mts` lists the names its suite may take. A new variable a suite needs is added there
  in the same change.
- A violation: a gate that contacts Infisical with nothing missing; a CI job with an `INFISICAL_*` variable; a value in
  the output of a hook, of `qodana.sh` or of the loader.
