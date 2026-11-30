'use strict';
'require view';
'require form';
'require fs';
'require uci';

return view.extend({
  load: function() {
    return Promise.all([
      uci.load('stargate'),
      fs.exec_direct('/usr/share/stargate/stargate.sh', ['status'])
        .then(function(out) { return JSON.parse(out || '{}'); })
        .catch(function() { return {}; })
    ]);
  },
  render: function(data) {
    var status = data[1] || {};
    var m = new form.Map('stargate', 'Stargate');
    var section = m.section(form.NamedSection, 'global', 'global', _('Overview'));
    section.anonymous = true;
    var dashboard = section.option(form.DummyValue, '_dashboard', '');
    dashboard.rawhtml = true;
    dashboard.cfgvalue = function() {
      function protocolBadge(typeName, transport) {
        var t = String(typeName || '').toLowerCase();
        if (!t || t === 'anytls') return 'AnyTLS';
        if (t === 'vless') {
          var parts = ['VLESS'];
          var tr = String(transport || '').toLowerCase();
          var map = { xhttp: 'XHTTP', ws: 'WS', grpc: 'gRPC', http: 'HTTP', httpupgrade: 'HTTPUpgrade' };
          if (map[tr]) parts.push(map[tr]);
          return parts.join('·');
        }
        return String(typeName);
      }
      var xrayRow = '';
      if (status.xray_required) {
        var xSvc = String(status.xray_service || '').toLowerCase();
        var xDot = xSvc === 'running' ? ' sg-dot-on' : (xSvc === 'missing' || xSvc === 'not_installed' ? ' sg-dot-err' : '');
        var xText = xSvc === 'running' ? _('Running') : (xSvc === 'missing' || xSvc === 'not_installed' ? _('Not installed') : _('Stopped'));
        xrayRow = E('div', { class: 'sg-xray-row' }, [
          E('span', { class: 'sg-xray-label' }, _('Xray helper core')),
          E('span', { class: 'sg-xray-state' }, [
            E('span', { class: 'sg-dot' + xDot }),
            xText
          ])
        ]);
      }
      var auxSection = '';
      if (status.aux_nodes && status.aux_nodes.length > 0) {
        var chips = [];
        status.aux_nodes.forEach(function(aux) {
          var portText = '';
          if (aux.socks_port && aux.http_port) portText = aux.socks_port + '/' + aux.http_port;
          else if (aux.socks_port) portText = 'SOCKS ' + aux.socks_port;
          else if (aux.http_port) portText = 'HTTP ' + aux.http_port;
          if (!portText) return;
          var displayName = aux.port_label || aux.label || '';
          var protoText = protocolBadge(aux.type, aux.transport);
          var parts = [E('span', { class: 'sg-aux-ports' }, portText)];
          if (displayName) {
            parts.push(E('span', { class: 'sg-aux-sep' }, '·'));
            parts.push(E('span', { class: 'sg-aux-name' }, displayName));
          }
          parts.push(E('span', { class: 'sg-aux-sep' }, '·'));
          parts.push(E('span', { class: 'sg-aux-proto' }, protoText));
          chips.push(E('span', { class: 'sg-aux-chip' }, parts));
        });
        if (chips.length > 0) {
          auxSection = E('div', { class: 'sg-aux-section' }, [
            E('div', { class: 'sg-aux-title' }, _('Dedicated proxy ports')),
            E('div', { class: 'sg-aux-chips' }, chips)
          ]);
        }
      }
      return E('div', {}, [
        E('link', { rel: 'stylesheet', href: L.resource('stargate-overview.css') + '?v=3' }),
        E('div', { class: 'sg-overview' }, [
          E('div', { class: 'sg-summary' }, [
            E('span', { class: 'sg-runtime' }, [
              E('span', { class: 'sg-dot' + (status.service === 'running' ? ' sg-dot-on' : '') }),
              status.service === 'running' ? _('Running') : _('Stopped')
            ]),
            E('span', { class: 'sg-version' }, (status.singbox || 'sing-box').replace(' version ', ' '))
          ]),
          status.node_ready ? '' : E('a', { class: 'sg-empty', href: L.url('admin/services/stargate/node') }, _('Add and select a node')),
          xrayRow,
          auxSection,
          E('div', { class: 'sg-probes', 'aria-label': _('Proxy connectivity') }, ['baidu', 'google', 'github'].map(function(target) {
            var label = E('span', { class: 'sg-probe-result', 'aria-live': 'polite' }, _('Check'));
            return E('button', {
              type: 'button',
              class: 'sg-probe',
              click: async function(ev) {
                var button = ev.currentTarget;
                button.disabled = true;
                button.removeAttribute('data-result');
                label.textContent = _('Checking…');
                try {
                  var result = await fs.exec('/usr/share/stargate/stargate.sh', ['probe', target]);
                  var stdout = (result && result.stdout) || '';
                  var codeMatch = stdout.match(/\bHTTP\s+(\d+)\b/);
                  var httpCode = codeMatch ? parseInt(codeMatch[1], 10) : 0;
                  var ok = result && result.code === 0 && httpCode >= 200 && httpCode < 500;
                  button.dataset.result = ok ? 'ok' : 'failed';
                  if (ok) {
                    var msMatch = stdout.match(/(\d+)\s*ms/);
                    label.textContent = msMatch ? (msMatch[1] + ' ms') : _('Connected');
                  } else {
                    label.textContent = httpCode > 0 ? (_('Failed') + ' (HTTP ' + httpCode + ')') : _('Failed');
                  }
                } catch (e) {
                  button.dataset.result = 'failed';
                  label.textContent = _('Failed');
                } finally {
                  button.disabled = false;
                }
              }
            }, [E('span', {}, ({ baidu: _('Baidu'), google: _('Google'), github: 'GitHub' })[target]), label]);
          }))
        ])
      ]);
    };
    var enabled = section.option(form.Flag, 'enabled', _('Enable Stargate'));
    enabled.default = '0';
    enabled.rmempty = false;
    var inbound = m.section(form.NamedSection, 'inbound', 'inbound', _('Traffic'));
    inbound.anonymous = true;
    var transparent = inbound.option(form.Flag, 'transparent_proxy', _('LAN proxy'));
    transparent.default = '0';
    transparent.rmempty = false;
    var netbird = inbound.option(form.Flag, 'netbird_proxy', _('NetBird exit proxy'));
    netbird.default = '1';
    netbird.rmempty = false;
    netbird.depends('transparent_proxy', '1');
    transparent.validate = function(section_id, value) {
      if (value === '1' && enabled.formvalue('global') !== '1') return _('Enable Stargate first');
      return true;
    };
    return m.render().then(function(node) {
      function syncTransparent() {
        var local = node.querySelector('[data-name="enabled"] input[type="checkbox"], input[type="checkbox"][name$=".global.enabled"]');
        var trans = node.querySelector('[data-name="transparent_proxy"] input[type="checkbox"], input[type="checkbox"][name$=".inbound.transparent_proxy"]');
        if (!local || !trans) return;
        if (!local.checked && trans.checked) {
          trans.checked = false;
          trans.dispatchEvent(new Event('change', { bubbles: true }));
        }
        trans.disabled = !local.checked;
      }
      node.addEventListener('change', function(ev) {
        if (ev.target && ev.target.type === 'checkbox') syncTransparent();
      });
      syncTransparent();
      return node;
    });
  }
});
