# Postfix Mail Relay

## How it works?

* Remote Public Postfix Mail Relay Server:
  * Reachable via SMTP at `mail.example.com` with `10.10.10.10` private IP.
  * Internet (MTA) -> (StartTLS) `mail.example.com:25` -> Postfix (Linux/Docker).
  * Postfix -> if relayhost for relay_domains -> `10.10.10.10:1025`.
* Local Private Mail Server (Final Destination):
  * SMTP `mail.example.lan:25` is the final destination mail server (SMTP).
  * If you prefer SSH Reverse Tunnel:
    * From `10.10.10.10:1025` -> SSH Reverse Tunnel (Linux/Docker) -> Local SMTP.
    * The remote server can connect to the local server via SSH tunnel.
    * DNS resolution for mail.example.lan is needed on the local server.
  + If your prefer Tailscale VPN:
    * Inside `10.10.10.10` via TailScale -> Client TailScale VPN -> Local SMTP.
    * The remote server can connect to the local server via the TailScale VPN.
    * The local server is reachable through its TailScale DNS or IP address.
* Includes Realtime Blackhole List (RBL) rejection with Spamhaus.
* Includes SPF verification, OpenDKIM signing/verification and OpenDMARC
  checks (policy, reports to `dmarc@<domain>`).
* See *Security behaviour* below for what is rejected, limited or removed.
* Certificates are issued by a separate `mrelay_certs` container (Let's Encrypt,
  Cloudflare DNS-01), the only place that holds the Cloudflare token. Postfix
  only reads them and reloads by itself when they change.
* (Optional) `mrelay_web`: static sites, a `/status` page for monitoring and
  the MTA-STS policy, all on ports 80/443.
* See references for more information.

## Configuration (Remote and Local Servers)

Download install the `mrelay` tool:
```bash
apt install make git  # If you don't have it
git clone https://github.com/olafrv/mrelay.git
cd mrelay
make install.docker   # Install Docker and Docker Compose if you don't have it
```

## Environment Variables

Create the `.env` file `VARIABLE=VALUE` even if empty `VARIABLE=` with the variable content.

> **Recommended:** set `MRELAY_BUILD_LOCAL=1`. No prebuilt images are
> published, so each server builds its images from its own checkout and the
> running containers always match the code. After a `git pull`, run the
> matching `make *.start` target again to rebuild and restart.

| Variable                           | Example Value                        | Description                                                       |
|------------------------------------|--------------------------------------|-------------------------------------------------------------------|
| DOCKER_PLATFORM                    | linux/amd64, linux/arm64             | Platforms for `make build` when not building locally.             |
| DOCKER_REGISTRY                    | docker.io/olafrv                     | Image name prefix; also the registry used if not building locally. |
| MRELAY_BUILD_LOCAL                 | `1` (recommended) or empty           | `1` builds images from this repo; never pulls or pushes them.     |
| MRELAY_TIMEZONE                    | `Europe/Stockholm`                   | The timezone for the container.                                   |
| MRELAY_POSTFIX_DOMAIN              | `example.com`                        | The domain name for the Postfix mail server.                      |
| MRELAY_POSTFIX_HOSTNAME            | `mail.example.com`                   | The hostname (MX) for the Postfix mail server.                    |
| MRELAY_POSTFIX_RELAYHOST           | `[mail.example.lan]:25` or empty     | The relay host of the Postfix mail server. Empty disables relay.  |
| MRELAY_POSTFIX_CERTBOT_CF_API_KEY  | See *References* for details         | The Cloudflare API key for Certbot DNS authentication.            |
| MRELAY_POSTFIX_CERTBOT_CF_DNS_WAIT | 30                                   | The wait time in seconds for Certbot DNS authentication.          |
| MRELAY_POSTFIX_CERTBOT_EMAIL       | joe@example.com                      | The email address for Certbot cloudflare notifications.           |
| MRELAY_POSTFIX_CERTBOT_FLAG        | e.g. `--dry-run` or empty            | Additional flags for Certbot.                                     |
| MRELAY_POSTFIX_CERTBOT_EXTRA_DOMAINS | e.g. `static.example.com` or empty | Additional space-separated domains for the same certificate. |
| MRELAY_POSTFIX_SPAMHAUS_KEY        | See *References* for details         | Spamhaus Data Query Service (DQS) key for RBL rejection.          |
| MRELAY_POSTFIX_REQUIRE_TLS         | `1` (default) or `0`                 | `1`: Postfix does not accept mail without a certificate (port 25 closed, senders retry). `0`: runs without STARTTLS. |
| MRELAY_POSTFIX_MILTER_DEFAULT_ACTION | `tempfail` (default) or `accept`   | When OpenDKIM/OpenDMARC fail: senders retry later, or mail is accepted unchecked. |
| MRELAY_POSTFIX_RELAY_RECIPIENTS    | `me@example.com @sub.example.com` or empty | Relay MX: only these recipients are accepted (others get 550). `dmarc@`, `tlsrpt@`, `postmaster@`, `abuse@` are always added. Empty: any address. |
| MRELAY_POSTFIX_SPAMHAUS_MODE       | `reject` (default) or `warn`         | `warn` only logs listed senders (`reject_warning` in mail.log).   |
| MRELAY_POSTFIX_DKIM_SELECTOR       | e.g. `default`                       | DKIM selector for OpenDKIM signing/verification.                  |
| MRELAY_CERTS_READER_GID            | `2510` (default) or empty            | Group allowed to read certificates and private keys (see below).  |
| MRELAY_WEB_SITES                   | `www.example.com` or empty           | Web: hostnames served from `mount/www/sites/<host>/`.             |
| MRELAY_WEB_ACME_DOMAINS            | `other.example.org` or empty         | Web: site hostnames outside Cloudflare (own HTTP-01 certificate). |
| MRELAY_WEB_STATUS                  | `1` (default) or `0`                 | Web: serve `https://<hostname>/status`.                           |
| MRELAY_WEB_STATUS_TOKEN            | `openssl rand -hex 16` or empty      | Web: `/status` answers only with the header `Authorization: Bearer <token>` (recommended: it shows error reasons). Empty: public `/status`. |
| MRELAY_WEB_BIND                    | empty (all addresses) or an IP       | Web: host address for ports 80/443.                               |
| MRELAY_WEB_HTTP_PORT / _HTTPS_PORT | `80` / `443`                         | Web: host ports (MTA-STS needs 443).                              |
| MRELAY_POSTFIX_MTA_STS_MODE        | empty, `testing` or `enforce`        | Web: serve the MTA-STS policy (needs `mta-sts.<domain>` in EXTRA_DOMAINS). |
| MRELAY_TEST_RCPT                   | admin@example.com                    | `make test` only: a real mailbox at your domain.                  |
| MRELAY_TEST_SENDER_DOMAIN          | example.org or empty                 | `make test` only: a domain you control, A/MX record, `v=spf1 ?all`. |
| MRELAY_TUNNEL_SSH_URL              | joe@mail.example.com                 | The SSH URL for the tunnel from the private local relay server.    |
| MRELAY_TUNNEL_SSH_KEY              | ../id_rsa                            | The SSH private key file to connect to the public server.         |
| MRELAY_TUNNEL_FORWARD              | 10.10.10.10:1025:mail.example.lan:25 | The port forwarding configuration for the tunnel.                 |
| MRELAY_TUNNEL_SSH_KNOWN_HOSTS      | ../known_hosts or empty              | Pinned host key of the public server. Empty: the first key seen is recorded in `mount/tunnel/known_hosts`. |

## DNS Records

The domain's DNS must be hosted at **Cloudflare**: `mrelay_certs` issues the
certificates through the Cloudflare API (DNS-01). Examples use `example.com`,
`mail.example.com` (`MRELAY_POSTFIX_HOSTNAME`) and `203.0.113.10` (the public
IP of the server).

| Record | Name | Value (example) | Needed | Check |
|---|---|---|---|---|
| A | `mail.example.com` | `203.0.113.10` | Required | `make dns.basic` |
| MX | `example.com` | `10 mail.example.com` | Required | `make dns.basic` |
| PTR (reverse DNS) | `203.0.113.10` | `mail.example.com` | Recommended, set at your hosting provider | `make dns.basic` |
| TXT (SPF) | `example.com` | `v=spf1 mx include:<provider> -all` | Required | `make dns.spf` |
| TXT (DMARC) | `_dmarc.example.com` | `v=DMARC1; p=none; rua=mailto:dmarc@example.com` | Required | `make dns.dmarc` |
| TXT (DKIM) | `<selector>._domainkey.example.com` | printed by `make dns.dkim` | Only if mail is sent through mrelay | `make dns.dkim` |
| A | `mta-sts.example.com` | `203.0.113.10` | Optional (MTA-STS) | `make dns.mta-sts` |
| TXT | `_mta-sts.example.com` | `v=STSv1; id=<printed>` | Optional (MTA-STS) | `make dns.mta-sts` |
| TXT | `_smtp._tls.example.com` | `v=TLSRPTv1; rua=mailto:tlsrpt@example.com` | Optional (TLS reports) | `make dns.mta-sts` |

* **SPF** lists every server or provider that sends mail for the domain
  (`mx` only if all outgoing mail leaves through mrelay). With DMARC
  `p=reject`, mail from a sender missing here is rejected unless its DKIM
  signature passes.
* **DMARC** reports must go to `dmarc@<domain>`: mrelay saves those in
  `mount/postfix/opendmarc/`. Start with `p=none`, read the reports, then
  `p=quarantine` and `p=reject`. Keep relaxed alignment if a provider signs
  with a subdomain (for example `mg.example.com`).
* **DKIM**: OpenDKIM creates the key on the first start
  (`MRELAY_POSTFIX_DKIM_SELECTOR`). Without the record it only verifies
  incoming mail.
* **MTA-STS**: also add `mta-sts.<domain>` to
  `MRELAY_POSTFIX_CERTBOT_EXTRA_DOMAINS`, set `MRELAY_POSTFIX_MTA_STS_MODE`
  (`testing` first, `enforce` after about 2 weeks of clean TLS reports) and
  run `mrelay_web`. When the policy changes, `make dns.mta-sts` prints a new
  `id` to publish.

Order on a new server:

1. A and MX (and PTR) records, then `make dns.basic`.
2. `.env`, then `make certs.start` (the certificate needs the Cloudflare
   zone) and `make postfix.start`.
3. SPF, DKIM (`make dns.dkim`) and DMARC with `p=none`; check with `make dns`.
4. Optional: `make web.start`, then the MTA-STS records (`make dns.mta-sts`).
5. Later: DMARC `p=reject`, MTA-STS `enforce`.

## Configuration (Public Remote Server)

### SSH Server Configuration

> **Note:** This is only needed if you are not using Tailscale VPN.

In the public remote mail server, add the following 
settings to the `/etc/ssh/sshd_config` file:

```bash
# Allow to forward ports bound to non-localhost address
GatewayPorts clientspecified
# Close unresponsive client (tunnel) connections after 30 seconds
ClientAliveInterval 10
ClientAliveCountMax 3
```

Then run the following commands:

```bash
systemctl restart ssh       # or service ssh restart (apply previous changes)
```

### Certificates (mrelay_certs)

Start it before (or together with) Postfix. Postfix does not accept mail
until a certificate exists (port 25 stays closed, senders retry later), and
starts within 10 seconds of issuance. If the certificate becomes unreadable
later, Postfix stops within 5 minutes and starts again when it is back.
`MRELAY_POSTFIX_REQUIRE_TLS=0` runs without STARTTLS instead.

```bash
make certs.start            # writes mount/secrets/cloudflare.ini from .env, starts the container
make certs.status           # "<time> OK <days>d" or ERROR (also for monitoring)
make certs.renew            # run one cycle now
```

* Runs as uid 2511, no capabilities, read-only filesystem, no ports.
* The Cloudflare token is only in `mount/secrets/cloudflare.ini` (mode 0400),
  never in an environment variable. After changing it in `.env`, run
  `make certs.start` again.
* Other containers read the certificates through group
  `MRELAY_CERTS_READER_GID` (default `2510`): add it with `group_add` to any
  container that serves the certificate (for example a web server).
* Renewal every 12 hours; on failure it retries every hour and the current
  certificates keep being served.

Other certificate targets:

```bash
make certs.list         # certificates and expiry dates
make certs.renew.dry    # test a renewal (staging, nothing saved)
make certs.renew.force  # renew now, even if not due
make certs.logs         # follow the container log
```

### Postfix Server Configuration

SupervisorD scripts are in `/supervisord/` and logs can be seen inside
`/var/log/supervisord/` in the container, use `make postfix.sh` to enter
inside the container.

```bash	
cd mrelay
make postfix.start          # start the container
make postfix.sh             # enter the shell inside the container
make dns                    # check the DNS records (see *DNS Records*)
make test.config            # L1: configuration checks (throwaway container, no mail)
make test.config LIVE=1     # L1: the same checks on the running container
make test                   # L2: SMTP tests against the running server (needs swaks)
make postfix.stop           # stop the containers
# make postfix.run          # build and run in foreground (development)
```	

Certificates are managed by `mrelay_certs` (see above); the old
`make postfix.certs.*` targets still work and call `make certs.*`.

### Web (mrelay_web)

Optional. Serves on ports 80/443:

* `https://<hostname>/status`: `<time> OK` when Postfix runs, the relay host
  answers and the certificates are fine (more than 14 days left), otherwise
  `<time> ERROR <reason>`. Point your uptime monitor at it (keyword `OK`).
  The reason can name internal hosts, so set `MRELAY_WEB_STATUS_TOKEN` (at
  least 16 characters, e.g. `openssl rand -hex 16`): the page then answers
  only with the header `Authorization: Bearer <token>`. The token is never in
  the URL, so not in any access log.
* Every other request to `https://<hostname>/` (any path, and `/status`
  without the right header) gets the same answer: `200` with an empty page,
  or your operator page if `mount/www/sites/<hostname>/index.html` exists.
  Bots and scanners learn nothing, not even that `/status` exists.
* **Operator page (optional):** some spam filters and reputation services
  check for a page on the mail hostname. Show only what is public anyway: no
  software names or versions, no IP addresses, nothing about the relay host
  or monitoring. For example `mount/www/sites/mail.example.com/index.html`:

  ```html
  <!doctype html>
  <html lang="en"><head><meta charset="utf-8"><title>mail.example.com</title></head>
  <body><h1>mail.example.com</h1>
  <p>Mail server for example.com.</p>
  <p>Postmaster and abuse reports: postmaster@example.com</p></body></html>
  ```

  and `.well-known/security.txt` next to it (RFC 9116):

  ```
  Contact: mailto:postmaster@example.com
  Expires: 2027-12-31T23:59:59Z
  ```

  Then `make web.reload`. Every file in that folder is public; every other
  path shows `index.html`.
  `make web.status.header` prints the URL and the header (Uptime Kuma: paste
  the JSON into the monitor's *Headers* field). Without a token `/status` is
  public.
* `https://mta-sts.<domain>/.well-known/mta-sts.txt` when
  `MRELAY_POSTFIX_MTA_STS_MODE` is set; `make dns.mta-sts` prints the DNS
  records to publish and compares them with what is published.
* Static sites: one folder per hostname in `mount/www/sites/<host>/`, plus an
  optional `mount/www/sites/<host>.conf` with extra nginx lines for that site.

```bash
make web.start      # also creates mount/www/sites (owned by you)
make web.reload     # after adding or changing a site
make web.test       # checks against the running container
make web.logs
```

Runs as uid 101 with no capabilities, a read-only filesystem and no secrets
besides the status token. Unknown hostnames get no answer. Responses do not
reveal the server software: no `Server` header, and error pages and redirects
carry only the status code. Certificates come from `mrelay_certs` and are
reloaded automatically.

## Configuration (Private Local Server)

### Tunnel Client Configuration

> **Note:** This is only needed if you are not using Tailscale VPN.

Set `MRELAY_TUNNEL_SSH_URL`, `MRELAY_TUNNEL_SSH_KEY` and
`MRELAY_TUNNEL_FORWARD` in `.env` (see *Environment Variables*), then:

```bash
make tunnel.start  # start the container
make tunnel.sh     # enter the shell inside the container
make tunnel.stop   # stop the containers
# make tunnel.run  # build and run in foreground (development)
```

The public server's SSH host key is recorded on the first connection
(`mount/tunnel/known_hosts`) and a changed key is refused. To pin it from the
start, set `MRELAY_TUNNEL_SSH_KNOWN_HOSTS` to a `known_hosts` file.

Restrict the tunnel key on the public server, so that it can only open the
configured forward (no shell, no other ports):

```bash
make tunnel.authorized_keys   # prints the line for ~/.ssh/authorized_keys
```

## Security behaviour

What the Postfix container does, and the variable to change it:

| What | Default | Change with |
|------|---------|-------------|
| Senders listed by Spamhaus (DQS) | rejected (554) | `MRELAY_POSTFIX_SPAMHAUS_MODE=warn` only logs |
| OpenDKIM/OpenDMARC not answering | sender told to retry later (4xx) | `MRELAY_POSTFIX_MILTER_DEFAULT_ACTION=accept` |
| Unknown recipients (relay MX) | accepted | `MRELAY_POSTFIX_RELAY_RECIPIENTS` rejects them (550) |
| Mail claiming to be from your domain, from outside | rejected | - |
| `Authentication-Results` headers naming your hostname, from outside | removed | - |
| `From:` with several addresses | rejected by OpenDMARC | - |
| More than 30 connections, 30 messages, 100 recipients or 20 new TLS sessions per minute, or 10 connections at once, per client | refused (421) | `postfix-main.conf` |
| Outgoing mail (also to the relay host) | TLS when offered | - |
| Reports to `dmarc@<domain>` | saved in `mount/postfix/opendmarc/` for 90 days; over 1 MB dropped; folder over 100 MB: retried later | - |
| Port 25 | IPv4 only | - |
| No readable certificate (first start, or lost later) | Postfix not running, port 25 closed, `/status` ERROR | `MRELAY_POSTFIX_REQUIRE_TLS=0` |

Containers run with fixed user IDs (2501-2511), secrets only where needed
(the Cloudflare token only in `mrelay_certs`, the status token only in
`mrelay_web`), and log files are not readable
by other users on the host (`sudo` to read `mount/logs`).

DNS records: see *DNS Records* above. Recommended DMARC policy once the
reports look clean: `p=reject`.

## Updates

`make *.start` reuses Docker's build cache, so it does not install security
updates. `make update` does: for every mrelay container running on the host,
it pulls the newest base image, rebuilds without cache (fresh `apt`/`apk`
packages), restarts it, and runs `make test.config LIVE=1` and `make web.test`.
Postfix is down for a few seconds while it restarts (senders retry).

Run it weekly on every host that runs mrelay containers (the public server,
and the local server if it runs the tunnel), for example from the crontab of a
user in the `docker` group (`flock` skips a run while the previous one is
still going):

```
17 4 * * 1  cd /path/to/mrelay && flock -n /tmp/mrelay-update.lock make update >> $HOME/mrelay-update.log 2>&1
```

Check the log for `--- update OK` (or `CHECKS FAILED`). Old images stay on
disk; remove them from time to time with `docker image prune`. A `git pull`
is still needed for changes to mrelay itself.

## Versions and rollback

Each version is a git tag (`git tag -l`), with its changes and upgrade notes
in `CHANGELOG.md` and on the GitHub *Releases* page. With
`MRELAY_BUILD_LOCAL=1` the images are built from the checkout, so running an
older version is:

```bash
git fetch --tags
git checkout v2.0.0          # the version to go back to
make certs.start postfix.start web.start   # the containers you run
```

Back to the latest: `git checkout main && git pull`, then the same `make`
targets. `make update` builds whatever is checked out, so return to `main`
when the problem is fixed.

Going back within a major version (for example `v3.1.0` to `v3.0.0`) needs
nothing else. Across a major version, read that version's upgrade notes in
`CHANGELOG.md` first: an older version may not know newer containers, user
IDs or settings (for example `v1.0.0` predates `mrelay_certs`).

To publish a new version: move the *Unreleased* entries in `CHANGELOG.md`
under a new `## vX.Y.Z (date)` heading, merge, then tag the merge commit on
`main` (`git tag -a vX.Y.Z -m "..." && git push origin vX.Y.Z`) and create
the GitHub release from that section.

## Monitoring and Alerting

You can use [Uptime Kuma](https://github.com/louislam/uptime-kuma) (keyword
monitor) on the status page of `mrelay_web` (`make web.status.header`, see
*Web* above): it shows `OK` only
when Postfix runs, the relay host answers on its port and the certificates
renew fine (more than 14 days left), otherwise `ERROR <reason>`. You can also
monitor the SMTP port 25.

```bash
make certs.status   # last certificate renewal result and days left
make web.test       # checks of the running mrelay_web
```

## Development

To build the Docker images, run the following command:

```bash
make build   # MRELAY_BUILD_LOCAL=1: build for this host only, no push
             # otherwise: build for DOCKER_PLATFORM and push to DOCKER_REGISTRY
```

Tests (none of them changes the running containers, except where noted):

```bash
make test.config         # L1: throwaway containers with the example.test
                         # domain: postfix configuration, certs, web, tunnel
make test.smoke          # full start of the postfix image: delivery, upgrade
                         # from old IDs, filter failure, DMARC mailbox limits;
                         # certificate: waits for it, renewal picked up without
                         # restart, stops when it is lost, starts when back
make test.config LIVE=1  # the same configuration checks on the live container
make test                # L2: SMTP tests against the live server (swaks),
                         # needs MRELAY_TEST_RCPT; sends test mail
make web.test            # L2: the running mrelay_web
```

Optional tuning variables (seconds): `MRELAY_CERTS_INTERVAL` (renewal check,
default 12h), `MRELAY_CERT_WATCH_INTERVAL` (Postfix certificate check, 300),
`MRELAY_RELAY_STATUS_INTERVAL` (relay check, 60), `MRELAY_WEB_WATCH_INTERVAL`
(web status and certificates, 60).

With `MRELAY_BUILD_LOCAL` empty, the `make *.start` targets pull the images
from `DOCKER_REGISTRY` instead of building them. That needs an up-to-date
image pushed there: an image older than the code will run the old code.

# References

## Certbot SSL Certificates (and DNS Plugins)

* https://eff-certbot.readthedocs.io/en/latest/using.html#manual
* https://eff-certbot.readthedocs.io/en/latest/using.html#dns-plugins
* https://certbot-dns-cloudflare.readthedocs.io/en/stable/
* https://letsencrypt.org/

## OpenSSH Client and Server Configuration

* https://man.openbsd.org/ssh_config
* https://man.openbsd.org/sshd_config

## TailScale VPN

* https://tailscale.com/kb/1151/what-is-tailscale
* https://tailscale.com/kb/1031/install-linux

## Tackling E-Mail Spoofing and Phishing

* https://blog.cloudflare.com/tackling-email-spoofing/

## SPAMHAUS Data Query Service (DQS):

* https://www.spamhaus.org/faq/section/DNSBL%20Usage
* https://www.spamhaus.com/free-trial/sign-up-for-a-free-data-query-service-account/

## Mail Server Checks (Online Tools)

* https://mxtoolbox.com/
* https://www.spf-record.com/
* https://dmarc.org/resources/deployment-tools/

## Sender Policy Framework (SPF)

* https://www.cloudflare.com/learning/dns/dns-records/dns-spf-record/
* https://datatracker.ietf.org/doc/html/rfc7208
* https://www.spf-record.com/

## DomainKeys Identified Mail (DKIM)

* https://www.cloudflare.com/learning/dns/dns-records/dns-dkim-record/
* https://linux.die.net/man/8/opendkim
* https://linux.die.net/man/5/opendkim.conf
* https://datatracker.ietf.org/doc/html/rfc6376

## Domain-based Message Authentication, Reporting & Conformance (DMARC)

* https://www.cloudflare.com/learning/dns/dns-records/dns-dmarc-record/
* https://dmarc.org/overview/
* https://dmarc.org/resources/specification/
* https://publicsuffix.org/ (organizational domains, downloaded nightly)
