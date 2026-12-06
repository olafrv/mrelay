# Alpine's nginx package: security updates arrive with `make update` (fresh
# base image and apk packages), and its headers-more module removes the Server
# header (open source nginx can only hide the version).
ARG ALPINE_IMAGE=alpine:3

# Self-signed placeholder, served only for a hostname whose certificate does
# not exist yet (e.g. before its first HTTP-01 issuance). Not a secret.
FROM ${ALPINE_IMAGE} AS placeholder
RUN apk add --no-cache openssl \
    && openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -subj "/CN=mrelay-placeholder" \
        -keyout /placeholder.key -out /placeholder.crt 2>/dev/null \
    && chmod 644 /placeholder.key /placeholder.crt

FROM ${ALPINE_IMAGE}
# curl: used by the tests and for diagnostics inside the container
RUN apk add --no-cache nginx nginx-mod-http-headers-more curl \
    && rm -f /etc/nginx/http.d/*.conf
COPY --from=placeholder /placeholder.crt /placeholder.key /etc/nginx/placeholder/
COPY ./nginx.conf /etc/nginx/nginx.conf
COPY --chmod=755 ./entrypoint.sh ./render.sh ./watch.sh ./mta-sts-policy.sh /
# Runs as uid 101 (docker-compose.yaml), listens on 8080/8443 inside the container
USER 101:101
EXPOSE 8080 8443
STOPSIGNAL SIGQUIT
ENTRYPOINT [ "/entrypoint.sh" ]
