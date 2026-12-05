function log
{
    # timestamp format is ISO 8601 to match rsyslogd format
    echo "$(date -u +"%Y-%m-%dT%H:%M:%S.%6N%:z") $0 - $1"
}

# Certificates are issued by the mrelay_certs container and mounted read-only.
MRELAY_TLS_DIR="/etc/letsencrypt/live/${MRELAY_POSTFIX_DOMAIN}"

# Point Postfix at the certificate when it exists, otherwise run without
# STARTTLS until it appears (cert-watch.sh calls this again on every change).
function configure_tls
{
    if [ -r "${MRELAY_TLS_DIR}/fullchain.pem" ] && [ -r "${MRELAY_TLS_DIR}/privkey.pem" ]
    then
        postconf -e "smtpd_tls_cert_file=${MRELAY_TLS_DIR}/fullchain.pem"
        postconf -e "smtpd_tls_key_file=${MRELAY_TLS_DIR}/privkey.pem"
        postconf -e "smtpd_tls_security_level=may"
        log "TLS enabled with ${MRELAY_TLS_DIR}"
    else
        postconf -X smtpd_tls_cert_file smtpd_tls_key_file
        postconf -e "smtpd_tls_security_level=none"
        log "WARNING: no certificate in ${MRELAY_TLS_DIR} yet, STARTTLS disabled until mrelay_certs issues it"
    fi
}
