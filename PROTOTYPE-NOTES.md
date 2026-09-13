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

---

# The other direction: exposing a LAN device (e.g. a Chromecast) to clients

Goal: a Chromecast sitting on the HA box's LAN should be usable from WireGuard
clients — a laptop on the VPN, a phone away from home.

## Why a plain Avahi *reflector* is the wrong tool
`avahi-daemon` with `enable-reflector=yes` repeats mDNS between interfaces
**verbatim**, and verbatim is exactly the problem: it republishes the
Chromecast's REAL record — `A 192.168.1.50` — onto `wg0`. A WireGuard client has
no route to the home LAN, and this add-on cannot forward packets into it (the
same read-only `/proc/sys` wall as above). Clients would discover a device and
then fail to open a socket to it. Reflection is only correct when both sides are
routable to each other; here they are not.

What works instead is a **rewritten** record. Avahi advertises the service on
`wg0` with no `<host-name>`, so it resolves to the gateway's own tunnel address,
and a `socat` listener on that address carries the connection to the device.
Discovery and reachability then agree: the address clients are handed is the
address that actually answers.

```
WG client → wg0:<port> → socat → LAN → <device>:<port>
              ↑ advertised over mDNS on wg0 by avahi
```

## Findings worth not re-deriving (all asserted in `tests/`)
1. **`wg0` is `<POINTOPOINT,NOARP>` — there is no `MULTICAST` flag.** Kernel
   `drivers/net/wireguard/device.c`: `dev->flags = IFF_POINTOPOINT | IFF_NOARP`.
2. **Avahi will still use it, but only with `allow-point-to-point=yes`.**
   `avahi-core/iface-linux.c` accepts an interface that is
   `LOOPBACK || MULTICAST || (POINTOPOINT && allow_point_to_point)`. Without the
   option avahi does **not** error — it starts up normally and *silently skips*
   `wg0`, which is a miserable thing to debug. Both halves are asserted.
3. **`ip link set wg0 multicast on` works**, and is what lets the kernel send to
   `224.0.0.251` out of the interface at all.
4. **Multicast over WireGuard reaches at most ONE peer.** `wg_xmit` resolves the
   destination via `wg_allowedips_lookup_dst` — a longest-prefix match to a
   *single* peer; with no match the packet is dropped `-ENOKEY` plus an ICMP
   unreachable. So `224.0.0.251` must appear in some peer's `allowed_ips` — which
   **replaces** that peer's addresses rather than extending them (upstream
   `config.sh` is an if/else), so the peer's own `/32` must be listed alongside it
   or the peer loses the tunnel entirely — and
   since a prefix maps to exactly one peer, only that peer receives
   announcements. This is a property of WireGuard, not of avahi; no amount of
   configuration fixes it. It is why the relay, not mDNS, is load-bearing.
5. **`rlimit-fsize=0` in `avahi-daemon.conf` is fatal.** Avahi writes
   `/run/avahi-daemon/pid` at startup and dies with SIGXFSZ (`File size limit
   exceeded`, core dumped) before reaching the tunnel. Upstream ships the whole
   `[rlimits]` block commented out; so do we.
6. **The Alpine `avahi` package ships `ssh.service` + `sftp-ssh.service`.** Left
   alone, the add-on advertises a phantom SSH server to every VPN client. Removed
   at build time, and the directory is cleared again at runtime.
7. **HAOS *does* repeat LAN mDNS onto the Docker bridge.** The Supervisor's
   `hassio_multicast` plugin runs `mdns-repeater` host-networked with NET_ADMIN
   (`supervisor/docker/multicast.py`: `network_mode="host"`), so an add-on
   container is **not** blind to LAN mDNS — an earlier assumption here was wrong.
   That makes auto-discovering the device a plausible future step. It does not
   rescue reflection: finding 1–4 are about *routing*, not visibility.

## Settled on the real hardware (HAOS, add-on v1.2.1)
The startup diagnostics answered the two questions that could not be answered
off-box, and they change the recommended data path:

- **`net.ipv4.ip_forward` is `1`** in the add-on container, while `/proc/sys` is
  read-only. Forwarding is inherited from the host at netns creation, and Docker
  enables it there, so it was already on — it simply cannot be *changed* from
  inside. Kernel routing wg0→LAN therefore works with the `NET_ADMIN` this add-on
  already has: **no `full_access`, no privileged mode, no userspace proxy.** Note
  the earlier claim in this file that "a fresh container netns defaults
  ip_forward=0" was inherited host state, not a kernel default.
- **LAN mDNS does reach the container** (1138 bytes in a 10s listen) courtesy of
  Supervisor's `hassio_multicast` plugin. The gateway can see LAN devices
  announce themselves; only the wg0 leg needs building.

With routing available, the *preferred* design for a device like a Chromecast is
to let clients reach its REAL address (route `192.168.178.0/24` into the tunnel;
the add-on's `post_up` already masquerades out eth0) and relay mDNS through
unchanged. `lan_expose` — rewritten records plus socat — remains the fallback for
hosts where forwarding is off, and is the only option for arbitrary ports; it
cannot carry Cast tab mirroring, whose UDP port is ephemeral.

## Consequences to accept
- **Unicast works for every peer, always.** Any client can reach the device at
  `<gateway wg0 address>:<port>`. This is the reliable path, and anything that
  takes an explicit host (HA's own Cast integration, `catt -d`, pychromecast)
  works over it immediately.
- **mDNS discovery is best-effort.** Reliable for the one peer whose
  `allowed_ips` claims `224.0.0.251/32`; opportunistic for the rest, since avahi
  answers a unicast (QU-bit) query from any peer. Linux clients also need
  `ip link set <wg iface> multicast on`. Android cannot set that flag, so expect
  the phone to use an explicit address rather than Home-app discovery.
- **Casting *local* media cannot work, by construction.** YouTube/Spotify/Netflix
  are fine: the Chromecast fetches the stream from the internet itself and the
  client only needs the control channel. Casting a local file or a browser tab
  makes the Chromecast connect **back** to the client, and it has no route into
  the tunnel.
