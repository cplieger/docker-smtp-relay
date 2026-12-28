# check=error=true

# Alpine builds Postfix without Berkeley DB, so every generated map must name lmdb:
# explicitly: hash: and btree: open FATALLY at runtime ("Berkeley DB support for
# 'hash:...' is not available for this OS distribution") while postconf -m still
# lists them, so only a real map open catches the mistake.
FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS base

# apk upgrade: the pinned base ships some packages (e.g. libssl3) at a stale,
# CVE-affected revision; upgrading floats them forward on each rebuild.
# The numeric IDs stay the same from image to image (postfix 100:101, postdrop 102), so
# an existing spool volume keeps its owner. The postfix package takes accounts it finds.
# The accounts are created before apk runs: busybox's post-upgrade script adds
# klogd at the first free system IDs, and in 1.38.0-r10 it took 100:101.
# A new PKG_REFRESH value busts the cache for this layer, since BuildKit keys each
# later RUN in the stage on the build args in scope. Without it BuildKit restores
# the layer verbatim on every rebuild, so `apk upgrade` floats nothing forward
# after the first build. The `echo` only logs the value.
ARG PKG_REFRESH=static
RUN echo "OS package refresh: ${PKG_REFRESH}" \
    && addgroup -S -g 101 postfix \
    && addgroup -S -g 102 postdrop \
    && adduser -S -u 100 -H -h /var/spool/postfix -G postfix -g postfix postfix \
    && addgroup postfix mail \
    # spawn(8) refuses to run the METRICS_PORT responder as root or the mail owner.
    # postdrop stays a supplementary group: su gives it to the queue reader, and
    # spawn(8) sets only the primary group, so the responder never holds it.
    && adduser -S -u 103 -H -h /var/empty -s /sbin/nologin -G nogroup smtp-metrics \
    && addgroup smtp-metrics postdrop \
    && apk upgrade --no-cache \
    && apk add --no-cache \
        ca-certificates \
        cyrus-sasl \
        cyrus-sasl-login \
        postfix \
    && install -d -m 700 -o smtp-metrics -g nogroup /run/smtp-relay

COPY LICENSE NOTICE /usr/share/licenses/smtp-relay/

# Reads a copy of base's package database, so the tools installed here are never
# counted as image packages.
FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS apk-licenses
RUN apk add --no-cache bzip2 curl lzip spdx-licenses-text tar xz zstd
COPY --from=base /lib/apk/db/installed /image/lib/apk/db/installed
COPY --from=base /etc/alpine-release /image/etc/alpine-release
COPY --from=base /etc/apk/arch /image/etc/apk/arch
COPY scripts/collect-licenses.sh licenses/APK-MANIFEST /tmp/apk-licenses/
RUN sh /tmp/apk-licenses/collect-licenses.sh --apk /image \
        --manifest /tmp/apk-licenses/APK-MANIFEST --out /out/usr/share/licenses

# promtool's text-format parser checks the METRICS_PORT exposition in the test
# stage and in tests/image-smoke.conf, which reads this reference. Never shipped.
FROM prom/prometheus:v3.17.0@sha256:a6f2ddb4d32d78318cb4b13444db5bc15121785be19b74599ae1067a9a20761c AS promtool

# Test stage - runs the golden-file config tests, and looks whether Alpine's Postfix
# has what the generated config asks for. A failure fails the build. hash: and btree:
# are deliberately NOT asserted present: postconf -m lists them but opening one is
# fatal, so the rendered SASL map is instead proven OPENABLE through the exact spec
# the entrypoint emits.
FROM base AS test
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]
COPY --chmod=755 validate.sh recipient-filter.sh entrypoint.sh metrics-reader.sh metrics-responder.sh /usr/local/bin/
COPY --from=promtool /bin/promtool /usr/local/bin/promtool
COPY tests/render-test.sh /tmp/tests/render-test.sh
COPY tests/golden/ /tmp/tests/golden/
RUN command -v promtool >/dev/null \
    && ENTRYPOINT_DIR=/usr/local/bin sh /tmp/tests/render-test.sh \
    && postconf -A >/tmp/sasl-client-types \
    && { grep -qx cyrus /tmp/sasl-client-types \
      || { printf '%s\n' 'FAIL: cyrus missing from postconf -A (SASL client auth not compiled in)' >&2; exit 1; }; } \
    && postconf -m >/tmp/map-types \
    # Only the types the generated config names. hash and btree are deliberately
    # absent: postconf -m lists them, but opening one is fatal here, so
    # asserting their presence would pin a capability this image lacks.
    && for m in cidr lmdb regexp; do \
         grep -qx "$m" /tmp/map-types \
           || { printf 'FAIL: map type %s missing from postconf -m\n' "$m" >&2; exit 1; }; \
       done \
    && { test -g /usr/sbin/postdrop \
      || { printf '%s\n' 'FAIL: /usr/sbin/postdrop lost its setgid bit' >&2; exit 1; }; } \
    && { test -g /usr/sbin/postqueue \
      || { printf '%s\n' 'FAIL: /usr/sbin/postqueue lost its setgid bit' >&2; exit 1; }; } \
    # METRICS_PORT reads the queue through group membership, which works on
    # every spool filesystem, so no POSIX ACL tool ships.
    && { ! command -v setfacl >/dev/null \
      || { printf '%s\n' 'FAIL: setfacl is in the image' >&2; exit 1; }; } \
    && apk info >/tmp/apk-packages \
    && { ! grep -q '^acl' /tmp/apk-packages \
      || { printf '%s\n' 'FAIL: an acl package is installed' >&2; exit 1; }; } \
    && reader_groups=" $(su -s /bin/sh smtp-metrics -c 'id -G') " \
    && case "$reader_groups" in \
         *" $(getent group postdrop | cut -d: -f3) "*) ;; \
         *) printf 'FAIL: su does not give smtp-metrics the postdrop group (groups:%s)\n' "$reader_groups" >&2; exit 1 ;; \
       esac \
    && { [ "$(id -g smtp-metrics)" != "$(getent group postdrop | cut -d: -f3)" ] \
      || { printf '%s\n' 'FAIL: postdrop is the primary group of smtp-metrics, which spawn(8) would give the responder' >&2; exit 1; }; } \
    && { [ "$(stat -c '%U %a' /run/smtp-relay)" = 'smtp-metrics 700' ] \
      || { printf 'FAIL: /run/smtp-relay is %s, not smtp-metrics 700\n' "$(stat -c '%U %a' /run/smtp-relay)" >&2; exit 1; }; } \
    # The postfix UID and GID and the postdrop GID keep a spool volume's numeric
    # ownership; smtp-metrics is checked too, so no account ID moves unnoticed.
    && ids="$(id -u postfix):$(id -g postfix) $(getent group postdrop | cut -d: -f3) $(id -u smtp-metrics)" \
    && { [ "$ids" = '100:101 102 103' ] \
      || { printf 'FAIL: account IDs are %s, want postfix 100:101, postdrop 102, smtp-metrics 103\n' "$ids" >&2; exit 1; }; } \
    # Turns silent hardening regressions (a toolchain or makedefs change) into
    # build failures. pax-utils (scanelf) is test-stage-only and never ships. If a
    && env CONF_DIR=/etc/postfix RELAY_HOST=smtp.example.com \
        RECIPIENT_RESTRICTIONS="ops@example.com" \
        sh /usr/local/bin/entrypoint.sh render \
    && newaliases \
    && postfix set-permissions \
    && postfix check \
    # Below the release's own level, postfix(1) logs a reminder on every call. After a
    # new release line, read COMPATIBILITY_README and raise the level in entrypoint.sh.
    && { test "$(postconf -h compatibility_level)" = "$(postconf -dh mail_version | cut -d. -f1,2)" \
      || { printf 'FAIL: compatibility_level %s does not fit Postfix %s\n' \
             "$(postconf -h compatibility_level)" "$(postconf -dh mail_version)" >&2; exit 1; }; } \
    && { test "$(postconf -hx smtputf8_enable)" = "yes" \
      || { printf '%s\n' 'FAIL: smtputf8_enable is not yes in the rendered config' >&2; exit 1; }; } \
    && { test "$(postmap -q ops@example.com regexp:/etc/postfix/recipient_access)" = "OK" \
      || { printf '%s\n' 'FAIL: regexp lookup of ops@example.com in recipient_access did not return OK' >&2; exit 1; }; } \
    && printf '%s\n' 'smtp.example.com probe:secret' >/tmp/sasl-probe \
    && postmap /tmp/sasl-probe \
    && { test -f /tmp/sasl-probe.lmdb \
      || { printf '%s\n' 'FAIL: postmap did not produce /tmp/sasl-probe.lmdb (lmdb default map type broken)' >&2; exit 1; }; } \
    # The rendered SASL map must be OPENABLE, not merely present: postconf -m
    # still LISTS hash, and postmap writes .lmdb whatever main.cf says, so neither
    # check above can see the mismatch — only opening the spec the entrypoint
    # actually rendered can. Interior spaces in the password ride along, pinning
    # the issue-392 credential shape end to end in the real image.
    && env CONF_DIR=/etc/postfix RELAY_HOST=smtp.example.com \
        RELAY_LOGIN=probe@example.com RELAY_PASSWORD='aaaa bbbb cccc dddd' \
        sh /usr/local/bin/entrypoint.sh render \
    && sasl_spec=$(postconf -hx smtp_sasl_password_maps) \
    && { test -n "$sasl_spec" \
      || { printf '%s\n' 'FAIL: smtp_sasl_password_maps is empty in a render that set RELAY_LOGIN/RELAY_PASSWORD' >&2; exit 1; }; } \
    && case "$sasl_spec" in \
         hash:* | btree:*) \
           printf 'FAIL: smtp_sasl_password_maps uses a Berkeley DB map type this build cannot open: %s\n' \
             "$sasl_spec" >&2; exit 1 ;; \
       esac \
    && printf '%s\n' 'smtp.example.com probe@example.com:aaaa bbbb cccc dddd' \
        >"${sasl_spec#*:}" \
    && postmap "${sasl_spec#*:}" \
    && { test "$(postmap -q smtp.example.com "$sasl_spec")" = 'probe@example.com:aaaa bbbb cccc dddd' \
      || { printf 'FAIL: lookup through the rendered map spec %s did not return the credential verbatim (got %s)\n' \
             "$sasl_spec" "$(postmap -q smtp.example.com "$sasl_spec" 2>&1)" >&2; exit 1; }; } \
    && rm -f "${sasl_spec#*:}" "${sasl_spec#*:}".lmdb "${sasl_spec#*:}".db \
    # The METRICS_PORT service must pass postfix check against the stock
    # master.cf, and a render without it must restore that file byte for byte.
    && cp /etc/postfix/master.cf /tmp/master.cf.stock \
    && env CONF_DIR=/etc/postfix RELAY_HOST=smtp.example.com METRICS_PORT=9154 \
        sh /usr/local/bin/entrypoint.sh render \
    && postfix check \
    && metrics_entry=$(postconf -M 9154/inet) \
    && case "$metrics_entry" in \
         *' spawn '*'user=smtp-metrics argv=/usr/local/bin/metrics-responder.sh /usr/share/smtp-relay/build-info /run/smtp-relay/queue-summary 60'*) ;; \
         *) printf 'FAIL: postconf -M does not show the rendered METRICS_PORT service: %s\n' "$metrics_entry" >&2; exit 1 ;; \
       esac \
    && env CONF_DIR=/etc/postfix RELAY_HOST=smtp.example.com \
        sh /usr/local/bin/entrypoint.sh render \
    && { cmp /tmp/master.cf.stock /etc/postfix/master.cf \
      || { printf '%s\n' 'FAIL: a render without METRICS_PORT left master.cf different from the stock file' >&2; exit 1; }; } \
    && rm -f /tmp/sasl-probe /tmp/sasl-probe.lmdb /tmp/map-types \
        /tmp/sasl-client-types /tmp/master.cf.stock /tmp/apk-packages \
    && touch /tmp/tests-passed

# Must remain the last stage so the centralized CI build-gate, which builds the
# default target, produces it. Install packages in base, never here: the
# apk-licenses stage reads base's package database, so a package added here
# would ship with no license text.
FROM base AS final

COPY --chmod=755 validate.sh recipient-filter.sh entrypoint.sh metrics-reader.sh metrics-responder.sh /usr/local/bin/

# The METRICS_PORT responder reads this for smtp_relay_build_info. The release
# workflow passes the image tag as BUILD_VERSION.
ARG BUILD_VERSION=dev
RUN mkdir -p /usr/share/smtp-relay \
    && printf 'version=%s\npostfix_version=%s\n' "$BUILD_VERSION" "$(postconf -dh mail_version)" \
        >/usr/share/smtp-relay/build-info

# A 0-byte marker from the test stage, so building `final` forces the build-time
# golden tests to run and pass first. The tests/ tree never reaches the runtime image.
COPY --from=test /tmp/tests-passed /tmp/tests-passed
COPY --from=apk-licenses /out/usr/share/licenses/ /usr/share/licenses/

EXPOSE 25

# Postfix master needs root to bind port 25; smtpd workers drop to the
# unprivileged postfix user internally. Overridable at run time (compose `user:`).
# AVD-DS-0002 is suppressed via .trivyignore at the repo root.
# hadolint ignore=DL3002
USER 0:0

# DL3025 wants JSON notation, which cannot run this: the probe pipes nc's banner
# into grep and redirects stdin from /dev/null, and exec form supports neither.
# This image runs Postfix behind a shell entrypoint, so it will never be
# shell-less — the distroless case the rule guards does not arise here.
# hadolint ignore=DL3025
HEALTHCHECK --interval=30s --timeout=5s --retries=3 --start-period=15s \
    CMD nc -w 3 127.0.0.1 25 < /dev/null | grep -q '^220 ' || exit 1
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
