#!/bin/bash
# L1 checks for the mrelay_certs image: no network, no Cloudflare, no real
# certificates. Uses a temporary folder with a self-signed certificate.
cd "$(dirname "$0")/.." || exit 1

IMG=mrelay_certs:test
failed=0

function check
{
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "PASS  ${desc}"
    else echo "FAIL  ${desc}"; failed=$((failed + 1)); fi
}

function as_root  # shell command, run as root with the test folder at /v
{
    docker run --rm --user 0 --entrypoint sh -v "${TMP}:/v" "${IMG}" -c "$1"
}

echo "== mrelay_certs image"
docker build -q -t "${IMG}" ./certs >/dev/null || { echo "FAIL  build"; exit 1; }
check "runs as uid 2511" test "$(docker run --rm --entrypoint id "${IMG}" -u)" = 2511
check "run.sh has valid syntax" docker run --rm --entrypoint sh "${IMG}" -n /run.sh
check "certbot has the Cloudflare plugin" \
    bash -c "docker run --rm --entrypoint certbot ${IMG} plugins 2>/dev/null | grep -q dns-cloudflare"

TMP=$(mktemp -d)
as_root '
  set -e
  mkdir -p /v/le/archive/example.test /v/le/live/example.test /v/le/accounts /v/status /v/acme /v/logs
  cd /v/le/archive/example.test
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=example.test \
      -keyout privkey1.pem -out cert1.pem 2>/dev/null
  cp cert1.pem fullchain1.pem; chmod 600 privkey1.pem
  for f in cert fullchain privkey; do
      ln -s ../../archive/example.test/${f}1.pem /v/le/live/example.test/${f}.pem
  done
  chmod 700 /v/le/live /v/le/archive /v/le/accounts
  chown -R 2511:2511 /v; chmod 755 /v'

# One cycle without a Cloudflare credential, with the same restrictions as in
# production: it must fail cleanly, still fix permissions, and report ERROR
# with the days left on the existing certificate.
docker run --rm --user 2511:2511 --group-add 2510 --read-only --tmpfs /tmp \
    --cap-drop ALL --security-opt no-new-privileges:true \
    -e MRELAY_POSTFIX_DOMAIN=example.test -e MRELAY_POSTFIX_HOSTNAME=mx.example.test \
    -e MRELAY_POSTFIX_CERTBOT_EMAIL=test@example.test \
    -v "${TMP}/le:/etc/letsencrypt" -v "${TMP}/logs:/var/log/letsencrypt" \
    -v "${TMP}/acme:/srv/www/acme" -v "${TMP}/status:/srv/status" \
    "${IMG}" once >/dev/null 2>&1
rc=$?

check "cycle without credential exits non-zero" test "${rc}" -ne 0
check "status file reports ERROR and ~29 days left" \
    bash -c "docker run --rm --user 0 --entrypoint cat -v ${TMP}:/v ${IMG} /v/status/certs.txt | grep -qE ' ERROR (29|30)d$'"
check "private key is 0640 owner 2511 group 2510" \
    test "$(as_root 'stat -c "%a %u %g" /v/le/archive/example.test/privkey1.pem')" = "640 2511 2510"
check "live/ and archive/ are 0750 group 2510" \
    test "$(as_root 'stat -c "%a %g" /v/le/live /v/le/archive' | sort -u)" = "750 2510"
check "accounts/ stays private (0700)" \
    test "$(as_root 'stat -c %a /v/le/accounts')" = 700
check "a reader in group 2510 can read the key" \
    docker run --rm --user 101:101 --group-add 2510 --entrypoint cat -v "${TMP}:/v" "${IMG}" /v/le/live/example.test/privkey.pem
check "a reader outside group 2510 cannot" \
    bash -c "! docker run --rm --user 101:101 --entrypoint cat -v ${TMP}:/v ${IMG} /v/le/live/example.test/privkey.pem"

as_root "rm -rf /v/le /v/logs /v/acme /v/status; chown $(id -u):$(id -g) /v"; rmdir "${TMP}"
echo
if [ "${failed}" -eq 0 ]; then echo "ALL PASSED"; else echo "${failed} FAILED"; fi
exit "${failed}"
