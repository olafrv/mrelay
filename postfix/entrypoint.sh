#!/bin/bash

set -e  # exit on error
trap 'echo "Error on line $LINENO"' ERR

# Only what cron needs. MRELAY_* values are deliberately NOT written here:
# /etc/environment is world-readable and no cron job needs them.
cat - > /etc/environment <<EOF
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
SHELL=/bin/bash
EOF

# Test mode (make test.config): write every config file, start nothing.
if [ "${MRELAY_RENDER_ONLY}" = "1" ]
then
    /supervisord/opendkim.sh
    /supervisord/opendmarc.sh
    /supervisord/postfix.sh
    exit 0
fi

# Start supervisord and services
mkdir -p /var/log/supervisord
exec /usr/bin/supervisord -c /etc/supervisor/supervisord.conf
