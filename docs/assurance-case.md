# Assurance case

Why the security requirements of qPanel are believed to be met, and where that belief stops. The controls are described in
[`security.md`](./security.md); this arranges them as claims with their evidence.

## Security requirements

1. A stored password, key or connection secret is readable only by the admin, after authentication, one value at a time, leaving a trace.
2. A copy of the database, of a backup or of Redis alone discloses no stored secret.
3. Nobody without the admin's credentials gets a session, and a session ends when the credentials change.
4. What is published (the two npm packages) is what the tagged source builds.

qPanel assumes a private network (ADR-020), one admin, and hosts whose root users are trusted.

## Threat model

| Attacker | Wants | Stopped by |
|---|---|---|
| Somebody on the LAN without credentials | a session, or a stored secret | TLS at the edge, rate limits at nginx and in the services, bcrypt, signed sessions (ADR-053), a host firewall around the service ports (set by the operator) |
| Somebody with a stolen access token or an unlocked browser | stored secrets | a password typed within ten minutes before a reveal, the reveal rate limit, the audit row |
| Somebody who reads or writes Redis | a forged session | session hashes signed with a key Redis never holds; Keygrip keys wrapped under a key Redis never holds |
| Somebody who obtains a database dump or a backup | the secrets | envelope encryption with a master key that is in no dump; dumps encrypted to a key that host does not hold |
| A script injected into the web app | the secrets | a strict Content Security Policy, no third-party script, plaintext only in component state for 30 seconds |
| One compromised service | control of another service; the master key, from any service but the resource one | one system user per service (ADR-066), a sandboxed unit, only the resource service may read the key folder. A compromised resource service holds the key, and the public and refresh services hold `SESSION_SIGNING_KEY` ([accepted risks](./security.md#accepted-risks)) |
| A hostile pull request or dependency | the CI runners, a release | approval before a fork's workflow runs, only listed actions pinned by SHA, the packages built on a GitHub-hosted machine (ADR-052), no npm token anywhere |

## Trust boundaries

- **Browser to nginx:** HTTPS. Everything the browser sends is untrusted and checked again by the service.
- **nginx to services:** the services trust nginx for the client address only.
- **Services to PostgreSQL and Redis:** the LAN. The services connect with roles that cannot change the schema (ADR-015). No TLS (ADR-016).
- **Service processes to the master key:** a file only the resource service's user may read.
- **GitHub to the runners and the hosts:** code is built and checked before it runs; a host deploys a tag and a commit the operator names.

## Secure design principles

| Principle | How it is applied |
|---|---|
| Least privilege | a database role per duty, a Redis user per environment, a system user per service, units without capabilities |
| Fail closed | a missing setting stops the program at start; an unknown session, key version or topology is refused |
| Complete mediation | every resource operation checks the session before it reads the body of the request |
| Economy of mechanism | one admin, no roles; one place (`revealSecret`) returns a plaintext |
| Separation of secrets | the master key, the cookie key and the session signing key are three keys, held by different programs |
| Open design | the source and the decision records are public; the security rests on the keys |

## Common weaknesses and what counters them

| Weakness | Counter |
|---|---|
| Injection | parameterised queries through Kysely; database constraints beneath the checks of the services |
| Cross-site scripting | React's escaping, no HTML built from data, the Content Security Policy; links from stored addresses limited to a list of schemes |
| Cross-site request forgery | `SameSite=Strict` cookies, Apollo's CSRF prevention, POST only |
| Broken authentication | opaque signed sessions with a life limit, one-time refresh rotation, rate limits, audit of failed logins |
| Sensitive data exposure | AES-256-GCM per value with the row and purpose as authenticated data; no plaintext in logs, errors or lists |
| Vulnerable components | Dependabot, `trivy` as a gate, semgrep, CodeQL |
| Secrets in the repository | a secret guard in `pre-commit`, the only check of secret-bearing files; semgrep's secret rules over the code folders of the package repositories in CI; a scan of the whole history, run by hand (`scripts/history-scan.sh`) |

## Evidence

On every pull request of a package repository: lint, type checks, tests at 100% coverage, property tests of the code that takes outside
input, semgrep, trivy and CodeQL. On every pull request of the root repository: self-tests of the operations scripts and the edge, and
CodeQL. On a version tag of a package repository: a check that a pull request tested the tagged tree (the tests do not run again),
mutation testing at a score of 100 and Qodana ([`ci-and-hooks.md`](./ci-and-hooks.md)).
⚠️ Only the two libraries are released by such a tag today: the four services and the web app have no release of their own, and a deploy of the
root tag runs neither.

## Limits

The accepted risks are listed in [`security.md`](./security.md#accepted-risks). Nothing has run on a server yet, and no outside audit or
penetration test has been made.
