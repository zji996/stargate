local util = require "luci.util"

local M = {}

function M.prepare_map(map)
  local section = map:section(require("luci.cbi").SimpleSection)
  section.template = "stargate/common"
end

function M.action(name)
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  if http.getenv("REQUEST_METHOD") ~= "POST" then return nil end
  local token = dispatcher.context.authtoken
  if type(token) ~= "string" or token == "" or http.formvalue("token") ~= token then return nil end
  return http.formvalue(name)
end

function M.trim(value)
  return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function is_zh_lang(value)
  if type(value) ~= "string" or value == "" then return false end
  local lower = value:lower():gsub("_", "-")
  return lower == "zh" or lower:match("^zh%-") ~= nil
end

local function accept_language_prefers_zh(header)
  if type(header) ~= "string" or header == "" then return false end
  local best_q = -1
  local best_zh = false
  for part in header:gmatch("[^,]+") do
    local tag, params = part:match("^%s*([^;%s]+)%s*(.*)$")
    if tag and tag ~= "" then
      local q = 1.0
      local q_str = params and params:match(";%s*q=([0-9%.]+)")
      if q_str then
        q = tonumber(q_str) or 0
      end
      if q > best_q then
        best_q = q
        best_zh = is_zh_lang(tag)
      end
    end
  end
  return best_zh
end

local function request_is_zh()
  local ok_disp, dispatcher = pcall(require, "luci.dispatcher")
  local ctx = (ok_disp and type(dispatcher) == "table" and type(dispatcher.context) == "table")
    and dispatcher.context or nil
  if ctx and ctx._stargate_is_zh ~= nil then
    return ctx._stargate_is_zh
  end

  local lang = ""
  local ok_uci, uci_mod = pcall(require, "luci.model.uci")
  if ok_uci and uci_mod and uci_mod.cursor then
    local cursor = uci_mod.cursor()
    if cursor then
      lang = M.trim(cursor:get("luci", "main", "lang") or "")
    end
  end

  local zh = false
  if lang == "" or lang == "auto" then
    local ok_http, http = pcall(require, "luci.http")
    local accept = (ok_http and http and http.getenv) and (http.getenv("HTTP_ACCEPT_LANGUAGE") or "") or ""
    zh = accept_language_prefers_zh(accept)
  else
    zh = is_zh_lang(lang)
  end

  if ctx then
    ctx._stargate_is_zh = zh
  end
  return zh
end

function M.ui_text(en, zh)
  if request_is_zh() then
    return zh
  end
  return en
end

function M.uci_get(config, section, option, default)
  local ok_uci, uci_mod = pcall(require, "luci.model.uci")
  if ok_uci and uci_mod and uci_mod.cursor then
    local cursor = uci_mod.cursor()
    if cursor then
      local value = cursor:get(config, section, option)
      if value ~= nil then
        value = M.trim(value)
        if value ~= "" then
          return value
        end
      end
    end
  end
  return default or ""
end

function M.pc(value)
  return util.pcdata(value or "")
end

function M.shellquote(value)
  return "'" .. tostring(value or ""):gsub("'", "'\\''") .. "'"
end

function M.status_rows(output)
  local rows = {}
  for line in (output or ""):gmatch("[^\r\n]+") do
    local key, value = line:match("^([^:]+):%s*(.*)$")
    if key and value then
      rows[#rows + 1] = { key, value }
    end
  end
  return rows
end

function M.status_rows_html(rows, class_name)
  local parts = {}
  for _, row in ipairs(rows or {}) do
    parts[#parts + 1] = '<div class="' .. class_name .. '"><span>' .. M.pc(row[1]) .. '</span><strong>' .. M.pc(row[2]) .. '</strong></div>'
  end
  return table.concat(parts, "\n")
end

function M.depends_any(option, field, values)
  for _, value in ipairs(values) do
    option:depends(field, value)
  end
end

function M.parse_node_line(line)
  if type(line) ~= "string" or line == "" then return nil end
  local cols = {}
  local pos = 1
  local len = #line
  while true do
    local tab = line:find("\t", pos, true)
    if tab then
      cols[#cols + 1] = line:sub(pos, tab - 1)
      pos = tab + 1
    else
      cols[#cols + 1] = line:sub(pos, len)
      break
    end
  end
  if #cols < 8 or cols[1] == "" then return nil end
  local node_type = cols[3]
  if not node_type or node_type == "" then node_type = "anytls" end
  return {
    id = cols[1] or "",
    active = cols[2] or "0",
    type = node_type,
    label = cols[4] or "",
    server = cols[5] or "",
    port = cols[6] or "",
    sni = cols[7] or "",
    insecure = cols[8] or "0",
    enable_port = cols[9] or "0",
    socks_port = cols[10] or "",
    http_port = cols[11] or "",
    listen = cols[12] or "",
    port_label = cols[13] or "",
    transport = cols[14] or "",
    security = cols[15] or "",
    flow = cols[16] or ""
  }
end

function M.protocol_badge(node_type, security, transport)
  local t = tostring(node_type or ""):lower()
  if t == "" or t == "anytls" then
    return "AnyTLS"
  end
  if t == "vless" then
    local parts = { "VLESS" }
    local sec = tostring(security or ""):lower()
    local tr = tostring(transport or ""):lower()
    if sec == "reality" then
      parts[#parts + 1] = "Reality"
    elseif sec == "tls" then
      parts[#parts + 1] = "TLS"
    end
    local tr_labels = {
      xhttp = "XHTTP",
      ws = "WS",
      grpc = "gRPC",
      http = "HTTP",
      httpupgrade = "HTTPUpgrade"
    }
    if tr_labels[tr] then
      parts[#parts + 1] = tr_labels[tr]
    end
    return table.concat(parts, "·")
  end
  return tostring(node_type)
end

function M.read_status_json(brief)
  local ok_disp, dispatcher = pcall(require, "luci.dispatcher")
  local cache_key = brief and "_stargate_status_brief" or "_stargate_status_full"
  if ok_disp and dispatcher and type(dispatcher.context) == "table" and type(dispatcher.context[cache_key]) == "table" then
    return dispatcher.context[cache_key]
  end
  local ok_sys, sys = pcall(require, "luci.sys")
  local ok_json, jsonc = pcall(require, "luci.jsonc")
  if not ok_sys or not ok_json then return {} end
  local cmd = brief and "/usr/share/stargate/stargate.sh status --brief 2>/dev/null" or "/usr/share/stargate/stargate.sh status 2>/dev/null"
  local raw = sys.exec(cmd)
  if type(raw) ~= "string" or raw == "" then return {} end
  local parsed = jsonc.parse(raw)
  if type(parsed) == "table" then
    if ok_disp and dispatcher and type(dispatcher.context) == "table" then
      dispatcher.context[cache_key] = parsed
    end
    return parsed
  end
  return {}
end

return M
