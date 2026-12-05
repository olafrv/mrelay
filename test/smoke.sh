#!/bin/bash
# Smoke test: start the full postfix image (all supervisord programs) with the
# example.test domain, no certificate yet, and mounted files owned by the IDs the
# services had before they got fixed IDs -- like an upgrade of an existing server. Then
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

# certificate <CN> <n>: mrelay_certs issues (n=1) or renews (n>1) a certificate
function certificate
{
    docker run --rm --user 0 --entrypoint bash -v "${T}/le:/le" "${IMG}" -c "
      set -e; mkdir -p /le/archive/example.test /le/live/example.test
      cd /le/archive/example.test
      openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=$1 \
          -keyout privkey$2.pem -out fullchain$2.pem 2>/dev/null
      ln -sfn ../../archive/example.test/fullchain$2.pem /le/live/example.test/fullchain.pem
      ln -sfn ../../archive/example.test/privkey$2.pem /le/live/example.test/privkey.pem"
}
# wait_postfix <seconds>: until the Postfix master is up
function wait_postfix
{
    for _ in $(seq $(($1 / 3))); do
        sleep 3; in_box 'postfix status' >/dev/null 2>&1 && return 0
    done; return 1
}

# No certificate yet: Postfix must not accept mail in clear text
sleep 20
check "no certificate: Postfix not started, port 25 closed" \
    bash -c "! docker exec ${NAME} bash -c 'postfix status || (echo > /dev/tcp/127.0.0.1/25)'"
check "no certificate: the reason is logged" \
    in_box 'grep -q "no readable certificate" /var/log/supervisord/postfix.log'

# mrelay_certs issues it: Postfix starts by itself, with STARTTLS
certificate mx.example.test 1
check "certificate issued: Postfix starts within 60s, no restart" wait_postfix 60
check "STARTTLS offered" in_box '[ "$(postconf -h smtpd_tls_security_level)" = may ]'

# Wait up to 60s for every supervisord program to be RUNNING
for _ in $(seq 20); do
    sleep 3
    in_box 'supervisorctl status' 2>/dev/null | grep -qv RUNNING || break
done

check "all supervisord programs RUNNING" bash -c "! docker exec ${NAME} supervisorctl status | grep -v RUNNING"
check "OpenDKIM falls back to verify-only without a DNS key" \
    in_box 'grep -q "^Mode v$" /etc/opendkim.conf'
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
# The DMARC report mailbox limits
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

# Renewal: the new certificate is used without a restart (cert-watch reload)
certificate renewed.example.test 2
sleep 15
check "renewed certificate served, no restart" \
    in_box 'echo QUIT | timeout 10 openssl s_client -starttls smtp -connect 127.0.0.1:25 -servername mx.example.test 2>/dev/null | grep -q "CN *= *renewed.example.test"'

# The key disappears (volume or permission mistake): Postfix stops; back: it starts again
docker run --rm --user 0 --entrypoint mv -v "${T}/le:/le" "${IMG}" /le/archive/example.test/privkey2.pem /le/archive/example.test/privkey2.pem.away
sleep 15
check "certificate lost: Postfix stopped" bash -c "! docker exec ${NAME} postfix status"
docker run --rm --user 0 --entrypoint mv -v "${T}/le:/le" "${IMG}" /le/archive/example.test/privkey2.pem.away /le/archive/example.test/privkey2.pem
check "certificate back: Postfix started again" wait_postfix 60
check "STARTTLS handshake works" \
    in_box 'echo QUIT | timeout 10 openssl s_client -starttls smtp -connect 127.0.0.1:25 -servername mx.example.test 2>/dev/null | grep -q "CN *= *renewed.example.test"'

echo
if [ "${failed}" -eq 0 ]; then echo "ALL PASSED"; else echo "${failed} FAILED"; fi
exit "${failed}"
