# Same base image as the former ~/static container, pinned by digest.
ARG NGINX_IMAGE=nginxinc/nginx-unprivileged:1.30.6-alpine@sha256:f5116ed4606f3eb015dd4a8e28cb9b351476dc0ad4bc6e9f93b19cec130cdf03

# Self-signed placeholder, served only for a hostname whose certificate does
# not exist yet (e.g. before its first HTTP-01 issuance). Not a secret.
FROM ${NGINX_IMAGE} AS placeholder
USER root
RUN apk add --no-cache openssl \
    && openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -subj "/CN=mrelay-placeholder" \
        -keyout /placeholder.key -out /placeholder.crt 2>/dev/null \
    && chmod 644 /placeholder.key /placeholder.crt

FROM ${NGINX_IMAGE}
COPY --from=placeholder /placeholder.crt /placeholder.key /etc/nginx/placeholder/
COPY --chmod=755 ./render.sh ./watch.sh ./mta-sts-policy.sh /
# Runs at container start, before nginx (see the image's docker-entrypoint.sh)
COPY --chmod=755 ./40-mrelay.sh /docker-entrypoint.d/40-mrelay.sh
# Image default: uid 101 (nginx), listens on 8080/8443 inside the container
