# ADR-071 — The resource service can send a server's port knock

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** owner (every open todo, wave 2 of the delivery); Claude for the details, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

Amends ADR-039, where the knock is only a command to paste.

## Context

A server whose SSH port opens after a knock needs the knock sent before `ssh`. The admin's machine needs a knock client, and the web app
cannot send packets.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Only the command, as before | No new reach for the service | A client to install on every machine used |
| The resource service sends the stored sequence | One button | The service opens connections to stored hosts; the port opens for the service's address, which may not be the admin's |
| fwknop single packet authorization | No replayable sequence | Keys of its own and a protocol to implement |

## Decision

The second option. `knockServer(idServer, sequence: OPEN | CLOSE)` sends exactly the stored sequence to the stored SSH host: a TCP entry as a
connection attempt dropped after 500 ms, a UDP entry as one empty datagram, with the stored delay between them. It answers `true` when the
packets were sent, which does not prove that the port opened, and `false` when the name does not resolve or this host could not send
(a refused or reset connection, and an unreachable host, count as sent).

**The risk** is that the service is made to open connections from inside the network. What limits it:

- an admin session, and no host or port from the caller: only what is stored on the server;
- 10 calls a minute per login, counted before anything is read;
- a call ends within 30 seconds: at most 16 entries, a sequence that would take more than 25 seconds is refused, DNS at most 5 seconds;
- no byte of ours is sent but an empty datagram, nothing is read back, and the answer says nothing about whether a port is open;
- an audit row `ssh_knock_sent` written before the first packet; without the row nothing is sent;
- a server reached through another one is refused, as is an empty sequence.

No host is refused, loopback included: it is the admin's stored host. Somebody holding the admin's session could therefore make the service
touch ports of the LAN or of its own host, within those limits.

The unit of the resource service needs no change: `RestrictAddressFamilies` already allows `AF_INET` and `AF_INET6`, and a knock needs no
capability. A host that filters outbound traffic has to let TCP and UDP through to the knock ports of the SSH hosts.

## Consequences

- **Easier:** open a server from its page.
- **Harder:** the knock opens the port for the address the service leaves from: an admin behind another address still knocks from their own
  machine.
- **Revisit when:** fwknop is wanted, or the service and the admin no longer share an address.

## Compliance

The resource service's tests cover the limits, the refusals and the audit row. A violation looks like a host or port taken from the
request, or a packet sent before the audit row.

## Notes

- 2026-12-22: no knock has been sent to a real server.
