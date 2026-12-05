#!/bin/sh
# The only place the MTA-STS policy text and its id are computed.
#   mta-sts-policy.sh        print the policy (RFC 8461)
#   mta-sts-policy.sh --id   print the id for the _mta-sts TXT record
# The id is derived from the policy text, so it changes whenever the policy does.
set -eu
MODE="${MRELAY_POSTFIX_MTA_STS_MODE:-}"
case "$MODE" in
    testing) MAX_AGE=86400 ;;
    enforce) MAX_AGE=604800 ;;
    *) echo "MRELAY_POSTFIX_MTA_STS_MODE must be testing or enforce" >&2; exit 1 ;;
esac
policy() {
    printf 'version: STSv1\r\nmode: %s\r\nmx: %s\r\nmax_age: %s\r\n' \
        "$MODE" "${MRELAY_POSTFIX_HOSTNAME:?}" "$MAX_AGE"
}
if [ "${1:-}" = "--id" ]; then
    policy | sha256sum | cut -c1-20
else
    policy
fi
