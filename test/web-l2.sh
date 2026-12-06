#!/bin/bash
# L2 checks against the running mrelay_web, from the host (make web.test).
# Uses the configured ports, so it also works while testing on other ports
# (MRELAY_WEB_HTTP_PORT / MRELAY_WEB_HTTPS_PORT) next to another web server.

H="${MRELAY_POSTFIX_HOSTNAME:?}"
D="${MRELAY_POSTFIX_DOMAIN:?}"
HTTP="${MRELAY_WEB_HTTP_PORT:-80}"
HTTPS="${MRELAY_WEB_HTTPS_PORT:-443}"
# make exports .env values with their quotes ("a b"): strip them
unquote() { local v="$1"; v="${v#[\"\']}"; echo "${v%[\"\']}"; }
SITES=$(unquote "${MRELAY_WEB_SITES:-}")
ACME_DOMAINS=$(unquote "${MRELAY_WEB_ACME_DOMAINS:-}")
TOKEN=$(unquote "${MRELAY_WEB_STATUS_TOKEN:-}")
AUTH=(); [ -n "${TOKEN}" ] && AUTH=(-H "Authorization: Bearer ${TOKEN}")
failed=0

function check
{
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "PASS  ${desc}"
    else echo "FAIL  ${desc}"; failed=$((failed + 1)); fi
}
# Real certificate validation, except for HTTP-01 names (placeholder until issued)
function get { curl -s -m 10 --resolve "$1:${HTTPS}:127.0.0.1" "${@:3}" "https://$1:${HTTPS}$2"; }
function code { get "$1" "$2" -o /dev/null -w '%{http_code}' "${@:3}"; }
function is_acme { for a in ${ACME_DOMAINS}; do [ "$a" = "$1" ] && return 0; done; return 1; }

echo "== mrelay_web on ports ${HTTP}/${HTTPS}"
check "container healthy" bash -c "[ \"\$(docker inspect -f '{{.State.Health.Status}}' mrelay_web)\" = healthy ]"
for s in ${SITES}; do
    k=; is_acme "$s" && k=-k
    check "$s: 200" bash -c "[ \"\$(curl -s -m 10 $k --resolve $s:${HTTPS}:127.0.0.1 -o /dev/null -w '%{http_code}' https://$s:${HTTPS}/)\" = 200 ]"
    check "$s: HSTS and nosniff" bash -c "curl -s -m 10 $k -D- -o /dev/null --resolve $s:${HTTPS}:127.0.0.1 https://$s:${HTTPS}/ | grep -ci -e '^strict-transport-security' -e '^x-content-type-options: nosniff' | grep -q 2"
    check "$s: http redirects to https" bash -c "curl -s -m 10 -D- -o /dev/null --resolve $s:${HTTP}:127.0.0.1 http://$s:${HTTP}/x | tr -d '\r' | grep -q '^Location: https://$s/x'"
    check "$s: POST refused" bash -c "[ \"\$(curl -s -m 10 $k -X POST --resolve $s:${HTTPS}:127.0.0.1 -o /dev/null -w '%{http_code}' https://$s:${HTTPS}/)\" = 403 ]"
    if is_acme "$s"; then
        check "$s: own certificate issued (not the placeholder)" \
            bash -c "! curl -skv -m 10 --resolve $s:${HTTPS}:127.0.0.1 https://$s:${HTTPS}/ 2>&1 | grep -q mrelay-placeholder"
    fi
done
if [ "${MRELAY_WEB_STATUS:-1}" = 1 ]; then
    check "/status is OK" bash -c "curl -s -m 10 \"\$@\" --resolve $H:${HTTPS}:127.0.0.1 https://$H:${HTTPS}/status | grep -qE ' OK$'" _ "${AUTH[@]}"
    if [ -n "${TOKEN}" ]; then
        check "/status without the header: exactly like /" bash -c '[ "$1" = "$2" ]' _ \
            "$(curl -s -m 10 -D- --resolve $H:${HTTPS}:127.0.0.1 https://$H:${HTTPS}/status | tr -d '\r' | grep -vi '^date:')" \
            "$(curl -s -m 10 -D- --resolve $H:${HTTPS}:127.0.0.1 https://$H:${HTTPS}/ | tr -d '\r' | grep -vi '^date:')"
    fi
    check "$H/: 200 (operator page or empty page)" bash -c "[ \"\$(curl -s -m 10 --resolve $H:${HTTPS}:127.0.0.1 -o /dev/null -w '%{http_code}' https://$H:${HTTPS}/)\" = 200 ]"
fi
if [ -n "${MRELAY_POSTFIX_MTA_STS_MODE:-}" ]; then
    check "MTA-STS policy served, matches the container" bash -c \
        "[ \"\$(curl -s -m 10 --resolve mta-sts.$D:${HTTPS}:127.0.0.1 https://mta-sts.$D:${HTTPS}/.well-known/mta-sts.txt)\" = \"\$(docker exec mrelay_web /mta-sts-policy.sh)\" ]"
fi
check "unknown hostname: TLS handshake refused" \
    bash -c "! curl -sk -m 10 --resolve unknown.invalid:${HTTPS}:127.0.0.1 https://unknown.invalid:${HTTPS}/"

echo
if [ "${failed}" -eq 0 ]; then echo "ALL PASSED"; else echo "${failed} FAILED"; fi
exit "${failed}"
