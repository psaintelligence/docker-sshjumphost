# syntax=docker/dockerfile:1

# https://hub.docker.com/_/debian/tags
FROM docker.io/library/debian:trixie-slim@sha256:353279db7fe205451ab3aaf24621c31ce51c344b72fc8a1e9e8003dc03833747

ENV DATA_PATH="/data"

# Install OpenSSH server/client and networking tools
# hadolint ignore=DL3008
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean && \
    export DEBIAN_FRONTEND=noninteractive && \
    apt-get update && \
    apt-get upgrade -y --no-install-recommends && \
    apt-get install -y --no-install-recommends \
        adduser \
        iproute2 \
        iputils-ping \
        netcat-openbsd \
        openssh-client \
        openssh-server && \
    ln -sf /bin/dash /bin/ash && \
    rm -f /etc/ssh/ssh_host_* && \
    mkdir -p /run/sshd "${DATA_PATH}/cakeys" "${DATA_PATH}/hostkeys" "${DATA_PATH}/userkeys" && \
    chown root:root /run/sshd && \
    apt-get autoremove -y && \
    rm -rf /var/lib/apt/lists/*

COPY --chmod=0755 sshjumphost /usr/sbin/sshjumphost

# Build metadata for MOTD and OCI labels (placed late to preserve layer cache)
ARG COMMIT_REF="unknown"
ARG COMMIT_HASH="unknown"
ARG BUILD_DATE="unknown"

RUN printf '# \n# sshjumphost\n# version: %s (%s)\n# documentation: https://github.com/psaintelligence/docker-sshjumphost\n# \n# NB: set the SSH_SHELL environment variable to enable a login-shell at the sshjumphost.\n# \n' \
        "${COMMIT_REF}" "${COMMIT_HASH}" > /etc/motd

LABEL org.opencontainers.image.title="Docker SSH JumpHost" \
      org.opencontainers.image.description="Containerized OpenSSH bastion / jump host supporting SSH key and User-CA authentication" \
      org.opencontainers.image.authors="Nicholas de Jong <ndejong@psaintelligence.com>" \
      org.opencontainers.image.vendor="PSA Intelligence" \
      org.opencontainers.image.source="https://github.com/psaintelligence/docker-sshjumphost" \
      org.opencontainers.image.url="https://github.com/psaintelligence/docker-sshjumphost" \
      org.opencontainers.image.documentation="https://github.com/psaintelligence/docker-sshjumphost#readme" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.version="${COMMIT_REF}" \
      org.opencontainers.image.revision="${COMMIT_HASH}" \
      org.opencontainers.image.created="${BUILD_DATE}"

EXPOSE 22
VOLUME /data/hostkeys

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["sh", "-c", "nc -z 127.0.0.1 \"${SSHD_LISTEN_PORT:-22}\""]

ENTRYPOINT ["/usr/sbin/sshjumphost"]
