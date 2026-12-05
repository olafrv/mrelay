#!/bin/bash
# SSH reverse tunnel from the home server to the public mrelay server.

function log
{
    # timestamp format is ISO 8601 to match rsyslogd format
    echo "$(date -u +"%Y-%m-%dT%H:%M:%S.%6N%:z") $0 - $1"
}

# SSH complains if wrong permissions on used files
chmod 600 /id_rsa.pem

# Check the server's host key, or anyone answering at the server's address
# (DNS or network takeover) receives the forwarded mail. With
# MRELAY_TUNNEL_SSH_KNOWN_HOSTS (a pinned known_hosts file) any other key is
# refused, even on the first connection. Without it, the first key seen is
# recorded in mount/tunnel/known_hosts and a later change is refused.
if [ -s /known_hosts.pinned ]
then
    log "Host key: pinned (MRELAY_TUNNEL_SSH_KNOWN_HOSTS)"
    hostkey=(-oStrictHostKeyChecking=yes -oUserKnownHostsFile=/known_hosts.pinned)
else
    log "Host key: first one seen is recorded in mount/tunnel/known_hosts"
    hostkey=(-oStrictHostKeyChecking=accept-new -oUserKnownHostsFile=/state/known_hosts)
fi

# Server Parameters to close unresponsive tunnels:
# See details add https://man.openbsd.org/sshd_config
# Add this to /etc/sshd/sshd_config file:
#   - GatewayPorts clientspecified
#   - ClientAliveInterval 10
#   - ClientAliveMaxCount 3

# Client Parameters to close unresponsive tunnels:
# See details at https://man.openbsd.org/ssh_config
log "Starting SSH tunnel"
ssh -i /id_rsa.pem "${hostkey[@]}" \
    -oServerAliveInterval=10 \
    -oServerAliveCountMax=3 \
    -oExitOnForwardFailure=yes \
    -g -N -R "${MRELAY_TUNNEL_FORWARD}" "${MRELAY_TUNNEL_SSH_URL}"
log "SSH tunnel stopped"
