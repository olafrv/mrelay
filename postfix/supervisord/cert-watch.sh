#!/bin/bash

# Reload Postfix when mrelay_certs renews (or first issues) the certificate.
# No signal between containers is needed: this only watches the mounted file.

source /supervisord/common.sh  # common functions

interval=${MRELAY_CERT_WATCH_INTERVAL:-300}
cert="${MRELAY_TLS_DIR}/fullchain.pem"

function cert_hash
{
    sha256sum "${cert}" 2>/dev/null | cut -d' ' -f1
}

last=$(cert_hash)
log "Watching ${cert} every ${interval}s"
while sleep "${interval}"
do
    current=$(cert_hash)
    [ "${current}" = "${last}" ] && continue
    log "Certificate changed, reloading Postfix..."
    if configure_tls && /usr/sbin/postfix reload
    then
        last="${current}"
    else
        log "WARNING: Postfix reload failed, retrying in ${interval}s"
    fi
done
