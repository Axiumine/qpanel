# Data model

> **Status (2026-11-27):** the tables below exist as migrations in `BEs/qpanel-db-setup/migrations/` (Kysely,
> bookkeeping in `qpanel.kysely_migration`, which the app role cannot read or write). Where this file and a
> migration disagree, the migration wins: fix this file. The Redis keyspace is still a target design.
> Decisions: ADR-002, ADR-007, ADR-008, ADR-012, ADR-019, ADR-033, ADR-034, ADR-038.

## Conventions

- PostgreSQL, schema `qpanel`, in database `qpanel_<env>`. snake_case in SQL, camelCase in TypeScript through
  Kysely's `CamelCasePlugin`.
- Every table has `id uuid` (v7), `created_at` and `updated_at`, unless noted.
- Foreign keys are real constraints, named `id_<table>`, with the delete rule given below.
- Migrations are immutable: an applied migration is never edited, a new one is added.
- `qpanel_<env>_migrator` owns every object; `qpanel_<env>_app` gets `SELECT`, `INSERT`, `UPDATE`, `DELETE` on
  the tables, except `audit_event` (no `UPDATE`, no `DELETE`); `qpanel_<env>_backup` gets `SELECT` on every table and
  sequence, for the dumps (ADR-030).

## Enums

| Enum | Values |
|---|---|
| `environment` | `development`, `testing`, `staging`, `production` |
| `db_engine` | `mongodb`, `redis`, `postgres`, `mysql`, `neo4j`, `qdrant` |
| `db_topology` | `standalone`, `replica_set`, `sharded`, `cluster`, `sentinel` |
| `invoice_frequency` | `monthly`, `quarterly`, `semiannual`, `annual`, `one_off` |
| `currency` | `eur`, `usd`, `gbp`, `chf` |
| `cpu_kind` | `virtual`, `physical` |
| `disk_technology` | `hdd`, `sata`, `nvme` |
| `raid_kind` | `hardware`, `software` |
| `raid_level` | `raid0`, `raid1`, `raid5`, `raid6`, `raid10`, `raid50`, `raid60` |
| `ssh_key_kind` | `key`, `security_key`, `certificate` |
| `service_credential_kind` | `control_panel`, `sftp`, `ftp`, `api_key`, `other` |

## Relations

```
registrar ◄──id_registrar── domain ──id_client──► client ──► client_note
                              │
                              ▼
                          subdomain ──► service (optional port, optional price) ──id_server──► server ──id_datacenter──► datacenter
                              │           ▲ id_service
                              │           └── service_credential ──id_secret──► secret
                              └──► subdomain_app_database ──► app_database_user ──► app_database ──► db_instance
                                                                                                        │
datacenter_provider ◄──id_datacenter_provider── datacenter          datacenter_provider ──id_secret──► secret
datacenter ◄──id_datacenter── db_instance_node ◄────────────────────────────────────────────────────────┤
iso_image ◄──id_iso_image── server ◄──id_server── server_disk ──id_raid_group──► server_raid_group ──id_server──► server
gpu ◄──id_gpu── server_gpu ──id_server──► server
server ◄──id_server── server_reverse_dns
server ◄──id_server── server_network_card
server ◄──id_server── db_instance_node ◄── db_instance_node_address
                                                                                       db_account ◄─────┘
secret ◄── id_secret (db_account, app_database_user)        admin (singleton)        audit_event (append-only)

server ◄──id_server── ssh_access ──id_jump_user──► ssh_user ──id_server──► server
                                                      ▲
                                                      ├──id_ssh_user── ssh_login
secret ◄── (ssh_login, ssh_key)                       ├──id_ssh_user── ssh_key
                                                      └──id_ssh_user── ssh_user_identity ──id_ssh_identity──► ssh_identity ──► secret
server ◄──id_server── server_system_user ──► secret
ssh_access ◄──id_server── ssh_address                                                                server ◄──id_server── ssh_host_key
domain ◄──id_domain── domain_reminder
admin ◄──id_admin── email_change
admin ◄──id_admin── datacenter_map_view
datacenter ◄──id_datacenter── datacenter_detail_map_view
page_note (keyed by a page path, no foreign key)
```

## Tables

| Table | Key columns | Rules |
|---|---|---|
| `admin` | `id smallint` PK `CHECK (id = 1)`, `email citext` unique, `password_hash`, `password_changed_at` | one row ever (ADR-008); bcrypt, 14 rounds |
| `email_change` | `id_admin smallint` PK and FK to `admin` (cascade), `token_digest` (SHA-256, hex), `old_email`, `new_email citext`, `password_changed_at`, `admin_updated_at`, `expires_at` | the pending email change, one row at most: a new request replaces it; deleted once the change is complete (ADR-075) |
| `secret` | `purpose` (among them `service_credential.secret` and `ssh_identity.private_key`, `.passphrase`, `.pin`), `ciphertext`, `iv`, `auth_tag`, `wrapped_dek`, `key_version`, `rotated_at`, `value_changed_at` | AAD = `id` + `purpose`; never selected by list queries (ADR-007). `value_changed_at` is when the plaintext last changed (set by the resource service on create and change, never by a re-wrap, which moves `updated_at` and `rotated_at`); the "secrets older than 12 months" figure reads it (db-setup 0.2.0) |
| `audit_event` | `id bigint` identity, `occurred_at`, `action`, `entity_type`, `entity_id`, `ip inet`, `user_agent`, `detail jsonb` | append-only for the app role; `detail` never holds a secret |
| `registrar` | `name` unique, `website_url`, `icon_mime`, `icon_bytes bytea` | icon ≤ 128 KB, PNG, JPEG, WebP or SVG (ADR-105: drawn through `<img>` only) |
| `client` | `legal_name`, `trading_name`, `vat_number` (partita IVA), `tax_code` (codice fiscale), `address_line`, `postal_code`, `city`, `province`, `country_code`, `email`, `phone`, `pec` (Italian certified email), `sdi_code` (Italian e-invoicing recipient code), `billing_email`, optional billing address, `iban`, `contact_name`, `contact_phone`, `contact_email`, `archived_at` | a client holding domains is archived, never deleted |
| `client_note` | `id_client` (cascade), `body` | newest first on the client page |
| `domain` | `name citext` unique (A-label, lower case), `kind` (`public` default, or `lan`), `id_registrar` (restrict), `id_client` (restrict), `expires_on date`, `price_cents int ≥ 0`, `invoice_frequency` default `annual`, `payment_terms_days int` 0–365 default 30, `auto_renew`, `notes` | IDNs shown as U-labels in the UI; EUR only, `price_cents` is the amount of each invoice (ADR-019). A `public` row has every column but `notes`; a `lan` row (a LAN website, ADR-111) has no registrar, expiry, price, frequency, terms or auto renewal, and a client or none |
| `subdomain` | `id_domain` (cascade), `label`, `environment` nullable, `notes` | unique (`id_domain`, `label`); FQDN = label + domain; the label `@` is the domain itself, and its FQDN the domain's name (ADR-038) |
| `service` | `id_subdomain` (cascade), `name`, `port int NULL CHECK (port BETWEEN 1 AND 65535)`, `id_server NULL` (restrict), `host text NULL`, `price_cents int NULL ≥ 0`, `invoice_frequency NULL`, `payment_terms_days int NULL` 0–365, `url`, `version`, `repository_url` (all `text NULL`), `notes` | unique (`id_subdomain`, `name`) (ADR-012); the three billing columns are all null or all set (ADR-019). `host` is `localhost` or an IP address and needs a server; unique (`id_server`, host as `inet` with `localhost` read as `127.0.0.1`, `port`) when all three are set (ADR-038). `url` is `http(s)` with no user name, `version` 1–100 characters, `repository_url` `http(s)`, `ssh` or `git@host:path` with no password; both addresses at most 2048 (ADR-069) |
| `datacenter_provider` | `name citext` unique, `website_url`, `username`, `id_secret`, `logo_mime`, `logo_bytes bytea`, `color` | ADR-084; only the name is required; `website_url` is `http(s)`; logo ≤ 128 KB, PNG, JPEG, WebP or SVG (ADR-105), both columns or neither; `color` is `#rrggbb` lower case, the colour of its datacenters on the map; the password is a `secret` (`datacenter_provider.password`), unique, restrict, deleted with the row by a trigger; cannot be deleted while a datacenter names it |
| `datacenter` | `name` unique, `id_datacenter_provider NULL` (restrict), `region`, `geo_region`, `latitude`, `longitude`, `notes` | `region` or `geo_region`, or both (`NOT VALID`: a row from before is asked for one at its next save); `geo_region` is the name OpenStreetMap gives the place, set with both coordinates or not at all (ADR-078) |
| `datacenter_map_view` | `id_admin smallint` PK and FK to `admin` (cascade), `latitude`, `longitude`, `zoom` 0–19 | where the datacenter map was last left, one row at most (ADR-078) |
| `datacenter_detail_map_view` | `id_datacenter` PK and FK to `datacenter` (cascade), `latitude`, `longitude`, `zoom` 0–19 | where the map on a datacenter's page was last left; dropped by a trigger when its coordinates change (ADR-086) |
| `page_note` | `page text` PK (a path, starting with `/`), `body` (never empty) | the note of one page of the panel, deleted when saved blank (ADR-087) |
| `server` | `id_datacenter` (restrict), `name citext`, `notes`, `public_ipv4`, `public_ipv6`, `private_ipv4`, `private_ipv6`, `floating_ips` (all `inet[]`, empty by default), `model`, `cpu_kind`, `cpu_model`, `cpu_count`, `cpu_cores`, `cpu_threads`, `ram_gb`, `monthly_price_cents`, `monthly_price_currency` default `eur`, `renewal_months`, `renewal_date`, `id_iso_image` (restrict), all `NULL` | `cpu_count` and `ram_gb` above 0, the price of a month in cents of its currency ≥ 0 (ADR-090), `renewal_months` 1, 2, 4, 6, 12, 24, 36 or 48 (ADR-077), counted from the day of `created_at`, the day the server was bought, which can be set (ADR-103, ADR-116); `renewal_date` is no longer used (ADR-116); each address list holds 32 single hosts at most, of its family (`floating_ips`: either), none unique (ADR-076); an entry of `public_ipv6` may carry a prefix length, such as `/64` (ADR-091); unique (`id_datacenter`, `name`); cannot be deleted while a service or a database node runs on it (ADR-038, ADR-082), or while a server is reached through one of its SSH users (ADR-039); `model` and `cpu_model` 1 to 100 characters; `cpu_count` is the virtual CPUs of a virtual one and the sockets of a physical one, which has `cpu_count`, `cpu_cores` and `cpu_threads` (per socket), and no other has cores or threads |
| `server_disk` | `id_server` (cascade), `id_raid_group NULL` (cascade), `position`, `size_gb`, `technology disk_technology`, `model`, `nvme_gen`, `sata_speed_mbps` (all `NULL`) | a server's disks in order; `position` counts within the group, or among the disks in none: unique (`id_server`, `id_raid_group`, `position`), nulls not distinct; `size_gb` above 0 (ADR-077, ADR-100). That the group is one of the same server is the service's rule; `model` 1 to 100 characters; `nvme_gen` on an `nvme` disk alone, `sata_speed_mbps` on a `sata` one alone, both above 0 |
| `server_raid_group` | `id_server` (cascade), `position`, `kind raid_kind`, `level raid_level` | a server's RAID groups in order; unique (`id_server`, `position`). How many disks a level needs is the service's rule (ADR-100) |
| `server_reverse_dns` | `id_server` (cascade), `address inet`, `name` | the reverse DNS name of a public address; unique (`id_server`, `address`), `name` 1 to 253 characters; a trigger drops the row when the address leaves `public_ipv4` or `public_ipv6` (ADR-095) |
| `iso_image` | `name citext` unique, `image_mime`, `image_bytes` | the ISO images of the settings; the picture is optional, PNG, JPEG, WebP or SVG (ADR-105) of at most 128 KB; cannot be deleted while a server names it (ADR-077) |
| `gpu` | `name citext` unique | the GPU models of the settings; cannot be deleted while a server has it (ADR-092) |
| `server_gpu` | `id_server` (cascade), `id_gpu` (restrict), `position`, `quantity` | a server's GPUs in order, one row per model; unique (`id_server`, `id_gpu`) and (`id_server`, `position`), `quantity` above 0 (ADR-092) |
| `server_network_card` | `id_server` (cascade), `position`, `ports`, `speed_mbps`, `model NULL` | a server's network cards in order; unique (`id_server`, `position`), `ports` and `speed_mbps` (megabits a second, each port) above 0, `model` 1 to 100 characters |
| `server_system_user` | `id_server` (cascade), `username`, `shell`, `notes`, `id_password_secret` | an account of the server's operating system, apart from its SSH users (ADR-110); unique (`id_server`, `username`), case included; the shell, the note and the password are optional, the password unique, restrict, deleted with the row by a trigger |
| `ssh_access` | `id_server` PK (cascade), `host`, `port` default 22, `knock_sequence text[]`, `knock_close_sequence text[]`, `knock_delay_ms` 0–60000, `knock_open_seconds` 1–86400, `id_jump_user` (restrict) | at most one per server (ADR-039). A knock port is `<port>/<tcp\|udp>`, at most 16, none empty; the closing sequence and the times need a knock. No route passes a server twice (the service's rule, under an advisory lock) |
| `ssh_user` | `id_server` (cascade), `username` | unique (`id_server`, `username`), case included |
| `ssh_login` | `id_ssh_user` (cascade), `position` 0–7, `methods`, `id_password_secret`, `id_otp_secret`, `notes` | a way to log in (ADR-043); unique (`id_ssh_user`, `position`), checked at the end of the transaction; `methods` is 1 to 4 of `publickey`, `password`, `keyboard-interactive`, `gssapi-with-mic`, `hostbased` joined with commas (the last two since ADR-062; the migration's revert refuses while a way uses one); that a user has a way, and none twice, is the service's rule; secrets unique, restrict, deleted with the row by a trigger |
| `ssh_key` | `id_ssh_user` (cascade), `kind`, `label`, `public_key`, `certificate`, `location`, `id_private_key_secret`, `id_passphrase_secret`, `id_pin_secret` | unique (`id_ssh_user`, `label`); a certificate only on `certificate`, a PIN only on `security_key`; secrets as on `ssh_login` |
| `ssh_address` | `id_server` (to `ssh_access`, cascade), `position` 0–7, `label`, `host`, `port` default 22 | the other addresses beside `ssh_access.host` (ADR-062); unique (`id_server`, `position`), checked at the end of the transaction, and (`id_server`, `label`); host and port as on `ssh_access` |
| `ssh_host_key` | `id_server` (to `server`, cascade), `public_key` | one line `<type> <base64>`, at most 2048, unique (`id_server`, `public_key`); public, so no `secret` row |
| `ssh_identity` | `kind`, `label` unique, `public_key`, `certificate`, `location`, `id_private_key_secret`, `id_passphrase_secret`, `id_pin_secret` | a key shared by many users; rules and secret-deleting trigger as on `ssh_key` |
| `ssh_user_identity` | `id_ssh_user` (cascade), `id_ssh_identity` (restrict) | primary key on both, no `id`; at most 16 per user (the service's rule) |
| `service_credential` | `id_service` (cascade), `kind`, `label`, `url`, `username`, `id_secret`, `notes` | ADR-063; unique (`id_service`, `label`); `id_secret` not null, unique, restrict, deleted by a trigger; `url` is `http(s)`, `ftp(s)` or `sftp` with no user info |
| `domain_reminder` | `id_domain` (cascade), `expires_on`, `days_before` > 0, `sent_at` | ADR-064; unique (`id_domain`, `expires_on`, `days_before`); written after the mail was accepted |
| `db_instance` | `engine`, `name` unique, `version`, `topology`, `replica_set_name`, `environments text[]` (the `environment` values it serves), `tls`, `srv_host`, `params jsonb`, `notes` | `environments`: at least one, none twice, no NULL, one dimension, by check constraints; stored in the enum's order by the service (ADR-033). Which `topology` values an engine takes, and `replica_set_name` (MongoDB replica set or Redis Sentinel master) and `srv_host` (MongoDB only), are the service's rules (ADR-034). Cannot be deleted while it has app databases |
| `db_instance_node` | `id_db_instance` (cascade), `id_datacenter` (restrict), `id_server NULL` (restrict), `node_role`, `position` | one instance may span servers and datacenters; a node is in its server's datacenter (the service's rule), and `id_server` is null only for a node written before ADR-082; `node_role` is free text, offered by engine and topology in the web app (ADR-034) |
| `db_instance_node_address` | `id_db_instance_node` (cascade), `position`, `host text NULL`, `port int NULL` (1–65535) | what a node listens on, the first entry being the one connections use; a null is the server's address or the engine's port (ADR-082); unique (`id_db_instance_node`, `position`) |
| `db_account` | `id_db_instance` (cascade), `username`, `auth_database` (MongoDB), `host_pattern` (MySQL, default `%`), `roles text[]`, `id_secret`, `notes` | management users (`root`, `postgres`, `userAdminAnyDatabase`, …); `id_secret` unique, restrict, and a trigger deletes the secret with the row |
| `app_database` | `id_db_instance` (restrict), `name` | unique (`id_db_instance`, `name`); Redis: db index or key prefix |
| `app_database_user` | `id_app_database` (cascade), `username`, `auth_database` (MongoDB), `host_pattern` (MySQL, default `%`), `roles text[]`, `id_secret`, `notes` | unique (`id_app_database`, `username`); `id_secret` as on `db_account` |
| `subdomain_app_database` | `id_subdomain`, `id_app_database_user` | primary key on both; one DB user may serve several subdomains |

Audit actions so far (`audit_event.action`, free text; a new one is added here when its code lands). Every row also carries
`ip` and `user_agent` from the request; a request refused by a rate limit writes no row:

| Action | Written by | `entity_type` / `entity_id` | `detail` |
|---|---|---|---|
| `secret_revealed` | `revealSecret(id)` (admin-authenticated-resource), after a successful decryption and before the plaintext is returned (fail closed) | `secret` / the secret's id | none |
| `master_key_rewrapped` | `qpanel-db-setup` `master-key rewrap`, one row per run | `secret` / none | `{ toKeyVersion, rewrapped, failed }`, counts only |
| `admin_setup` | `setupAdmin` (public-authorization) | `admin` / `1` | none |
| `login_succeeded` | `loginAdmin` (public-authorization) | `admin` / `1` | `{ rememberMe }` |
| `login_failed` | `loginAdmin` (public-authorization) | `admin` / `1` for a wrong password and for credentials that changed during the login; none for an unknown email | `{ reason: 'wrong_password', email }`, `{ reason: 'credentials_changed', email }` or `{ reason: 'unknown_email' }`: the email is stored only when it is the admin's |
| `refresh_reuse_detected` | `refresh` (admin-authenticated-authorization), when a replayed or over-cap refresh token revokes its family | `session_family` / the family id (a random uuid) | `{ adminId }` |
| `password_changed` | `changePassword` (admin-authenticated-resource), after the new hash is stored and the other sessions ended | `admin` / `1` | `{ endedSessions }` |
| `password_change_refused` | `changePassword` (admin-authenticated-resource), a wrong current password, or one that stopped being current while the change ran | `admin` / `1` | `{ reason: 'wrong_password' }` or `{ reason: 'password_changed_meanwhile' }` |
| `email_change_requested` | `requestEmailChange` (admin-authenticated-resource), written before the token is issued and the mails sent | `admin` / `1` | `{ newEmail }` |
| `email_change_refused` | `requestEmailChange` (admin-authenticated-resource), wrong current password | `admin` / `1` | `{ reason: 'wrong_password' }` |
| `email_changed` | `confirmEmailChange` (public-authorization), in the transaction that updates the address; every session then ends | `admin` / `1` | `{ oldEmail, newEmail }` |
| `password_confirm_refused` | `confirmPassword` (admin-authenticated-resource), a wrong password typed again for a reveal | `admin` / `1` | `{ reason: 'wrong_password' }` or `{ reason: 'password_changed_meanwhile' }` |
| `secret_created` | a trigger of the database (`qpanel-db-setup` 0.10.0), after an insert into `secret`, whoever made it | `secret` / the secret's id | `{ purpose }`; no `ip` and no `user_agent`: the database does not know the caller |
| `secret_replaced` | the same trigger family, after an update that changes the ciphertext, the IV or the tag (a re-wrap changes none of them) | `secret` / the secret's id | `{ purpose }` |
| `secret_removed` | the same trigger family, after a delete of a `secret` row, also when its owner takes it along (an account, a key, a login, a cascade from an instance) | `secret` / the secret's id | `{ purpose }` |
| `ssh_knock_sent` | `knockServer` (admin-authenticated-resource), before the first packet: without the row nothing is sent | `server` / the server's id | `{ sequence: 'open' }` or `{ sequence: 'close' }` |
| `admin_password_reset` | `qpanel-db-setup` `admin reset-password` (Phase 21), the server-side way out of a forgotten password or a lock-out | `admin` / `1` | none |

Role catalogues per engine (MongoDB, PostgreSQL, MySQL, Redis, Neo4j, Qdrant) live in `qpanel-common` and are validated on
write; free entries are allowed with a warning. The plan (§2) lists them. For Qdrant, which has no users, a `db_account` or
`app_database_user` is one API key: `username` is the key's name and the secret is the key (ADR-117).

## Billing (ADR-019)

Every amount is an integer in euro cents, with no currency column, except a server's monthly price, which has one (ADR-090). Domains and
services are the priced items, and each carries the same three columns:

| Column | Meaning | Domain | Service |
|---|---|---|---|
| `price_cents` | the amount of each invoice, `≥ 0` | required | optional |
| `invoice_frequency` | `monthly`, `quarterly`, `semiannual`, `annual` or `one_off` | required, default `annual` | optional |
| `payment_terms_days` | days the client has to pay, 0 to 365 | required, default 30 | optional |

On a service the three are **all null or all set** (`service_billing_all_or_none`): a service with no price is not
invoiced on its own. EUR 10 invoiced monthly is `price_cents = 1000` and `monthly`; a domain is typically EUR 15,
`1500` and `annual`. The IBAN stays on `client`.

**Statistics.** "Yearly fees" is the sum, over every item with a price, of `price_cents` times the invoices per
year: `monthly` 12, `quarterly` 4, `semiannual` 2, `annual` 1, and `one_off` counted once (x1). Items with no
price are left out. A client's figure is the same sum over the domains it holds and the services on their
subdomains.

## Redis keyspace

Every key starts with `REDIS_KEY` (`qpanel_<env>:`; tests add `test:`). Keys a multi-key command, transaction
or Lua script touches together share a hash tag: `<REDIS_KEY>{<group>}:<rest>`. Every key has a TTL.

| Key | Holds | TTL |
|---|---|---|
| sessions (access, refresh, session index) | as in the blueprint, keys are token digests; shapes fixed in Phase 3 | access 30–90 min, refresh up to the session cap |
| `<REDIS_KEY>setup-token` | SHA-256 of the first-run setup token | 7 days (owner, 2026-11-27); a restart prints a new one |
| `<REDIS_KEY>rl:<bucket>:<sha256 of the identity>` | rate-limit counter per IP, per email, per operation (`RATE_LIMITS` in `qpanel-common`; `email-confirm` and `password-change` are local to their service, marked `TODO(common)`, until 0.3.0) | the window |
| `<REDIS_KEY>keygrip` | hash `version`, `wrapped` (the Keygrip keys under `KEYGRIP_KEK`, blueprint ADR-034), `fp`, `issued` (highest key number) | none: the one key without a TTL |
| `<REDIS_KEY>keygrip-claim:<version>` | the claim of one change of the set (ADR-065) | 60 s |
| `<REDIS_KEY>keygrip-holders` | hash, one field per service instance: the version of the set it holds and when it last said so | 60 s, or three polls if longer; written again at every poll |

Phase 2 (`qpanel-common` helpers) and Phase 3 fix the exact key shapes; this table is updated then.
