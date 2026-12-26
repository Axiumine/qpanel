# ADR-100 — The disks of a server can be in RAID groups

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner; Claude for the shape, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

A server's disks were a plain list (ADR-077). The owner asked on 2026-12-26 to handle disks in RAID, hardware or software,
with several RAID groups on one server.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. A table of groups (`server_raid_group`), and a disk that names its group | Each disk stays a row; any number of groups; a group gains fields later | Two statements to write a group |
| B. A RAID kind and level on each disk, with a group number | No new table | The disks of one group can disagree on the kind and the level |

## Decision

- Option A. A group has a kind (`hardware`, `software`) and a level (0, 1, 5, 6, 10, 50 or 60). `server_disk` gains
  `id_raid_group`; a disk in no group keeps `NULL`.
- The API keeps the two apart: `Server.disks` is the disks in no group, `Server.raidGroups` is each group with its disks. On
  an update each list is replaced on its own.
- The service refuses a group with fewer disks than its level needs (2, 2, 3, 4, 4, 6 and 8), more than 16 groups, or more
  than 64 disks among the groups.
- That a disk's group belongs to the disk's server is the service's rule, as for the server of a database node (ADR-082): a
  foreign key stays one column, named after it.

## Consequences

- **Easier:** a server's page says how its disks are arranged.
- **Harder:** a reader that wants every disk of a server reads both lists.
- **Not kept:** spare disks, the controller's model, the software that runs a software group, the usable capacity.
- **Revisit when:** one of those is asked for.

## Compliance

The constraints of migration `server-raid-groups` and the tests of `qpanel-db-setup`, the resource service and the web app.
