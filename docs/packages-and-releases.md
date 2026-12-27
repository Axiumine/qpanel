# Packages, registry and releases

How packages are installed and how `qpanel-common` and `qpanel-db-setup` are released. Moved from the root `CLAUDE.md`; read it before you install or bump a package, change a registry setting, or release a package. Why: ADR-013, ADR-022, ADR-027, ADR-045, ADR-048.


- **Each repo commits a `.yarnrc.yml` with exactly three settings**: `nodeLinker: node-modules`,
  `enableScripts: false`, `enableTelemetry: false`. ⚠️ **No `npmRegistryServer` and no credential in
  it** — a project-level registry would override every developer's own mirror. Each `.gitignore` carries
  `.yarn/`, `.pnp.*` and `!.yarnrc.yml`.
- **On developer machines, installs go through the LAN Verdaccio proxy**, set machine-wide
  in `~/.yarnrc.yml` (`npmRegistryServer` + `unsafeHttpWhitelist`), never in a repo. A Yarn 4 lockfile
  records no registry URL, so the proxy never reaches git.
- **npm credentials live only in the owner's home rc files** (`~/.yarnrc.yml`, `~/.npmrc`; owner-managed —
  never read, print or create them) and in the proxy's own config — never in a repo, `env.example` template or `.env`:
  - the **proxy** needs no token for its npmjs uplink: `@axiumine/qpanel-common` and `@axiumine/qpanel-db-setup` are public
    (ADR-045, ADR-048); an old read-only `@thedoctorweb_agency` token can be dropped from it;
  - no publish token is needed on any machine (releases: next bullet). **Yarn 4 never reads any
    `.npmrc`**, and no repo ever has one.
- ⚠️ **Releases are published from a tag with npm trusted publishing (ADR-027, owner, 2026-11-28)**: bump and changelog
  in a pull request, merge it (ADR-058), then push the tag `v<version>`. `release.yml` in that repo runs the gates on a self-hosted runner (no test:
  it fails unless a pull request tested the tagged tree, ADR-096), then Qodana, then mutation testing (ADR-101), builds
  the tarball on a fresh GitHub-hosted VM (ADR-052, so that no shared runner touches what is published) and publishes it from a
  second hosted job with the workflow's identity: no token, no one-time code. The `build` job prints the tarball's SHA-256; a
  rebuild from the tag (`yarn install --immutable && npm pack`) must give the same. Never
  `npm publish` or `npm stage publish` by hand, except the one staged first publish of a new package name, which npm needs before it
  takes a trusted publisher (ADR-045, ADR-048).
- ⚠️ **No npm token on GitHub, ever** — no Actions secret, no Dependabot secret (owner, 2026-11-25).
- **The Qodana job of a release** (ADR-057): `release.yml` passes `INFISICAL_URL` and `INFISICAL_CA_CERTS` to `gates.yml` by name
  (declared under `on.workflow_call.secrets`), a failed scan prints each finding's rule, severity, file and line
  (`.github/tools/print-qodana-findings.py`), and the job's last step removes the `.idea` the container leaves, which the runner's
  user could not delete otherwise. A `v*` tag cannot be moved, so a release that fails costs a version number.

- **Patched tooling is forced with `resolutions` (2026-12-03)**: `tar` (under `node-gyp`), `qs` (under `typed-rest-client`) and
  `minimatch` (under Stryker, and under `graphql-config` in `qpanel-admin`) are held on affected versions by their parents'
  ranges. All are development tooling. Remove a resolution once the parent's own range admits a patched version.
