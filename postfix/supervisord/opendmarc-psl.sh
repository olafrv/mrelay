#!/bin/bash
# Public Suffix List for OpenDMARC (organizational domains, e.g. example.co.uk).
# Downloads the current list from publicsuffix.org at start and every night;
# Ubuntu's publicsuffix package is an old snapshot, used only as a fallback when
# there is no list yet and the download fails. A download that does not look
# like the list never replaces a good one. OpenDMARC reloads it on SIGHUP.

set -e  # exit on error
trap 'echo "Error on line $LINENO"' ERR

source /supervisord/common.sh  # common functions

PSL=/run/opendmarc/public_suffix_list.dat
FALLBACK=/usr/share/publicsuffix/public_suffix_list.dat
URL=https://publicsuffix.org/list/public_suffix_list.dat

function valid { grep -q '===BEGIN ICANN DOMAINS===' "$1" && grep -qx 'co\.uk' "$1"; }

log "Downloading the Public Suffix List..."
if curl -sfL -m 60 -o "${PSL}.tmp" "${URL}" && valid "${PSL}.tmp"
then
    mv "${PSL}.tmp" "${PSL}"
    log "Public Suffix List updated ($(grep -m1 '^// VERSION' "${PSL}" || echo 'no version line'))"
else
    rm -f "${PSL}.tmp"
    if [ -s "${PSL}" ] && valid "${PSL}"
    then
        log "ERROR: download failed or invalid, keeping the current list"
    else
        cp "${FALLBACK}" "${PSL}"
        log "ERROR: download failed or invalid, using Ubuntu's older copy"
    fi
fi
chown opendmarc:opendmarc "${PSL}"
chmod 644 "${PSL}"

if pid=$(pidof opendmarc)
then
    log "Reloading OpenDMARC (pid ${pid})..."
    kill -HUP $pid || true
fi
