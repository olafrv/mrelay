#!/bin/sh
# mrelay_certs: the only place certificates are issued and renewed.
# Readers (mrelay_postfix, mrelay_web, ...) mount /etc/letsencrypt read-only
# and reload by themselves when the files change.
#
#   run.sh            loop forever (container default)
#   run.sh once [..]  one cycle now, extra args go to certbot (e.g. --dry-run)

set -u

CONF=/etc/letsencrypt
WORK=/tmp/certbot-work
LOGS=/var/log/letsencrypt
CRED=/run/secrets/cloudflare.ini
ACME=/srv/www/acme
STATUS=/srv/status/certs.txt
READER_GID="${MRELAY_CERTS_READER_GID:-2510}"
INTERVAL="${MRELAY_CERTS_INTERVAL:-43200}"  # 12h, as before
RETRY=3600

DOMAIN="${MRELAY_POSTFIX_DOMAIN:?MRELAY_POSTFIX_DOMAIN is required}"
HOSTNAME_="${MRELAY_POSTFIX_HOSTNAME:?MRELAY_POSTFIX_HOSTNAME is required}"

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) certs - $*"; }

certbot_common() {
    # shellcheck disable=SC2086  # FLAG and extra args are word lists
    certbot certonly \
        --config-dir "$CONF" --work-dir "$WORK" --logs-dir "$LOGS" \
        --non-interactive --agree-tos --max-log-backups 14 \
        -m "${MRELAY_POSTFIX_CERTBOT_EMAIL:?MRELAY_POSTFIX_CERTBOT_EMAIL is required}" \
        ${MRELAY_POSTFIX_CERTBOT_FLAG:-} "$@"
}

# DNS-01 (Cloudflare): the mail domain, its MX hostname and any extra names.
# certonly does nothing while the certificate is not due, and re-issues when
# the list of names changes, so repeating it every cycle is safe.
issue_dns01() {
    if [ ! -r "$CRED" ]; then
        log "ERROR: $CRED missing or unreadable (run: make certs.secret)"
        return 1
    fi
    set -- -d "$DOMAIN" -d "$HOSTNAME_"
    for d in ${MRELAY_POSTFIX_CERTBOT_EXTRA_DOMAINS:-}; do set -- "$@" -d "$d"; done
    certbot_common "$@" ${EXTRA_ARGS:-} --cert-name "$DOMAIN" \
        --dns-cloudflare --dns-cloudflare-credentials "$CRED" \
        --dns-cloudflare-propagation-seconds "${MRELAY_POSTFIX_CERTBOT_CF_DNS_WAIT:-30}"
}

# HTTP-01 (webroot, served by mrelay_web on port 80): one certificate per
# hostname outside the Cloudflare zone.
issue_http01() {
    rc=0
    for d in ${MRELAY_WEB_ACME_DOMAINS:-}; do
        certbot_common ${EXTRA_ARGS:-} --cert-name "$d" -d "$d" \
            --webroot -w "$ACME" --keep-until-expiring || {
            log "ERROR: HTTP-01 failed for $d"; rc=1; }
    done
    return $rc
}

# Readers get group access (READER_GID) to the certificates and private keys;
# account keys and renewal configs stay private to this container.
fix_permissions() {
    chmod 755 "$CONF"  # top level: only folders with their own permissions
    for dir in "$CONF/live" "$CONF/archive"; do
        [ -d "$dir" ] || continue
        chgrp "$READER_GID" "$dir" && chmod 750 "$dir"
        for lineage in "$dir"/*/; do
            [ -d "$lineage" ] || continue
            chgrp "$READER_GID" "$lineage" && chmod 750 "$lineage"
        done
    done
    find "$CONF/archive" -name 'privkey*.pem' \
        -exec chgrp "$READER_GID" {} + -exec chmod 640 {} + 2>/dev/null
    [ -d "$ACME" ] && chmod 755 "$ACME"
}

# One line for monitoring: "<time> OK <days>d" (earliest expiry) or ERROR.
write_status() {
    state="$1"
    days=$(python3 - "$CONF/live" <<'EOF'
import datetime, glob, sys
from cryptography import x509
now = datetime.datetime.now(datetime.timezone.utc)
left = []
for path in glob.glob(sys.argv[1] + "/*/cert.pem"):
    with open(path, "rb") as f:
        cert = x509.load_pem_x509_certificate(f.read())
    left.append((cert.not_valid_after_utc - now).days)
print(min(left) if left else "none")
EOF
)
    tmp="$STATUS.tmp"
    echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $state ${days}d" > "$tmp" && mv "$tmp" "$STATUS"
}

cycle() {
    mkdir -p "$WORK"
    ok=0
    issue_dns01 || ok=1
    issue_http01 || ok=1
    fix_permissions
    if [ $ok -eq 0 ]; then write_status OK; else write_status ERROR; fi
    return $ok
}

if [ "${1:-}" = "once" ]; then
    shift
    EXTRA_ARGS="$*"
    cycle
    exit $?
fi

log "Starting: every ${INTERVAL}s, retry after ${RETRY}s on failure"
while :; do
    if cycle; then
        jitter=$(awk 'BEGIN { srand(); print int(rand() * 1800) }')
        sleep $((INTERVAL + jitter))
    else
        log "Cycle failed, retrying in ${RETRY}s (readers keep the current certificates)"
        sleep "$RETRY"
    fi
done
