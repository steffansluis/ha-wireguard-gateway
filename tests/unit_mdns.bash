#!/bin/bash
# Unit tests for rootfs/etc/services.d/mdns/run — the avahi service files it
# generates from a given add-on options JSON.
set -u
cd "$(dirname "$0")"
source ./harness.bash
DTD=${AVAHI_DTD:-/usr/share/avahi/avahi-service.dtd}
[[ -r "$DTD" ]] || echo "note: $DTD not found; XML will not be DTD-validated"
dtd_ok() {
  [[ -r "$DTD" ]] || return 0
  xmllint --noout --dtdvalid "$DTD" "$TESTROOT"/etc/avahi/services/*.service 2>/dev/null
}
export FAKE_WG_UP=1 FAKE_WG_ADDR=172.27.66.1

echo "== 1. empty lan_expose: idle, publish nothing =="
OPTIONS_JSON='{"relay_target":"10.0.0.1:443","lan_expose":[]}'
out=$(run_mdns)
check "idles instead of exiting"      '[[ "$out" == *"STUB sleep infinity"* ]]'
check "no service files"              '[[ $(nsvc) -eq 0 ]]'
check "does not start avahi"          '[[ "$out" != *"STUB avahi-daemon"* ]]'

echo "== 2. chromecast, device unreachable: fallback TXT =="
OPTIONS_JSON='{"lan_expose":[{"name":"Living Room TV","host":"192.168.1.50","ports":[8008,8009],"mdns_type":"_googlecast._tcp","mdns_port":8009}]}'
unset FAKE_EUREKA; out=$(run_mdns)
check "one service file"              '[[ $(nsvc) -eq 1 ]]'
check "starts avahi"                  '[[ "$out" == *"STUB avahi-daemon"* ]]'
check "type is _googlecast._tcp"      'svc | grep -q "<type>_googlecast._tcp</type>"'
check "port 8009"                     'svc | grep -q "<port>8009</port>"'
check "no <host-name> (points at us)" '! svc | grep -q "host-name"'
check "fn falls back to config name"  'svc | grep -q "fn=Living Room TV"'
check "md falls back to Chromecast"   'svc | grep -q "md=Chromecast"'
check "id is 32 hex chars"            'svc | grep -qE "<txt-record>id=[0-9a-f]{32}</txt-record>"'
id1=$(svc | grep -oE 'id=[0-9a-f]{32}')
run_mdns >/dev/null; id2=$(svc | grep -oE 'id=[0-9a-f]{32}')
check "fallback id is stable"         '[[ "$id1" == "$id2" ]]'
check "DTD-valid"                     'dtd_ok'

echo "== 3. chromecast, device answers eureka_info =="
export FAKE_EUREKA='{"name":"Woonkamer","model_name":"Chromecast Ultra","ssdp_udn":"ab12cd34-ef56-7890-ab12-cd34ef567890"}'
out=$(run_mdns)
check "fn from device"                'svc | grep -q "fn=Woonkamer"'
check "md from device"                'svc | grep -q "md=Chromecast Ultra"'
check "id = udn with dashes stripped" 'svc | grep -q "id=ab12cd34ef567890ab12cd34ef567890"'
check "DTD-valid"                     'dtd_ok'
unset FAKE_EUREKA

echo "== 4. entry without mdns_type: relayed, not advertised =="
OPTIONS_JSON='{"lan_expose":[{"name":"NAS","host":"192.168.1.9","ports":[5000]}]}'
out=$(run_mdns)
check "no service file"               '[[ $(nsvc) -eq 0 ]]'
check "logs that it is not advertised" '[[ "$out" == *"not advertised"* ]]'
check "still starts avahi"            '[[ "$out" == *"STUB avahi-daemon"* ]]'

echo "== 5. mdns_port defaults to first relayed port =="
OPTIONS_JSON='{"lan_expose":[{"name":"Printer","host":"192.168.1.7","ports":[631,9100],"mdns_type":"_ipp._tcp"}]}'
run_mdns >/dev/null
check "port defaults to 631"          'svc | grep -q "<port>631</port>"'
check "non-cast type gets no cast TXT" '! svc | grep -q "ca=4101"'
check "DTD-valid"                     'dtd_ok'

echo "== 6. stale service files are removed =="
OPTIONS_JSON='{"lan_expose":[]}'
touch "$TESTROOT/etc/avahi/services/stale.service"
run_mdns >/dev/null
check "stale file removed on restart" '[[ $(nsvc) -eq 0 ]]'

echo "== 7. XML injection via device/config names is escaped =="
OPTIONS_JSON='{"lan_expose":[{"name":"TV & <Sound> \"x\"","host":"192.168.1.50","ports":[8009],"mdns_type":"_googlecast._tcp"}]}'
export FAKE_EUREKA='{"name":"Evil</name></service-group><x>","model_name":"M&M","ssdp_udn":"1-2"}'
run_mdns >/dev/null
check "config name escaped"           'svc | grep -q "TV &amp; &lt;Sound&gt;"'
check "device name escaped"           'svc | grep -q "Evil&lt;/name&gt;"'
check "no injected element"           '! svc | grep -q "<x>"'
check "still DTD-valid"               'dtd_ok'
unset FAKE_EUREKA

echo "== 8. multiple devices =="
OPTIONS_JSON='{"lan_expose":[{"name":"A","host":"192.168.1.50","ports":[8009],"mdns_type":"_googlecast._tcp"},{"name":"B","host":"192.168.1.51","ports":[8009],"mdns_type":"_googlecast._tcp"}]}'
run_mdns >/dev/null
check "two service files"             '[[ $(nsvc) -eq 2 ]]'
check "distinct ids per device"       '[[ $(svc | grep -oE "id=[0-9a-f]{32}" | sort -u | wc -l) -eq 2 ]]'

echo "== 9. multicast flag failure is non-fatal =="
OPTIONS_JSON='{"lan_expose":[{"name":"A","host":"192.168.1.50","ports":[8009],"mdns_type":"_googlecast._tcp"}]}'
FAKE_MC_FAIL=1 out=$(FAKE_MC_FAIL=1 run_mdns)
check "warns"                         '[[ "$out" == *"could not set the multicast flag"* ]]'
check "still starts avahi"            '[[ "$out" == *"STUB avahi-daemon"* ]]'

echo "== 10. mdns_address: device — advertise the device's own address =="
OPTIONS_JSON='{"lan_expose":[{"name":"Woonkamer TV","host":"192.168.178.20","ports":["8008","8009"],"mdns_type":"_googlecast._tcp","mdns_port":8009,"mdns_address":"device"}]}'
out=$(run_mdns)
check "SRV points at the device host" 'svc | grep -q "<host-name>woonkamer-tv.local</host-name>"'
check "port is the device port"       'svc | grep -q "<port>8009</port>"'
check "publishes an A record for it"  'grep -q "^192.168.178.20 woonkamer-tv.local$" "$TESTROOT/etc/avahi/hosts"'
check "log names device + mode"       '[[ "$out" == *"at 192.168.178.20 (woonkamer-tv.local):8009 [device]"* ]]'
check "DTD-valid with host-name"      'dtd_ok'

echo "== 11. gateway mode is unchanged and stays the default =="
OPTIONS_JSON='{"lan_expose":[{"name":"Woonkamer TV","host":"192.168.178.20","ports":["8008","8009"],"mdns_type":"_googlecast._tcp","mdns_port":8009}]}'
out=$(run_mdns)
check "no host-name element"          '! svc | grep -q "host-name"'
check "hosts file left empty"         '[[ ! -s "$TESTROOT/etc/avahi/hosts" ]]'
check "log says gateway"              '[[ "$out" == *"[gateway]"* ]]'

echo "== 12. port mapping follows the advertised address =="
OPTIONS_JSON='{"lan_expose":[{"name":"TV","host":"192.168.178.20","ports":["9009:8009"],"mdns_type":"_googlecast._tcp","mdns_address":"device"}]}'
run_mdns >/dev/null
check "device mode advertises 8009"   'svc | grep -q "<port>8009</port>"'
OPTIONS_JSON='{"lan_expose":[{"name":"TV","host":"192.168.178.20","ports":["9009:8009"],"mdns_type":"_googlecast._tcp"}]}'
run_mdns >/dev/null
check "gateway mode advertises 9009"  'svc | grep -q "<port>9009</port>"'

echo "== 13. stale /etc/avahi/hosts entries are cleared =="
OPTIONS_JSON='{"lan_expose":[]}'
echo "10.0.0.9 ghost.local" > "$TESTROOT/etc/avahi/hosts"
run_mdns >/dev/null
check "hosts file emptied"            '[[ ! -s "$TESTROOT/etc/avahi/hosts" ]]'

summary
