# ==============================================================================
# Shared test harness: stubs the add-on runtime (bashio, ip, curl, socat) so the
# s6 service scripts can be sourced and inspected on a normal workstation.
# ==============================================================================
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPO
TESTROOT="$(mktemp -d "${TMPDIR:-/tmp}/wgw-test.XXXXXX")"
export TESTROOT
trap 'rm -rf "$TESTROOT"' EXIT
mkdir -p "$TESTROOT/etc/avahi/services" "$TESTROOT/bin"

pass=0; fail=0
ok()    { printf '  \033[32mPASS\033[0m %s\n' "$1"; pass=$((pass+1)); }
notok() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=$((fail+1)); }
check() { if eval "$2"; then ok "$1"; else notok "$1  [$2]"; fi; }
summary() { printf '\n%d passed, %d failed\n' "$pass" "$fail"; [[ $fail -eq 0 ]]; }

# --- stub binaries ------------------------------------------------------------
cat > "$TESTROOT/bin/avahi-daemon" <<'X'
#!/bin/bash
echo "STUB avahi-daemon $*"
X
cat > "$TESTROOT/bin/ip" <<'X'
#!/bin/bash
case "$*" in
  *"link show wg0"*)               [ -n "$FAKE_WG_UP" ] && exit 0 || exit 1 ;;
  *"addr show dev wg0"*)           echo "2: wg0    inet ${FAKE_WG_ADDR}/24 scope global wg0" ;;
  *"link set dev wg0 multicast on"*) [ -n "$FAKE_MC_FAIL" ] && exit 1 || exit 0 ;;
esac
X
cat > "$TESTROOT/bin/curl" <<'X'
#!/bin/bash
# Stands in for the device's /setup/eureka_info endpoint.
[ -n "$FAKE_EUREKA" ] && { printf '%s' "$FAKE_EUREKA"; exit 0; }
exit 22
X
cat > "$TESTROOT/bin/sleep" <<'X'
#!/bin/bash
[ "$1" = "infinity" ] && { echo "STUB sleep infinity"; exit 0; }
exit 0
X
cat > "$TESTROOT/bin/socat" <<'X'
#!/bin/bash
echo "$*" >> "$SOCAT_LOG"
exec /bin/sleep 300
X
chmod +x "$TESTROOT"/bin/*
export PATH="$TESTROOT/bin:$PATH"
export SOCAT_LOG="$TESTROOT/socat.log"

# --- stub bashio --------------------------------------------------------------
bashio::log.info()     { echo "[info] $*"; }
bashio::log.warning()  { echo "[warn] $*"; }
bashio::log.error()    { echo "[error] $*"; }
bashio::addon.config() { printf '%s' "$OPTIONS_JSON"; }

# Source the mdns service with its services dir redirected into $TESTROOT. Runs
# in a subshell so the script's final `exec` does not replace the test process.
run_mdns() {
  # bashio runs services with pipefail; without it a whole class of bug
  # (a failing pipeline whose `|| fallback` appends a second line) is invisible.
  ( set +e; set -o pipefail
    source <(sed -e "s#^declare services_dir=.*#declare services_dir='$TESTROOT/etc/avahi/services'#" \
                 -e "s#^declare hosts_file=.*#declare hosts_file='$TESTROOT/etc/avahi/hosts'#" \
      "$REPO/wireguard-gateway/rootfs/etc/services.d/mdns/run")
  )
}

# lan-relay ends in `wait`, so run it under timeout in a child shell.
run_relay() {
  : > "$SOCAT_LOG"
  OPTIONS_JSON="$OPTIONS_JSON" FAKE_WG_UP="$FAKE_WG_UP" FAKE_WG_ADDR="$FAKE_WG_ADDR" \
  SOCAT_LOG="$SOCAT_LOG" PATH="$PATH" REPO="$REPO" \
  timeout 3 bash -c '
    set -o pipefail
    bashio::log.info(){ echo "[info] $*"; }
    bashio::log.warning(){ echo "[warn] $*"; }
    bashio::addon.config(){ printf "%s" "$OPTIONS_JSON"; }
    source "$REPO/wireguard-gateway/rootfs/etc/services.d/lan-relay/run"
  ' 2>&1
}

svc()  { cat "$TESTROOT"/etc/avahi/services/*.service 2>/dev/null; }
nsvc() { ls "$TESTROOT"/etc/avahi/services/*.service 2>/dev/null | wc -l; }
sl()   { cat "$SOCAT_LOG" 2>/dev/null; }
