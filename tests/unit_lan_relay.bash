#!/bin/bash
# Unit tests for rootfs/etc/services.d/lan-relay/run — which socat listeners it
# decides to create, and that it never binds anything but the wg0 address.
set -u
cd "$(dirname "$0")"
source ./harness.bash
export FAKE_WG_UP=1 FAKE_WG_ADDR=172.27.66.1

echo "== R1. empty lan_expose: idle, no listeners =="
OPTIONS_JSON='{"lan_expose":[]}'; out=$(run_relay)
check "idles"                     '[[ "$out" == *"STUB sleep infinity"* ]]'
check "no socat"                  '[[ -z "$(sl)" ]]'

echo "== R2. one device, two ports =="
OPTIONS_JSON='{"lan_expose":[{"name":"TV","host":"192.168.1.50","ports":[8008,8009],"mdns_type":"_googlecast._tcp"}]}'
out=$(run_relay)
check "two listeners"             '[[ $(sl | wc -l) -eq 2 ]]'
check "8008 → device 8008"        'sl | grep -q "TCP-LISTEN:8008,bind=172.27.66.1,fork,reuseaddr TCP:192.168.1.50:8008"'
check "8009 → device 8009"        'sl | grep -q "TCP-LISTEN:8009,bind=172.27.66.1,fork,reuseaddr TCP:192.168.1.50:8009"'
check "never binds 0.0.0.0"       '! sl | grep -q "bind=0.0.0.0"'
check "always binds wg0 addr"     '[[ $(sl | grep -c "bind=172.27.66.1") -eq 2 ]]'

echo "== R3. listen:device mapping =="
OPTIONS_JSON='{"lan_expose":[{"name":"TV2","host":"192.168.1.51","ports":["9009:8009"]}]}'
out=$(run_relay)
check "listens 9009, targets 8009" 'sl | grep -q "TCP-LISTEN:9009,bind=172.27.66.1,fork,reuseaddr TCP:192.168.1.51:8009"'

echo "== R4. two devices colliding on one port =="
OPTIONS_JSON='{"lan_expose":[{"name":"TV-A","host":"192.168.1.50","ports":[8009]},{"name":"TV-B","host":"192.168.1.51","ports":[8009]}]}'
out=$(run_relay)
check "only one listener"         '[[ $(sl | wc -l) -eq 1 ]]'
check "first device wins"         'sl | grep -q "TCP:192.168.1.50:8009"'
check "warns about the collision" '[[ "$out" == *"already relayed"* ]]'
check "suggests a mapping"        '[[ "$out" == *"listen:device"* ]]'

echo "== R5. two devices, explicit distinct listen ports =="
OPTIONS_JSON='{"lan_expose":[{"name":"TV-A","host":"192.168.1.50","ports":[8009]},{"name":"TV-B","host":"192.168.1.51","ports":["18009:8009"]}]}'
out=$(run_relay)
check "both listeners created"    '[[ $(sl | wc -l) -eq 2 ]]'
check "A on 8009"                 'sl | grep -q "TCP-LISTEN:8009,.* TCP:192.168.1.50:8009"'
check "B on 18009"                'sl | grep -q "TCP-LISTEN:18009,.* TCP:192.168.1.51:8009"'

echo "== R6. malformed input is rejected, not passed to socat =="
OPTIONS_JSON='{"lan_expose":[{"name":"Bad","host":"192.168.1.9","ports":["80; rm -rf /","abc",8080]}]}'
out=$(run_relay)
check "only the valid port"       '[[ $(sl | wc -l) -eq 1 ]]'
check "8080 relayed"              'sl | grep -q "TCP-LISTEN:8080,"'
check "warns on invalid mapping"  '[[ "$out" == *"invalid port mapping"* ]]'

echo "== R7. entry without host is skipped =="
OPTIONS_JSON='{"lan_expose":[{"name":"NoHost","ports":[8009]}]}'
out=$(run_relay)
check "no listener"               '[[ -z "$(sl)" ]]'
check "warns"                     '[[ "$out" == *"no host"* ]]'
check "idles rather than exiting" '[[ "$out" == *"STUB sleep infinity"* ]]'

summary
