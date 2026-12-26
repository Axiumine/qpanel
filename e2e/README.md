# End-to-end tests

The whole app from a fresh install: the web app behind the parent's nginx with TLS, the four services, PostgreSQL and a
Redis cluster, driven by Playwright, with screenshot baselines. Why and what was weighed: ADR-097.

**It runs once, on the pull request of the parent repository that pins the versions** (`.github/workflows/e2e.yml`, on the
runner labelled `qpanel-e2e`), and only when that pull request moves a submodule pointer or changes `e2e/`, `nginx/`,
`.nvmrc` or the workflow. Not on a push to `main`, not on a tag, not in a sub-repo, never for a fork or Dependabot. It is
CI only: nothing here is run on a workstation.

## What a run does

| Step | Script |
|---|---|
| install the packages, build the public authorization service and the web app | the workflow |
| certificate, nginx, PostgreSQL (`sql/bootstrap.sql -v env=prod`), Redis cluster (`redis/bootstrap-acl.sh`), migrations, Keygrip keys, master key, the four services | `stack/up.sh` |
| the specs, in the pinned Playwright image | `stack/test.sh` |
| after a failure: logs and traces, with every secret removed | `stack/logs.sh`, `stack/scrub.py` |
| remove everything | `stack/down.sh` |

All containers share one network namespace that has **no network**: no port is published on the runner, and no call can
leave, from the browser or from a service (map tiles, geocoder, Sentry, mail). No service needs a mail server to start, so
there is none: `requestEmailChange` answers that mail is not set up.

Every key and password is made for the run and masked in the job log. A failed run uploads `e2e-failure` (test results,
traces, service logs), scrubbed first; if the scrub fails, nothing is uploaded.

## Add a spec for an area

One file, `tests/<area>.spec.ts`. Nothing to register.

```ts
import { expect, expectScreen, test } from '../support/test.ts'

test('the clients page opens', async ({ signedInPage: page }) => {
  await page.getByRole('link', { name: 'Clients' }).click()
  await expect(page.getByRole('heading', { name: 'Clients' })).toBeVisible()
  // The rows are whatever the specs before this one left: masked.
  await expectScreen(page, 'list.png', [page.getByRole('table')])
})
```

- `tests/first-run.setup.ts` runs first and creates the admin. The specs share **one install**, in the order of their file
  names, one at a time: a spec must not count on rows that another spec made or did not make.
- Use `signedInPage`: one login for the whole run. Use `page` only to test signing in or out. The page is where the spec
  before left it: start by moving to your area through the menu.
- Move with the app's links, not `page.goto`: each load costs a refresh, and nginx limits it, the login and the domain
  service (`nginx/conf.d/20-rate-limit.conf`). A `429` in a trace means a spec is faster than the edge allows.
- Leave no dialog open: the next spec gets the same page.
- `expectScreen` masks `<time>` elements and dates written as `MM/DD/YYYY`. Pass more locators as its third argument for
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
