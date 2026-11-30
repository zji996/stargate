local sys = require "luci.sys"
local http = require "luci.http"
local util = require "luci.util"
local dispatcher = require "luci.dispatcher"
local fs = require "nixio.fs"
local common = require "luci.model.stargate.common"

m = Map("stargate", translate("Node"))
common.prepare_map(m)
m.description = common.ui_text(
  "Manage AnyTLS and VLESS nodes. Use a node to copy it into the active sing-box config.",
  "管理 AnyTLS 与 VLESS 节点列表。使用节点会复制到当前 sing-box 配置。"
)

local pc = common.pc
local trim = common.trim
local ui_text = common.ui_text
local shellquote = common.shellquote

local function jsq(value)
  value = tostring(value or "")
  value = value:gsub("\\", "\\\\")
  value = value:gsub("'", "\\'")
  value = value:gsub("\r", "\\r")
  value = value:gsub("\n", "\\n")
  return pc(value)
end

local function js_literal(value)
  local text = tostring(value or "")
  text = text:gsub("\\", "\\\\")
    :gsub("\"", "\\\"")
    :gsub("\r", "\\r")
    :gsub("\n", "\\n")
    :gsub("[<>&]", function(char)
      return string.format("\\x%02X", string.byte(char))
    end)
  return '"' .. text .. '"'
end

local function uci_get(section, option, default)
  return common.uci_get("stargate", section, option, default)
end

local function run_cmd(cmd)
  local raw = sys.exec(cmd .. " 2>&1; printf '\\n__rc=%s' $?")
  local rc = tonumber(raw:match("__rc=(%d+)%s*$")) or 1
  local out = trim(raw:gsub("\n?__rc=%d+%s*$", ""))
  return rc == 0, out
end

local function sync_runtime_if_enabled(prev_message)
  if uci_get("global", "enabled", "0") ~= "1" then
    return true, prev_message
  end
  local ok, runtime_out = run_cmd("/usr/share/stargate/stargate.sh apply-runtime")
  local parts = {}
  if prev_message and prev_message ~= "" then
    parts[#parts + 1] = prev_message
  end
  if ok then
    if runtime_out ~= "" then
      parts[#parts + 1] = runtime_out
    else
      parts[#parts + 1] = ui_text("Runtime synced.", "运行态已同步。")
    end
  else
    parts[#parts + 1] = ui_text("Runtime sync failed:", "运行态同步失败：") ..
      (runtime_out ~= "" and ("\n" .. runtime_out) or "")
  end
  return ok, table.concat(parts, "\n")
end

local function form_value(name, default)
  local value = http.formvalue(name)
  if type(value) == "table" then
    for index = #value, 1, -1 do
      if type(value[index]) == "string" and value[index] ~= "" then
        return value[index]
      end
    end
    value = value[#value]
  end
  if type(value) ~= "string" then
    return default or ""
  end
  return value
end

local function build_vless_args(prefix)
  local security = form_value(prefix .. "_security", "reality")
  local insecure = (security == "tls" and form_value(prefix .. "_insecure") == "1") and "1" or "0"
  local args = {
    form_value(prefix .. "_label"),
    form_value(prefix .. "_server"),
    form_value(prefix .. "_port"),
    form_value(prefix .. "_uuid"),
    security,
    form_value(prefix .. "_sni"),
    form_value(prefix .. "_fp", "chrome"),
    form_value(prefix .. "_pbk"),
    form_value(prefix .. "_sid"),
    form_value(prefix .. "_flow"),
    form_value(prefix .. "_transport", "tcp"),
    form_value(prefix .. "_path"),
    form_value(prefix .. "_host"),
    form_value(prefix .. "_service_name"),
    form_value(prefix .. "_xhttp_mode"),
    form_value(prefix .. "_xhttp_extra"),
    insecure
  }
  local quoted = {}
  for i = 1, #args do
    quoted[i] = shellquote(args[i])
  end
  return table.concat(quoted, " ")
end

local action = common.action("stargate_node_action")
local message = nil
local action_ok = true

if action == "use" then
  local id = form_value("node_id")
  if id:match("^[A-Za-z0-9_%-]+$") then
    action_ok, message = run_cmd("/usr/share/stargate/stargate.sh node-use " .. shellquote(id))
  else
    action_ok, message = false, "invalid node id"
  end
elseif action == "delete" then
  local id = form_value("node_id")
  if id:match("^[A-Za-z0-9_%-]+$") then
    local ok, out = run_cmd("/usr/share/stargate/stargate.sh node-delete " .. shellquote(id))
    if ok then
      action_ok, message = sync_runtime_if_enabled(out)
    else
      action_ok, message = false, out
    end
  else
    action_ok, message = false, "invalid node id"
  end
elseif action == "port-set" then
  local id = form_value("port_node_id")
  local socks_port = form_value("port_socks")
  local http_port = form_value("port_http")
  local listen = form_value("port_listen", "0.0.0.0")
  local port_label = form_value("port_label")
  local old_id = form_value("port_orig_node_id")
  if id:match("^[A-Za-z0-9_%-]+$") then
    local ok, out = run_cmd("/usr/share/stargate/stargate.sh node-port-set " ..
      shellquote(id) .. " " ..
      shellquote(socks_port) .. " " ..
      shellquote(http_port) .. " " ..
      shellquote(listen) .. " " ..
      shellquote(port_label) .. " " ..
      shellquote(old_id))
    if ok then
      action_ok, message = sync_runtime_if_enabled(out)
    else
      action_ok, message = false, out
    end
  else
    action_ok, message = false, "invalid node id"
  end
elseif action == "port-remove" then
  local id = form_value("port_node_id")
  if id:match("^[A-Za-z0-9_%-]+$") then
    local ok, out = run_cmd("/usr/share/stargate/stargate.sh node-port-remove " .. shellquote(id))
    if ok then
      action_ok, message = sync_runtime_if_enabled(out)
    else
      action_ok, message = false, out
    end
  else
    action_ok, message = false, "invalid node id"
  end
elseif action == "add" then
  local node_type = form_value("add_type", "anytls")
  if node_type == "vless" then
    action_ok, message = run_cmd("/usr/share/stargate/stargate.sh node-add-vless " .. build_vless_args("add"))
  else
    local label = form_value("add_label")
    local server = form_value("add_server")
    local port = form_value("add_port")
    local password = form_value("add_password")
    local sni = form_value("add_sni")
    local insecure = form_value("add_insecure") == "1" and "1" or "0"
    action_ok, message = run_cmd("/usr/share/stargate/stargate.sh node-add " ..
      shellquote(label) .. " " ..
      shellquote(server) .. " " ..
      shellquote(port) .. " " ..
      shellquote(password) .. " " ..
      shellquote(sni) .. " " ..
      shellquote(insecure))
  end
elseif action == "add-link" then
  local link = trim(form_value("link_uri"))
  action_ok, message = run_cmd("/usr/share/stargate/stargate.sh node-add-link " .. shellquote(link))
elseif action == "edit" then
  local id = form_value("edit_id")
  if not id:match("^[A-Za-z0-9_%-]+$") then
    action_ok, message = false, "invalid node id"
  else
    local node_type = form_value("edit_type", "anytls")
    local ok, out
    if node_type == "vless" then
      ok, out = run_cmd("/usr/share/stargate/stargate.sh node-update-vless " ..
        shellquote(id) .. " " .. build_vless_args("edit"))
    else
      local label = form_value("edit_label")
      local server = form_value("edit_server")
      local port = form_value("edit_port")
      local password = form_value("edit_password")
      local sni = form_value("edit_sni")
      local insecure = form_value("edit_insecure") == "1" and "1" or "0"
      ok, out = run_cmd("/usr/share/stargate/stargate.sh node-update " ..
        shellquote(id) .. " " ..
        shellquote(label) .. " " ..
        shellquote(server) .. " " ..
        shellquote(port) .. " " ..
        shellquote(password) .. " " ..
        shellquote(sni) .. " " ..
        shellquote(insecure))
    end
    if ok then
      action_ok, message = sync_runtime_if_enabled(out)
    else
      action_ok, message = false, out
    end
  end
end

if message then
  local cls = action_ok and "sg-feedback sg-feedback-ok" or "sg-feedback sg-feedback-err"
  m.message = '<div class="' .. cls .. '" role="status">' .. pc(message) .. '</div>'
end

local cached_nodes = nil
local function get_parsed_nodes()
  if cached_nodes == nil then
    cached_nodes = {}
    local raw = sys.exec("/usr/share/stargate/stargate.sh node-list 2>/dev/null")
    for line in raw:gmatch("[^\r\n]+") do
      local item = common.parse_node_line(line)
      if item then
        cached_nodes[#cached_nodes + 1] = item
      end
    end
  end
  return cached_nodes
end

local function render_node_form_fields(prefix)
  local is_edit = (prefix == "edit")
  local id_pfx = "stargate_" .. prefix .. "_"
  local secret_ph = is_edit and (' placeholder="' .. pc(ui_text("Keep unchanged if empty", "留空则不修改")) .. '"') or ""
  local port_val = is_edit and "" or ' value="443"'
  local insecure_checked = is_edit and "" or " checked"
  local fp_val = is_edit and "" or ' value="chrome"'

  local fields = {
    '<div class="stargate-node-grid">',
    '<div class="stargate-node-field"><label>' .. ui_text("Protocol", "协议") .. '</label>' ..
      '<select id="' .. id_pfx .. 'type" name="' .. prefix .. '_type" onchange="stargateSyncProtoFields(\'' .. prefix .. '\')">' ..
      '<option value="anytls">AnyTLS</option>' ..
      '<option value="vless">VLESS</option>' ..
      '</select></div>',
    '<div class="stargate-node-field"><label>' .. ui_text("Label", "标签") .. '</label>' ..
      '<input id="' .. id_pfx .. 'label" name="' .. prefix .. '_label" placeholder="primary" /></div>',
    '<div class="stargate-node-field"><label>' .. ui_text("Server", "服务器") .. '</label>' ..
      '<input id="' .. id_pfx .. 'server" name="' .. prefix .. '_server" placeholder="example.com" /></div>',
    '<div class="stargate-node-field"><label>' .. ui_text("Port", "端口") .. '</label>' ..
      '<input id="' .. id_pfx .. 'port" name="' .. prefix .. '_port"' .. port_val .. ' /></div>',

    -- AnyTLS field
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-password"><label>' .. ui_text("Password", "密码") .. '</label>' ..
      '<input id="' .. id_pfx .. 'password" name="' .. prefix .. '_password" type="password"' .. secret_ph .. ' /></div>',

    -- VLESS core fields
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-uuid" style="display:none"><label>UUID</label>' ..
      '<input id="' .. id_pfx .. 'uuid" name="' .. prefix .. '_uuid" type="password"' .. secret_ph .. ' /></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-security" style="display:none"><label>' .. ui_text("Security", "传输安全") .. '</label>' ..
      '<select id="' .. id_pfx .. 'security" name="' .. prefix .. '_security" onchange="stargateSyncProtoFields(\'' .. prefix .. '\')">' ..
      '<option value="reality">Reality</option>' ..
      '<option value="tls">TLS</option>' ..
      '<option value="none">None</option>' ..
      '</select></div>',

    -- Shared SNI (hidden when VLESS security=none)
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-sni"><label>' .. translate("SNI") .. '</label>' ..
      '<input id="' .. id_pfx .. 'sni" name="' .. prefix .. '_sni" placeholder="example.com" /></div>',

    -- VLESS TLS/Reality fields
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-fp" style="display:none"><label>' .. ui_text("Fingerprint", "TLS 指纹") .. '</label>' ..
      '<input id="' .. id_pfx .. 'fp" name="' .. prefix .. '_fp" list="stargate-fp-list"' .. fp_val .. ' placeholder="chrome" /></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-pbk" style="display:none"><label>' .. ui_text("Reality Public Key (pbk)", "Reality 公钥 (pbk)") .. '</label>' ..
      '<input id="' .. id_pfx .. 'pbk" name="' .. prefix .. '_pbk" placeholder="public key" /></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-sid" style="display:none"><label>' .. ui_text("Reality Short ID (sid)", "Reality Short ID (sid)") .. '</label>' ..
      '<input id="' .. id_pfx .. 'sid" name="' .. prefix .. '_sid" placeholder="optional hex" /></div>',

    -- VLESS Transport fields
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-transport" style="display:none"><label>' .. ui_text("Transport", "传输方式") .. '</label>' ..
      '<select id="' .. id_pfx .. 'transport" name="' .. prefix .. '_transport" onchange="stargateSyncProtoFields(\'' .. prefix .. '\')">' ..
      '<option value="tcp">TCP</option>' ..
      '<option value="ws">WebSocket (ws)</option>' ..
      '<option value="grpc">gRPC</option>' ..
      '<option value="http">HTTP</option>' ..
      '<option value="httpupgrade">HTTPUpgrade</option>' ..
      '<option value="xhttp">XHTTP</option>' ..
      '</select></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-flow" style="display:none"><label>' .. ui_text("Flow", "流控 (Flow)") .. '</label>' ..
      '<input id="' .. id_pfx .. 'flow" name="' .. prefix .. '_flow" placeholder="xtls-rprx-vision" /></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-path" style="display:none"><label>' .. ui_text("Path", "路径 (Path)") .. '</label>' ..
      '<input id="' .. id_pfx .. 'path" name="' .. prefix .. '_path" placeholder="/" /></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-host" style="display:none"><label>' .. ui_text("Host", "伪装域名 (Host)") .. '</label>' ..
      '<input id="' .. id_pfx .. 'host" name="' .. prefix .. '_host" placeholder="example.com" /></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-service-name" style="display:none"><label>' .. ui_text("gRPC Service Name", "gRPC 服务名") .. '</label>' ..
      '<input id="' .. id_pfx .. 'service_name" name="' .. prefix .. '_service_name" placeholder="grpc-service" /></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-xhttp-mode" style="display:none"><label>' .. ui_text("XHTTP Mode", "XHTTP 模式") .. '</label>' ..
      '<select id="' .. id_pfx .. 'xhttp_mode" name="' .. prefix .. '_xhttp_mode">' ..
      '<option value="auto">auto</option>' ..
      '<option value="packet-up">packet-up</option>' ..
      '<option value="stream-up">stream-up</option>' ..
      '<option value="stream-one">stream-one</option>' ..
      '</select></div>',
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-xhttp-extra" style="display:none;grid-column:1/-1"><label>' .. ui_text("XHTTP Extra JSON", "XHTTP 扩展 JSON") .. '</label>' ..
      '<textarea id="' .. id_pfx .. 'xhttp_extra" name="' .. prefix .. '_xhttp_extra" placeholder="{}" spellcheck="false"></textarea></div>',

    -- Allow insecure TLS (AnyTLS always, VLESS only when security=tls)
    '<div class="stargate-node-field" data-sg-field="' .. prefix .. '-insecure"><label>' .. ui_text("Allow insecure TLS", "允许不安全 TLS") .. '</label>' ..
      '<input id="' .. id_pfx .. 'insecure" type="checkbox" name="' .. prefix .. '_insecure" value="1"' .. insecure_checked .. ' /></div>',
    '</div>'
  }
  return table.concat(fields, "\n")
end

local close_label = pc(ui_text("Close", "关闭"))

-- Section 1: Node list (Pure Outbound Pool)
list = m:section(SimpleSection, ui_text("Node list", "节点列表"))
list.template = "cbi/nullsection"

nodes = list:option(DummyValue, "_nodes")
nodes.rawhtml = true
function nodes.cfgvalue()
  local parsed_nodes = get_parsed_nodes()
  local has_xhttp = false
  for _, n in ipairs(parsed_nodes) do
    if n.transport:lower() == "xhttp" then
      has_xhttp = true
      break
    end
  end

  local xray_bar_html = ""
  if has_xhttp then
    local status = common.read_status_json(true)
    local xray_bin = tostring(status.xray_bin or "/usr/bin/xray")
    if xray_bin == "" then xray_bin = "/usr/bin/xray" end
    local xray_svc = tostring(status.xray_service or ""):lower()
    local dot_cls = "sg-xray-dot-off"
    local state_text = ui_text("Stopped", "已停止")
    if xray_svc == "running" then
      dot_cls = "sg-xray-dot-on"
      state_text = ui_text("Running", "运行中")
    elseif xray_svc == "missing" or xray_svc == "not_installed" or not fs.access(xray_bin) then
      dot_cls = "sg-xray-dot-miss"
      state_text = ui_text("Not installed", "未安装") .. " (" .. xray_bin .. ")"
    end
    xray_bar_html = '<div class="stargate-xray-bar" role="status">' ..
      '<span class="sg-xray-dot ' .. dot_cls .. '"></span>' ..
      '<span class="stargate-xray-title">' .. ui_text("Xray helper engine:", "Xray 辅助引擎：") .. '</span>' ..
      '<strong>' .. pc(state_text) .. '</strong>' ..
      '</div>'
  end

  local node_detail_url = dispatcher.build_url("admin", "services", "stargate", "node_detail")

  local html = {
    '<style>',
    '.stargate-node-list{max-width:1180px;width:100%;margin:8px auto 16px;box-sizing:border-box;min-width:0}',
    '.stargate-xray-bar{display:flex;align-items:center;gap:8px;flex-wrap:wrap;padding:9px 12px;margin:0 0 12px;border-radius:6px;border:1px solid rgba(127,127,127,.26);background:rgba(127,127,127,.07);font-size:13px;line-height:1.4;box-sizing:border-box;max-width:100%}',
    '.stargate-xray-title{opacity:.78}',
    '.sg-xray-dot{width:8px;height:8px;border-radius:50%;flex:0 0 auto;background:#9298a4}',
    '.sg-xray-dot-on{background:#3fb98a;box-shadow:0 0 0 3px rgba(63,185,138,.16)}',
    '.sg-xray-dot-miss{background:#e5534b;box-shadow:0 0 0 3px rgba(229,83,75,.16)}',
    '.stargate-node-tools{display:flex;justify-content:flex-end;gap:10px;margin:0 0 14px;flex-wrap:wrap}',
    '.stargate-node-row{display:grid;grid-template-columns:34px minmax(180px,1.3fr) minmax(150px,1fr) 98px 280px;gap:12px;align-items:center;padding:12px 14px;border-top:1px solid rgba(127,127,127,.18);box-sizing:border-box;max-width:100%}',
    '.stargate-node-row>div{min-width:0;overflow-wrap:anywhere}',
    '.stargate-node-row:nth-child(even){background:rgba(127,127,127,.06)}',
    '.stargate-node-row-active{box-shadow:inset 3px 0 0 #8ab4f8}',
    '.stargate-node-name{font-weight:600;display:flex;align-items:center;gap:6px;flex-wrap:wrap}',
    '.stargate-node-meta{font-size:12px;opacity:.76;margin-top:4px;display:flex;align-items:center;gap:6px;flex-wrap:wrap}',
    '.stargate-proto-badge{display:inline-block;padding:1px 7px;border-radius:4px;font-size:11px;font-weight:600;line-height:1.5;background:rgba(138,180,248,.18);color:#5c94f0;white-space:nowrap}',
    '.stargate-proto-vless{background:rgba(163,113,247,.18);color:#9a67f5}',
    '.stargate-active-badge{display:inline-block;padding:1px 6px;border-radius:4px;font-size:11px;font-weight:600;line-height:1.5;background:rgba(63,185,138,.18);color:#2da44e;white-space:nowrap}',
    '@media(prefers-color-scheme:dark){.stargate-proto-badge{color:#8ab4f8}.stargate-proto-vless{color:#c297ff}.stargate-active-badge{color:#7ee787}}',
    '.stargate-node-actions-inline{display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap}',
    '.stargate-node-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}',
    '.stargate-node-field{min-width:0}',
    '.stargate-node-field label{display:block;font-size:12px;opacity:.78;margin-bottom:5px}',
    '.stargate-node-field input,.stargate-node-field select,.stargate-node-field textarea{width:100%;max-width:100%;min-width:0;box-sizing:border-box}',
    '.stargate-node-field textarea{min-height:84px;resize:vertical;font-family:monospace;font-size:12px}',
    '.stargate-link-hint{font-size:12px;opacity:.74;margin-top:6px;line-height:1.45}',
    '.stargate-link-detect{display:none;margin-top:8px;padding:7px 10px;border-radius:6px;font-size:12px;font-weight:500;line-height:1.4;border:1px solid rgba(138,180,248,.38);background:rgba(138,180,248,.12);overflow-wrap:anywhere}',
    '.stargate-link-detect-err{border-color:rgba(218,54,51,.45);background:rgba(218,54,51,.12);color:#e5534b}',
    '.stargate-edit-loading{display:none;margin-bottom:10px;padding:8px 10px;border-radius:6px;font-size:12px;background:rgba(127,127,127,.12)}',
    '.stargate-node-modal{display:none;position:fixed;top:0;right:0;bottom:0;left:300px;z-index:9000;align-items:center;justify-content:center;background:transparent;padding:18px;box-sizing:border-box}',
    '.stargate-node-modal.stargate-node-modal-open{display:flex}',
    '.stargate-node-dialog{width:min(740px,calc(100vw - 340px));max-height:calc(100vh - 42px);overflow:auto;border:1px solid rgba(140,140,140,.55);border-radius:8px;background:#1f1f1f;color:#d8d8d8;box-shadow:0 18px 48px rgba(0,0,0,.45)}',
    '.stargate-node-dialog-head{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:14px 16px;border-bottom:1px solid rgba(140,140,140,.28);background:#2b2b2b}',
    '.stargate-node-dialog-title{font-size:16px;font-weight:650}',
    '.stargate-node-dialog-body{padding:16px}',
    '.stargate-node-dialog-actions{display:flex;justify-content:flex-end;gap:10px;margin-top:16px;flex-wrap:wrap}',
    '.stargate-node-x{min-width:34px}',
    '.stargate-node-dialog input,.stargate-node-dialog select,.stargate-node-dialog textarea{background:#202020;color:#d8d8d8;border-color:rgba(140,140,140,.45)}',
    '.stargate-port-head{display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap;margin-bottom:8px}',
    '.stargate-node-table,.stargate-port-table{width:100%;border-collapse:collapse;margin:12px 0 8px;border:1px solid rgba(127,127,127,.2);border-radius:6px;box-sizing:border-box}',
    '.stargate-node-table th,.stargate-node-table td,.stargate-port-table th,.stargate-port-table td{padding:10px 12px;text-align:left;border-bottom:1px solid rgba(127,127,127,.12);vertical-align:middle}',
    '.stargate-node-table th,.stargate-port-table th{background:rgba(127,127,127,.08);font-size:12px;font-weight:600;opacity:.8;white-space:nowrap}',
    '.stargate-port-badge{display:inline-block;padding:2px 8px;border-radius:4px;background:rgba(138,180,248,0.18);color:#5c94f0;font-weight:500;font-size:12px;font-variant-numeric:tabular-nums}',
    '@media(prefers-color-scheme:dark){.stargate-port-badge{color:#8ab4f8}}',
    '.stargate-port-actions{display:flex;gap:6px;justify-content:flex-end;flex-wrap:wrap;align-items:center}',
    '.stargate-port-probe-res{font-size:12px;margin-top:4px;text-align:right;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}',
    '.stargate-port-probe-ok{color:#2da44e;font-weight:600}',
    '.stargate-port-probe-err{color:#e5534b;font-weight:500}',
    '@media(prefers-color-scheme:dark){.stargate-port-probe-ok{color:#7ee787}.stargate-port-probe-err{color:#ff7b72}}',
    '#cbi-stargate-inbound-_dedicated{display:block!important;margin:0!important;padding:18px 22px!important;border-top:1px solid rgba(127,127,127,.12)!important;width:100%!important;box-sizing:border-box!important}',
    '#cbi-stargate-inbound-_dedicated>.cbi-value-title{display:none!important}',
    '#cbi-stargate-inbound-_dedicated>.cbi-value-field{display:block!important;margin:0!important;width:100%!important;min-width:0!important;box-sizing:border-box!important}',
    '@media screen and (max-width:1180px){.stargate-node-modal{left:0}.stargate-node-dialog{width:min(740px,calc(100vw - 36px))}}',
    '@media screen and (max-width:940px){.stargate-node-row{grid-template-columns:34px minmax(0,1fr)}.stargate-node-actions-inline{grid-column:2;justify-content:flex-start}}',
    '@media screen and (max-width:720px){',
    '  .stargate-node-grid{grid-template-columns:minmax(0,1fr)}',
    '  .stargate-node-tools{justify-content:flex-start;flex-wrap:wrap}',
    '  .stargate-node-modal{padding:12px}',
    '  .stargate-node-dialog{width:calc(100vw - 24px);max-height:calc(100vh - 24px)}',
    '  .stargate-node-row{padding:10px 8px;gap:8px}',
    '  #cbi-stargate-inbound-_dedicated{padding:14px 10px!important}',
    '  .stargate-node-table,.stargate-port-table{border:0;margin:8px 0}',
    '  .stargate-node-table thead,.stargate-port-table thead{display:none}',
    '  .stargate-node-table tbody,.stargate-port-table tbody,.stargate-node-table tr,.stargate-port-table tr{display:block;width:100%;box-sizing:border-box}',
    '  .stargate-node-table tr,.stargate-port-table tr{border:1px solid rgba(127,127,127,.24);border-radius:8px;padding:10px 12px;margin-bottom:10px;background:rgba(127,127,127,.04)}',
    '  .stargate-node-table td,.stargate-port-table td{display:flex;justify-content:space-between;align-items:flex-start;gap:10px;width:100%;box-sizing:border-box;padding:6px 0;border-bottom:1px solid rgba(127,127,127,.10);text-align:right;min-width:0;overflow-wrap:anywhere}',
    '  .stargate-node-table td::before,.stargate-port-table td::before{content:attr(data-label);font-size:12px;font-weight:600;opacity:.72;text-align:left;flex:0 0 auto}',
    '  .stargate-node-table td:last-child,.stargate-port-table td:last-child{border-bottom:0;flex-direction:column;align-items:stretch;text-align:left}',
    '  .stargate-port-table td.stargate-port-empty{display:block;text-align:center;border-bottom:0}',
    '  .stargate-port-table td.stargate-port-empty::before{content:none}',
    '  .stargate-port-actions{justify-content:flex-start;margin-top:4px}',
    '  .stargate-port-probe-res{text-align:left}',
    '}',
    '</style>',
    '<datalist id="stargate-fp-list">',
    '<option value="chrome"></option><option value="firefox"></option><option value="safari"></option>',
    '<option value="ios"></option><option value="android"></option><option value="edge"></option>',
    '<option value="random"></option><option value="randomized"></option>',
    '</datalist>',
    '<div class="stargate-node-list">',
    xray_bar_html,
    '<input type="hidden" id="stargate_node_action" name="stargate_node_action" value="" />',
    '<input type="hidden" id="stargate_node_id" name="node_id" value="" />',
    '<input type="hidden" id="stargate_edit_id" name="edit_id" value="" />',
    '<input type="hidden" id="stargate_port_node_id" name="port_node_id" value="" />',
    '<input type="hidden" id="stargate_port_orig_node_id" name="port_orig_node_id" value="" />',
    '<div class="stargate-node-tools">',
    '<button class="cbi-button cbi-button-add" type="button" onclick="stargateOpenAddNodeModal()">' .. ui_text("Add node", "添加节点") .. '</button>',
    '<button class="cbi-button cbi-button-add" type="button" onclick="stargateOpenAddLinkModal()">' .. ui_text("Add by link", "通过链接添加") .. '</button>',
    '</div>'
  }

  for _, item in ipairs(parsed_nodes) do
    local is_active = (item.active == "1")
    local checked = is_active and "checked" or ""
    local active_class = is_active and " stargate-node-row-active" or ""
    local proto_text = common.protocol_badge(item.type, item.security, item.transport)
    local proto_cls = (item.type:lower() == "vless") and "stargate-proto-badge stargate-proto-vless" or "stargate-proto-badge"
    local active_badge = is_active and ('<span class="stargate-active-badge">' .. ui_text("Active", "当前") .. '</span>') or ""

    local tls_label
    if item.type:lower() == "vless" then
      local sec = item.security:lower()
      if sec == "reality" then
        tls_label = "Reality"
      elseif sec == "none" then
        tls_label = ui_text("No TLS", "无 TLS")
      else
        tls_label = (item.insecure == "1" and ui_text("Insecure", "不验证") or ui_text("TLS verify", "验证 TLS"))
      end
    else
      tls_label = (item.insecure == "1" and ui_text("Insecure", "不验证") or ui_text("TLS verify", "验证 TLS"))
    end

    html[#html + 1] = '<div class="stargate-node-row' .. active_class .. '">'
    html[#html + 1] = '<div><input type="radio" name="stargate_active_node_view" disabled ' .. checked .. ' /></div>'
    html[#html + 1] = '<div><div class="stargate-node-name"><span>' .. pc(item.label) .. '</span>' .. active_badge .. '</div>' ..
      '<div class="stargate-node-meta"><span class="' .. proto_cls .. '">' .. pc(proto_text) .. '</span></div></div>'
    html[#html + 1] = '<div><div>' .. pc(item.server) .. ':' .. pc(item.port) .. '</div><div class="stargate-node-meta">SNI ' .. pc(item.sni ~= "" and item.sni or "-") .. '</div></div>'
    html[#html + 1] = '<div>' .. pc(tls_label) .. '</div>'
    html[#html + 1] = '<div class="stargate-node-actions-inline">'
    html[#html + 1] = '<button type="button" class="cbi-button cbi-button-apply" data-field="stargate_node_action" data-stargate-action="use" data-working="' .. pc(ui_text("Applying…", "切换中…")) .. '" data-node="' .. pc(item.id) .. '">' .. ui_text("Use this node", "使用此节点") .. '</button>'
    html[#html + 1] = '<button class="cbi-button" type="button" onclick="stargateEditNode(\'' .. jsq(item.id) .. '\',\'' .. jsq(item.type) .. '\',\'' .. jsq(item.label) .. '\',\'' .. jsq(item.server) .. '\',\'' .. jsq(item.port) .. '\',\'' .. jsq(item.sni) .. '\',\'' .. jsq(item.insecure) .. '\')">' .. ui_text("Edit", "编辑") .. '</button>'
    html[#html + 1] = '<button type="button" class="cbi-button cbi-button-remove" data-field="stargate_node_action" data-stargate-action="delete" data-working="' .. pc(ui_text("Deleting…", "删除中…")) .. '" data-confirm="' .. pc(ui_text("Delete this node?", "删除此节点？")) .. '" data-node="' .. pc(item.id) .. '">' .. ui_text("Delete", "删除") .. '</button>'
    html[#html + 1] = '</div></div>'
  end
  if #parsed_nodes == 0 then
    html[#html + 1] = '<div class="stargate-node-row"><div></div><div>' .. ui_text("No nodes yet", "还没有节点") .. '</div></div>'
  end

  -- Modal: Add Node
  html[#html + 1] = '<div id="stargate-add-node" class="stargate-node-modal" onclick="if(event.target===this)stargateCloseNodeModal(this)">'
  html[#html + 1] = '<div class="stargate-node-dialog">'
  html[#html + 1] = '<div class="stargate-node-dialog-head"><div class="stargate-node-dialog-title">' .. ui_text("Add node", "添加节点") .. '</div><button class="cbi-button stargate-node-x" type="button" aria-label="' .. close_label .. '" onclick="stargateCloseNodeModal(this)">&times;</button></div>'
  html[#html + 1] = '<div class="stargate-node-dialog-body">'
  html[#html + 1] = render_node_form_fields("add")
  html[#html + 1] = '<div class="stargate-node-dialog-actions"><button class="cbi-button" type="button" onclick="stargateCloseNodeModal(this)">' .. ui_text("Cancel", "取消") .. '</button><button class="cbi-button cbi-button-apply" id="stargate_btn_add_submit" type="submit" onclick="return stargateSubmitNodeModal(\'add\', this)">' .. ui_text("Add", "添加") .. '</button></div>'
  html[#html + 1] = '</div></div></div>'

  -- Modal: Add Link
  html[#html + 1] = '<div id="stargate-add-link" class="stargate-node-modal" onclick="if(event.target===this)stargateCloseNodeModal(this)">'
  html[#html + 1] = '<div class="stargate-node-dialog">'
  html[#html + 1] = '<div class="stargate-node-dialog-head"><div class="stargate-node-dialog-title">' .. ui_text("Add node by link", "通过链接添加节点") .. '</div><button class="cbi-button stargate-node-x" type="button" aria-label="' .. close_label .. '" onclick="stargateCloseNodeModal(this)">&times;</button></div>'
  html[#html + 1] = '<div class="stargate-node-dialog-body">'
  html[#html + 1] = '<div class="stargate-node-field"><label>' .. ui_text("Node link (anytls:// or vless://)", "节点链接（支持 anytls:// 或 vless://）") .. '</label>' ..
    '<textarea id="stargate_link_uri" name="link_uri" spellcheck="false" oninput="stargateInspectLink()" placeholder="' .. pc(ui_text("anytls://password@example.com:443/?sni=example.com#name or vless://uuid@example.com:443?security=reality&type=xhttp#name", "anytls://password@example.com:443/?sni=example.com#名称 或 vless://uuid@example.com:443?security=reality&type=xhttp#名称")) .. '"></textarea>' ..
    '<div class="stargate-link-hint">' .. ui_text("Supports anytls:// and vless:// links (Reality, TLS, TCP, WebSocket, gRPC, HTTP, HTTPUpgrade, XHTTP).", "支持导入 anytls:// 与 vless:// 分享链接（兼容 Reality / TLS / TCP / WS / gRPC / HTTP / HTTPUpgrade / XHTTP）。") .. '</div>' ..
    '<div id="stargate-link-detect" class="stargate-link-detect" role="status" aria-live="polite"></div>' ..
    '</div>'
  html[#html + 1] = '<div class="stargate-node-dialog-actions"><button class="cbi-button" type="button" onclick="stargateCloseNodeModal(this)">' .. ui_text("Cancel", "取消") .. '</button><button class="cbi-button cbi-button-apply" id="stargate_btn_link_submit" type="submit" onclick="return stargateSubmitLinkModal(this)">' .. ui_text("Add by link", "通过链接添加") .. '</button></div>'
  html[#html + 1] = '</div></div></div>'

  -- Modal: Edit Node
  html[#html + 1] = '<div id="stargate-edit-node" class="stargate-node-modal" onclick="if(event.target===this)stargateCloseNodeModal(this)">'
  html[#html + 1] = '<div class="stargate-node-dialog">'
  html[#html + 1] = '<div class="stargate-node-dialog-head"><div class="stargate-node-dialog-title">' .. ui_text("Edit node", "编辑节点") .. '</div><button class="cbi-button stargate-node-x" type="button" aria-label="' .. close_label .. '" onclick="stargateCloseNodeModal(this)">&times;</button></div>'
  html[#html + 1] = '<div class="stargate-node-dialog-body">'
  html[#html + 1] = '<div id="stargate-edit-loading" class="stargate-edit-loading" role="status" aria-live="polite"></div>'
  html[#html + 1] = render_node_form_fields("edit")
  html[#html + 1] = '<div class="stargate-node-dialog-actions"><button class="cbi-button" type="button" onclick="stargateCloseNodeModal(this)">' .. ui_text("Cancel", "取消") .. '</button><button class="cbi-button cbi-button-apply" id="stargate_btn_edit_submit" type="submit" onclick="return stargateSubmitNodeModal(\'edit\', this)">' .. ui_text("Save", "保存") .. '</button></div>'
  html[#html + 1] = '</div></div></div>'

  html[#html + 1] = '<script type="text/javascript">'
  html[#html + 1] = '//<![CDATA['
  html[#html + 1] = 'var stargateNodeDetailUrl=' .. js_literal(node_detail_url) .. ';'
  html[#html + 1] = 'var stargateMsgDetected=' .. js_literal(ui_text("Detected: ", "已识别：")) .. ';'
  html[#html + 1] = 'var stargateMsgInvalidLink=' .. js_literal(ui_text("Link must start with anytls:// or vless://", "链接须以 anytls:// 或 vless:// 开头")) .. ';'
  html[#html + 1] = 'var stargateMsgLoadingNode=' .. js_literal(ui_text("Loading node details…", "正在加载节点详情…")) .. ';'
  html[#html + 1] = 'var stargateMsgLoadFailed=' .. js_literal(ui_text("Failed to load full node details: ", "加载节点详情失败：")) .. ';'
  html[#html + 1] = 'var stargateMsgSubmitting=' .. js_literal(ui_text("Saving…", "提交中…")) .. ';'

  html[#html + 1] = 'function stargateOpenNodeModal(id){var n=document.getElementById(id);if(!n)return;n.className=n.className.replace(/\\s*stargate-node-modal-open/g,"")+" stargate-node-modal-open";var f=n.querySelector("input:not([type=hidden]),select,textarea,button");if(f&&f.focus)setTimeout(function(){f.focus();},40);}'
  html[#html + 1] = 'function stargateCloseNodeModal(el){var n=el;while(n&&(!n.className||String(n.className).indexOf("stargate-node-modal")<0)){n=n.parentNode;}if(n)n.className=n.className.replace(/\\s*stargate-node-modal-open/g,"");}'
  html[#html + 1] = 'function stargateSetValue(id,value){var n=document.getElementById(id);if(n)n.value=(value===undefined||value===null)?"":String(value);}'
  html[#html + 1] = 'function stargateSetFieldVisible(key,show){var el=document.querySelector("[data-sg-field=\\""+key+"\\"]");if(el)el.style.display=show?"":"none";}'

  html[#html + 1] = 'function stargateSyncProtoFields(prefix){'
  html[#html + 1] = '  var typeEl=document.getElementById("stargate_"+prefix+"_type");'
  html[#html + 1] = '  var secEl=document.getElementById("stargate_"+prefix+"_security");'
  html[#html + 1] = '  var trEl=document.getElementById("stargate_"+prefix+"_transport");'
  html[#html + 1] = '  var flowEl=document.getElementById("stargate_"+prefix+"_flow");'
  html[#html + 1] = '  var proto=(typeEl&&typeEl.value==="vless")?"vless":"anytls";'
  html[#html + 1] = '  var sec=secEl?(secEl.value||"reality"):"reality";'
  html[#html + 1] = '  var tr=trEl?(trEl.value||"tcp"):"tcp";'
  html[#html + 1] = '  var isVless=(proto==="vless");'
  html[#html + 1] = '  var needTlsMeta=(sec==="reality"||sec==="tls");'
  html[#html + 1] = '  var needPathHost=(tr==="ws"||tr==="http"||tr==="httpupgrade"||tr==="xhttp");'
  html[#html + 1] = '  var showFlow=isVless&&((needTlsMeta&&tr==="tcp")||(flowEl&&flowEl.value&&flowEl.value.trim()!==""));'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-password",!isVless);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-uuid",isVless);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-security",isVless);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-sni",!isVless||needTlsMeta);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-fp",isVless&&needTlsMeta);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-pbk",isVless&&sec==="reality");'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-sid",isVless&&sec==="reality");'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-transport",isVless);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-flow",showFlow);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-path",isVless&&needPathHost);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-host",isVless&&needPathHost);'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-service-name",isVless&&tr==="grpc");'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-xhttp-mode",isVless&&tr==="xhttp");'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-xhttp-extra",isVless&&tr==="xhttp");'
  html[#html + 1] = '  stargateSetFieldVisible(prefix+"-insecure",!isVless||(isVless&&sec==="tls"));'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateOpenAddNodeModal(){'
  html[#html + 1] = '  stargateSetValue("stargate_add_type","anytls");'
  html[#html + 1] = '  stargateSetValue("stargate_add_security","reality");'
  html[#html + 1] = '  stargateSetValue("stargate_add_fp","chrome");'
  html[#html + 1] = '  stargateSetValue("stargate_add_transport","tcp");'
  html[#html + 1] = '  stargateSetValue("stargate_add_xhttp_mode","auto");'
  html[#html + 1] = '  stargateSyncProtoFields("add");'
  html[#html + 1] = '  stargateOpenNodeModal("stargate-add-node");'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateOpenAddLinkModal(){'
  html[#html + 1] = '  stargateInspectLink();'
  html[#html + 1] = '  stargateOpenNodeModal("stargate-add-link");'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateParseLinkSummary(raw){'
  html[#html + 1] = '  var text=String(raw||"").trim();'
  html[#html + 1] = '  if(!text)return {empty:true,valid:false,text:""};'
  html[#html + 1] = '  var lower=text.toLowerCase();'
  html[#html + 1] = '  if(lower.indexOf("anytls://")===0){return {valid:true,text:"AnyTLS"};}'
  html[#html + 1] = '  if(lower.indexOf("vless://")===0){'
  html[#html + 1] = '    var parts=["VLESS"];'
  html[#html + 1] = '    var qIdx=text.indexOf("?");'
  html[#html + 1] = '    var hIdx=text.indexOf("#");'
  html[#html + 1] = '    var query=(qIdx>=0)?text.slice(qIdx+1,(hIdx>qIdx)?hIdx:text.length):"";'
  html[#html + 1] = '    var params={};'
  html[#html + 1] = '    query.split("&").forEach(function(pair){if(!pair)return;var eq=pair.indexOf("=");var k=(eq>=0?pair.slice(0,eq):pair).toLowerCase();var v=eq>=0?pair.slice(eq+1):"";try{v=decodeURIComponent(v.replace(/\\+/g," "));}catch(_e){}params[k]=v;});'
  html[#html + 1] = '    var sec=(params.security||"").toLowerCase();'
  html[#html + 1] = '    if(sec==="reality")parts.push("Reality");else if(sec==="tls")parts.push("TLS");'
  html[#html + 1] = '    var tr=(params.type||"").toLowerCase();'
  html[#html + 1] = '    var trMap={xhttp:"XHTTP",ws:"WS",grpc:"gRPC",http:"HTTP",httpupgrade:"HTTPUpgrade"};'
  html[#html + 1] = '    if(trMap[tr])parts.push(trMap[tr]);'
  html[#html + 1] = '    if(tr==="xhttp"&&params.mode)parts.push(params.mode);'
  html[#html + 1] = '    return {valid:true,text:parts.join(" · ")};'
  html[#html + 1] = '  }'
  html[#html + 1] = '  return {valid:false,text:stargateMsgInvalidLink};'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateInspectLink(){'
  html[#html + 1] = '  var area=document.getElementById("stargate_link_uri");'
  html[#html + 1] = '  var box=document.getElementById("stargate-link-detect");'
  html[#html + 1] = '  var btn=document.getElementById("stargate_btn_link_submit");'
  html[#html + 1] = '  if(!area||!box)return true;'
  html[#html + 1] = '  var info=stargateParseLinkSummary(area.value);'
  html[#html + 1] = '  if(info.empty){box.style.display="none";box.textContent="";box.className="stargate-link-detect";if(btn)btn.disabled=false;return false;}'
  html[#html + 1] = '  box.style.display="block";'
  html[#html + 1] = '  if(info.valid){box.className="stargate-link-detect";box.textContent=stargateMsgDetected+info.text;if(btn)btn.disabled=false;return true;}'
  html[#html + 1] = '  box.className="stargate-link-detect stargate-link-detect-err";box.textContent=info.text;if(btn)btn.disabled=true;return false;'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateSubmitLinkModal(btn){'
  html[#html + 1] = '  if(!stargateInspectLink()){var area=document.getElementById("stargate_link_uri");if(area&&area.focus)area.focus();return false;}'
  html[#html + 1] = '  document.getElementById("stargate_node_action").value="add-link";'
  html[#html + 1] = '  if(btn){btn.setAttribute("aria-busy","true");btn.textContent=stargateMsgSubmitting;}'
  html[#html + 1] = '  return true;'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateSubmitNodeModal(act,btn){'
  html[#html + 1] = '  document.getElementById("stargate_node_action").value=act;'
  html[#html + 1] = '  if(btn){btn.setAttribute("aria-busy","true");btn.textContent=stargateMsgSubmitting;}'
  html[#html + 1] = '  return true;'
  html[#html + 1] = '}'

  html[#html + 1] = 'var stargateEditSeq=0;'
  html[#html + 1] = 'function stargateEditNode(id,typeName,label,server,port,sni,insecure){'
  html[#html + 1] = '  var seq=++stargateEditSeq;'
  html[#html + 1] = '  var proto=(String(typeName||"").toLowerCase()==="vless")?"vless":"anytls";'
  html[#html + 1] = '  stargateSetValue("stargate_edit_id",id);'
  html[#html + 1] = '  stargateSetValue("stargate_edit_type",proto);'
  html[#html + 1] = '  stargateSetValue("stargate_edit_label",label);'
  html[#html + 1] = '  stargateSetValue("stargate_edit_server",server);'
  html[#html + 1] = '  stargateSetValue("stargate_edit_port",port);'
  html[#html + 1] = '  stargateSetValue("stargate_edit_sni",sni);'
  html[#html + 1] = '  stargateSetValue("stargate_edit_password","");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_uuid","");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_security","reality");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_fp","chrome");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_pbk","");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_sid","");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_flow","");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_transport","tcp");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_path","");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_host","");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_service_name","");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_xhttp_mode","auto");'
  html[#html + 1] = '  stargateSetValue("stargate_edit_xhttp_extra","");'
  html[#html + 1] = '  var c=document.getElementById("stargate_edit_insecure");if(c)c.checked=(String(insecure)==="1");'
  html[#html + 1] = '  stargateSyncProtoFields("edit");'
  html[#html + 1] = '  var loading=document.getElementById("stargate-edit-loading");'
  html[#html + 1] = '  var saveBtn=document.getElementById("stargate_btn_edit_submit");'
  html[#html + 1] = '  if(loading){loading.style.display="none";loading.textContent="";}'
  html[#html + 1] = '  if(saveBtn)saveBtn.disabled=false;'
  html[#html + 1] = '  stargateOpenNodeModal("stargate-edit-node");'
  html[#html + 1] = '  if(proto==="vless"){'
  html[#html + 1] = '    if(loading){loading.style.display="block";loading.textContent=stargateMsgLoadingNode;}'
  html[#html + 1] = '    if(saveBtn)saveBtn.disabled=true;'
  html[#html + 1] = '    fetch(stargateNodeDetailUrl+"?id="+encodeURIComponent(id),{credentials:"same-origin"})'
  html[#html + 1] = '      .then(function(r){return r.json();})'
  html[#html + 1] = '      .then(function(rv){'
  html[#html + 1] = '        if(seq!==stargateEditSeq)return;'
  html[#html + 1] = '        if(!rv||!rv.ok||!rv.node){throw new Error((rv&&rv.error)||"load error");}'
  html[#html + 1] = '        var n=rv.node;'
  html[#html + 1] = '        stargateSetValue("stargate_edit_type",(String(n.type||"vless").toLowerCase()==="vless")?"vless":"anytls");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_label",n.label||label);'
  html[#html + 1] = '        stargateSetValue("stargate_edit_server",n.server||server);'
  html[#html + 1] = '        stargateSetValue("stargate_edit_port",n.port||port);'
  html[#html + 1] = '        stargateSetValue("stargate_edit_sni",n.sni||"");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_security",n.security||"reality");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_fp",n.fp||"chrome");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_pbk",n.pbk||"");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_sid",n.sid||"");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_flow",n.flow||"");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_transport",n.transport||"tcp");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_path",n.path||"");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_host",n.host||"");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_service_name",n.service_name||"");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_xhttp_mode",n.xhttp_mode||"auto");'
  html[#html + 1] = '        stargateSetValue("stargate_edit_xhttp_extra",typeof n.xhttp_extra==="string"?n.xhttp_extra:(n.xhttp_extra?JSON.stringify(n.xhttp_extra):""));'
  html[#html + 1] = '        if(c)c.checked=(String(n.insecure)==="1"||n.insecure===true);'
  html[#html + 1] = '        stargateSyncProtoFields("edit");'
  html[#html + 1] = '        if(loading){loading.style.display="none";loading.textContent="";}'
  html[#html + 1] = '        if(saveBtn)saveBtn.disabled=false;'
  html[#html + 1] = '      })'
  html[#html + 1] = '      .catch(function(err){'
  html[#html + 1] = '        if(seq!==stargateEditSeq)return;'
  html[#html + 1] = '        if(loading){loading.style.display="block";loading.textContent=stargateMsgLoadFailed+(err&&err.message?err.message:String(err));}'
  html[#html + 1] = '        if(saveBtn)saveBtn.disabled=false;'
  html[#html + 1] = '      });'
  html[#html + 1] = '  }'
  html[#html + 1] = '}'

  html[#html + 1] = 'document.addEventListener("keydown",function(e){e=e||window.event;if(e.key==="Escape"||e.keyCode===27){var ns=document.querySelectorAll(".stargate-node-modal-open");for(var i=0;i<ns.length;i++)stargateCloseNodeModal(ns[i]);}});'
  html[#html + 1] = '//]]>'
  html[#html + 1] = '</script>'
  html[#html + 1] = '</div>'
  return table.concat(html, "\n")
end

-- Section 2: Inbound Ports (分流与入站端口)
inbound = m:section(NamedSection, "inbound", "inbound", ui_text("Inbound Ports", "分流与入站端口"))
inbound.description = ui_text("Global default inbound and dedicated proxy inbounds. Dedicated ports can be bound to specific egress nodes for device-specific routing.", "全局主入站与独立分流代理端口。独立分流端口可绑定至特定出口节点，实现局域网设备按端口分流。")
inbound.anonymous = true

-- Part 1: Main Inbound (全局默认)
main_bound = inbound:option(DummyValue, "_main_bound", ui_text("Main inbound node", "主入站绑定出口"))
main_bound.rawhtml = true
function main_bound.cfgvalue()
  local active_server = uci_get("node", "server", "")
  local active_port = uci_get("node", "server_port", "443")
  local active_label = uci_get("node", "label", "")
  local active_type = uci_get("node", "type", "anytls")
  local active_security = uci_get("node", "security", "")
  local active_transport = uci_get("node", "transport", "")
  if active_label == "" then active_label = active_server end
  if active_server == "" then
    return '<span style="color:#f87171">' .. ui_text("None (please add and select an active node above)", "未设置（请在上方添加并选择主节点）") .. '</span>'
  end
  local proto_text = common.protocol_badge(active_type, active_security, active_transport)
  return '<strong>' .. pc(active_label) .. '</strong> <span class="stargate-proto-badge' ..
    (active_type:lower() == "vless" and ' stargate-proto-vless' or '') .. '">' .. pc(proto_text) ..
    '</span> <span style="font-size:12px;opacity:.75">(' .. pc(active_server) .. ':' .. pc(active_port) .. ' · ' .. ui_text("Fixed binding: carries transparent proxy and default local proxy", "固定绑定：承载透明代理与本机默认代理") .. ')</span>'
end

socks_listen = inbound:option(Value, "socks_listen", ui_text("SOCKS listen", "SOCKS 监听地址"))
socks_listen.default = "127.0.0.1"

socks_port = inbound:option(Value, "socks_port", ui_text("SOCKS port", "SOCKS 端口"))
socks_port.datatype = "port"
socks_port.default = "10808"

http_listen = inbound:option(Value, "http_listen", ui_text("HTTP listen", "HTTP 监听地址"))
http_listen.default = "127.0.0.1"

http_port = inbound:option(Value, "http_port", ui_text("HTTP port", "HTTP 端口"))
http_port.datatype = "port"
http_port.default = "10809"

-- Part 2: Dedicated Inbound Ports (独立分流端口)
dedicated = inbound:option(DummyValue, "_dedicated", "")
dedicated.rawhtml = true
function dedicated.cfgvalue()
  local all_nodes = get_parsed_nodes()
  local next_ports = trim(sys.exec("/usr/share/stargate/stargate.sh node-next-ports 2>/dev/null"))
  local def_socks, def_http = next_ports:match("^([0-9]+)%s+([0-9]+)$")
  def_socks = def_socks or "10818"
  def_http = def_http or "10819"

  local dedicated_ports = {}
  for _, item in ipairs(all_nodes) do
    if item.enable_port == "1" then
      dedicated_ports[#dedicated_ports + 1] = item
    end
  end

  local port_probe_url = dispatcher.build_url("admin", "services", "stargate", "port_probe")
  local lbl_purpose = ui_text("Purpose / Protocol", "端口用途 / 协议")
  local lbl_listen = ui_text("Listen", "监听地址")
  local lbl_socks = ui_text("SOCKS Port", "SOCKS 端口")
  local lbl_http = ui_text("HTTP Port", "HTTP 端口")
  local lbl_bound = ui_text("Bound Node", "绑定出口节点")
  local lbl_actions = ui_text("Actions", "操作")

  local html = {
    '<div>',
    '<div class="stargate-port-head">',
    '<h3 style="margin:0;font-size:15px;font-weight:600">' .. ui_text("Dedicated Inbound Ports", "独立分流端口列表") .. '</h3>',
    '<button class="cbi-button cbi-button-add" type="button" onclick="stargateOpenAddPortModal(\'' .. jsq(def_socks) .. '\',\'' .. jsq(def_http) .. '\')">' .. ui_text("+ Add dedicated port", "+ 添加独立端口") .. '</button>',
    '</div>',
    '<div style="font-size:12px;opacity:.72;margin-bottom:12px">' .. ui_text("Assign dedicated LAN SOCKS/HTTP ports to specific nodes for device-specific routing without exposing unused nodes.", "为指定节点分配专属的 SOCKS/HTTP 端口，供局域网指定设备直接连接，无需将所有节点端口全部暴露。") .. '</div>',
    '<div class="stargate-table-wrap">',
    '<table class="stargate-port-table">',
    '<thead><tr><th>' .. pc(lbl_purpose) .. '</th><th>' .. pc(lbl_listen) .. '</th><th>' .. pc(lbl_socks) .. '</th><th>' .. pc(lbl_http) .. '</th><th>' .. pc(lbl_bound) .. '</th><th style="text-align:right">' .. pc(lbl_actions) .. '</th></tr></thead>',
    '<tbody>'
  }

  if #dedicated_ports == 0 then
    html[#html + 1] = '<tr><td colspan="6" class="stargate-port-empty" style="text-align:center;opacity:.6;padding:16px">' .. ui_text("No dedicated ports configured yet.", "尚未配置独立分流端口。需要给局域网设备单独分流时可点击上方添加。") .. '</td></tr>'
  else
    for _, dp in ipairs(dedicated_ports) do
      local purpose = dp.port_label ~= "" and dp.port_label or dp.label
      local proto_text = common.protocol_badge(dp.type, dp.security, dp.transport)
      local proto_cls = (dp.type:lower() == "vless") and "stargate-proto-badge stargate-proto-vless" or "stargate-proto-badge"
      local probe_proto = (dp.http_port ~= "") and "http" or "socks"
      local probe_port = (dp.http_port ~= "") and dp.http_port or dp.socks_port
      local res_id = "stargate-port-probe-" .. dp.id

      html[#html + 1] = '<tr>'
      html[#html + 1] = '<td data-label="' .. pc(lbl_purpose) .. '"><span><strong>' .. pc(purpose) .. '</strong> <span class="' .. proto_cls .. '">' .. pc(proto_text) .. '</span></span></td>'
      html[#html + 1] = '<td data-label="' .. pc(lbl_listen) .. '"><code>' .. pc(dp.listen ~= "" and dp.listen or "0.0.0.0") .. '</code></td>'
      html[#html + 1] = '<td data-label="' .. pc(lbl_socks) .. '">' .. (dp.socks_port ~= "" and ('<span class="stargate-port-badge">' .. pc(dp.socks_port) .. '</span>') or "-") .. '</td>'
      html[#html + 1] = '<td data-label="' .. pc(lbl_http) .. '">' .. (dp.http_port ~= "" and ('<span class="stargate-port-badge">' .. pc(dp.http_port) .. '</span>') or "-") .. '</td>'
      html[#html + 1] = '<td data-label="' .. pc(lbl_bound) .. '"><span><strong>' .. pc(dp.label) .. '</strong> <span style="font-size:11px;opacity:.7">(' .. pc(dp.server) .. ':' .. pc(dp.port) .. ')</span></span></td>'
      html[#html + 1] = '<td data-label="' .. pc(lbl_actions) .. '">'
      html[#html + 1] = '<div class="stargate-port-actions">'
      if probe_port ~= "" then
        html[#html + 1] = '<button type="button" class="cbi-button" onclick="stargateCopyProxy(this,\'' .. jsq(dp.http_port) .. '\',\'' .. jsq(dp.socks_port) .. '\')">' .. ui_text("Copy address", "复制地址") .. '</button>'
        html[#html + 1] = '<button type="button" class="cbi-button" onclick="stargateProbePort(this,\'' .. jsq(probe_proto) .. '\',\'' .. jsq(probe_port) .. '\',\'' .. jsq(res_id) .. '\')">' .. ui_text("Test", "测试连通") .. '</button>'
      end
      html[#html + 1] = '<button type="button" class="cbi-button" onclick="stargateEditPortModal(\'' .. jsq(dp.id) .. '\',\'' .. jsq(dp.socks_port) .. '\',\'' .. jsq(dp.http_port) .. '\',\'' .. jsq(dp.listen) .. '\',\'' .. jsq(dp.port_label) .. '\')">' .. ui_text("Edit", "编辑") .. '</button>'
      html[#html + 1] = '<button type="button" class="cbi-button cbi-button-remove" data-field="stargate_node_action" data-stargate-action="port-remove" data-working="' .. pc(ui_text("Removing…", "移除中…")) .. '" data-confirm="' .. pc(ui_text("Remove dedicated port for this node?", "移除此节点的独立端口？")) .. '" data-port-node="' .. pc(dp.id) .. '">' .. ui_text("Delete", "删除") .. '</button>'
      html[#html + 1] = '</div>'
      html[#html + 1] = '<div id="' .. pc(res_id) .. '" class="stargate-port-probe-res" aria-live="polite"></div>'
      html[#html + 1] = '</td>'
      html[#html + 1] = '</tr>'
    end
  end
  html[#html + 1] = '</tbody></table></div>'

  -- Modal: Dedicated Port
  local node_options = {}
  for _, item in ipairs(all_nodes) do
    local is_assigned = (item.enable_port == "1")
    local suffix = is_assigned and (" (" .. ui_text("Configured", "已配置端口") .. ")") or ""
    local proto_text = common.protocol_badge(item.type, item.security, item.transport)
    node_options[#node_options + 1] = '<option value="' .. pc(item.id) .. '" data-assigned="' .. (is_assigned and "1" or "0") .. '">' .. pc(item.label) .. ' [' .. pc(proto_text) .. '] (' .. pc(item.server) .. ')' .. suffix .. '</option>'
  end
  local node_options_html = table.concat(node_options, "")

  html[#html + 1] = '<div id="stargate-port-modal" class="stargate-node-modal" onclick="if(event.target===this)stargateCloseNodeModal(this)">'
  html[#html + 1] = '<div class="stargate-node-dialog">'
  html[#html + 1] = '<div class="stargate-node-dialog-head"><div class="stargate-node-dialog-title" id="stargate-port-modal-title">' .. ui_text("Configure dedicated port", "配置独立端口") .. '</div><button class="cbi-button stargate-node-x" type="button" aria-label="' .. close_label .. '" onclick="stargateCloseNodeModal(this)">&times;</button></div>'
  html[#html + 1] = '<div class="stargate-node-dialog-body">'
  html[#html + 1] = '<div class="stargate-node-grid">'
  html[#html + 1] = '<div class="stargate-node-field"><label>' .. ui_text("Port purpose / remark", "端口用途 / 备注") .. '</label><input id="stargate_input_port_label" name="port_label" placeholder="' .. pc(ui_text("e.g. Living room TV / Workstation", "例如：客厅电视 / 工作机")) .. '" /></div>'
  html[#html + 1] = '<div class="stargate-node-field"><label>' .. ui_text("Bind egress node", "绑定出口节点") .. '</label><select id="stargate_port_node_select" onchange="stargateOnPortNodeChange(this)">' .. node_options_html .. '</select></div>'
  html[#html + 1] = '<div class="stargate-node-field"><label>' .. ui_text("Dedicated SOCKS port", "独立 SOCKS 端口") .. '</label><input id="stargate_input_port_socks" name="port_socks" oninput="stargateCheckPortConflict()" placeholder="' .. pc(def_socks) .. '" /></div>'
  html[#html + 1] = '<div class="stargate-node-field"><label>' .. ui_text("Dedicated HTTP port", "独立 HTTP 端口") .. '</label><input id="stargate_input_port_http" name="port_http" oninput="stargateCheckPortConflict()" placeholder="' .. pc(def_http) .. '" /></div>'
  html[#html + 1] = '<div class="stargate-node-field" style="grid-column:1/-1"><label>' .. ui_text("Listen address", "监听地址") .. '</label><input id="stargate_input_port_listen" name="port_listen" value="0.0.0.0" /><div class="stargate-node-meta">' .. ui_text("0.0.0.0 listens on every interface (LAN accessible); 127.0.0.1 is local only. Keep WAN input closed in the firewall.", "0.0.0.0 会监听所有接口供局域网设备使用（推荐），127.0.0.1 仅本机可用。请保持防火墙 WAN 入站关闭。") .. '</div></div>'
  html[#html + 1] = '<div id="stargate_port_conflict_warn" style="display:none;color:#f87171;font-size:12px;margin-top:4px;grid-column:1/-1"></div>'
  html[#html + 1] = '</div>'
  html[#html + 1] = '<div class="stargate-node-dialog-actions"><button class="cbi-button" type="button" onclick="stargateCloseNodeModal(this)">' .. ui_text("Cancel", "取消") .. '</button><button class="cbi-button cbi-button-apply" id="stargate_btn_port_save" type="submit" onclick="return stargateSubmitNodeModal(\'port-set\', this)">' .. ui_text("Save", "保存") .. '</button></div>'
  html[#html + 1] = '</div></div></div>'

  -- Client-side JavaScript for Dedicated Ports
  local existing_ports_json = {}
  for _, item in ipairs(all_nodes) do
    if item.enable_port == "1" then
      existing_ports_json[#existing_ports_json + 1] = string.format(
        '{id:%s,label:%s,socks:%s,http:%s}',
        js_literal(item.id),
        js_literal(item.label),
        js_literal(item.socks_port or ""),
        js_literal(item.http_port or "")
      )
    end
  end

  html[#html + 1] = '<script type="text/javascript">'
  html[#html + 1] = '//<![CDATA['
  html[#html + 1] = 'var stargateExistingPorts=[' .. table.concat(existing_ports_json, ",") .. '];'
  html[#html + 1] = 'var stargateAllNodesCount=' .. #all_nodes .. ';'
  html[#html + 1] = 'var stargatePortProbeUrl=' .. js_literal(port_probe_url) .. ';'
  html[#html + 1] = 'var stargateMsgCopied=' .. js_literal(ui_text("Copied", "已复制")) .. ';'
  html[#html + 1] = 'var stargateMsgCopyFailed=' .. js_literal(ui_text("Copy failed", "复制失败")) .. ';'
  html[#html + 1] = 'var stargateMsgTesting=' .. js_literal(ui_text("Testing…", "测速中…")) .. ';'
  html[#html + 1] = 'var stargateMsgProbeFailed=' .. js_literal(ui_text("Probe failed", "测试失败")) .. ';'

  html[#html + 1] = 'function stargateCopyText(text){'
  html[#html + 1] = '  if(navigator.clipboard&&window.isSecureContext){return navigator.clipboard.writeText(text).then(function(){return true;}).catch(function(){return stargateFallbackCopy(text);});}'
  html[#html + 1] = '  return Promise.resolve(stargateFallbackCopy(text));'
  html[#html + 1] = '}'
  html[#html + 1] = 'function stargateFallbackCopy(text){'
  html[#html + 1] = '  var ta=document.createElement("textarea");'
  html[#html + 1] = '  ta.value=text;ta.setAttribute("readonly","");ta.style.position="fixed";ta.style.top="-9999px";ta.style.left="-9999px";'
  html[#html + 1] = '  document.body.appendChild(ta);ta.select();ta.setSelectionRange(0,text.length);'
  html[#html + 1] = '  var ok=false;try{ok=document.execCommand("copy");}catch(_e){ok=false;}'
  html[#html + 1] = '  document.body.removeChild(ta);return ok;'
  html[#html + 1] = '}'
  html[#html + 1] = 'function stargateCopyProxy(btn,httpPort,socksPort){'
  html[#html + 1] = '  var host=window.location.hostname||"127.0.0.1";'
  html[#html + 1] = '  if(host.indexOf(":")>=0&&host.charAt(0)!=="[")host="["+host+"]";'
  html[#html + 1] = '  var url=httpPort?("http://"+host+":"+httpPort):(socksPort?("socks5://"+host+":"+socksPort):"");'
  html[#html + 1] = '  if(!url)return;'
  html[#html + 1] = '  var orig=btn.dataset.origLabel||btn.textContent;btn.dataset.origLabel=orig;'
  html[#html + 1] = '  stargateCopyText(url).then(function(ok){'
  html[#html + 1] = '    btn.textContent=ok?stargateMsgCopied:stargateMsgCopyFailed;'
  html[#html + 1] = '    btn.title=url;'
  html[#html + 1] = '    setTimeout(function(){btn.textContent=orig;},1800);'
  html[#html + 1] = '  });'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateFormatProbeOutput(raw){'
  html[#html + 1] = '  var text=String(raw||"").trim();'
  html[#html + 1] = '  var m=text.match(/^OK\\s+(\\d+)\\s+([0-9.]+ms)$/i);'
  html[#html + 1] = '  if(m)return "OK "+m[1]+" · "+m[2];'
  html[#html + 1] = '  return text;'
  html[#html + 1] = '}'
  html[#html + 1] = 'function stargateProbePort(btn,proto,port,resId){'
  html[#html + 1] = '  if(btn.disabled)return;'
  html[#html + 1] = '  var resEl=document.getElementById(resId);'
  html[#html + 1] = '  var orig=btn.dataset.origLabel||btn.textContent;btn.dataset.origLabel=orig;'
  html[#html + 1] = '  btn.disabled=true;btn.setAttribute("aria-busy","true");btn.textContent=stargateMsgTesting;'
  html[#html + 1] = '  if(resEl){resEl.className="stargate-port-probe-res";resEl.textContent=stargateMsgTesting;}'
  html[#html + 1] = '  var controller=(typeof AbortController==="function")?new AbortController():null;'
  html[#html + 1] = '  var timer=controller?setTimeout(function(){controller.abort();},15000):null;'
  html[#html + 1] = '  var opts={credentials:"same-origin"};if(controller)opts.signal=controller.signal;'
  html[#html + 1] = '  fetch(stargatePortProbeUrl+"?proto="+encodeURIComponent(proto)+"&port="+encodeURIComponent(port),opts)'
  html[#html + 1] = '    .then(function(r){return r.json();})'
  html[#html + 1] = '    .then(function(rv){'
  html[#html + 1] = '      var ok=Boolean(rv&&rv.ok);'
  html[#html + 1] = '      var msg=stargateFormatProbeOutput((rv&&rv.output)||"");'
  html[#html + 1] = '      if(!msg)msg=ok?"OK":stargateMsgProbeFailed;'
  html[#html + 1] = '      if(resEl){resEl.className="stargate-port-probe-res "+(ok?"stargate-port-probe-ok":"stargate-port-probe-err");resEl.textContent=msg;}'
  html[#html + 1] = '    })'
  html[#html + 1] = '    .catch(function(){'
  html[#html + 1] = '      if(resEl){resEl.className="stargate-port-probe-res stargate-port-probe-err";resEl.textContent=stargateMsgProbeFailed;}'
  html[#html + 1] = '    })'
  html[#html + 1] = '    .finally(function(){'
  html[#html + 1] = '      if(timer)clearTimeout(timer);'
  html[#html + 1] = '      btn.disabled=false;btn.removeAttribute("aria-busy");btn.textContent=orig;'
  html[#html + 1] = '    });'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateOnPortNodeChange(sel){'
  html[#html + 1] = '  stargateSetValue("stargate_port_node_id", sel.value);'
  html[#html + 1] = '  stargateCheckPortConflict();'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateCheckPortConflict(){'
  html[#html + 1] = '  var socks = (document.getElementById("stargate_input_port_socks").value || "").trim();'
  html[#html + 1] = '  var http = (document.getElementById("stargate_input_port_http").value || "").trim();'
  html[#html + 1] = '  var warn = document.getElementById("stargate_port_conflict_warn");'
  html[#html + 1] = '  var saveBtn = document.getElementById("stargate_btn_port_save");'
  html[#html + 1] = '  var origNode = (document.getElementById("stargate_port_orig_node_id").value || "").trim();'
  html[#html + 1] = '  var err = "";'
  html[#html + 1] = '  if(!socks && !http){ err = ' .. js_literal(ui_text("At least one port (SOCKS or HTTP) is required.", "至少需要填入一个端口（SOCKS 或 HTTP）。")) .. '; }'
  html[#html + 1] = '  else if(socks && http && socks === http){ err = ' .. js_literal(ui_text("SOCKS and HTTP ports cannot be the same.", "SOCKS 端口与 HTTP 端口不能相同。")) .. '; }'
  html[#html + 1] = '  var portsToCheck = [];'
  html[#html + 1] = '  if(socks){ var sNum = Number(socks); if(!/^[1-9][0-9]*$/.test(socks) || sNum > 65535){ err = ' .. js_literal(ui_text("Invalid SOCKS port (1-65535).", "SOCKS 端口无效（必须为 1-65535）。")) .. '; } else { portsToCheck.push({port: socks, name: "SOCKS"}); } }'
  html[#html + 1] = '  if(http){ var hNum = Number(http); if(!/^[1-9][0-9]*$/.test(http) || hNum > 65535){ err = ' .. js_literal(ui_text("Invalid HTTP port (1-65535).", "HTTP 端口无效（必须为 1-65535）。")) .. '; } else { portsToCheck.push({port: http, name: "HTTP"}); } }'
  html[#html + 1] = '  if(!err){'
  html[#html + 1] = '    var mainSocks = ' .. js_literal(uci_get("inbound", "socks_port", "10808")) .. ';'
  html[#html + 1] = '    var mainHttp = ' .. js_literal(uci_get("inbound", "http_port", "10809")) .. ';'
  html[#html + 1] = '    var transPort = ' .. js_literal(uci_get("inbound", "transparent_port", "12345")) .. ';'
  html[#html + 1] = '    var dnsPort = ' .. js_literal(uci_get("dns", "hijack_port", "1053")) .. ';'
  html[#html + 1] = '    var reserved = {};'
  html[#html + 1] = '    reserved[mainSocks] = ' .. js_literal(ui_text("Main SOCKS", "主 SOCKS 端口")) .. ';'
  html[#html + 1] = '    reserved[mainHttp] = ' .. js_literal(ui_text("Main HTTP", "主 HTTP 端口")) .. ';'
  html[#html + 1] = '    reserved[transPort] = ' .. js_literal(ui_text("Transparent proxy", "透明代理端口")) .. ';'
  html[#html + 1] = '    reserved[dnsPort] = ' .. js_literal(ui_text("DNS hijack", "DNS 劫持端口")) .. ';'
  html[#html + 1] = '    var portPrefix = ' .. js_literal(ui_text("Port ", "端口 ")) .. ';'
  html[#html + 1] = '    var conflictMid = ' .. js_literal(ui_text(" conflicts with ", " 与 ")) .. ';'
  html[#html + 1] = '    var conflictEnd = ' .. js_literal(ui_text(".", " 冲突。")) .. ';'
  html[#html + 1] = '    var occupiedMid = ' .. js_literal(ui_text(" is already occupied by node [", " 已被节点 [")) .. ';'
  html[#html + 1] = '    var occupiedEnd = ' .. js_literal(ui_text("].", "] 占用。")) .. ';'
  html[#html + 1] = '    for(var i=0; i<portsToCheck.length; i++){'
  html[#html + 1] = '      var p = portsToCheck[i].port;'
  html[#html + 1] = '      if(reserved[p]){ err = portPrefix + p + conflictMid + reserved[p] + conflictEnd; break; }'
  html[#html + 1] = '      for(var j=0; j<stargateExistingPorts.length; j++){'
  html[#html + 1] = '        var ep = stargateExistingPorts[j];'
  html[#html + 1] = '        if(ep.id === origNode) continue;'
  html[#html + 1] = '        if(ep.socks === p || ep.http === p){ err = portPrefix + p + occupiedMid + ep.label + occupiedEnd; break; }'
  html[#html + 1] = '      }'
  html[#html + 1] = '      if(err) break;'
  html[#html + 1] = '    }'
  html[#html + 1] = '  }'
  html[#html + 1] = '  if(err){ warn.textContent = err; warn.style.display = "block"; if(saveBtn) saveBtn.disabled = true; }'
  html[#html + 1] = '  else { warn.textContent = ""; warn.style.display = "none"; if(saveBtn) saveBtn.disabled = false; }'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateOpenAddPortModal(defSocks, defHttp){'
  html[#html + 1] = '  if(stargateAllNodesCount === 0){ alert(' .. js_literal(ui_text("Please add a node above first.", "请先在上方添加节点。")) .. '); return; }'
  html[#html + 1] = '  stargateSetValue("stargate_port_node_id", "");'
  html[#html + 1] = '  stargateSetValue("stargate_port_orig_node_id", "");'
  html[#html + 1] = '  var sel = document.getElementById("stargate_port_node_select");'
  html[#html + 1] = '  var availableCount = 0; var firstVal = "";'
  html[#html + 1] = '  if(sel){'
  html[#html + 1] = '    for(var i=0; i<sel.options.length; i++){'
  html[#html + 1] = '      var opt = sel.options[i];'
  html[#html + 1] = '      var assigned = opt.getAttribute("data-assigned") === "1";'
  html[#html + 1] = '      opt.disabled = assigned;'
  html[#html + 1] = '      if(!assigned){ availableCount++; if(!firstVal) firstVal = opt.value; }'
  html[#html + 1] = '    }'
  html[#html + 1] = '    if(availableCount === 0){ alert(' .. js_literal(ui_text("All nodes already have dedicated ports assigned. You can edit existing ports or add a new node first.", "所有节点均已分配独立端口。如需更改请编辑已有端口，或先在上方添加新节点。")) .. '); return; }'
  html[#html + 1] = '    sel.value = firstVal;'
  html[#html + 1] = '    stargateSetValue("stargate_port_node_id", firstVal);'
  html[#html + 1] = '  }'
  html[#html + 1] = '  stargateSetValue("stargate_input_port_label", "");'
  html[#html + 1] = '  stargateSetValue("stargate_input_port_socks", defSocks || "");'
  html[#html + 1] = '  stargateSetValue("stargate_input_port_http", defHttp || "");'
  html[#html + 1] = '  stargateSetValue("stargate_input_port_listen", "0.0.0.0");'
  html[#html + 1] = '  var t = document.getElementById("stargate-port-modal-title");'
  html[#html + 1] = '  if(t) t.textContent = ' .. js_literal(ui_text("Add dedicated port", "添加独立端口")) .. ';'
  html[#html + 1] = '  stargateCheckPortConflict();'
  html[#html + 1] = '  stargateOpenNodeModal("stargate-port-modal");'
  html[#html + 1] = '}'

  html[#html + 1] = 'function stargateEditPortModal(nodeId, socks, http, listen, portLabel){'
  html[#html + 1] = '  stargateSetValue("stargate_port_node_id", nodeId);'
  html[#html + 1] = '  stargateSetValue("stargate_port_orig_node_id", nodeId);'
  html[#html + 1] = '  var sel = document.getElementById("stargate_port_node_select");'
  html[#html + 1] = '  if(sel){'
  html[#html + 1] = '    for(var i=0; i<sel.options.length; i++){'
  html[#html + 1] = '      var opt = sel.options[i];'
  html[#html + 1] = '      var assigned = (opt.getAttribute("data-assigned") === "1") && (opt.value !== nodeId);'
  html[#html + 1] = '      opt.disabled = assigned;'
  html[#html + 1] = '    }'
  html[#html + 1] = '    sel.value = nodeId;'
  html[#html + 1] = '  }'
  html[#html + 1] = '  stargateSetValue("stargate_input_port_label", portLabel || "");'
  html[#html + 1] = '  stargateSetValue("stargate_input_port_socks", socks || "");'
  html[#html + 1] = '  stargateSetValue("stargate_input_port_http", http || "");'
  html[#html + 1] = '  stargateSetValue("stargate_input_port_listen", listen || "0.0.0.0");'
  html[#html + 1] = '  var t = document.getElementById("stargate-port-modal-title");'
  html[#html + 1] = '  if(t) t.textContent = ' .. js_literal(ui_text("Edit dedicated port", "编辑独立端口")) .. ';'
  html[#html + 1] = '  stargateCheckPortConflict();'
  html[#html + 1] = '  stargateOpenNodeModal("stargate-port-modal");'
  html[#html + 1] = '}'
  html[#html + 1] = '//]]>'
  html[#html + 1] = '</script>'
  html[#html + 1] = '</div>'
  return table.concat(html, "\n")
end

return m
