#!/bin/bash
# L1 checks for the mrelay_web image: a throwaway container with the
# example.test domain, the production restrictions, self-signed certificates
# and fake status files. No published ports; requests are made from inside.
cd "$(dirname "$0")/.." || exit 1

IMG=mrelay_web:test
NAME="mrelay_web_l1_$$"
T=$(mktemp -d)
GID=$(id -g)
failed=0

function check
{
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "PASS  ${desc}"
    else echo "FAIL  ${desc}"; failed=$((failed + 1)); fi
}
function in_box { docker exec "${NAME}" sh -c "$1"; }
function cleanup { docker rm -f "${NAME}" >/dev/null 2>&1; rm -rf "${T}"; }
trap cleanup EXIT

function selfsigned  # dir, CN
{
    mkdir -p "$1"
    openssl req -x509 -newkey rsa:2048 -nodes -days 60 -subj "/CN=$2" \
        -keyout "$1/privkey.pem" -out "$1/fullchain.pem" 2>/dev/null
    chmod 640 "$1/privkey.pem"
}

function fresh_status
{
    echo "$(date -u +%FT%TZ) OK" > "${T}/status/relay/status.txt"
    echo "$(date -u +%FT%TZ) OK ${1:-60}d" > "${T}/status/certs/certs.txt"
}

echo "== mrelay_web image"
docker build -q -t "${IMG}" ./web >/dev/null || { echo "FAIL  build"; exit 1; }

mkdir -p "${T}/sites/www.example.test" "${T}/sites/other.test" "${T}/sites/nocert.test" \
    "${T}/acme/.well-known/acme-challenge" "${T}/status/relay" "${T}/status/certs"
selfsigned "${T}/le/live/example.test" example.test
echo '<title>Main</title>main site' > "${T}/sites/www.example.test/index.html"
echo '<title>Main</title>other site' > "${T}/sites/other.test/index.html"
# Operator page for the mail hostname, with a security.txt
mkdir -p "${T}/sites/mx.example.test/.well-known"
echo '<title>mx</title>operator page' > "${T}/sites/mx.example.test/index.html"
printf 'Contact: mailto:postmaster@example.test\nExpires: 2030-01-01T00:00:00Z\n' \
    > "${T}/sites/mx.example.test/.well-known/security.txt"
echo "sub_filter '<title>Main</title>' '<title>Other</title>'; sub_filter_once on;" \
    > "${T}/sites/other.test.conf"
echo token123 > "${T}/acme/.well-known/acme-challenge/token123"
fresh_status
chmod -R go+rX "${T}"; chmod 640 "${T}/le/live/example.test/privkey.pem"

ENV=(-e MRELAY_POSTFIX_DOMAIN=example.test -e MRELAY_POSTFIX_HOSTNAME=mx.example.test
     -e "MRELAY_POSTFIX_CERTBOT_EXTRA_DOMAINS=www.example.test mta-sts.example.test"
     -e "MRELAY_WEB_SITES=www.example.test other.test" -e MRELAY_WEB_ACME_DOMAINS=other.test
     -e MRELAY_POSTFIX_MTA_STS_MODE=testing -e MRELAY_WEB_WATCH_INTERVAL=2
     -e MRELAY_WEB_STATUS_TOKEN=test-token-0123456789)
TOKEN=test-token-0123456789
HARDENING=(--user 101:101 --group-add "${GID}" --cap-drop ALL
           --security-opt no-new-privileges:true --read-only
           --tmpfs /tmp:uid=101,gid=101,mode=0700
           --tmpfs /etc/nginx/conf.d:uid=101,gid=101,mode=0755
           --tmpfs /run/mrelay-web:uid=101,gid=101,mode=0755
           --memory 128m --pids-limit 64)
MOUNTS=(-v "${T}/le:/etc/letsencrypt:ro" -v "${T}/sites:/srv/www/sites:ro"
        -v "${T}/acme:/srv/www/acme:ro" -v "${T}/status:/srv/status:ro")

# A status token that is too short must stop the container with a message
out=$(docker run --rm "${HARDENING[@]}" "${MOUNTS[@]}" "${ENV[@]}" \
      -e MRELAY_WEB_STATUS_TOKEN=short "${IMG}" 2>&1)
check "too short status token: refused with a clear message" \
    bash -c "grep -q 'MRELAY_WEB_STATUS_TOKEN must be' <<< \"\$1\"" _ "${out}"

# A site with no certificate source must stop the container with a message
out=$(docker run --rm "${HARDENING[@]}" "${MOUNTS[@]}" "${ENV[@]}" \
      -e "MRELAY_WEB_SITES=www.example.test nocert.test" "${IMG}" 2>&1)
check "site without certificate source: refused with a clear message" \
    bash -c "grep -q \"no certificate for 'nocert.test'\" <<< \"\$1\"" _ "${out}"

docker run -d --name "${NAME}" "${HARDENING[@]}" "${MOUNTS[@]}" "${ENV[@]}" "${IMG}" >/dev/null \
    || { echo "FAIL  start"; exit 1; }
for _ in $(seq 20); do sleep 1; in_box 'wget -qO- http://127.0.0.1:8080/healthz' >/dev/null 2>&1 && break; done

check "healthcheck answers" in_box 'wget -qO- http://127.0.0.1:8080/healthz | grep -q ok'
check "runs as 101, read-only root" bash -c "! docker exec ${NAME} touch /etc/x"
check "no secrets in the environment" bash -c "! docker exec ${NAME} env | grep -qE 'CF_API|SPAMHAUS'"

check "site 200 with HSTS and nosniff" bash -c \
    "docker exec ${NAME} curl -sk -D- -o /dev/null --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/ | tr -d '\r' | grep -q '^HTTP/1.1 200' && docker exec ${NAME} curl -sk -D- -o /dev/null --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/ | grep -qi '^strict-transport-security' && docker exec ${NAME} curl -sk -D- -o /dev/null --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/ | grep -qi '^x-content-type-options: nosniff'"
check "no Server header" bash -c \
    "! docker exec ${NAME} curl -sk -D- -o /dev/null --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/ | grep -qi '^server:'"
# reply <expected code> <curl args...>: status kept, nothing names nginx
function reply
{
    local code="$1"; shift
    local out; out=$(docker exec "${NAME}" curl -sk -D- "$@" 2>/dev/null | tr -d '\r')
    grep -q "^HTTP/1.1 ${code} " <<< "${out}" && ! grep -qi nginx <<< "${out}"
}
check "404 page does not name nginx" reply 404 --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/missing
check "403 (POST) page does not name nginx" reply 403 -X POST --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/
check "413 (large body) page does not name nginx" reply 413 -X POST --data-binary @/etc/nginx/mime.types --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/
check "400 (plain HTTP on the HTTPS port) does not name nginx" reply 400 --resolve www.example.test:8443:127.0.0.1 http://www.example.test:8443/
check "301 redirect does not name nginx, Location kept" bash -c \
    "docker exec ${NAME} curl -s -D- --resolve www.example.test:8080:127.0.0.1 http://www.example.test:8080/x | tr -d '\r' | grep -q '^Location: https://www.example.test/x' && ! docker exec ${NAME} curl -s -D- --resolve www.example.test:8080:127.0.0.1 http://www.example.test:8080/x | grep -qi nginx"
check "per-site snippet applied (title swapped)" bash -c "docker exec ${NAME} curl -sk --resolve other.test:8443:127.0.0.1 https://other.test:8443/ | grep -q '<title>Other</title>'"
check "HTTP-01 site without its certificate yet: placeholder" bash -c \
    "docker exec ${NAME} curl -skv --resolve other.test:8443:127.0.0.1 https://other.test:8443/ 2>&1 | grep -q 'CN=mrelay-placeholder'"
check "POST refused (403)" bash -c "[ \"\$(docker exec ${NAME} curl -sk -o /dev/null -w '%{http_code}' -X POST --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/)\" = 403 ]"
check "unknown hostname: TLS handshake refused" bash -c \
    "! docker exec ${NAME} curl -sk -m 5 --resolve unknown.test:8443:127.0.0.1 https://unknown.test:8443/"
check "unknown hostname on HTTP: no answer" bash -c \
    "! docker exec ${NAME} curl -s -m 5 --resolve unknown.test:8080:127.0.0.1 http://unknown.test:8080/"
check "HTTP redirects to HTTPS (301)" bash -c \
    "docker exec ${NAME} curl -s -D- -o /dev/null --resolve www.example.test:8080:127.0.0.1 http://www.example.test:8080/x | tr -d '\r' | grep -q '^Location: https://www.example.test/x'"
check "ACME challenge served over plain HTTP" bash -c \
    "[ \"\$(docker exec ${NAME} curl -s --resolve other.test:8080:127.0.0.1 http://other.test:8080/.well-known/acme-challenge/token123)\" = token123 ]"
# mx <path> [curl args]: status, headers (without Date) and body of a request
# to the mail hostname, as one text
function mx { docker exec "${NAME}" curl -sk -D- --resolve mx.example.test:8443:127.0.0.1 "${@:2}" "https://mx.example.test:8443$1" | tr -d '\r' | grep -vi '^date:'; }
function blank { local r; r=$(mx "$@"); grep -q '^HTTP/1.1 200 ' <<< "$r" && [ -z "$(sed '1,/^$/d' <<< "$r")" ]; }
function page { local r; r=$(mx "$@"); grep -q '^HTTP/1.1 200 ' <<< "$r" && grep -q 'operator page' <<< "$r"; }
check "mail hostname: / shows the operator page" page /
check "mail hostname: any other path shows the same page" \
    bash -c '[ "$1" = "$2" ]' _ "$(mx /wp-login.php)" "$(mx /)"
check "mail hostname: security.txt served as text/plain" bash -c \
    "docker exec ${NAME} curl -sk -D- --resolve mx.example.test:8443:127.0.0.1 https://mx.example.test:8443/.well-known/security.txt | tr -d '\r' | grep -q '^Content-Type: text/plain' && docker exec ${NAME} curl -sk --resolve mx.example.test:8443:127.0.0.1 https://mx.example.test:8443/.well-known/security.txt | grep -q '^Contact: mailto:postmaster@'"
check "MTA-STS policy: text/plain, mode testing, mx" bash -c \
    "docker exec ${NAME} curl -sk -D- --resolve mta-sts.example.test:8443:127.0.0.1 https://mta-sts.example.test:8443/.well-known/mta-sts.txt | tr -d '\r' | grep -q '^Content-Type: text/plain' && docker exec ${NAME} curl -sk --resolve mta-sts.example.test:8443:127.0.0.1 https://mta-sts.example.test:8443/.well-known/mta-sts.txt | tr -d '\r' | grep -q '^mx: mx.example.test' "
check "MTA-STS host: robots.txt disallows everything" bash -c \
    "docker exec ${NAME} curl -sk --resolve mta-sts.example.test:8443:127.0.0.1 https://mta-sts.example.test:8443/robots.txt | tr -d '\r' | grep -qx 'Disallow: /'"
check "MTA-STS id is stable and 20 characters" bash -c \
    "a=\$(docker exec ${NAME} /mta-sts-policy.sh --id); b=\$(docker exec ${NAME} /mta-sts-policy.sh --id); [ \"\$a\" = \"\$b\" ] && [ \${#a} = 20 ]"

function status_is { sleep 5; docker exec "${NAME}" curl -sk --resolve mx.example.test:8443:127.0.0.1 -H "Authorization: Bearer ${TOKEN}" https://mx.example.test:8443/status | grep -qE "$1"; }
fresh_status
check "/status OK with fresh relay and certificate status" status_is ' OK$'
check "with a token, /status without the header is exactly like /" \
    bash -c '[ "$1" = "$2" ]' _ "$(mx /status)" "$(mx /)"
check "wrong token: exactly like /" \
    bash -c '[ "$1" = "$2" ]' _ "$(mx /status -H 'Authorization: Bearer wrong-token-0123456789')" "$(mx /)"
check "/status without the header: the operator page" page /status
check "the token is not in the access log" bash -c "! docker logs ${NAME} 2>&1 | grep -q '${TOKEN}'"
echo "$(date -u +%FT%TZ) ERROR relay relay.example.test:25 unreachable" > "${T}/status/relay/status.txt"
check "/status ERROR when the relay is unreachable" status_is 'ERROR relay .*unreachable'
fresh_status 10
check "/status ERROR when the certificate expires in < 14 days" status_is 'ERROR certificate expires in 10d'
fresh_status; touch -d '10 minutes ago' "${T}/status/relay/status.txt"
check "/status ERROR when the relay status is stale" status_is 'ERROR relay status stale'

# Renewal: a new certificate must be served without a restart
selfsigned "${T}/le/live/example.test.new" renewed.example.test
mv "${T}/le/live/example.test.new/fullchain.pem" "${T}/le/live/example.test/fullchain.pem"
mv "${T}/le/live/example.test.new/privkey.pem" "${T}/le/live/example.test/privkey.pem"
rmdir "${T}/le/live/example.test.new"
sleep 6
check "renewed certificate served without restart" bash -c \
    "docker exec ${NAME} curl -skv --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/ 2>&1 | grep -q 'CN=renewed.example.test'"

# Without an operator page: the mail hostname answers with an empty page
rm -rf "${T}/sites/mx.example.test"
docker exec "${NAME}" /render.sh --reload >/dev/null 2>&1
check "no operator page: / is 200 with an empty page" blank /
check "no operator page: any other path is 200 with an empty page" blank /wp-login.php
check "no operator page: /status without the header is exactly like /" \
    bash -c '[ "$1" = "$2" ]' _ "$(mx /status)" "$(mx /)"
check "no operator page: /status with the token still works" status_is ' (OK|ERROR)'

check "rate limit: a fast burst gets 503s" bash -c \
    "docker exec ${NAME} sh -c 'for i in \$(seq 40); do curl -sk -o /dev/null -w \"%{http_code}\n\" --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/; done' | grep -q 503"
check "503 (rate limited) page does not name nginx" bash -c \
    "docker exec ${NAME} sh -c 'for i in \$(seq 40); do curl -sk --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/missing; done' | grep -q '^503' && ! docker exec ${NAME} sh -c 'for i in \$(seq 40); do curl -sk -D- --resolve www.example.test:8443:127.0.0.1 https://www.example.test:8443/missing; done' | grep -qi nginx"

echo
if [ "${failed}" -eq 0 ]; then echo "ALL PASSED"; else echo "${failed} FAILED"; fi
exit "${failed}"
