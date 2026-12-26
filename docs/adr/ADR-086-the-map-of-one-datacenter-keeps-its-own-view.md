# ADR-086 — A datacenter's page has a map with a view of its own, and the flag of its country

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The owner asked for a square OpenStreetMap map at the side of the Details card of a datacenter, with its point, zoomed and moved on
hover, keeping its centre and zoom; and, in the GEO Region block, the flag of the country before the name of the place, as tall as
two lines of text with the text flowing around it. ADR-078 keeps one view, for the map under the list, and stores no country.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Columns of `datacenter` for the view | No new table | Every move of the map changes `updated_at` of the datacenter |
| A table `datacenter_detail_map_view` | The datacenter is untouched; goes with it by cascade | One more table and a migration |
| Ask Nominatim for the country and store it | Authoritative | Places already saved have no country until chosen again |
| Tell the country from the coordinates in the browser | Works for every place already saved; nothing stored or asked of a server | The borders add a chunk to the app, loaded on the page that shows a flag |

## Decision

- The view is kept per datacenter in `datacenter_detail_map_view` (`qpanel-db-setup` 0.20.0), read as `Datacenter.mapView` and
  written by `saveDatacenterDetailMapView`. A trigger drops it when the datacenter's coordinates change.
- The country is told in the browser from the coordinates (`@rapideditor/country-coder`), and its flag is a file of the app's own
  (`flag-icons`), so the CSP of ADR-078 needs no change.

## Consequences

- **Easier:** each datacenter opens where the admin left it; a flag needs no data.
- **Harder:** the SPA ships world borders and about 270 flag files.
- **Revisit when:** a country is needed by a service, or searched or sorted by.

## Compliance

`qpanel-db-setup`'s schema tests (the view goes with its datacenter and with its place); no request but the map's tiles leaves the
browser for another origin.
