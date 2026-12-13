#!/bin/sh
# Writes the nginx configuration for mrelay_web from the environment.
#   render.sh            at container start (nginx not running yet)
#   render.sh --reload   re-render and reload nginx; keeps the old
#                        configuration if the new one is not valid
set -eu

D="${MRELAY_POSTFIX_DOMAIN:?MRELAY_POSTFIX_DOMAIN is required}"
H="${MRELAY_POSTFIX_HOSTNAME:?MRELAY_POSTFIX_HOSTNAME is required}"
EXTRA="${MRELAY_POSTFIX_CERTBOT_EXTRA_DOMAINS:-}"
SITES="${MRELAY_WEB_SITES:-}"
ACME_DOMAINS="${MRELAY_WEB_ACME_DOMAINS:-}"
STATUS="${MRELAY_WEB_STATUS:-1}"
STATUS_TOKEN="${MRELAY_WEB_STATUS_TOKEN:-}"
MTA_STS_MODE="${MRELAY_POSTFIX_MTA_STS_MODE:-}"

LIVE=/etc/letsencrypt/live
SITES_DIR=/srv/www/sites
ACME_DIR=/srv/www/acme
RUN=/run/mrelay-web
CONF=/etc/nginx/conf.d/mrelay.conf
PLACEHOLDER=/etc/nginx/placeholder

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) web - $*" >&2; }
die() { log "ERROR: $*"; exit 1; }
in_list() { for x in $2; do [ "$x" = "$1" ] && return 0; done; return 1; }

# Listen on IPv6 too when the container has it
listen() {
    echo "    listen $1;"
    [ -e /proc/net/if_inet6 ] && echo "    listen [::]:$1;"
    return 0
}

# Certificate for a hostname: mrelay's DNS-01 certificate when the name is on
# it, its own HTTP-01 certificate when listed in MRELAY_WEB_ACME_DOMAINS, a
# placeholder until that one exists. Anything else is a configuration error.
tls_for() {
    host="$1"
    if [ "$host" = "$D" ] || [ "$host" = "$H" ] || in_list "$host" "$EXTRA"; then
        lineage="$D"
    elif in_list "$host" "$ACME_DOMAINS"; then
        lineage="$host"
    else
        die "no certificate for '$host': add it to MRELAY_POSTFIX_CERTBOT_EXTRA_DOMAINS (Cloudflare zone) or MRELAY_WEB_ACME_DOMAINS (HTTP-01)"
    fi
    if [ -r "$LIVE/$lineage/fullchain.pem" ] && [ -r "$LIVE/$lineage/privkey.pem" ]; then
        echo "    ssl_certificate     $LIVE/$lineage/fullchain.pem;"
        echo "    ssl_certificate_key $LIVE/$lineage/privkey.pem;"
    else
        log "WARNING: certificate '$lineage' not readable yet, placeholder for $host"
        echo "    ssl_certificate     $PLACEHOLDER/placeholder.crt;"
        echo "    ssl_certificate_key $PLACEHOLDER/placeholder.key;"
    fi
}

# Security headers. Repeated in every location that sets its own add_header,
# because nginx does not inherit add_header into such a location.
HEADERS='add_header Strict-Transport-Security "max-age=31536000" always;
        add_header X-Content-Type-Options nosniff always;'

# Error pages and redirects without nginx's default bodies (they name nginx):
# a plain-text body with the status code only, in every server block.
errors() {
    echo '    error_page 301 400 403 404 405 408 413 414 429 494 495 496 497 500 502 503 504 /_e;'
    echo '    location = /_e { internal; default_type text/plain; return 200 "$status\n"; }'
}

https_server() {  # hostname
    echo "server {"
    listen "8443 ssl"
    echo "    http2 off;"
    echo "    server_name $1;"
    tls_for "$1"
    echo "    $HEADERS"
    errors
}

# --- Checks -----------------------------------------------------------------
MTA_STS_HOST="mta-sts.$D"
for s in $SITES; do
    [ "$s" = "$H" ] && die "'$H' is the mail hostname (it serves /status), not a site"
    [ "$s" = "$MTA_STS_HOST" ] && die "'$MTA_STS_HOST' is served from MRELAY_POSTFIX_MTA_STS_MODE, not a site"
    [ -d "$SITES_DIR/$s" ] || die "site folder $SITES_DIR/$s is missing (mount/www/sites/$s on the host)"
done
if [ -n "$STATUS_TOKEN" ]; then
    echo "$STATUS_TOKEN" | grep -qE '^[A-Za-z0-9_-]{16,}$' || \
        die "MRELAY_WEB_STATUS_TOKEN must be at least 16 characters: letters, digits, - or _ (openssl rand -hex 16)"
    # Without the header (or with a wrong token): the same empty page as every
    # other path on the mail hostname, so /status cannot be told apart
    STATUS_MAP="map \$http_authorization \$mrelay_status_ok { \"Bearer $STATUS_TOKEN\" 1; default 0; }"
    STATUS_AUTH="if (\$mrelay_status_ok = 0) { rewrite ^ /mrelay-blank last; }"
else
    STATUS_MAP=
    STATUS_AUTH=
    [ "$STATUS" = "1" ] && log "WARNING: /status is public and shows error reasons (internal names); set MRELAY_WEB_STATUS_TOKEN"
fi
if [ -n "$MTA_STS_MODE" ]; then
    in_list "$MTA_STS_HOST" "$EXTRA" || \
        die "MTA-STS needs '$MTA_STS_HOST' in MRELAY_POSTFIX_CERTBOT_EXTRA_DOMAINS"
fi

# --- Content generated from the environment ---------------------------------
mkdir -p "$RUN"
if [ -n "$MTA_STS_MODE" ]; then
    /mta-sts-policy.sh > "$RUN/mta-sts.txt.tmp" && mv "$RUN/mta-sts.txt.tmp" "$RUN/mta-sts.txt"
    log "MTA-STS policy ($MTA_STS_MODE) id=$(/mta-sts-policy.sh --id)"
fi
[ -e "$RUN/status.txt" ] || echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) ERROR starting" > "$RUN/status.txt"

# Every name with a server block (for the port 80 server)
NAMES="$SITES"
[ "$STATUS" = "1" ] && NAMES="$NAMES $H"
[ -n "$MTA_STS_MODE" ] && NAMES="$NAMES $MTA_STS_HOST"
NAMES=$(echo $NAMES)

# --- nginx configuration ------------------------------------------------------
TMP="$CONF.tmp"
{
cat <<EOF
# Generated by /render.sh at $(date -u +%Y-%m-%dT%H:%M:%SZ). Do not edit.
server_tokens off;
more_clear_headers Server;
absolute_redirect off;
client_max_body_size 1k;
limit_req_zone \$binary_remote_addr zone=mrelay:10m rate=10r/s;
limit_req zone=mrelay burst=10 nodelay;
ssl_protocols TLSv1.2 TLSv1.3;
ssl_session_cache shared:mrelay_tls:1m;
$STATUS_MAP

# Unknown hostnames: no answer on HTTP, TLS handshake refused on HTTPS
server {
EOF
listen "8080 default_server"
errors
cat <<EOF
    location = /healthz {
        allow 127.0.0.1;
        deny all;
        default_type text/plain;
        return 200 "ok\n";
    }
    location / { return 444; }
}
server {
EOF
listen "8443 ssl default_server"
cat <<EOF
    ssl_reject_handshake on;
}
EOF

if [ -n "$NAMES" ]; then
cat <<EOF

# HTTP: ACME HTTP-01 challenges (mrelay_certs), everything else to HTTPS
server {
EOF
listen 8080
errors
cat <<EOF
    server_name $NAMES;
    location ^~ /.well-known/acme-challenge/ {
        limit_except GET { deny all; }
        root $ACME_DIR;
        default_type text/plain;
    }
    location / { return 301 https://\$host\$request_uri; }
}
EOF
fi

if [ "$STATUS" = "1" ]; then
    # Every other path on the mail hostname: the operator page from
    # mount/www/sites/<hostname>/ when it has an index.html (each path shows
    # it; real files such as .well-known/security.txt are served), otherwise
    # 200 with an empty page. Either way /status without the header looks the
    # same as any other path.
    if [ -f "$SITES_DIR/$H/index.html" ]; then
        MAIL_ROOT="root $SITES_DIR/$H;"
        MAIL_PAGE="location / { limit_except GET { deny all; } try_files \$uri /index.html; }"
        log "mail hostname: operator page from $SITES_DIR/$H"
    else
        MAIL_ROOT=
        MAIL_PAGE='location / { default_type text/html; return 200 ""; }'
    fi
    echo
    echo "# Relay status for monitoring (Authorization: Bearer <MRELAY_WEB_STATUS_TOKEN> when set)"
    https_server "$H"
cat <<EOF
    $MAIL_ROOT
    location = /status {
        $STATUS_AUTH
        limit_except GET { deny all; }
        default_type text/plain;
        $HEADERS
        add_header Cache-Control no-store always;
        alias $RUN/status.txt;
    }
    # Every other path: the operator page, or an empty page (see above)
    $MAIL_PAGE
}
EOF
fi

if [ -n "$MTA_STS_MODE" ]; then
    echo
    echo "# MTA-STS policy (RFC 8461)"
    https_server "$MTA_STS_HOST"
cat <<EOF
    location = /.well-known/mta-sts.txt {
        limit_except GET { deny all; }
        default_type text/plain;
        alias $RUN/mta-sts.txt;
    }
    # Crawlers find this hostname in certificate logs: keep them off it
    location = /robots.txt {
        limit_except GET { deny all; }
        default_type text/plain;
        return 200 "User-agent: *\nDisallow: /\n";
    }
    location / { return 404; }
}
EOF
fi

for s in $SITES; do
    echo
    echo "# Site $s"
    https_server "$s"
    echo "    root $SITES_DIR/$s;"
    echo "    index index.html;"
    echo "    location / {"
    echo "        limit_except GET { deny all; }"
    echo "        try_files \$uri \$uri/ =404;"
    if [ -f "$SITES_DIR/$s.conf" ]; then
        echo "        include $SITES_DIR/$s.conf;"
    fi
    echo "    }"
    echo "}"
done
} > "$TMP"

if [ "${1:-}" = "--reload" ]; then
    [ -f "$CONF" ] && cp "$CONF" "$CONF.bak"
    mv "$TMP" "$CONF"
    if nginx -t -q && nginx -s reload; then
        log "configuration reloaded"
    else
        [ -f "$CONF.bak" ] && mv "$CONF.bak" "$CONF"
        die "new configuration rejected, kept the previous one"
    fi
else
    mv "$TMP" "$CONF"
    nginx -t -q || die "nginx -t failed"
    log "configuration written for: ${NAMES:-(no names)}"
fi
