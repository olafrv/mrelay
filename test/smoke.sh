#!/bin/bash
# Smoke test: start the full postfix image (all supervisord programs) with the
# example.test domain, no certificate, and mounted files owned by the IDs the
# services had before fix 13 -- like an upgrade of an existing server. Then
# deliver mail over SMTP and through local submission. No ports published,
# nothing leaves the container except DNS lookups.
cd "$(dirname "$0")/.." || exit 1

IMG=mrelay_postfix:test
NAME="mrelay_smoke_$$"
T=$(mktemp -d)
failed=0

function check
{
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "PASS  ${desc}"
    else echo "FAIL  ${desc}"; failed=$((failed + 1)); fi
}

function in_box { docker exec "${NAME}" bash -c "$1"; }

function cleanup
{
    docker rm -f "${NAME}" >/dev/null 2>&1
    docker run --rm --user 0 --entrypoint rm -v "${T}:/m" "${IMG}" \
        -rf /m/spool /m/logs /m/dkim /m/le /m/env
    docker run --rm --user 0 --entrypoint chown -v "${T}:/m" "${IMG}" "$(id -u):$(id -g)" /m
    rmdir "${T}"
}
trap cleanup EXIT

echo "== Smoke test: full start of ${IMG}"
docker build -q -t "${IMG}" --build-arg MRELAY_TIMEZONE=UTC ./postfix >/dev/null \
    || { echo "FAIL  build"; exit 1; }

# Old IDs: postfix 103:105, opendmarc 105:108, opendkim 102:103, syslog 101
docker run --rm --user 0 --entrypoint bash -v "${T}:/m" "${IMG}" -c '
  set -e
  mkdir -p /m/spool/deferred/4 /m/spool/opendmarc /m/logs /m/dkim /m/le
  chmod 755 /m/spool /m/le
  echo x > /m/spool/deferred/4/4A1B2C3D4E
  chown -R 103:105 /m/spool/deferred; chmod 700 /m/spool/deferred/4/4A1B2C3D4E
  echo r > /m/spool/opendmarc/report.eml; chown -R 105:108 /m/spool/opendmarc
  echo old > /m/logs/mail.log; chown 101:4 /m/logs/mail.log
  chown -R 102:103 /m/dkim'
grep -v RENDER_ONLY test/example.test.env > "${T}/env"
echo "MRELAY_CERT_WATCH_INTERVAL=5" >> "${T}/env"

docker run -d --name "${NAME}" --env-file "${T}/env" \
    -v "${T}/spool:/var/spool/postfix" -v "${T}/logs:/var/log" \
    -v "${T}/dkim:/etc/opendkim/keys" -v "${T}/le:/etc/letsencrypt:ro" \
    "${IMG}" >/dev/null || { echo "FAIL  start"; exit 1; }

# Wait up to 90s for every supervisord program to be RUNNING and for the
# Postfix master to be up (postfix.sh runs its checks before starting it)
for _ in $(seq 30); do
    sleep 3
    in_box 'supervisorctl status' 2>/dev/null | grep -qv RUNNING && continue
    in_box 'postfix status' >/dev/null 2>&1 && break
done

check "all supervisord programs RUNNING" bash -c "! docker exec ${NAME} supervisorctl status | grep -v RUNNING"
check "OpenDKIM falls back to verify-only without a DNS key" \
    in_box 'grep -q "^Mode v$" /etc/opendkim.conf'
check "Postfix runs without a certificate (STARTTLS off)" \
    in_box '[ "$(postconf -h smtpd_tls_security_level)" = none ]'
check "SMTP delivery works" \
    in_box 'sendemail -q -s 127.0.0.1:25 -f root@localhost -t root@localhost -u smoke -m smoke -o tls=no'
check "local submission works (set-gid postdrop)" \
    in_box 'echo smoke | mail -s smoke root@localhost'
sleep 3
check "both messages delivered" in_box '[ "$(grep -c "status=sent" /var/log/mail.log)" -ge 2 ]'
check "filter down: sender told to retry (4xx), nothing accepted" in_box '
    supervisorctl stop opendmarc >/dev/null
    out=$(sendemail -s 127.0.0.1:25 -f root@localhost -t root@localhost -u down -m down -o tls=no 2>&1)
    supervisorctl start opendmarc >/dev/null
    echo "$out" | grep -qE "(451|4\.7\.1)"'
check "filter back: delivery works again" in_box '
    for i in 1 2 3 4 5; do sleep 2
        sendemail -q -s 127.0.0.1:25 -f root@localhost -t root@localhost -u up -m up -o tls=no && exit 0
    done; exit 1'
# Fix 7: the DMARC report mailbox
check "report to dmarc@ saved through Postfix" in_box '
    sendemail -q -s 127.0.0.1:25 -f root@localhost -t dmarc@example.test -u report -m report -o tls=no
    for i in 1 2 3 4 5; do sleep 2; ls /var/spool/postfix/opendmarc/*_dmarc.eml >/dev/null 2>&1 && exit 0; done; exit 1'
check "report over 1 MB dropped, exit 0, nothing saved" in_box '
    before=$(ls /var/spool/postfix/opendmarc | wc -l)
    out=$(head -c 2000000 /dev/zero | su -s /bin/bash opendmarc -c /etc/postfix/dmarc_mail_save.sh); rc=$?
    [ $rc = 0 ] && echo "$out" | grep -q "over 1 MB" && [ "$(ls /var/spool/postfix/opendmarc | wc -l)" = "$before" ]'
check "report folder full: exit 75 (Postfix retries later)" in_box '
    fallocate -l 101M /var/spool/postfix/opendmarc/filler
    echo small | su -s /bin/bash opendmarc -c /etc/postfix/dmarc_mail_save.sh; rc=$?
    rm -f /var/spool/postfix/opendmarc/filler; [ $rc = 75 ]'
check "no fatal errors in mail.log" in_box '! grep -q "fatal:" /var/log/mail.log'
check "old-ID queue, report and log files were re-owned" \
    in_box '[ -z "$(find /var/spool/postfix /var/log /etc/opendkim -xdev \( -uid 101 -o -uid 102 -o -uid 103 -o -uid 105 \) -print -quit)" ]'
check "configuration checks pass on the running container" in_box '/test-config.sh'

# mrelay_certs issues a certificate later: cert-watch must enable STARTTLS
# and reload Postfix, without a restart
docker run --rm --user 0 --entrypoint bash -v "${T}/le:/le" "${IMG}" -c '
  set -e; mkdir -p /le/archive/example.test /le/live/example.test
  cd /le/archive/example.test
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=mx.example.test \
      -keyout privkey1.pem -out fullchain1.pem 2>/dev/null
  ln -s ../../archive/example.test/fullchain1.pem /le/live/example.test/fullchain.pem
  ln -s ../../archive/example.test/privkey1.pem /le/live/example.test/privkey.pem'
sleep 15
check "new certificate picked up: STARTTLS on, no restart" \
    in_box '[ "$(postconf -h smtpd_tls_security_level)" = may ] && [ "$(supervisorctl status postfix | grep -c RUNNING)" = 1 ]'
check "STARTTLS handshake works" \
    in_box 'echo QUIT | timeout 10 openssl s_client -starttls smtp -connect 127.0.0.1:25 -servername mx.example.test 2>/dev/null | grep -q "CN *= *mx.example.test"'

echo
if [ "${failed}" -eq 0 ]; then echo "ALL PASSED"; else echo "${failed} FAILED"; fi
exit "${failed}"
