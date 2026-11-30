# unifi-switch

## Overview

Home Assistant's "Kids & network" section on the Home dashboard has three
controls: Pause Abbie, Pause Maisie, and Lock down the network. Each one is a
UniFi firewall policy defined in `Mosher-Labs/homelab-unifi`'s
`firewall.json`.

Home Assistant is reachable from the internet, so it holds no UniFi
credential. Any UniFi login or API key has full control of the network, and
a compromised Home Assistant would get that too. This app holds the key
instead and answers only for those policies: read or set a pause, read the
lockdown, and turn the lockdown on. It cannot turn the lockdown off, and it
cannot touch any other policy.

It runs on hp-elitedesk with host networking and listens on
`127.0.0.1:8790`, so nothing on the LAN or the pod network can reach it.
Only processes on that node can, which means Home Assistant. Each request
also needs the `X-Token` header. Home Assistant reads it from
`unifi_switch_token` in `/config/secrets.yaml`.

The key is the one in 1Password as `unifi-backup token`, shared with the
`unifi-backup` CronJob. Revoking it breaks both; reseal both after a rotation.

## What the lockdown does

See "Pause and lockdown" in homelab-unifi's README for the list of policies.
In short, nothing in the house can reach the internet and nothing can come
in. The LAN keeps working, so Home Assistant still runs at
`http://192.168.87.10:8123` on home Wi-Fi. The Cloudflare tunnels stop, so
`home.benniemosher.dev` and the other public URLs go down.

To release it, use the UniFi app (Settings > Policy Engine, turn off each
Lockdown policy) or, on battlestation:

```bash
cd ~/Code/mosher-labs/homelab-unifi
./lockdown.py status
./lockdown.py release --apply
```

The pauses stay on after a release. Turn them off from the dashboard.

## Setup

1. In homelab-unifi, create the policies and put them in order:
   `./fw.py rules --apply`, then `./fw.py order --apply`, then `./fw.py plan`.
   They are created off, so this changes no traffic.
2. Merge this app. Argo deploys it.
3. Put the token in Home Assistant's secrets file. It must match the sealed
   one, so read it from the cluster without printing it:

   ```bash
   kubectl -n unifi-switch get secret unifi-switch -o jsonpath='{.data.token}' |
     base64 -d | { printf 'unifi_switch_token: '; cat; echo; } |
     kubectl -n home-assistant exec -i deploy/home-assistant -c app -- \
       sh -c 'umask 077; cat >> /config/secrets.yaml'
   ```

4. Copy `apps/home-assistant/config/configuration.yaml` to the pod and check
   it (see the Home Assistant RUNBOOK), then restart Home Assistant.
5. Save `apps/home-assistant/ui/dashboard-home.json` to the Home dashboard.

## Check it

```bash
kubectl -n unifi-switch logs deploy/unifi-switch   # one line per change
```

In Home Assistant, `switch.pause_abbie`, `switch.pause_maisie` and
`binary_sensor.network_lockdown` should have a state, not "unavailable".

## Rotating the token

Generate a new one, reseal `manifests/sealed-secret.yaml` with the same API
key, replace the line in `/config/secrets.yaml`, and restart Home Assistant.
