FROM ubuntu:24.04 AS base

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y \
        locales supervisor cron rsyslog \
        postfix postfix-policyd-spf-python opendkim opendkim-tools \
        sendemail mailutils \
        htop vim iputils-ping dnsutils net-tools curl \
    # OpenDMARC from Ubuntu (fixes arrive with `make update`); without the
    # optional MySQL history database. publicsuffix: fallback list only (old
    # snapshot; the current one is downloaded, see opendmarc-psl.sh).
    && apt-get install -y --no-install-recommends \
        opendmarc publicsuffix dbconfig-no-thanks \
    && install -d /etc/opendmarc /run/opendmarc \
    && adduser opendmarc mail \
    && locale-gen en_US.UTF-8 \
    && update-locale LANG=en_US.UTF-8 \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

FROM base AS final

# Always lastest CA & TZ
RUN apt-get update \
    && apt-get install -y \
        ca-certificates tzdata \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

ARG MRELAY_TIMEZONE
ENV TZ=${MRELAY_TIMEZONE}
RUN ln -snf "/usr/share/zoneinfo/${TZ}" \
/etc/localtime && echo "${TZ}" > /etc/timezone

# Fixed user/group IDs for the services whose files live in ../mount on the
# host, so they never coincide with host system accounts (e.g. systemd-resolve,
# messagebus). The startup scripts re-own existing files, so upgrades need no
# manual step. IDs 2510 (TLS key readers) and 2511 (mrelay_certs) are reserved.
RUN set -e; \
    for spec in postfix:2501 postdrop:2502 opendkim:2503 opendmarc:2504 \
                policyd-spf:2505 syslog:2506; do \
        name=${spec%%:*}; id=${spec##*:}; \
        oldgid=$(getent group "$name" | cut -d: -f3); \
        groupmod -g "$id" "$name"; \
        find / -xdev -gid "$oldgid" -exec chgrp -h "$id" {} +; \
        if getent passwd "$name" >/dev/null; then \
            olduid=$(id -u "$name"); \
            usermod -u "$id" "$name"; \
            find / -xdev -uid "$olduid" -exec chown -h "$id" {} +; \
        fi; \
    done; \
    # chgrp clears the set-gid bit that local mail submission needs
    chmod g+s /usr/sbin/postqueue /usr/sbin/postdrop

COPY ./supervisord.conf /etc/supervisor/supervisord.conf
COPY --chmod=644 ./supervisord/postfix-main.conf /etc/postfix/postfix-main.conf
RUN mkdir /supervisord
COPY ./supervisord/*.sh /supervisord/
RUN chmod +x /supervisord/*.sh

COPY ./test-config.sh /test-config.sh
RUN chmod +x /test-config.sh

COPY ./entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

WORKDIR /

ENTRYPOINT [ "/entrypoint.sh" ]
