# check=error=true

# versioning=semver keeps Renovate off this repo's ancient non-semver v20010228*
# tags, which semver-coerced ordering would otherwise rank highest.
# renovate: datasource=github-tags depName=vdukhovni/postfix versioning=semver
ARG POSTFIX_VERSION=v3.11.8
# github-tags exposes the git sha, not the tarball hash, so the repin task
# recomputes this from the marker URL below on a version bump.
# repin: dep=vdukhovni/postfix url=https://ftp.cs.uu.nl/mirror/postfix/postfix-release/official/postfix-{version_nov}.tar.gz
ARG POSTFIX_SHA256=244bca208c86f678ad0a72ff1f744ec8ef922ccf3310851f6c992ff44bb5b4ff

# -DNO_DB compiles Berkeley DB out, so every generated map must name lmdb:
# explicitly: hash: and btree: open FATALLY at runtime ("Berkeley DB support for
# 'hash:...' is not available for this OS distribution") while postconf -m still
# lists them, so only a real map open catches the mistake. The transparent
# hash:->lmdb: redirect in NON_BERKELEYDB_README applies only at migration level
# enable-redirect/enable-reindex, and the shipped default is `disable`.
FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS builder

SHELL ["/bin/ash", "-eo", "pipefail", "-c"]

# Build-only deps: discarded with this stage, so their versions never reach the
# shipped artifact and stay unpinned. Postfix itself is version+SHA pinned above.
# Keep the builder's Postfix IDs aligned with base; COPY preserves numeric ownership.
# hadolint ignore=DL3018
RUN addgroup -S -g 101 postfix \
    && addgroup -S -g 102 postdrop \
    && adduser -S -u 100 -H -h /var/spool/postfix -G postfix -g postfix postfix \
    && apk add --no-cache \
        build-base \
        coreutils \
        cyrus-sasl-dev \
        gpgv \
        icu-dev \
        linux-headers \
        lmdb-dev \
        m4 \
        openssl-dev \
        pcre2-dev \
        pkgconf

ARG POSTFIX_VERSION
ARG POSTFIX_SHA256
WORKDIR /build/postfix
# Postfix release signing key (fingerprint
# 622C7C012254C186677469C50C0B590E80CA15A7), cross-checked against high5.nl,
# ftp.porcupine.org and keyserver.ubuntu.com. gpgv authenticates the publisher
# independently of the mirrors: the SHA256 pin is refreshed from the same mirror
# that serves the tarball, so a compromised mirror could supply both a malicious
# tarball and its matching hash during a version bump.
# Refresh only if upstream rotates the key, verifying the new fingerprint against
# multiple authoritative sources first:
# curl -sL https://ftp.cs.uu.nl/mirror/postfix/postfix-release/wietse.pgp | gpg --dearmor > postfix-release.gpg
COPY postfix-release.gpg /usr/local/share/postfix-release.gpg
# The seds replicate Alpine's aports prepare()/package() steps. Each is guarded
# fail-closed both ways: a pre-sed grep requires the exact expected upstream form
# (so source drift during a version bump fails the build), and post-sed greps
# require the old form absent and the new form present (so a silent no-op fails
# too). The single-quoted `$CONFIG_DIRECTORY` is meant literally — postfix-install
# expands it at install time, not this shell — so SC2016 is a false positive.
# Integrity comes from the SHA256 pin and the gpgv signature, not the transport
# or the mirror, so any official mirror may serve the files. -O pins the output
# name on both attempts so a partial file from a failed primary fetch is
# truncated by the fallback rather than saved aside. wget deliberately runs
# without -q so a mirror failure keeps its diagnostic in the BuildKit log
# (busybox wget has no -nv/--progress, and -q is what silenced fetch failures).
# BusyBox wget accepts but ignores --tries, so the mirror pair IS the retry
# story: one attempt per mirror.
# hadolint ignore=SC2016,DL3047
RUN { wget --timeout=30 -O "postfix-${POSTFIX_VERSION#v}.tar.gz" \
        "https://ftp.cs.uu.nl/mirror/postfix/postfix-release/official/postfix-${POSTFIX_VERSION#v}.tar.gz" \
      || wget --timeout=30 -O "postfix-${POSTFIX_VERSION#v}.tar.gz" \
        "https://ftp.arnes.si/packages/postfix-release/official/postfix-${POSTFIX_VERSION#v}.tar.gz"; } \
    && { wget --timeout=30 -O "postfix-${POSTFIX_VERSION#v}.tar.gz.gpg2" \
        "https://ftp.cs.uu.nl/mirror/postfix/postfix-release/official/postfix-${POSTFIX_VERSION#v}.tar.gz.gpg2" \
      || wget --timeout=30 -O "postfix-${POSTFIX_VERSION#v}.tar.gz.gpg2" \
        "https://ftp.arnes.si/packages/postfix-release/official/postfix-${POSTFIX_VERSION#v}.tar.gz.gpg2"; } \
    && gpgv --keyring /usr/local/share/postfix-release.gpg \
        "postfix-${POSTFIX_VERSION#v}.tar.gz.gpg2" "postfix-${POSTFIX_VERSION#v}.tar.gz" \
    && printf '%s  %s\n' "$POSTFIX_SHA256" "postfix-${POSTFIX_VERSION#v}.tar.gz" | sha256sum -c - \
    && tar xzf "postfix-${POSTFIX_VERSION#v}.tar.gz" --strip-components=1 --no-same-owner \
    && rm "postfix-${POSTFIX_VERSION#v}.tar.gz" "postfix-${POSTFIX_VERSION#v}.tar.gz.gpg2" \
    && { grep -Eq '^#define HAS_NIS([[:space:]]|$)' src/util/sys_defs.h \
      || { printf '%s\n' 'FAIL: expected active #define HAS_NIS missing from src/util/sys_defs.h (upstream source drift)' >&2; exit 1; }; } \
    && { grep -Eq '^#define ALIAS_DB_MAP[[:space:]].*:/etc/aliases' src/util/sys_defs.h \
      || { printf '%s\n' 'FAIL: expected ALIAS_DB_MAP :/etc/aliases form missing from src/util/sys_defs.h (upstream source drift)' >&2; exit 1; }; } \
    && sed -i -e 's|#define HAS_NIS|//#define HAS_NIS|g' \
           -e '/^#define ALIAS_DB_MAP/s|:/etc/aliases|:/etc/postfix/aliases|' \
           src/util/sys_defs.h \
    && { ! grep -Eq '^#define HAS_NIS([[:space:]]|$)' src/util/sys_defs.h \
      || { printf '%s\n' 'FAIL: an active #define HAS_NIS survived the sed in src/util/sys_defs.h' >&2; exit 1; }; } \
    && { grep -Eq '^//#define HAS_NIS([[:space:]]|$)' src/util/sys_defs.h \
      || { printf '%s\n' 'FAIL: HAS_NIS was not commented out in src/util/sys_defs.h' >&2; exit 1; }; } \
    && { ! grep -Eq '^#define ALIAS_DB_MAP[[:space:]].*:/etc/aliases' src/util/sys_defs.h \
      || { printf '%s\n' 'FAIL: an ALIAS_DB_MAP :/etc/aliases form survived the sed in src/util/sys_defs.h' >&2; exit 1; }; } \
    && { grep -Eq '^#define ALIAS_DB_MAP[[:space:]].*:/etc/postfix/aliases' src/util/sys_defs.h \
      || { printf '%s\n' 'FAIL: ALIAS_DB_MAP was not rewritten to /etc/postfix/aliases in src/util/sys_defs.h' >&2; exit 1; }; } \
    && { grep -q '/usr/local/' conf/master.cf \
      || { printf '%s\n' 'FAIL: expected /usr/local/ paths missing from conf/master.cf (upstream source drift)' >&2; exit 1; }; } \
    && sed -i 's:/usr/local/:/usr/:g' conf/master.cf \
    && { ! grep -q '/usr/local/' conf/master.cf \
      || { printf '%s\n' 'FAIL: /usr/local/ paths remain in conf/master.cf' >&2; exit 1; }; } \
    && { grep -q 'bin/postconf -dhx mail_version' postfix-install \
      || { printf '%s\n' 'FAIL: expected mail_version lookup missing from postfix-install (upstream source drift)' >&2; exit 1; }; } \
    && sed -i 's|"`bin/postconf -dhx mail_version`"|"`bin/postconf -c $CONFIG_DIRECTORY -dhx mail_version`"|' postfix-install \
    && { ! grep -q 'postconf -dhx mail_version' postfix-install \
      || { printf '%s\n' 'FAIL: the original mail_version lookup survived the sed in postfix-install' >&2; exit 1; }; } \
    && { grep -q 'postconf -c \$CONFIG_DIRECTORY -dhx mail_version' postfix-install \
      || { printf '%s\n' 'FAIL: mail_version lookup in postfix-install was not rewritten to use $CONFIG_DIRECTORY' >&2; exit 1; }; } \
    && cflags="-Os -fstack-clash-protection -Wformat -Werror=format-security" \
    && ldflags="-Wl,--as-needed,-O1,--sort-common" \
    && ccargs='-DNO_DB -DDEF_CACHE_DB_TYPE=\"lmdb\"' \
    && ccargs="$ccargs -DHAS_PCRE=2 $(pcre2-config --cflags)" \
    && ccargs="$ccargs -DUSE_TLS" \
    && ccargs="$ccargs -DUSE_SASL_AUTH -DDEF_SASL_SERVER=\\\"dovecot\\\"" \
    && ccargs="$ccargs -DUSE_CYRUS_SASL -I/usr/include/sasl" \
    && ccargs="$ccargs -DHAS_LMDB $(pkg-config --cflags lmdb) -DDEF_DB_TYPE=\\\"lmdb\\\"" \
    && auxlibs="$ldflags -lssl -lcrypto -lsasl2" \
    && make DEBUG="" \
        OPT="$cflags" \
        CCARGS="-std=gnu17 $ccargs" \
        AUXLIBS="$auxlibs" \
        AUXLIBS_PCRE="$(pkg-config --libs libpcre2-8)" \
        AUXLIBS_LMDB="$(pkg-config --libs lmdb)" \
        config_directory=/etc/postfix \
        meta_directory=/etc/postfix \
        daemon_directory=/usr/libexec/postfix \
        shlib_directory=/usr/lib/postfix \
        dynamicmaps=no \
        shared=yes \
        makefiles \
    && make -j"$(nproc)" OPT="$cflags" \
    && make non-interactive-package \
        install_root=/out \
        readme_directory=no \
        manpage_directory=/usr/share/man \
    && for i in postdrop postqueue; do \
         chgrp postdrop "/out/usr/sbin/$i" && chmod g+s "/out/usr/sbin/$i"; \
       done \
    && rm -f /out/etc/postfix/*.default /out/etc/postfix/makedefs.out \
    # Assert each deletion selector matches an entry BEFORE mutation: the sed
    # selectors and the negative grep after them share spellings, so an upstream
    # postfix-files format change could make both miss while the build passes —
    # and the rm above would have removed staged files that stale entries still
    # reference, tripping `postfix set-permissions` at every boot instead of
    # failing here. The shlib_directory/postfix- selector is asserted to match
    # NOTHING: dynamicmaps=no stages no plugin entries, so if any ever appear,
    # fail the build so a human decides whether deleting them is still correct.
    && { ! grep -q -e 'shlib_directory/postfix-' /out/etc/postfix/postfix-files \
      || { printf '%s\n' 'FAIL: upstream postfix-files drift: unexpected shlib_directory/postfix- entries pre-trim (dynamicmaps=no should stage none)' >&2; exit 1; }; } \
    && for _pf_sel in \
        'meta_directory/makedefs\.out' \
        'manpage_directory' \
        'config_directory/[^/]\+\.cf\.default' \
      ; do \
        grep -q -e "$_pf_sel" /out/etc/postfix/postfix-files \
          || { printf 'FAIL: upstream postfix-files drift: no entry matches pre-trim selector %s\n' "$_pf_sel" >&2; exit 1; }; \
      done \
    && sed -i \
        -e '/shlib_directory\/postfix-/d' \
        -e '/meta_directory\/makedefs.out/d' \
        -e '/manpage_directory/d' \
        -e '/config_directory\/[^/]\+\.cf\.default/d' \
        /out/etc/postfix/postfix-files \
    # Every deleted entry class must be gone AND load-bearing survivors still
    # present, so the seds can neither under- nor over-delete silently.
    && { ! grep -q \
        -e 'shlib_directory/postfix-' \
        -e 'meta_directory/makedefs\.out' \
        -e 'manpage_directory' \
        -e 'config_directory/[^/]\+\.cf\.default' \
        /out/etc/postfix/postfix-files \
      || { printf '%s\n' 'FAIL: trimmed doc/manpage/.default entries remain in /out/etc/postfix/postfix-files' >&2; exit 1; }; } \
    && { grep -q '^\$config_directory/main\.cf:' /out/etc/postfix/postfix-files \
      || { printf '%s\n' 'FAIL: $config_directory/main.cf entry missing from /out/etc/postfix/postfix-files' >&2; exit 1; }; } \
    && { grep -q '^\$daemon_directory/smtpd:' /out/etc/postfix/postfix-files \
      || { printf '%s\n' 'FAIL: $daemon_directory/smtpd entry missing from /out/etc/postfix/postfix-files' >&2; exit 1; }; } \
    && { grep -q '^\$queue_directory/maildrop:' /out/etc/postfix/postfix-files \
      || { printf '%s\n' 'FAIL: $queue_directory/maildrop entry missing from /out/etc/postfix/postfix-files' >&2; exit 1; }; } \
    && chown postfix /out/var/spool/postfix/* /out/var/lib/postfix \
    && chown root:postfix /out/var/spool/postfix/pid \
    && chgrp postdrop /out/var/spool/postfix/maildrop /out/var/spool/postfix/public \
    && mkdir -p /out/usr/share/licenses/postfix \
    && cp LICENSE TLS_LICENSE /out/usr/share/licenses/postfix/ \
    # Postfix ships as loose staged files (no apk package), so Syft's image
    # catalogers record the files but no package identity; this CycloneDX
    # component gives the signed release SBOM a name/version/purl/cpe so future
    # Postfix advisories can be matched against shipped images. CPE
    # vendor:product is postfix:postfix per the NVD CPE dictionary:
    # https://nvd.nist.gov/products/cpe/detail/6320E431-6032-481D-87A0-30EECE8EDFD6/
    # download_url names the PRIMARY mirror even where the fetch above fell back
    # to the second one: the SHA256 pin and the gpgv signature are
    # mirror-independent, so the checksum is what ties the purl to the bytes
    # whichever mirror served them.
    && mkdir -p /out/usr/share/sbom \
    && printf '{"bomFormat":"CycloneDX","specVersion":"1.5","version":1,"components":[{"type":"application","name":"postfix","version":"%s","purl":"pkg:generic/postfix@%s?download_url=%s&checksum=sha256:%s","cpe":"cpe:2.3:a:postfix:postfix:%s:*:*:*:*:*:*:*"}]}\n' \
        "${POSTFIX_VERSION#v}" "${POSTFIX_VERSION#v}" \
        "https://ftp.cs.uu.nl/mirror/postfix/postfix-release/official/postfix-${POSTFIX_VERSION#v}.tar.gz" \
        "$POSTFIX_SHA256" "${POSTFIX_VERSION#v}" \
        >/out/usr/share/sbom/postfix.cdx.json

COPY LICENSE NOTICE /out/usr/share/licenses/smtp-relay/

# cyrus-sasl/cyrus-sasl-login deliberately stay apk-installed: they are runtime
# SASL plugins, not the pinned payload.
FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS base

# apk upgrade: the pinned base ships some packages (e.g. libssl3) at a stale,
# CVE-affected revision; upgrading floats them forward on each rebuild.
# The numeric IDs match the apk postfix package (postfix 100:101, postdrop 102) so
# an existing spool volume keeps its ownership across the apk-to-source conversion.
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
        icu-libs \
        libcrypto3 \
        libssl3 \
        lmdb \
        pcre2 \
    && install -d -m 700 -o smtp-metrics -g nogroup /run/smtp-relay \
    # data_directory starts empty, so create it with the apk package's
    # ownership/mode (postfix:root 700); a COPY of the empty staged dir would land
    # root-owned 755 and postfix would warn until set-permissions runs.
    && install -d -m 700 -o postfix -g root /var/lib/postfix

COPY --from=builder /out/usr/libexec/postfix/ /usr/libexec/postfix/
COPY --from=builder /out/usr/lib/postfix/ /usr/lib/postfix/
COPY --from=builder /out/usr/sbin/ /usr/sbin/
COPY --from=builder /out/etc/postfix/ /etc/postfix/
COPY --from=builder /out/var/spool/postfix/ /var/spool/postfix/
# The embedded Postfix SBOM component (see the builder stage) rides along so
# Syft's sbom-cataloger can identify the source-built Postfix version.
COPY --from=builder /out/usr/share/sbom/ /usr/share/sbom/
COPY --from=builder /out/usr/share/licenses/ /usr/share/licenses/

# newaliases/mailq are hard links to sendmail in the upstream install; COPY would
# materialize them as two extra full copies, so recreate the links the way
# postfix-install does.
RUN ln -f /usr/sbin/sendmail /usr/bin/newaliases \
    && ln -f /usr/sbin/sendmail /usr/bin/mailq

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

# Test stage - runs the golden-file config tests and asserts the source-built
# Postfix at build time. A failure fails the build. hash: and btree: are
# deliberately NOT asserted present: postconf -m lists them but -DNO_DB makes
# opening one fatal, so the rendered SASL map is instead proven OPENABLE through
# the exact spec the entrypoint emits.
FROM base AS test
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]
ARG POSTFIX_VERSION
COPY --chmod=755 validate.sh recipient-filter.sh entrypoint.sh metrics-reader.sh metrics-responder.sh /usr/local/bin/
COPY --from=promtool /bin/promtool /usr/local/bin/promtool
COPY tests/render-test.sh /tmp/tests/render-test.sh
COPY tests/golden/ /tmp/tests/golden/
RUN command -v promtool >/dev/null \
    && ENTRYPOINT_DIR=/usr/local/bin sh /tmp/tests/render-test.sh \
    && { test "$(postconf -h mail_version)" = "${POSTFIX_VERSION#v}" \
      || { printf 'FAIL: mail_version %s does not match pinned %s\n' \
             "$(postconf -h mail_version)" "${POSTFIX_VERSION#v}" >&2; exit 1; }; } \
    && postconf -T compile-version >/dev/null \
    # A hardcoded version here would drift silently on the next Renovate bump,
    # which is exactly what the fragment exists to prevent. BusyBox has no jq, so
    # shape is asserted with head/tail bytes and grep; the fragment is single-line
    # compact JSON, so the version count uses grep -o (line-counting grep -c could
    # never see a duplicate on one line). || true keeps the pipefail shell from
    # aborting the count assignment before the FAIL report.
    && sbom=/usr/share/sbom/postfix.cdx.json \
    && { test -s "$sbom" \
      || { printf 'FAIL: embedded SBOM fragment missing or empty: %s\n' "$sbom" >&2; exit 1; }; } \
    && { test "$(head -c 1 "$sbom")" = '{' \
      || { printf '%s\n' 'FAIL: embedded SBOM fragment does not start with { (not a JSON object)' >&2; exit 1; }; } \
    && { test "$(tail -c 2 "$sbom")" = '}' \
      || { printf '%s\n' 'FAIL: embedded SBOM fragment does not end with } (not a JSON object)' >&2; exit 1; }; } \
    && { grep -q '"name":"postfix"' "$sbom" \
      || { printf '%s\n' 'FAIL: embedded SBOM fragment missing component: postfix' >&2; exit 1; }; } \
    && versions=$(grep -o '"version":"[0-9][0-9.]*"' "$sbom" | wc -l || true) \
    && { test "$versions" -eq 1 \
      || { printf 'FAIL: embedded SBOM fragment has %s version-shaped component versions (want 1)\n' "$versions" >&2; exit 1; }; } \
    && { grep -qF "\"version\":\"${POSTFIX_VERSION#v}\"" "$sbom" \
      || { printf 'FAIL: embedded SBOM fragment version is not %s (ARG wiring broken?)\n' "${POSTFIX_VERSION#v}" >&2; exit 1; }; } \
    && ldd /usr/libexec/postfix/smtpd >/tmp/smtpd-libs \
    && { grep -q libicuuc /tmp/smtpd-libs \
      || { printf '%s\n' 'FAIL: smtpd is not linked against libicuuc (EAI/SMTPUTF8 missing)' >&2; exit 1; }; } \
    && postconf -A >/tmp/sasl-client-types \
    && { grep -qx cyrus /tmp/sasl-client-types \
      || { printf '%s\n' 'FAIL: cyrus missing from postconf -A (SASL client auth not compiled in)' >&2; exit 1; }; } \
    && postconf -m >/tmp/map-types \
    # Only the types the generated config names. hash and btree are deliberately
    # absent: postconf -m lists them, but -DNO_DB makes opening one fatal, so
    # asserting their presence would pin a capability this image lacks.
    && for m in cidr lmdb pcre regexp; do \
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
    # strip or UPX step is ever added, keep the symbol check before strip and the
    # header checks before UPX.
    && apk add --no-cache pax-utils \
    && for b in /usr/libexec/postfix/master /usr/libexec/postfix/smtpd \
                /usr/libexec/postfix/smtp /usr/sbin/postmap; do \
         scanelf -B -E ET_DYN "$b" | grep -q . \
           || { printf 'hardening: %s is not PIE (ET_DYN)\n' "$b" >&2; exit 1; }; \
         scanelf -Bb "$b" | awk 'NR==1 { ok = ($2 == "NOW") } END { exit !(NR >= 1 && ok) }' \
           || { printf 'hardening: %s lacks BIND_NOW\n' "$b" >&2; exit 1; }; \
         scanelf -Be "$b" | awk 'NR==1 { ok = ($2 == "RW-" && $3 == "R--") } END { exit !(NR >= 1 && ok) }' \
           || { printf 'hardening: %s lacks RW- GNU_STACK + R-- RELRO\n' "$b" >&2; exit 1; }; \
         scanelf -Bs __stack_chk_fail "$b" | grep -q __stack_chk_fail \
           || { printf 'hardening: %s lacks stack protector\n' "$b" >&2; exit 1; }; \
       done \
    && env CONF_DIR=/etc/postfix RELAY_HOST=smtp.example.com \
        RECIPIENT_RESTRICTIONS="ops@example.com" \
        sh /usr/local/bin/entrypoint.sh render \
    && newaliases \
    && postfix set-permissions \
    && postfix check \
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
        /tmp/sasl-client-types /tmp/smtpd-libs /tmp/master.cf.stock /tmp/apk-packages \
    && touch /tmp/tests-passed

# Must remain the last stage so the centralized CI build-gate, which builds the
# default target, produces it. Install packages in base, never here: the
# apk-licenses stage reads base's package database, so a package added here
# would ship with no license text.
FROM base AS final

COPY --chmod=755 validate.sh recipient-filter.sh entrypoint.sh metrics-reader.sh metrics-responder.sh /usr/local/bin/

# The METRICS_PORT responder reads this for smtp_relay_build_info. The release
# workflow passes the image tag as BUILD_VERSION.
ARG POSTFIX_VERSION
ARG BUILD_VERSION=dev
RUN mkdir -p /usr/share/smtp-relay \
    && printf 'version=%s\npostfix_version=%s\n' "$BUILD_VERSION" "${POSTFIX_VERSION#v}" \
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
