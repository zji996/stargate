# shellcheck shell=sh
write_dns_servers() {
  esc_local="$(printf '%s' "$dns_local_server" | json_escape)"
  esc_local_path="$(printf '%s' "$dns_local_path" | json_escape)"
  esc_remote="$(printf '%s' "$dns_remote_server" | json_escape)"
  esc_path="$(printf '%s' "$dns_remote_path" | json_escape)"
  esc_detour="$(printf '%s' "$dns_remote_detour" | json_escape)"

  printf '      { "tag": "local", "type": "local" },\n'
  # Use dnsmasq explicitly: the system resolver may belong to NetBird.
  printf '      { "tag": "lan-dns", "type": "tcp", "server": "127.0.0.1", "server_port": %s },\n' "$dns_lan_port"
  if [ "$dns_local_type" = "https" ]; then
    printf '      { "tag": "direct-dns", "type": "https", "server": "%s", "path": "%s" },\n' "$esc_local" "$esc_local_path"
  else
    printf '      { "tag": "direct-dns", "type": "%s", "server": "%s" },\n' "$dns_local_type" "$esc_local"
  fi
  if [ "$dns_remote_type" = "https" ]; then
    printf '      { "tag": "remote-doh", "type": "https", "server": "%s", "path": "%s", "detour": "%s", "domain_resolver": { "server": "direct-dns", "strategy": "%s" } }\n' "$esc_remote" "$esc_path" "$esc_detour" "$dns_strategy"
  else
    printf '      { "tag": "remote-doh", "type": "%s", "server": "%s", "detour": "%s", "domain_resolver": { "server": "direct-dns", "strategy": "%s" } }\n' "$dns_remote_type" "$esc_remote" "$esc_detour" "$dns_strategy"
  fi
}

write_dns_rules() {
  first=1
  add_rule "{ $lan_domain_match, \"server\": \"lan-dns\" }"
  if [ "$rules_mode" = "blacklist" ] || [ "$rules_mode" = "whitelist" ]; then
    custom_rule="$(write_inline_domain_rule "$rules_custom_direct_domains" direct-dns server)"
    [ -z "$custom_rule" ] || add_rule "$custom_rule"
    custom_rule="$(write_inline_domain_rule "$rules_custom_proxy_domains" remote-doh server)"
    [ -z "$custom_rule" ] || add_rule "$custom_rule"
    add_rule '{ "rule_set": "proxy", "server": "remote-doh" }'
    add_rule '{ "rule_set": "direct", "server": "direct-dns" }'
  fi
  printf '\n'
}

write_inbounds() {
  printf '    {\n'
  printf '      "type": "socks",\n'
  printf '      "tag": "socks-in",\n'
  printf '      "listen": "%s",\n' "$esc_socks_listen"
  printf '      "listen_port": %s\n' "$socks_port"
  printf '    },\n'
  printf '    {\n'
  printf '      "type": "http",\n'
  printf '      "tag": "http-in",\n'
  printf '      "listen": "%s",\n' "$esc_http_listen"
  printf '      "listen_port": %s\n' "$http_port"
  printf '    }'
  if [ "$transparent_proxy" = "1" ]; then
    printf ',\n'
    printf '    {\n'
    printf '      "type": "%s",\n' "$transparent_mode"
    printf '      "tag": "transparent-in",\n'
    printf '      "listen": "%s",\n' "$esc_transparent_listen"
    printf '      "listen_port": %s' "$transparent_port"
    if [ "$transparent_mode" = "tproxy" ]; then
      printf ',\n      "network": "tcp"\n'
    else
      printf '\n'
    fi
    printf '    }'
    if [ "$dns_hijack" = "1" ]; then
      printf ',\n'
      printf '    {\n'
      printf '      "type": "direct",\n'
      printf '      "tag": "dns-in",\n'
      printf '      "listen": "0.0.0.0",\n'
      printf '      "listen_port": %s,\n' "$dns_hijack_port"
      printf '      "override_address": "1.0.0.1",\n'
      printf '      "override_port": 53\n'
      printf '    }'
      if [ -n "$dns_ipv6_address" ]; then
        # A fixed UDP source is essential for reverse DNAT on multi-address LANs.
        printf ',\n    { "type": "direct", "tag": "dns6-in", "listen": "%s", "listen_port": %s, "override_address": "1.0.0.1", "override_port": 53 }' "$dns_ipv6_address" "$dns_hijack_port"
      fi
    fi
  fi
  for aux_id in ${aux_node_ids:-}; do
    aux_key="$(aux_var_key "$aux_id")"
    eval "aux_socks=\${aux_socks_port_$aux_key:-}"
    eval "aux_http=\${aux_http_port_$aux_key:-}"
    eval "aux_listen=\${aux_listen_$aux_key:-0.0.0.0}"
    esc_aux_listen="$(printf '%s' "$aux_listen" | json_escape)"
    if [ -n "$aux_socks" ]; then
      printf ',\n'
      printf '    {\n'
      printf '      "type": "socks",\n'
      printf '      "tag": "in-socks-%s",\n' "$aux_id"
      printf '      "listen": "%s",\n' "$esc_aux_listen"
      printf '      "listen_port": %s\n' "$aux_socks"
      printf '    }'
    fi
    if [ -n "$aux_http" ]; then
      printf ',\n'
      printf '    {\n'
      printf '      "type": "http",\n'
      printf '      "tag": "in-http-%s",\n' "$aux_id"
      printf '      "listen": "%s",\n' "$esc_aux_listen"
      printf '      "listen_port": %s\n' "$aux_http"
      printf '    }'
    fi
  done
  write_dedup_inbounds
  printf '\n'
}

# JSON list of the dedicated inbound tags of one node, e.g. "in-socks-x", "in-http-x".
aux_inbound_tags() {
  _ait_key="$(aux_var_key "$1")"
  eval "tags_socks=\${aux_socks_port_$_ait_key:-}"
  eval "tags_http=\${aux_http_port_$_ait_key:-}"
  tags=""
  [ -z "$tags_socks" ] || tags="\"in-socks-$1\""
  if [ -n "$tags_http" ]; then
    [ -z "$tags" ] || tags="$tags, "
    tags="$tags\"in-http-$1\""
  fi
  printf '%s' "$tags"
}

# Outbound tag used by one dedicated-port node; anytls-out when it is the active node.
aux_outbound_tag() {
  _aot_key="$(aux_var_key "$1")"
  eval "printf '%s' \"\${aux_outbound_$_aot_key:-out-node-$1}\""
}

# Nodes that need their own inbound-scoped route rules. A node mapped to
# anytls-out is already covered by the unscoped main rules.
aux_route_ids() {
  for route_id in ${aux_node_ids:-}; do
    [ "$(aux_outbound_tag "$route_id")" != "anytls-out" ] || continue
    printf '%s\n' "$route_id"
  done
}

# add_aux_rule <id> <rule body without the leading "{ ">
add_aux_rule() {
  aux_tags="$(aux_inbound_tags "$1")"
  [ -n "$aux_tags" ] || return 0
  add_rule "{ \"inbound\": [$aux_tags], $2"
}

# Emit an inline domain/IP rule scoped to one dedicated node.
# add_aux_inline_rule <id> <domain|ip> <list>
add_aux_inline_rule() {
  case "$2" in
    domain) aux_inline="$(write_inline_domain_rule "$3" "$(aux_outbound_tag "$1")")" ;;
    *) aux_inline="$(write_inline_ip_rule "$3" "$(aux_outbound_tag "$1")")" ;;
  esac
  [ -n "$aux_inline" ] || return 0
  add_aux_rule "$1" "${aux_inline#\{ }"
}

# Unmatched traffic from dedicated inbounds follows its own node (whitelist / global proxy).
write_aux_fallback_rules() {
  for aux_id in $(aux_route_ids); do
    add_aux_rule "$aux_id" "\"outbound\": \"$(aux_outbound_tag "$aux_id")\" }"
  done
}

# Dedup. When on, TLS connections from the listed devices to the dedup domains
# go to one front on loopback instead of their node. Each node is a lane: its
# connections reach the front with the lane's SOCKS username, and the front
# comes back through dedup-in with the same one, so they still leave through
# that node. "main" is the active node.
dedup_password="stargate-dedup"

# The reverse entry's lists live in files inside the CA directory: changing a
# host changes no front argument, so procd keeps the instance and only a SIGHUP
# is needed. See dedup.sh reverse.
reverse_origins_name="reverse-origins"
reverse_auth_name="reverse.auth"

load_dedup_config() {
  dedup_enabled="$(bool_value "$(uci_get dedup enabled 0)")"
  dedup_devices="$(uci_get dedup devices '' | tr ',\t\n' '   ')"
  dedup_domains="$(uci_get dedup domains 'chatgpt.com api.openai.com' | tr 'A-Z,\t\n' 'a-z   ')"
  # Targets may narrow the CA's existing domain scope without rotating it.
  dedup_targets="$(uci_get dedup targets "$dedup_domains")"
  if [ "$dedup_targets" = none ]; then
    dedup_targets=""
  else
    dedup_targets="$(printf '%s' "$dedup_targets" | tr 'A-Z,\t\n' 'a-z   ')"
  fi
  dedup_port="$(uci_get dedup port 10860)"
  dedup_memory_mib="$(uci_get dedup memory_mib 300)"
  # Empty: sized with memory_mib. Set it to about 90% of the decoder's cache.
  dedup_index_mib="$(uci_get dedup index_mib '')"
  dedup_compress="$(uci_get dedup compress auto)"
  # Plain HTTP entry for upstreams whose base_url we control; empty is off.
  dedup_reverse_listen="$(uci_get dedup reverse_listen '')"
  dedup_reverse_origins="$(uci_get dedup reverse_origins '' | tr 'A-Z,\t\n' 'a-z   ')"
  dedup_lanes=""
  # Direct mode sends nothing to a node, so nothing would be deduplicated.
  if [ "$dedup_enabled" = 1 ] && [ -n "$dedup_devices" ] && [ "$rules_mode" != direct ]; then
    dedup_lanes="main $(aux_route_ids | tr '\n' ' ')"
  fi
}

# Checks the options the front itself takes; used_ports, if set by
# validate_config, also rules out the ports Stargate listens on.
validate_dedup_config() {
  validate_port_value "$dedup_port" "dedup port" || return 1
  [ "$dedup_port" -le 65533 ] || { echo "dedup port must leave two ports above it" >&2; return 1; }
  for dl_p in "$dedup_port" $((dedup_port + 1)) $((dedup_port + 2)); do
    for dl_used in ${used_ports:-}; do
      [ "$dl_used" != "$dl_p" ] || { echo "dedup port $dl_p conflicts with another Stargate port" >&2; return 1; }
    done
  done
  case "$dedup_memory_mib" in
    ''|*[!0-9]*) echo "dedup memory_mib must be numeric" >&2; return 1 ;;
  esac
  [ "$dedup_memory_mib" -ge 100 ] || { echo "dedup memory_mib must be at least 100" >&2; return 1; }
  case "$dedup_index_mib" in
    '') ;;
    *[!0-9]*) echo "dedup index_mib must be numeric" >&2; return 1 ;;
    *) [ "$dedup_index_mib" -ge 16 ] || { echo "dedup index_mib must be at least 16" >&2; return 1; } ;;
  esac
  case "$dedup_compress" in auto|huffman|off) ;; *) echo "unsupported dedup compress: $dedup_compress" >&2; return 1 ;; esac
  [ -n "$dedup_domains" ] || { echo "dedup domains are required" >&2; return 1; }
  for dl_domain in $dedup_domains; do
    printf '%s\n' "$dl_domain" | grep -Eq '^[a-z0-9-]+(\.[a-z0-9-]+)+$' || {
      echo "invalid dedup domain: $dl_domain" >&2
      return 1
    }
  done
  for dl_device in $dedup_devices; do
    printf '%s\n' "$dl_device" | grep -Eq '^[0-9A-Fa-f:.]+(/[0-9]{1,3})?$' || {
      echo "invalid dedup device (want an IP or CIDR): $dl_device" >&2
      return 1
    }
  done
  [ "$dedup_enabled" != 1 ] || [ -n "$dedup_targets" ] || {
    echo "dedup targets are required (use off to disable)" >&2; return 1
  }
  for dl_target in $dedup_targets; do
    dl_allowed=0
    for dl_domain in $dedup_domains; do
      case "$dl_target" in "$dl_domain"|*."$dl_domain") dl_allowed=1 ;; esac
    done
    printf '%s\n' "$dl_target" | grep -Eq '^[a-z0-9-]+(\.[a-z0-9-]+)+$' && [ "$dl_allowed" = 1 ] || {
      echo "dedup target must be within the CA domains: $dl_target" >&2
      return 1
    }
  done
  # The reverse entry: a plain listener, hosts it may forward to, and the
  # devices it accepts. Nothing is checked while it is off, so an unused option
  # cannot stop Stargate from generating its own config.
  if [ -n "$dedup_reverse_listen" ]; then
    case "$dedup_reverse_listen" in
      \[*\]:*)
        dl_reverse_host="${dedup_reverse_listen#\[}"
        dl_reverse_host="${dl_reverse_host%%\]*}"
        dl_reverse_port="${dedup_reverse_listen##*:}"
        [ "[$dl_reverse_host]:$dl_reverse_port" = "$dedup_reverse_listen" ] || {
          echo "reverse_listen must be an address and a port, e.g. [::1]:10863" >&2
          return 1
        }
        ;;
      *:*)
        dl_reverse_host="${dedup_reverse_listen%:*}"
        dl_reverse_port="${dedup_reverse_listen##*:}"
        case "$dl_reverse_host" in
          *:*)
            echo "IPv6 reverse_listen must be bracketed, e.g. [::1]:10863" >&2
            return 1
            ;;
        esac
        ;;
      *)
        echo "reverse_listen must be an address and a port, e.g. 10.0.0.1:10863" >&2
        return 1
        ;;
    esac
    validate_listen_address "$dl_reverse_host" "reverse listen address" || return 1
    validate_port_value "$dl_reverse_port" "reverse listen port" || return 1
    for dl_p in "$dedup_port" $((dedup_port + 1)) $((dedup_port + 2)); do
      [ "$dl_p" != "$dl_reverse_port" ] || {
        echo "reverse listen port $dl_reverse_port conflicts with the dedup ports" >&2
        return 1
      }
    done
    for dl_used in ${used_ports:-}; do
      [ "$dl_used" != "$dl_reverse_port" ] || {
        echo "reverse listen port $dl_reverse_port conflicts with another Stargate port" >&2
        return 1
      }
    done
    # Forwarded hosts are plain names: they are not signed by the CA, so any
    # name works and a new one needs no rotation.
    [ -n "$dedup_reverse_origins" ] || {
      echo "reverse_origins are required while reverse_listen is set" >&2
      return 1
    }
    for dl_origin in $dedup_reverse_origins; do
      printf '%s\n' "$dl_origin" | grep -Eq '^[a-z0-9-]+(\.[a-z0-9-]+)+$' || {
        echo "invalid reverse origin (want a host name): $dl_origin" >&2
        return 1
      }
    done
  fi
}

dedup_lane_out() {
  if [ "$1" = main ]; then
    printf anytls-out
  else
    aux_outbound_tag "$1"
  fi
}

# JSON list of the inbounds whose traffic would otherwise leave through lane $1.
dedup_lane_inbounds() {
  if [ "$1" != main ]; then
    aux_inbound_tags "$1"
    return 0
  fi
  dl_tags='"socks-in", "http-in"'
  [ "$transparent_proxy" != 1 ] || dl_tags="\"transparent-in\", $dl_tags"
  for dl_aux in ${aux_node_ids:-}; do
    [ "$(aux_outbound_tag "$dl_aux")" = anytls-out ] || continue
    dl_aux_tags="$(aux_inbound_tags "$dl_aux")"
    [ -z "$dl_aux_tags" ] || dl_tags="$dl_tags, $dl_aux_tags"
  done
  printf '%s' "$dl_tags"
}

# Quote validated, space-separated words as a JSON list body.
json_words() {
  dl_out=""
  for dl_word in $1; do
    [ -z "$dl_out" ] || dl_out="$dl_out, "
    dl_out="$dl_out$(json_string "$dl_word")"
  done
  printf '%s' "$dl_out"
}

write_dedup_inbounds() {
  [ -n "$dedup_lanes" ] || return 0
  dl_users=""
  for dl_lane in $dedup_lanes; do
    [ -z "$dl_users" ] || dl_users="$dl_users, "
    dl_users="$dl_users{ \"username\": \"$dl_lane\", \"password\": \"$dedup_password\" }"
  done
  printf ',\n    { "type": "socks", "tag": "dedup-in", "listen": "127.0.0.1", "listen_port": %s, "users": [%s] }' "$((dedup_port + 1))" "$dl_users"
}

write_dedup_outbounds() {
  for dl_lane in $dedup_lanes; do
    printf ',\n    { "type": "socks", "tag": "dedup-out-%s", "server": "127.0.0.1", "server_port": %s, "version": "5", "username": "%s", "password": "%s" }\n' "$dl_lane" "$dedup_port" "$dl_lane" "$dedup_password"
  done
}

# Before everything but sniffing: the front's own connections leave through
# their lane's node, and steered connections must not be sent anywhere else.
write_dedup_route_rules() {
  [ -n "$dedup_lanes" ] || return 0
  for dl_lane in $dedup_lanes; do
    add_rule "{ \"inbound\": [\"dedup-in\"], \"auth_user\": [\"$dl_lane\"], \"outbound\": \"$(dedup_lane_out "$dl_lane")\" }"
  done
  add_rule '{ "inbound": ["dedup-in"], "action": "reject" }'
  dl_match="\"network\": \"tcp\", \"port\": 443, \"source_ip_cidr\": [$(json_words "$dedup_devices")], \"domain_suffix\": [$(json_words "$dedup_targets")]"
  for dl_lane in $dedup_lanes; do
    dl_inbounds="$(dedup_lane_inbounds "$dl_lane")"
    [ -n "$dl_inbounds" ] || continue
    add_rule "{ \"inbound\": [$dl_inbounds], $dl_match, \"outbound\": \"dedup-out-$dl_lane\" }"
  done
}

# Count non-empty entries in rules_geoip_proxy_rule_sets using the exact same
# delimiter splitting as write_rule_sets, without pathname expansion.
geoip_proxy_rule_set_count() {
  printf '%s\n' "$rules_geoip_proxy_rule_sets" | tr ', \t' '\n\n\n' | awk 'NF { c++ } END { printf "%d", c + 0 }'
}

write_rule_sets() {
  if [ "$rules_mode" = "blacklist" ] || [ "$rules_mode" = "whitelist" ]; then
    printf '      {\n'
    printf '        "type": "local",\n'
    printf '        "tag": "direct",\n'
    printf '        "format": "%s",\n' "$direct_rule_set_format"
    printf '        "path": "%s"\n' "$esc_direct_runtime_rule_set"
    printf '      },\n'
    printf '      {\n'
    printf '        "type": "local",\n'
    printf '        "tag": "proxy",\n'
    printf '        "format": "%s",\n' "$proxy_rule_set_format"
    printf '        "path": "%s"\n' "$esc_proxy_runtime_rule_set"
    printf '      }'
    if [ -n "$rules_geoip_direct_rule_set" ]; then
      esc_geoip_direct_rule_set="$(printf '%s' "$rules_geoip_direct_rule_set" | json_escape)"
      printf ',\n'
      printf '      {\n'
      printf '        "type": "local",\n'
      printf '        "tag": "geoip-direct",\n'
      printf '        "format": "binary",\n'
      printf '        "path": "%s"\n' "$esc_geoip_direct_rule_set"
      printf '      }'
    fi
    geoip_index=1
    printf '%s\n' "$rules_geoip_proxy_rule_sets" | tr ', \t' '\n\n\n' | while IFS= read -r geoip_proxy_rule_set; do
      [ -n "$geoip_proxy_rule_set" ] || continue
      esc_geoip_proxy_rule_set="$(printf '%s' "$geoip_proxy_rule_set" | json_escape)"
      printf ',\n'
      printf '      {\n'
      printf '        "type": "local",\n'
      printf '        "tag": "geoip-proxy-%s",\n' "$geoip_index"
      printf '        "format": "binary",\n'
      printf '        "path": "%s"\n' "$esc_geoip_proxy_rule_set"
      printf '      }'
      geoip_index=$((geoip_index + 1))
    done
    printf '\n'
  fi
}

add_rule() {
    if [ "$first" = 1 ]; then
      first=0
    else
      printf ',\n'
    fi
    printf '      %s' "$1"
}

write_user_ip_rules() {
  custom_rule="$(write_inline_ip_rule "$rules_custom_direct_ips" direct)"
  [ -z "$custom_rule" ] || add_rule "$custom_rule"
  for aux_id in $(aux_route_ids); do
    add_aux_inline_rule "$aux_id" ip "$rules_custom_proxy_ips"
  done
  custom_rule="$(write_inline_ip_rule "$rules_custom_proxy_ips" anytls-out)"
  [ -z "$custom_rule" ] || add_rule "$custom_rule"
}

write_base_route_rules() {
  geoip_proxy_count="$(geoip_proxy_rule_set_count)"
  # Dedicated inbounds first so proxy hits bind to their own node before the
  # unscoped main rules below catch them.
  for aux_id in $(aux_route_ids); do
    aux_out="$(aux_outbound_tag "$aux_id")"
    add_aux_inline_rule "$aux_id" ip "$rules_geoip_proxy_extra_cidrs"
    add_aux_rule "$aux_id" "\"rule_set\": \"proxy\", \"outbound\": \"$aux_out\" }"
    geoip_index=1
    while [ "$geoip_index" -le "$geoip_proxy_count" ]; do
      add_aux_rule "$aux_id" "\"rule_set\": \"geoip-proxy-$geoip_index\", \"outbound\": \"$aux_out\" }"
      geoip_index=$((geoip_index + 1))
    done
  done

  custom_rule="$(write_inline_ip_rule "$rules_geoip_proxy_extra_cidrs" anytls-out)"
  [ -z "$custom_rule" ] || add_rule "$custom_rule"
  add_rule '{ "rule_set": "proxy", "outbound": "anytls-out" }'
  geoip_index=1
  while [ "$geoip_index" -le "$geoip_proxy_count" ]; do
    add_rule "{ \"rule_set\": \"geoip-proxy-$geoip_index\", \"outbound\": \"anytls-out\" }"
    geoip_index=$((geoip_index + 1))
  done
  add_rule '{ "rule_set": "direct", "outbound": "direct" }'
  if [ -n "$rules_geoip_direct_rule_set" ]; then
    add_rule '{ "rule_set": "geoip-direct", "outbound": "direct" }'
  fi
}

write_route_rules() {
  first=1

  if [ "$transparent_proxy" = "1" ]; then
    add_rule '{ "inbound": ["transparent-in"], "action": "sniff", "sniffer": ["tls", "http"], "timeout": "500ms" }'
    if [ "$dns_hijack" = "1" ]; then
      if [ -n "$dns_ipv6_address" ]; then
        add_rule '{ "inbound": ["dns-in", "dns6-in"], "action": "hijack-dns" }'
      else
        add_rule '{ "inbound": ["dns-in"], "action": "hijack-dns" }'
      fi
    fi
  fi
  write_dedup_route_rules
  if [ "$rules_block_quic" = "1" ]; then
    add_rule '{ "network": "udp", "port": 443, "action": "reject" }'
  fi
  if [ "$rules_private_direct" = "1" ]; then
    add_rule '{ "ip_is_private": true, "outbound": "direct" }'
  fi
  add_rule "{ $lan_domain_match, \"action\": \"resolve\", \"server\": \"lan-dns\", \"strategy\": \"$dns_strategy\" }"
  add_rule "{ $lan_domain_match, \"outbound\": \"direct\" }"
  if [ "$rules_mode" = "blacklist" ] || [ "$rules_mode" = "whitelist" ]; then
    custom_direct_rule="$(write_inline_domain_rule "$rules_custom_direct_domains" "direct")"
    [ -z "$custom_direct_rule" ] || add_rule "$custom_direct_rule"
    custom_direct_ip_rule="$(write_inline_ip_rule "$rules_custom_direct_ips" direct)"
    [ -z "$custom_direct_ip_rule" ] || add_rule "$custom_direct_ip_rule"

    for aux_id in $(aux_route_ids); do
      add_aux_inline_rule "$aux_id" domain "$rules_custom_proxy_domains"
      add_aux_inline_rule "$aux_id" ip "$rules_custom_proxy_ips"
    done
    custom_proxy_rule="$(write_inline_domain_rule "$rules_custom_proxy_domains" "anytls-out")"
    [ -z "$custom_proxy_rule" ] || add_rule "$custom_proxy_rule"
    custom_proxy_ip_rule="$(write_inline_ip_rule "$rules_custom_proxy_ips" anytls-out)"
    [ -z "$custom_proxy_ip_rule" ] || add_rule "$custom_proxy_ip_rule"
    write_base_route_rules
    add_rule "{ \"action\": \"resolve\", \"server\": \"$dns_final\", \"strategy\": \"$dns_strategy\" }"
    if [ "$rules_private_direct" = "1" ]; then
      add_rule '{ "ip_is_private": true, "outbound": "direct" }'
    fi
    write_user_ip_rules
    write_base_route_rules
    if [ "$rules_mode" = "blacklist" ]; then
      rules_default_outbound="direct"
    else
      write_aux_fallback_rules
      rules_default_outbound="anytls-out"
    fi
  elif [ "$rules_mode" = "global_proxy" ]; then
    write_aux_fallback_rules
    rules_default_outbound="anytls-out"
  elif [ "$rules_mode" = "direct" ]; then
    rules_default_outbound="direct"
  fi
  printf '\n'
}

xray_loglevel_from_singbox() {
  case "${1:-warn}" in
    trace|debug) printf 'debug' ;;
    info) printf 'info' ;;
    error|fatal|panic) printf 'error' ;;
    *) printf 'warning' ;;
  esac
}

xray_next_bridge_port() {
  _xnb_port="${_xray_next_port:-10890}"
  while [ "$_xnb_port" -le 65535 ]; do
    case " ${xray_reserved_ports:-} " in
      *" $_xnb_port "*)
        _xnb_port=$((_xnb_port + 1))
        ;;
      *)
        xray_reserved_ports="${xray_reserved_ports:-} $_xnb_port"
        _xray_next_port=$((_xnb_port + 1))
        _allocated_xray_port="$_xnb_port"
        return 0
        ;;
    esac
  done
  echo "no available loopback port for xray xhttp bridge" >&2
  return 1
}

allocate_xray_bridge_ports() {
  xray_reserved_ports="${used_ports:-${socks_port:-10808} ${http_port:-10809}}"
  if [ -n "${dedup_lanes:-}" ] && [ -n "${dedup_port:-}" ]; then
    xray_reserved_ports="$xray_reserved_ports $dedup_port $((dedup_port + 1)) $((dedup_port + 2))"
  fi
  if [ -n "${dedup_reverse_listen:-}" ]; then
    _xrb_rev_port="${dedup_reverse_listen##*:}"
    case "$_xrb_rev_port" in
      ''|*[!0-9]*) ;;
      *) xray_reserved_ports="$xray_reserved_ports $_xrb_rev_port" ;;
    esac
  fi
  _xray_next_port=10890
  main_xray_port=""
  xray_bridge_count=0
  xray_bridge_targets=""

  if [ "${node_type:-anytls}" = "vless" ] && [ "${node_transport:-}" = "xhttp" ]; then
    xray_next_bridge_port || return 1
    main_xray_port="$_allocated_xray_port"
    xray_bridge_count=$((xray_bridge_count + 1))
    xray_bridge_targets="main"
  fi

  for _ax_id in $(aux_route_ids); do
    _ax_key="$(aux_var_key "$_ax_id")"
    eval "_ax_type=\${aux_type_$_ax_key:-anytls}"
    eval "_ax_transport=\${aux_transport_$_ax_key:-}"
    if [ "$_ax_type" = "vless" ] && [ "$_ax_transport" = "xhttp" ]; then
      xray_next_bridge_port || return 1
      eval "aux_xray_port_$_ax_key=\"\$_allocated_xray_port\""
      xray_bridge_count=$((xray_bridge_count + 1))
      if [ -n "$xray_bridge_targets" ]; then
        xray_bridge_targets="$xray_bridge_targets $_ax_id"
      else
        xray_bridge_targets="$_ax_id"
      fi
    else
      eval "aux_xray_port_$_ax_key=\"\""
    fi
  done
}

write_http_hosts_json() {
  printf '%s' "${1:-}" | awk -F',' '
    {
      out = ""
      for (i = 1; i <= NF; i++) {
        h = $i
        sub(/^[ \t]+/, "", h)
        sub(/[ \t]+$/, "", h)
        if (h == "") continue
        gsub(/\\/, "\\\\", h)
        gsub(/"/, "\\\"", h)
        if (out != "") out = out ", "
        out = out "\"" h "\""
      }
      printf "%s", out
    }
  '
}

write_node_outbound() {
  _esc_tag="$(printf '%s' "$_ob_tag" | json_escape)"
  _esc_server="$(printf '%s' "$_ob_server" | json_escape)"

  if [ "$_ob_type" = "vless" ] && [ "$_ob_transport" = "xhttp" ]; then
    cat <<EOF
    {
      "type": "socks",
      "tag": "$_esc_tag",
      "server": "127.0.0.1",
      "server_port": $_ob_xray_port
    }
EOF
    return 0
  fi

  if [ "$_ob_type" = "vless" ]; then
    _esc_uuid="$(printf '%s' "$_ob_uuid" | json_escape)"
    _esc_flow="$(printf '%s' "$_ob_flow" | json_escape)"
    _esc_sni="$(printf '%s' "$_ob_sni" | json_escape)"
    _esc_fp="$(printf '%s' "$_ob_fp" | json_escape)"
    _esc_pbk="$(printf '%s' "$_ob_pbk" | json_escape)"
    _esc_sid="$(printf '%s' "$_ob_sid" | json_escape)"
    _esc_path="$(printf '%s' "$_ob_path" | json_escape)"
    _esc_host="$(printf '%s' "$_ob_host" | json_escape)"
    _esc_svc="$(printf '%s' "$_ob_service_name" | json_escape)"

    printf '    {\n'
    printf '      "type": "vless",\n'
    printf '      "tag": "%s",\n' "$_esc_tag"
    printf '      "server": "%s",\n' "$_esc_server"
    printf '      "server_port": %s,\n' "$_ob_port"
    printf '      "uuid": "%s",\n' "$_esc_uuid"
    if [ -n "$_ob_flow" ]; then
      printf '      "flow": "%s",\n' "$_esc_flow"
    fi
    printf '      "packet_encoding": "xudp"'

    if [ "$_ob_security" = "tls" ]; then
      printf ',\n      "tls": {\n'
      printf '        "enabled": true,\n'
      printf '        "insecure": %s' "$(bool_json "$_ob_insecure")"
      if [ -n "$_ob_sni" ]; then
        printf ',\n        "server_name": "%s"' "$_esc_sni"
      fi
      if [ -n "$_ob_fp" ]; then
        printf ',\n        "utls": {\n'
        printf '          "enabled": true,\n'
        printf '          "fingerprint": "%s"\n' "$_esc_fp"
        printf '        }'
      fi
      printf '\n      }'
    elif [ "$_ob_security" = "reality" ]; then
      _reality_fp="${_ob_fp:-chrome}"
      _esc_reality_fp="$(printf '%s' "$_reality_fp" | json_escape)"
      printf ',\n      "tls": {\n'
      printf '        "enabled": true'
      if [ -n "$_ob_sni" ]; then
        printf ',\n        "server_name": "%s"' "$_esc_sni"
      fi
      printf ',\n        "utls": {\n'
      printf '          "enabled": true,\n'
      printf '          "fingerprint": "%s"\n' "$_esc_reality_fp"
      printf '        },\n'
      printf '        "reality": {\n'
      printf '          "enabled": true,\n'
      printf '          "public_key": "%s",\n' "$_esc_pbk"
      printf '          "short_id": "%s"\n' "$_esc_sid"
      printf '        }\n'
      printf '      }'
    fi

    case "$_ob_transport" in
      ws)
        printf ',\n      "transport": {\n'
        printf '        "type": "ws"'
        if [ -n "$_ob_path" ]; then
          printf ',\n        "path": "%s"' "$_esc_path"
        fi
        if [ -n "$_ob_host" ]; then
          printf ',\n        "headers": {\n'
          printf '          "Host": "%s"\n' "$_esc_host"
          printf '        }'
        fi
        printf '\n      }'
        ;;
      grpc)
        printf ',\n      "transport": {\n'
        printf '        "type": "grpc"'
        if [ -n "$_ob_service_name" ]; then
          printf ',\n        "service_name": "%s"' "$_esc_svc"
        fi
        printf '\n      }'
        ;;
      http)
        printf ',\n      "transport": {\n'
        printf '        "type": "http"'
        if [ -n "$_ob_host" ]; then
          _http_hosts="$(write_http_hosts_json "$_ob_host")"
          if [ -n "$_http_hosts" ]; then
            printf ',\n        "host": [%s]' "$_http_hosts"
          fi
        fi
        if [ -n "$_ob_path" ]; then
          printf ',\n        "path": "%s"' "$_esc_path"
        fi
        printf '\n      }'
        ;;
      httpupgrade)
        printf ',\n      "transport": {\n'
        printf '        "type": "httpupgrade"'
        if [ -n "$_ob_host" ]; then
          printf ',\n        "host": "%s"' "$_esc_host"
        fi
        if [ -n "$_ob_path" ]; then
          printf ',\n        "path": "%s"' "$_esc_path"
        fi
        printf '\n      }'
        ;;
    esac

    printf '\n    }\n'
    return 0
  fi

  _esc_password="$(printf '%s' "$_ob_password" | json_escape)"
  _esc_sni="$(printf '%s' "$_ob_sni" | json_escape)"
  _tls_server_name=""
  if [ -n "$_ob_sni" ]; then
    _tls_server_name=", \"server_name\": \"$_esc_sni\""
  fi
  cat <<EOF
    {
      "type": "anytls",
      "tag": "$_esc_tag",
      "server": "$_esc_server",
      "server_port": $_ob_port,
      "password": "$_esc_password",
      "idle_session_check_interval": "30s",
      "idle_session_timeout": "30s",
      "min_idle_session": 5,
      "tls": {
        "enabled": true,
        "insecure": $(bool_json "$_ob_insecure")$_tls_server_name
      }
    }
EOF
}

load_xray_target_vars() {
  _xt="$1"
  if [ "$_xt" = "main" ]; then
    _ob_tag="main"
    _ob_server="$node_server"
    _ob_port="$node_port"
    _ob_uuid="${node_uuid:-}"
    _ob_encryption="${node_encryption:-none}"
    _ob_security="${node_security:-tls}"
    _ob_sni="${node_sni:-}"
    _ob_fp="${node_fp:-}"
    _ob_pbk="${node_pbk:-}"
    _ob_sid="${node_sid:-}"
    _ob_flow="${node_flow:-}"
    _ob_path="${node_path:-}"
    _ob_host="${node_host:-}"
    _ob_xhttp_mode="${node_xhttp_mode:-auto}"
    _ob_xhttp_extra="${node_xhttp_extra:-}"
    _ob_insecure="${node_insecure:-0}"
    _ob_xray_port="${main_xray_port:-}"
  else
    _xt_key="$(aux_var_key "$_xt")"
    _ob_tag="$_xt"
    eval "_ob_server=\${aux_server_$_xt_key:-}"
    eval "_ob_port=\${aux_port_$_xt_key:-443}"
    eval "_ob_uuid=\${aux_uuid_$_xt_key:-}"
    eval "_ob_encryption=\${aux_encryption_$_xt_key:-none}"
    eval "_ob_security=\${aux_security_$_xt_key:-tls}"
    eval "_ob_sni=\${aux_sni_$_xt_key:-}"
    eval "_ob_fp=\${aux_fp_$_xt_key:-}"
    eval "_ob_pbk=\${aux_pbk_$_xt_key:-}"
    eval "_ob_sid=\${aux_sid_$_xt_key:-}"
    eval "_ob_flow=\${aux_flow_$_xt_key:-}"
    eval "_ob_path=\${aux_path_$_xt_key:-}"
    eval "_ob_host=\${aux_host_$_xt_key:-}"
    eval "_ob_xhttp_mode=\${aux_xhttp_mode_$_xt_key:-auto}"
    eval "_ob_xhttp_extra=\${aux_xhttp_extra_$_xt_key:-}"
    eval "_ob_insecure=\${aux_insecure_$_xt_key:-0}"
    eval "_ob_xray_port=\${aux_xray_port_$_xt_key:-}"
  fi
  [ -n "$_ob_encryption" ] || _ob_encryption="none"
  [ -n "$_ob_xhttp_mode" ] || _ob_xhttp_mode="auto"
}

write_xray_config() {
  _x_loglevel="$(xray_loglevel_from_singbox "${log_level:-warn}")"
  printf '{\n'
  printf '  "log": {\n'
  printf '    "loglevel": "%s"\n' "$_x_loglevel"
  printf '  },\n'
  printf '  "inbounds": [\n'
  _x_first=1
  for _xt in $xray_bridge_targets; do
    load_xray_target_vars "$_xt"
    _esc_xt="$(printf '%s' "$_ob_tag" | json_escape)"
    if [ "$_x_first" = "1" ]; then
      _x_first=0
    else
      printf ',\n'
    fi
    printf '    {\n'
    printf '      "tag": "xray-in-%s",\n' "$_esc_xt"
    printf '      "listen": "127.0.0.1",\n'
    printf '      "port": %s,\n' "$_ob_xray_port"
    printf '      "protocol": "socks",\n'
    printf '      "settings": {\n'
    printf '        "auth": "noauth",\n'
    printf '        "udp": true\n'
    printf '      }\n'
    printf '    }'
  done
  printf '\n  ],\n'
  printf '  "outbounds": [\n'
  _x_first=1
  for _xt in $xray_bridge_targets; do
    load_xray_target_vars "$_xt"
    _esc_xt="$(printf '%s' "$_ob_tag" | json_escape)"
    _esc_server="$(printf '%s' "$_ob_server" | json_escape)"
    _esc_uuid="$(printf '%s' "$_ob_uuid" | json_escape)"
    _esc_enc="$(printf '%s' "$_ob_encryption" | json_escape)"
    _esc_flow="$(printf '%s' "$_ob_flow" | json_escape)"
    _esc_sec="$(printf '%s' "$_ob_security" | json_escape)"
    _esc_sni="$(printf '%s' "$_ob_sni" | json_escape)"
    _esc_fp="$(printf '%s' "$_ob_fp" | json_escape)"
    _esc_pbk="$(printf '%s' "$_ob_pbk" | json_escape)"
    _esc_sid="$(printf '%s' "$_ob_sid" | json_escape)"
    _x_path="${_ob_path:-/}"
    _esc_path="$(printf '%s' "$_x_path" | json_escape)"
    _esc_host="$(printf '%s' "$_ob_host" | json_escape)"
    _esc_mode="$(printf '%s' "$_ob_xhttp_mode" | json_escape)"
    if [ "$_x_first" = "1" ]; then
      _x_first=0
    else
      printf ',\n'
    fi
    printf '    {\n'
    printf '      "tag": "xray-out-%s",\n' "$_esc_xt"
    printf '      "protocol": "vless",\n'
    printf '      "settings": {\n'
    printf '        "vnext": [\n'
    printf '          {\n'
    printf '            "address": "%s",\n' "$_esc_server"
    printf '            "port": %s,\n' "$_ob_port"
    printf '            "users": [\n'
    printf '              {\n'
    printf '                "id": "%s",\n' "$_esc_uuid"
    printf '                "encryption": "%s",\n' "$_esc_enc"
    printf '                "flow": "%s"\n' "$_esc_flow"
    printf '              }\n'
    printf '            ]\n'
    printf '          }\n'
    printf '        ]\n'
    printf '      },\n'
    printf '      "streamSettings": {\n'
    printf '        "network": "xhttp",\n'
    printf '        "security": "%s",\n' "$_esc_sec"
    if [ "$_ob_security" = "reality" ]; then
      _x_rfp="${_ob_fp:-chrome}"
      _esc_rfp="$(printf '%s' "$_x_rfp" | json_escape)"
      printf '        "realitySettings": {\n'
      printf '          "serverName": "%s",\n' "$_esc_sni"
      printf '          "fingerprint": "%s",\n' "$_esc_rfp"
      printf '          "publicKey": "%s",\n' "$_esc_pbk"
      printf '          "shortId": "%s"\n' "$_esc_sid"
      printf '        },\n'
    elif [ "$_ob_security" = "tls" ]; then
      printf '        "tlsSettings": {\n'
      printf '          "allowInsecure": %s' "$(bool_json "$_ob_insecure")"
      if [ -n "$_ob_sni" ]; then
        printf ',\n          "serverName": "%s"' "$_esc_sni"
      fi
      if [ -n "$_ob_fp" ]; then
        printf ',\n          "fingerprint": "%s"' "$_esc_fp"
      fi
      printf '\n        },\n'
    fi
    printf '        "xhttpSettings": {\n'
    printf '          "path": "%s",\n' "$_esc_path"
    printf '          "host": "%s",\n' "$_esc_host"
    printf '          "mode": "%s"' "$_esc_mode"
    if [ -n "$_ob_xhttp_extra" ]; then
      printf ',\n          "extra": %s' "$_ob_xhttp_extra"
    fi
    printf '\n        }\n'
    printf '      }\n'
    printf '    }'
  done
  printf '\n  ],\n'
  printf '  "routing": {\n'
  printf '    "domainStrategy": "AsIs",\n'
  printf '    "rules": [\n'
  _x_first=1
  for _xt in $xray_bridge_targets; do
    _esc_xt="$(printf '%s' "$_xt" | json_escape)"
    if [ "$_x_first" = "1" ]; then
      _x_first=0
    else
      printf ',\n'
    fi
    printf '      {\n'
    printf '        "type": "field",\n'
    printf '        "inboundTag": ["xray-in-%s"],\n' "$_esc_xt"
    printf '        "outboundTag": "xray-out-%s"\n' "$_esc_xt"
    printf '      }'
  done
  printf '\n    ]\n'
  printf '  }\n'
  printf '}\n'
}

generate_config() {
  load_config || return 1
  validate_config || return 1
  load_dedup_config || return 1
  [ -z "$dedup_lanes" ] || validate_dedup_config || return 1
  mkdir -p "$work_dir" || return 1
  lan_domain_match="$(write_lan_domain_match)" || return 1

  xray_config_file="${xray_config_file:-$work_dir/xray.json}"
  xray_next_file="${xray_next_file:-${xray_config_file%.json}.next.json}"
  xray_backup_file="${xray_backup_file:-$xray_config_file.bak}"
  allocate_xray_bridge_ports || return 1

  esc_socks_listen="$(printf '%s' "$socks_listen" | json_escape)"
  esc_http_listen="$(printf '%s' "$http_listen" | json_escape)"
  esc_transparent_listen="$(printf '%s' "$transparent_listen" | json_escape)"
  direct_runtime_rule_set="$(rule_set_runtime_path "$rules_direct_rule_set")"
  proxy_runtime_rule_set="$(rule_set_runtime_path "$rules_proxy_rule_set")"
  direct_rule_set_format="$(rule_set_runtime_format "$rules_direct_rule_set")"
  proxy_rule_set_format="$(rule_set_runtime_format "$rules_proxy_rule_set")"
  esc_direct_runtime_rule_set="$(printf '%s' "$direct_runtime_rule_set" | json_escape)"
  esc_proxy_runtime_rule_set="$(printf '%s' "$proxy_runtime_rule_set" | json_escape)"

  {
    cat <<EOF
{
  "log": {
    "level": "$log_level",
    "timestamp": true
  },
  "dns": {
    "servers": [
EOF
    write_dns_servers
    cat <<EOF
    ],
    "rules": [
EOF
    write_dns_rules
    cat <<EOF
    ],
    "final": "$dns_final",
    "strategy": "$dns_strategy",
    "independent_cache": true,
    "reverse_mapping": true
  },
  "inbounds": [
EOF
    write_inbounds
    cat <<EOF
  ],
  "outbounds": [
EOF
    _ob_tag="anytls-out"
    _ob_type="${node_type:-anytls}"
    _ob_server="$node_server"
    _ob_port="$node_port"
    _ob_password="${node_password:-}"
    _ob_sni="${node_sni:-}"
    _ob_insecure="${node_insecure:-1}"
    _ob_uuid="${node_uuid:-}"
    _ob_encryption="${node_encryption:-none}"
    _ob_security="${node_security:-tls}"
    _ob_fp="${node_fp:-}"
    _ob_pbk="${node_pbk:-}"
    _ob_sid="${node_sid:-}"
    _ob_flow="${node_flow:-}"
    _ob_transport="${node_transport:-tcp}"
    _ob_path="${node_path:-}"
    _ob_host="${node_host:-}"
    _ob_service_name="${node_service_name:-}"
    _ob_xhttp_mode="${node_xhttp_mode:-auto}"
    _ob_xhttp_extra="${node_xhttp_extra:-}"
    _ob_xray_port="${main_xray_port:-}"
    write_node_outbound
    for aux_id in $(aux_route_ids); do
      aux_key="$(aux_var_key "$aux_id")"
      _ob_tag="$(aux_outbound_tag "$aux_id")"
      eval "_ob_type=\${aux_type_$aux_key:-anytls}"
      eval "_ob_server=\${aux_server_$aux_key:-}"
      eval "_ob_port=\${aux_port_$aux_key:-443}"
      eval "_ob_password=\${aux_password_$aux_key:-}"
      eval "_ob_sni=\${aux_sni_$aux_key:-}"
      eval "_ob_insecure=\${aux_insecure_$aux_key:-1}"
      eval "_ob_uuid=\${aux_uuid_$aux_key:-}"
      eval "_ob_encryption=\${aux_encryption_$aux_key:-none}"
      eval "_ob_security=\${aux_security_$aux_key:-tls}"
      eval "_ob_fp=\${aux_fp_$aux_key:-}"
      eval "_ob_pbk=\${aux_pbk_$aux_key:-}"
      eval "_ob_sid=\${aux_sid_$aux_key:-}"
      eval "_ob_flow=\${aux_flow_$aux_key:-}"
      eval "_ob_transport=\${aux_transport_$aux_key:-tcp}"
      eval "_ob_path=\${aux_path_$aux_key:-}"
      eval "_ob_host=\${aux_host_$aux_key:-}"
      eval "_ob_service_name=\${aux_service_name_$aux_key:-}"
      eval "_ob_xhttp_mode=\${aux_xhttp_mode_$aux_key:-auto}"
      eval "_ob_xhttp_extra=\${aux_xhttp_extra_$aux_key:-}"
      eval "_ob_xray_port=\${aux_xray_port_$aux_key:-}"
      printf ',\n'
      write_node_outbound
    done
    write_dedup_outbounds
    cat <<EOF
,
    { "type": "direct", "tag": "direct" },
    { "type": "block", "tag": "block" }
  ],
  "route": {
    "default_domain_resolver": "direct-dns",
    "rule_set": [
EOF
    write_rule_sets
    cat <<EOF
    ],
    "rules": [
EOF
    write_route_rules
    cat <<EOF
    ],
    "final": "$rules_default_outbound"
  }
}
EOF
  } >"$next_file" || {
    rm -f "$next_file" "$xray_next_file"
    return 1
  }

  if [ "$xray_bridge_count" -gt 0 ]; then
    write_xray_config >"$xray_next_file" || {
      rm -f "$next_file" "$xray_next_file"
      return 1
    }
  else
    rm -f "$xray_next_file"
  fi
  echo "$next_file"
}

check_next() {
  [ -x "$singbox_bin" ] || {
    echo "sing-box not found: $singbox_bin" >&2
    return 1
  }
  "$singbox_bin" check -c "$next_file" || return 1
  _cn_xray_next="${xray_next_file:-$work_dir/xray.next.json}"
  if [ "${xray_required:-0}" = "1" ] || [ -f "$_cn_xray_next" ]; then
    _cn_xray_bin="${XRAY_BIN:-${xray_bin:-/usr/bin/xray}}"
    [ -x "$_cn_xray_bin" ] || {
      echo "xray not found: $_cn_xray_bin" >&2
      return 1
    }
    [ -f "$_cn_xray_next" ] || {
      echo "xray next config missing: $_cn_xray_next" >&2
      return 1
    }
    "$_cn_xray_bin" run -test -config "$_cn_xray_next" >/dev/null || return 1
  fi
}

apply_config() {
  load_config || return 1
  generated="$(generate_config)" || return 1
  next_file="$generated"
  xray_config_file="${xray_config_file:-$work_dir/xray.json}"
  xray_next_file="${xray_next_file:-${xray_config_file%.json}.next.json}"
  xray_backup_file="${xray_backup_file:-$xray_config_file.bak}"
  check_next || {
    rm -f "$next_file" "$xray_next_file"
    return 1
  }

  xray_changed=0
  if [ "${xray_required:-0}" = "1" ] && [ -f "$xray_next_file" ]; then
    if [ -f "$xray_config_file" ] && cmp -s "$xray_next_file" "$xray_config_file"; then
      rm -f "$xray_next_file"
    else
      if [ "$backup_on_apply" = "1" ] && [ -f "$xray_config_file" ]; then
        cp -a "$xray_config_file" "$xray_backup_file" || {
          rm -f "$next_file" "$xray_next_file"
          return 1
        }
      fi
      mv "$xray_next_file" "$xray_config_file" || {
        rm -f "$next_file" "$xray_next_file"
        return 1
      }
      xray_changed=1
    fi
  else
    rm -f "$xray_next_file"
    if [ -f "$xray_config_file" ]; then
      rm -f "$xray_config_file"
      xray_changed=1
    fi
  fi

  if [ -f "$config_file" ] && cmp -s "$next_file" "$config_file"; then
    rm -f "$next_file"
    if [ "$xray_changed" = "1" ]; then
      echo "config applied: $xray_config_file"
    else
      echo "config unchanged: $config_file"
    fi
    return 0
  fi
  if [ "$backup_on_apply" = "1" ] && [ -f "$config_file" ]; then
    cp -a "$config_file" "$backup_file" || {
      rm -f "$next_file"
      return 1
    }
  fi
  mv "$next_file" "$config_file" || return 1
  echo "config applied: $config_file"
}

restore_backup_config() {
  load_config || return 1
  [ -f "$backup_file" ] || {
    echo "no backup config found: $backup_file" >&2
    return 1
  }
  [ -x "$singbox_bin" ] || {
    echo "sing-box not found: $singbox_bin" >&2
    return 1
  }
  "$singbox_bin" check -c "$backup_file" || return 1
  if [ -f "$config_file" ]; then
    cp -a "$config_file" "$config_file.rollback_from" || return 1
  fi
  cp -a "$backup_file" "$config_file" || return 1
  echo "rolled back config: $backup_file -> $config_file"
}

rollback_config() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  restore_backup_config || return 1
  if pgrep -af "sing-box run -c" 2>/dev/null | grep -F -- "$config_file" >/dev/null 2>&1; then
    STARGATE_CONFIG_READY=1 "$init_script" restart || return 1
    echo "service restarted with backup config"
  else
    echo "service is not running; backup config restored"
  fi
}

# Brief liveness verification after procd async start/restart: if sing-box
# exits immediately (port conflict, runtime error), trigger rollback instead
# of reporting success and leaving traffic blackholed.
verify_service_alive() {
  [ "${STARGATE_SKIP_LIVENESS_CHECK:-0}" != "1" ] || return 0
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  delay="${STARGATE_LIVENESS_DELAY:-1}"
  case "$delay" in ''|*[!0-9]*) delay=1 ;; esac
  if [ "$delay" -gt 0 ]; then
    sleep "$delay"
  fi
  if ! "$init_script" status >/dev/null 2>&1; then
    return 1
  fi
  if [ "$init_script" = "/etc/init.d/stargate" ] && [ -f /etc/rc.common ] && command -v pgrep >/dev/null 2>&1; then
    if pgrep -af "sing-box run -c" 2>/dev/null | grep -F -- "$config_file" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
    "$init_script" status >/dev/null 2>&1 &&
      pgrep -af "sing-box run -c" 2>/dev/null | grep -F -- "$config_file" >/dev/null 2>&1 || return 1
  fi
  return 0
}

restart_service_with_rollback() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  restart_output=""
  if "$init_script" status >/dev/null 2>&1; then
    if restart_output="$(STARGATE_CONFIG_READY=1 "$init_script" restart 2>&1)" && verify_service_alive; then
      [ -z "$restart_output" ] || printf '%s\n' "$restart_output"
      echo "service restarted"
      return 0
    fi
  else
    "$init_script" stop >/dev/null 2>&1 || true
    if STARGATE_CONFIG_READY=1 "$init_script" start && verify_service_alive; then
      echo "service started"
      return 0
    fi
  fi

  if [ -n "${restart_output:-}" ]; then
    printf '%s\n' "$restart_output" >&2
  fi

  echo "service restart failed; trying rollback" >&2
  restore_backup_config || return 1
  if "$init_script" status >/dev/null 2>&1; then
    if STARGATE_CONFIG_READY=1 "$init_script" restart && verify_service_alive; then
      echo "service restart failed; rolled back to previous config" >&2
      return 1
    fi
  else
    "$init_script" stop >/dev/null 2>&1 || true
    if STARGATE_CONFIG_READY=1 "$init_script" start && verify_service_alive; then
      echo "service start failed; rolled back to previous config" >&2
      return 1
    fi
  fi

  echo "service restart still failed after rollback" >&2
  return 1
}
