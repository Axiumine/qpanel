# Architecture decision records

One file per decision, numbered in order. Copy [`ADR-000-template.md`](./ADR-000-template.md) to add one, and add
its row here. An accepted ADR is never rewritten to change its decision: a new ADR supersedes it. **Plan**
names the decision's row in the project plan (D1–D14), where it has one.

| ADR | Decision | Plan | Status |
|---|---|---|---|
| [001](./ADR-001-root-repo-and-seven-submodules.md) | A root repo and seven sub-repos, tracked as submodules | D1 | accepted |
| [002](./ADR-002-postgresql-for-data-redis-for-ephemeral-state.md) | PostgreSQL for the application data, Redis for ephemeral state | D2 | accepted |
| [003](./ADR-003-english-everywhere.md) | English everywhere, UI included | D3 | accepted |
| [004](./ADR-004-services-split-tier-by-concern.md) | Services split by tier and concern, fixed ports | D4 | accepted |
| [005](./ADR-005-existing-servers-no-docker.md) | The owner's existing PostgreSQL and Redis servers, no Docker | D5 | accepted, names amended by 015 |
| [006](./ADR-006-auth-copied-from-the-blueprint.md) | Authentication copied from the blueprint | D6 | accepted |
| [007](./ADR-007-envelope-encryption-in-the-application.md) | Envelope encryption in the application for every stored secret | D7 | accepted |
| [008](./ADR-008-singleton-admin-and-setup-token.md) | One admin row, and a one-time setup token for first run | D8 | accepted |
| [009](./ADR-009-email-change-token-stored-as-a-digest.md) | Email-change tokens stored as SHA-256 digests | D9 | accepted; the stored value: superseded by 031; where it is kept: superseded by 075 |
| [010](./ADR-010-connection-strings-built-in-the-browser.md) | Connection strings and create scripts built in the browser | D10 | accepted |
| [011](./ADR-011-blueprint-quality-gates.md) | The blueprint's quality gates, in hooks and in CI | D11 | accepted; documentation-only changes: superseded by 032, then 085 |
| [012](./ADR-012-a-service-is-a-name-and-an-optional-port.md) | A service is a name, an optional port and notes | D12 | accepted, billing fields added by 019, server and address by 038 |
| [013](./ADR-013-qpanel-common-is-a-private-npm-package.md) | `qpanel-common` is a private npmjs package, published by staged approval | D13 | accepted; how a release is published: superseded by 027; name and visibility: by 045 |
| [014](./ADR-014-ci-on-self-hosted-runners-only.md) | CI runs only on the owner's self-hosted runners | D14 | accepted; one publish job: superseded by 027; `services:` containers: by 099; which runners: by 114 |
| [015](./ADR-015-one-name-per-environment.md) | Every database, role and Redis user carries its environment | — | accepted |
| [016](./ADR-016-no-tls-to-the-datastores.md) | No TLS between the services and the datastores | — | accepted |
| [017](./ADR-017-branch-ff-merge-push-no-own-pull-requests.md) | Branch, fast-forward merge, push: no pull requests of our own | — | superseded by 058 |
| [018](./ADR-018-qpanel-common-licensed-agpl-3-or-later.md) | `qpanel-common` is licensed AGPL-3.0-or-later | — | accepted |
| [019](./ADR-019-eur-only-and-billing-fields-on-domains-and-services.md) | EUR only, and a price, payment terms and invoice frequency on domains and services | — | accepted |
| [020](./ADR-020-qpanel-runs-on-the-lan-only.md) | qPanel runs on the LAN only, never exposed to the internet | — | accepted |
| [021](./ADR-021-releases-approved-by-a-release-bot.md) | Releases are staged and approved by a release bot | D13 | superseded by 027 |
| [022](./ADR-022-qpanel-db-setup-is-a-private-npm-package-for-ci.md) | `qpanel-db-setup` is a private npm package, so CI builds the real schema | D13, D14 | accepted; name and visibility: superseded by 048 |
| [023](./ADR-023-nginx-edge.md) | The nginx edge: one origin, exact locations, a limit per endpoint, a strict CSP, the LAN only | — | accepted |
| [024](./ADR-024-encrypted-backups-and-a-restore-drill.md) | Encrypted database dumps, a separate master-key backup, and a restore drill | — | accepted; the dump's role: superseded by 030 |
| [025](./ADR-025-one-host-deploys-with-systemd.md) | One host per environment: tagged releases, systemd units, scripted deploys and key rotations | — | accepted |
| [026](./ADR-026-mutation-kills-must-come-from-tests.md) | A mutation score counts only kills made by tests: bounded workers, infrastructure reasons fail the gate | — | accepted |
| [027](./ADR-027-releases-by-trusted-publishing.md) | Releases are published from a tag with npm trusted publishing; one publish job on a GitHub-hosted runner | D13, D14 | accepted |
| [028](./ADR-028-sentry-gets-no-error-text.md) | Errors go to Sentry without any text | — | accepted |
| [029](./ADR-029-a-worktree-reads-the-main-trees-env-file.md) | A linked worktree without an env file reads the main working tree's | — | accepted |
| [030](./ADR-030-dumps-are-made-by-a-read-only-backup-role.md) | Dumps are made by a read-only backup role, not by the migrator | — | accepted |
| [031](./ADR-031-sessions-follow-the-credentials.md) | Sessions and pending changes follow the credentials; open tabs share one refresh | — | accepted |
| [032](./ADR-032-documentation-only-changes-skip-the-slow-gates.md) | A documentation-only change skips the gates that type, test and build | — | superseded by 085 |
| [033](./ADR-033-a-database-instance-serves-one-or-more-environments.md) | A database instance serves one or more environments | — | accepted |
| [034](./ADR-034-topologies-and-node-roles-depend-on-the-engine.md) | Topologies, node roles and engine-only fields depend on the database engine | — | accepted |
| [035](./ADR-035-copying-a-stored-password-is-a-reveal.md) | Copying a stored password is a reveal, and the clipboard receives it | — | accepted |
| [036](./ADR-036-actions-are-icon-buttons-and-notices-are-toasts.md) | Every action is an icon button with a tooltip, and a notice is a toast | — | accepted; a form's buttons: superseded by 042 |
| [037](./ADR-037-tables-sort-by-several-columns.md) | Every table sorts by any column, several columns at once | — | accepted |
| [038](./ADR-038-servers-service-addresses-and-one-step-subdomains.md) | Datacenters hold servers, services name their address, and a subdomain is made in one step | — | accepted |
| [039](./ADR-039-ssh-access-to-servers.md) | A server keeps how it is reached over SSH, with many users and their secrets | — | accepted; the secrets and notes of a user: superseded by 043 |
| [040](./ADR-040-service-secrets-may-come-from-infisical.md) | A program may take its secrets from the owner's Infisical, read once, at boot | — | accepted; the tests staying on env files: superseded by 041; the Universal Auth identity: superseded by 112 |
| [041](./ADR-041-the-tests-and-gates-may-take-a-missing-setting-from-infisical.md) | The tests and the gates take a setting from Infisical when no file or shell holds it | — | accepted; the Qodana token and the client: superseded by ADR-055 |
| [042](./ADR-042-a-form-saves-with-a-word-button.md) | A form saves with a button that says so, and closes with a cross at its head | — | accepted |
| [043](./ADR-043-each-way-to-log-in-over-ssh-keeps-its-own-secrets.md) | Each way to log in over SSH keeps its own password, one-time secret and note | 14 | accepted |
| [044](./ADR-044-the-eight-repositories-are-public.md) | The eight repositories are public, with LAN values replaced by placeholders | — | accepted |
| [045](./ADR-045-qpanel-common-is-a-public-package.md) | `qpanel-common` is the public package `@axiumine/qpanel-common` | — | accepted |
| [046](./ADR-046-scorecard-publishes-from-a-github-hosted-runner.md) | OpenSSF Scorecard publishes from a GitHub-hosted runner; `main` is protected; reports are private | — | accepted |
| [047](./ADR-047-every-repository-is-agpl-3-or-later.md) | Every repository is licensed AGPL-3.0-or-later | — | accepted |
| [048](./ADR-048-qpanel-db-setup-is-a-public-package.md) | `qpanel-db-setup` is the public package `@axiumine/qpanel-db-setup` | — | accepted |
| [049](./ADR-049-login-limits-count-failures-per-email-and-network.md) | Login limits count failures, per email and network, with a slow ceiling per email | — | accepted |
| [050](./ADR-050-sessions-are-sealed-with-a-key-that-is-not-in-redis.md) | Sessions are sealed with a key that is not in Redis | superseded by 053 | superseded |
| [051](./ADR-051-public-repositories-run-only-on-hardened-runners.md) | Jobs of the public repositories run only on hardened runners | amends ADR-014 | accepted; named LAN endpoints: amended by 054; the network guard: superseded by 061; Dependabot's approval: by 073; no dedicated CI machine: superseded by 114 |
| [053](./ADR-053-sessions-are-signed-and-readers-hold-the-public-key.md) | Sessions are signed, and the services that only read hold the public key | supersedes 050 | accepted |
| [052](./ADR-052-the-release-tarball-is-built-on-a-github-hosted-vm.md) | The release tarball is built on a GitHub-hosted VM | amends ADR-027 | accepted |
| [054](./ADR-054-the-hardened-runner-opens-named-lan-endpoints.md) | The hardened runner opens named LAN endpoints, one address and one port each | amends ADR-051 | superseded by 061 |
| [055](./ADR-055-the-qodana-token-comes-from-infisical-alone-read-with-the-sdk.md) | The Qodana token comes from Infisical alone, read with the official SDK | supersedes ADR-041 in part | accepted |
| [056](./ADR-056-no-dedicated-runner-group.md) | No dedicated runner group: public repositories' jobs run on the Default group | supersedes ADR-051 in part | accepted |
| [057](./ADR-057-qodana-runs-once-per-release-in-ci-and-never-on-the-workstation.md) | Qodana runs once per release, in CI, and never on the workstation | supersedes ADR-055 and ADR-041; amends ADR-011 | accepted; where the coverage report comes from: superseded by 096; its place in the order of a tag: by 101 |
| [058](./ADR-058-main-changes-only-through-a-merged-pull-request.md) | `main` changes only through a merged pull request | supersedes ADR-017; amends ADR-051 | accepted; Dependabot's approval: superseded by 073 |
| [059](./ADR-059-the-services-stay-on-sentry-node-10.md) | The services stay on `@sentry/node` 10 | — | accepted |
| [060](./ADR-060-cheap-ci-jobs-run-on-the-app1-org-runner.md) | The CodeQL and approval jobs run on the `app1` org runner, a fork's pull request on a GitHub-hosted one | amends ADR-014 and ADR-051 | CodeQL: superseded by 081; approval: by 082 |
| [061](./ADR-061-the-runner-has-no-network-guard.md) | The hardened runner has no network guard | supersedes ADR-054, and ADR-051 in part | accepted; the guard of the CI runner: superseded by 114 |
| [062](./ADR-062-ssh-access-grows.md) | SSH access grows: more addresses, host keys, shared identities, GSSAPI and host-based logins | amends ADR-039 and ADR-043 | accepted |
| [063](./ADR-063-credentials-of-a-service.md) | A service keeps the credentials that reach it | — | accepted |
| [064](./ADR-064-domain-expiry-reminders.md) | The admin is mailed about domains about to expire | — | accepted |
| [065](./ADR-065-services-reload-the-keygrip-keys-while-running.md) | The services reload the Keygrip keys while running | amends ADR-025 | accepted |
| [066](./ADR-066-one-system-user-per-service.md) | One system user per service | amends ADR-025 | accepted |
| [067](./ADR-067-the-web-app-mutates-in-parts-in-ci.md) | The web app mutates its source in parts in CI | — | superseded by ADR-115 |
| [068](./ADR-068-heavy-checks-run-at-a-release-tag.md) | Heavy checks run at a release tag; the git hooks stay light | supersedes ADR-011 in part | accepted; what the hooks run: superseded by 080; coverage on `main` and on a tag: superseded by 096 |
| [069](./ADR-069-a-service-says-where-it-runs-and-what-it-runs.md) | A service says where it is reached, which version it runs and where its source is | — | accepted |
| [070](./ADR-070-a-connection-string-may-choose-its-nodes-by-role.md) | A connection string may choose its nodes by role | amends ADR-034 | accepted |
| [071](./ADR-071-the-resource-service-can-send-the-port-knock.md) | The resource service can send a server's port knock | amends ADR-039 | accepted |
| [072](./ADR-072-a-password-change-leaves-no-session-of-the-old-password.md) | A password change leaves no session of the old password | — | accepted |
| [073](./ADR-073-dependabot-pull-requests-run-without-approval.md) | Dependabot's pull requests run without approval | supersedes ADR-051 and ADR-058 in part | accepted; where its jobs run: superseded by 079 |
| [074](./ADR-074-no-staging-server.md) | No staging server: the first deployment goes to production | supersedes ADR-015 and ADR-025 in part | accepted |
| [075](./ADR-075-the-pending-email-change-is-kept-in-postgresql.md) | The pending email change is kept in PostgreSQL | supersedes ADR-009 and ADR-031 in part | accepted |
| [076](./ADR-076-a-server-has-public-private-and-floating-ip-addresses.md) | A server has public, private and floating IP addresses | — | accepted |
| [077](./ADR-077-hardware-price-and-iso-image-of-a-server.md) | A server says what it is made of, what it costs and which ISO image it runs | — | accepted |
| [078](./ADR-078-a-datacenter-has-a-geo-region-shown-on-openstreetmap.md) | A datacenter has a GEO Region, shown on an OpenStreetMap map | amends ADR-023 | accepted |
| [079](./ADR-079-dependabot-jobs-run-on-ci-runners-outside-the-lan.md) | Dependabot's jobs run on CI runners outside the LAN | — | accepted; superseded by 114 |
| [080](./ADR-080-the-git-hooks-run-only-fast-checks.md) | The git hooks run only fast checks | supersedes ADR-068 in part | accepted |
| [081](./ADR-081-codeql-runs-on-the-codeql-runners.md) | CodeQL runs on the runners labelled `codeql` | amends ADR-060 | accepted; superseded by 114 |
| [082](./ADR-082-a-database-node-runs-on-a-server.md) | A database node runs on a server and listens on a list of addresses | — | accepted |
| [083](./ADR-083-the-approval-job-runs-on-the-self-hosted-runners.md) | The approval job runs on the self-hosted runners | supersedes ADR-060 in part | accepted; the label: superseded by 114 |
| [084](./ADR-084-datacenter-providers-are-a-list-kept-in-settings.md) | Datacenter providers are a list kept in Settings | superseded by ADR-105 in part | accepted |
| [085](./ADR-085-markdown-only-changes-run-no-gate.md) | A change to Markdown that no gate reads runs no gate | supersedes ADR-032 | accepted |
| [086](./ADR-086-the-map-of-one-datacenter-keeps-its-own-view.md) | A datacenter's page has a map with a view of its own, and the flag of its country | — | accepted |
| [087](./ADR-087-one-note-per-page-kept-by-the-service.md) | One note per page, kept by the service | — | accepted |
| [089](./ADR-089-a-server-keeps-one-renewal-date.md) | A server keeps one renewal date, and the next renewal is worked out from it | — | superseded by 116 |
| [090](./ADR-090-a-servers-monthly-price-has-a-currency.md) | A server's monthly price has a currency | supersedes ADR-019 and ADR-077 in part | accepted |
| [091](./ADR-091-a-public-ipv6-may-carry-a-prefix-length.md) | A server's public IPv6 may carry a prefix length | supersedes ADR-076 in part | accepted |
| [092](./ADR-092-gpus-are-a-list-kept-in-settings.md) | GPU models are a list kept in Settings, and a server counts them | — | accepted |
| [093](./ADR-093-every-table-column-is-sorted-and-filtered.md) | Every data column of every table is sorted and filtered | — | accepted |
| [094](./ADR-094-full-coverage-of-every-handwritten-file-before-a-tag.md) | Full coverage of every handwritten file before a tag | — | accepted; which run a tag reads: superseded by 096 |
| [095](./ADR-095-a-public-address-may-have-a-reverse-dns-name.md) | A server's public address may have a reverse DNS name | — | accepted |
| [096](./ADR-096-the-tests-run-once-on-the-pull-request.md) | The tests run once, on the pull request; a tag proves that its tree was tested | supersedes ADR-068 and ADR-094 in part; amends ADR-057 | accepted |
| [097](./ADR-097-the-whole-app-is-tested-end-to-end-on-the-parent-pull-request.md) | The whole app is tested end to end, with screenshots, on the parent's pull request | — | accepted; the check being optional: superseded by 104; forks: superseded by 106; the runner label: superseded by 114 |
| [098](./ADR-098-no-tag-without-a-green-full-app-test.md) | No tag without a green full-app test | — | accepted; who checks it: superseded by 104 |
| [099](./ADR-099-ci-datastores-are-started-by-a-step-that-tries-again.md) | The CI datastores are started by a step that tries again, not by `services:` | supersedes ADR-014 in part | accepted |
| [100](./ADR-100-the-disks-of-a-server-can-be-in-raid-groups.md) | The disks of a server can be in RAID groups | amends ADR-077 | accepted |
| [101](./ADR-101-on-a-release-tag-qodana-runs-before-mutation-testing.md) | On a release tag Qodana runs before mutation testing | supersedes ADR-057 in part; amends ADR-067 and ADR-096 | accepted |
| [102](./ADR-102-a-mongodb-database-user-has-an-authentication-database.md) | A MongoDB application database user has an authentication database | — | accepted |
| [103](./ADR-103-the-creation-date-of-a-server-can-be-set.md) | The creation date of a server can be set | — | accepted |
| [104](./ADR-104-the-full-app-test-is-required-and-enforced-at-the-tag.md) | The full-app test is required to merge, and a hook enforces it at the tag | supersedes ADR-097 and ADR-098 in part | accepted; forks and a skipped hook: superseded by 106 |
| [105](./ADR-105-a-logo-may-be-an-svg.md) | A logo may be an SVG | supersedes ADR-084 in part | accepted |
| [106](./ADR-106-a-fork-is-tested-off-the-lan-and-github-refuses-an-untested-tag.md) | A fork is tested on a GitHub-hosted runner, and GitHub refuses an untested version tag | supersedes ADR-097 and ADR-104 in part | accepted; the runner labels: superseded by 114 |
| [107](./ADR-107-a-choice-of-yes-or-no-is-a-switch.md) | A choice of yes or no is a switch | — | accepted |
| [108](./ADR-108-a-mongodb-string-without-tls-says-so.md) | A MongoDB connection string without TLS says so | — | accepted |
| [109](./ADR-109-an-ssh-user-keeps-the-password-shell-and-note-of-its-account.md) | An SSH user keeps the password, shell and note of its account | supersedes ADR-043 in part | superseded by 110 |
| [110](./ADR-110-a-server-has-system-users-of-its-own.md) | A server has system users of its own, apart from its SSH users | supersedes ADR-109 | accepted |
| [111](./ADR-111-lan-websites-are-domains-of-a-second-kind.md) | LAN websites are domains of a second kind, in a table of their own | — | accepted |
| [112](./ADR-112-infisical-is-reached-by-oidc-only.md) | Infisical is reached by OIDC only, so no program has a machine identity of its own | supersedes ADR-040 in part | accepted |
| [113](./ADR-113-a-release-fails-on-an-open-dependabot-alert.md) | A release fails on an open high or critical Dependabot alert | — | accepted |
| [114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md) | CI runs on `runner4`, a server of its own | supersedes ADR-079 and ADR-081, and in part 014, 051, 061, 083, 097 and 106 | accepted |
| [115](./ADR-115-the-web-app-mutates-in-one-job.md) | The web app mutates in one job | supersedes ADR-067 | accepted |
| [116](./ADR-116-the-next-renewal-is-counted-from-the-day-of-purchase.md) | The next renewal of a server is counted from the day it was bought | supersedes ADR-089 | accepted |
| [117](./ADR-117-neo4j-and-qdrant-instances.md) | qPanel keeps Neo4j and Qdrant instances; a Qdrant account is an API key | — | accepted |
