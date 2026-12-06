#!/bin/bash

set -e  # exit on error
trap 'echo "Error on line $LINENO"' ERR

source /supervisord/common.sh  # common functions

# http://www.trusteddomain.org/opendmarc/opendmarc.conf.5.html
# https://github.com/trusteddomainproject/OpenDMARC/blob/master/opendmarc/opendmarc.conf.sample

log "Setting up OpenDMARC..."
cat - > /etc/opendmarc/opendmarc.conf <<EOF
AutoRestart                 false
AuthservID                  ${MRELAY_POSTFIX_HOSTNAME}
DNSTimeout                  5
IgnoreAuthenticatedClients  true
RejectFailures              true
HistoryFile                 /run/opendmarc/opendmarc.dat
RecordAllMessages           true
PidFile                     /run/opendmarc/opendmarc.pid
Syslog                      Yes
SyslogFacility              mail
Socket                      inet:9030@localhost
UserID                      opendmarc:opendmarc
TrustedAuthservIDs          ${MRELAY_POSTFIX_HOSTNAME}
RejectMultiValueFrom        true
# Organizational domains (relaxed alignment, e.g. example.co.uk): the current
# list from publicsuffix.org, refreshed nightly by opendmarc-psl.sh
PublicSuffixList            /run/opendmarc/public_suffix_list.dat
MilterDebug                 4
EOF

log "Setting up OpenDMARC cronjobs..."

echo "
# OpenDMARC Public Suffix List (PSL) update
0 1 * * * root /supervisord/opendmarc-psl.sh >/var/log/opendmarc-psl.log 2>&1
" > /etc/cron.d/opendmarc-psl

echo "
# OpenDMARC Clean Up Older Reports
0 2 * * * root find /var/spool/postfix/opendmarc/ -type f -mtime +90 -delete >/dev/null 2>&1
" > /etc/cron.d/opendmarc-clean-up

if [ "${MRELAY_RENDER_ONLY}" = "1" ]
then
    log "Render only: not starting"
    exit 0
fi

install -d -o opendmarc -g opendmarc /run/opendmarc
log "Initializing Public Suffix List..."
/supervisord/opendmarc-psl.sh

log "Starting OpenDMARC..."
exec $(which opendmarc) -f -c /etc/opendmarc/opendmarc.conf
