FROM ubuntu:24.04 AS base

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y \
        locales supervisor cron rsyslog \
        postfix postfix-policyd-spf-python opendkim opendkim-tools \
        sendemail mailutils \
        htop vim iputils-ping dnsutils net-tools curl \
    && locale-gen en_US.UTF-8 \
    && update-locale LANG=en_US.UTF-8 \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

FROM base AS opendmarc

# The download is checked, so a changed tarball cannot get into the image.
# The version and its checksum change together.
ARG OPENDMARC_VERSION=1-4-2
ARG OPENDMARC_SHA256=ee1dcdd158fd5fd2b16de2b86980c4a4be60a070641ca19591a713da4e4008bb
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y \
        ca-certificates \
        autoconf automake gcc g++ libc-dev libtool make \
        libmilter-dev libmilter1.0.1 curl \
    && update-ca-certificates \
    && curl -fL -o /tmp/opendmarc.tar.gz \
    https://github.com/trusteddomainproject/OpenDMARC/archive/refs/tags/rel-opendmarc-${OPENDMARC_VERSION}.tar.gz \
    && echo "${OPENDMARC_SHA256}  /tmp/opendmarc.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/opendmarc.tar.gz -C /tmp/ \
    && cd /tmp/OpenDMARC-* \
    && autoreconf -v -i \
    && ./configure \
        --prefix=/usr \
        --sysconfdir=/etc/opendmarc \
        # documentation will be deleted with rm -rf /tmp/OpenDMARC-*
        --docdir=/tmp/opendmarc/doc \
        --infodir=/tmp/opendmarc/info \
        --mandir=/tmp/opendmarc/man \
    && make \
    && addgroup --system opendmarc \
    && adduser --system --disabled-password --shell /sbin/nologin \
        --no-create-home --home /run/opendmarc \
        --ingroup opendmarc --gecos opendmarc \
        opendmarc \
    && adduser opendmarc mail \
    && make install \
    && install -d -o opendmarc -g opendmarc /run/opendmarc/ \
    && install -d /etc/opendmarc/conf.d/ \
    && rm -rf /tmp/OpenDMARC-* /tmp/opendmarc* \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

FROM opendmarc AS final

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
COPY ./supervisord/postfix-main.conf /etc/postfix/postfix-main.conf
RUN mkdir /supervisord
COPY ./supervisord/*.sh /supervisord/
RUN chmod +x /supervisord/*.sh

COPY ./test-config.sh /test-config.sh
RUN chmod +x /test-config.sh

COPY ./entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

WORKDIR /

ENTRYPOINT [ "/entrypoint.sh" ]
