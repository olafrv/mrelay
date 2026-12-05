#!/bin/bash

# Fix syslog socket complain in Docker
if [ ! -e /var/spool/postfix/dev/log ]; then
    mkdir -p /var/spool/postfix/dev
    ln -s /dev/log /var/spool/postfix/dev/log
fi

# Kernel facility not available in Docker
sed -i '/imklog/s/^/#/' /etc/rsyslog.conf

# Require for syslog to save logs to /var/log (group write: rsyslog runs as
# syslog and creates new files after rotation). No access for other users on
# the host: mail logs contain addresses and IPs.
chown root:syslog /var/log
chmod 770 /var/log
find /var/log -type f -perm /o=rwx -exec chmod o-rwx {} +

# Log files keep their owner's numeric ID across image upgrades: re-own the
# ones rsyslog writes (it drops privileges to the syslog user)
find /var/log -maxdepth 1 -type f ! -user root -exec chown syslog:adm {} +

# Remove pid file if it exists
[ -f /run/rsyslogd.pid ] && rm /run/rsyslogd.pid

exec /usr/sbin/rsyslogd -n