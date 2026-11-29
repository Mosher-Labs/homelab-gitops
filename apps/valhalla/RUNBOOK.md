# RUNBOOK.md - valhalla

## Overview

[Valhalla](https://github.com/valhalla/valhalla) is the routing engine behind
the Garmin MCP's `plan_route` and `snap_shape` tools. It runs the official
`ghcr.io/valhalla/valhalla-scripted` image on the `bjw-s-labs/app-template`
chart.

- **Namespace:** `valhalla`
- **URL (in cluster only):** `http://valhalla.valhalla.svc.cluster.local:8002`
- **Data:** the Colorado extract from Geofabrik
  (`colorado-latest.osm.pbf`), with elevation tiles for climb numbers. About
  2.8 GB on the `valhalla` PVC (local-path, battlestation-ubuntu).
- **Exposure:** ClusterIP Service only. No Ingress, no tunnel.
  `manifests/networkpolicy.yaml` limits ingress to the `garmin-mcp` namespace
  on port 8002. k3s enforces it with its embedded kube-router controller
  (turned on 2026-11-29). Kubelet probes come from the node and are allowed.

## How the pod starts

1. The `build` init container runs the image's `build_tiles` script with
   `serve_tiles=False`. On the first start it downloads the extract, builds
   the routing tiles, admin and timezone DBs, downloads elevation tiles, and
   tars the tiles. The first Colorado build took about 3 minutes on
   2026-11-28.
2. On later starts the script finds `valhalla_tiles.tar` and exits in
   seconds (`use_tiles_ignore_pbf=True`).
3. The `app` container runs the same script with `serve_tiles=True` and
   serves on port 8002. `/status` backs the probes.

## Checking it works

```bash
kubectl -n valhalla port-forward svc/valhalla 18002:8002 &
curl -s localhost:18002/status | jq .version
curl -s localhost:18002/route -d '{
  "locations": [{"lat": 40.5303, "lon": -104.7116},
                {"lat": 40.5250, "lon": -104.7000}],
  "costing": "pedestrian"}' | jq .trip.summary.length
```

The Eaton route returned 1.52 km (0.94 mi) on 2026-11-28.

## Refreshing the OSM data

The tiles stay as built until you rebuild them. To pick up a newer
Geofabrik extract, delete the old files and restart. The init container
downloads and builds again:

```bash
kubectl -n valhalla exec deploy/valhalla -c app -- \
  sh -c 'rm -rf /custom_files/*.pbf /custom_files/valhalla_tiles \
    /custom_files/valhalla_tiles.tar /custom_files/file_hashes.txt'
kubectl -n valhalla rollout restart deploy/valhalla
kubectl -n valhalla logs -f deploy/valhalla -c build
```

Routing is down until the build finishes. Elevation, admin and timezone data
are kept, so only the graph rebuilds.

## Adding another state

Set `tile_urls` to the bigger extract (for example the US West) rather than
listing two files. The image docs advise against building from more than
one PBF. A larger area needs more memory for the build; raise the `build`
container's limit first.

## Updating Valhalla

Bump the tag and digest in `application.yaml`. Read the digest with:

```bash
crane digest ghcr.io/valhalla/valhalla-scripted:<version>
```

A new major version can change the tile format. If the app container fails
to load the tiles after an upgrade, rebuild them as in "Refreshing the OSM
data".

## Troubleshooting

### Pod stuck in Init

The build is running or failed. Read its log:

```bash
kubectl -n valhalla logs deploy/valhalla -c build --tail=50
```

An OOMKilled build needs a higher `build` memory limit or a lower
`server_threads`.

### The Garmin tools say "routing is not configured"

`VALHALLA_URL` is missing from `apps/garmin-mcp/application.yaml`.

### Routes fail with "No path could be found"

A point is too far from any road or path, or outside Colorado.
