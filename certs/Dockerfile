# Official certbot image with the Cloudflare DNS plugin (it has no minor-version
# tags). Updates arrive with `make update` (fresh pull, no cache).
FROM certbot/dns-cloudflare:latest

COPY ./run.sh /run.sh
RUN chmod 755 /run.sh

# Runs as an unprivileged user (see docker-compose.yaml), never as root
USER 2511:2511

ENTRYPOINT [ "/run.sh" ]
