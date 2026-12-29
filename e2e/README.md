# End-to-end tests

The whole app from a fresh install: the web app behind the parent's nginx with TLS, the four services, PostgreSQL and a
Redis cluster, driven by Playwright, with screenshot baselines. Why and what was weighed: ADR-097.

**It runs once, on the pull request of the parent repository that pins the versions** (`.github/workflows/e2e.yml`, on
`runner4`), and only when that pull request moves a submodule pointer or changes `e2e/`, `nginx/`,
`.nvmrc` or the workflow. Its check `e2e` is required to merge (ADR-104): the workflow starts on every pull request to
`main`, and on one that changes none of those `e2e` passes without running a test. Not on a push to `main`, not on a tag, not in a sub-repo, never for Dependabot. A fork's pull request is tested on a GitHub-hosted `ubuntu-24.04` (ADR-106). It is
CI only: nothing here is run on a workstation.

## What a run does

| Step | Script |
|---|---|
| install the packages, build the public authorization service and the web app, once | the workflow |
| list the tests, then for each one, many at once: a fresh install, the test, its removal | `stack/run.sh` |
| certificate, nginx, PostgreSQL (`sql/bootstrap.sql -v env=prod`), Redis cluster (`redis/bootstrap-acl.sh`), migrations, Keygrip keys, master key, the four services | `stack/up.sh` |
| the first-run setup and the one test, in the pinned Playwright image | `stack/test.sh` |
| after a failure: that install's logs and traces, with every secret removed | `stack/logs.sh`, `stack/scrub.py` |
| remove the install, and at the end whatever is left of the run | `stack/down.sh` |

## Every test has its own install

A test starts from a fresh install with one admin and nothing else, so no test sees what another made and no order
matters between them or between files. A new `test()` is a new install: nothing to register.

The installs run at once, **one per core** as long as the free memory and the kernel keys of the runner's user hold them
(one key a container, 200 by default), so a run is as long as its slowest tests and not their sum. `run.sh` prints how many it runs and, at the end, what an install took at its peak and how much
swap was in use. Repository variables change the numbers: `E2E_PARALLEL` (at once), `E2E_STACK_MB` (memory counted for
one, 1600) and `E2E_MEM_RESERVE_MB` (left to the host, 8192).

All containers share one network namespace that has **no network**: no port is published on the runner, and no call can
leave, from the browser or from a service (map tiles, geocoder, Sentry, mail). The domain service and the daily domain
reminder are what call outside, and `stack/fake-outside.mjs`, preloaded into them, ends those calls inside the stack:

- a mail is sent on over HTTP to `stack/mail-sink.mjs`, a mail server that stands in for SocketLabs and takes only the
  configured server id and key. The specs read what it took (`sentMails()` in `support/stack.ts`);
- the place search knows three towns.

The mail server also stands in for the reminder's systemd timer: `runDomainReminders()` runs the command the unit runs,
as a process of its own, with the unit's environment alone. It is preloaded into the domain service and has no container
of its own: the runner's kernel limits the keys of its user, each container takes one, and the installs that run at once
are close to that limit (`unable to create session key: disk quota exceeded`).

Every key and password is made for the run and masked in the job log. A failed run uploads `e2e-failure` (test results,
traces, service logs), scrubbed first; if the scrub fails, nothing is uploaded.

## What it does not prove

- Delivery by the real SocketLabs account to a real mailbox: sender domain, spam filtering, the key of a host.
- The host's own setup: the systemd units and timers, the real certificate and LAN range, its nginx if it is not this one.

## Add a spec for an area

One file, `tests/<area>.spec.ts`. Nothing to register.

```ts
import { expect, expectScreen, openSection, test } from '../support/test.ts'

test('the clients page opens', async ({ signedInPage: page }) => {
  await openSection(page, 'Clients')
  await expect(page.getByText('No clients found.')).toBeVisible()
  await expectScreen(page, 'list-empty.png')
})
```

- `tests/first-run.setup.ts` runs first on every install and creates the admin.
- Use `signedInPage`: a page already signed in. Use `page` only to test signing in or out. Start by moving to your area
  through the menu.
- Move with the app's links, not `page.goto`: each load costs a refresh, and nginx limits it, the login and the domain
  service (`nginx/conf.d/20-rate-limit.conf`). A `429` in a trace means a spec is faster than the edge allows.
- A test makes the data it needs. Deleting it at the end is how delete is tested, not a duty to the next test.
- The host is busy with as many installs as it has cores: wait for a state with `expect`, never for a time.
- The browser is slowed to stay under the edge's rates (`support/pace.ts`). The service's own limits still hold: 20
  logins per 15 minutes, 30 reveals a minute, 5 email changes and 10 password changes an hour.
- A context a spec makes itself goes through `prepare(context)` first.
- `expectScreen` pictures the whole page. It closes the toasts first (`{ toasts: true }` keeps them) and masks `<time>`
  elements, dates written as `MM/DD/YYYY`, counts of days and meters. Pass more locators as its third argument for
  anything else that changes from run to run, such as a generated id.

## Baselines

`snapshots/<spec file>/<name>.png`, committed. They are made on the CI runner, never on a workstation.

- **A new screenshot**: push. The test fails because the baseline is missing, and the run's artifact `e2e-snapshots`
  holds it. Look at it, commit it, push.
- **The app looks different on purpose**: rewrite them all on your branch, then commit what changed.

  ```sh
  gh workflow run e2e.yml -R Axiumine/qpanel --ref <branch> -f update_snapshots=true
  rm -r e2e/snapshots   # `gh run download` does not write over a file
  gh run download <run id> -R Axiumine/qpanel -n e2e-snapshots -D e2e/snapshots
  ```

  Look at every changed picture before the commit: a baseline accepts whatever it was made from.

The Playwright image (`stack/common.sh`) and `@playwright/test` (`package.json`) are one version: change them together,
then rewrite the baselines.
