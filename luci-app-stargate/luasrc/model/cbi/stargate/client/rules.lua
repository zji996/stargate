local sys = require "luci.sys"
local http = require "luci.http"
local util = require "luci.util"
local dispatcher = require "luci.dispatcher"
local common = require "luci.model.stargate.common"

local trim = common.trim
local ui_text = common.ui_text
local rule_modes = { "blacklist", "whitelist" }

local function rule_status_info(message)
  local status = trim(sys.exec("/usr/share/stargate/stargate.sh rules-status 2>/dev/null"))
  local is_running = status:match("Rule update:%s*running") ~= nil
  local parts = {}
  if message and message ~= "" then
    parts[#parts + 1] = '<div class="stargate-rule-ok">' .. common.pc(message) .. '</div>'
  end
  local status_html = common.status_rows_html(common.status_rows(status), "stargate-rule-status-row")
  if status_html ~= "" then
    parts[#parts + 1] = status_html
  end
  if #parts == 0 then
    parts[#parts + 1] = '<div class="stargate-rule-status-row"><span>' .. ui_text("Rule files", "规则文件") .. '</span><strong>' .. ui_text("Not updated", "未更新") .. '</strong></div>'
  end
  return table.concat(parts, "\n"), is_running
end

local function rule_rows_html(rows)
  if #rows == 0 then
    return ""
  end
  return '<div class="stargate-rule-test-result">' .. common.status_rows_html(rows, "stargate-rule-status-row") .. '</div>'
end

local function rule_test_html(output)
  return rule_rows_html(common.status_rows(output))
end

local function depends_rule_mode(option)
  common.depends_any(option, "mode", rule_modes)
end

m = Map("stargate", translate("Rules"))
common.prepare_map(m)
m.description = ui_text("Use Loyalsoldier clash-rules for domain rules and sing-box GeoIP rule-sets for IP CIDR routing; user overrides are only for exceptions.", "域名规则使用 Loyalsoldier clash-rules，IP 分流使用 sing-box GeoIP rule-set；用户规则只用于少量例外覆盖。")

local message = nil
local action = common.action("stargate_rules_action")
if action == "update" then
  sys.exec("/usr/share/stargate/stargate.sh rules-update-start >/dev/null 2>&1")
  message = ui_text("Rule update started. Refresh status in a moment.", "规则更新已开始，稍后刷新状态查看结果。")
elseif action == "status" then
  message = ui_text("Rule status refreshed.", "规则状态已刷新。")
end

s = m:section(NamedSection, "rules", "rules", translate("Rule policy"))
s.anonymous = true

mode = s:option(ListValue, "mode", translate("Mode"))
mode:value("blacklist", translate("Blacklist mode"))
mode:value("whitelist", translate("Whitelist mode"))
mode:value("global_proxy", translate("Global proxy"))
mode:value("direct", translate("Direct only"))
mode.default = "blacklist"
mode.description = ui_text("Blacklist: default direct, listed proxy domains use the node. Whitelist: default proxy, listed direct domains go direct.", "黑名单：默认直连，代理列表域名走节点。白名单：默认代理，直连列表域名走直连。")

source = s:option(ListValue, "source", translate("Rule source"))
source:value("loyalsoldier", "Loyalsoldier/clash-rules")
source.default = "loyalsoldier"
depends_rule_mode(source)

source_base_url = s:option(Value, "source_base_url", translate("Source base URL"))
source_base_url.default = "https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release"
depends_rule_mode(source_base_url)

geoip_base_url = s:option(Value, "geoip_base_url", translate("GeoIP source base URL"))
geoip_base_url.default = "https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip"
depends_rule_mode(geoip_base_url)

direct_rule_set = s:option(Value, "direct_rule_set", translate("Direct rule-set path"))
direct_rule_set.default = "/usr/share/stargate/rules/direct.json"
depends_rule_mode(direct_rule_set)

proxy_rule_set = s:option(Value, "proxy_rule_set", translate("Proxy rule-set path"))
proxy_rule_set.default = "/usr/share/stargate/rules/proxy.json"
depends_rule_mode(proxy_rule_set)

geoip_direct_rule_set = s:option(Value, "geoip_direct_rule_set", translate("Direct GeoIP rule-set path"))
geoip_direct_rule_set.default = "/usr/share/stargate/rules/geoip-cn.srs"
depends_rule_mode(geoip_direct_rule_set)

geoip_proxy_rule_sets = s:option(Value, "geoip_proxy_rule_sets", translate("Proxy GeoIP rule-set paths"))
geoip_proxy_rule_sets.default = "/usr/share/stargate/rules/geoip-google.srs /usr/share/stargate/rules/geoip-facebook.srs /usr/share/stargate/rules/geoip-twitter.srs /usr/share/stargate/rules/geoip-telegram.srs"
depends_rule_mode(geoip_proxy_rule_sets)

custom_direct_domains = s:option(TextValue, "custom_direct_domains", translate("User direct domains"))
custom_direct_domains.rows = 5
custom_direct_domains.wrap = "off"
custom_direct_domains.description = ui_text("One domain per line. These domains always go direct and take priority over the base rules.", "每行一个域名。这些域名始终直连，并优先于基础规则。")
depends_rule_mode(custom_direct_domains)

custom_proxy_domains = s:option(TextValue, "custom_proxy_domains", translate("User proxy domains"))
custom_proxy_domains.rows = 5
custom_proxy_domains.wrap = "off"
custom_proxy_domains.description = ui_text("One domain per line. These domains always use the node and take priority over the base rules.", "每行一个域名。这些域名始终走节点，并优先于基础规则。")
depends_rule_mode(custom_proxy_domains)

custom_direct_ips = s:option(TextValue, "custom_direct_ips", translate("User direct IP/CIDR"))
custom_direct_ips.rows = 4
custom_direct_ips.wrap = "off"
custom_direct_ips.description = ui_text("Optional. Base GeoIP-style CIDR rules already cover common direct IP ranges; add only exceptions.", "可选。基础 CIDR 规则已覆盖常见直连 IP 段，只在有例外时填写。")
depends_rule_mode(custom_direct_ips)

custom_proxy_ips = s:option(TextValue, "custom_proxy_ips", translate("User proxy IP/CIDR"))
custom_proxy_ips.rows = 4
custom_proxy_ips.wrap = "off"
custom_proxy_ips.description = ui_text("Optional. Base CIDR rules already cover common proxy IP ranges such as Telegram; add only exceptions.", "可选。基础 CIDR 规则已覆盖 Telegram 等常见代理 IP 段，只在有例外时填写。")
depends_rule_mode(custom_proxy_ips)

actions = s:option(DummyValue, "_rules_actions", translate("Rule actions"))
actions.rawhtml = true
function actions.cfgvalue()
  local pc = common.pc
  local status_html, is_running = rule_status_info(message)
  local rules_test_url = dispatcher.build_url("admin", "services", "stargate", "rules_test")
  local rules_status_url = dispatcher.build_url("admin", "services", "stargate", "rules_status")
  local function js_str(v)
    local t = tostring(v or "")
    t = t:gsub("\\", "\\\\"):gsub("\"", "\\\""):gsub("\r", "\\r"):gsub("\n", "\\n")
      :gsub("[<>&]", function(ch) return string.format("\\x%02X", string.byte(ch)) end)
    return '"' .. t .. '"'
  end
  return table.concat({
    '<style>',
    '#cbi-stargate-rules-_rules_actions,#cbi-stargate-rules-_rules_actions>.cbi-value-field{min-width:0;max-width:100%;box-sizing:border-box}',
    '.stargate-rule-actions{display:grid;gap:12px;width:100%;max-width:920px;min-width:0;box-sizing:border-box}',
    '.stargate-rule-action-row{display:flex;gap:10px;align-items:center;flex-wrap:wrap;min-width:0;max-width:100%}',
    '.stargate-rule-status{display:grid;gap:8px;padding:12px;border-top:1px solid rgba(127,127,127,.18);width:100%;max-width:100%;min-width:0;box-sizing:border-box}',
    '.stargate-rule-status-row{display:flex;justify-content:space-between;align-items:baseline;gap:16px;font-size:13px;line-height:1.45;min-width:0}',
    '.stargate-rule-status-row span{opacity:.74;flex:0 0 auto}',
    '.stargate-rule-status-row strong{font-weight:600;text-align:right;min-width:0;overflow-wrap:anywhere}',
    '.stargate-rule-ok{padding:8px 10px;border-radius:6px;background:rgba(46,160,67,.16);color:#2da44e;font-size:13px}',
    '.stargate-rule-polling{padding:8px 10px;border-radius:6px;background:rgba(138,180,248,.16);color:#5c94f0;font-size:13px}',
    '.stargate-rule-err{padding:8px 10px;border-radius:6px;background:rgba(218,54,51,.15);color:#e5534b;font-size:13px}',
    '@media(prefers-color-scheme:dark){.stargate-rule-ok{color:#9fd49f}.stargate-rule-polling{color:#8ab4f8}.stargate-rule-err{color:#ff7b72}}',
    '.stargate-rule-test{display:grid;grid-template-columns:minmax(0,1fr) auto;gap:10px;align-items:center;width:100%;max-width:100%;min-width:0;box-sizing:border-box}',
    '.stargate-rule-test input,.stargate-rule-test button{box-sizing:border-box;max-width:100%;min-width:0;width:100%}',
    '.stargate-rule-test button{width:auto;white-space:nowrap;min-height:36px}',
    '.stargate-rule-test-result{grid-column:1/-1;display:grid;gap:8px;padding:12px;border:1px solid rgba(127,127,127,.18);border-radius:6px;width:100%;max-width:100%;min-width:0;box-sizing:border-box}',
    '.sg-rule-tag{display:inline-block;padding:2px 8px;border-radius:4px;font-size:12px;font-weight:600;line-height:1.4}',
    '.sg-rule-tag-direct{background:rgba(46,160,67,.18);color:#2da44e}',
    '.sg-rule-tag-proxy{background:rgba(104,117,232,.2);color:#5865d6}',
    '.sg-rule-tag-resolve{background:rgba(210,153,34,.2);color:#b07d10}',
    '@media(prefers-color-scheme:dark){.sg-rule-tag-direct{color:#7ee787}.sg-rule-tag-proxy{color:#9aa7ff}.sg-rule-tag-resolve{color:#e3b341}}',
    '@media(max-width:720px){',
    '  .stargate-rule-test{grid-template-columns:minmax(0,1fr)}',
    '  .stargate-rule-test input,.stargate-rule-test button{width:100%;min-height:36px}',
    '  .stargate-rule-status-row{flex-direction:column;gap:2px}',
    '  .stargate-rule-status-row strong{text-align:left}',
    '}',
    '</style>',
    '<div class="stargate-rule-actions">',
    '<div class="stargate-rule-action-row">',
    '<button class="cbi-button cbi-button-apply" type="button" data-field="stargate_rules_action" data-stargate-action="update" data-working="' .. pc(ui_text("Starting…", "启动中…")) .. '">' .. ui_text("Update base rules", "更新基础规则") .. '</button>',
    '<button class="cbi-button" type="button" data-field="stargate_rules_action" data-stargate-action="status" data-working="' .. pc(ui_text("Refreshing…", "刷新中…")) .. '">' .. ui_text("Refresh status", "刷新状态") .. '</button>',
    '</div>',
    '<div id="stargate-rule-status-box" class="stargate-rule-status" data-updating="' .. (is_running and "1" or "0") .. '">' .. status_html .. '</div>',
    '<div class="stargate-rule-test">',
    '<input id="stargate-rules-target" class="cbi-input-text" type="text" value="" placeholder="' .. pc(ui_text("Domain or IP", "域名或 IP")) .. '" />',
    '<button id="stargate-rules-test-btn" class="cbi-button" type="button" onclick="stargateRulesTestPolicy()">' .. ui_text("Test policy", "测试策略") .. '</button>',
    '</div>',
    '</div>',
    '<script type="text/javascript">',
    '//<![CDATA[',
    '(function(){',
    '  var testUrl=' .. js_str(rules_test_url) .. ';',
    '  var statusUrl=' .. js_str(rules_status_url) .. ';',
    '  var msgNeedTarget=' .. js_str(ui_text("Domain or IP is required.", "请输入域名或 IP。")) .. ';',
    '  var msgTesting=' .. js_str(ui_text("Testing…", "测试中…")) .. ';',
    '  var msgTestBtn=' .. js_str(ui_text("Test policy", "测试策略")) .. ';',
    '  var msgResult=' .. js_str(ui_text("Result", "结果")) .. ';',
    '  var msgNoResult=' .. js_str(ui_text("No result", "无结果")) .. ';',
    '  var msgPolling=' .. js_str(ui_text("Rule update is running. Auto-refreshing every 3 seconds…", "规则更新正在进行中，每 3 秒自动刷新状态…")) .. ';',
    '  var msgUpdateDone=' .. js_str(ui_text("Rule update completed.", "规则更新已完成。")) .. ';',
    '  var msgUpdateFail=' .. js_str(ui_text("Rule update failed. Check logs for details.", "规则更新失败，请查看日志了解详情。")) .. ';',
    '  function esc(s){return String(s||"").replace(/[&<>"\']/g,function(c){return {"&":"&amp;","<":"&lt;",">":"&gt;","\\"":"&quot;","\'":"&#39;"}[c];});}',
    '  function formatValue(key,val){',
    '    var k=String(key||"").toLowerCase();',
    '    var v=String(val||"").trim();',
    '    var vl=v.toLowerCase();',
    '    if(k==="decision"||k==="outbound"){',
    '      if(vl==="direct"||vl.indexOf("direct")===0)return "<span class=\\"sg-rule-tag sg-rule-tag-direct\\">"+esc(v)+"</span>";',
    '      if(vl==="proxy"||vl.indexOf("proxy")===0||vl==="anytls-out"||vl.indexOf("out-node-")===0)return "<span class=\\"sg-rule-tag sg-rule-tag-proxy\\">"+esc(v)+"</span>";',
    '      if(vl.indexOf("resolve")>=0||vl.indexOf("need resolution")>=0||vl==="pending")return "<span class=\\"sg-rule-tag sg-rule-tag-resolve\\">"+esc(v)+"</span>";',
    '    }',
    '    return esc(v);',
    '  }',
    '  function renderRows(text,withBadge){',
    '    var html="";',
    '    String(text||"").split(/\\r?\\n/).forEach(function(line){',
    '      var m=line.match(/^([^:]+):\\s*(.*)$/);',
    '      if(m){html+="<div class=\\"stargate-rule-status-row\\"><span>"+esc(m[1])+"</span><strong>"+(withBadge?formatValue(m[1],m[2]):esc(m[2]))+"</strong></div>";}',
    '    });',
    '    return html||"<div class=\\"stargate-rule-status-row\\"><span>"+esc(msgResult)+"</span><strong>"+esc(msgNoResult)+"</strong></div>";',
    '  }',
    '  function setResult(text){',
    '    var box=document.querySelector(".stargate-rule-test");if(!box)return;',
    '    var old=box.querySelector(".stargate-rule-test-result");if(old)old.parentNode.removeChild(old);',
    '    var node=document.createElement("div");node.className="stargate-rule-test-result";node.innerHTML=renderRows(text,true);box.appendChild(node);',
    '  }',
    '  var testing=false;',
    '  window.stargateRulesTestPolicy=function(){',
    '    if(testing)return;',
    '    var input=document.getElementById("stargate-rules-target");',
    '    var btn=document.getElementById("stargate-rules-test-btn");',
    '    var v=input?input.value.replace(/^\\s+|\\s+$/g,""):"";',
    '    if(!v){alert(msgNeedTarget);if(input)input.focus();return;}',
    '    testing=true;',
    '    if(btn){btn.disabled=true;btn.setAttribute("aria-busy","true");btn.textContent=msgTesting;}',
    '    fetch(testUrl+"?target="+encodeURIComponent(v),{credentials:"same-origin"})',
    '      .then(function(r){return r.json();})',
    '      .then(function(rv){',
    '        if(rv&&rv.output){setResult(rv.output);}',
    '        else{setResult("Result: "+(rv&&rv.ok?"OK":"Failed"));}',
    '      })',
    '      .catch(function(){setResult("Result: Failed");})',
    '      .finally(function(){',
    '        testing=false;',
    '        if(btn){btn.disabled=false;btn.removeAttribute("aria-busy");btn.textContent=msgTestBtn;}',
    '      });',
    '  };',
    '  var targetInput=document.getElementById("stargate-rules-target");',
    '  if(targetInput){',
    '    targetInput.addEventListener("keydown",function(e){',
    '      if(e.key==="Enter"||e.keyCode===13){e.preventDefault();e.stopPropagation();window.stargateRulesTestPolicy();}',
    '    });',
    '  }',
    '  var statusBox=document.getElementById("stargate-rule-status-box");',
    '  if(statusBox&&(statusBox.getAttribute("data-updating")==="1"||/Rule update\\s*running/i.test(statusBox.textContent||""))){',
    '    var banner=document.createElement("div");banner.className="stargate-rule-polling";banner.textContent=msgPolling;',
    '    statusBox.insertBefore(banner,statusBox.firstChild);',
    '    var pollTimer=window.setInterval(function(){',
    '      fetch(statusUrl,{credentials:"same-origin"})',
    '        .then(function(r){return r.json();})',
    '        .then(function(rv){',
    '          if(!rv||typeof rv.output!=="string"||!rv.output)return;',
    '          var stillRunning=/^Rule update:\\s*running\\s*$/im.test(rv.output);',
    '          var failed=/^Rule update:\\s*failed\\s*$/im.test(rv.output);',
    '          var head="";',
    '          if(stillRunning){head="<div class=\\"stargate-rule-polling\\">"+esc(msgPolling)+"</div>";}',
    '          else{',
    '            window.clearInterval(pollTimer);',
    '            statusBox.setAttribute("data-updating","0");',
    '            head=failed?("<div class=\\"stargate-rule-err\\">"+esc(msgUpdateFail)+"</div>"):("<div class=\\"stargate-rule-ok\\">"+esc(msgUpdateDone)+"</div>");',
    '          }',
    '          statusBox.innerHTML=head+renderRows(rv.output,false);',
    '        })',
    '        .catch(function(){});',
    '    },3000);',
    '  }',
    '})();',
    '//]]>',
    '</script>'
  }, "\n")
end
private_direct = s:option(Flag, "private_direct", translate("Private IP direct"))
private_direct.default = "1"
private_direct.rmempty = false

block_quic = s:option(Flag, "block_quic", translate("Block QUIC"))
block_quic.default = "1"
block_quic.rmempty = false
block_quic.description = ui_text("Reject LAN UDP/443 at the firewall so browsers and apps fall back from HTTP/3/QUIC to TCP/TLS. Re-apply forwarding after changing this option.", "在防火墙层拒绝局域网 UDP/443，让浏览器和应用从 HTTP/3/QUIC 回退到 TCP/TLS。修改后需要重新应用转发。")

block_stun = s:option(Flag, "block_stun", translate("Block WebRTC STUN/TURN"))
block_stun.default = "1"
block_stun.rmempty = false
block_stun.description = ui_text("Reject forwarded UDP to common STUN/TURN ports (3478-3481, 5349-5350, 19302-19309) on managed LAN/NetBird interfaces. Other ports and router-originated traffic are not blocked. Using an HTTP/SOCKS proxy for web requests does not guarantee that WebRTC uses a remote proxy exit. Re-apply forwarding after changing this option.", "拒绝受管 LAN/NetBird 接口转发到常见 STUN/TURN 端口（3478-3481、5349-5350、19302-19309）的 UDP；不拦截其他端口或路由器自身发出的流量。网页使用 HTTP/SOCKS 代理不代表 WebRTC 一定走远端代理出口。修改后需要重新应用转发。")

return m
