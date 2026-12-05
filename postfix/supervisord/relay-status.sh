#!/bin/bash

# Writes /srv/status/status.txt every 60s for mrelay_web's /status page:
# "<time> OK" when Postfix runs and the relay host (MRELAY_POSTFIX_RELAYHOST)
# accepts TCP connections, "<time> ERROR <reason>" otherwise. Without a relay
# host (primary MX mode) only Postfix itself is checked.

source /supervisord/common.sh  # common functions

out=/srv/status/status.txt
interval=${MRELAY_RELAY_STATUS_INTERVAL:-60}

# "[host]:port", "host:port" or "[host]" -> host and port (default 25)
relay="${MRELAY_POSTFIX_RELAYHOST}"
host="${relay#[}"; host="${host%%]*}"; host="${host%%:*}"
port=25
[[ "${relay}" =~ :([0-9]+)$ ]] && port="${BASH_REMATCH[1]}"

if [ -n "${host}" ]
then log "Checking Postfix and relay host ${host}:${port} every ${interval}s"
else log "No relay host: checking Postfix only, every ${interval}s"
fi

mkdir -p "$(dirname "${out}")"
while true
do
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    if ! /usr/sbin/postfix status >/dev/null 2>&1
    then
        line="${now} ERROR postfix not running"
    elif [ -n "${host}" ] && ! timeout 3 bash -c "</dev/tcp/${host}/${port}" 2>/dev/null
    then
        line="${now} ERROR relay ${host}:${port} unreachable"
    else
        line="${now} OK"
    fi
    echo "${line}" > "${out}.tmp" && mv "${out}.tmp" "${out}"
    sleep "${interval}"
done
