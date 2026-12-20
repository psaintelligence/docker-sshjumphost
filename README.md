# Docker SSH JumpHost

[![Container Build & Publish](https://github.com/psaintelligence/docker-sshjumphost/actions/workflows/docker-publish.yml/badge.svg)](https://github.com/psaintelligence/docker-sshjumphost/actions/workflows/docker-publish.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://github.com/psaintelligence/docker-sshjumphost/blob/main/LICENSE)

Maintained by **[PSA Intelligence](https://github.com/psaintelligence)**.

Containerized OpenSSH bastion / jump host supporting SSH public-key and User-CA certificate authentication, with password authentication disabled and no login shell by default.

## Features

- Minimal digest-pinned `debian:trixie-slim` base with `openssh-server`, `openssh-client`, `iproute2`, `iputils-ping`, and `netcat-openbsd`.
- Supports both standard `authorized_keys` and OpenSSH `TrustedUserCAKeys` certificate-based authentication.
- Defaults the jump user's login shell to `/bin/dd` so port forwarding (`-J`, `-L`, `-D`) works without granting shell access; opt into a shell via `SSH_SHELL=/bin/sh` or `/bin/bash`.
- Clean `exec /usr/sbin/sshd` handoff so PID 1 receives signals directly.
- Intentionally runs as `root` on startup to provision the configured jump user, manage host keys in `/data/hostkeys`, and bind TCP port `22`.

## Quick Start

**GitHub Container Registry (Primary):** `ghcr.io/psaintelligence/sshjumphost:latest`
**Docker Hub (Secondary Mirror):** `psaintelligence/sshjumphost:latest`

| Registry | Package Page | Pull Command |
| --- | --- | --- |
| **GitHub Container Registry (Primary)** | https://github.com/psaintelligence/docker-sshjumphost/pkgs/container/sshjumphost | `docker pull ghcr.io/psaintelligence/sshjumphost:latest` |
| **Docker Hub (Secondary)** | https://hub.docker.com/r/psaintelligence/sshjumphost | `docker pull psaintelligence/sshjumphost:latest` |

```bash
docker run -d \
  --name sshjumphost \
  -p 22222:22/tcp \
  -v sshjumphost_hostkeys:/data/hostkeys \
  -e SSH_USERNAME=jumpuser \
  -e SSH_AUTHORIZED_KEYS="$(cat ~/.ssh/id_ed25519.pub)" \
  --restart unless-stopped \
  ghcr.io/psaintelligence/sshjumphost:latest

# Use as a SOCKS proxy or ProxyJump (-J)
ssh -D 1080 -p 22222 jumpuser@127.0.0.1
```

### Docker Compose

See [`examples/docker-compose.yml`](examples/docker-compose.yml) for a full two-container external/internal jump host setup (`ssh -J 127.0.0.1:22222 internalhost01`).

## Configuration

| Environment Variable | Default | Description |
| --- | --- | --- |
| `SSH_USERNAME` | `sshjumphost` | Login username (alphanumeric, lowercase, max 32 chars) |
| `SSH_AUTHORIZED_KEYS` | `/data/userkeys/authorized_keys` | Public key string(s) or path to a mounted `authorized_keys` file |
| `SSH_SHELL` | `/bin/dd` | Optional login shell path (e.g. `/bin/ash`, `/bin/sh`, `/bin/bash`) |
| `SSHD_TRUSTED_USER_CA_KEYS` | `/data/cakeys/trusted_keys` | User-CA public key string or path to a mounted CA key file |
| `SSHD_PUBKEY_AUTHENTICATION` | `yes` | Enable/disable `PubkeyAuthentication` (`yes` \| `no`) |
| `SSHD_GATEWAY_PORTS` | `no` | Allow remote hosts to connect to forwarded ports (`yes` \| `no`) |
| `SSHD_PERMIT_TUNNEL` | `no` | Allow `tun(4)` device forwarding (`yes` \| `no`) |
| `SSHD_X11_FORWARDING` | `no` | Allow X11 forwarding (`yes` \| `no`) |
| `SSHD_ALLOW_TCP_FORWARDING` | `yes` | Allow TCP forwarding (`yes` \| `no`) |
| `SSHD_ALLOW_AGENT_FORWARDING` | `yes` | Allow ssh-agent forwarding (`yes` \| `no`) |
| `SSHD_PERMIT_ROOT_LOGIN` | `no` | Allow root login (`yes` \| `no`) |
| `SSHD_LISTEN_ADDRESS` | `0.0.0.0` | IPv4 listen address |
| `SSHD_LISTEN_PORT` | `22` | TCP port `sshd` listens on |
| `SSHD_LOGLEVEL` | `INFO` | OpenSSH `LogLevel` |

### Volumes

- `/data/hostkeys` — mount a persistent volume so generated SSH host keys remain stable across container restarts.
- `/data/userkeys/authorized_keys` — optional read-only mount for user public keys.
- `/data/cakeys/trusted_keys` & `/data/cakeys/authorized_principals` — optional mounts for SSH User-CA authentication.

## Security & Verification

All `v*` release images are scanned with Trivy, signed with keyless Sigstore Cosign (GitHub Actions OIDC), and published with GitHub Artifact Attestations (SLSA provenance and CycloneDX SBOM) on GHCR.

```bash
# Verify GitHub SLSA build provenance (GHCR)
gh attestation verify oci://ghcr.io/psaintelligence/sshjumphost:latest \
  --owner psaintelligence

# Verify GitHub CycloneDX SBOM attestation (GHCR)
gh attestation verify oci://ghcr.io/psaintelligence/sshjumphost:latest \
  --owner psaintelligence \
  --predicate-type https://cyclonedx.org/bom

# Verify Sigstore Cosign keyless signature (GHCR or Docker Hub)
cosign verify ghcr.io/psaintelligence/sshjumphost:latest \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github\.com/psaintelligence/github-workflows-public/\.github/workflows/container-publish\.yml@'
```

## Building from Source & Local Testing

| Build `ARG` | Default | Description |
| --- | --- | --- |
| `COMMIT_REF` | `unknown` | OCI `org.opencontainers.image.version` label & `/etc/motd` |
| `COMMIT_HASH` | `unknown` | OCI `org.opencontainers.image.revision` label & `/etc/motd` |
| `BUILD_DATE` | `unknown` | OCI `org.opencontainers.image.created` label |

```bash
make build  # Build local image with Git/date OCI labels
make lint   # Run Hadolint, ShellCheck, compose, and README checks
make test   # Run container smoke & live SSH authentication tests (./tests/run.sh)
make scan   # Run Trivy vulnerability scan (HIGH,CRITICAL)
make check  # Run lint, test, and scan
```

Or run directly:

```bash
docker build -t ghcr.io/psaintelligence/sshjumphost:local .

# Run container smoke & live SSH authentication tests
./tests/run.sh
```

## Credits & License

- Originally forked from [binlab/docker-bastion](https://github.com/binlab/docker-bastion) and rewritten for OpenSSH bastion workflows.
- Container repository: [psaintelligence/docker-sshjumphost](https://github.com/psaintelligence/docker-sshjumphost)
- License: MIT License — see [LICENSE](LICENSE).
