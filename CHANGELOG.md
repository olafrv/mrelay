# Changelog

Each version is a git tag (`git tag -l`); see *Versions and rollback* in the
README to run an older one. New changes are listed under *Unreleased* until
the next tag.

## Unreleased

### mrelay_postfix

- Blocklist rejections (554) no longer show the Spamhaus DQS hostname, which
  contains the private key.

### Upgrade notes

- Rebuild and recreate the container (`make update` does both). If clients
  were rejected before, replace the DQS key: they received it in the reply.

## v3.1.1 (2026-12-14): robots.txt on the MTA-STS hostname

### mrelay_web

- The MTA-STS hostname serves `/robots.txt` with `Disallow: /`, so search
  engines that find it in certificate logs stop crawling it.

### Upgrade notes

- `make web.start` (or the weekly `make update`) applies it; it matters only
  when `MRELAY_POSTFIX_MTA_STS_MODE` is set.

## v3.1.0 (2026-12-06): mail hostname page, abuse@

### mrelay_web

- The mail hostname answers every request with `200` and an empty page
  (before: 404), so scanners learn nothing. `/status` without the right
  `Authorization` header gets exactly the same answer (before: 404).
- Optional operator page for the mail hostname: if
  `mount/www/sites/<hostname>/index.html` exists, every path shows it (real
  files such as `.well-known/security.txt` are served) instead of the empty
  page. The README has an example that reveals nothing sensitive.

### Postfix

- `abuse@<domain>` is always accepted, like `postmaster@`, when
  `MRELAY_POSTFIX_RELAY_RECIPIENTS` is set.

### Upgrade notes

- `make web.start` (or the weekly `make update`) applies the web changes.
  Uptime monitors that expected a 404 on `https://<hostname>/` must expect
  200 now; monitors using `/status` with the header are unaffected.
- Optional: add an operator page (see *Security behaviour* in the README),
  then `make web.reload`.
- `make postfix.start` (or `make update`) applies the `abuse@` change; it
  matters only when `MRELAY_POSTFIX_RELAY_RECIPIENTS` is set.

## v3.0.1 (2026-12-06): documentation

No code changes since v3.0.0.

### Documentation

- README: new *Versions and rollback* section (run an older tag, return to
  `main`, publish a new version); the CHANGELOG is organised per version.
- README: the tunnel client section says which `.env` variables to set before
  `make tunnel.start`; the `make test.smoke` description lists the
  certificate checks.

## v3.0.0 (2026-12-06): Ubuntu 26.04 LTS, tunnel monitor removed

### Ubuntu 26.04 LTS

The Postfix image moves from Ubuntu 24.04 to 26.04 LTS (supported until 2031).

| Package | 24.04 | 26.04 |
|---|---|---|
| Postfix | 3.8.6 | 3.10.6 |
| OpenSSL | 3.0.13 | 3.5.5 (post-quantum key exchange for STARTTLS) |
| OpenDMARC | 1.4.2-4.1 | 1.4.2-5.1 |
| policyd-spf | 3.0.4 | 3.1.0 |
| rsyslog / supervisor | 8.2312 / 4.2.5 | 8.2512 / 4.3.0 |

### Tunnel monitor removed

`tunnel_monitor` (deprecated in v2.0.0) is removed: the folder, its image and
the `make tunnel.monitor.*` targets. `mrelay_web` replaces it:
`https://<hostname>/status` shows `OK` only when Postfix runs, the relay host
answers and the certificates are fine, and can require a token
(`MRELAY_WEB_STATUS_TOKEN`). The SSH tunnel itself (`tunnel/`) stays.

### Upgrade notes

- If `mrelay_tunnel_monitor` still runs, stop it **before** pulling this
  version (`make tunnel.monitor.stop`; afterwards only
  `docker rm -f mrelay_tunnel_monitor` works), start `mrelay_web`
  (`make web.start`) and point your uptime monitor at its status page
  (`make web.status.header`). Then remove the old image:
  `docker image rm <registry>/mrelay_tunnel_monitor`.
- Ubuntu 26.04: nothing to do by hand. `make postfix.start` (or
  `make update`) rebuilds the image; Postfix 3.10 refreshes its chroot on the
  volume by itself at start; the queue, keys and reports on `mount/postfix`
  are kept.
- Rolling back to Ubuntu 24.04: `git checkout v2.0.0`, then
  `make postfix.start` (see *Versions and rollback* in the README).

## v2.0.0 (2026-12-06): security hardening

The result of a security review. Every change works for any domain: new
behaviour is controlled by environment variables, with safe defaults. See
*Security behaviour* in the README for the summary.

### Upgrade notes

Read these before deploying to an existing server.

1. **New containers.** Certificates are now issued by `mrelay_certs`, not
   inside the Postfix container. Start it first:
   `make certs.start`. It reuses the certificates in `mount/letsencrypt`, so
   nothing is issued again unless renewal is due.
   `make web.start` is optional (see *mrelay_web* below).
2. **Postfix restarts with new user IDs** (2501-2506). Existing queue, report,
   key and log files are re-owned at start, nothing to do by hand.
3. **Other services that read the certificates** (for example a web server
   mounting `mount/letsencrypt`) need the reader group: add
   `group_add: ["2510"]` to them, or set `MRELAY_CERTS_READER_GID` to a group
   they already have. Private keys are now `640`, readable only by that group.
4. **Spamhaus now rejects** listed senders (before: only logged). Check
   `grep reject_warning mount/logs/mail.log` first; set
   `MRELAY_POSTFIX_SPAMHAUS_MODE=warn` to keep the old behaviour.
5. **Port 25 is published on IPv4 only** (`0.0.0.0:25`).
6. **`tunnel_monitor` is deprecated:** `mrelay_web` serves the same OK/ERROR at
   `https://<hostname>/status`; update your uptime monitor.
7. **Postfix needs a certificate to start.** Run `make certs.start` first;
   until the certificate is readable, port 25 stays closed.
8. **Reading logs on the host needs `sudo`** (`mount/logs` is `770`, files
   `640`).
9. **Protect `/status` (recommended):** set `MRELAY_WEB_STATUS_TOKEN`
   (`openssl rand -hex 16`), run `make web.start`, then add the header from
   `make web.status.header` to your uptime monitor; without it the monitor
   gets 404.
10. **Schedule `make update` weekly** on every host that runs mrelay
    containers (crontab line in the README, *Updates*): `make *.start` alone
    never installs security updates.

### New: `mrelay_certs` container

- Issues and renews the Let's Encrypt certificate (Cloudflare DNS-01) for the
  domain, hostname and `MRELAY_POSTFIX_CERTBOT_EXTRA_DOMAINS`, and HTTP-01
  certificates for `MRELAY_WEB_ACME_DOMAINS`.
- The only container with the Cloudflare token, as a file
  (`mount/secrets/cloudflare.ini`, written by `make certs.secret`), not an
  environment variable. Runs as uid 2511, no capabilities, read-only.
- Postfix and `mrelay_web` notice a new certificate by themselves and reload,
  no restart and no signal between containers.
- A failed renewal no longer stops Postfix: it keeps the current certificate,
  and with no certificate at all Postfix waits instead of crashing.
- **STARTTLS is required:** Postfix does not accept mail without a readable
  certificate (port 25 closed, senders retry later; `/status` shows ERROR),
  and stops if the certificate becomes unreadable.
  `MRELAY_POSTFIX_REQUIRE_TLS=0` allows running without STARTTLS.
- `make certs.status|list|renew|renew.dry|renew.force|logs`.

### New: `mrelay_web` container (optional)

- Static sites from `mount/www/sites/<host>/`, plus an optional
  `<host>.conf` snippet per site (`MRELAY_WEB_SITES`).
- `https://<hostname>/status`: `OK` only when Postfix runs, the relay host
  answers and the certificates are fine (more than 14 days left).
  With `MRELAY_WEB_STATUS_TOKEN` it answers only with the header
  `Authorization: Bearer <token>`, 404 otherwise (the error reasons can name
  internal hosts); `make web.status.header` prints what to configure in the
  uptime monitor.
- The MTA-STS policy at `https://mta-sts.<domain>/.well-known/mta-sts.txt`
  (`MRELAY_POSTFIX_MTA_STS_MODE=testing|enforce`); `make dns.mta-sts` prints
  the DNS records (MTA-STS and TLS reporting) and compares them with what is
  published.
- Hardened nginx (Alpine's package): uid 101, no capabilities, read-only, no
  secrets, unknown hostnames get no answer, GET only, HSTS, rate limited.
- Nothing reveals the server software: no `Server` header (headers-more
  module), and error pages and redirects carry only the status code instead
  of nginx's default pages.

### Postfix: incoming mail

- **Spoofing:** mail from outside that uses your domain or hostname as sender
  is rejected (the checks were tied to one domain before).
- **Forged `Authentication-Results`** headers that name your hostname are
  removed before the filters and the mailbox see them.
- **OpenDMARC** rejects messages with several addresses in `From:`.
- **Spamhaus:** listed senders are rejected (`MRELAY_POSTFIX_SPAMHAUS_MODE`,
  `reject` by default, `warn` to only log).
- **Filter failure:** when OpenDKIM or OpenDMARC does not answer, senders are
  told to retry later instead of the mail being accepted unchecked
  (`MRELAY_POSTFIX_MILTER_DEFAULT_ACTION`, `tempfail` by default).
- **Valid recipients:** `MRELAY_POSTFIX_RELAY_RECIPIENTS` (addresses or
  `@domain`) rejects unknown recipients during SMTP. Empty (default): any
  address, with a warning at start. `dmarc@`, `tlsrpt@` and `postmaster@` are
  always accepted.
- **Rate limits per client:** 30 connections, 30 messages, 100 recipients and
  20 new TLS sessions per minute, 10 connections at the same time.
- **DMARC report mailbox:** reports over 1 MB are dropped, a folder over
  100 MB makes senders retry later, reports are kept 90 days (was 7).

### Postfix: outgoing mail

- TLS when the other server offers it, also to the relay host.
- OpenDKIM falls back to verify-only when its DNS key does not match, instead
  of stopping.

### Postfix: container

- The Postfix chroot (on the `mount/postfix` volume) is refreshed at every
  start: its copies of the system libraries, `/etc` files and CA certificates
  stayed from the image that created the volume (`... differ` warnings).
  Newer Postfix packages (Ubuntu 26.04) do this themselves; then it is skipped.
- Ready for Ubuntu 26.04: the obsolete `smtpd_use_tls` setting is removed
  (`smtpd_tls_security_level` replaces it), and the configuration template is
  always installed with mode 644 (Postfix warns about writable files).
- Fixed user IDs for the services (2501-2506): files on the volumes keep their
  owner across image updates.
- Secrets are no longer written to `/etc/environment`.
- `master.cf` is no longer extended twice on a container restart.
- Postfix logs through rsyslog only (`maillog_file` removed: it stopped
  `postsuper` with a permission error).
- Log files are not readable by other users on the host.
- OpenDMARC comes from Ubuntu's package instead of being built from the 2021
  source: fixes arrive with `make update`, and the image builds faster.
- OpenDMARC now uses the Public Suffix List: it was downloaded every night
  but never configured, so organizational domains like `example.co.uk` were
  wrong (relaxed alignment). The current list comes from publicsuffix.org at
  start and nightly; a failed or invalid download keeps the previous list
  (Ubuntu's older copy only as a last resort).
- Without a Spamhaus key, Postfix no longer fails on empty restriction
  classes.

### SSH tunnel

- The public server's host key is checked: recorded on first use
  (`mount/tunnel/known_hosts`), or pinned with
  `MRELAY_TUNNEL_SSH_KNOWN_HOSTS`. Before, any key was accepted.
- `make tunnel.authorized_keys` prints a restricted `authorized_keys` line:
  the key can only open the configured forward.
- The key's checksum is no longer logged; the entrypoint runs with bash (it
  used bash syntax under `/bin/sh`).
- The README recommends `GatewayPorts clientspecified` instead of `yes`.

### DNS

- README: new *DNS Records* section with every record (A, MX, PTR, SPF,
  DMARC, DKIM, MTA-STS, TLS reporting), which are required, and the order
  on a new server.
- `make dns.basic` (also part of `make dns`) checks the A, MX and PTR records.
- `make dns.dmarc` suggests `rua=mailto:dmarc@<domain>`, where mrelay saves
  the reports (it suggested `postmaster@`, where they were not saved), and no
  longer suggests strict alignment.
- `make dns.spf` no longer suggests `v=spf1 mx -all` for everyone: the record
  must list every server or provider that sends mail for the domain.
- `make dns.*` no longer stop with an error when a record is missing.

### Build and tooling

- `make install.docker` downloads the install script from a fixed commit.
- **`make update`** (security updates): rebuilds the mrelay containers running
  on the host from the newest base images and packages, without the build
  cache, restarts them and runs the live checks. Before, `make *.start` reused
  the cached base image and `apt-get` layer, so packages were never updated.
  Run it weekly (see *Updates* in the README).
- Base images follow update-friendly tags: `alpine:3` (`mrelay_web`, nginx
  from Alpine's packages) and `certbot/dns-cloudflare:latest`; `make build` (published images) also
  pulls fresh base images without cache.

### Tests

- `make test.config`: configuration checks in throwaway containers with the
  `example.test` domain (Postfix, certs, web, tunnel); `LIVE=1` runs the
  Postfix checks on the running container.
- `make test.smoke`: full start of the Postfix image, including an upgrade
  from the old user IDs, delivery, filter failure, the DMARC mailbox limits
  and a certificate picked up without restart.
- `make test` (SMTP tests with swaks, no prompts; needs `MRELAY_TEST_RCPT`)
  and `make web.test` against the live server.

### New variables

All optional. See the README table.

`MRELAY_CERTS_READER_GID`, `MRELAY_WEB_SITES`, `MRELAY_WEB_ACME_DOMAINS`,
`MRELAY_WEB_STATUS`, `MRELAY_WEB_STATUS_TOKEN`, `MRELAY_WEB_BIND`, `MRELAY_WEB_HTTP_PORT`,
`MRELAY_WEB_HTTPS_PORT`, `MRELAY_POSTFIX_MTA_STS_MODE`,
`MRELAY_POSTFIX_SPAMHAUS_MODE`, `MRELAY_POSTFIX_MILTER_DEFAULT_ACTION`,
`MRELAY_POSTFIX_REQUIRE_TLS`,
`MRELAY_POSTFIX_RELAY_RECIPIENTS`, `MRELAY_TUNNEL_SSH_KNOWN_HOSTS`,
`MRELAY_TEST_RCPT`, `MRELAY_TEST_SENDER_DOMAIN`, and the tuning intervals
`MRELAY_CERTS_INTERVAL`, `MRELAY_CERT_WATCH_INTERVAL`,
`MRELAY_RELAY_STATUS_INTERVAL`, `MRELAY_WEB_WATCH_INTERVAL`.

## v1.0.0: before the security review

Postfix with Let's Encrypt inside its container, the tunnel monitor for
status, and the SSH tunnel or Tailscale to the local server. No changelog was
kept for this and earlier versions; see `git log v1.0.0`.
