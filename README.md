# Steffan's HA Add-ons

Custom Home Assistant add-on repository.

## Install
Settings → Add-ons → Add-on Store → ⋮ (top right) → Repositories → add:
`https://github.com/steffansluis/ha-wireguard-gateway`

Then install **WireGuard Gateway (homelab)** from the store.

## What it is
A drop-in superset of the [hassio-addons WireGuard add-on][upstream]: the exact
same VPN, plus userspace TCP relays in **both** directions — no extra hardware.

- **LAN → tunnel.** Home-LAN clients (and HA itself) reach the homelab overlay
  over HTTPS **without being on the VPN**.
- **Tunnel → LAN.** WireGuard clients reach *and discover* a device on the home
  LAN they have no route to — a Chromecast, say — via avahi advertising it on
  `wg0` and socat relaying its ports.

See [`wireguard-gateway/README.md`](wireguard-gateway/README.md) for the full
story and [`PROTOTYPE-NOTES.md`](PROTOTYPE-NOTES.md) for why kernel DNAT is
impossible on HAOS, and why a plain avahi *reflector* is the wrong tool for the
second direction (and what works instead).

## Tests
`./tests/run.sh` — see [`tests/README.md`](tests/README.md).

[upstream]: https://github.com/hassio-addons/addon-wireguard
