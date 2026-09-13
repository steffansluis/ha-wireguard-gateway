# Tests

```bash
./tests/run.sh        # unit suites + integration (if this host can run it)
./tests/run.sh unit   # unit suites only
```

**Unit** (`unit_mdns.bash`, `unit_lan_relay.bash`) — stub the add-on runtime
(`bashio`, `ip`, `curl`, `socat`) via `harness.bash` and source the real s6
service scripts, then assert on what they generate: the avahi service files, the
TXT records, XML escaping of device-supplied names, and which socat listeners get
created (including that nothing is ever bound to `0.0.0.0`). Needs `bash` + `jq`;
`xmllint` and avahi's DTD are used to validate the XML when present.

**Integration** (`integration.sh`) — runs inside the built image against a **real**
WireGuard interface and checks the things the design actually rests on: that
`wg0` is `<POINTOPOINT,NOARP>` with no `MULTICAST` flag, that the flag can be
turned on, that avahi *silently skips* `wg0` without `allow-point-to-point=yes`
(the control case) and accepts it with, and that the relay really moves bytes.
Needs a container engine running as **root** — rootless cannot create TUN/wg
devices — and preferably the `wireguard` kernel module, falling back to the
image's bundled userspace `wireguard-go`. Skipped, not failed, when unavailable.

Two bugs these caught, for a sense of what they are for: `rlimit-fsize=0` in
`avahi-daemon.conf` killed avahi with SIGXFSZ at startup, and the Alpine `avahi`
package's stock service files would have advertised a phantom SSH server to every
VPN client.
