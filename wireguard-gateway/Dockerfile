# Inherit the upstream PREBUILT WireGuard add-on image (per-arch, from build.yaml)
# and ADD ONLY socat + avahi and the three added services (relay, lan-relay,
# mdns). Fast builds, upstream WG binaries.
# The CI workflow builds this per-arch and pushes to GHCR; HA then PULLS the image
# (config.yaml `image:`), so no build happens on the HA box.
# hadolint ignore=DL3006
ARG BUILD_FROM=ghcr.io/hassio-addons/wireguard/aarch64:0.13.0
FROM ${BUILD_FROM}

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# socat = the userspace relays (LAN→tunnel and tunnel→LAN).
# avahi  = the mDNS responder that advertises exposed LAN devices on wg0.
# Upstream base is Alpine.
# hadolint ignore=DL3018
RUN apk add --no-cache socat avahi \
    \
    # The avahi package ships ssh/sftp-ssh service files. This container runs
    # neither, and its only mDNS audience is the tunnel — drop them so we never
    # advertise a phantom SSH server to WireGuard clients. (The mdns service also
    # clears this directory at runtime; this keeps the image itself honest.)
    && rm -f /etc/avahi/services/*.service

# Overlay our additions (the s6 `relay` service) onto the upstream rootfs.
COPY rootfs /

ARG BUILD_ARCH
ARG BUILD_DATE
ARG BUILD_REF
ARG BUILD_VERSION
LABEL \
  io.hass.name="WireGuard Gateway" \
  io.hass.description="WireGuard (drop-in) + two-way TCP relays and mDNS for LAN devices" \
  io.hass.arch="${BUILD_ARCH}" \
  io.hass.type="addon" \
  io.hass.version="${BUILD_VERSION}"
