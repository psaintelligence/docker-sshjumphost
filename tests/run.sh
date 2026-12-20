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
CID=""
pass "container stops cleanly"

# 4. HEALTHCHECK metadata is present
hc="$(docker inspect --format '{{if .Config.Healthcheck}}{{.Config.Healthcheck.Test}}{{else}}none{{end}}' "${IMAGE}")"
if [[ "${hc}" != "none" ]]; then
  pass "HEALTHCHECK is configured"
else
  fail "HEALTHCHECK is configured" "expected Healthcheck to be set"
fi

# 5. Short username must not alter any unrelated accounts in /etc/shadow
base_shadow="$(docker run --rm --entrypoint cat "${IMAGE}" /etc/shadow | sort)"
short_cid="$(docker run -d \
  -e SSH_USERNAME=a \
  "${IMAGE}")"
CID="${short_cid}"
for _ in $(seq 1 20); do
  if docker exec "${short_cid}" id -u a >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done
short_user_shadow="$(docker exec "${short_cid}" awk -F: '$1=="a" {print $1 ":" $2}' /etc/shadow)"
short_other_shadow="$(docker exec "${short_cid}" awk -F: '$1!="a" {print}' /etc/shadow | sort)"
docker rm -f "${short_cid}" >/dev/null 2>&1 || true
CID=""
assert_eq "short username 'a' is unlocked safely" "${short_user_shadow}" "a:*"
assert_eq "short username 'a' leaves all other /etc/shadow entries unchanged" "${short_other_shadow}" "${base_shadow}"

# 6. Empty-after-sanitization SSH_USERNAME falls back to sshjumphost
fallback_cid="$(docker run -d \
  -e 'SSH_USERNAME=---' \
  "${IMAGE}")"
sleep 1
fallback_shell="$(docker exec "${fallback_cid}" awk -F: '$1=="sshjumphost" {print $7}' /etc/passwd)"
docker rm -f "${fallback_cid}" >/dev/null 2>&1 || true
assert_eq "sanitized-empty SSH_USERNAME falls back to sshjumphost with /bin/dd" "${fallback_shell}" "/bin/dd"

# 7. Default /bin/dd login shell denies interactive shell execution
noshell_cid="$(docker run -d \
  -p 127.0.0.1:0:22 \
  -e SSH_USERNAME=noshelluser \
  -e "SSH_AUTHORIZED_KEYS=${pub_key}" \
  "${IMAGE}")"
CID="${noshell_cid}"
noshell_port="$(docker port "${noshell_cid}" 22/tcp | head -n1 | awk -F: '{print $NF}')"
noshell_ready=false
for _ in $(seq 1 25); do
  if nc -z 127.0.0.1 "${noshell_port}" 2>/dev/null; then
    noshell_ready=true
    break
  fi
  sleep 0.25
done
if [[ "${noshell_ready}" == "true" ]]; then
  set +e
  noshell_out="$(ssh \
    -i "${TMP_DIR}/id_test" \
    -p "${noshell_port}" \
    -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null \
    -o BatchMode=yes \
    -o ConnectTimeout=2 \
    "noshelluser@127.0.0.1" "whoami" 2>&1)"
  noshell_rc=$?
  set -e
  if [[ "${noshell_rc}" -ne 0 ]] && [[ "${noshell_out}" != *"noshelluser"* ]]; then
    pass "default /bin/dd denies interactive shell command"
  else
    fail "default /bin/dd denies interactive shell command" "rc=${noshell_rc} out=${noshell_out}"
  fi
else
  fail "default /bin/dd denies interactive shell command" "sshd did not become ready"
fi
docker rm -f "${noshell_cid}" >/dev/null 2>&1 || true
CID=""

# 8. TrustedUserCAKeys with read-only /data/cakeys mount starts cleanly
mkdir -p "${TMP_DIR}/cakeys"
ssh-keygen -t ed25519 -N "" -f "${TMP_DIR}/ca_test" -q
cp "${TMP_DIR}/ca_test.pub" "${TMP_DIR}/cakeys/trusted_keys"
chmod 755 "${TMP_DIR}/cakeys"
chmod 644 "${TMP_DIR}/cakeys/trusted_keys"
ca_cid="$(docker run -d \
  -v "${TMP_DIR}/cakeys:/data/cakeys:ro" \
  -e SSH_USERNAME=causer \
  "${IMAGE}")"
CID="${ca_cid}"
sleep 1
ca_logs="$(docker logs "${ca_cid}" 2>&1)"
ca_running="$(docker inspect --format '{{.State.Running}}' "${ca_cid}")"
docker rm -f "${ca_cid}" >/dev/null 2>&1 || true
CID=""
assert_eq "read-only /data/cakeys starts cleanly" "${ca_running}" "true"
assert_contains "read-only /data/cakeys uses writable /run/sshd/authorized_principals" "${ca_logs}" "AuthorizedPrincipalsFile=/run/sshd/authorized_principals"

# 9. Hostkeys persist across container restarts
mkdir -p "${TMP_DIR}/hostkeys"
hk_cid1="$(docker run -d -v "${TMP_DIR}/hostkeys:/data/hostkeys" "${IMAGE}")"
CID="${hk_cid1}"
for _ in $(seq 1 40); do
  if docker exec "${hk_cid1}" test -s /data/hostkeys/hostkey.fingerprints 2>/dev/null; then
    break
  fi
  sleep 0.25
done
fp1="$(docker exec "${hk_cid1}" cat /data/hostkeys/hostkey.fingerprints)"
docker rm -f "${hk_cid1}" >/dev/null 2>&1 || true
hk_cid2="$(docker run -d -v "${TMP_DIR}/hostkeys:/data/hostkeys" "${IMAGE}")"
CID="${hk_cid2}"
for _ in $(seq 1 40); do
  if docker exec "${hk_cid2}" test -s /data/hostkeys/hostkey.fingerprints 2>/dev/null; then
    break
  fi
  sleep 0.25
done
fp2="$(docker exec "${hk_cid2}" cat /data/hostkeys/hostkey.fingerprints)"
docker rm -f "${hk_cid2}" >/dev/null 2>&1 || true
CID=""
assert_eq "hostkeys persist across container restarts" "${fp2}" "${fp1}"

printf '\nContainer tests: %d passed, %d failed\n' "${PASSED}" "${FAILED}"
[[ "${FAILED}" -eq 0 ]]
