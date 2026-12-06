#!/bin/sh
# Background loop of mrelay_web (every 60s):
#  1. Publishes /status: "<time> OK" only when the relay check written by
#     mrelay_postfix is fresh and OK, and the certificates (mrelay_certs) are
#     OK with at least 14 days left. Otherwise "<time> ERROR <reason>".
#  2. Reloads nginx when a certificate changes or a missing one appears.
# No signal is needed from the other containers: it only reads files.

RUN=/run/mrelay-web
RELAY=/srv/status/relay/status.txt
CERTS=/srv/status/certs/certs.txt
LIVE=/etc/letsencrypt/live
INTERVAL="${MRELAY_WEB_WATCH_INTERVAL:-60}"
STALE=180
MIN_DAYS=14

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) web - $*"; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

age() {  # seconds since the file changed, empty if missing
    [ -f "$1" ] && echo $(( $(date +%s) - $(stat -c %Y "$1") ))
}

status_line() {
    a=$(age "$RELAY")
    if [ -z "$a" ]; then echo "$(now) ERROR relay status missing"; return; fi
    if [ "$a" -gt "$STALE" ]; then echo "$(now) ERROR relay status stale (${a}s)"; return; fi
    set -- $(cat "$RELAY")          # <time> OK|ERROR [reason...]
    if [ "${2:-}" != "OK" ]; then shift; echo "$(now) ERROR relay $*"; return; fi
    if [ -f "$CERTS" ]; then
        set -- $(cat "$CERTS")      # <time> OK|ERROR <days>d
        days="${3%d}"
        if [ "${2:-}" != "OK" ]; then echo "$(now) ERROR certificate renewal failing (${3:-?} left)"; return; fi
        case "$days" in
            ''|*[!0-9]*) ;;
            *) if [ "$days" -lt "$MIN_DAYS" ]; then echo "$(now) ERROR certificate expires in ${days}d"; return; fi ;;
        esac
    fi
    echo "$(now) OK"
}

cert_state() {  # changes when any certificate changes or appears
    for f in "$LIVE"/*/fullchain.pem; do
        [ -r "$f" ] && sha256sum "$f"
    done 2>/dev/null | sha256sum | cut -c1-16
}

last_certs=$(cert_state)
log "watching certificates and status every ${INTERVAL}s"
while :; do
    status_line > "$RUN/status.txt.tmp" && mv "$RUN/status.txt.tmp" "$RUN/status.txt"
    current=$(cert_state)
    if [ "$current" != "$last_certs" ]; then
        log "certificates changed, reloading"
        if /render.sh --reload; then last_certs="$current"; fi
    fi
    sleep "$INTERVAL"
done
