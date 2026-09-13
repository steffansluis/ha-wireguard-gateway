#!/bin/bash
# ==============================================================================
# Integration tests — run INSIDE the built add-on image, against a REAL
# WireGuard interface. These verify the claims the design rests on, rather than
# just the shape of the generated files:
#
#   * wg0 really is <POINTOPOINT,NOARP> with no MULTICAST flag
#   * `ip link set wg0 multicast on` really does add it
#   * avahi really does SKIP wg0 without allow-point-to-point=yes   (control)
#   * avahi really does accept wg0 and publish the service on it
#   * the socat relay really does move bytes, bound to the wg0 address only
#   * the real mdns service, run end to end, does all of the above
#
# Driven by tests/run.sh — see there for how it is invoked.
# ==============================================================================
pass=0; fail=0
ok(){ echo "  PASS $1"; pass=$((pass+1)); }
no(){ echo "  FAIL $1"; fail=$((fail+1)); }
check(){ if eval "$2"; then ok "$1"; else no "$1  [$2]"; fi; }

echo "== I0. the image itself advertises nothing =="
check "no stock avahi service files"  '[ -z "$(ls /etc/avahi/services/*.service 2>/dev/null)" ]'

echo "== I1. create a REAL wireguard interface =="
mkdir -p /var/run/wireguard /run/wireguard
if ip link add wg0 type wireguard 2>/dev/null; then
  echo "  (kernel wireguard)"
else
  echo "  (kernel module unavailable, falling back to userspace wireguard-go)"
  WG_PROCESS_FOREGROUND=1 wireguard-go wg0 >/tmp/wg.log 2>&1 &
  for i in $(seq 1 25); do ip link show wg0 >/dev/null 2>&1 && break; sleep 0.2; done
fi
check "wg0 exists" 'ip link show wg0 >/dev/null 2>&1'
[ -e /sys/class/net/wg0 ] || { echo "cannot continue without wg0"; cat /tmp/wg.log 2>/dev/null | head; exit 1; }

flags=$(ip -o link show wg0 | sed -n 's/.*<\([^>]*\)>.*/\1/p')
echo "  wg0 flags: <$flags>"
check "wg0 is POINTOPOINT"            '[[ "$flags" == *POINTOPOINT* ]]'
check "wg0 is NOARP"                  '[[ "$flags" == *NOARP* ]]'
check "wg0 has NO multicast flag"     '[[ "$flags" != *MULTICAST* ]]'

ip addr add 172.27.66.1/24 dev wg0 && ip link set wg0 up
sleep 0.3

echo "== I2. the multicast flag can be turned on (what the mdns service does) =="
check "ip link set multicast on works" 'ip link set dev wg0 multicast on'
flags2=$(ip -o link show wg0 | sed -n 's/.*<\([^>]*\)>.*/\1/p')
echo "  wg0 flags now: <$flags2>"
check "MULTICAST now present"          '[[ "$flags2" == *MULTICAST* ]]'

echo "== I3. CONTROL: avahi REJECTS wg0 without allow-point-to-point =="
ip link set dev wg0 multicast off
sed 's/^allow-point-to-point=yes/allow-point-to-point=no/' /etc/avahi/avahi-daemon.conf > /tmp/ap-no.conf
timeout 6 avahi-daemon --no-chroot --no-drop-root -f /tmp/ap-no.conf > /tmp/avahi-no.log 2>&1
check "avahi still starts"             'grep -q "Server startup complete" /tmp/avahi-no.log'
check "but SILENTLY SKIPS wg0"         '! grep -q "New relevant interface wg0" /tmp/avahi-no.log'
check "and never joins the group"      '! grep -q "Joining mDNS multicast group on interface wg0" /tmp/avahi-no.log'
echo "  --- avahi (allow-point-to-point=no) ---"; sed -n 1,12p /tmp/avahi-no.log | sed 's/^/  | /'

echo "== I4. avahi ACCEPTS wg0 with allow-point-to-point=yes and publishes =="
mkdir -p /etc/avahi/services
cat > /etc/avahi/services/test.service <<'X'
<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="no">Living Room TV</name>
  <service>
    <type>_googlecast._tcp</type>
    <port>8009</port>
    <txt-record>id=0123456789abcdef0123456789abcdef</txt-record>
    <txt-record>fn=Living Room TV</txt-record>
  </service>
</service-group>
X
ip link set dev wg0 multicast on
timeout 8 avahi-daemon --no-chroot --no-drop-root -f /etc/avahi/avahi-daemon.conf > /tmp/avahi-yes.log 2>&1
echo "  --- avahi (allow-point-to-point=yes) ---"; sed -n 1,20p /tmp/avahi-yes.log | sed 's/^/  | /'
check "accepts wg0 as relevant"        'grep -q "New relevant interface wg0.IPv4" /tmp/avahi-yes.log'
check "joins mDNS group on wg0"        'grep -q "Joining mDNS multicast group on interface wg0.IPv4" /tmp/avahi-yes.log'
check "registers A record 172.27.66.1" 'grep -q "Registering new address record for 172.27.66.1 on wg0" /tmp/avahi-yes.log'
check "publishes the cast service"     'grep -q "Service \"Living Room TV\" (/etc/avahi/services/test.service) successfully established" /tmp/avahi-yes.log'
check "ignores the docker bridge eth0" '! grep -q "New relevant interface eth0" /tmp/avahi-yes.log'

echo "== I5. tunnel→LAN relay actually moves bytes over the wg0 address =="
# stand-in for the Chromecast, on a port the relay will dial
socat TCP-LISTEN:19009,bind=127.0.0.1,fork,reuseaddr EXEC:'/bin/cat' >/dev/null 2>&1 &
sleep 0.5
socat TCP-LISTEN:18009,bind=172.27.66.1,fork,reuseaddr TCP:127.0.0.1:19009 >/dev/null 2>&1 &
sleep 0.5
reply=$(echo "CAST-HELLO" | timeout 5 socat - TCP:172.27.66.1:18009 2>/dev/null)
echo "  relay echoed: '$reply'"
check "bytes survive the relay"        '[[ "$reply" == "CAST-HELLO" ]]'
check "listener is bound to wg0 addr"  'ss -ltn 2>/dev/null | grep -q "172.27.66.1:18009"'
check "listener NOT on 0.0.0.0"        '! ss -ltn 2>/dev/null | grep -qE "0\.0\.0\.0:18009"'

echo "== I6. the REAL mdns service, end to end =="
pkill avahi-daemon 2>/dev/null; sleep 0.5
# put back a stale file to prove the service retracts it
mkdir -p /etc/avahi/services; touch /etc/avahi/services/stale.service
cat > /tmp/opts.json <<'X'
{"lan_expose":[{"name":"Woonkamer TV","host":"127.0.0.1","ports":["8009"],"mdns_type":"_googlecast._tcp"}]}
X
timeout 8 bash -c '
  bashio::log.info(){ echo "[info] $*"; }
  bashio::log.warning(){ echo "[warn] $*"; }
  bashio::addon.config(){ cat /tmp/opts.json; }
  source /etc/services.d/mdns/run
' > /tmp/real.log 2>&1
echo "  --- real mdns service ---"; sed -n 1,18p /tmp/real.log | sed 's/^/  | /'
check "removed the stale service file" '! ls /etc/avahi/services/stale.service >/dev/null 2>&1'
check "enabled multicast on wg0"       'grep -q "enabled the multicast flag on wg0" /tmp/real.log'
check "advertises the configured TV"   'grep -q "advertising .Woonkamer TV. as _googlecast._tcp at 172.27.66.1:8009" /tmp/real.log'
check "avahi took wg0"                 'grep -q "New relevant interface wg0.IPv4" /tmp/real.log'
check "cast service established"       'grep -q "Service \"Woonkamer TV\" .* successfully established" /tmp/real.log'
check "no phantom ssh advertisement"   '! grep -q "ssh.service" /tmp/real.log'

echo "== I7. device mode: avahi really publishes the DEVICE's A record =="
pkill avahi-daemon 2>/dev/null; sleep 0.5
cat > /tmp/opts2.json <<'X'
{"lan_expose":[{"name":"Woonkamer TV","host":"192.0.2.20","ports":["8008","8009"],
  "mdns_type":"_googlecast._tcp","mdns_port":8009,"mdns_address":"device"}]}
X
( bashio::log.info(){ echo "[info] $*"; }
  bashio::log.warning(){ echo "[warn] $*"; }
  bashio::addon.config(){ cat /tmp/opts2.json; }
  source /etc/services.d/mdns/run ) > /tmp/dev.log 2>&1 &
# Two waits are needed. The TEST-NET host is unroutable, so the eureka_info probe
# burns its full 3s timeout before avahi even starts; and avahi must then PROBE
# the static hostname for conflicts before it will answer for it, which happens
# AFTER "Server startup complete". Wait for the service to be established.
for _ in $(seq 1 25); do
  grep -q "successfully established" /tmp/dev.log 2>/dev/null && break
  sleep 1
done
sleep 1
echo "  --- generated service file ---"; sed -n 1,12p /etc/avahi/services/lan-expose-0.service | sed 's/^/  | /'
echo "  --- /etc/avahi/hosts ---"; sed 's/^/  | /' /etc/avahi/hosts
check "hosts maps device to slug"  'grep -q "^192.0.2.20 woonkamer-tv.local$" /etc/avahi/hosts'
check "SRV targets the device"     'grep -q "<host-name>woonkamer-tv.local</host-name>" /etc/avahi/services/lan-expose-0.service'

# Ask the running avahi for that A record over unicast mDNS. If it answers with
# 192.0.2.20 (c0 00 02 14) then /etc/avahi/hosts really is being published and
# clients will be sent straight to the device. The address is RFC 5737 TEST-NET-1
# so this test can never reach a real device on whatever LAN it runs on.
q=$(printf '\x00\x00\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x0cwoonkamer-tv\x05local\x00\x00\x01\x00\x01' \
    | timeout 4 socat -t 3 - UDP4:172.27.66.1:5353 2>/dev/null | xxd -p | tr -d "\n")
echo "  query response: ${q:-<none>}"
check "avahi answers the query"    '[ -n "$q" ]'
check "answer carries 192.0.2.20"   '[[ "$q" == *c0000214* ]]'
pkill avahi-daemon 2>/dev/null

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
