# RUNBOOK.md - garmin-mcp

## Overview

[Garmin MCP](https://github.com/Taxuspt/garmin_mcp) lets Claude (claude.ai,
web and mobile) read Garmin Connect health, activity and training data, and
create and schedule workouts. It runs on the `bjw-s-labs/app-template` chart
with a `cloudflared` sidecar, the same pattern as `apps/lifttrace`.

- **Namespace:** `garmin-mcp`
- **Public URL:** `https://garmin.benniemosher.dev/mcp`
- **Image:** `ghcr.io/benniemosher/garmin-mcp`. Upstream publishes no image,
  so `benniemosher/garmin_mcp` builds one from branch
  `local/mosher-labs-build` (upstream `main` plus one workflow,
  `.github/workflows/mosher-labs-image.yml`). The tag is
  `mosher-labs-<short sha>`, pinned by digest in `application.yaml`.
- **Auth:** every `/mcp` call must send the `GARMIN_MCP_HTTP_TOKEN`, checked
  by the server, as `Authorization: Bearer <token>` or `X-API-Key: <token>`.
  claude.ai reserves `Authorization`, so its connector uses `X-API-Key`.
  Cloudflare Access gates the
  rest of the hostname, with a bypass for `/mcp` because the claude.ai
  connector cannot pass an Access login. `/healthz` and `/readyz` are open on
  the pod but sit behind Access on the hostname.
- **Garmin login:** OAuth tokens on the `data` volume at `/data/tokens`,
  written once by `garmin-mcp-auth`. They last about six months. No Garmin
  password is stored in the cluster.
- **Tools:** `GARMIN_TOOL_PROFILE=workouts,health,activities,training`, with
  `delete_activity` disabled. A recorded activity has no undo in Garmin
  Connect, and planning never needs to delete one.

## Initial deployment

### 1. Provision the tunnel

`garmin-mcp` is an entry in `infrastructure/cloudflare-tunnels/locals.tf`.
Apply that stack as its RUNBOOK describes, then read the connector token:

```bash
cd infrastructure/cloudflare-tunnels
terraform apply
terraform output -json tunnel_tokens | jq -r '."garmin-mcp"'
```

### 2. Seal the tunnel token

```bash
kubectl create secret generic cloudflared-credentials \
  --namespace garmin-mcp \
  --from-literal=tunnel-token=<token from step 1> \
  --dry-run=client -o yaml | \
kubeseal \
  --controller-namespace kube-system \
  --controller-name sealed-secrets-controller \
  --format yaml \
  > apps/garmin-mcp/manifests/cloudflared-sealed-secret.yaml
```

Commit it to this PR. Until it exists, `cloudflared` crashloops while `app`
runs.

### 3. Merge

ArgoCD syncs `apps/garmin-mcp/application.yaml` automatically.

### 4. Log in to Garmin once

The pod stays not Ready (`/readyz` returns 503) until this is done. The
container already has `GARMINTOKENS=/data/tokens`, so the tokens land on the
volume. It prompts for your Garmin email, password and MFA code:

```bash
kubectl exec -it -n garmin-mcp deploy/garmin-mcp -c app -- garmin-mcp-auth
kubectl rollout restart -n garmin-mcp deploy/garmin-mcp
```

The server logs in from the tokens only at startup, so the restart is needed.
Run the same two commands when the tokens expire, about every six months, or
add `--force-reauth` if Garmin rejects them.

### 5. Add the connector in Claude

The MCP bearer token was generated and sealed in
`manifests/garmin-mcp-sealed-secret.yaml`. Save the plaintext in 1Password
("Mosher Home" vault) before you delete the local copy.

In claude.ai, Settings → Connectors → Add custom connector:

- URL: `https://garmin.benniemosher.dev/mcp`
- Authentication: "No sign-in required". With any OAuth option selected,
  claude.ai drops custom headers and tries to register an OAuth client,
  which fails with "Couldn't register with ... sign-in service".
- Request header: name `X-API-Key`, value the `GARMIN_MCP_HTTP_TOKEN`
  ("Garmin MCP Homelab" in 1Password), with no `Bearer` prefix.
  `Authorization` is a reserved header name in claude.ai.

## Rotating the MCP token

```bash
openssl rand -hex 32 | tr -d '\n' > /tmp/garmin-mcp-token
kubectl create secret generic garmin-mcp-secrets \
  --namespace garmin-mcp \
  --from-file=GARMIN_MCP_HTTP_TOKEN=/tmp/garmin-mcp-token \
  --dry-run=client -o yaml | \
kubeseal \
  --controller-namespace kube-system \
  --controller-name sealed-secrets-controller \
  --format yaml \
  > apps/garmin-mcp/manifests/garmin-mcp-sealed-secret.yaml
```

Commit, merge, restart the deployment, update the connector in Claude, and
delete `/tmp/garmin-mcp-token`.

## Updating the image

1. In `benniemosher/garmin_mcp`, merge upstream `main` into
   `local/mosher-labs-build` and push. The workflow builds
   `mosher-labs-<short sha>`.
2. Read the digest and update `application.yaml`:

   ```bash
   crane digest ghcr.io/benniemosher/garmin-mcp:mosher-labs-<short sha>
   ```

## Route planning

`plan_route` and `snap_shape` (fork-only, in `src/garmin_mcp/routing.py`)
plan courses on real roads and trails through `apps/valhalla`. They write a
GPX file to `/data/routes` (newest 50 kept) and return its `gpx_path`, which
`upload_course` takes as is.

- `plan_route`: waypoints in order, optional `out_and_back`, and with it an
  optional `target_distance_mi` that turns around at half the distance.
- `snap_shape`: map-matches a drawn outline (GPS art) with Valhalla's
  `map_snap`, removes short dead-end spurs, and lists
  `off_network_stretches` where no road or path follows the drawing.

Distances are measured along the route geometry, not from GPS. Bennie's
watch reads about 3% long, so a 3.00 mi course shows about 3.09 mi on it.

`VALHALLA_URL` and `GARMIN_ROUTES_DIR` are set in `application.yaml`.

## Troubleshooting

### Pod not Ready

```bash
kubectl logs -n garmin-mcp deploy/garmin-mcp -c app
```

"Garmin login from saved tokens failed and no credentials were provided"
means step 4 has not run, or the tokens expired. Run it again.

### Claude reports 401

The connector's token does not match `GARMIN_MCP_HTTP_TOKEN`. Check the
secret decrypted (`kubectl get secret garmin-mcp-secrets -n garmin-mcp`) and
re-enter the token in the connector.

### Claude gets an Access login page or a redirect

The `/mcp` bypass application is missing. Check `terraform plan` in
`infrastructure/cloudflare-tunnels` shows no changes.
