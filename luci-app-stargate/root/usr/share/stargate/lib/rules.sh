# shellcheck shell=sh
rule_file_cache_key() {
  _rfc_file="$1"
  _rfc_size="$(wc -c <"$_rfc_file" 2>/dev/null | tr -d ' \t\n' || printf '0')"
  _rfc_mtime="$(stat -c '%Y' "$_rfc_file" 2>/dev/null || true)"
  if [ -z "$_rfc_mtime" ]; then
    _rfc_mtime="$(ls -l "$_rfc_file" 2>/dev/null | awk '{ print $6 "-" $7 "-" $8 }' || printf '0')"
  fi
  _rfc_inode="$(stat -c '%i' "$_rfc_file" 2>/dev/null || true)"
  printf '%s|%s|%s|%s' "$_rfc_file" "$_rfc_size" "$_rfc_mtime" "$_rfc_inode"
}

# Single-pass rule-set counter returning "domain domain_suffix domain_keyword ip_cidr"
# with file-signature caching in ${tmp_prefix}-rules-count.cache.
rule_set_counts() {
  _rsc_file="$1"
  [ -f "$_rsc_file" ] || return 1
  _rsc_cache="${tmp_prefix:-/tmp/stargate}-rules-count.cache"
  _rsc_key="$(rule_file_cache_key "$_rsc_file")"
  if [ -r "$_rsc_cache" ]; then
    _rsc_hit="$(awk -F '\t' -v k="$_rsc_key" '
      $1 == k && NF >= 5 {
        printf "%s %s %s %s\n", $2, $3, $4, $5
        found = 1
        exit 0
      }
      END { exit found ? 0 : 1 }
    ' "$_rsc_cache" 2>/dev/null || true)"
    if [ -n "$_rsc_hit" ]; then
      printf '%s\n' "$_rsc_hit"
      return 0
    fi
  fi

  _rsc_counts="$(awk '
    BEGIN {
      c["domain"] = 0
      c["domain_suffix"] = 0
      c["domain_keyword"] = 0
      c["ip_cidr"] = 0
      cur = ""
    }
    {
      line = $0
      if (cur != "" && index(line, "]") == 0 && index(line, "[") == 0) {
        if (index(line, "\"") > 0) {
          c[cur] += gsub(/"[^"]+"/, "", line)
        }
        next
      }
      while (length(line) > 0) {
        if (cur == "") {
          if (match(line, /"(domain|domain_suffix|domain_keyword|ip_cidr)"[[:space:]]*:[[:space:]]*\[/)) {
            seg = substr(line, RSTART + 1, RLENGTH - 1)
            sub(/".*/, "", seg)
            cur = seg
            line = substr(line, RSTART + RLENGTH)
          } else {
            break
          }
        }
        if (cur != "") {
          close_pos = index(line, "]")
          if (close_pos > 0) {
            part = substr(line, 1, close_pos - 1)
            if (index(part, "\"") > 0) {
              c[cur] += gsub(/"[^"]+"/, "", part)
            }
            cur = ""
            line = substr(line, close_pos + 1)
          } else {
            if (index(line, "\"") > 0) {
              c[cur] += gsub(/"[^"]+"/, "", line)
            }
            break
          }
        }
      }
    }
    END {
      printf "%d %d %d %d\n", c["domain"], c["domain_suffix"], c["domain_keyword"], c["ip_cidr"]
    }
  ' "$_rsc_file")" || return 1

  # shellcheck disable=SC2086
  set -- $_rsc_counts
  _rsc_d="${1:-0}"
  _rsc_ds="${2:-0}"
  _rsc_dk="${3:-0}"
  _rsc_ip="${4:-0}"

  _rsc_tmp="${_rsc_cache}.tmp.$$"
  mkdir -p "$(dirname "$_rsc_cache")" 2>/dev/null || true
  {
    if [ -r "$_rsc_cache" ]; then
      awk -F '\t' -v prefix="${_rsc_file}|" '
        substr($1, 1, length(prefix)) != prefix { print }
      ' "$_rsc_cache" 2>/dev/null || true
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$_rsc_key" "$_rsc_d" "$_rsc_ds" "$_rsc_dk" "$_rsc_ip"
  } >"$_rsc_tmp" 2>/dev/null && mv -f "$_rsc_tmp" "$_rsc_cache" 2>/dev/null || rm -f "$_rsc_tmp" 2>/dev/null || true

  printf '%s %s %s %s\n' "$_rsc_d" "$_rsc_ds" "$_rsc_dk" "$_rsc_ip"
}

rule_count() {
  file="$1"
  key="$2"
  [ -f "$file" ] || {
    printf 'not updated'
    return
  }
  case "$key" in
    domain|domain_suffix|domain_keyword|ip_cidr)
      _rc_all="$(rule_set_counts "$file" 2>/dev/null || printf '0 0 0 0')"
      # shellcheck disable=SC2086
      set -- $_rc_all
      case "$key" in
        domain) printf '%s' "${1:-0}" ;;
        domain_suffix) printf '%s' "${2:-0}" ;;
        domain_keyword) printf '%s' "${3:-0}" ;;
        ip_cidr) printf '%s' "${4:-0}" ;;
      esac
      return 0
      ;;
  esac
  awk -v key="\"$key\"" '
    index($0, key) {
      in_array = 1
      sub(".*" key "[^[]*\\[", "")
    }
    in_array {
      line = $0
      if (line ~ /\]/) {
        sub(/\].*/, "", line)
        in_array = 0
      }
      count += gsub(/"[^"]+"/, "", line)
    }
    END { printf "%d", count + 0 }
  ' "$file"
}

rules_status() {
  load_config
  direct_domains="not updated"
  direct_ips="not updated"
  proxy_domains="not updated"
  proxy_ips="not updated"
  geoip_direct="not updated"
  geoip_proxy="not updated"
  update_state="idle"
  update_last=""
  saved_state=""
  [ -s "$rules_update_status_file" ] && saved_state="$(cat "$rules_update_status_file" 2>/dev/null || true)"
  if [ -s "$rules_update_pid_file" ]; then
    update_pid="$(cat "$rules_update_pid_file" 2>/dev/null || true)"
    if [ "$saved_state" = "running" ] && [ -n "$update_pid" ] && kill -0 "$update_pid" 2>/dev/null; then
      update_state="running"
    elif [ -n "$saved_state" ]; then
      update_state="$saved_state"
    fi
  elif [ -n "$saved_state" ]; then
    update_state="$saved_state"
  fi
  if [ -s "$rules_update_log_file" ]; then
    update_last="$(awk '/^(Started|Finished) at / { line = $0 } END { print line }' "$rules_update_log_file" 2>/dev/null || true)"
  fi
  if [ -f "$rules_direct_rule_set" ]; then
    _rs_counts="$(rule_set_counts "$rules_direct_rule_set")"
    # shellcheck disable=SC2086
    set -- $_rs_counts
    direct_d="${1:-0}"
    direct_ds="${2:-0}"
    direct_dk="${3:-0}"
    direct_ip="${4:-0}"
    direct_domains="$((direct_d + direct_ds + direct_dk)) domains"
    direct_ips="$direct_ip CIDRs"
  fi
  if [ -f "$rules_proxy_rule_set" ]; then
    _rs_counts="$(rule_set_counts "$rules_proxy_rule_set")"
    # shellcheck disable=SC2086
    set -- $_rs_counts
    proxy_d="${1:-0}"
    proxy_ds="${2:-0}"
    proxy_dk="${3:-0}"
    proxy_ip="${4:-0}"
    proxy_domains="$((proxy_d + proxy_ds + proxy_dk)) domains"
    proxy_ips="$proxy_ip CIDRs"
  fi
  if [ -n "$rules_geoip_direct_rule_set" ] && [ -f "$rules_geoip_direct_rule_set" ]; then
    geoip_direct="$(basename "$rules_geoip_direct_rule_set")"
  fi
  geoip_proxy_names=""
  missing_geoip_proxy=0
  rs_glob_was_off=0
  case "$-" in *f*) rs_glob_was_off=1 ;; esac
  set -f
  rs_old_ifs="$IFS"
  IFS='
'
  for geoip_rule_set in $(printf '%s\n' "$rules_geoip_proxy_rule_sets" | tr ', \t' '\n\n\n'); do
    [ -n "$geoip_rule_set" ] || continue
    if [ -f "$geoip_rule_set" ]; then
      if [ -n "$geoip_proxy_names" ]; then
        geoip_proxy_names="$geoip_proxy_names $(basename "$geoip_rule_set")"
      else
        geoip_proxy_names="$(basename "$geoip_rule_set")"
      fi
    else
      missing_geoip_proxy=1
    fi
  done
  IFS="$rs_old_ifs"
  [ "$rs_glob_was_off" = 1 ] || set +f
  if [ -n "$geoip_proxy_names" ]; then
    geoip_proxy="$geoip_proxy_names"
    [ "$missing_geoip_proxy" = "1" ] && geoip_proxy="$geoip_proxy (partial)"
  fi
  printf 'Rule source: Loyalsoldier/clash-rules\n'
  printf 'Rule update: %s\n' "$update_state"
  [ -z "$update_last" ] || printf 'Last update: %s\n' "$update_last"
  printf 'Direct domains: %s\n' "$direct_domains"
  printf 'Direct IPs: %s\n' "$direct_ips"
  printf 'Proxy domains: %s\n' "$proxy_domains"
  printf 'Proxy IPs: %s\n' "$proxy_ips"
  printf 'GeoIP direct: %s\n' "$geoip_direct"
  printf 'GeoIP proxy: %s\n' "$geoip_proxy"
}

normalize_rule_target() {
  printf '%s' "${1:-}" | awk '
    function trim(s) { sub(/^[ \t\r\n]+/, "", s); sub(/[ \t\r\n]+$/, "", s); return s }
    {
      v = trim($0)
      sub(/^[A-Za-z][A-Za-z0-9+.-]*:\/\//, "", v)
      if (index(v, "@") > 0) sub(/^.*@/, "", v)
      cut_pos = 0
      slash_pos = index(v, "/")
      query_pos = index(v, "?")
      hash_pos = index(v, "#")
      if (slash_pos > 0) cut_pos = slash_pos
      if (query_pos > 0 && (cut_pos == 0 || query_pos < cut_pos)) cut_pos = query_pos
      if (hash_pos > 0 && (cut_pos == 0 || hash_pos < cut_pos)) cut_pos = hash_pos
      if (cut_pos > 0) v = substr(v, 1, cut_pos - 1)
      if (substr(v, 1, 1) == "[") {
        close_pos = index(v, "]")
        if (close_pos > 1) v = substr(v, 2, close_pos - 2)
      } else if (v !~ /:.*:/) {
        sub(/:[0-9]+$/, "", v)
      }
      sub(/\.$/, "", v)
      print tolower(trim(v))
      exit
    }
  '
}

is_ipv4() {
  printf '%s\n' "$1" | awk -F. '
    NF != 4 { exit 1 }
    {
      for (i = 1; i <= 4; i++) {
        if ($i !~ /^[0-9]+$/ || $i < 0 || $i > 255) exit 1
      }
      exit 0
    }
  '
}

is_ip_address() {
  is_ipv4 "$1" || { printf '%s' "$1" | grep -q ':' && printf '%s' "$1" | grep -Eq '^[0-9A-Fa-f:]+$'; }
}

is_private_address() {
  target="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
  if is_ipv4 "$target"; then
    printf '%s\n' "$target" | awk -F. '
      $1 == 0 || $1 == 10 || $1 == 127 { exit 0 }
      $1 == 100 && $2 >= 64 && $2 <= 127 { exit 0 }
      $1 == 169 && $2 == 254 { exit 0 }
      $1 == 172 && $2 >= 16 && $2 <= 31 { exit 0 }
      $1 == 192 && $2 == 168 { exit 0 }
      $1 >= 224 { exit 0 }
      { exit 1 }
    '
    return "$?"
  fi
  case "$target" in
    ::|::0|0:0:0:0:0:0:0:0|::1|0:0:0:0:0:0:0:1) return 0 ;;
    fc*:*|fd*:*) return 0 ;;
    fe8*:*|fe9*:*|fea*:*|feb*:*) return 0 ;;
    ff*:*) return 0 ;;
    *) return 1 ;;
  esac
}

ipv4_to_int() {
  printf '%s\n' "$1" | awk -F. '
    NF != 4 { exit 1 }
    {
      for (i = 1; i <= 4; i++) {
        if ($i !~ /^[0-9]+$/ || $i < 0 || $i > 255) exit 1
      }
      printf "%.0f\n", ($1 * 16777216) + ($2 * 65536) + ($3 * 256) + $4
    }
  '
}

parse_ipv4_cidrs() {
  list="$1"
  printf '%s\n' "$list" | tr ', \t' '\n\n\n' | awk '
    function trim(s) { sub(/^[ \t\r\n]+/, "", s); sub(/[ \t\r\n]+$/, "", s); return s }
    function valid_ip(ip, parts, i, n) {
      n = split(ip, parts, ".")
      if (n != 4) return 0
      for (i = 1; i <= 4; i++) {
        if (parts[i] !~ /^[0-9]+$/ || parts[i] < 0 || parts[i] > 255) return 0
      }
      return 1
    }
    {
      line = trim($0)
      if (line == "" || line ~ /^#/) next
      sub(/^ip-cidr:/, "", line)
      split(line, cidr, "/")
      ip = cidr[1]
      prefix = cidr[2]
      if (prefix == "") prefix = 32
      if (!valid_ip(ip) || prefix !~ /^[0-9]+$/ || prefix < 0 || prefix > 32) next
      value = ip "/" prefix
      if (!seen[value]++) print value
    }
  '
}

custom_ip_match() {
  list="$1"
  target="$2"
  is_ipv4 "$target" || return 1
  target_int="$(ipv4_to_int "$target" 2>/dev/null)" || return 1
  parse_ipv4_cidrs "$list" | awk -F/ -v target_int="$target_int" '
    function trim(s) { sub(/^[ \t\r\n]+/, "", s); sub(/[ \t\r\n]+$/, "", s); return s }
    function ipint(ip, parts, i, n) {
      n = split(ip, parts, ".")
      if (n != 4) return -1
      for (i = 1; i <= 4; i++) {
        if (parts[i] !~ /^[0-9]+$/ || parts[i] < 0 || parts[i] > 255) return -1
      }
      return (parts[1] * 16777216) + (parts[2] * 65536) + (parts[3] * 256) + parts[4]
    }
    function pow2(n, r) { r = 1; while (n-- > 0) r *= 2; return r }
    {
      base = trim($1)
      prefix = $2
      base_int = ipint(base)
      if (base_int < 0) next
      size = pow2(32 - prefix)
      network = int(base_int / size) * size
      if (target_int >= network && target_int < network + size) {
        print base "/" prefix
        found = 1
        exit
      }
    }
    END { exit found ? 0 : 1 }
  '
}

custom_domain_match() {
  list="$1"
  target="$2"
  printf '%s\n' "$list" | awk -v target="$target" '
    function trim(s) { sub(/^[ \t\r\n]+/, "", s); sub(/[ \t\r\n]+$/, "", s); return s }
    function suffix_match(domain, suffix) {
      return domain == suffix || (length(domain) > length(suffix) && substr(domain, length(domain) - length(suffix), 1) == "." && substr(domain, length(domain) - length(suffix) + 1) == suffix)
    }
    {
      line = tolower(trim($0))
      if (line == "" || line ~ /^#/) next
      sub(/^full:/, "", line)
      sub(/^domain:/, "", line)
      sub(/^\+\./, "", line)
      if (line !~ /^[a-z0-9_.-]+$/) next
      if (suffix_match(target, line)) {
        print line
        found = 1
        exit
      }
    }
    END { exit found ? 0 : 1 }
  '
}

write_inline_ip_rule() {
  list="$1"
  outbound="$2"
  cidrs="$(parse_ipv4_cidrs "$list" | awk '{ if (count++) printf ", "; printf "\"%s\"", $0 }')"
  [ -n "$cidrs" ] || return 0
  printf '{ "ip_cidr": [%s], "outbound": "%s" }' "$cidrs" "$outbound"
}

rule_set_domain_match() {
  file="$1"
  target="$2"
  [ -f "$file" ] || return 1
  awk -v target="$(printf '%s' "$target" | tr 'A-Z' 'a-z')" '
    function suffix_match(dom, suf) {
      return dom == suf || (length(dom) > length(suf) && substr(dom, length(dom) - length(suf), 1) == "." && substr(dom, length(dom) - length(suf) + 1) == suf)
    }
    function check_line(field, line, val) {
      while (match(line, /"[^"]+"/)) {
        val = tolower(substr(line, RSTART + 1, RLENGTH - 2))
        line = substr(line, RSTART + RLENGTH)
        if (field == "domain" && target == val) {
          print "domain:" val
          found = 1
          exit 0
        } else if (field == "domain_suffix" && suffix_match(target, val)) {
          print "domain_suffix:" val
          found = 1
          exit 0
        } else if (field == "domain_keyword" && val != "" && index(target, val) > 0) {
          print "domain_keyword:" val
          found = 1
          exit 0
        }
      }
    }
    {
      line = $0
      if (match(line, /"(domain|domain_suffix|domain_keyword|ip_cidr)"[[:space:]]*:[[:space:]]*\[/)) {
        key_str = substr(line, RSTART + 1, RLENGTH - 1)
        sub(/".*/, "", key_str)
        cur_field = key_str
        line = substr(line, RSTART + RLENGTH)
      }
      if (cur_field == "domain" || cur_field == "domain_suffix" || cur_field == "domain_keyword") {
        end_pos = index(line, "]")
        if (end_pos > 0) {
          check_line(cur_field, substr(line, 1, end_pos - 1))
          cur_field = ""
        } else {
          check_line(cur_field, line)
        }
      } else if (cur_field != "") {
        if (index(line, "]") > 0) cur_field = ""
      }
    }
    END { exit found ? 0 : 1 }
  ' "$file"
}

rule_set_ip_match() {
  file="$1"
  target="$2"
  [ -f "$file" ] || return 1
  is_ipv4 "$target" || return 1
  cidrs="$(awk '
    /"ip_cidr"[[:space:]]*:/ {
      in_array = 1
      sub(/.*"ip_cidr"[[:space:]]*:[[:space:]]*\[/, "")
    }
    in_array {
      line = $0
      if (line ~ /\]/) {
        sub(/\].*/, "", line)
        in_array = 0
      }
      while (match(line, /"[^"]+"/)) {
        value = substr(line, RSTART + 1, RLENGTH - 2)
        print value
        line = substr(line, RSTART + RLENGTH)
      }
    }
  ' "$file")"
  custom_ip_match "$cidrs" "$target"
}

binary_rule_set_match() {
  file="$1"
  target="$2"
  [ -f "$file" ] || return 1
  [ -x "$singbox_bin" ] || return 1
  output="$("$singbox_bin" rule-set match -f binary "$file" "$target" 2>&1)" || return 1
  [ -n "$output" ] || return 1
  printf '%s\n' "$output" | awk 'NR == 1 { print; exit }'
}

geoip_proxy_match() {
  target="$1"
  printf '%s\n' "$rules_geoip_proxy_rule_sets" | tr ', \t' '\n\n\n' | while IFS= read -r geoip_rule_set; do
    [ -n "$geoip_rule_set" ] || continue
    match="$(binary_rule_set_match "$geoip_rule_set" "$target" 2>/dev/null || true)"
    if [ -n "$match" ]; then
      printf '%s:%s\n' "$(basename "$geoip_rule_set")" "$match"
      return 0
    fi
  done
}

rules_test() {
  load_config
  target="$(normalize_rule_target "${1:-}")"
  [ -n "$target" ] || {
    echo "Target is required" >&2
    exit 1
  }
  printf 'Target: %s\n' "$target"

  if is_ip_address "$target"; then
    if [ "$rules_private_direct" = "1" ] && is_private_address "$target"; then
      printf 'Decision: Direct\n'
      printf 'Outbound: direct\n'
      printf 'Reason: private IP direct\n'
      return 0
    fi
    rules_test_fixed_mode && return 0
    match="$(custom_ip_match "$rules_custom_direct_ips" "$target" 2>/dev/null || true)"
    if [ -n "$match" ]; then
      printf 'Decision: Direct\n'
      printf 'Outbound: direct\n'
      printf 'Reason: user direct IP (%s)\n' "$match"
      return 0
    fi
    match="$(custom_ip_match "$rules_custom_proxy_ips" "$target" 2>/dev/null || true)"
    if [ -n "$match" ]; then
      printf 'Decision: Proxy\n'
      printf 'Outbound: anytls-out\n'
      printf 'Reason: user proxy IP (%s)\n' "$match"
      return 0
    fi
    match="$(custom_ip_match "$rules_geoip_proxy_extra_cidrs" "$target" 2>/dev/null || true)"
    if [ -n "$match" ]; then
      printf 'Decision: Proxy\n'
      printf 'Outbound: anytls-out\n'
      printf 'Reason: GeoIP proxy supplement (%s)\n' "$match"
      return 0
    fi
    match="$(rule_set_ip_match "$rules_proxy_rule_set" "$target" 2>/dev/null || true)"
    if [ -n "$match" ]; then
      printf 'Decision: Proxy\n'
      printf 'Outbound: anytls-out\n'
      printf 'Reason: proxy rule-set IP (%s)\n' "$match"
      return 0
    fi
    match="$(geoip_proxy_match "$target" 2>/dev/null || true)"
    if [ -n "$match" ]; then
      printf 'Decision: Proxy\n'
      printf 'Outbound: anytls-out\n'
      printf 'Reason: GeoIP proxy (%s)\n' "$match"
      return 0
    fi
    match="$(rule_set_ip_match "$rules_direct_rule_set" "$target" 2>/dev/null || true)"
    if [ -n "$match" ]; then
      printf 'Decision: Direct\n'
      printf 'Outbound: direct\n'
      printf 'Reason: direct rule-set IP (%s)\n' "$match"
      return 0
    fi
    match="$(binary_rule_set_match "$rules_geoip_direct_rule_set" "$target" 2>/dev/null || true)"
    if [ -n "$match" ]; then
      printf 'Decision: Direct\n'
      printf 'Outbound: direct\n'
      printf 'Reason: GeoIP direct (%s: %s)\n' "$(basename "$rules_geoip_direct_rule_set")" "$match"
      return 0
    fi
    case "$rules_mode" in
      global_proxy)
        printf 'Decision: Proxy\n'
        printf 'Outbound: anytls-out\n'
        printf 'Reason: global proxy mode\n'
        ;;
      whitelist)
        printf 'Decision: Proxy\n'
        printf 'Outbound: anytls-out\n'
        printf 'Reason: whitelist default\n'
        ;;
      direct|blacklist|*)
        printf 'Decision: Direct\n'
        printf 'Outbound: direct\n'
        printf 'Reason: IP address default\n'
        ;;
    esac
    return 0
  fi

  case "$target" in *[!a-z0-9_.-]*|.*|*..*|*.) echo "Invalid domain or IP: $target" >&2; exit 1 ;; esac

  if ! printf '%s' "$target" | grep -q '\.' || custom_domain_match "$(lan_dns_domains)" "$target" >/dev/null; then
    printf 'Decision: Direct\nOutbound: direct\nReason: local domain (dnsmasq)\n'
    return 0
  fi
  rules_test_fixed_mode && return 0
  printf 'Scope: Domain policy; destination IP overrides and connectivity are not tested\n'

  match="$(custom_domain_match "$rules_custom_direct_domains" "$target" 2>/dev/null || true)"
  if [ -n "$match" ]; then
    printf 'Decision: Direct\n'
    printf 'Outbound: direct\n'
    printf 'Reason: user direct domain (%s)\n' "$match"
    return 0
  fi

  match="$(custom_domain_match "$rules_custom_proxy_domains" "$target" 2>/dev/null || true)"
  if [ -n "$match" ]; then
    printf 'Decision: Proxy\n'
    printf 'Outbound: anytls-out\n'
    printf 'Reason: user proxy domain (%s)\n' "$match"
    return 0
  fi

  match="$(rule_set_domain_match "$rules_proxy_rule_set" "$target" 2>/dev/null || true)"
  if [ -n "$match" ]; then
    printf 'Decision: Proxy\n'
    printf 'Outbound: anytls-out\n'
    printf 'Reason: proxy rule-set (%s)\n' "$match"
    return 0
  fi

  match="$(rule_set_domain_match "$rules_direct_rule_set" "$target" 2>/dev/null || true)"
  if [ -n "$match" ]; then
    printf 'Decision: Direct\n'
    printf 'Outbound: direct\n'
    printf 'Reason: direct rule-set (%s)\n' "$match"
    return 0
  fi

  printf 'Decision: Resolve required\nOutbound: pending\n'
  printf 'Reason: No domain match; resolve via %s, then evaluate IP rules\n' "$dns_final"
  printf 'Fallback: %s\n' "$rules_mode"
}

rules_test_fixed_mode() {
  case "$rules_mode" in
    global_proxy) printf 'Decision: Proxy\nOutbound: anytls-out\nReason: global proxy mode\n' ;;
    direct) printf 'Decision: Direct\nOutbound: direct\nReason: direct only mode\n' ;;
    *) return 1 ;;
  esac
}

write_inline_domain_rule() {
  list="$1"
  outbound="$2"
  domains="$(printf '%s\n' "$list" | awk '
    function trim(s) { sub(/^[ \t\r\n]+/, "", s); sub(/[ \t\r\n]+$/, "", s); return s }
    function emit(v) {
      gsub(/\\/,"\\\\",v)
      gsub(/"/,"\\\"",v)
      if (count > 0) printf ","
      printf "\"%s\"", v
      count++
    }
    {
      line = tolower(trim($0))
      if (line == "" || line ~ /^#/) next
      if (line ~ /^full:/) line = substr(line, 6)
      else if (line ~ /^domain:/) line = substr(line, 8)
      else if (line ~ /^\+\./) line = substr(line, 3)
      if (line !~ /^[A-Za-z0-9_.-]+$/) next
      emit(line)
    }
  ')"
  [ -n "$domains" ] || return 0
  printf '{ "domain_suffix": [%s], "%s": "%s" }' "$domains" "${3:-outbound}" "$outbound"
}

lan_dns_domains() {
  {
    printf '%s\n' lan localhost home.arpa 10.in-addr.arpa 168.192.in-addr.arpa 127.in-addr.arpa 254.169.in-addr.arpa
    uci -q get 'dhcp.@dnsmasq[0].domain' 2>/dev/null || true
    # Private reverse queries belong to dnsmasq's DHCP/hosts view.
    awk 'BEGIN { for (i=16;i<=31;i++) print i ".172.in-addr.arpa"; for (i=64;i<=127;i++) print i ".100.in-addr.arpa" }'
    printf '%s\n' c.f.ip6.arpa d.f.ip6.arpa 8.e.f.ip6.arpa 9.e.f.ip6.arpa a.e.f.ip6.arpa b.e.f.ip6.arpa
  } | awk '{ v=tolower($0); if (v ~ /^[a-z0-9_-]+(\.[a-z0-9_-]+)*$/ && !seen[v]++) print v }'
}

write_lan_domain_match() {
  lan_domains="$(lan_dns_domains | awk '{ if (count++) printf ","; printf "\"%s\"", $0 }')"
  printf '"domain_suffix": [%s], "domain_regex": ["^[^.]+$"]' "$lan_domains"
}
