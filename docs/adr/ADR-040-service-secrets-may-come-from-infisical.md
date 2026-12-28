# ADR-040 — A program may take its secrets from the owner's Infisical, read once, at boot

**Status:** accepted · **Date:** 2026-11-30 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** [ADR-041](./ADR-041-the-tests-and-gates-may-take-a-missing-setting-from-infisical.md) in part, [ADR-112](./ADR-112-infisical-is-reached-by-oidc-only.md) in part (the Universal Auth identity)

## Context

The owner hosts an Infisical instance on the LAN and asked for it to be integrated in every back end. Until now each
secret a program reads (database URLs, the Redis password, `KEYGRIP_KEK`, the mail key) sits in a file: the env files of a
developer machine, `/etc/qpanel/<env>/` on a server (ADR-025).

Forces: koa-utils builds its Redis client from the environment as it is imported, so secrets must be there before that; CI
runners never use the LAN; the tests run once per mutant and must not depend on a third service; the instance's certificate
is self-signed; a program that reads secrets over the network cannot start while that network service is down; the master
key of the vault is not an ordinary setting (ADR-007).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. A small client in `qpanel-common`, called by each program as it starts | no new dependency or binary; each program takes only the names it reads; tested like the rest | our own code for two HTTP calls |
| B. `infisical run -- node …` around every process | no code | the CLI on every machine; every unit and script wraps its command; every secret of a folder reaches the process |
| C. The Infisical agent writing env files | the programs stay as they are | one more daemon per host; the secrets end up in files again |
| D. The official SDK, `@infisical/sdk` | maintained upstream | brings AWS credential and signing packages, `zod` and `typescript` as dependencies into a credential vault, for two calls |

## Decision

**A.** `@thedoctorweb_agency/qpanel-common/config/infisical` logs in with a Universal Auth machine identity and reads the
folders of one project and environment. The four services and `qpanel-db-setup` call it after their env files are loaded.

- **Opt-in.** `INFISICAL_URL`, `INFISICAL_CLIENT_ID`, `INFISICAL_CLIENT_SECRET`, `INFISICAL_PROJECT_ID` and
  `INFISICAL_ENVIRONMENT`: all five, or Infisical is off and nothing changes. Some of them is an error.
- **Fail closed.** Once switched on, a program that cannot log in or read a folder does not start. `https` only, no
  redirect followed, ten seconds a request, no retry (the units restart a service), no cache.
- **What is already set wins.** Infisical fills only what the environment and the env files left unset or empty, and the
  program prints which names it took and which it kept, never a value.
- **Least privilege.** Each program names what it reads; anything else a folder holds never reaches its environment.
- **Never from Infisical:** `NODE_ENV`, every `*_TEST` name, and a `qpanel-db-setup` run against the test database. The
  tests and CI stay on env files.
- **Folders:** `/shared` and `/<repo name>`, the counterpart of `shared.env` and the per-service files; `qpanel-db-setup`
  reads `/shared` alone. `INFISICAL_SECRET_PATHS` names others.
- **The master key stays a file** (ADR-007). Only its path may come from Infisical. Putting the key in Infisical would let
  whoever holds that instance read every stored secret together with a database dump.
- **Certificate:** `NODE_EXTRA_CA_CERTS`, set before Node starts. Verification is never switched off.
- **The migrator's URL goes in a project of its own**, whose identity only the migrating run holds: an identity that every
  service holds must not be able to read the role that owns the tables.

## Consequences

- **Easier:** one place to set and rotate the secrets of an environment; a rotation reaches a service at its next restart.
- **Harder:** a service cannot start or restart while Infisical is down. The identity's client secret is now a secret each
  host holds in a file, and whoever reads it reads every folder the identity may. Whoever administers the Infisical host
  can read and change the secrets of every environment kept there.
- **Revisit when:** a service needs a secret that changes while it runs; the instance serves a certificate Node trusts by
  itself; Infisical's v4 secrets endpoint changes.

## Compliance

- Each program's `src/infisical.mts` lists the names and folders, and its test pins the list. A new variable a program
  reads is added there in the same change.
- `ops/deploy/preflight.sh` lets a secret be absent from a host's file only when that file sets all five settings, with
  `INFISICAL_ENVIRONMENT` equal to the host's environment; what the file still sets is checked as before.
- A violation: a test or a CI job that reaches a real Infisical; `NODE_TLS_REJECT_UNAUTHORIZED`; a value in a log line or
  an error; the master key in Infisical.
