'use strict';
'require view';
'require form';
'require fs';
'require ui';

function parseStatus(text) {
  var rows = [];
  (text || '').split(/\r?\n/).forEach(function(line) {
    var m = line.match(/^([^:]+):\s*(.*)$/);
    if (m)
      rows.push([ m[1], m[2] ]);
  });
  return rows;
}

function ruleResultView(text, fallback) {
  var rows = parseStatus(text);
  return E('div', { 'class': 'stargate-rule-test-result' }, rows.length ? rows.map(function(row) {
    return E('div', { 'class': 'stargate-rule-status-row' }, [
      E('span', {}, row[0]),
      E('strong', {}, row[1])
    ]);
  }) : E('div', { 'class': 'stargate-rule-status-row' }, [
    E('span', {}, _('Result')),
    E('strong', {}, fallback || _('No result'))
  ]));
}

return view.extend({
  load: function() {
    return fs.exec_direct('/usr/share/stargate/stargate.sh', [ 'rules-status' ]).catch(function() {
      return '';
    });
  },

  render: function(status) {
    var m = new form.Map('stargate', _('Rules'));
    m.description = _('Use Loyalsoldier clash-rules for domain rules and sing-box GeoIP rule-sets for IP CIDR routing; user overrides are only for exceptions.');

    var s = m.section(form.NamedSection, 'rules', 'rules', _('Rule policy'));
    s.anonymous = true;

    var mode = s.option(form.ListValue, 'mode', _('Mode'));
    mode.value('blacklist', _('Blacklist mode'));
    mode.value('whitelist', _('Whitelist mode'));
    mode.value('global_proxy', _('Global proxy'));
    mode.value('direct', _('Direct only'));
    mode.default = 'blacklist';
    mode.description = _('Blacklist: default direct, listed proxy domains use the node. Whitelist: default proxy, listed direct domains go direct.');

    var source = s.option(form.ListValue, 'source', _('Rule source'));
    source.value('loyalsoldier', 'Loyalsoldier/clash-rules');
    source.default = 'loyalsoldier';
    source.depends('mode', 'blacklist');
    source.depends('mode', 'whitelist');

    var sourceBase = s.option(form.Value, 'source_base_url', _('Source base URL'));
    sourceBase.default = 'https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release';
    sourceBase.depends('mode', 'blacklist');
    sourceBase.depends('mode', 'whitelist');

    var geoipBase = s.option(form.Value, 'geoip_base_url', _('GeoIP source base URL'));
    geoipBase.default = 'https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip';
    geoipBase.depends('mode', 'blacklist');
    geoipBase.depends('mode', 'whitelist');

    var directSet = s.option(form.Value, 'direct_rule_set', _('Direct rule-set path'));
    directSet.default = '/usr/share/stargate/rules/direct.json';
    directSet.depends('mode', 'blacklist');
    directSet.depends('mode', 'whitelist');

    var proxySet = s.option(form.Value, 'proxy_rule_set', _('Proxy rule-set path'));
    proxySet.default = '/usr/share/stargate/rules/proxy.json';
    proxySet.depends('mode', 'blacklist');
    proxySet.depends('mode', 'whitelist');

    var geoipDirectSet = s.option(form.Value, 'geoip_direct_rule_set', _('Direct GeoIP rule-set path'));
    geoipDirectSet.default = '/usr/share/stargate/rules/geoip-cn.srs';
    geoipDirectSet.depends('mode', 'blacklist');
    geoipDirectSet.depends('mode', 'whitelist');

    var geoipProxySets = s.option(form.Value, 'geoip_proxy_rule_sets', _('Proxy GeoIP rule-set paths'));
    geoipProxySets.default = '/usr/share/stargate/rules/geoip-google.srs /usr/share/stargate/rules/geoip-facebook.srs /usr/share/stargate/rules/geoip-twitter.srs /usr/share/stargate/rules/geoip-telegram.srs';
    geoipProxySets.depends('mode', 'blacklist');
    geoipProxySets.depends('mode', 'whitelist');

    var directDomains = s.option(form.TextValue, 'custom_direct_domains', _('User direct domains'));
    directDomains.rows = 5;
    directDomains.wrap = 'off';
    directDomains.description = _('One domain per line. These domains always go direct and take priority over the base rules.');
    directDomains.depends('mode', 'blacklist');
    directDomains.depends('mode', 'whitelist');

    var proxyDomains = s.option(form.TextValue, 'custom_proxy_domains', _('User proxy domains'));
    proxyDomains.rows = 5;
    proxyDomains.wrap = 'off';
    proxyDomains.description = _('One domain per line. These domains always use the node and take priority over the base rules.');
    proxyDomains.depends('mode', 'blacklist');
    proxyDomains.depends('mode', 'whitelist');

    var directIps = s.option(form.TextValue, 'custom_direct_ips', _('User direct IP/CIDR'));
    directIps.rows = 4;
    directIps.wrap = 'off';
    directIps.description = _('Optional. Base GeoIP-style CIDR rules already cover common direct IP ranges; add only exceptions.');
    directIps.depends('mode', 'blacklist');
    directIps.depends('mode', 'whitelist');

    var proxyIps = s.option(form.TextValue, 'custom_proxy_ips', _('User proxy IP/CIDR'));
    proxyIps.rows = 4;
    proxyIps.wrap = 'off';
    proxyIps.description = _('Optional. Base CIDR rules already cover common proxy IP ranges such as Telegram; add only exceptions.');
    proxyIps.depends('mode', 'blacklist');
    proxyIps.depends('mode', 'whitelist');

    var actions = s.option(form.DummyValue, '_rules_actions', _('Rule actions'));
    actions.rawhtml = true;
    actions.cfgvalue = function() {
      function statusView(text, message) {
        var rows = parseStatus(text);
        return E('div', { 'class': 'stargate-rule-status' }, [
          message ? E('div', { 'class': 'stargate-rule-ok' }, message) : null,
          rows.length ? rows.map(function(row) {
            return E('div', { 'class': 'stargate-rule-status-row' }, [
              E('span', {}, row[0]),
              E('strong', {}, row[1])
            ]);
          }) : E('div', { 'class': 'stargate-rule-status-row' }, [
            E('span', {}, _('Rule files')),
            E('strong', {}, _('Not updated'))
          ])
        ]);
      }

      return E('div', { 'class': 'stargate-rule-actions' }, [
        E('style', {}, [
          '.stargate-rule-actions{display:grid;gap:12px;max-width:920px}',
          '.stargate-rule-action-row{display:flex;gap:10px;align-items:center;flex-wrap:wrap}',
          '.stargate-rule-status{display:grid;gap:8px;padding:12px;border-top:1px solid rgba(127,127,127,.18)}',
          '.stargate-rule-status-row{display:flex;justify-content:space-between;gap:16px;font-size:13px;line-height:1.45}',
          '.stargate-rule-status-row span{opacity:.72}',
          '.stargate-rule-status-row strong{font-weight:600;text-align:right}',
          '.stargate-rule-ok{padding:8px 10px;border-radius:6px;background:rgba(46,160,67,.16);color:#9fd49f}',
          '.stargate-rule-test{display:grid;grid-template-columns:minmax(220px,1fr) auto;gap:10px;align-items:center}',
          '.stargate-rule-test-result{grid-column:1/-1;display:grid;gap:8px;padding:12px;border:1px solid rgba(127,127,127,.18);border-radius:6px}',
          '@media(max-width:720px){.stargate-rule-test{grid-template-columns:1fr}}'
        ].join('')),
        E('div', { 'class': 'stargate-rule-action-row' }, [
          E('button', {
            'type': 'button',
            'class': 'btn cbi-button cbi-button-apply',
            'click': ui.createHandlerFn(this, function(ev) {
              var container = ev.currentTarget.closest('.stargate-rule-actions');
              return fs.exec('/usr/share/stargate/stargate.sh', [ 'rules-update-start' ])
                .then(function(res) {
                  if (!res || res.code !== 0)
                    throw new Error((res && (res.stderr || res.stdout)) || _('Action failed'));
                  var old = container.querySelector('.stargate-rule-status');
                  old.parentNode.replaceChild(statusView(res.stdout, _('Rule update started. Refresh status in a moment.')), old);
                })
                .catch(function(err) { ui.addNotification(null, E('pre', {}, (err && err.message) || _('Action failed')), 'danger'); });
            })
          }, [ _('Update base rules') ]),
          E('button', {
            'type': 'button',
            'class': 'btn cbi-button',
            'click': ui.createHandlerFn(this, function(ev) {
              var container = ev.currentTarget.closest('.stargate-rule-actions');
              return fs.exec_direct('/usr/share/stargate/stargate.sh', [ 'rules-status' ])
                .then(function(text) {
                  var old = container.querySelector('.stargate-rule-status');
                  old.parentNode.replaceChild(statusView(text, _('Rule status refreshed.')), old);
                })
                .catch(function(err) { ui.addNotification(null, E('pre', {}, (err && err.message) || _('Action failed')), 'danger'); });
            })
          }, [ _('Refresh status') ])
        ]),
        statusView(status),
        E('div', { 'class': 'stargate-rule-test' }, [
          E('input', {
            'type': 'text',
            'class': 'cbi-input-text',
            'placeholder': _('Domain or IP')
          }),
          E('button', {
            'type': 'button',
            'class': 'btn cbi-button',
            'click': ui.createHandlerFn(this, function(ev) {
              var container = ev.currentTarget.closest('.stargate-rule-test');
              var input = container.querySelector('input');
              var old = container.querySelector('.stargate-rule-test-result');
              var target = (input.value || '').trim();
              if (!target) {
                ui.addNotification(null, E('p', {}, _('Domain or IP is required.')), 'warning');
                return;
              }
              return fs.exec('/usr/share/stargate/stargate.sh', [ 'rules-test', target ])
                .then(function(res) {
                  if (!res || res.code !== 0)
                    throw new Error((res && (res.stderr || res.stdout)) || _('Action failed'));
                  if (old)
                    old.parentNode.removeChild(old);
                  container.appendChild(ruleResultView(res.stdout));
                })
                .catch(function(err) { ui.addNotification(null, E('pre', {}, (err && err.message) || _('Action failed')), 'danger'); });
            })
          }, [ _('Test policy') ])
        ])
      ]);
    };
    var privateDirect = s.option(form.Flag, 'private_direct', _('Private IP direct'));
    privateDirect.default = '1';
    privateDirect.rmempty = false;

    var blockQuic = s.option(form.Flag, 'block_quic', _('Block QUIC'));
    blockQuic.default = '1';
    blockQuic.rmempty = false;
    blockQuic.description = _('Reject LAN UDP/443 at the firewall so browsers and apps fall back from HTTP/3/QUIC to TCP/TLS. Re-apply forwarding after changing this option.');

    var blockStun = s.option(form.Flag, 'block_stun', _('Block WebRTC STUN/TURN'));
    blockStun.default = '1';
    blockStun.rmempty = false;
    blockStun.description = _('Reject forwarded UDP to common STUN/TURN ports (3478-3481, 5349-5350, 19302-19309) on managed LAN/NetBird interfaces. Other ports and router-originated traffic are not blocked. Using an HTTP/SOCKS proxy for web requests does not guarantee that WebRTC uses a remote proxy exit. Re-apply forwarding after changing this option.');

    return m.render();
  }
});
