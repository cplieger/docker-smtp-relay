#!/bin/sh
# RECIPIENT_RESTRICTIONS as a Postfix regexp_table(5).
#
# An entry that begins with / is a pattern and goes in as it is. One with an @ is
# an address, any other a domain, and in both every character stands for itself, a
# slash too (john/doe@example.com).

# Escapes a recipient token for literal matching inside /^.../ or /@.../
# patterns. ] first (POSIX class requirement); / escaped as the Postfix
# regexp delimiter; # as the sed delimiter to avoid doubling slashes.
escape_postfix_regex() {
  printf '%s' "$1" | sed 's#[].[\\^$*+?(){}|/]#\\&#g'
}

# build_recipient_filter -- writes recipient_access and sets
# SMTPD_RECIPIENT_RESTRICTIONS for main.cf, so it must not run in a subshell. The
# rule of entry N stands on line N, which is how Postfix names it.
build_recipient_filter() {
  # shellcheck disable=SC2034 # consumed by caller after sourcing
  SMTPD_RECIPIENT_RESTRICTIONS="permit_mynetworks, reject"
  if [ -z "$RECIPIENT_RESTRICTIONS" ]; then
    printf 'level=info msg="recipient filtering disabled; RECIPIENT_RESTRICTIONS is empty (all recipients from accepted networks are relayed)"\n' >&2
    return 0
  fi

  _rcpt_rules=''
  RECIPIENT_RULES=0
  for _entry in $RECIPIENT_RESTRICTIONS; do
    case "$_entry" in
      # Blanks and line feeds were split, so this is a carriage return or the like.
      *[[:space:]]*) _rule='' ;;
      # An empty pattern takes everything, before the ! and behind it.
      //* | *!//*) _rule='' ;;
      /*) _rule=$_entry ;;
      @* | *@ | *@.*) _rule='' ;;
      *@*) _rule="/^$(escape_postfix_regex "$_entry")\$/" ;;
      .* | */*) _rule='' ;;
      *) _rule="/@$(escape_postfix_regex "$_entry")\$/" ;;
    esac
    if [ -n "$_rule" ]; then
      RECIPIENT_RULES=$((RECIPIENT_RULES + 1))
      _rule="$_rule OK"
    else
      printf 'level=warn msg="RECIPIENT_RESTRICTIONS holds an entry that is no address, no domain and no /pattern/; it is left out" entry="%s"\n' \
        "$(sanitize_token "$_entry")" >&2
      _rule='# left out'
    fi
    _rcpt_rules="$_rcpt_rules$_rule
"
  done
  refuse_empty_recipient_filter

  _rcpt_file="${CONF_DIR}/recipient_access"
  _rcpt_tmp=$(create_rendered_tmp "$_rcpt_file" recipient_access) || exit 1
  if ! printf '%s/.*/ REJECT\n' "$_rcpt_rules" >"$_rcpt_tmp"; then
    printf 'level=error msg="failed to write recipient_access (disk full or read-only?)" path="%s"\n' "$(sanitize_token "$_rcpt_tmp")" >&2
    rm -f "$_rcpt_tmp"
    exit 1
  fi
  promote_rendered_file "$_rcpt_tmp" "$_rcpt_file" recipient_access
  # shellcheck disable=SC2034 # consumed by caller after sourcing
  SMTPD_RECIPIENT_RESTRICTIONS="check_recipient_access regexp:${_rcpt_file}, reject"
}

# With no rule left Postfix refuses all mail while the healthcheck stays green.
refuse_empty_recipient_filter() {
  [ "$RECIPIENT_RULES" -le 0 ] || return 0
  printf 'level=error msg="no entry of RECIPIENT_RESTRICTIONS can be used, so all mail would be refused; repair it, or leave it empty to send to anyone"\n' >&2
  exit 2
}

# check_recipient_filter -- Postfix reads the finished table and says what is wrong
# with a pattern. It leaves that pattern out, which lets less mail through, so it is
# a warning. A filter that takes an address nobody can have probably takes every one. The
# endings are a long and a short one that no mail server has (RFC 6761, RFC 9476), since
# many patterns take 2 to 4 letters there; .test is left out, as people use it at home.
check_recipient_filter() {
  [ -n "$RECIPIENT_RESTRICTIONS" ] || return 0
  _crf_status=0
  _crf_said=$(printf '%s\n' q7probe@nonce-a.invalid k2xrf@check-b.alt \
    | timeout -k 5 "$STARTUP_CMD_TIMEOUT" postmap -q - "regexp:${CONF_DIR}/recipient_access" 2>&1) || _crf_status=$?
  _crf_taken=0
  while IFS= read -r _crf_line; do
    case "$_crf_line" in
      *OK) _crf_taken=$((_crf_taken + 1)) ;;
      *REJECT) ;;
      *'recipient_access, line '*)
        RECIPIENT_RULES=$((RECIPIENT_RULES - 1))
        printf 'level=warn msg="Postfix leaves out a pattern of RECIPIENT_RESTRICTIONS; line N is the entry N" postfix="%s"\n' \
          "$(sanitize_token "${_crf_line#*recipient_access, }")" >&2
        ;;
      *) printf '%s\n' "$_crf_line" >&2 ;;
    esac
  done <<EOT
$_crf_said
EOT
  if [ "$_crf_status" -ne 0 ]; then
    printf 'level=error msg="Postfix could not read the recipient filter"%s\n' "$(timeout_log_fields "$_crf_status")" >&2
    exit 1
  fi
  if [ "$_crf_taken" -gt 0 ]; then
    printf 'level=error msg="RECIPIENT_RESTRICTIONS holds a pattern that probably lets everybody through; it takes a made-up address in .invalid or .alt. Make it narrower, or leave RECIPIENT_RESTRICTIONS empty to send to anyone"\n' >&2
    exit 2
  fi
  refuse_empty_recipient_filter
  printf 'level=info msg="recipient filtering configured" rules=%d\n' "$RECIPIENT_RULES" >&2
}
