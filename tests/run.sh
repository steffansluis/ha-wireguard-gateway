#!/bin/bash
# ==============================================================================
# Test entry point.
#
#   ./tests/run.sh          unit suites, plus integration if the host can run it
#   ./tests/run.sh unit     unit suites only
#
# The unit suites stub the add-on runtime and need only bash + jq (+ xmllint and
# avahi's DTD for XML validation, skipped if absent).
#
# The integration suite needs more, because it creates a REAL WireGuard
# interface: a container engine running as root (rootless cannot create TUN/wg
# devices) and the wireguard kernel module, falling back to the image's bundled
# userspace wireguard-go. It is skipped, not failed, when those are unavailable.
# ==============================================================================
set -u
cd "$(dirname "$0")"
REPO="$(cd .. && pwd)"
BASE_IMAGE="${BASE_IMAGE:-ghcr.io/hassio-addons/wireguard/amd64:0.13.0}"
IMAGE="${IMAGE:-wgw-test:local}"
rc=0

echo "### unit: mdns"
./unit_mdns.bash || rc=1
echo
echo "### unit: lan-relay"
./unit_lan_relay.bash || rc=1
echo
echo "### unit: diagnostics"
./unit_diagnostics.bash || rc=1

[[ "${1:-}" == "unit" ]] && exit "$rc"

echo
echo "### integration"
engine=""
for e in podman docker; do command -v "$e" >/dev/null 2>&1 && { engine="$e"; break; }; done
if [[ -z "$engine" ]]; then
    echo "  SKIP  no podman or docker on PATH"
    exit "$rc"
fi

sudo -n true 2>/dev/null || { echo "  SKIP  needs passwordless sudo (rootless cannot create wg/TUN devices)"; exit "$rc"; }
sudo -n modprobe wireguard 2>/dev/null  # best effort; wireguard-go is the fallback

echo "  building $IMAGE from $BASE_IMAGE ..."
if ! "$engine" build -q --build-arg "BUILD_FROM=$BASE_IMAGE" -t "$IMAGE" "$REPO/wireguard-gateway" >/dev/null; then
    echo "  SKIP  image build failed (no network for the base image?)"
    exit "$rc"
fi
# Rootless builds land in the user's store; the test must run as root.
if [[ "$engine" == "podman" ]]; then
    "$engine" save "$IMAGE" 2>/dev/null | sudo -n "$engine" load >/dev/null 2>&1
fi

# Passed in base64 rather than bind-mounted: SELinux blocks the root container
# from reading a file out of an unlabelled user directory.
b64=$(base64 -w0 integration.sh)
sudo -n "$engine" run --rm --cap-add NET_ADMIN --device /dev/net/tun \
    --entrypoint /bin/bash "$IMAGE" \
    -c "echo '$b64' | base64 -d > /t.sh && bash /t.sh" || rc=1

exit "$rc"
