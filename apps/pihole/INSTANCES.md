# Pi-hole instances

We run four Pi-holes: two general ones for the house networks and two for the
IoT VLAN.
Each node runs one of each. Every instance has its own MetalLB IP, and DHCP
hands each network both IPs for its profile, so a client falls back to the
other server if a node is down.

| Argo app | Profile | Node | DNS IP | Web UI |
| --- | --- | --- | --- | --- |
| `pihole-general-battlestation` | general | battlestation-ubuntu | 192.168.87.101 | `http://pihole.mosher-labs.local/admin/` (or `pihole-general-battlestation...`) |
| `pihole-general-elitedesk` | general | hp-elitedesk | 192.168.87.104 | `http://pihole-general-elitedesk.mosher-labs.local/admin/` |
| `pihole-iot-elitedesk` | iot | hp-elitedesk | 192.168.87.102 | `http://pihole-iot-elitedesk.mosher-labs.local/admin/` |
| `pihole-iot-battlestation` | iot | battlestation-ubuntu | 192.168.87.103 | `http://pihole-iot-battlestation.mosher-labs.local/admin/` |

## Why instances, not replicas

Pi-hole v6 keeps sessions and stats in each pod. Replicas behind one IP give a
different answer to each web login and API call, and split the stats. Two
single-replica instances with the same config and their own IPs avoid that.
Each keeps its own query history and stats, and nothing has to sync.

`externalTrafficPolicy: Local` makes this work. MetalLB announces an IP only
from the node running that instance's pod, so a node failure takes its IPs
with it and clients move to the other server. It also keeps each client's
real IP in the query log.

## Layout

- `values/common.yaml`: settings every instance shares.
- `values/general.yaml`: the general profile, ad blocking on, for the house
  networks.
- `values/iot.yaml`: the IoT profile. Blocking off for now, a volume for 91
  days of queries, and a sidecar that sends the query log to Loki.
- `manifests/pihole-hosts-sealed-secret.yaml`: local DNS records for every
  reserved device, as `<name>.home.arpa`, so query logs show names instead of
  IPs. Sealed, because the list maps the house and this repo is public.
  `dnshosts.py` in homelab-unifi writes it from `reservations.json`; every
  instance loads it through `extraEnvVarsSecret` in `common.yaml`. After a
  change syncs, restart the Pi-holes
  (`kubectl -n pihole rollout restart deploy -l app=pihole`), since an env var
  from a Secret only changes when the pod restarts.
- Each instance's `application.yaml` (`apps/pihole-general-*`, `apps/pihole-iot-*`)
  reads `common.yaml` plus its profile, and adds only its node, IP and host.
  Argo app, Deployment and pod names all follow `pihole-<profile>-<node>`.
- `manifests/`, the `pihole` app: what every instance shares. The admin
  password, the exporter and the dashboards.

To change both general instances, edit `values/general.yaml`. To add an instance,
copy an instance's `application.yaml`, then change the name, node, IP and host.

## Architecture

```mermaid
flowchart LR
  subgraph lan["House networks"]
    house["Phones, laptops, TVs"]
  end
  subgraph iotnet["IoT VLAN 192.168.3.0/24"]
    iot["IoT devices"]
  end

  gw["UniFi gateway<br/>DHCP and firewall"]

  subgraph k3s["k3s, namespace pihole"]
    subgraph bs["battlestation-ubuntu"]
      h1["pihole-general-battlestation<br/>.101"]
      i2["pihole-iot-battlestation<br/>.103"]
    end
    subgraph hp["hp-elitedesk"]
      h2["pihole-general-elitedesk<br/>.104"]
      i1["pihole-iot-elitedesk<br/>.102"]
    end
    exp["pihole-exporter"]
    bb["blackbox-exporter<br/>DNS probe per instance"]
    alloy["Alloy (one per node)"]
    loki["Loki (7 days)"]
    prom["Prometheus"]
    graf["Grafana<br/>Pi-hole, SLO and IoT DNS dashboards"]
  end

  cf["Cloudflare 1.1.1.1 / 1.0.0.1"]

  house -- "DHCP: DNS .101, .104" --> gw
  iot -- "DHCP: DNS .102, .103" --> gw
  house -- "DNS" --> h1
  house -- "DNS" --> h2
  iot -- "DNS" --> i1
  iot -- "DNS" --> i2
  h1 & h2 & i1 & i2 -- "upstream" --> cf
  i1 & i2 -- "query log sidecar" --> alloy --> loki --> graf
  exp -- "API" --> h1
  bb -- "probe" --> h1 & h2 & i1 & i2
  exp --> prom
  bb --> prom --> graf
```

## Rollout

1. Merge, at night. The `pihole` app drops its chart, so Argo deletes the old
   `pihole` Deployment and Services, and `pihole-general-battlestation` takes
   over 192.168.87.101. Expect DNS at .101 to drop for about a minute; the
   Homelab network falls back to 8.8.8.8 meanwhile. The other three instances
   start, and nothing points at them yet.
1. At night, in homelab-unifi:
   - Hand the house networks .101 and .104. The Homelab and WireGuard networks
     drop their 8.8.8.8 fallback.
   - Hand IoT .102 and .103.
   - Allow port 53 to those IPs from the zones that block internal traffic
     (IoT, and any house network in its own zone).

## Observing IoT (phases)

1. **Observe (now).** Blocking is off. Collect 2-3 weeks of baseline per
   device. Grafana: "IoT DNS (Pi-hole)" (`/d/pihole-iot`), from Loki (7 days).
   Each IoT Pi-hole's own query log keeps 91 days.
1. **Close DNS bypasses.** Block IoT DNS (53) and DNS over TLS (853) to
   anything except .102 and .103, and block known DNS-over-HTTPS endpoints.
   UniFi traffic flows show devices that use hardcoded IPs instead.
1. **Allowlist per device.** Turn blocking on with a per-client allowlist
   built from the baseline. No device goes fully offline yet.
1. **Alert on anomalies.** A device querying a domain it has never used, or a
   jump in blocked queries, pages Bennie.

Later: map each device's traffic well enough to replace its cloud dependency
with local control, then take the device off the internet.

## Not yet covered

- The Pi-hole SLO and the exporter only cover `pihole-general-battlestation`
  (.101). Once the house networks use both general instances, the SLO should
  measure "at least one general instance answers", and the exporter should
  scrape both.

## Rollback

- Point the networks' DHCP DNS back where it was in UniFi.
- Delete the new instances by removing their `apps/pihole-*` directories.
  Reverting the rename brings back the `pihole` Deployment at .101.
