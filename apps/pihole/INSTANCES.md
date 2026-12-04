# Pi-hole instances

We run four Pi-holes: two for the house networks and two for the IoT VLAN.
Each node runs one of each. Every instance has its own MetalLB IP, and DHCP
hands each network both IPs for its profile, so a client falls back to the
other server if a node is down.

| Argo app | Profile | Node | DNS IP | Web UI |
| --- | --- | --- | --- | --- |
| `pihole` | house | battlestation-ubuntu | 192.168.87.101 | `http://pihole.mosher-labs.local/admin/` |
| `pihole-house-elitedesk` | house | hp-elitedesk | 192.168.87.104 | `http://pihole-house-elitedesk.mosher-labs.local/admin/` |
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
- `values/house.yaml`: the house profile, ad blocking on.
- `values/iot.yaml`: the IoT profile. Blocking off for now, a volume for 91
  days of queries, and a sidecar that sends the query log to Loki.
- Each instance's `application.yaml` (`apps/pihole`, `apps/pihole-house-elitedesk`,
  `apps/pihole-iot-*`) reads `common.yaml` plus its profile, and adds only its
  node, IP and host.
- `manifests/` (owned by the `pihole` app): the admin password, the exporter
  and the dashboards.

To change every house instance, edit `values/house.yaml`. To add an instance,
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
      h1["pihole (house)<br/>.101"]
      i2["pihole-iot-battlestation<br/>.103"]
    end
    subgraph hp["hp-elitedesk"]
      h2["pihole-house-elitedesk<br/>.104"]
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

1. Merge: the two IoT instances and the second house instance start, and
   nothing points at them yet. The `pihole` pod restarts once to pin it to
   battlestation, where it already runs.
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

- The Pi-hole SLO and the exporter only cover `pihole` (.101). Once the house
  networks use both instances, the SLO should measure "at least one house
  instance answers", and the exporter should scrape both.

## Rollback

- Point the networks' DHCP DNS back where it was in UniFi.
- Delete the new instances by removing their `apps/pihole-*` directories.
  `pihole` itself keeps running at .101.
