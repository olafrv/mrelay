#!/bin/bash

# Reload Postfix when mrelay_certs renews (or first issues) the certificate.
# No signal between containers is needed: this only watches the mounted file.
# With STARTTLS required (default), Postfix is stopped when the certificate
# becomes unreadable, and started again when it is back.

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
    if tls_required
    then
        if ! tls_ready
        then
            if supervisorctl status postfix | grep -q RUNNING
            then
                log "ERROR: certificate not readable any more, stopping Postfix (no mail in clear text)"
                supervisorctl stop postfix
            fi
            last=""
            continue
        fi
        if ! supervisorctl status postfix | grep -q RUNNING
        then
            log "Certificate readable again, starting Postfix"
            configure_tls && supervisorctl start postfix && last="${current}"
            continue
        fi
    fi
    [ "${current}" = "${last}" ] && continue
    log "Certificate changed, reloading Postfix..."
    if configure_tls && /usr/sbin/postfix reload
    then
        last="${current}"
    else
        log "WARNING: Postfix reload failed, retrying in ${interval}s"
    fi
done
