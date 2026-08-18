FROM alpine:3.24
# postfix          - the MTA itself
# cyrus-sasl*      - PLAIN/LOGIN auth mechanisms for authenticating to the relay host
# ca-certificates  - trust store
# tzdata           - so TZ env var actually does something
# bash             - entrypoint.sh uses bash features
RUN set -eu; \
    apk update; \
    apk upgrade; \
    apk add --no-cache \
        postfix \
        cyrus-sasl \
        cyrus-sasl-login \
        ca-certificates \
        tzdata \
        bash; \
    rm -rf /tmp/* /var/cache/apk/*

COPY entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod +x /usr/local/bin/entrypoint.sh

EXPOSE 25

HEALTHCHECK --interval=60s --timeout=10s --retries=3 --start-period=30s \
    CMD postfix status || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
