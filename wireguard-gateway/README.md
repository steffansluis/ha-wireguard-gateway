# WireGuard Gateway

A **drop-in superset** of the [hassio-addons WireGuard add-on][upstream]: the
exact same VPN, plus a userspace TCP relay so local-LAN clients (and Home
Assistant itself) reach a service **on the WireGuard tunnel** over a published
port — **without joining the VPN**, and with **no extra hardware**.

```
LAN client → HA box:443 →[publish]→ container:443 → socat → wg0 → relay_target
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

## Adding more relayed ports
Declare the port in `config.yaml` (`ports:` + `ports_description:`) and add a
second s6 service under `rootfs/etc/services.d/` running another `socat` line to
the target. Rebuild.

## Updating WireGuard
Bump the tags in `build.yaml` (and `Dockerfile`'s `BUILD_FROM` default) to a newer
upstream `ghcr.io/hassio-addons/wireguard/<arch>` tag, then re-run the build.

> ⚠️ **s6 layout caveat:** this relay service uses **s6-overlay v2**
> (`etc/services.d/relay/run`), matching the `0.13.0` base. If a future upstream
> tag migrates to **s6-overlay v3** (`etc/s6-overlay/s6-rc.d/`), the v2 service is
> silently ignored — port the `relay` service to the v3 layout when you bump.

## License
MIT — derivative of the Home Assistant Community WireGuard add-on; the upstream
copyright is retained in `LICENSE.md`.

[upstream]: https://github.com/hassio-addons/addon-wireguard
