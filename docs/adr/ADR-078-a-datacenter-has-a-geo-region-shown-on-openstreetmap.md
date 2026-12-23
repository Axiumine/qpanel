# ADR-078 — A datacenter has a GEO Region, shown on an OpenStreetMap map

**Status:** accepted · **Date:** 2026-12-23 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The owner wants to see on a world map where the servers are. A datacenter's `region` is free text (`fsn1`, `rack 3`), which names
no point on the globe. The owner asked for coordinates from the OpenStreetMap API, a field labelled "GEO Region" beside Region,
at least one of the two required, and a map under the `/datacenters` table that keeps the zoom level and position the admin leaves
it at, saved in the database.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Place search from the resource service | CSP keeps `connect-src 'self'`; one rate limit for OpenStreetMap's one request a second; the request is testable with a stand-in | The service needs outbound HTTPS |
| Place search from the browser | No service code | `connect-src` widened; the policy's limit held only in the page; the panel's origin sent with every search |
| Map with Leaflet | BSD-2-Clause, small, raster tiles | Its own DOM beside React |
| Map with react-leaflet | React components | Hippocratic-2.1 licence, not an open-source one |
| Map with MapLibre GL | Vector maps | Much larger; needs a vector tile provider and `worker-src` |

## Decision

- `datacenter` gains `geo_region` (the name OpenStreetMap gives the place), `latitude` and `longitude`, all three or none. A
  datacenter has `region`, `geo_region` or both: a table check, `NOT VALID` so that a row from before stays until its next save.
- The resource service searches Nominatim (`geoRegionSearch`): on a button, never while typing, one search a second for the whole
  panel, with a `User-Agent` that names the application.
- The web app draws the map with Leaflet and OpenStreetMap's tiles, a marker per datacenter with its servers. After every move or
  zoom, once the map has rested half a second, it saves the centre and the zoom level (`datacenter_map_view`, one row per admin).
- nginx's `img-src` gains `https://tile.openstreetmap.org`. The page keeps `Referrer-Policy: no-referrer`; the tiles alone send the
  origin, which OpenStreetMap's tile policy requires.

## Consequences

- **Easier:** the admin sees where the servers are, and finds the panel's map as it was left, on any machine.
- **Harder:** two outside services, both without a contract: OpenStreetMap may limit or refuse either. A failed search costs
  nothing but the search; tiles that do not load leave the markers on a blank map. OpenStreetMap learns the areas viewed and the
  panel's origin ([security.md](../security.md), accepted risks).
- **Revisit when:** OpenStreetMap's usage policies no longer fit, or the map must work with no internet access (then a tile server
  of the owner's, set with `VITE_MAP_TILE_URL`).

## Compliance

The place search is in `BEs/qpanel-admin-authenticated-resource/src/modules/datacenter/geocoder.mts` and nowhere else; the SPA never
calls Nominatim. `nginx/test/suite.sh` compares the policy directive by directive.

## Notes
