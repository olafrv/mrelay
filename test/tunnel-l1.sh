#!/bin/bash
# L1 checks for mrelay_tunnel (host key, restricted key), against a throwaway SSH server on a
# private Docker network. Nothing is published on the host.
cd "$(dirname "$0")/.." || exit 1

IMG=mrelay_tunnel:test
SSHD_IMG=mrelay_tunnel_sshd:test
NET="mrelay_tunnel_l1_$$"
SSHD="mrelay_tunnel_sshd_$$"
T=$(mktemp -d)
failed=0

function check
{
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "PASS  ${desc}"
    else echo "FAIL  ${desc}"; failed=$((failed + 1)); fi
}
function cleanup
{
    docker rm -f "${SSHD}" "${NAME:-none}" >/dev/null 2>&1
    docker network rm "${NET}" >/dev/null 2>&1
    docker run --rm -v "${T}:/t" --entrypoint rm "${IMG}" -rf /t/state /t/home >/dev/null 2>&1
    rm -rf "${T}"
}
trap cleanup EXIT

echo "== mrelay_tunnel image"
docker build -q -t "${IMG}" ./tunnel >/dev/null || { echo "FAIL  build"; exit 1; }
docker build -q -t "${SSHD_IMG}" - >/dev/null <<'EOF' || { echo "FAIL  sshd build"; exit 1; }
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y openssh-server iproute2 && mkdir -p /run/sshd \
    && useradd -m -s /bin/bash joe && passwd -d joe \
    && printf 'GatewayPorts clientspecified\nPasswordAuthentication no\n' >> /etc/ssh/sshd_config
# New host keys on every start: each start is "another server"
CMD ["bash", "-c", "rm -f /etc/ssh/ssh_host_* && ssh-keygen -A && exec /usr/sbin/sshd -D -e"]
EOF

mkdir -p "${T}/state" "${T}/home"
ssh-keygen -q -t ed25519 -N '' -f "${T}/id" -C test

# authorized_keys line from the real helper
line=$(MRELAY_TUNNEL_FORWARD="0.0.0.0:2525:relay.example.test:25" \
       MRELAY_TUNNEL_SSH_KEY="${T}/id" bash ./tunnel/authorized-keys.sh)
check "authorized_keys line is restricted to the forward" \
    bash -c "grep -q '^restrict,port-forwarding,permitlisten=\"0.0.0.0:2525\",command=\"/bin/false\" ssh-ed25519 ' <<< '${line}'"

docker network create "${NET}" >/dev/null
function start_sshd
{
    docker rm -f "${SSHD}" >/dev/null 2>&1
    docker run -d --name "${SSHD}" --network "${NET}" --network-alias sshd.test "${SSHD_IMG}" >/dev/null
    docker exec "${SSHD}" bash -c "mkdir -p ~joe/.ssh && echo '${line}' > ~joe/.ssh/authorized_keys && chown -R joe ~joe/.ssh && chmod 600 ~joe/.ssh/authorized_keys"
    sleep 2
}
# run_tunnel <name> [extra docker args]: starts the tunnel, waits a bit
function run_tunnel
{
    NAME="$1"; shift
    docker rm -f "${NAME}" >/dev/null 2>&1
    docker run -d --name "${NAME}" --network "${NET}" \
        -e MRELAY_TUNNEL_SSH_URL=joe@sshd.test \
        -e MRELAY_TUNNEL_FORWARD=0.0.0.0:2525:relay.example.test:25 \
        -v "${T}/id:/id_rsa.pem" -v "${T}/state:/state" "$@" "${IMG}" >/dev/null
    sleep 5
}
function forward_open { docker exec "${SSHD}" bash -c 'ss -ltn | grep -q ":2525 "'; }

start_sshd
run_tunnel tunnel_first
check "first connection: forward opened" forward_open
check "first connection: host key recorded in mount/tunnel/known_hosts" test -s "${T}/state/known_hosts"
check "no md5 hash of the key in the logs" bash -c "! docker logs tunnel_first 2>&1 | grep -qiE '[0-9a-f]{32}'"
check "secrets of other containers not passed (compose blanks them)" \
    grep -q 'MRELAY_POSTFIX_CERTBOT_CF_API_KEY: ""' tunnel/docker-compose.yaml
docker rm -f tunnel_first >/dev/null

# The server gets a new host key (another server answering at the same name)
start_sshd
run_tunnel tunnel_changed
check "changed host key: refused" bash -c "docker logs tunnel_changed 2>&1 | grep -q 'REMOTE HOST IDENTIFICATION HAS CHANGED'"
check "changed host key: no forward" bash -c "! docker exec ${SSHD} bash -c 'ss -ltn | grep -q \":2525 \"'"
docker rm -f tunnel_changed >/dev/null

# Pinned known_hosts that does not match: refused even on a first connection
ssh-keygen -q -t ed25519 -N '' -f "${T}/other" -C other
echo "sshd.test $(cut -d' ' -f1,2 "${T}/other.pub")" > "${T}/pinned"
chmod 644 "${T}/pinned"
rm -f "${T}/state/known_hosts" 2>/dev/null || \
    docker run --rm -v "${T}:/t" --entrypoint rm "${IMG}" -f /t/state/known_hosts
run_tunnel tunnel_pinned -v "${T}/pinned:/known_hosts.pinned:ro"
check "pinned key mismatch: refused on first connection" \
    bash -c "docker logs tunnel_pinned 2>&1 | grep -qiE 'host key verification failed|No .* host key is known'"
docker rm -f tunnel_pinned >/dev/null

# Pinned with the right key: works
docker exec "${SSHD}" cat /etc/ssh/ssh_host_ed25519_key.pub | awk '{print "sshd.test", $1, $2}' > "${T}/pinned"
run_tunnel tunnel_pinned_ok -v "${T}/pinned:/known_hosts.pinned:ro"
check "pinned key match: forward opened" forward_open
docker rm -f tunnel_pinned_ok >/dev/null

# The restricted key cannot do anything else
key_ssh() { docker run --rm --network "${NET}" -v "${T}/id:/k:ro" --entrypoint bash "${IMG}" -c \
    "cp /k /tmp/k && chmod 600 /tmp/k && ssh -i /tmp/k -oStrictHostKeyChecking=no -oBatchMode=yes $* 2>&1"; }
check "restricted key: no shell command" bash -c "! key_ssh joe@sshd.test id | grep -q 'uid='"
export -f key_ssh; export NET T IMG
check "restricted key: other remote port refused" bash -c \
    "key_ssh -oExitOnForwardFailure=yes -N -R 0.0.0.0:2626:x:25 joe@sshd.test | grep -qi 'remote port forwarding failed'"

echo
if [ "${failed}" -eq 0 ]; then echo "ALL PASSED"; else echo "${failed} FAILED"; fi
exit "${failed}"
