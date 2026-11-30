'use strict';
'require view';
'require form';
'require fs';
'require uci';

function isValidPort(val) {
  if (!val) return false;
  if (!/^[1-9][0-9]*$/.test(val)) return false;
  var num = parseInt(val, 10);
  return num >= 1 && num <= 65535;
}

return view.extend({
  load: function() {
    return Promise.all([
      uci.load('stargate'),
      fs.exec_direct('/usr/share/stargate/stargate.sh', [ 'node-next-ports' ])
        .then(function(out) {
          var m = (out || '').trim().match(/^([0-9]+)\s+([0-9]+)$/);
          return m ? { socks: m[1], http: m[2] } : { socks: '10818', http: '10819' };
        })
        .catch(function() { return { socks: '10818', http: '10819' }; })
    ]);
  },

  render: function(data) {
    var nextPorts = (data && data[1]) || { socks: '10818', http: '10819' };
    var m = new form.Map('stargate', _('Node'));

    m.description = _('Manage AnyTLS and VLESS nodes. Use a node to copy it into the active sing-box config.');

    var s = m.section(form.NamedSection, 'node', 'node', _('Active node'));
    s.anonymous = true;

    var type = s.option(form.ListValue, 'type', _('Protocol'));
    type.value('anytls', 'AnyTLS');
    type.value('vless', 'VLESS');
    type.default = 'anytls';

    var label = s.option(form.Value, 'label', _('Label'));
    label.default = 'primary';

    var server = s.option(form.Value, 'server', _('Server'));
    server.placeholder = 'example.com';
    server.rmempty = false;

    var port = s.option(form.Value, 'server_port', _('Port'));
    port.datatype = 'port';
    port.default = '443';

    var password = s.option(form.Value, 'password', _('Password'));
    password.password = true;
    password.depends('type', 'anytls');

    var uuid = s.option(form.Value, 'uuid', 'UUID');
    uuid.password = true;
    uuid.depends('type', 'vless');

    var security = s.option(form.ListValue, 'security', _('Security'));
    security.value('reality', 'Reality');
    security.value('tls', 'TLS');
    security.value('none', 'None');
    security.default = 'reality';
    security.depends('type', 'vless');

    var sni = s.option(form.Value, 'sni', _('SNI'));
    sni.placeholder = 'example.com';

    var fp = s.option(form.Value, 'fp', _('Fingerprint'));
    fp.default = 'chrome';
    fp.placeholder = 'chrome';
    fp.depends('type', 'vless');

    var pbk = s.option(form.Value, 'pbk', _('Reality Public Key (pbk)'));
    pbk.depends({ type: 'vless', security: 'reality' });

    var sid = s.option(form.Value, 'sid', _('Reality Short ID (sid)'));
    sid.depends({ type: 'vless', security: 'reality' });

    var transport = s.option(form.ListValue, 'transport', _('Transport'));
    transport.value('tcp', 'TCP');
    transport.value('ws', 'WebSocket (ws)');
    transport.value('grpc', 'gRPC');
    transport.value('http', 'HTTP');
    transport.value('httpupgrade', 'HTTPUpgrade');
    transport.value('xhttp', 'XHTTP');
    transport.default = 'tcp';
    transport.depends('type', 'vless');

    var flow = s.option(form.Value, 'flow', _('Flow'));
    flow.placeholder = 'xtls-rprx-vision';
    flow.depends('type', 'vless');

    var path = s.option(form.Value, 'path', _('Path'));
    path.placeholder = '/';
    path.depends({ type: 'vless', transport: 'ws' });
    path.depends({ type: 'vless', transport: 'http' });
    path.depends({ type: 'vless', transport: 'httpupgrade' });
    path.depends({ type: 'vless', transport: 'xhttp' });

    var host = s.option(form.Value, 'host', _('Host'));
    host.placeholder = 'example.com';
    host.depends({ type: 'vless', transport: 'ws' });
    host.depends({ type: 'vless', transport: 'http' });
    host.depends({ type: 'vless', transport: 'httpupgrade' });
    host.depends({ type: 'vless', transport: 'xhttp' });

    var serviceName = s.option(form.Value, 'service_name', _('gRPC Service Name'));
    serviceName.depends({ type: 'vless', transport: 'grpc' });

    var xhttpMode = s.option(form.ListValue, 'xhttp_mode', _('XHTTP Mode'));
    xhttpMode.value('auto', 'auto');
    xhttpMode.value('packet-up', 'packet-up');
    xhttpMode.value('stream-up', 'stream-up');
    xhttpMode.value('stream-one', 'stream-one');
    xhttpMode.default = 'auto';
    xhttpMode.depends({ type: 'vless', transport: 'xhttp' });

    var xhttpExtra = s.option(form.TextValue, 'xhttp_extra', _('XHTTP Extra JSON'));
    xhttpExtra.rows = 3;
    xhttpExtra.depends({ type: 'vless', transport: 'xhttp' });

    var insecure = s.option(form.Flag, 'insecure', _('Allow insecure TLS'));
    insecure.default = '1';
    insecure.rmempty = false;
    insecure.depends('type', 'anytls');
    insecure.depends({ type: 'vless', security: 'tls' });

    var i = m.section(form.NamedSection, 'inbound', 'inbound', _('Inbound ports'));
    i.description = _('Global default inbound and dedicated proxy inbounds. Dedicated ports can be bound to specific egress nodes for device-specific routing.');
    i.anonymous = true;

    var socksListen = i.option(form.Value, 'socks_listen', _('SOCKS listen'));
    socksListen.default = '127.0.0.1';
    var socksPort = i.option(form.Value, 'socks_port', _('SOCKS port'));
    socksPort.datatype = 'port';
    socksPort.default = '10808';

    var httpListen = i.option(form.Value, 'http_listen', _('HTTP listen'));
    httpListen.default = '127.0.0.1';
    var httpPort = i.option(form.Value, 'http_port', _('HTTP port'));
    httpPort.datatype = 'port';
    httpPort.default = '10809';

    httpPort.validate = function(section_id, value) {
      var sv = (socksPort.formvalue(section_id) || '').trim();
      var hv = (value || '').trim();
      if (sv && hv && sv === hv)
        return _('SOCKS and HTTP ports cannot be the same.');
      return true;
    };

    // Dedicated ports only. Nodes themselves are added, edited and removed
    // through the backend actions so validation stays in one place.
    var n = m.section(form.GridSection, 'node_item', _('Dedicated inbound ports'));
    n.description = _('Assign dedicated LAN SOCKS/HTTP ports to specific nodes for device-specific routing without exposing unused nodes. Listening on 0.0.0.0 exposes the port on every interface, so keep WAN input closed in the firewall.');
    n.anonymous = false;
    n.addremove = false;

    var nLabel = n.option(form.DummyValue, 'label', _('Bound node'));
    var nPortLabel = n.option(form.Value, 'port_label', _('Purpose'));
    nPortLabel.placeholder = _('e.g. Living room TV / Workstation');

    var nEnablePort = n.option(form.Flag, 'enable_port', _('Dedicated port'));
    nEnablePort.default = '0';
    nEnablePort.rmempty = false;

    var nSocksPort = n.option(form.Value, 'socks_port', _('SOCKS port'));
    nSocksPort.datatype = 'port';
    nSocksPort.placeholder = nextPorts.socks;
    nSocksPort.depends('enable_port', '1');

    var nHttpPort = n.option(form.Value, 'http_port', _('HTTP port'));
    nHttpPort.datatype = 'port';
    nHttpPort.placeholder = nextPorts.http;
    nHttpPort.depends('enable_port', '1');

    var nListen = n.option(form.Value, 'listen', _('Listen address'));
    nListen.datatype = 'ipaddr';
    nListen.default = '0.0.0.0';
    nListen.depends('enable_port', '1');

    function validateDedicatedPort(section_id, value, kind) {
      if (nEnablePort.formvalue(section_id) !== '1')
        return true;

      var sv = (kind === 'socks' ? value : nSocksPort.formvalue(section_id) || '').trim();
      var hv = (kind === 'http' ? value : nHttpPort.formvalue(section_id) || '').trim();
      var current = (value || '').trim();

      if (!sv && !hv)
        return _('At least one port (SOCKS or HTTP) is required.');
      if (!current)
        return true;
      if (!isValidPort(current))
        return _('Invalid port (1-65535).');
      if (sv && hv && sv === hv)
        return _('SOCKS and HTTP ports cannot be the same.');

      var mainSocks = (socksPort.formvalue('inbound') || uci.get('stargate', 'inbound', 'socks_port') || '10808').trim();
      var mainHttp = (httpPort.formvalue('inbound') || uci.get('stargate', 'inbound', 'http_port') || '10809').trim();
      var transPort = (uci.get('stargate', 'inbound', 'transparent_port') || '12345').trim();
      var dnsPort = (uci.get('stargate', 'dns', 'hijack_port') || '1053').trim();

      if (current === mainSocks || current === mainHttp || current === transPort || current === dnsPort)
        return _('Port conflicts with a reserved Stargate port.');

      var items = uci.sections('stargate', 'node_item') || [];
      for (var idx = 0; idx < items.length; idx++) {
        var other = items[idx];
        var otherId = other['.name'];
        if (otherId === section_id) continue;
        var otherEnabled = nEnablePort.formvalue(otherId);
        if (otherEnabled === null || otherEnabled === undefined)
          otherEnabled = other.enable_port;
        if (String(otherEnabled) !== '1') continue;
        var otherSocks = (nSocksPort.formvalue(otherId) !== null && nSocksPort.formvalue(otherId) !== undefined)
          ? String(nSocksPort.formvalue(otherId)).trim()
          : String(other.socks_port || '').trim();
        var otherHttp = (nHttpPort.formvalue(otherId) !== null && nHttpPort.formvalue(otherId) !== undefined)
          ? String(nHttpPort.formvalue(otherId)).trim()
          : String(other.http_port || '').trim();
        if (current === otherSocks || current === otherHttp)
          return _('Port is already occupied by another node.');
      }
      return true;
    }

    nSocksPort.validate = function(section_id, value) {
      return validateDedicatedPort(section_id, value, 'socks');
    };
    nHttpPort.validate = function(section_id, value) {
      return validateDedicatedPort(section_id, value, 'http');
    };

    return m.render();
  }
});
