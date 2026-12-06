include .env
export

# Targets are commands, not files (a test/ folder exists, for example)
.PHONY: update web.status.header test test.config test.smoke build push dns dns.basic dns.dkim dns.spf dns.dmarc dns.mta-sts env web.test

# MRELAY_BUILD_LOCAL=1 => images are built here from source, never pulled from
# or pushed to DOCKER_REGISTRY (so the running code always matches this repo).
BUILD_LOCAL := $(filter 1,$(MRELAY_BUILD_LOCAL))

# The status page: with MRELAY_WEB_STATUS_TOKEN it needs "Authorization: Bearer <token>"
STATUS_TOKEN := $(subst ",,$(subst ',,$(MRELAY_WEB_STATUS_TOKEN)))
STATUS_URL := https://${MRELAY_POSTFIX_HOSTNAME}/status
STATUS_CURL := curl -s -m 5 $(if $(STATUS_TOKEN),-H "Authorization: Bearer $(STATUS_TOKEN)") $(STATUS_URL)

CERTS_IMAGE := ${DOCKER_REGISTRY}/mrelay_certs:latest
CERTBOT_DIRS := --config-dir /etc/letsencrypt --work-dir /tmp/certbot-work --logs-dir /var/log/letsencrypt

env:
	@ env | grep -E "MRELAY_" || (echo "MRELAY_ variables not set." && exit 1)

postfix.image:
ifeq ($(BUILD_LOCAL),)
	@ # https://github.com/docker/hub-feedback/issues/1925
	@ docker buildx imagetools inspect \
		${DOCKER_REGISTRY}/mrelay_postfix:latest | grep -B2 "Platform:.*linux"
endif

postfix.run:
	docker compose -f ./postfix/docker-compose.yaml up --build --remove-orphans

postfix.start: postfix.image
ifeq ($(BUILD_LOCAL),)
	docker pull ${DOCKER_REGISTRY}/mrelay_postfix:latest
	docker compose -f ./postfix/docker-compose.yaml up --detach
else
	docker compose -f ./postfix/docker-compose.yaml up --detach --build
endif

postfix.stop:
	docker compose -f ./postfix/docker-compose.yaml down

postfix.sh:
	docker exec -it mrelay_postfix /bin/bash

# Kept for compatibility: certificates now live in mrelay_certs
postfix.certs.list: certs.list
postfix.certs.renew: certs.renew
postfix.certs.renew.force: certs.renew.force

# --- Certificates (mrelay_certs): the only container that issues them ---

certs.image:
ifeq ($(BUILD_LOCAL),)
	docker pull ${CERTS_IMAGE}
else
	docker compose -f ./certs/docker-compose.yaml build
endif

# Writes mount/secrets/cloudflare.ini from MRELAY_POSTFIX_CERTBOT_CF_API_KEY in
# .env, readable only by mrelay_certs (uid 2511). The token goes through stdin,
# never a command line. Re-run (then make certs.start) after changing the token.
certs.secret: certs.image
	@ sed -n 's/^MRELAY_POSTFIX_CERTBOT_CF_API_KEY=//p' .env | tail -n 1 \
	  | sed -e 's/^"\(.*\)"$$/\1/' -e "s/^'\(.*\)'$$/\1/" \
	  | docker run --rm -i --user 0 --entrypoint sh -v "$(CURDIR)/mount:/m" ${CERTS_IMAGE} -c '\
	    set -e; umask 077; IFS= read -r t || true; \
	    if [ -z "$$t" ]; then echo "MRELAY_POSTFIX_CERTBOT_CF_API_KEY is empty in .env" >&2; exit 1; fi; \
	    mkdir -p /m/secrets; chmod 700 /m/secrets; \
	    printf "dns_cloudflare_api_token=%s\n" "$$t" > /m/secrets/cloudflare.ini.tmp; \
	    chown 2511:2511 /m/secrets/cloudflare.ini.tmp; chmod 400 /m/secrets/cloudflare.ini.tmp; \
	    mv /m/secrets/cloudflare.ini.tmp /m/secrets/cloudflare.ini'
	@ echo "Wrote mount/secrets/cloudflare.ini (readable only by mrelay_certs)"

# Idempotent: folders and ownership for mrelay_certs. Existing certificates
# are kept (no re-issue); runs as root in a throwaway container, no sudo.
certs.init: certs.secret
	docker run --rm --user 0 --entrypoint sh -v "$(CURDIR)/mount:/m" ${CERTS_IMAGE} -c '\
	  set -e; \
	  mkdir -p /m/letsencrypt /m/logs/letsencrypt /m/www/acme /m/status/certs; \
	  chown -R 2511:2511 /m/letsencrypt /m/logs/letsencrypt /m/www/acme /m/status/certs; \
	  chmod 755 /m/www /m/www/acme /m/status /m/status/certs; chmod 700 /m/logs/letsencrypt'

certs.start: certs.init
	docker compose -f ./certs/docker-compose.yaml up --detach --force-recreate

certs.run: certs.init
	docker compose -f ./certs/docker-compose.yaml up --force-recreate

certs.stop:
	docker compose -f ./certs/docker-compose.yaml down

certs.sh:
	docker exec -it mrelay_certs /bin/sh

certs.logs:
	docker logs --tail 100 -f mrelay_certs

certs.status:
	@ cat mount/status/certs/certs.txt

certs.list:
	@ docker exec mrelay_certs certbot certificates ${CERTBOT_DIRS}

certs.renew:
	docker exec mrelay_certs /run.sh once

certs.renew.dry:
	docker exec mrelay_certs /run.sh once --dry-run

certs.renew.force:
	docker exec mrelay_certs /run.sh once --force-renewal

# --- Web (mrelay_web): static sites, /status, MTA-STS policy ---

# mount/www/sites: owned by you (edit sites without sudo), readable by nginx
web.init:
	@ docker run --rm --user 0 --entrypoint sh -v "$(CURDIR)/mount:/m" ${CERTS_IMAGE} -c '\
	  mkdir -p /m/www/sites /m/www/acme /m/status/relay; \
	  chown $(shell id -u):$(shell id -g) /m/www/sites; chmod 755 /m/www /m/www/sites'

web.start: web.init
ifeq ($(BUILD_LOCAL),)
	docker pull ${DOCKER_REGISTRY}/mrelay_web:latest
	docker compose -f ./web/docker-compose.yaml up --detach
else
	docker compose -f ./web/docker-compose.yaml up --detach --build
endif

web.run: web.init
	docker compose -f ./web/docker-compose.yaml up --build

web.stop:
	docker compose -f ./web/docker-compose.yaml down

web.sh:
	docker exec -it mrelay_web /bin/sh

web.logs:
	docker logs --tail 100 -f mrelay_web

# Re-render the configuration (e.g. after adding a site) without a restart
web.reload:
	docker exec mrelay_web /render.sh --reload

# L2 checks against the running mrelay_web (no mail is sent)
# Prints the status URL and the header for your uptime monitor (contains the
# secret token). Uptime Kuma: paste the JSON into the monitor's Headers field.
web.status.header:
	@ echo "URL:     $(STATUS_URL)"
	@ echo 'Headers: {"Authorization": "Bearer $(STATUS_TOKEN)"}'
	@ $(if $(STATUS_TOKEN),true,echo "MRELAY_WEB_STATUS_TOKEN is empty: /status is public, no header needed")

web.test:
	bash ./test/web-l2.sh

# DNS records for MTA-STS and TLS reporting, compared with what is published
dns.mta-sts:
	@ echo "--- MTA-STS / TLS-RPT ---"
	@ id=$$(docker exec mrelay_web /mta-sts-policy.sh --id) || exit 1; \
	  ip=$$(dig +short A ${MRELAY_POSTFIX_HOSTNAME} | tail -n 1); \
	  echo "Publish these records:"; \
	  echo "  mta-sts.${MRELAY_POSTFIX_DOMAIN}.     A    $$ip"; \
	  echo "  _mta-sts.${MRELAY_POSTFIX_DOMAIN}.    TXT  \"v=STSv1; id=$$id\""; \
	  echo "  _smtp._tls.${MRELAY_POSTFIX_DOMAIN}.  TXT  \"v=TLSRPTv1; rua=mailto:tlsrpt@${MRELAY_POSTFIX_DOMAIN}\""; \
	  echo "Published now:"; \
	  echo "  mta-sts     A   $$(dig +short A mta-sts.${MRELAY_POSTFIX_DOMAIN} | tr '\n' ' ')"; \
	  echo "  _mta-sts    TXT $$(dig +short TXT _mta-sts.${MRELAY_POSTFIX_DOMAIN} | tr '\n' ' ')"; \
	  echo "  _smtp._tls  TXT $$(dig +short TXT _smtp._tls.${MRELAY_POSTFIX_DOMAIN} | tr '\n' ' ')"; \
	  echo "Policy served at https://mta-sts.${MRELAY_POSTFIX_DOMAIN}/.well-known/mta-sts.txt:"; \
	  curl -s -m 10 https://mta-sts.${MRELAY_POSTFIX_DOMAIN}/.well-known/mta-sts.txt | sed 's/^/  /' || true

tunnel.run:
	docker compose -f ./tunnel/docker-compose.yaml up --detach --build

tunnel.start:
ifeq ($(BUILD_LOCAL),)
	docker pull ${DOCKER_REGISTRY}/mrelay_tunnel:latest
	docker compose -f ./tunnel/docker-compose.yaml up -d
else
	docker compose -f ./tunnel/docker-compose.yaml up -d --build
endif

# Line for ~/.ssh/authorized_keys on the public server: the key may only open
# the configured reverse forward (no shell, no other ports)
tunnel.authorized_keys:
	@ bash ./tunnel/authorized-keys.sh

tunnel.stop:
	docker compose -f ./tunnel/docker-compose.yaml down

tunnel.sh:
	docker exec -it mrelay_tunnel /bin/bash

# Deprecated: mrelay_web serves the status at https://<hostname>/status
tunnel.monitor.run:
	@ echo "DEPRECATED: use make web.start (status at https://${MRELAY_POSTFIX_HOSTNAME}/status)"
	docker compose -f ./tunnel_monitor/docker-compose.yaml up --detach --build

tunnel.monitor.start:
	@ echo "DEPRECATED: use make web.start (status at https://${MRELAY_POSTFIX_HOSTNAME}/status)"
ifeq ($(BUILD_LOCAL),)
	docker pull ${DOCKER_REGISTRY}/mrelay_tunnel_monitor:latest
	docker compose -f ./tunnel_monitor/docker-compose.yaml up --detach
else
	docker compose -f ./tunnel_monitor/docker-compose.yaml up --detach --build
endif

tunnel.monitor.stop:
	docker compose -f ./tunnel_monitor/docker-compose.yaml down

tunnel.monitor.sh:
	docker exec -it mrelay_tunnel_monitor /bin/bash

tunnel.monitor.certs.check:
	@ docker exec mrelay_tunnel_monitor bash -c "ls -l /etc/letsencrypt/live/\${MRELAY_POSTFIX_DOMAIN}/"
	@ docker exec mrelay_tunnel_monitor bash -c "openssl s_client -connect \${MRELAY_POSTFIX_HOSTNAME}:443 -servername \${MRELAY_POSTFIX_HOSTNAME} 2>/dev/null < /dev/null | openssl x509 -text"

build:
ifneq ($(BUILD_LOCAL),)
	# Local only: build for this host's platform, no push
	docker compose -f ./postfix/docker-compose.yaml build
	docker compose -f ./certs/docker-compose.yaml build
	docker compose -f ./web/docker-compose.yaml build
	docker compose -f ./tunnel_monitor/docker-compose.yaml build
	# Plain docker build: compose rejects tunnel's key volume when the tunnel isn't configured
	docker build -t ${DOCKER_REGISTRY}/mrelay_tunnel:latest ./tunnel
else
	if ! docker buildx ls | grep multi-arch-builder; \
	then \
		docker buildx create --name multi-arch-builder; \
	fi
	# This is the way, build+push multi-arch images (amd64, arm64)
	docker buildx build --pull --no-cache \
		--build-arg "MRELAY_TIMEZONE=${MRELAY_TIMEZONE}" \
		--push --platform ${DOCKER_PLATFORM} \
		-t ${DOCKER_REGISTRY}/mrelay_postfix:latest ./postfix
	docker buildx build --pull --no-cache \
		--push --platform ${DOCKER_PLATFORM} \
		-t ${DOCKER_REGISTRY}/mrelay_certs:latest ./certs
	docker buildx build --pull --no-cache \
		--push --platform ${DOCKER_PLATFORM} \
		-t ${DOCKER_REGISTRY}/mrelay_web:latest ./web
	docker buildx build --pull --no-cache \
		--push --platform ${DOCKER_PLATFORM} \
		-t ${DOCKER_REGISTRY}/mrelay_tunnel_monitor:latest ./tunnel_monitor
	docker build --pull --no-cache -t ${DOCKER_REGISTRY}/mrelay_tunnel:latest ./tunnel
	docker push ${DOCKER_REGISTRY}/mrelay_tunnel:latest
endif

push: build

# Security updates: rebuild the running mrelay containers from the newest base
# images and packages (no build cache), restart them, then run the live checks.
# Only containers running on this host are touched. Run it weekly (README).
UPDATE_COMPONENTS := certs postfix web tunnel tunnel_monitor
update:
	@ running=""; for c in $(UPDATE_COMPONENTS); do \
	    docker ps --format '{{.Names}}' | grep -qx "mrelay_$$c" && running="$$running $$c"; \
	  done; \
	  [ -n "$$running" ] || { echo "No mrelay container running."; exit 1; }; \
	  echo "--- $$(date '+%F %T') updating:$$running"; \
	  for c in $$running; do \
	    if [ -n "$(BUILD_LOCAL)" ]; then \
	      docker compose -f ./$$c/docker-compose.yaml build --pull --no-cache || exit 1; \
	    else \
	      docker compose -f ./$$c/docker-compose.yaml pull || exit 1; \
	    fi; \
	  done; \
	  for c in $$running; do \
	    docker compose -f ./$$c/docker-compose.yaml up --detach || exit 1; \
	  done; \
	  failed=0; \
	  if echo "$$running" | grep -qw postfix; then \
	    for i in $$(seq 30); do sleep 3; docker exec mrelay_postfix postfix status >/dev/null 2>&1 && break; done; \
	    $(MAKE) -s test.config LIVE=1 || failed=1; \
	  fi; \
	  if echo "$$running" | grep -qw web; then \
	    for i in $$(seq 40); do \
	      [ "$$(docker inspect -f '{{.State.Health.Status}}' mrelay_web)" = healthy ] \
	        && $(STATUS_CURL) | grep -q ' OK' && break; \
	      sleep 3; \
	    done; \
	    $(MAKE) -s web.test || failed=1; \
	  fi; \
	  if [ $$failed = 0 ]; then echo "--- update OK"; else echo "--- update: CHECKS FAILED"; exit 1; fi

dns.basic:
	@ echo "--- A / MX / PTR ---"
	@ ip=$$(dig +short A ${MRELAY_POSTFIX_HOSTNAME} | tail -n 1); \
	  mx=$$(dig +short MX ${MRELAY_POSTFIX_DOMAIN} | tr '\n' ' '); \
	  ptr=$$([ -n "$$ip" ] && dig +short -x $$ip | tr '\n' ' '); \
	  echo "Publish these records (PTR: at your hosting provider):"; \
	  echo "  ${MRELAY_POSTFIX_HOSTNAME}.  A    <public IP of this server>"; \
	  echo "  ${MRELAY_POSTFIX_DOMAIN}.  MX   10 ${MRELAY_POSTFIX_HOSTNAME}."; \
	  echo "  <public IP>  PTR  ${MRELAY_POSTFIX_HOSTNAME}."; \
	  echo "Published now:"; \
	  echo "  A   ${MRELAY_POSTFIX_HOSTNAME}: $${ip:-(none)}"; \
	  echo "  MX  ${MRELAY_POSTFIX_DOMAIN}: $${mx:-(none)}"; \
	  echo "  PTR $${ip:-?}: $${ptr:-(none)}"; \
	  ok=1; \
	  [ -n "$$ip" ] || { echo "MISSING: A record for ${MRELAY_POSTFIX_HOSTNAME}"; ok=0; }; \
	  echo " $$mx" | grep -qiF " ${MRELAY_POSTFIX_HOSTNAME}." || { echo "MISSING: MX of ${MRELAY_POSTFIX_DOMAIN} pointing to ${MRELAY_POSTFIX_HOSTNAME}"; ok=0; }; \
	  [ "$$ptr" = "${MRELAY_POSTFIX_HOSTNAME}. " ] || { echo "CHECK: PTR of $${ip:-the IP} should be ${MRELAY_POSTFIX_HOSTNAME}"; ok=0; }; \
	  [ $$ok = 1 ] && echo "OK"; true

dns.dkim:
	@ echo "--- DKIM (only needed if mail is sent through mrelay) ---"
	@ echo "Publish as TXT ${MRELAY_POSTFIX_DKIM_SELECTOR}._domainkey.${MRELAY_POSTFIX_DOMAIN}:"
	@ docker exec mrelay_postfix bash -c "find '/etc/opendkim/keys/' -name '*.txt' | grep '${MRELAY_POSTFIX_DOMAIN}' | xargs -n1 cat"
	@ echo "Testing DKIM public key for '${MRELAY_POSTFIX_DOMAIN}':"
	@ docker exec mrelay_postfix bash -c "opendkim-testkey -d ${MRELAY_POSTFIX_DOMAIN} -vvv" || true
	@ echo "NOTE: Key not secure means that is not protected via DNSSEC."
	@ echo "Without this record OpenDKIM only verifies incoming mail (no signing)."

dns.spf:
	@ echo "--- SPF ---"
	@ echo "Published SPF record for '${MRELAY_POSTFIX_DOMAIN}':"
	@ dig +short TXT ${MRELAY_POSTFIX_DOMAIN} | grep spf || echo "  (none)"
	@ echo "List every server or provider that sends mail for the domain, then '-all':"
	@ echo "  \"v=spf1 mx -all\"                          # only if all mail leaves through the MX"
	@ echo "  \"v=spf1 include:<your provider> -all\"     # mail sent through a provider"
	@ echo "With DMARC p=reject, a sender missing here fails unless its DKIM passes."
	@ echo "See https://www.spf-record.com/ for more details."

dns.dmarc:
	@ echo "--- DMARC ---"
	@ echo "Published DMARC record for '${MRELAY_POSTFIX_DOMAIN}':"
	@ dig +short TXT _dmarc.${MRELAY_POSTFIX_DOMAIN} | grep -i dmarc || echo "  (none)"
	@ echo "Reports are saved by mrelay when sent to dmarc@${MRELAY_POSTFIX_DOMAIN}."
	@ echo "Raise the policy step by step, while the reports look clean:"
	@ echo "  \"v=DMARC1; p=none; rua=mailto:dmarc@${MRELAY_POSTFIX_DOMAIN}\""
	@ echo "  \"v=DMARC1; p=quarantine; pct=10; rua=mailto:dmarc@${MRELAY_POSTFIX_DOMAIN}\""
	@ echo "  \"v=DMARC1; p=reject; rua=mailto:dmarc@${MRELAY_POSTFIX_DOMAIN}\""
	@ echo "Strict alignment (adkim=s; aspf=s) breaks providers that sign with a subdomain."
	@ echo "See https://dmarc.org/overview/ and https://dmarc.org/resources/deployment-tools/ for more details."

dns: dns.basic dns.dkim dns.spf dns.dmarc

# L1: configuration checks, no mail sent. Default: a throwaway container with
# the example.test domain (test/example.test.env). LIVE=1: the running container.
test.config:
ifeq ($(LIVE),)
	docker build -q -t mrelay_postfix:test --build-arg MRELAY_TIMEZONE=UTC ./postfix
	docker run --rm --env-file ./test/example.test.env --entrypoint bash mrelay_postfix:test \
	  -c '/entrypoint.sh >/dev/null && /entrypoint.sh >/dev/null && /test-config.sh'
	bash ./test/certs-l1.sh
	bash ./test/web-l1.sh
	bash ./test/tunnel-l1.sh
else
	docker exec mrelay_postfix /test-config.sh
endif

# Full start of the postfix image (test domain, no certificate, files owned by
# the old service IDs as after an upgrade), then SMTP and local delivery.
test.smoke:
	bash ./test/smoke.sh

# L2: SMTP tests against the running server (sends a few test messages to
# MRELAY_TEST_RCPT). Needs swaks on the host.
test:
	@ which swaks >/dev/null || (echo "Install swaks first: apt install swaks" && exit 1)
	bash ./postfix/test.sh

install.docker:
	# If you don't have it (latest docker official version)
	# Pinned to a reviewed commit: a change on main cannot run here unseen;
	# update the hash deliberately
	bash -c "$(curl -fsSL https://raw.githubusercontent.com/olafrv/my_collections/df470fea8c5b6a4af1086a31781ffe7f22bffdc8/scripts/bash/install-docker.sh)"
