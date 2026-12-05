#!/bin/bash
# L2 SMTP tests, run on the host against the live mrelay_postfix (localhost:25).
# Non-interactive: prints PASS/FAIL per case and exits with the number of
# failures. Connections from the host arrive from the Docker gateway, so the
# client/HELO checks are skipped; sender, recipient, SPF and milters apply.
#
# Required:  MRELAY_POSTFIX_DOMAIN, MRELAY_TEST_RCPT (a real mailbox there)
# Optional:  MRELAY_TEST_SENDER_DOMAIN  a domain you control with an A/MX
#            record and neutral SPF (v=spf1 ?all); enables the delivery case

D="${MRELAY_POSTFIX_DOMAIN:?MRELAY_POSTFIX_DOMAIN is not set}"
RCPT="${MRELAY_TEST_RCPT:?MRELAY_TEST_RCPT is not set (a real mailbox at ${D})}"
SENDER_DOMAIN="${MRELAY_TEST_SENDER_DOMAIN:-}"
SERVER=127.0.0.1:25
failed=0
OUT=$(mktemp)

function smtp  # swaks arguments...
{
    swaks --server "${SERVER}" --helo mrelay-test.invalid \
        --header "Subject: mrelay test $(date -u +%FT%TZ)" \
        --body "Sent by mrelay postfix/test.sh" "$@" >"${OUT}" 2>&1
}

function expect  # accept|reject, description, swaks arguments...
{
    local want="$1" desc="$2"; shift 2
    smtp "$@"; local rc=$?
    if { [ "${want}" = accept ] && [ ${rc} -eq 0 ]; } ||
       { [ "${want}" = reject ] && [ ${rc} -ne 0 ]; }
    then
        echo "PASS  ${desc}"
    else
        echo "FAIL  ${desc} (expected ${want}, swaks exit ${rc})"
        grep -E '^ *<~?\*? *[45][0-9][0-9]' "${OUT}" | tail -n 2 | sed 's/^/        /'
        failed=$((failed + 1))
    fi
}

echo "== Relay and spoofing"
expect reject "outsider spoofing root@localhost" \
    --from root@localhost --to root@localhost
expect reject "outsider using our own domain as envelope sender (fix A)" \
    --from "postmaster@${D}" --to "${RCPT}"
expect reject "open relay to an outside domain" \
    --from "test@${SENDER_DOMAIN:-example.org}" --to postmaster@example.com
expect reject "spoofing a domain with strict SPF/DMARC (microsoft.com)" \
    --from john.doe@microsoft.com --to "${RCPT}"

echo "== Delivery"
if [ -n "${SENDER_DOMAIN}" ]
then
    expect accept "outside sender to ${RCPT}" \
        --from "mrelay-test@${SENDER_DOMAIN}" --to "${RCPT}"
    expect accept "DMARC report mailbox dmarc@${D}" \
        --from "mrelay-test@${SENDER_DOMAIN}" --to "dmarc@${D}"
else
    echo "SKIP  delivery cases (set MRELAY_TEST_SENDER_DOMAIN)"
fi

echo "== TLS"
if swaks --server "${SERVER}" --helo mrelay-test.invalid --quit-after EHLO 2>&1 | grep -q STARTTLS
then
    echo "PASS  STARTTLS offered"
    expect accept "TLS handshake" --tls --quit-after TLS --to "${RCPT}"
else
    echo "FAIL  STARTTLS not offered (no certificate from mrelay_certs yet?)"
    failed=$((failed + 1))
fi

echo "== Inside the container (DKIM signing path)"
if docker exec mrelay_postfix bash -c "echo 'Sent by mrelay postfix/test.sh' | mail -s 'mrelay test (internal)' '${RCPT}'"
then echo "PASS  internal mail to ${RCPT} queued"
else echo "FAIL  internal mail to ${RCPT}"; failed=$((failed + 1))
fi

rm -f "${OUT}"
echo
if [ "${failed}" -eq 0 ]; then echo "ALL PASSED"; else echo "${failed} FAILED"; fi
exit "${failed}"
