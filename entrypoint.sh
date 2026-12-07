#!/usr/bin/env bash
set -euo pipefail

log() { echo "[entrypoint] $*"; }

: "${HOSTNAME:=$(hostname -f 2>/dev/null || hostname)}"
: "${RELAYHOST:=}"
: "${RELAYHOST_USERNAME:=}"
: "${RELAYHOST_PASSWORD:=}"
: "${ALLOWED_SENDER_DOMAINS:=}"

# --- Timezone --------------------------------------------------------------
if [ -n "${TZ:-}" ] && [ -f "/usr/share/zoneinfo/${TZ}" ]; then
    ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime
    echo "$TZ" > /etc/timezone
fi

echo "$HOSTNAME" > /etc/mailname

# --- Base postfix config -----------------------------------------------
postconf -e "myhostname = ${HOSTNAME}"
postconf -e "mydomain = ${HOSTNAME#*.}"
postconf -e "smtpd_banner = \$myhostname ESMTP"
postconf -e "biff = no"
postconf -e "append_dot_mydomain = no"
postconf -e "readme_directory = no"
# 3.11 = level named in Postfix 3.11's backwards-compatibility warning.
# Changes vs 3.6 (COMPATIBILITY_README): default smtp_tls_security_level
# empty -> may (overridden below when RELAYHOST is set) and
# smtp_tlsrpt_skip_reused_handshakes yes -> no (TLSRPT is not enabled).
postconf -e "compatibility_level = 3.11"
postconf -e "mynetworks_style = subnet"
postconf -e "inet_protocols = all"
postconf -e "mydestination = localhost"
# Postfix >= 3.4 can log straight to stdout, no syslog daemon needed in the container
postconf -e "maillog_file = /dev/stdout"

# --- Relay host / SASL auth -------------------------------------------------
if [ -n "$RELAYHOST" ]; then
    postconf -e "relayhost = ${RELAYHOST}"
    postconf -e "smtp_sasl_auth_enable = yes"
    postconf -e "smtp_sasl_password_maps = lmdb:/etc/postfix/sasl_passwd"
    postconf -e "smtp_sasl_security_options = noanonymous"
    postconf -e "smtp_sasl_tls_security_options = noanonymous"
    postconf -e "smtp_tls_security_level = encrypt"

    if [ -n "$RELAYHOST_USERNAME" ] && [ -n "$RELAYHOST_PASSWORD" ]; then
        echo "${RELAYHOST} ${RELAYHOST_USERNAME}:${RELAYHOST_PASSWORD}" > /etc/postfix/sasl_passwd
        postmap lmdb:/etc/postfix/sasl_passwd
        chmod 600 /etc/postfix/sasl_passwd /etc/postfix/sasl_passwd.lmdb
    fi
fi

# --- Restrict relaying to your own sender domains (avoid becoming an open relay)
if [ -n "$ALLOWED_SENDER_DOMAINS" ]; then
    : > /etc/postfix/allowed_sender_domains
    for d in $ALLOWED_SENDER_DOMAINS; do
        echo "${d} OK" >> /etc/postfix/allowed_sender_domains
    done
    postmap lmdb:/etc/postfix/allowed_sender_domains

    postconf -e "smtpd_sender_restrictions = check_sender_access lmdb:/etc/postfix/allowed_sender_domains, reject"
    postconf -e "smtpd_relay_restrictions = permit_mynetworks, permit_sasl_authenticated, defer_unauth_destination"
fi

# --- Generic POSTFIX_* passthrough, applied last so it can override anything above
while IFS='=' read -r key value; do
    [ -z "$key" ] && continue
    param="${key#POSTFIX_}"
    log "postconf override: ${param} = ${value}"
    postconf -e "${param} = ${value}"
done < <(env | grep '^POSTFIX_' || true)

# --- Spool ownership ---------------------------------------------------------
# The spool is a persistent volume, but the postfix UID/GID come from the image.
# If they ever differ (image rebuilt with other IDs), postfix refuses to start
# ("postsuper: fatal: scan_dir_push: open directory ...: Permission denied").
# Re-assert the standard ownership/modes from postfix-files on every start.
fix_spool_permissions() {
    local q
    q="$(postconf -h queue_directory)"
    [ -d "$q" ] || return 0

    local d
    for d in active bounce corrupt defer deferred flush hold incoming private saved trace; do
        mkdir -p "$q/$d"
        chown -R postfix:root "$q/$d"
        chmod 700 "$q/$d"
    done

    mkdir -p "$q/maildrop" "$q/public" "$q/pid"
    chown -R postfix:postdrop "$q/maildrop" "$q/public"
    chmod 730 "$q/maildrop"
    chmod 710 "$q/public"
    chown root:root "$q/pid"
    chmod 755 "$q/pid"

    # The data directory (TLS session cache, etc.) is not on the volume,
    # but cover it in case it ever is.
    local data
    data="$(postconf -h data_directory)"
    if [ -d "$data" ]; then
        chown -R postfix:root "$data"
        chmod 700 "$data"
    fi
}

if [ "$(stat -c %u "$(postconf -h queue_directory)/defer" 2>/dev/null || echo none)" != "$(id -u postfix)" ]; then
    log "spool ownership does not match postfix uid $(id -u postfix), fixing"
fi
fix_spool_permissions

log "starting postfix in foreground"
exec postfix start-fg
