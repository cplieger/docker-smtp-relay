#!/bin/sh
# Input-validation helpers for entrypoint.sh, sourced at runtime. Canonical
# copy; there is no shared validation library.

# Strips one trailing newline (env files and `$(...)` often carry one) before
# checking for embedded newlines, the actual config-injection vector.
validate_no_newlines() {
  _val=$(
    printf '%s' "$2"
    printf x
  )
  _val=${_val%x}
  _val=${_val%"
"}
  _line_count=$(printf '%s' "$_val" | wc -l)
  if [ "$_line_count" -gt 0 ]; then
    printf 'level=error msg="env var contains embedded newlines" var=%s\n' "$1" >&2
    return 1
  fi
}

# Rejection logs never interpolate the raw rejected token (a value can carry a
# double quote and break logfmt parsing) except through sanitize_token.
#
# Invariant: existing warn arms are final, and no NEW fatal shape arm lands
# without a Tier 1 (security) or Tier 2 (documented never-works) justification.
# Beyond that, Postfix's own runtime diagnostics are the source of truth.

# Strips logfmt delimiters and control bytes, bounds to 512 bytes with a
# literal [truncated] marker, so a rejected value logs as one parseable field.
sanitize_token() {
  printf '%.512s' "$1" | LC_ALL=C tr -d '\\"[:cntrl:]'
  if [ "${#1}" -gt 512 ]; then
    printf '[truncated]'
  fi
}
# test(1) aborts with "Illegal number" beyond LONG_MAX while an `if` swallows
# that as "in range"; 18 digits is the widest count that can never exceed it
# (2^63-1 has 19). Single source of truth for the length guards below.
readonly MAX_INT_DIGITS=18

int_too_wide() { [ "${#1}" -gt "$MAX_INT_DIGITS" ]; }

validate_numeric() {
  case "$2" in
    '' | *[!0-9]*)
      printf 'level=error msg="env var must be a non-negative integer" var=%s\n' "$1" >&2
      return 1
      ;;
  esac
  if int_too_wide "$2"; then
    printf 'level=error msg="env var numeric value too large" var=%s length=%d\n' "$1" "${#2}" >&2
    return 1
  fi
}

validate_no_metacharacters() {
  case "$2" in
    *[[:space:]]* | *\;* | *\&* | *\|* | *\`* | *\$*)
      printf 'level=error msg="env var contains invalid characters" var=%s\n' "$1" >&2
      return 1
      ;;
  esac
}

# validate_range VAR VALUE MIN MAX. Precondition: VALUE already passed
# validate_numeric — the spec table orders `num` before `range=` on every row, or
# the `if` below would swallow test(1)'s "Illegal number" as in-range. The raw
# value="%s" interpolation is exempt from the no-raw-token rule for that reason.
validate_range() {
  if [ "$2" -lt "$3" ] || [ "$2" -gt "$4" ]; then
    printf 'level=error msg="env var out of range" var=%s value="%s" min=%s max=%s\n' "$1" "$2" "$3" "$4" >&2
    return 1
  fi
}

# validate_relay_host_shape VALUE -- brackets that do not fit or a port in the name
# render a relayhost that never resolves, and all mail waits.
validate_relay_host_shape() {
  _rh=$1
  case "$_rh" in
    \[*\])
      _rh=${_rh#\[}
      _rh=${_rh%\]}
      ;;
  esac
  case "$_rh" in
    '' | *[][]*) _rh_fault='has brackets that do not fit; write one [address] at most' ;;
    *:*:*) return 0 ;; # IPv6
    *:*) _rh_fault='names a port; put it into RELAY_PORT' ;;
    *) return 0 ;;
  esac
  printf 'level=error msg="RELAY_HOST %s" relay_host="%s"\n' "$_rh_fault" "$(sanitize_token "$1")" >&2
  return 1
}

# warn_public_network NET IP PREFIX — the open-relay guard below rejects any
# prefix under /8, but a /8 (or /16, /32 in
# IPv6) can still sit entirely inside PUBLIC address space (192.168.0.0/8
# masks to 192.0.0.0/8, authorizing ~16M Internet hosts). Postfix accepts
# both silently, so this warn is the only signal. Warn, not fatal: a
# deployment relaying for a public subnet it owns is legitimate.
# Containment is decided from the leading octets plus the prefix, exact for
# the RFC 1918/6598/3927/4193/4291 blocks.
warn_public_network() {
  _wpn_addr=$(printf '%s' "$2" | LC_ALL=C tr 'ABCDEF' 'abcdef')
  case "$_wpn_addr" in
    \[*)
      _wpn_addr="${_wpn_addr#\[}"
      _wpn_addr="${_wpn_addr%\]}"
      ;;
  esac
  case "$_wpn_addr" in
    10.*) [ "$3" -ge 8 ] && return 0 ;;
    127.*) [ "$3" -ge 8 ] && return 0 ;;
    192.168.*) [ "$3" -ge 16 ] && return 0 ;;
    169.254.*) [ "$3" -ge 16 ] && return 0 ;;
    172.1[6-9].* | 172.2[0-9].* | 172.3[01].*) [ "$3" -ge 12 ] && return 0 ;;
    100.6[4-9].* | 100.[7-9][0-9].* | 100.1[01][0-9].* | 100.12[0-7].*)
      [ "$3" -ge 10 ] && return 0
      ;;
    # IPv6: fc00::/7 (ULA) and fe80::/10 (link-local). The first hextet must
    # be spelled in full (fc5:: is 0x0fc5, not inside fc00::/7).
    f[cd][0-9a-f][0-9a-f]:*) [ "$3" -ge 7 ] && return 0 ;;
    fe[89ab][0-9a-f]:*) [ "$3" -ge 10 ] && return 0 ;;
    ::1) [ "$3" -ge 128 ] && return 0 ;;
  esac
  printf 'level=warn msg="ACCEPTED_NETWORKS entry is not inside private address space; every host in that range may relay mail through this server (a mistyped prefix is how a relay accidentally becomes an open relay)" network="%s" prefix=%s\n' \
    "$(sanitize_token "$1")" "$3" >&2
}

# validate_accepted_networks LIST -- the guard against an open relay: addresses
# only, so nothing in main.cf expands or names another table, and no range wider
# than /8. What else can be wrong with a network, Postfix says
# (check_accepted_networks). A prefix of more digits would wrap around there.
validate_accepted_networks() {
  for _net in $1; do
    case "$_net" in
      *[!][0-9a-fA-F:./]*)
        printf 'level=error msg="ACCEPTED_NETWORKS holds an entry that is no IP address and no network" network="%s"\n' "$(sanitize_token "$_net")" >&2
        return 1
        ;;
      */*) _prefix=${_net##*/} ;;
      *) _prefix=128 ;;
    esac
    case "$_prefix" in
      [89] | [1-9][0-9] | 1[0-2][0-9]) ;;
      *)
        printf 'level=error msg="a network in ACCEPTED_NETWORKS needs a prefix from /8 to /32, or to /128 for IPv6; a wider one lets strangers send" network="%s"\n' "$(sanitize_token "$_net")" >&2
        return 1
        ;;
    esac
    warn_public_network "$_net" "${_net%/*}" "$_prefix"
  done
}

# Valid TLS security levels.
readonly TLS_LEVELS="none may encrypt dane dane-only fingerprint verify secure"

validate_tls_level() {
  for _lvl in $TLS_LEVELS; do
    [ "$1" = "$_lvl" ] && return 0
  done
  printf 'level=error msg="invalid TLS security level" var=SMTP_TLS_SECURITY_LEVEL valid="%s"\n' "$TLS_LEVELS" >&2
  return 1
}

# sha256/sha512 only; md5/sha1 are collision-weak and rejected as trust anchors.
validate_fingerprint_digest() {
  case "$1" in
    sha256 | sha512) return 0 ;;
  esac
  printf 'level=error msg="invalid fingerprint digest (md5/sha1 are rejected: collision-weak digests cannot anchor trust)" var=SMTP_TLS_FINGERPRINT_DIGEST valid="sha256 sha512"\n' >&2
  return 1
}

# validate_fingerprint_match MATCH DIGEST -- each token as Postfix compares it,
# colon-separated hex pairs of the digest's length. No other shape matches any
# server, and Postfix says so only at the first mail.
validate_fingerprint_match() {
  _fm_more=31
  [ "$2" = sha512 ] && _fm_more=63
  for _fm_token in $1; do
    if ! printf '%s\n' "$_fm_token" | grep -Eqx "([0-9A-Fa-f]{2}:){$_fm_more}[0-9A-Fa-f]{2}"; then
      printf 'level=error msg="SMTP_TLS_FINGERPRINT_CERT_MATCH holds a fingerprint that is not made of colon-separated hex pairs in the digest length, so it matches no server" token="%s" pairs=%d digest=%s\n' \
        "$(sanitize_token "$_fm_token")" "$((_fm_more + 1))" "$2" >&2
      return 1
    fi
  done
}

# Reject exactly the SASL credential shapes the sasl_passwd map cannot carry.
# Record is `<relayhost> <login>:<password>`: postmap(1) ends the key at the
# first whitespace, trims leading/trailing whitespace from the value, then
# smtp_sasl_passwd_lookup splits that value at the first colon. Only the
# value's two outer edges are trimmed; everything between — including the
# login's tail and password's head — is interior and survives verbatim.
# Measured against the pinned Postfix (postmap + postmap -q) and re-measured
# under BusyBox ash in the shipped image:
#   MANGLED (fatal): login leading whitespace (trimmed), password trailing
#     whitespace (trimmed), a colon anywhere in the login (first-colon
#     split), a login trailing newline (ends the record before the delimiter)
#   PRESERVED (accepted): password interior/leading whitespace (the Gmail
#     App Password shape), login interior/trailing whitespace, a colon
#     anywhere in the password (first-colon split takes only the login side)
# The fatal set is Tier 2: each is a documented never-works combination.
# "Whitespace" is ASCII whitespace only — Postfix's ISSPACE is ASCII-gated,
# so U+00A0 is ordinary content to both Postfix and these validators.
validate_sasl_login() {
  case "$1" in
    *:*)
      printf 'level=error msg="RELAY_LOGIN must not contain a colon; the sasl_passwd value is split at the first colon, so the login would be cut short and no delivery could authenticate"\n' >&2
      return 1
      ;;
    [[:space:]]*)
      printf 'level=error msg="RELAY_LOGIN must not start with whitespace; postmap trims it off the map value, so the login sent upstream would differ from the one configured (whitespace inside or after the login is kept)"\n' >&2
      return 1
      ;;
    # A trailing newline survives validate_no_newlines' one-newline
    # carve-out but ends the record line before the delimiter, leaving the
    # login with no password.
    *"
")
      printf 'level=error msg="RELAY_LOGIN must not end with a newline; it would end the credential record before the password and no delivery could authenticate"\n' >&2
      return 1
      ;;
  esac
}

validate_sasl_password() {
  case "$1" in
    *[[:space:]])
      printf 'level=error msg="RELAY_PASSWORD must not end with whitespace; postmap trims it off the map value, so the password sent upstream would differ from the one configured (whitespace INSIDE or BEFORE the password is kept, so a Gmail App Password works exactly as issued)"\n' >&2
      return 1
      ;;
  esac
}
