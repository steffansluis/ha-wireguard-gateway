# WireGuard Gateway

A **drop-in superset** of the [hassio-addons WireGuard add-on][upstream]: the
exact same VPN, plus a userspace TCP relay so local-LAN clients (and Home
Assistant itself) reach a service **on the WireGuard tunnel** over a published
port — **without joining the VPN**, and with **no extra hardware**.

```
LAN client → HA box:443 →[publish]→ container:443 → socat → wg0 → relay_target
```

…and, in the other direction, so WireGuard clients reach **and discover** a
device on the home LAN (a Chromecast) that they have no route to:

```
WG client → wg0:8009 → socat → LAN → 192.168.1.50:8009
              ↑ advertised over mDNS on wg0 by avahi
```

`relay_target` is any `host:port` reachable through the tunnel — e.g. an HTTPS
reverse proxy on a remote network behind one of your peers. Because the relay is
a transparent TCP pipe, TLS/SNI passes through, so an SNI/Host-routing proxy on
the far side keeps working exactly as for a tunnel-native client.

## Drop-in guarantee
- Inherits upstream's **prebuilt image** (per-arch); only adds `socat` + one
  relay service. Upstream's VPN (`wg0`) and peers-status API (`:80`) are
  **untouched**.
- The **entire upstream `server:`/`peers:` schema is unchanged** — paste your
  existing config verbatim.
- **No peer re-registration**: the server key persists at
  `/ssl/wireguard/private_key` (mapped `ssl:rw`), so the identity is reused.
- The relay listens on a **separate port (443)**; the status API keeps `:80`.

## Why a relay instead of kernel DNAT (the HAOS constraint)
The obvious approach — a `post_up` iptables DNAT forwarding a port into the
tunnel — does **not** work on HAOS. Kernel forwarding needs
`net.ipv4.ip_forward=1`, but HAOS mounts `/proc/sys` read-only so the `sysctl`
fails; worse, a failing `post_up` command **aborts `wg-quick` and drops the whole
tunnel**. A userspace relay instead originates a *new* connection that routes out
`wg0` with **no forwarding required**.

## Install
1. HA → **Settings → Add-ons → Add-on Store → ⋮ → Repositories** → paste this
   repo's GitHub URL → **Add**.
2. Install **WireGuard Gateway** from the store (HA pulls the prebuilt image).
3. **Stop** any existing WireGuard add-on (only one can own UDP 51820 / the key).
4. **Configuration** (YAML): paste your existing `server:` and `peers:` blocks;
   set `relay_target` to your tunnel-side `host:port`. No `post_up`/`post_down`
   needed.
5. **Network** panel: set the host port for `443/tcp` (default 443) and
   `51820/udp` (default 51820).
6. **Start**. The log should show `Starting WireGuard...`, peers handshaking, and
   `Relay: container :443 → <relay_target> (through the tunnel)`.

## Reaching it from LAN clients by name
Point your local DNS resolver (e.g. the AdGuard/Pi-hole add-on, or your router's
DHCP-advertised DNS) so the hostname your far-side proxy expects resolves to the
**HA box's LAN IP**. LAN clients then hit the HA box on the published port and the
relay carries the connection through the tunnel — no per-device VPN.

## Exposing a LAN device (e.g. a Chromecast) to WireGuard clients
The reverse direction: make something on your **home LAN** usable from the
tunnel. WireGuard clients have no route to your LAN and this add-on cannot
forward into it, so the add-on does two things instead — it **advertises** the
device on `wg0` over mDNS, and **relays** its ports from the tunnel address.

```
WG client → wg0:8009 → socat → LAN → 192.168.1.50:8009
              ↑ advertised over mDNS on wg0 by avahi
```

```yaml
lan_expose:
  - name: Woonkamer TV
    host: 192.168.1.50        # give the Chromecast a DHCP reservation
    ports: ["8008", "8009"]
    mdns_type: _googlecast._tcp
```

- `ports` — `"8009"` relays `wg0:8009` → `device:8009`. Use `"9009:8009"` to
  listen on a different port, which is how you expose a **second** device that
  uses the same port as the first.
- `mdns_type` — omit to relay without advertising. `_googlecast._tcp` also gets
  cast TXT records, filled in from the device itself (via its `eureka_info`
  endpoint) when it answers, and from `name` when it does not.
- `mdns_port` — defaults to the first port: the *listen* side in gateway mode,
  the *device* side in device mode.
- `mdns_address` — **who clients are pointed at**, and the setting that decides
  whether Cast tab mirroring can work:
  - `gateway` (default) — the SRV record resolves to this add-on's `wg0` address
    and the socat relay carries the traffic. Needs no routing, but only the
    listed ports exist, so it **cannot carry tab mirroring**: Chrome sends RTP to
    an ephemeral port *at the address it connected to*, nothing is listening
    there, and the Chromecast drops the session after a few seconds of black
    screen.
  - `device` — the SRV record resolves to the device's real LAN address (via an
    `/etc/avahi/hosts` entry, which avahi.hosts(5) provides precisely for
    "publishing DNS-SD services on behalf of other hosts"). Clients connect
    directly, so the ephemeral RTP port has a path and **tab mirroring works**.
    Requires the tunnel to be routed to the LAN — the startup diagnostics say
    whether it is, and the client needs the LAN subnet in its `AllowedIPs`.

No new published port is needed: these listeners bind the **wg0 address only**,
so they are reachable from inside the tunnel and never from the Docker bridge.

### What to expect (please read — the mDNS half has real limits)
**Reaching the device works for every peer.** Any client can talk to
`<server address>:8009` — e.g. `172.27.66.1:8009` with the default addressing.
Anything that accepts an explicit host works immediately: Home Assistant's own
Cast integration, `catt -d 172.27.66.1`, pychromecast.

**Discovery is best-effort, because multicast over WireGuard reaches at most one
peer.** `wg_xmit` matches a destination to exactly one peer, so `224.0.0.251`
can only ever be delivered to whichever peer claims it:

- Add `224.0.0.251/32` to that peer's `allowed_ips` here **and** to the client's
  `AllowedIPs`, or announcements are dropped with `-ENOKEY`.
  > ⚠️ `allowed_ips` **replaces** the peer's addresses, it does not extend them —
  > upstream `config.sh` uses one or the other, never both. List the peer's own
  > `/32` as well or you cut that peer off the tunnel completely:
  > `allowed_ips: ["172.27.66.3/32", "224.0.0.251/32"]`
- On a Linux client also run `ip link set <wg iface> multicast on` — WireGuard
  interfaces have no `MULTICAST` flag by default.
- Other peers can still discover the device opportunistically, since avahi
  answers a unicast (QU) query from any of them.
- **Android cannot set the multicast flag**, so on a phone expect to use an
  explicit address rather than Google Home app discovery.

### Client-side checklist — this is where discovery actually dies
Four things must all hold on a WireGuard client, and three of them fail
**silently**, which is what makes this so tedious to debug:

1. `224.0.0.251/32` in the client's `AllowedIPs`, **and** in that peer's
   `allowed_ips` on the server — listed alongside the peer's own `/32`, since
   `allowed_ips` replaces rather than extends.
2. The multicast flag on the client's interface. WireGuard devices are created
   `<POINTOPOINT,NOARP>` with no `MULTICAST`:
   `PostUp = ip link set %i multicast on || true`
3. `allow-point-to-point=yes` in the client's `/etc/avahi/avahi-daemon.conf`,
   and restart avahi *after* the flag is set — it judges an interface when it
   first sees it, and skips unsuitable ones without a word.
4. The client's firewall must accept inbound mDNS on the tunnel. **On Qubes OS
   this is the one that gets you**: an AppVM runs a default-drop input chain, and
   a multicast mDNS answer is neither `established` (it matches no conntrack
   entry) nor ICMP, so it is dropped — *after* `tcpdump` has already shown it to
   you. `nft add rule ip qubes custom-input iifname "wg0" udp dport 5353 accept`
   (use `iifname`, not `iif`, so it survives being set before `wg0` exists).

Bisect with `tcpdump -ni <wg iface> udp port 5353` while running `avahi-browse`:
no outbound query means 2 or 3; a query but no answer means 1; an answer that
`avahi-browse` never shows means 4.

**Tab mirroring needs `mdns_address: device`.** In gateway mode Chrome reaches
the receiver through the relay, launches the mirroring app, then streams RTP to a
port the relay knows nothing about — a black screen that dies in 5–10s. Pointing
clients at the real address fixes it, because then every flow, control and media
alike, goes the same routed way.

**Casting *local* media cannot work.** YouTube, Spotify and Netflix are fine —
the Chromecast fetches those streams from the internet itself and the client only
drives the control channel. Casting a local file or a browser tab makes the
Chromecast connect **back** to your client, and it has no route into the tunnel.

`PROTOTYPE-NOTES.md` has the verified details and why a plain avahi *reflector*
is the wrong tool here.

## Startup diagnostics
The add-on logs a short diagnostics block at startup reporting whether
`net.ipv4.ip_forward` is on, whether `/proc/sys` is writable, whether the
`iptables` nat table is usable, and whether LAN mDNS is reaching the container
via Supervisor's `hassio_multicast` plugin.

These decide how tunnel→LAN traffic *can* be carried, and they can only be
answered on the actual HA box: `ip_forward` is **not** a fixed container default
— a new network namespace copies `init_net`'s devconf when it is created (kernel
`devinet.c`, `devinet_init_net`), so the add-on inherits whatever the host had at
that moment. Docker normally enables forwarding on the host, so it may well
already be `1`, in which case kernel routing needs nothing this add-on does not
already have.

## Adding more relayed ports
Declare the port in `config.yaml` (`ports:` + `ports_description:`) and add a
second s6 service under `rootfs/etc/services.d/` running another `socat` line to
the target. Rebuild.

## Updating WireGuard
Bump the tags in `build.yaml` (and `Dockerfile`'s `BUILD_FROM` default) to a newer
upstream `ghcr.io/hassio-addons/wireguard/<arch>` tag, then re-run the build.

> ⚠️ **s6 layout caveat:** the three added services use **s6-overlay v2**
> (`etc/services.d/{relay,lan-relay,mdns}/run`), matching the `0.13.0` base. If a
> future upstream tag migrates to **s6-overlay v3** (`etc/s6-overlay/s6-rc.d/`),
> v2 services are **silently ignored** — port all three when you bump.

## License
MIT — derivative of the Home Assistant Community WireGuard add-on; the upstream
copyright is retained in `LICENSE.md`.

[upstream]: https://github.com/hassio-addons/addon-wireguard
