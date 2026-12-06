#!/bin/bash

set -e  # exit on error
trap 'echo "Error on line $LINENO"' ERR

source /supervisord/common.sh  # common functions

# Potfix chroot jail (for readability)
POSTFIX_CHROOT=/var/spool/postfix

# Add resolv.conf to Postfix chroot jail
mkdir -p ${POSTFIX_CHROOT}/etc
cp /etc/resolv.conf ${POSTFIX_CHROOT}/etc/resolv.conf

# In the main.cf file, the following defaults rules apply:
# mydomain => Defaults to $myhostname (without subdomain.)
# myhostname => Defaults to FQDN gethostname() !!!
# myorigin => Default to $myhostname (FQDN)

log "Setting up Postfix..."

# Overwrite main.cf with template postfix-main.conf
cp /etc/postfix/postfix-main.conf /etc/postfix/main.cf

# Spamhaus: senders on the blocklists are rejected (default) or only logged
# ("warn", reject_warning in mail.log). Only logging lets known spam sources
# through. The template has every Spamhaus check wrapped in warn_if_reject;
# "reject" removes that prefix.
spamhaus_mode="${MRELAY_POSTFIX_SPAMHAUS_MODE:-reject}"
case "${spamhaus_mode}" in
    reject) sed -i 's/warn_if_reject reject_spamhaus_/reject_spamhaus_/' /etc/postfix/main.cf ;;
    warn)   log "WARNING: MRELAY_POSTFIX_SPAMHAUS_MODE=warn, Spamhaus listings are only logged" ;;
    *)      log "ERROR: MRELAY_POSTFIX_SPAMHAUS_MODE must be 'reject' or 'warn', not '${spamhaus_mode}'"
            exit 1 ;;
esac

# Restore the packaged master.cf: entries are appended below on every start,
# so a container restart would otherwise duplicate them
[ -f /etc/postfix/master.cf.orig ] || cp /etc/postfix/master.cf /etc/postfix/master.cf.orig
cp /etc/postfix/master.cf.orig /etc/postfix/master.cf

# Set the hostname to the specified FQDN (gethostname() could be useless)
postconf -e "MRELAY_POSTFIX_HOSTNAME=${MRELAY_POSTFIX_HOSTNAME}"
postconf -e 'myhostname = $MRELAY_POSTFIX_HOSTNAME'

# Do not use FQDN in FROM for outgoing mails (e.g @mail.domain.com)
postconf -e 'myorigin = $mydomain'
postconf -e 'masquerade_domains = $mydomain'  # Mask to: @domain.com

# Conditionally set the relayhost
pubdoms='$mydomain, $myhostname'  # public domains
locdoms='localhost, localhost.localdomain, 127.0.0.1'  # local domains
if [ -z "${MRELAY_POSTFIX_RELAYHOST}" ]
then
    # Act as primary MX

    postconf -e "mydestination = $pubdoms, $locdoms"
else
    # Act as relay MX
    postconf -e "MRELAY_POSTFIX_RELAYHOST=${MRELAY_POSTFIX_RELAYHOST}"
    postconf -e "mydestination = $locdoms" # local delivered
    postconf -e "relay_domains = $pubdoms" # authorized relays
    postconf -e 'relayhost = $MRELAY_POSTFIX_RELAYHOST'

    # Accept only known recipients. Without a list every address is
    # accepted and relayed, and spam to invented addresses ends as bounces
    # from the home server. Unknown ones are rejected during the SMTP
    # conversation (no bounce later). "@domain" accepts the whole domain.
    # mrelay's own mailboxes, postmaster@ (RFC 5321) and abuse@ (RFC 2142,
    # where platforms send complaints) are always added.
    if [ -n "${MRELAY_POSTFIX_RELAY_RECIPIENTS}" ]
    then
        rr=/etc/postfix/relay_recipients
        : > "${rr}"
        for r in ${MRELAY_POSTFIX_RELAY_RECIPIENTS}
        do
            case "$r" in
                *@*) echo "$r OK" >> "${rr}" ;;
                *)   log "ERROR: MRELAY_POSTFIX_RELAY_RECIPIENTS: '$r' is not an address or @domain"
                     exit 1 ;;
            esac
        done
        for a in dmarc tlsrpt postmaster abuse
        do
            echo "${a}@${MRELAY_POSTFIX_DOMAIN} OK" >> "${rr}"
        done
        sort -u -o "${rr}" "${rr}"
        postmap "hash:${rr}"
        postconf -e "relay_recipient_maps = hash:${rr}"
        log "Relay recipients: $(cut -d' ' -f1 "${rr}" | tr '\n' ' ')"
    else
        log "WARNING: MRELAY_POSTFIX_RELAY_RECIPIENTS is empty, mail to any address at the relayed domains is accepted"
    fi
fi

# TLS certificate (issued by the mrelay_certs container, mounted read-only)
configure_tls

# https://www.spamhaus.org/organization/dnsblusage/
# https://www.spamhaus.org/whitepapers/dnsbl_function/
# https://docs.spamhaus.com/datasets/docs/source/40-real-world-usage/index.html
classes="reject_spamhaus_client, reject_spamhaus_helo, reject_spamhaus_sender"
postconf -e "smtpd_restriction_classes = $classes"
if [ -z "${MRELAY_POSTFIX_SPAMHAUS_KEY}" ]
then
    # A restriction class may not be empty (smtpd stops with "needs a
    # definition"): without a key each class is a no-op lookup instead
    postconf -e "reject_spamhaus_client = check_client_access static:dunno"
    postconf -e "reject_spamhaus_helo = check_client_access static:dunno"
    postconf -e "reject_spamhaus_sender = check_client_access static:dunno"
else
    sph='dq.spamhaus.net'
    zen="${MRELAY_POSTFIX_SPAMHAUS_KEY}.zen.${sph}"
    dbl="${MRELAY_POSTFIX_SPAMHAUS_KEY}.dbl.${sph}"
    zrd="${MRELAY_POSTFIX_SPAMHAUS_KEY}.zrd.${sph}"
    cat - >> /etc/postfix/main.cf <<EOF
reject_spamhaus_client = 
    , reject_rbl_client ${zen}=127.0.0.[2..11]
    , reject_rhsbl_reverse_client ${dbl}=127.0.1.[2..99]
    , reject_rhsbl_reverse_client ${zrd}=127.0.2.[2..24]
reject_spamhaus_helo =
    , reject_rhsbl_helo ${dbl}=127.0.1.[2..99]
    , reject_rhsbl_helo ${zrd}=127.0.2.[2..24]
reject_spamhaus_sender =
    , reject_rhsbl_sender ${dbl}=127.0.1.[2..99]
    , reject_rhsbl_sender ${zrd}=127.0.2.[2..24]
EOF
fi

# Allow localhost to send mails (e.g. from/to 'root@localhost')
# See smtpd_*_restrictions in /etc/postfix/main.cf
cat - > /etc/postfix/access_localhost_unrestricted <<EOF
127.0.0.1 OK
::1 OK
EOF
postmap /etc/postfix/access_localhost_unrestricted

# Allow the specified private networks to send mails (e.g. client wo/FQDN)
# See smtpd_*_restrictions in /etc/postfix/main.cf
cat - > /etc/postfix/access_private_networks_unrestricted <<EOF
10.0.0.0/8 OK
172.16.0.0/12 OK
192.168.0.0/16 OK
EOF

# Avoid external MAIL FROM (envelope sender) spoofing
cat -> /etc/postfix/access_sender_no_spoofing <<EOF
${MRELAY_POSTFIX_DOMAIN} REJECT "No spoofing"
${MRELAY_POSTFIX_HOSTNAME} REJECT "No spoofing"
EOF
postmap /etc/postfix/access_sender_no_spoofing

# Add SPF Policy python script to Postfix programs
# See smtpd_*_restrictions in /etc/postfix/main.cf
cat - >> /etc/postfix/master.cf <<EOF
#
# SPF Policy Check
#
policyd-spf  unix  -       n       n       -       0       spawn
    user=policyd-spf argv=/usr/bin/policyd-spf
EOF

# Save DMARC email reports to folder
# for later processing by OpenDMARC
dmarc_reports_dir=${POSTFIX_CHROOT}/opendmarc
mkdir -p ${dmarc_reports_dir}
chmod 770 ${dmarc_reports_dir}
chown -R opendmarc:opendmarc ${dmarc_reports_dir}

# Limits for the DMARC report mailbox: anyone can send mail to dmarc@, and
# every message is saved to disk, so without limits it can fill the disk.
#  - message over 1 MB: dropped and logged, exit 0 (an error would bounce to
#    a possibly forged sender: backscatter). Real reports are small.
#  - folder over 100 MB: exit 75 (EX_TEMPFAIL), Postfix keeps and retries it.
cat - > /etc/postfix/dmarc_mail_save.sh <<EOF
#!/bin/bash
MAX_MESSAGE=\$((1024 * 1024))
MAX_FOLDER_KB=\$((100 * 1024))
dir="${dmarc_reports_dir}"
if [ "\$(du -sk "\$dir" | cut -f1)" -ge "\$MAX_FOLDER_KB" ]; then
    echo "report folder full (100 MB), retry later"
    exit 75
fi
ts=\$(date +%Y%m%d_%H%M%S)_\$RANDOM
fp="\$dir/\${ts}_dmarc.eml"
head -c \$((MAX_MESSAGE + 1)) > "\$fp.tmp"
cat > /dev/null   # read the rest, if any
if [ "\$(stat -c %s "\$fp.tmp")" -gt "\$MAX_MESSAGE" ]; then
    rm -f "\$fp.tmp"
    echo "dropped: message over 1 MB"
    exit 0
fi
mv "\$fp.tmp" "\$fp"
echo "to: \$fp"
EOF
chmod +x /etc/postfix/dmarc_mail_save.sh

cat - >> /etc/postfix/master.cf <<EOF
#
# DMARC Reports Save To Folder sScript
#
dmarc_transport unix - n n - - pipe flags=F 
    user=opendmarc argv=/etc/postfix/dmarc_mail_save.sh
EOF

cat - > /etc/postfix/dmarc_transport_map <<EOF
dmarc@${MRELAY_POSTFIX_DOMAIN} dmarc_transport:
EOF
postmap /etc/postfix/dmarc_transport_map
postconf -e "transport_maps = hash:/etc/postfix/dmarc_transport_map"

# Remove Authentication-Results headers that claim to come from this server
# (RFC 8601 section 5): a sender can add a fake "dkim=pass spf=pass" in our
# name, which OpenDMARC and mail clients would trust. Only our own milters
# may add them. header_checks
# runs in cleanup before the milters see the message, so neither OpenDMARC nor
# the final mailbox see forged ones. Headers added by the milters themselves
# are not checked (milter_header_checks is not set).
host_re=$(printf '%s' "${MRELAY_POSTFIX_HOSTNAME}" | sed 's/[.]/\\./g')
printf '/^Authentication-Results:[[:space:]]*%s([[:space:];]|$)/ IGNORE\n' "${host_re}" \
    > /etc/postfix/header_checks
postconf -e "header_checks = regexp:/etc/postfix/header_checks"

# When OpenDKIM or OpenDMARC does not answer, tell senders to retry later
# (tempfail, default). With "accept", a crashed filter lets spoofed mail in
# unchecked.
milter_action="${MRELAY_POSTFIX_MILTER_DEFAULT_ACTION:-tempfail}"
case "${milter_action}" in
    tempfail|accept|reject|quarantine) ;;
    *) log "ERROR: MRELAY_POSTFIX_MILTER_DEFAULT_ACTION must be tempfail, accept, reject or quarantine, not '${milter_action}'"
       exit 1 ;;
esac

# Mail Filters
cat - >> /etc/postfix/main.cf <<EOF
# https://www.postfix.org/MILTER_README.html

# Local filters
# custom_spf_milter=inet:localhost:9010
custom_dkim_milter=inet:localhost:9020
custom_dmarc_milter=inet:localhost:9030

# Enabled mail filters
milter_protocol=6
milter_default_action=${milter_action}
smtpd_milters=\${custom_dkim_milter}, \${custom_dmarc_milter}
non_smtpd_milters=\$smtpd_milters

# To sign Postfix's own bounce messages, enable filtering of 
# internally-generated bounces and don't reject any internally-generated
# bounces with non_smtpd_milters,  header_checks or body_checks
internal_mail_filter_classes=bounce
EOF

# Test mode (make test.config): configuration written, do not start
if [ "${MRELAY_RENDER_ONLY}" = "1" ]
then
    log "Render only: Postfix configured, not starting"
    exit 0
fi

# Do not accept mail in clear text: wait (port 25 closed) until mrelay_certs
# provides a readable certificate
if tls_required && ! tls_ready
then
    waited=0
    while ! tls_ready
    do
        if [ $((waited % 300)) -eq 0 ]
        then
            log "ERROR: no readable certificate in ${MRELAY_TLS_DIR}: Postfix not started, waiting (MRELAY_POSTFIX_REQUIRE_TLS=0 to run without STARTTLS)"
        fi
        sleep 10
        waited=$((waited + 10))
    done
    log "Certificate found after ${waited}s"
    configure_tls
fi

# postfix/postfix-script: fatal: Postfix integrity check failed!
# postsuper: fatal: scan_dir_push: open directory defer: Permission denied
# postfix set-permissions

# Queue files keep their owner's numeric ID across image upgrades: re-own
# anything not owned by root or the current postfix user (fixed IDs), before
# "postfix check" looks at the queue
find "${POSTFIX_CHROOT}" -xdev -path "${POSTFIX_CHROOT}/opendmarc" -prune \
    -o ! -user root ! -user postfix -exec chown -h postfix {} +

# The chroot is on a volume: refresh its copies of the system libraries (DNS
# lookups), /etc files and CA certificates from this image, as the Debian init
# script does. Otherwise they stay from the image that created the volume.
# Newer Postfix packages (Ubuntu 26.04) do this on every start themselves and
# refuse to be called from outside.
CHROOT_SYNC=/usr/lib/postfix/configure-instance.sh
if grep -q 'internal script used by postfix' "${CHROOT_SYNC}"
then
    log "Postfix refreshes its chroot itself at start"
else
    log "Refreshing the Postfix chroot..."
    "${CHROOT_SYNC}" -
fi

log "Checking Postfix config..."
if /usr/sbin/postfix check
then
    log "Postfix config OK"
    # Set permissions (scan_dir_push: open directory defer: Permission denied)
    log "Setting Postfix permissions..."
    # || true: Ignore chown for missing man files
    postfix set-permissions || true
    # Call "postfix stop" when signaled SIGTERM
    trap "{ log 'Stopping postfix'; /usr/sbin/postfix stop; exit 0; }" EXIT
    # Start postfix in foreground mode
    /usr/sbin/postfix -c /etc/postfix start-fg
else
    log "Postfix config error"
    exit 1
fi
