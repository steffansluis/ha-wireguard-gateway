# Notes — why this add-on exists

Hard-won findings from getting **LAN→tunnel exposure** working on Home Assistant
OS. Recorded so the approach isn't re-derived from scratch.

## Goal
Let local-LAN clients reach a service that lives on the WireGuard overlay (behind
a peer) **without per-device VPN**, when the only always-on LAN box is a HAOS
machine running the WireGuard *server* add-on, and the router can't add static
routes.

## What does NOT work on HAOS (and why)
1. **Kernel DNAT in the WG add-on's `post_up`.** Needs `net.ipv4.ip_forward=1`,
   but HAOS mounts `/proc/sys` read-only → `sysctl: error setting key
   'net.ipv4.ip_forward': Read-only file system`. Worse, a non-zero command in
   `post_up` makes `wg-quick` **abort and tear down the interface** — the whole
   tunnel goes down. And a fresh container netns defaults `ip_forward=0`, so even
   without the sysctl the DNAT'd packets are never forwarded into `wg0`. Dead end.
2. **A separate reverse-proxy add-on (NPM/SWAG/Caddy) reaching `wg0`.** The stock
   WG add-on is NOT host-networked; `wg0` lives in its own container netns and is
   invisible to other add-ons and the host (confirmed: no `host_network` in its
   config). A sibling proxy can't see the tunnel.
3. **Host routes / host `ip_forward`.** HAOS is a locked appliance: host edits
   revert, `nmcli` route persistence broke in 2022.4, and recent HAOS disabled
   host IP forwarding at the OS level.
4. **The Network panel adding a new port.** It only remaps the host side of ports
   already DECLARED in `config.yaml`. The stock add-on declares 80 + 51820, so
   remapping host 443 → container 80 just hits the peers-status API, not a tunnel
   path. (This add-on declares its own 443, which is why it can.)

## What DOES work: a userspace TCP relay (socat) inside the WG container
A locally-originated socket needs NO forwarding — it routes out `wg0` by the
normal table. So `socat TCP-LISTEN:443,fork TCP:<relay_target>` accepts on the
published port and opens a NEW connection through the tunnel. socat is a
transparent byte pipe, so the client's TLS/SNI reaches the far side intact and an
HTTPS reverse proxy there can route by SNI/Host. The relay MUST run in the same
container as WireGuard (the only namespace with `wg0`), so this is a fork of the
WG add-on, not a separate add-on.

```
LAN client → HA box:443 →[publish]→ container:443 → socat → wg0 → relay_target
```

## Design choices
- Inherit upstream's **prebuilt** per-arch image and only add socat + the relay
  service → fast build, upstream WG binaries, full compatibility.
- Add the relay on its OWN port (443) as a SEPARATE s6 service — upstream's VPN
  and `:80` status API are untouched. Pure superset.
- Reuse the server key at `/ssl/wireguard/private_key` (map `ssl:rw`) → no peer
  re-registration; the stock `server:`/`peers:` config pastes in verbatim.
- s6-overlay **v2** layout (`etc/services.d/relay/run`) matches the base image. A
  future upstream tag on s6 v3 would ignore it — port to `s6-rc.d` when bumping.

## Two halves to remember
- **Routing the return path:** whatever sits behind the peer must be able to send
  replies back through the tunnel (the peer SNATs/masquerades onto its own
  network, or the far side has a return route). The relay's source is the tunnel
  address, so a peer that already NATs tunnel traffic onto its LAN works cleanly.
- **DNS:** point your LAN resolver so the hostname the far-side proxy expects
  resolves to the HA box's LAN IP — then LAN clients reach it by name with no
  per-device config.
