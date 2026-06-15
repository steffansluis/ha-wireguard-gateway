# Inherit the upstream PREBUILT WireGuard add-on image (per-arch, from build.yaml)
# and ADD ONLY socat + the relay service. Fast builds, upstream WG binaries.
# The CI workflow builds this per-arch and pushes to GHCR; HA then PULLS the image
# (config.yaml `image:`), so no build happens on the HA box.
# hadolint ignore=DL3006
ARG BUILD_FROM=ghcr.io/hassio-addons/wireguard/aarch64:0.13.0
FROM ${BUILD_FROM}

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# socat = the userspace relay. Upstream base is Alpine.
# hadolint ignore=DL3018
RUN apk add --no-cache socat

# Overlay our additions (the s6 `relay` service) onto the upstream rootfs.
COPY rootfs /

ARG BUILD_ARCH
ARG BUILD_DATE
ARG BUILD_REF
ARG BUILD_VERSION
LABEL \
  io.hass.name="WireGuard Gateway" \
  io.hass.description="WireGuard (drop-in) + LAN-to-tunnel TCP relay" \
  io.hass.arch="${BUILD_ARCH}" \
  io.hass.type="addon" \
  io.hass.version="${BUILD_VERSION}"
