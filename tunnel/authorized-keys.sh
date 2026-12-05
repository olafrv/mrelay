#!/bin/bash
# Prints the ~/.ssh/authorized_keys line for the public server (make
# tunnel.authorized_keys): the tunnel key may only open the reverse forward
# in MRELAY_TUNNEL_FORWARD (bind_ip:port:host:port), no shell, no other ports.
# Run on the home server, where the private key is.
cd "$(dirname "$0")" || exit 1   # MRELAY_TUNNEL_SSH_KEY is relative to tunnel/

unquote() { local v="$1"; v="${v#[\"\']}"; echo "${v%[\"\']}"; }
forward=$(unquote "${MRELAY_TUNNEL_FORWARD:?MRELAY_TUNNEL_FORWARD is not set}")
key=$(unquote "${MRELAY_TUNNEL_SSH_KEY:?MRELAY_TUNNEL_SSH_KEY is not set}")

listen=$(echo "${forward}" | cut -d: -f1,2)        # bind_ip:port
pub=$(ssh-keygen -y -f "${key}") || exit 1
echo "restrict,port-forwarding,permitlisten=\"${listen}\",command=\"/bin/false\" ${pub} mrelay-tunnel"
