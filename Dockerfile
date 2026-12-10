FROM alpine:3.25

# Fixed UIDs/GIDs for the postfix accounts.
# Without this, Alpine's package install scripts pick the lowest free system ID
# (100-999), which can shift between rebuilds (the weekly no-cache build) and
# leave the persistent spool volume owned by the wrong UID. Example: busybox
# 1.37.0-r32's post-upgrade script creates klogd, which took 100/101.
# The IDs below are outside the system range, so no package script will ever
# allocate them, even if the base image gains new system users.
# entrypoint.sh re-owns the spool on start if the volume uses other IDs.
# The two `test` lines fail the build if the package scripts end up with other IDs.
ARG POSTFIX_UID=2525
ARG POSTFIX_GID=2525
ARG POSTDROP_GID=2526

# postfix          - the MTA itself
# cyrus-sasl*      - PLAIN/LOGIN auth mechanisms for authenticating to the relay host
# ca-certificates  - trust store
# tzdata           - so TZ env var actually does something
# bash             - entrypoint.sh uses bash features
RUN set -eu; \
    addgroup -S -g "${POSTFIX_GID}" postfix; \
    addgroup -S -g "${POSTDROP_GID}" postdrop; \
    adduser -S -D -H -h /var/spool/postfix -s /sbin/nologin \
        -u "${POSTFIX_UID}" -G postfix postfix; \
    addgroup postfix mail; \
    # No `apk update`: --no-cache fetches a fresh index on every apk call.
    # Keep `apk upgrade`: the alpine:3.x tag is rebuilt only occasionally, and
    # `apk add` does not upgrade packages already in the base image (e.g.
    # libssl3, zlib, busybox), so without it security fixes released since
    # the tag was built never reach the image.
    apk upgrade --no-cache; \
    apk add --no-cache \
        postfix \
        cyrus-sasl \
        cyrus-sasl-login \
        ca-certificates \
        tzdata \
        bash; \
    test "$(id -u postfix)" = "${POSTFIX_UID}"; \
    test "$(getent group postdrop | cut -d: -f3)" = "${POSTDROP_GID}"; \
    rm -rf /tmp/* /var/cache/apk/*

COPY entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod +x /usr/local/bin/entrypoint.sh

EXPOSE 25

HEALTHCHECK --interval=60s --timeout=10s --retries=3 --start-period=30s \
    CMD postfix status || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
