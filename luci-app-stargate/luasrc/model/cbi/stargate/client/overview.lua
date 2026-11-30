local sys = require "luci.sys"
local dispatcher = require "luci.dispatcher"
local fs = require "nixio.fs"
local common = require "luci.model.stargate.common"
local text = common.ui_text
local pc = common.pc

local ok_cfg, cfg = pcall(require, "luci.config")
local resource = (ok_cfg and cfg and cfg.main and cfg.main.resourcebase) or "/luci-static/resources"

m = Map("stargate", "Stargate")
common.prepare_map(m)
s = m:section(NamedSection, "global", "global", text("Overview", "概览"))
s.anonymous = true
local dashboard = s:option(DummyValue, "_dashboard", "")
dashboard.rawhtml = true
function dashboard.cfgvalue()
  local status = common.read_status_json(true)
  local running = (status.service == "running") or (sys.call("/etc/init.d/stargate status >/dev/null 2>&1") == 0)
  local node_server = common.uci_get("stargate", "node", "server", "")
  local node_password = common.uci_get("stargate", "node", "password", "")
  local node_uuid = common.uci_get("stargate", "node", "uuid", "")
  local ready = (status.node_ready == true) or (node_server ~= "" and (node_password ~= "" or node_uuid ~= ""))
  local version = tostring(status.singbox or ""):match("version%s+(%S+)")
  if not version or version == "" then
    local bin = common.uci_get("stargate", "global", "singbox_bin", "/usr/bin/sing-box")
    version = common.trim(sys.exec(common.shellquote(bin) .. " version 2>/dev/null | head -1")):match("version%s+(%S+)") or "—"
  end
  local result = {
    '<link rel="stylesheet" href="' .. pc(resource) .. '/stargate-overview.css?v=3" />',
    '<script src="' .. pc(resource) .. '/stargate-overview.js?v=2" defer></script>',
    '<div class="sg-overview" data-probe-url="' .. pc(dispatcher.build_url("admin", "services", "stargate", "connect_status")) .. '">',
    '<div class="sg-summary"><span class="sg-runtime"><span class="sg-dot ' .. (running and 'sg-dot-on' or '') .. '"></span>' .. text(running and "Running" or "Stopped", running and "运行中" or "未运行") .. '</span><span class="sg-version">sing-box ' .. pc(version) .. '</span></div>',
    ready and '' or '<a class="sg-empty" href="' .. pc(dispatcher.build_url("admin", "services", "stargate", "node")) .. '">' .. text("Add and select a node", "添加并选择节点") .. '</a>',
  }

  if status.xray_required == true then
    local xray_bin = tostring(status.xray_bin or "/usr/bin/xray")
    if xray_bin == "" then xray_bin = "/usr/bin/xray" end
    local xray_svc = tostring(status.xray_service or ""):lower()
    local xray_dot = ""
    local xray_state = text("Stopped", "已停止")
    if xray_svc == "running" then
      xray_dot = "sg-dot-on"
      xray_state = text("Running", "运行中")
    elseif xray_svc == "missing" or xray_svc == "not_installed" or not fs.access(xray_bin) then
      xray_dot = "sg-dot-err"
      xray_state = text("Not installed", "未安装")
    end
    result[#result + 1] = '<div class="sg-xray-row"><span class="sg-xray-label">' .. text("Xray helper core", "Xray 辅助核心") .. '</span><span class="sg-xray-state"><span class="sg-dot ' .. xray_dot .. '"></span>' .. pc(xray_state) .. '</span></div>'
  end

  local aux_items = {}
  if type(status.aux_nodes) == "table" then
    for _, aux in ipairs(status.aux_nodes) do
      if type(aux) == "table" then
        aux_items[#aux_items + 1] = {
          socks_port = tostring(aux.socks_port or ""),
          http_port = tostring(aux.http_port or ""),
          port_label = tostring(aux.port_label or ""),
          label = tostring(aux.label or ""),
          type = tostring(aux.type or "anytls"),
          security = tostring(aux.security or ""),
          transport = tostring(aux.transport or "")
        }
      end
    end
  else
    local node_rows = sys.exec("/usr/share/stargate/stargate.sh node-list 2>/dev/null")
    for line in node_rows:gmatch("[^\r\n]+") do
      local item = common.parse_node_line(line)
      if item and item.enable_port == "1" then
        aux_items[#aux_items + 1] = item
      end
    end
  end

  local aux_chips = {}
  for _, aux in ipairs(aux_items) do
    local port_text = ""
    if aux.socks_port ~= "" and aux.http_port ~= "" then
      port_text = aux.socks_port .. "/" .. aux.http_port
    elseif aux.socks_port ~= "" then
      port_text = "SOCKS " .. aux.socks_port
    elseif aux.http_port ~= "" then
      port_text = "HTTP " .. aux.http_port
    end
    if port_text ~= "" then
      local name_text = (aux.port_label ~= "") and aux.port_label or aux.label
      local proto_text = common.protocol_badge(aux.type, aux.security, aux.transport)
      aux_chips[#aux_chips + 1] = '<span class="sg-aux-chip">' ..
        '<span class="sg-aux-ports">' .. pc(port_text) .. '</span>' ..
        (name_text ~= "" and ('<span class="sg-aux-sep">·</span><span class="sg-aux-name">' .. pc(name_text) .. '</span>') or '') ..
        '<span class="sg-aux-sep">·</span><span class="sg-aux-proto">' .. pc(proto_text) .. '</span>' ..
        '</span>'
    end
  end
  if #aux_chips > 0 then
    result[#result + 1] = '<div class="sg-aux-section"><div class="sg-aux-title">' .. text("Dedicated proxy ports", "独立分流端口") .. '</div><div class="sg-aux-chips">' .. table.concat(aux_chips, "") .. '</div></div>'
  end

  result[#result + 1] = '<div class="sg-probes" aria-label="' .. text("Proxy connectivity", "代理连通性") .. '">'
  for _, item in ipairs({{"baidu", text("Baidu", "百度")}, {"google", text("Google", "谷歌")}, {"github", "GitHub"}}) do
    result[#result + 1] = '<button type="button" class="sg-probe" data-target="' .. item[1] .. '" data-checking="' .. pc(text("Checking…", "检测中…")) .. '" data-failed="' .. pc(text("Failed", "未连通")) .. '"><span>' .. item[2] .. '</span><span class="sg-probe-result" aria-live="polite">' .. text("Check", "检测") .. '</span></button>'
  end
  result[#result + 1] = '</div></div>'
  return table.concat(result, "\n")
end

local enabled = s:option(Flag, "enabled", text("Enable Stargate", "启用 Stargate"))
enabled.default = "0"
enabled.rmempty = false
local inbound = m:section(NamedSection, "inbound", "inbound", text("Traffic", "流量接管"))
inbound.anonymous = true
local transparent = inbound:option(Flag, "transparent_proxy", text("LAN proxy", "局域网代理"))
transparent.default = "0"
transparent.rmempty = false
local netbird = inbound:option(Flag, "netbird_proxy", text("NetBird exit proxy", "NetBird 出口代理"))
netbird.default = "1"
netbird.rmempty = false
netbird:depends("transparent_proxy", "1")
return m
