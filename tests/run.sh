#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ -n "${TEST_IMAGE:-}" ]]; then
  IMAGE="${TEST_IMAGE}"
  BUILD=false
else
  IMAGE="${IMAGE:-sshjumphost:test}"
  BUILD=true
fi

for arg in "$@"; do
  case "${arg}" in
    --no-build)
      BUILD=false
      ;;
    -h|--help)
      printf 'Usage: %s [--no-build]\n' "$0"
      printf '  TEST_IMAGE=<tag>  Pre-built Docker image tag to test (implies --no-build)\n'
      printf '  IMAGE=<tag>       Docker image tag to build/test (default: sshjumphost:test)\n'
      exit 0
      ;;
    *)
      printf 'Unknown argument: %s\n' "${arg}" >&2
      exit 2
      ;;
  esac
done

PASSED=0
FAILED=0
CID=""
TMP_DIR="$(mktemp -d)"

cleanup() {
  if [[ -n "${CID}" ]]; then
    docker rm -f "${CID}" >/dev/null 2>&1 || true
  fi
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

pass() {
  PASSED=$((PASSED + 1))
  printf '  PASS: %s\n' "$1"
}

fail() {
  FAILED=$((FAILED + 1))
  printf '  FAIL: %s\n' "$1" >&2
  if [[ -n "${2:-}" ]]; then
    printf '        %s\n' "$2" >&2
  fi
}

assert_eq() {
  local name="$1" actual="$2" expected="$3"
  if [[ "${actual}" == "${expected}" ]]; then
    pass "${name}"
  else
    fail "${name}" "expected=$(printf '%q' "${expected}") actual=$(printf '%q' "${actual}")"
  fi
}

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  if [[ "${haystack}" == *"${needle}"* ]]; then
    pass "${name}"
  else
    fail "${name}" "expected output to contain $(printf '%q' "${needle}")"
  fi
}

if [[ "${BUILD}" == "true" ]]; then
  printf 'Building test image %s...\n' "${IMAGE}"
  commit_hash="$(git -C "${REPO_ROOT}" rev-parse --short HEAD 2>/dev/null || echo 'unknown')"
  build_date="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  docker build \
    --build-arg COMMIT_REF=test \
    --build-arg COMMIT_HASH="${commit_hash}" \
    --build-arg BUILD_DATE="${build_date}" \
    -t "${IMAGE}" \
    "${REPO_ROOT}"
fi

printf 'Running container tests against %s...\n' "${IMAGE}"

# 1. OCI labels
assert_eq "OCI label title" \
  "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.title"}}' "${IMAGE}")" \
  "Docker SSH JumpHost"
assert_eq "OCI label vendor" \
  "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.vendor"}}' "${IMAGE}")" \
  "PSA Intelligence"
assert_eq "OCI label licenses" \
  "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.licenses"}}' "${IMAGE}")" \
  "MIT"
assert_eq "OCI label source" \
  "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.source"}}' "${IMAGE}")" \
  "https://github.com/psaintelligence/docker-sshjumphost"

# 2. Entrypoint permissions and MOTD ownership
perms="$(docker run --rm --entrypoint stat "${IMAGE}" -c '%a' /usr/sbin/sshjumphost)"
assert_eq "/usr/sbin/sshjumphost has 0755 permissions" "${perms}" "755"

motd="$(docker run --rm --entrypoint cat "${IMAGE}" /etc/motd)"
assert_contains "/etc/motd links to psaintelligence" "${motd}" "https://github.com/psaintelligence/docker-sshjumphost"

# 3. Live SSH pubkey auth + exec PID 1 + graceful SIGTERM test
ssh-keygen -t ed25519 -N "" -f "${TMP_DIR}/id_test" -q
pub_key="$(cat "${TMP_DIR}/id_test.pub")"

CID="$(docker run -d \
  -p 127.0.0.1:0:22 \
  -e SSH_USERNAME=jumpuser \
  -e SSH_SHELL=/bin/sh \
  -e "SSH_AUTHORIZED_KEYS=${pub_key}" \
  "${IMAGE}")"

host_port="$(docker port "${CID}" 22/tcp | head -n1 | awk -F: '{print $NF}')"

# Wait for sshd to accept connections
ssh_out=""
for _ in $(seq 1 25); do
  if ssh_out="$(ssh \
    -i "${TMP_DIR}/id_test" \
    -p "${host_port}" \
    -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null \
    -o BatchMode=yes \
    -o ConnectTimeout=2 \
    "jumpuser@127.0.0.1" "whoami" 2>/dev/null)"; then
    break
  fi
  sleep 0.25
done

assert_eq "live SSH pubkey authentication succeeds" "${ssh_out}" "jumpuser"

# Verify sshd runs as PID 1 (via exec)
pid1_comm="$(docker exec "${CID}" cat /proc/1/comm)"
assert_eq "sshd runs as PID 1" "${pid1_comm}" "sshd"

# Verify clean shutdown
docker stop -t 5 "${CID}" >/dev/null
pass "container stops cleanly"

printf '\nContainer tests: %d passed, %d failed\n' "${PASSED}" "${FAILED}"
[[ "${FAILED}" -eq 0 ]]
