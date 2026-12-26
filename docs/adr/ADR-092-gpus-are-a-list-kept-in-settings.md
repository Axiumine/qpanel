# ADR-092 — GPU models are a list kept in Settings, and a server counts them

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The owner wants to keep a list of GPU models in Settings, choose the GPUs of a server from it, several of them, and read them
on the server page with how many of each model the server has.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A list of models and, per server, one row per model with a quantity | One name per model; the count is a number, not rows to add up | Cards of one model cannot differ from each other |
| One row per card, as the disks | Same shape as `server_disk` | Eight equal cards are eight rows to pick one by one |
| Free text on the server | No table, no tab | No list to pick from, which was asked; one model written in several ways |

## Decision

- `gpu` holds the models: a name, unique ignoring case. A model a server has cannot be deleted.
- `server_gpu` holds a server's GPUs: one row per model, its quantity and its place in the list.
- A server takes up to 16 models, none twice, with 1 to 64 of each. The database asks only for a quantity above 0 and one row
  per model; the caps are the resource service's and the web app's.
- *Server info* writes the model alone for one card and `model × N` for more.

## Consequences

- **Easier:** renaming a model renames it on every server; the figures of one model can be counted.
- **Harder:** a model needs to be in the list before a server can be given it.
- **Revisit when:** a card needs data of its own (serial number, memory), or a model more than a name.

## Compliance

The migration `server-gpus` holds the constraints and its tests prove each refusal; the service's and the web app's tests cover
the caps, a model listed twice and a model that does not exist.
