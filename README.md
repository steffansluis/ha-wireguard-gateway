# Steffan's HA Add-ons

Custom Home Assistant add-on repository.

## Install
Settings → Add-ons → Add-on Store → ⋮ (top right) → Repositories → add:
`https://github.com/steffansluis/ha-wireguard-gateway`

Then install **WireGuard Gateway (homelab)** from the store.

## What it is
A drop-in superset of the [hassio-addons WireGuard add-on][upstream]: the exact
same VPN, plus a userspace TCP relay so home-LAN clients (and HA itself) reach the
homelab overlay over HTTPS **without being on the VPN** — no extra hardware. See
[`wireguard-gateway/README.md`](wireguard-gateway/README.md) for the full story
and [`PROTOTYPE-NOTES.md`](PROTOTYPE-NOTES.md) for why kernel DNAT is impossible
on HAOS (and what works instead).

[upstream]: https://github.com/hassio-addons/addon-wireguard
