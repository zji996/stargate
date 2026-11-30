local sys = require "luci.sys"
local util = require "luci.util"
local http = require "luci.http"
local dispatcher = require "luci.dispatcher"
local common = require "luci.model.stargate.common"

local trim = common.trim
local ui_text = common.ui_text
local pc = common.pc

m = Map("stargate", ui_text("Logs", "日志"))
common.prepare_map(m)
m.description = ui_text("Recent Stargate and sing-box logs.", "最近的 Stargate 和 sing-box 日志。")

local action = common.action("stargate_logs_action")
if action == "clear" then
  local out = trim(sys.exec("/usr/share/stargate/stargate.sh logs-clear 2>&1"))
  if out == "" then
    out = ui_text("Logs cleared", "日志已清理")
  end
  m.message = "<pre>" .. util.pcdata(out) .. "</pre>"
end

s = m:section(NamedSection, "global", "global", ui_text("Recent logs", "最近日志"))
s.anonymous = true

logs = s:option(DummyValue, "_logs", "")
logs.rawhtml = true
function logs.cfgvalue()
  local raw = http.formvalue("raw") == "1"
  local base = dispatcher.build_url("admin", "services", "stargate", "logs")
  local output = sys.exec(raw and "/usr/share/stargate/stargate.sh logs-raw 2>/dev/null" or "/usr/share/stargate/stargate.sh logs 2>/dev/null")
  if trim(output) == "" then
    output = ui_text("No logs", "没有日志")
  end
  return table.concat({
    '<style>',
    '#cbi-stargate-global-_logs>.cbi-value-title{display:none}',
    '#cbi-stargate-global-_logs>.cbi-value-field{display:block;margin:0;width:100%}',
    '.stargate-log-actions{display:flex;gap:10px;flex-wrap:wrap;justify-content:flex-end;margin:0 0 12px}',
    '.stargate-log-box{white-space:pre-wrap;overflow:auto;max-height:560px;margin:0;padding:14px;border:1px solid rgba(127,127,127,.28);border-radius:6px;background:rgba(0,0,0,.16);font-size:12px;line-height:1.55}',
    '</style>',
    '<div class="stargate-log-actions">',
    '<a class="cbi-button" href="' .. pc(base) .. '">' .. ui_text("Filtered logs", "过滤日志") .. '</a>',
    '<a class="cbi-button" href="' .. pc(base) .. '?raw=1">' .. ui_text("Raw logs", "原始日志") .. '</a>',
    '<button type="button" class="cbi-button cbi-button-reset" data-field="stargate_logs_action" data-stargate-action="clear" data-working="' .. pc(ui_text("Clearing…", "清理中…")) .. '" data-confirm="' .. pc(ui_text("Clear Stargate and system logs?", "清空 Stargate 和系统日志？")) .. '">' .. ui_text("Clear logs", "清理日志") .. '</button>',
    '</div>',
    '<pre class="stargate-log-box">' .. util.pcdata(output) .. '</pre>'
  }, "\n")
end

return m
