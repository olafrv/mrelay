# Official certbot image with the Cloudflare DNS plugin, pinned by digest.
FROM certbot/dns-cloudflare:v5.10.0@sha256:6d5e1e84f687ce81786c97cbeccb9dda94d86bbb29a81dbb85527bd68008d77d

COPY ./run.sh /run.sh
RUN chmod 755 /run.sh

# Runs as an unprivileged user (see docker-compose.yaml), never as root
USER 2511:2511

ENTRYPOINT [ "/run.sh" ]
