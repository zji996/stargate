module("luci.controller.stargate", package.seeall)

local common = require "luci.model.stargate.common"

local MAX_RESTORE_BYTES = 16 * 1024 * 1024
local MAX_SINGBOX_BYTES = 64 * 1024 * 1024

function index()
  if not nixio.fs.access("/etc/config/stargate") then
    return
  end

  local page = entry({"admin", "services", "stargate"}, alias("admin", "services", "stargate", "overview"), _("Stargate"), 61)
  page.dependent = true
  page.acl_depends = { "luci-app-stargate" }

  entry({"admin", "services", "stargate", "overview"}, cbi("stargate/client/overview"), _("Overview"), 10).leaf = true
  entry({"admin", "services", "stargate", "node"}, cbi("stargate/client/node"), _("Node"), 20).leaf = true
  entry({"admin", "services", "stargate", "dns"}, cbi("stargate/client/dns"), _("DNS"), 30).leaf = true
  entry({"admin", "services", "stargate", "rules"}, cbi("stargate/client/rules"), _("Rules"), 40).leaf = true
  entry({"admin", "services", "stargate", "advanced"}, cbi("stargate/client/advanced"), _("Advanced"), 50).leaf = true
  entry({"admin", "services", "stargate", "dedup"}, form("stargate/client/dedup"), _("Deduplication"), 52).leaf = true
  entry({"admin", "services", "stargate", "remote"}, form("stargate/client/remote"), _("Remote access"), 55).leaf = true
  entry({"admin", "services", "stargate", "component"}, cbi("stargate/client/component"), _("Maintenance"), 60).leaf = true
  entry({"admin", "services", "stargate", "logs"}, cbi("stargate/client/logs"), _("Logs"), 70).leaf = true

  local probe = entry({"admin", "services", "stargate", "connect_status"}, call("connect_status"))
  probe.leaf = true
  probe.acl_depends = { "luci-app-stargate" }

  local backup = entry({"admin", "services", "stargate", "backup_download"}, call("backup_download"))
  backup.leaf = true
  backup.acl_depends = { "luci-app-stargate" }

  local restore = entry({"admin", "services", "stargate", "backup_restore"}, call("backup_restore"))
  restore.leaf = true
  restore.acl_depends = { "luci-app-stargate" }

  local singbox = entry({"admin", "services", "stargate", "singbox_upgrade"}, call("singbox_upgrade"))
  singbox.leaf = true
  singbox.acl_depends = { "luci-app-stargate" }

  local rules = entry({"admin", "services", "stargate", "rules_test"}, call("rules_test"))
  rules.leaf = true
  rules.acl_depends = { "luci-app-stargate" }

  local rstatus = entry({"admin", "services", "stargate", "rules_status"}, call("rules_status"))
  rstatus.leaf = true
  rstatus.acl_depends = { "luci-app-stargate" }

  local ndetail = entry({"admin", "services", "stargate", "node_detail"}, call("node_detail"))
  ndetail.leaf = true
  ndetail.acl_depends = { "luci-app-stargate" }

  local pprobe = entry({"admin", "services", "stargate", "port_probe"}, call("port_probe"))
  pprobe.leaf = true
  pprobe.acl_depends = { "luci-app-stargate" }
end

local shellquote = common.shellquote
local trim = common.trim
local uci_get = common.uci_get

local function millis(value)
  local number = tonumber(value) or 0
  return math.floor(number * 1000 + 0.5)
end

local function urldecode(value)
  if type(value) ~= "string" then return "" end
  return (value:gsub("+", " "):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function query_param(query, name)
  if type(query) ~= "string" or query == "" then return nil end
  for pair in query:gmatch("[^&]+") do
    local k, v = pair:match("^([^=]+)=(.*)$")
    if k and urldecode(k) == name then
      return urldecode(v)
    end
  end
  return nil
end

local function write_json(payload, status_code, status_msg)
  local http = require "luci.http"
  local jsonc = require "luci.jsonc"
  if status_code then
    http.status(status_code, status_msg or "")
  end
  http.prepare_content("application/json")
  http.write(jsonc.stringify(payload))
end

local function format_proxy_host(host)
  if host:find(":", 1, true) and not host:match("^%[.*%]$") then
    return "[" .. host .. "]"
  end
  return host
end

function connect_status()
  local http = require "luci.http"
  local sys = require "luci.sys"

  local target = http.formvalue("target") or http.formvalue("type")
  local probes = {
    baidu = {
      name = "Baidu",
      url = "https://www.baidu.com/",
      host = "www.baidu.com"
    },
    google = {
      name = "Google",
      url = "https://www.google.com/generate_204",
      host = "www.google.com"
    },
    github = {
      name = "GitHub",
      url = "https://github.com/",
      host = "github.com"
    }
  }

  local probe = probes[target or ""]
  local result = {
    target = target or "",
    ok = false,
    code = 0,
    use_time = 0,
    ping_type = "curl",
    mode = "unknown",
    mode_label = "Unknown",
    message = "unknown target"
  }

  if probe then
    local transparent = uci_get("stargate", "inbound", "transparent_proxy", "0") == "1"
    local service_state = trim(sys.exec("/etc/init.d/stargate status 2>/dev/null"))
    local firewall_status = sys.exec("/usr/share/stargate/stargate.sh firewall-status 2>/dev/null")
    local firewall_active = firewall_status:match("Active:%s*yes") ~= nil
    local proxy_mode = "local"
    local proxy_arg = ""
    local proxy_label = "Stargate local proxy path"

    result.name = probe.name
    result.url = probe.url
    result.service = service_state
    result.firewall_active = firewall_active

    if service_state ~= "running" then
      result.mode = "stopped"
      result.mode_label = "Stargate is not running"
      result.message = "stargate service is not running"
      write_json(result)
      return
    end

    local http_listen = uci_get("stargate", "inbound", "http_listen", "127.0.0.1")
    local http_port = uci_get("stargate", "inbound", "http_port", "10809")
    if http_listen == "0.0.0.0" or http_listen == "::" or http_listen == "" then
      http_listen = "127.0.0.1"
    end
    proxy_arg = "--proxy " .. shellquote("http://" .. format_proxy_host(http_listen) .. ":" .. http_port)

    if transparent and firewall_active then
      proxy_label = "Stargate local proxy path (transparent forwarding active)"
    elseif transparent then
      proxy_label = "Stargate local proxy path (forwarding inactive)"
    end

    local route_target = sys.exec("resolveip -4 " .. shellquote(probe.host) .. " 2>/dev/null | head -1")
    route_target = trim(route_target)
    if route_target == "" then
      route_target = probe.host
    end
    local route = sys.exec("ip route get " .. shellquote(route_target) .. " 2>/dev/null | head -1")
    local cmd = table.concat({
      "out=$(curl -L -sS -o /dev/null",
      proxy_arg ~= "" and proxy_arg or "--noproxy '*'",
      "--connect-timeout 4 --max-time 8",
      "-w 'code=%{http_code} dns=%{time_namelookup} tcp=%{time_connect} tls=%{time_appconnect} total=%{time_total}'",
      shellquote(probe.url),
      "2>&1); rc=$?; printf '%s\\nrc=%s' \"$out\" \"$rc\""
    }, " ")
    local output = sys.exec(cmd)
    local rc = tonumber(output:match("rc=(%d+)")) or 1
    local code = tonumber(output:match("code=(%d+)")) or 0
    local total = output:match("total=([%d%.]+)") or "0"

    result.mode = proxy_mode
    result.mode_label = proxy_label
    result.proxy = proxy_arg ~= ""
    result.route = trim(route)
    result.dev = route:match("%sdev%s+(%S+)") or ""
    result.src = route:match("%ssrc%s+(%S+)") or ""
    result.rc = rc
    result.code = code
    result.dns_time = millis(output:match("dns=([%d%.]+)"))
    result.tcp_time = millis(output:match("tcp=([%d%.]+)"))
    result.tls_time = millis(output:match("tls=([%d%.]+)"))
    result.use_time = millis(total)
    result.ok = (rc == 0 and code >= 200 and code < 500)

    if result.ok then
      result.message = "ok"
    else
      local first_line = output:match("^([^\n\r]+)") or "curl failed"
      result.message = first_line:gsub("^curl:%s*", "")
    end
  end

  write_json(result)
end

function rules_test()
  local http = require "luci.http"
  local sys = require "luci.sys"
  local util = require "luci.util"

  local target = http.formvalue("target") or ""
  local cmd = "/usr/share/stargate/stargate.sh rules-test " .. shellquote(target) .. " 2>&1; printf '\\n__rc=%s' $?"
  local output = sys.exec(cmd)
  local rc = tonumber(output:match("__rc=(%d+)%s*$")) or 1
  output = output:gsub("\n?__rc=%d+%s*$", "")

  write_json({
    ok = (rc == 0),
    output = util.trim(output)
  })
end

function rules_status()
  local sys = require "luci.sys"
  local util = require "luci.util"

  local output = sys.exec("/usr/share/stargate/stargate.sh rules-status 2>&1; printf '\\n__rc=%s' $?")
  local rc = tonumber(output:match("__rc=(%d+)%s*$")) or 1
  output = output:gsub("\n?__rc=%d+%s*$", "")

  write_json({
    ok = (rc == 0),
    output = util.trim(output)
  })
end

function node_detail()
  local http = require "luci.http"
  local sys = require "luci.sys"
  local jsonc = require "luci.jsonc"

  local id = trim(http.formvalue("id") or "")
  if not id:match("^[A-Za-z0-9_%-]+$") then
    write_json({ ok = false, error = "invalid node id" }, 400, "Bad Request")
    return
  end

  local raw = sys.exec("/usr/share/stargate/stargate.sh node-detail " .. shellquote(id) .. " 2>&1; printf '\\n__rc=%s' $?")
  local rc = tonumber(raw:match("__rc=(%d+)%s*$")) or 1
  local output = trim(raw:gsub("\n?__rc=%d+%s*$", ""))

  if rc ~= 0 then
    write_json({ ok = false, error = output ~= "" and output or "failed to load node detail" })
    return
  end

  local parsed = jsonc.parse(output)
  if type(parsed) ~= "table" then
    write_json({ ok = false, error = "invalid node detail response" })
    return
  end

  write_json({ ok = true, node = parsed })
end

function port_probe()
  local http = require "luci.http"
  local sys = require "luci.sys"

  local proto = trim(http.formvalue("proto") or "")
  local port = trim(http.formvalue("port") or "")
  if proto ~= "http" and proto ~= "socks" then
    write_json({ ok = false, output = "invalid protocol" }, 400, "Bad Request")
    return
  end
  local port_num = tonumber(port)
  if not port:match("^[1-9][0-9]*$") or not port_num or port_num < 1 or port_num > 65535 then
    write_json({ ok = false, output = "invalid port" }, 400, "Bad Request")
    return
  end

  local cmd = "/usr/share/stargate/stargate.sh probe-port " .. shellquote(proto) .. " " .. shellquote(port) .. " 2>&1; printf '\\n__rc=%s' $?"
  local raw = sys.exec(cmd)
  local rc = tonumber(raw:match("__rc=(%d+)%s*$")) or 1
  local output = trim(raw:gsub("\n?__rc=%d+%s*$", ""))

  write_json({
    ok = (rc == 0),
    output = output
  })
end

function backup_download()
  local http = require "luci.http"
  local fs = require "nixio.fs"
  local sys = require "luci.sys"

  local file = trim(sys.exec("umask 077; mktemp /tmp/stargate-backup-XXXXXX 2>/dev/null"))
  if not file:match("^/tmp/stargate%-backup%-[A-Za-z0-9._%-]+$") then
    http.status(500, "Backup failed")
    http.prepare_content("text/plain")
    http.write("failed to allocate temporary backup file")
    return
  end

  local raw = sys.exec("umask 077; /usr/share/stargate/stargate.sh backup-create " .. shellquote(file) .. " 2>&1; printf '\\n__rc=%s' $?")
  local rc = tonumber(raw:match("__rc=(%d+)%s*$")) or 1
  local output = trim(raw:gsub("\n?__rc=%d+%s*$", ""))

  if rc ~= 0 or not fs.access(file) then
    fs.unlink(file)
    http.status(500, "Backup failed")
    http.prepare_content("text/plain")
    http.write(output ~= "" and output or "backup creation failed")
    return
  end

  local filename = "stargate-backup-" .. os.date("%Y%m%d-%H%M%S") .. ".tar.gz"
  http.header("Content-Disposition", 'attachment; filename="' .. filename .. '"')
  http.prepare_content("application/gzip")

  local fp = io.open(file, "rb")
  if fp then
    pcall(function()
      while true do
        local chunk = fp:read(4096)
        if not chunk then
          break
        end
        http.write(chunk)
      end
    end)
    pcall(function() fp:close() end)
  end
  fs.unlink(file)
end

local function handle_upload(expected_field, action_name, max_bytes, script_action)
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  local fs = require "nixio.fs"
  local sys = require "luci.sys"
  local util = require "luci.util"

  if http.getenv("REQUEST_METHOD") ~= "POST" then
    write_json({ ok = false, output = "method not allowed" }, 405, "Method Not Allowed")
    return
  end

  local expected_token = dispatcher.context and dispatcher.context.authtoken
  if type(expected_token) ~= "string" or expected_token == "" then
    write_json({ ok = false, output = "invalid session token" }, 403, "Forbidden")
    return
  end

  -- Pre-validate CSRF token from header or query string before registering
  -- setfilehandler so unauthenticated requests cannot write to /tmp.
  local pre_token = http.getenv("HTTP_X_CSRF_TOKEN")
  if type(pre_token) ~= "string" or pre_token == "" then
    pre_token = query_param(http.getenv("QUERY_STRING"), "token")
  end
  if pre_token ~= expected_token then
    write_json({ ok = false, output = "invalid or missing CSRF token" }, 403, "Forbidden")
    return
  end

  local upload = trim(sys.exec("umask 077; mktemp /tmp/stargate-upload-XXXXXX 2>/dev/null"))
  if not upload:match("^/tmp/stargate%-upload%-[A-Za-z0-9._%-]+$") then
    write_json({ ok = false, output = "failed to allocate temporary upload file" }, 500, "Internal Server Error")
    return
  end

  local fp
  local bytes_written = 0
  local too_large = false
  local write_err = false
  local uploaded = false

  local function close_fp()
    if fp then
      pcall(function() fp:close() end)
      fp = nil
    end
  end

  http.setfilehandler(function(meta, chunk, eof)
    if meta and meta.name == expected_field then
      if not too_large and not write_err then
        if not fp then
          fp = io.open(upload, "wb")
          if not fp then
            write_err = true
          end
        end
        if chunk and #chunk > 0 and fp then
          bytes_written = bytes_written + #chunk
          if bytes_written > max_bytes then
            too_large = true
            close_fp()
            fs.unlink(upload)
          else
            local ok_write = fp:write(chunk)
            if not ok_write then
              write_err = true
              close_fp()
              fs.unlink(upload)
            else
              uploaded = true
            end
          end
        end
      end
      if eof then
        close_fp()
      end
    end
  end)

  local ok = false
  local output = ""
  local status_code = nil
  local status_msg = nil

  local call_ok, call_err = pcall(function()
    local req_action = common.action(action_name)
    close_fp()
    if not req_action then
      output = "missing " .. action_name .. " request"
      status_code = 400
      status_msg = "Bad Request"
      return
    end
    if too_large then
      output = "uploaded file exceeds maximum allowed size"
      status_code = 413
      status_msg = "Payload Too Large"
      return
    end
    if write_err then
      output = "failed to write uploaded file"
      status_code = 500
      status_msg = "Internal Server Error"
      return
    end
    if not uploaded or bytes_written == 0 or not fs.access(upload) then
      output = "empty or missing uploaded file"
      status_code = 400
      status_msg = "Bad Request"
      return
    end

    local raw = sys.exec("/usr/share/stargate/stargate.sh " .. script_action .. " " .. shellquote(upload) .. " 2>&1; printf '\\n__rc=%s' $?")
    local rc = tonumber(raw:match("__rc=(%d+)%s*$")) or 1
    output = raw:gsub("\n?__rc=%d+%s*$", "")
    ok = (rc == 0)
  end)

  close_fp()
  fs.unlink(upload)

  if not call_ok then
    write_json({ ok = false, output = util.trim(tostring(call_err or "upload failed")) }, 500, "Internal Server Error")
    return
  end

  write_json({ ok = ok, output = util.trim(output) }, status_code, status_msg)
end

function backup_restore()
  handle_upload("archive", "restore", MAX_RESTORE_BYTES, "backup-restore")
end

function singbox_upgrade()
  handle_upload("binary", "upgrade", MAX_SINGBOX_BYTES, "singbox-upgrade")
end
