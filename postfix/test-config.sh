#!/bin/bash
# L1 configuration checks. Runs inside the postfix container, either a
# throwaway one (make test.config, with a test domain) or the live one
# (make test.config LIVE=1). It never sends mail. Exit code = failed checks.

D="${MRELAY_POSTFIX_DOMAIN}"
H="${MRELAY_POSTFIX_HOSTNAME}"
failed=0

function check
{
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1
    then
        echo "PASS  ${desc}"
    else
        echo "FAIL  ${desc}"
        failed=$((failed + 1))
    fi
}

function equals  # expected, command...
{
    local expected="$1"; shift
    [ "$("$@" 2>/dev/null)" = "${expected}" ]
}

function uid_is { [ "$(id -u "$1")" = "$2" ]; }
function gid_is { [ "$(getent group "$1" | cut -d: -f3)" = "$2" ]; }

echo "== General (domain ${D}, hostname ${H})"
check "postfix check passes" /usr/sbin/postfix check
check "chroot libraries match the image (no 'differ' warning)" \
    bash -c '! /usr/sbin/postfix check 2>&1 | grep -q differ'
check "mynetworks is loopback only" \
    equals "127.0.0.0/8 [::ffff:127.0.0.0]/104 [::1]/128" postconf -h mynetworks
check "relay restrictions end with reject_unauth_destination" \
    bash -c 'postconf -h smtpd_relay_restrictions | grep -qE "reject_unauth_destination\s*$"'
check "VRFY disabled" equals "yes" postconf -h disable_vrfy_command
check "every restriction class has a definition" bash -c '
    for c in $(postconf -h smtpd_restriction_classes | tr "," " "); do
        [ -n "$(postconf -h "$c" 2>/dev/null)" ] || exit 1
    done'

echo "== Anti-spoofing list comes from the configuration"
m=/etc/postfix/access_sender_no_spoofing
check "domain is rejected as sender" bash -c "postmap -q '${D}' hash:${m} | grep -q '^REJECT'"
check "hostname is rejected as sender" bash -c "postmap -q '${H}' hash:${m} | grep -q '^REJECT'"
check "list has exactly these 2 entries" equals 2 bash -c "grep -c . ${m}"

echo "== No secrets in world-readable places"
check "/etc/environment has no MRELAY_ values" bash -c '! grep -q MRELAY_ /etc/environment'
check "container has no Cloudflare token" test -z "${MRELAY_POSTFIX_CERTBOT_CF_API_KEY}"
check "no leftover /cloudflare.ini" test ! -e /cloudflare.ini

echo "== Forged Authentication-Results are removed"
hc=regexp:/etc/postfix/header_checks
check "header_checks is enabled" equals "${hc}" postconf -h header_checks
check "removes AR claiming ${H}" \
    bash -c "postmap -q 'Authentication-Results: ${H}; dkim=pass header.d=${D}' ${hc} | grep -q '^IGNORE'"
check "removes AR claiming ${H} in upper case" \
    bash -c "postmap -q 'Authentication-Results: ${H^^}; spf=pass' ${hc} | grep -q '^IGNORE'"
check "keeps AR from other servers (mx.google.com)" \
    bash -c "! postmap -q 'Authentication-Results: mx.google.com; dkim=pass' ${hc} | grep -q IGNORE"
check "keeps AR from a longer name (${H}.evil.test)" \
    bash -c "! postmap -q 'Authentication-Results: ${H}.evil.test; dkim=pass' ${hc} | grep -q IGNORE"
check "OpenDMARC rejects multi-address From" \
    grep -qE '^RejectMultiValueFrom +true' /etc/opendmarc/opendmarc.conf
check "OpenDMARC is Ubuntu's package (updated with the image)" \
    bash -c "dpkg-query -W -f='\${Status}' opendmarc | grep -q 'install ok installed'"
check "OpenDMARC is configured with the Public Suffix List" \
    grep -qE '^PublicSuffixList +/run/opendmarc/public_suffix_list.dat' /etc/opendmarc/opendmarc.conf
check "nightly Public Suffix List update scheduled" grep -q opendmarc-psl.sh /etc/cron.d/opendmarc-psl
if pgrep -x opendmarc >/dev/null; then   # list downloaded by opendmarc-psl.sh at start
    check "Public Suffix List present and valid (has co.uk)" grep -qx 'co\.uk' /run/opendmarc/public_suffix_list.dat
fi

echo "== Spamhaus mode (${MRELAY_POSTFIX_SPAMHAUS_MODE:-reject})"
if [ "${MRELAY_POSTFIX_SPAMHAUS_MODE:-reject}" = reject ]; then
    check "no Spamhaus check wrapped in warn_if_reject" \
        equals 0 bash -c "grep -c 'warn_if_reject reject_spamhaus' /etc/postfix/main.cf"
else
    check "all 3 Spamhaus checks wrapped in warn_if_reject" \
        equals 3 bash -c "grep -c 'warn_if_reject reject_spamhaus' /etc/postfix/main.cf"
fi
check "the 3 Spamhaus classes are still in the restrictions" \
    equals 3 bash -c "postconf -n | grep -E '^smtpd_(client|helo|sender)_restrictions' | grep -c reject_spamhaus_"

echo "== Filter-failure action"
check "milter_default_action is ${MRELAY_POSTFIX_MILTER_DEFAULT_ACTION:-tempfail}" \
    equals "${MRELAY_POSTFIX_MILTER_DEFAULT_ACTION:-tempfail}" postconf -h milter_default_action

echo "== Relay recipients"
if [ -n "${MRELAY_POSTFIX_RELAYHOST}" ] && [ -n "${MRELAY_POSTFIX_RELAY_RECIPIENTS}" ]; then
    rr=hash:/etc/postfix/relay_recipients
    check "relay_recipient_maps is set" equals "${rr}" postconf -h relay_recipient_maps
    for r in ${MRELAY_POSTFIX_RELAY_RECIPIENTS} dmarc@${D} tlsrpt@${D} postmaster@${D} abuse@${D}; do
        check "accepted: ${r}" postmap -q "${r}" "${rr}"
    done
    if ! grep -q "^@${D} " /etc/postfix/relay_recipients; then
        check "rejected: an unknown address at ${D}" bash -c "! postmap -q mrelay-unknown-$$@${D} ${rr}"
    fi
else
    check "no recipient list: relay_recipient_maps unset" equals "" postconf -h relay_recipient_maps
fi

echo "== DMARC report mailbox limits"
check "report save script has the size and folder limits" \
    bash -c "grep -q 'exit 75' /etc/postfix/dmarc_mail_save.sh && grep -q 'over 1 MB' /etc/postfix/dmarc_mail_save.sh"
check "reports kept 90 days" grep -q -- '-mtime +90' /etc/cron.d/opendmarc-clean-up

echo "== Rate limits"
check "connection rate 30/min" equals 30 postconf -h smtpd_client_connection_rate_limit
check "message rate 30/min" equals 30 postconf -h smtpd_client_message_rate_limit
check "10 connections per client" equals 10 postconf -h smtpd_client_connection_count_limit
check "recipient rate 100/min" equals 100 postconf -h smtpd_client_recipient_rate_limit
check "new TLS session rate 20/min" equals 20 postconf -h smtpd_client_new_tls_session_rate_limit

echo "== Outgoing TLS"
check "smtp_tls_security_level = may" equals may postconf -h smtp_tls_security_level
check "CA path set" equals /etc/ssl/certs postconf -h smtp_tls_CApath

echo "== Log permissions"
if pgrep -x rsyslogd >/dev/null; then   # set up by rsyslogd.sh at start
    check "/var/log is 770 root:syslog" equals "770 root:syslog" stat -c '%a %U:%G' /var/log
    check "no log file readable by others" bash -c '[ -z "$(find /var/log -type f -perm /o=r -print -quit)" ]'
fi
check "rsyslog creates files 0640" grep -q '^\$FileCreateMode 0640' /etc/rsyslog.conf

echo "== Fixed service IDs"
check "postfix uid 2501"     uid_is postfix 2501
check "postdrop gid 2502"    gid_is postdrop 2502
check "opendkim uid 2503"    uid_is opendkim 2503
check "opendmarc uid 2504"   uid_is opendmarc 2504
check "policyd-spf uid 2505" uid_is policyd-spf 2505
check "syslog uid 2506"      uid_is syslog 2506
check "no files left with an old service ID" \
    bash -c '[ -z "$(find / /var/spool/postfix /var/log /etc/opendkim -xdev \( -uid 101 -o -uid 102 -o -uid 103 -o -uid 104 -o -uid 105 \) -print -quit 2>/dev/null)" ]'

check "postqueue/postdrop keep set-gid postdrop" \
    bash -c 'for f in /usr/sbin/postqueue /usr/sbin/postdrop; do [ -g "$f" ] && [ "$(stat -c %G "$f")" = postdrop ] || exit 1; done'

echo "== STARTTLS required"
check "postfix.sh waits for a certificate unless MRELAY_POSTFIX_REQUIRE_TLS=0" \
    grep -q 'tls_required && ! tls_ready' /supervisord/postfix.sh
check "cert-watch stops Postfix when the certificate disappears" \
    grep -q 'supervisorctl stop postfix' /supervisord/cert-watch.sh

echo "== Certificates come from mrelay_certs"
check "certbot is not installed" bash -c '! command -v certbot'
check "no certbot cron job" test ! -e /etc/cron.d/certbot
check "relay-status is a supervisord program" grep -q '^\[program:relay-status\]' /etc/supervisor/supervisord.conf
check "cert-watch is a supervisord program" grep -q '^\[program:cert-watch\]' /etc/supervisor/supervisord.conf
tls_dir="/etc/letsencrypt/live/${D}"
if [ -r "${tls_dir}/fullchain.pem" ]
then
    check "certificate present: STARTTLS offered" equals may postconf -h smtpd_tls_security_level
    check "certificate path is ${tls_dir}" equals "${tls_dir}/fullchain.pem" postconf -h smtpd_tls_cert_file
else
    check "no certificate yet: STARTTLS off, Postfix still configured" equals none postconf -h smtpd_tls_security_level
fi

echo "== Logging"
check "Postfix logs through syslog (no maillog_file)" equals "" postconf -h maillog_file

echo "== Restarts are idempotent"
check "master.cf has policyd-spf once" equals 1 grep -c '^policyd-spf ' /etc/postfix/master.cf
check "master.cf has dmarc_transport once" equals 1 grep -c '^dmarc_transport ' /etc/postfix/master.cf

echo
if [ "${failed}" -eq 0 ]; then echo "ALL PASSED"; else echo "${failed} FAILED"; fi
exit "${failed}"
