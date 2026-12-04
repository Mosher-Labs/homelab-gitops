# IoT Pi-hole

DNS for the IoT VLAN (192.168.3.0/24). The goal is to see where every IoT device
phones home, then limit it to what each device needs. Today IoT uses the UniFi
gateway for DNS, so we can't see any of that.

## Design

Two independent Pi-hole instances, one pinned to each node, each with its own
MetalLB IP:

| Instance | Node | DNS IP | Web UI |
| --- | --- | --- | --- |
| `pihole-iot-elitedesk` | hp-elitedesk | 192.168.87.102 | `http://pihole-iot-elitedesk.mosher-labs.local/admin/` |
| `pihole-iot-battlestation` | battlestation-ubuntu | 192.168.87.103 | `http://pihole-iot-battlestation.mosher-labs.local/admin/` |

IoT DHCP hands out both IPs. If a node is down, its IP goes with it (MetalLB
only announces an IP from the node running its pod, because of
`externalTrafficPolicy: Local`), and clients use the other server.

These are two Pi-holes, not two replicas of one. Pi-hole v6 keeps sessions and
stats per pod, so replicas behind one IP give inconsistent stats and logins.
Two instances with the same config and their own IPs avoid that, and each keeps
its own query history.

`application.yaml` is an ApplicationSet. It makes one Argo application per
instance from the shared `values.yaml`, adding only the node, IP and host.

```mermaid
flowchart LR
  subgraph iot["IoT VLAN 192.168.3.0/24"]
    dev["IoT devices"]
  end

  gw["UniFi gateway<br/>DHCP: DNS = .102, .103<br/>firewall: IoT to .102/.103 port 53"]

  subgraph k3s["k3s, namespace pihole"]
    subgraph hp["hp-elitedesk"]
      a["pihole-iot-elitedesk<br/>192.168.87.102<br/>PVC: 91 days of queries"]
      asc["query-log sidecar"]
    end
    subgraph bs["battlestation-ubuntu"]
      b["pihole-iot-battlestation<br/>192.168.87.103<br/>PVC: 91 days of queries"]
      bsc["query-log sidecar"]
    end
    alloy["Alloy (one per node)"]
    loki["Loki (7 days)"]
    graf["Grafana<br/>IoT DNS dashboard"]
    bb["blackbox-exporter<br/>DNS probe per instance"]
    prom["Prometheus"]
  end

  cf["Cloudflare 1.1.1.1 / 1.0.0.1"]

  dev -- "DHCP lease" --> gw
  dev -- "DNS" --> a
  dev -- "DNS" --> b
  a -- "upstream" --> cf
  b -- "upstream" --> cf
  a -. "pihole.log" .-> asc
  b -. "pihole.log" .-> bsc
  asc -- "stdout" --> alloy
  bsc -- "stdout" --> alloy
  alloy --> loki --> graf
  bb -- "probe" --> a
  bb -- "probe" --> b
  bb --> prom --> graf
```

The house Pi-hole (`apps/pihole`, 192.168.87.101) is separate and unchanged.

## Where to look

- **Grafana:** "IoT DNS (Pi-hole)" (`/d/pihole-iot`). Queries per instance and
  per client, the domains each client looks up, and the raw log. Data comes
  from Loki, so it covers 7 days.
- **Pi-hole UI:** each instance's query log covers 91 days, from its own
  volume. Each shows only the queries it answered.

## Phases

1. **Observe (this app).** Blocking is off (`dns_blocking_active: false`), so
   nothing breaks. Point IoT DHCP at both instances, add the firewall rule, and
   collect 2-3 weeks of baseline per device. The UniFi change is in
   homelab-unifi and is done at night.
2. **Close DNS bypasses.** Block IoT DNS (53) and DNS over TLS (853) to anything
   except these two IPs, and block known DNS-over-HTTPS endpoints. Watch for
   devices that go quiet because they use hardcoded IPs; UniFi traffic flows
   show those.
3. **Allowlist per device.** Turn blocking on with a per-client allowlist built
   from the baseline. No device goes fully offline yet.
4. **Alert on anomalies.** A device querying a domain it has never used, or a
   jump in blocked queries, pages Bennie.

Later: map each device's traffic well enough to replace its cloud dependency
with local control, then take the device off the internet.

## Rollback

Set IoT DHCP DNS back to automatic in UniFi. These instances can then be deleted
by removing `apps/pihole-iot`; nothing else depends on them.
