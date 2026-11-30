# shellcheck shell=sh
maintenance_install_file() {
  src="$1"
  dst="$2"
  mode="$3"
  dst_dir="$(dirname "$dst")"
  mkdir -p "$dst_dir" || return 1
  dst_tmp="$dst.tmp.$$"
  (umask 077 && cp "$src" "$dst_tmp") || {
    rm -f "$dst_tmp"
    return 1
  }
  chmod "$mode" "$dst_tmp" || {
    rm -f "$dst_tmp"
    return 1
  }
  mv -f "$dst_tmp" "$dst" || {
    rm -f "$dst_tmp"
    return 1
  }
}

backup_create() {
  load_config || return 1
  output="${1:-}"
  [ -n "$output" ] || output="$tmp_prefix-backup-$(date +%Y%m%d-%H%M%S).tar.gz"
  tmp_dir="$(mktemp -d "$tmp_prefix-backup.XXXXXX")"
  trap 'rm -rf "$tmp_dir"' EXIT INT TERM
  chmod 0700 "$tmp_dir" 2>/dev/null || true

  mkdir -p "$tmp_dir/etc/config" "$tmp_dir/etc/stargate" "$tmp_dir/usr/share/stargate/rules"
  [ -f /etc/config/stargate ] && maintenance_install_file /etc/config/stargate "$tmp_dir/etc/config/stargate" 0600
  if [ -d "$work_dir" ]; then
    find "$work_dir" -maxdepth 1 -type f \( -name '*.json' -o -name '*.env' -o -name 'env' \) | while IFS= read -r wf; do
      [ -n "$wf" ] || continue
      maintenance_install_file "$wf" "$tmp_dir/etc/stargate/$(basename "$wf")" 0600 || exit 1
    done || return 1
  fi
  {
    printf '%s\n' "$rules_direct_rule_set" "$rules_proxy_rule_set"
    [ -z "$rules_geoip_direct_rule_set" ] || printf '%s\n' "$rules_geoip_direct_rule_set"
    printf '%s\n' "$rules_geoip_proxy_rule_sets" | tr ', \t' '\n\n\n'
  } | while IFS= read -r file; do
    [ -n "$file" ] || continue
    if [ -f "$file" ]; then
      maintenance_install_file "$file" "$tmp_dir/usr/share/stargate/rules/$(basename "$file")" 0644 || exit 1
    fi
    runtime_file="$(rule_set_runtime_path "$file")"
    if [ "$runtime_file" != "$file" ] && [ -f "$runtime_file" ]; then
      maintenance_install_file "$runtime_file" "$tmp_dir/usr/share/stargate/rules/$(basename "$runtime_file")" 0644 || exit 1
    fi
  done || return 1
  {
    echo "name=stargate"
    echo "created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "version=1"
  } >"$tmp_dir/manifest"
  (umask 077 && tar -C "$tmp_dir" -czf "$output" manifest etc usr) || return 1
  chmod 0600 "$output" 2>/dev/null || true
  echo "$output"
}

validate_restored_uci_paths() {
  uci_dir="$1"
  restored_singbox="$(uci -q -c "$uci_dir" get stargate.global.singbox_bin 2>/dev/null || printf '/usr/bin/sing-box')"
  case "$restored_singbox" in
    /usr/bin/sing-box|/usr/sbin/sing-box|/usr/local/bin/sing-box|/usr/local/sbin/sing-box|/opt/bin/sing-box) ;;
    *)
      echo "invalid backup: disallowed global.singbox_bin path: $restored_singbox" >&2
      return 1
      ;;
  esac

  restored_work_dir="$(uci -q -c "$uci_dir" get stargate.global.work_dir 2>/dev/null || printf '/etc/stargate')"
  case "$restored_work_dir" in
    /etc/stargate|/etc/stargate/*)
      case "$restored_work_dir" in
        *..*|*[!A-Za-z0-9/_.-]*)
          echo "invalid backup: disallowed global.work_dir path: $restored_work_dir" >&2
          return 1
          ;;
      esac
      ;;
    *)
      echo "invalid backup: global.work_dir must be under /etc/stargate: $restored_work_dir" >&2
      return 1
      ;;
  esac

  restored_config="$(uci -q -c "$uci_dir" get stargate.global.config_file 2>/dev/null || printf '/etc/stargate/config.json')"
  case "$restored_config" in
    /etc/stargate/*)
      case "$restored_config" in
        *..*|*[!A-Za-z0-9/_.-]*)
          echo "invalid backup: disallowed global.config_file path: $restored_config" >&2
          return 1
          ;;
      esac
      ;;
    *)
      echo "invalid backup: global.config_file must be under /etc/stargate: $restored_config" >&2
      return 1
      ;;
  esac
}

backup_restore() {
  archive="${1:-}"
  [ -f "$archive" ] || {
    echo "backup archive missing: $archive" >&2
    return 1
  }
  tmp_dir="$(mktemp -d "$tmp_prefix-restore.XXXXXX")"
  trap 'rm -rf "$tmp_dir"' EXIT INT TERM
  chmod 0700 "$tmp_dir" 2>/dev/null || true

  # Inspect both member paths and member types BEFORE extracting anything,
  # blocking Tar Slip symlinks, hardlinks, device nodes and FIFOs.
  archive_list="$(tar -tzf "$archive" 2>/dev/null)" || {
    echo "invalid backup: cannot list archive" >&2
    return 1
  }
  archive_verbose="$(tar -tvzf "$archive" 2>/dev/null)" || {
    echo "invalid backup: cannot inspect archive entries" >&2
    return 1
  }
  list_lines="$(printf '%s\n' "$archive_list" | awk 'NF { c++ } END { printf "%d", c + 0 }')"
  verbose_lines="$(printf '%s\n' "$archive_verbose" | awk 'NF { c++ } END { printf "%d", c + 0 }')"
  [ "$list_lines" -gt 0 ] && [ "$list_lines" = "$verbose_lines" ] || {
    echo "invalid backup: malformed archive entry table" >&2
    return 1
  }
  unsafe_type="$(printf '%s\n' "$archive_verbose" | awk '
    NF == 0 { next }
    substr($0, 1, 1) !~ /^[-d]$/ { print $0; exit }
    / -> / || / link to / { print $0; exit }
  ')"
  [ -z "$unsafe_type" ] || {
    echo "invalid backup: unsupported member type (links/devices forbidden): $unsafe_type" >&2
    return 1
  }
  unsafe_path="$(printf '%s\n' "$archive_list" | awk '
    {
      path = $0
      sub(/\/$/, "", path)
      if (path == "") next
      if (path ~ /^\// || path ~ /(^|\/)\.\.(\/|$)/) { print $0; exit }
      if (path == "manifest" ||
          path == "etc" || path == "etc/config" || path == "etc/config/stargate" ||
          path == "etc/stargate" || path ~ /^etc\/stargate\/[^\/]+$/ ||
          path == "usr" || path == "usr/share" || path == "usr/share/stargate" ||
          path == "usr/share/stargate/rules" || path ~ /^usr\/share\/stargate\/rules\/[^\/]+$/) next
      print $0
      exit
    }
  ')"
  [ -z "$unsafe_path" ] || {
    echo "invalid backup path: $unsafe_path" >&2
    return 1
  }

  extract_dir="$tmp_dir/extract"
  mkdir -p "$extract_dir"
  (umask 077 && tar -C "$extract_dir" -xzf "$archive") || {
    echo "invalid backup: extraction failed" >&2
    return 1
  }

  [ -f "$extract_dir/manifest" ] && [ ! -L "$extract_dir/manifest" ] || {
    echo "invalid backup: missing manifest" >&2
    return 1
  }
  grep -qx 'name=stargate' "$extract_dir/manifest" && grep -qx 'version=1' "$extract_dir/manifest" || {
    echo "invalid backup: unsupported manifest" >&2
    return 1
  }
  [ -f "$extract_dir/etc/config/stargate" ] && [ ! -L "$extract_dir/etc/config/stargate" ] || {
    echo "invalid backup: missing etc/config/stargate" >&2
    return 1
  }
  if find "$extract_dir" ! -type f ! -type d | grep -q .; then
    echo "invalid backup: only regular files and directories are allowed" >&2
    return 1
  fi
  uci -q -c "$extract_dir/etc/config" show stargate >/dev/null 2>&1 || {
    echo "invalid backup: malformed UCI configuration" >&2
    return 1
  }
  validate_restored_uci_paths "$extract_dir/etc/config" || return 1

  target_uci="${STARGATE_RESTORE_UCI_FILE:-/etc/config/stargate}"
  target_work="${STARGATE_RESTORE_WORK_DIR:-/etc/stargate}"
  target_rules="${STARGATE_RESTORE_RULES_DIR:-/usr/share/stargate/rules}"
  apply_cmd="${STARGATE_APPLY_CMD:-$0}"

  mkdir -p "$(dirname "$target_uci")" "$target_work" "$target_rules" || return 1

  # Snapshot current files so a failed apply-runtime can roll back cleanly.
  snap_dir="$tmp_dir/pre-restore"
  mkdir -p "$snap_dir/etc/config" "$snap_dir/etc/stargate" "$snap_dir/usr/share/stargate/rules"
  had_uci=0
  if [ -f "$target_uci" ]; then
    had_uci=1
    maintenance_install_file "$target_uci" "$snap_dir/etc/config/stargate" 0600 || return 1
    maintenance_install_file "$target_uci" "$target_uci.restore_from" 0600 || return 1
  fi
  if [ -d "$target_work" ]; then
    find "$target_work" -maxdepth 1 -type f \( -name '*.json' -o -name '*.env' -o -name 'env' \) | while IFS= read -r f; do
      [ -n "$f" ] || continue
      maintenance_install_file "$f" "$snap_dir/etc/stargate/$(basename "$f")" 0600 || exit 1
    done || return 1
  fi
  if [ -d "$target_rules" ]; then
    find "$target_rules" -maxdepth 1 -type f \( -name '*.json' -o -name '*.srs' \) | while IFS= read -r f; do
      [ -n "$f" ] || continue
      maintenance_install_file "$f" "$snap_dir/usr/share/stargate/rules/$(basename "$f")" 0644 || exit 1
    done || return 1
  fi

  rollback_restored_files() {
    if [ "$had_uci" = "1" ] && [ -f "$snap_dir/etc/config/stargate" ]; then
      maintenance_install_file "$snap_dir/etc/config/stargate" "$target_uci" 0600 || true
    elif [ "$had_uci" = "0" ]; then
      rm -f "$target_uci" || true
    fi
    find "$target_work" -maxdepth 1 -type f \( -name '*.json' -o -name '*.env' -o -name 'env' \) -exec rm -f {} \; 2>/dev/null || true
    find "$snap_dir/etc/stargate" -maxdepth 1 -type f | while IFS= read -r f; do
      [ -n "$f" ] || continue
      maintenance_install_file "$f" "$target_work/$(basename "$f")" 0600 || true
    done
    find "$target_rules" -maxdepth 1 -type f \( -name '*.json' -o -name '*.srs' \) -exec rm -f {} \; 2>/dev/null || true
    find "$snap_dir/usr/share/stargate/rules" -maxdepth 1 -type f | while IFS= read -r f; do
      [ -n "$f" ] || continue
      maintenance_install_file "$f" "$target_rules/$(basename "$f")" 0644 || true
    done
    uci_commit || true
  }

  maintenance_install_file "$extract_dir/etc/config/stargate" "$target_uci" 0600 || {
    rollback_restored_files
    return 1
  }
  if [ -d "$extract_dir/etc/stargate" ]; then
    find "$extract_dir/etc/stargate" -maxdepth 1 -type f \( -name '*.json' -o -name '*.env' -o -name 'env' \) | while IFS= read -r f; do
      [ -n "$f" ] || continue
      maintenance_install_file "$f" "$target_work/$(basename "$f")" 0600 || exit 1
    done || {
      rollback_restored_files
      return 1
    }
  fi
  if [ -d "$extract_dir/usr/share/stargate/rules" ]; then
    find "$extract_dir/usr/share/stargate/rules" -maxdepth 1 -type f \( -name '*.json' -o -name '*.srs' \) | while IFS= read -r f; do
      [ -n "$f" ] || continue
      maintenance_install_file "$f" "$target_rules/$(basename "$f")" 0644 || exit 1
    done || {
      rollback_restored_files
      return 1
    }
  fi
  uci_commit || true
  echo "backup files restored"
  if "$apply_cmd" apply-runtime; then
    echo "backup restored and runtime synchronized"
  else
    rc=$?
    echo "backup runtime sync failed; rolling back to previous state" >&2
    rollback_restored_files
    "$apply_cmd" apply-runtime >/dev/null 2>&1 || true
    return "$rc"
  fi
}

reset_defaults() {
  backup_create "$tmp_prefix-before-reset-$(date +%Y%m%d-%H%M%S).tar.gz" >/dev/null || true
  if [ -x /etc/init.d/stargate-dedup ]; then
    /etc/init.d/stargate-dedup stop >/dev/null 2>&1 || true
    /etc/init.d/stargate-dedup disable >/dev/null 2>&1 || true
  fi
  if [ -x /etc/init.d/stargate-xray ]; then
    /etc/init.d/stargate-xray stop >/dev/null 2>&1 || true
    /etc/init.d/stargate-xray disable >/dev/null 2>&1 || true
  fi
  if [ -x /etc/init.d/stargate ]; then
    /etc/init.d/stargate stop >/dev/null 2>&1 || true
    /etc/init.d/stargate disable >/dev/null 2>&1 || true
  fi
  firewall_clean >/dev/null 2>&1 || true
  (umask 077 && cat > /etc/config/stargate <<'EOF'
config global 'global'
	option enabled '0'
	option log_level 'warn'
	option singbox_bin '/usr/bin/sing-box'
	option config_file '/etc/stargate/config.json'
	option work_dir '/etc/stargate'
	option auto_start '0'

config inbound 'inbound'
	option netbird_proxy '1'
	option netbird_interface 'wt0'
	option socks_listen '127.0.0.1'
	option socks_port '10808'
	option http_listen '127.0.0.1'
	option http_port '10809'
	option transparent_proxy '0'
	option transparent_mode 'redirect'
	option transparent_listen '0.0.0.0'
	option transparent_port '12345'

config node 'node'
	option type 'anytls'
	option label 'primary'
	option server ''
	option server_port '443'
	option password ''
	option sni ''
	option insecure '1'

config dns 'dns'
	option mode 'tcp_doh'
	option strategy 'prefer_ipv4'
	option local_preset 'alidns_tcp'
	option local_server '223.5.5.5'
	option local_type 'tcp'
	option local_path '/dns-query'
	option remote_preset 'google_doh'
	option remote_server 'dns.google'
	option remote_type 'https'
	option remote_path '/dns-query'
	option remote_detour 'anytls-out'
	option hijack_dns '1'
	option hijack_port '1053'

config rules 'rules'
	option mode 'blacklist'
	option source 'loyalsoldier'
	option source_base_url 'https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release'
	option geoip_base_url 'https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip'
	option direct_rule_set '/usr/share/stargate/rules/direct.json'
	option proxy_rule_set '/usr/share/stargate/rules/proxy.json'
	option geoip_direct_rule_set '/usr/share/stargate/rules/geoip-cn.srs'
	option geoip_proxy_rule_sets '/usr/share/stargate/rules/geoip-google.srs /usr/share/stargate/rules/geoip-facebook.srs /usr/share/stargate/rules/geoip-twitter.srs /usr/share/stargate/rules/geoip-telegram.srs'
	option geoip_proxy_extra_cidrs '104.244.43.0/24 175.41.128.0/18'
	option block_quic '1'
	option block_stun '1'
	option private_direct '1'
	option custom_direct_domains ''
	option custom_proxy_domains ''
	option custom_direct_ips ''
	option custom_proxy_ips ''

config dedup 'dedup'
	option enabled '0'
	option devices ''

config safety 'safety'
	option backup_on_apply '1'
	option allow_proxy_conflict '0'
	option lan_ipv6_policy 'keep'
EOF
  )
  chmod 0600 /etc/config/stargate 2>/dev/null || true
  rm -f /etc/stargate/config.json.next /etc/stargate/xray.json /etc/stargate/xray.next.json /etc/stargate/xray.json.next
  uci_commit || true
  echo "default Stargate config restored; service stopped"
}

singbox_maintenance_unlock() {
  [ -n "${maintenance_lock:-}" ] || return 0
  rm -f "$maintenance_lock/pid" 2>/dev/null || true
  rmdir "$maintenance_lock" 2>/dev/null || true
}

singbox_maintenance_lock() {
  maintenance_lock=/var/lock/stargate-remote-install
  mkdir -p /var/lock
  if ! mkdir "$maintenance_lock" 2>/dev/null; then
    lock_pid="$(cat "$maintenance_lock/pid" 2>/dev/null || true)"
    stale=0
    case "$lock_pid" in
      ''|*[!0-9]*)
        # External installer locks may not write a pid file; only reclaim if
        # older than 30 minutes so active remote-access installs are respected.
        if [ ! -e "$maintenance_lock/pid" ] &&
           [ -n "$(find "$maintenance_lock" -maxdepth 0 -mmin +30 2>/dev/null || true)" ]; then
          stale=1
        fi
        ;;
      *)
        if ! kill -0 "$lock_pid" 2>/dev/null; then
          stale=1
        fi
        ;;
    esac
    if [ "$stale" = "1" ]; then
      rm -f "$maintenance_lock/pid" 2>/dev/null || true
      rmdir "$maintenance_lock" 2>/dev/null || true
    fi
    mkdir "$maintenance_lock" 2>/dev/null || {
      echo "another sing-box or remote-access maintenance operation is active" >&2
      exit 1
    }
  fi
  printf '%s\n' "$$" >"$maintenance_lock/pid"
  trap 'singbox_maintenance_unlock' EXIT
  trap 'exit 1' HUP INT TERM
}

singbox_check_remote_config() {
  [ ! -f /etc/stargate-remote/transport.json ] ||
    "$next_bin" check -c /etc/stargate-remote/transport.json >/dev/null 2>&1
}

singbox_managed_state() {
  was_running=0
  /etc/init.d/stargate status >/dev/null 2>&1 && was_running=1
  remote_was_running=0
  if [ -x /etc/init.d/stargate-remote ] && /etc/init.d/stargate-remote running >/dev/null 2>&1; then
    remote_was_running=1
  fi
}

singbox_restart_managed() {
  if [ "$was_running" = 1 ]; then
    STARGATE_CONFIG_READY=1 /etc/init.d/stargate restart || return 1
  fi
  if [ "$remote_was_running" = 1 ]; then
    /etc/init.d/stargate-remote restart || return 1
    remote_ready=0
    for remote_attempt in 1 2 3 4 5; do
      remote_state=$(ubus call service list '{"name":"stargate-remote"}') || return 1
      remote_ready=1
      for remote_instance in transport frpc sync; do
        remote_running=$(printf '%s\n' "$remote_state" | jsonfilter -e "@[\"stargate-remote\"].instances.$remote_instance.running") || return 1
        [ "$remote_running" = true ] || remote_ready=0
      done
      [ "$remote_ready" = 0 ] || break
      sleep 1
    done
    [ "$remote_ready" = 1 ] || return 1
  fi
}

singbox_upgrade() {
  upload="${1:-}"
  [ -f "$upload" ] || {
    echo "uploaded sing-box binary missing: $upload" >&2
    exit 1
  }
  load_config
  singbox_maintenance_lock
  install_dir="$(dirname "$singbox_bin")"
  backup_dir="/usr/share/stargate/backup"
  backup_bin="$backup_dir/sing-box.bak.gz"
  next_bin="$singbox_bin.next"
  cleanup_upgrade_files() {
    rm -f "$next_bin" "$backup_bin.next"
  }
  finish_upgrade() {
    cleanup_upgrade_files
    singbox_maintenance_unlock
  }

  trap finish_upgrade EXIT
  trap 'exit 1' HUP INT TERM

  mkdir -p "$install_dir" "$backup_dir"
  cleanup_upgrade_files
  upload_bytes="$(wc -c <"$upload" | tr -d ' \t\n')"
  available_kb="$(df -k "$install_dir" | awk '
    NR > 1 {
      for (i = 2; i <= NF; i++) {
        if ($i ~ /^[0-9]+%$/ && $(i - 1) ~ /^[0-9]+$/) {
          avail = $(i - 1)
        }
      }
    }
    END { if (avail != "") print avail }
  ')"
  if ! awk -v avail_kb="${available_kb:-0}" -v upload_b="${upload_bytes:-0}" \
       'BEGIN { exit (avail_kb > 0 && (avail_kb * 1024) >= (upload_b + 16777216)) ? 0 : 1 }'; then
    echo "not enough flash space for atomic sing-box upgrade" >&2
    exit 1
  fi

  cp -f "$upload" "$next_bin" || {
    cleanup_upgrade_files
    echo "failed to stage uploaded sing-box" >&2
    exit 1
  }
  chmod 0755 "$next_bin"
  "$next_bin" version >/dev/null 2>&1 || {
    cleanup_upgrade_files
    echo "uploaded file is not a runnable sing-box binary" >&2
    exit 1
  }
  if [ -f "$config_file" ]; then
    "$next_bin" check -c "$config_file" >/dev/null 2>&1 || {
      cleanup_upgrade_files
      echo "uploaded sing-box cannot load the current Stargate config" >&2
      exit 1
    }
  fi
  singbox_check_remote_config || {
    echo "uploaded sing-box cannot load the remote-access config" >&2
    exit 1
  }

  singbox_managed_state
  had_previous=0
  if [ -x "$singbox_bin" ]; then
    gzip -c "$singbox_bin" >"$backup_bin.next" && mv "$backup_bin.next" "$backup_bin" || {
      cleanup_upgrade_files
      echo "failed to store compressed sing-box backup" >&2
      exit 1
    }
    had_previous=1
  fi
  mv "$next_bin" "$singbox_bin"
  if ! singbox_restart_managed; then
    if [ "$had_previous" = "1" ] && [ -s "$backup_bin" ]; then
      if gzip -dc "$backup_bin" >"$next_bin" && chmod 0755 "$next_bin" && "$next_bin" version >/dev/null 2>&1; then
        mv -f "$next_bin" "$singbox_bin"
        singbox_restart_managed >/dev/null 2>&1 || true
      else
        rm -f "$next_bin"
        echo "failed to decompress previous sing-box backup; keeping current binary" >&2
      fi
    else
      rm -f "$singbox_bin"
    fi
    cleanup_upgrade_files
    echo "sing-box restart failed; restored previous binary" >&2
    exit 1
  fi
  cleanup_upgrade_files
  singbox_maintenance_unlock
  trap - EXIT HUP INT TERM
  "$singbox_bin" version | head -n 1
  echo "sing-box upgraded: $singbox_bin"
}

singbox_rollback() {
  load_config
  singbox_maintenance_lock
  trap 'singbox_maintenance_unlock' EXIT
  trap 'exit 1' HUP INT TERM
  backup_bin="/usr/share/stargate/backup/sing-box.bak.gz"
  [ -s "$backup_bin" ] || {
    echo "sing-box backup not found: $backup_bin" >&2
    exit 1
  }
  gzip -t "$backup_bin" >/dev/null 2>&1 || {
    echo "sing-box backup is corrupt: $backup_bin" >&2
    exit 1
  }
  singbox_managed_state
  current_backup="$tmp_prefix-sing-box.rollback-from.gz"
  next_bin="$singbox_bin.next"
  cleanup_rollback_files() {
    rm -f "$current_backup" "$next_bin"
  }
  finish_rollback() {
    cleanup_rollback_files
    singbox_maintenance_unlock
  }
  cleanup_rollback_files
  trap finish_rollback EXIT
  [ ! -x "$singbox_bin" ] || gzip -c "$singbox_bin" >"$current_backup"
  gzip -dc "$backup_bin" >"$next_bin"
  chmod 0755 "$next_bin"
  "$next_bin" version >/dev/null 2>&1 || {
    rm -f "$current_backup" "$next_bin"
    echo "backup sing-box is not runnable" >&2
    exit 1
  }
  if [ -f "$config_file" ]; then
    "$next_bin" check -c "$config_file" >/dev/null 2>&1 || {
      rm -f "$current_backup" "$next_bin"
      echo "backup sing-box cannot load the current Stargate config" >&2
      exit 1
    }
  fi
  singbox_check_remote_config || {
    echo "backup sing-box cannot load the remote-access config" >&2
    exit 1
  }
  mv -f "$next_bin" "$singbox_bin"
  if ! singbox_restart_managed; then
    if [ -s "$current_backup" ]; then
      if gzip -dc "$current_backup" >"$next_bin" && chmod 0755 "$next_bin" && "$next_bin" version >/dev/null 2>&1; then
        mv -f "$next_bin" "$singbox_bin"
        singbox_restart_managed >/dev/null 2>&1 || true
      else
        rm -f "$next_bin"
        echo "failed to decompress current sing-box backup; keeping rolled-back binary" >&2
      fi
    fi
    rm -f "$current_backup" "$next_bin"
    echo "sing-box rollback restart failed; restored current binary" >&2
    exit 1
  fi
  cleanup_rollback_files
  singbox_maintenance_unlock
  trap - EXIT HUP INT TERM
  "$singbox_bin" version | head -n 1
  echo "sing-box rolled back: $singbox_bin"
}
