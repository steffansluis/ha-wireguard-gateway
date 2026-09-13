#!/bin/bash
# Unit tests for rootfs/etc/services.d/diagnostics/run.
#
# Regression: bashio runs services with `pipefail`, so `timeout` killing socat
# (the NORMAL case on a quiet LAN) made the byte count come back as two lines and
# the numeric test died with "syntax error in expression". These run under
# pipefail so that cannot pass unnoticed again.
set -u
cd "$(dirname "$0")"
source ./harness.bash

cat > "$TESTROOT/bin/iptables" <<'X'
#!/bin/bash
exit 0
X
cat > "$TESTROOT/bin/sysctl" <<'X'
#!/bin/bash
[ -n "$FAKE_SYSCTL_RO" ] && { echo "sysctl: error setting key: Read-only file system" >&2; exit 1; }
exit 0
X
cat > "$TESTROOT/bin/ip" <<'X'
#!/bin/bash
case "$*" in
  *"route show default"*) echo "default via 172.30.32.1 dev eth0" ;;
  *"addr show dev"*)      echo "2: eth0    inet 172.30.33.9/23 scope global eth0" ;;
esac
X
chmod +x "$TESTROOT"/bin/iptables "$TESTROOT"/bin/sysctl "$TESTROOT"/bin/ip

run_diag() {
  ( set +e; set -o pipefail
    source <(sed -e 's/^exec sleep infinity/exit 0/' \
                 -e "s/declare mdns_listen_secs=10/declare mdns_listen_secs=1/" \
      "$REPO/wireguard-gateway/rootfs/etc/services.d/diagnostics/run") 2>&1
  )
}

echo "== D1. quiet LAN: socat is killed by timeout (the regression) =="
cat > "$TESTROOT/bin/socat" <<'X'
#!/bin/bash
exit 143
X
chmod +x "$TESTROOT/bin/socat"
out=$(run_diag)
check "no syntax error"            '[[ "$out" != *"syntax error"* ]]'
check "no [[: error"               '[[ "$out" != *"[[:"* ]]'
check "reports none seen"          '[[ "$out" == *"none seen in 1s"* ]]'
check "does not claim YES"         '[[ "$out" != *"LAN mDNS reaching us   : YES"* ]]'

echo "== D2. mDNS actually arriving =="
cat > "$TESTROOT/bin/socat" <<'X'
#!/bin/bash
printf 'some-mdns-bytes-from-the-lan'
X
chmod +x "$TESTROOT/bin/socat"
out=$(run_diag)
check "reports YES with a count"   '[[ "$out" =~ LAN\ mDNS\ reaching\ us[[:space:]]*:\ YES\ \([0-9]+\ bytes\) ]]'
check "no syntax error"            '[[ "$out" != *"syntax error"* ]]'

echo "== D3. always reports the decisive facts =="
out=$(run_diag)
check "reports /proc/sys"          '[[ "$out" == *"/proc/sys"* ]]'
check "reports ip_forward"         '[[ "$out" == *"net.ipv4.ip_forward"* ]]'
check "reports a routing verdict"  '[[ "$out" == *"kernel routing wg0"* || "$out" == *"userspace path"* ]]'
check "reports iptables nat"       '[[ "$out" == *"iptables nat table"* ]]'
check "reports the LAN interface"  '[[ "$out" == *"eth0"* ]]'

echo "== D4. reports which peer claims the mDNS group =="
cat > "$TESTROOT/bin/wg" <<'X'
#!/bin/bash
[ "$3" = "allowed-ips" ] || exit 0
printf 'AAAAkey1\t172.27.66.2/32\n'
printf 'BBBBkey2\t172.27.66.3/32 224.0.0.251/32\n'
X
chmod +x "$TESTROOT/bin/wg"
cat > "$TESTROOT/bin/socat" <<'X'
#!/bin/bash
exit 143
X
chmod +x "$TESTROOT/bin/socat"
out=$(FAKE_WG_UP=1 run_diag)
check "lists each peer"            '[[ "$out" == *"allowed-ips: 172.27.66.3/32 224.0.0.251/32"* ]]'
check "names the multicast peer"   '[[ "$out" == *"mDNS group 224.0.0.251 → peer BBBBkey2"* ]]'
check "explains the one-peer rule" '[[ "$out" == *"only THAT peer"* ]]'

echo "== D5. warns when NO peer claims the group =="
cat > "$TESTROOT/bin/wg" <<'X'
#!/bin/bash
[ "$3" = "allowed-ips" ] || exit 0
printf 'AAAAkey1\t172.27.66.2/32\n'
X
chmod +x "$TESTROOT/bin/wg"
out=$(FAKE_WG_UP=1 run_diag)
check "says no peer claims it"     '[[ "$out" == *"claimed by NO peer"* ]]'
check "mentions -ENOKEY"           '[[ "$out" == *"ENOKEY"* ]]'
check "warns allowed_ips replaces" '[[ "$out" == *"replaces, not extends"* ]]'

summary
