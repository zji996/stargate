'use strict';
'require view';
'require form';
'require fs';
'require ui';

function getCsrfToken() {
  if (typeof L !== 'undefined' && L.env && L.env.token)
    return L.env.token;
  var input = document.querySelector('input[name="token"]');
  return input ? input.value : '';
}

function runMaintenanceAction(cmd, confirmMsg, successFallback) {
  if (confirmMsg && !window.confirm(confirmMsg))
    return;
  return fs.exec('/usr/share/stargate/stargate.sh', [ cmd ])
    .then(function(res) {
      if (!res || res.code !== 0) {
        var errText = (res && (res.stderr || res.stdout)) || _('Action failed');
        ui.addNotification(null, E('pre', {}, errText), 'danger');
        return;
      }
      ui.addNotification(null, E('pre', {}, res.stdout || successFallback));
      window.setTimeout(function() { window.location.reload(); }, 800);
    })
    .catch(function(err) {
      ui.addNotification(null, E('pre', {}, (err && err.message) || _('Action failed')), 'danger');
    });
}

function uploadMaintenanceFile(url, fileInput, fileField, actionName, confirmMsg, button) {
  var file = fileInput && fileInput.files && fileInput.files[0];
  if (!file) {
    ui.addNotification(null, E('p', {}, _('Please select a file first.')), 'warning');
    return;
  }
  if (confirmMsg && !window.confirm(confirmMsg))
    return;

  var token = getCsrfToken();
  var data = new FormData();
  data.append('token', token);
  data.append(actionName, '1');
  data.append(fileField, file);

  if (button) button.disabled = true;
  var headers = {};
  if (token) headers['X-CSRF-Token'] = token;

  return fetch(url, { method: 'POST', headers: headers, body: data })
    .then(function(response) {
      return response.json().catch(function() { return null; }).then(function(result) {
        if (!response.ok)
          throw new Error((result && result.output) || ('HTTP ' + response.status));
        if (!result || !result.ok)
          throw new Error((result && result.output) || _('Action failed'));
        ui.addNotification(null, E('pre', {}, result.output || _('Operation completed.')));
        window.setTimeout(function() { window.location.reload(); }, 800);
      });
    })
    .catch(function(err) {
      ui.addNotification(null, E('pre', {}, (err && err.message) || _('Action failed')), 'danger');
    })
    .finally(function() {
      if (button) button.disabled = false;
    });
}

return view.extend({
  load: function() {
    return fs.exec_direct('/usr/share/stargate/stargate.sh', [ 'status' ])
      .then(function(out) { return JSON.parse(out || '{}'); })
      .catch(function() { return {}; });
  },

  render: function(status) {
    status = status || {};
    var m = new form.Map('stargate', _('Maintenance'));
    m.description = _('Maintain sing-box paths, future component upgrades, and Stargate backup restore.');

    var s = m.section(form.NamedSection, 'global', 'global', _('sing-box settings'));
    s.anonymous = true;

    var style = s.option(form.DummyValue, '_style', '');
    style.rawhtml = true;
    style.cfgvalue = function() {
      return E('style', {}, [
        '#cbi-stargate .cbi-section{max-width:1040px;margin:0 auto 18px;border-radius:8px;padding:0;overflow:hidden;box-shadow:0 0 .5rem 0 rgba(0,0,0,.22);background:rgba(127,127,127,.06)}',
        '#cbi-stargate .cbi-section>h3{margin:0;padding:16px 22px;font-size:16px;font-weight:700;line-height:1.3;background:rgba(127,127,127,.14);border-bottom:1px solid rgba(127,127,127,.12);color:inherit}',
        '#cbi-stargate .cbi-section-node{padding:0;margin:0;display:flex;flex-direction:column;gap:0}',
        '#cbi-stargate-global-_style{display:none!important}',
        '.stargate-maint-row{display:flex;align-items:center;min-height:64px;box-sizing:border-box;margin:0;padding:14px 22px;border-top:1px solid rgba(127,127,127,.12);width:100%}',
        '.stargate-maint-row:first-of-type{border-top:0}',
        '#cbi-stargate .cbi-value:not(#cbi-stargate-global-_style):not(#cbi-stargate-safety-_actions){display:flex!important;align-items:center!important;min-height:64px!important;box-sizing:border-box!important;margin:0!important;padding:14px 22px!important;border:0!important;border-top:1px solid rgba(127,127,127,.12)!important;width:100%!important;max-width:none!important;line-height:normal!important;background:none!important}',
        '#cbi-stargate .cbi-value>.cbi-value-title,#cbi-stargate .stargate-maint-label{float:none!important;position:static!important;display:block!important;width:200px!important;min-width:200px!important;max-width:200px!important;padding:0!important;margin:0!important;text-align:left!important;font-size:14px!important;font-weight:600!important;color:inherit!important;word-wrap:break-word!important}',
        '#cbi-stargate .cbi-value>.cbi-value-field,#cbi-stargate .stargate-maint-control{float:none!important;position:static!important;display:flex!important;align-items:center!important;gap:10px!important;flex:1 1 auto!important;min-width:0!important;padding:0!important;margin:0!important;width:auto!important}',
        '#cbi-stargate .cbi-value-field>div[data-ui-widget]{width:100%;max-width:480px}',
        '#cbi-stargate .cbi-value-field input[type="text"]{width:100%!important;max-width:480px!important;min-width:0!important;box-sizing:border-box!important}',
        '#cbi-stargate .cbi-value-description{display:none!important}',
        '.stargate-inline-form{display:flex;align-items:center;gap:10px;flex-wrap:wrap;width:100%}',
        '.stargate-inline-form input[type="file"],.stargate-maint-control input[type="file"]{max-width:320px;box-sizing:border-box}',
        '.stargate-maint-panel{width:100%}',
        '.stargate-maint-control .cbi-button,.stargate-maint-control a.cbi-button{min-width:110px;text-align:center;box-sizing:border-box}',
        '.stargate-maint-version{font-family:monospace;font-size:13.5px;opacity:.82;word-break:break-all}',
        '@media screen and (max-width:768px){',
        '  #cbi-stargate .cbi-value:not(#cbi-stargate-global-_style):not(#cbi-stargate-safety-_actions),.stargate-maint-row{flex-direction:column!important;align-items:flex-start!important;gap:8px!important;padding:12px 16px!important}',
        '  #cbi-stargate .cbi-value>.cbi-value-title,#cbi-stargate .stargate-maint-label{width:100%!important;max-width:none!important;margin-bottom:4px!important}',
        '  #cbi-stargate .cbi-value>.cbi-value-field,#cbi-stargate .stargate-maint-control{width:100%!important;flex-wrap:wrap!important}',
        '  #cbi-stargate .cbi-value-field>div[data-ui-widget],#cbi-stargate .cbi-value-field input[type="text"],.stargate-inline-form input[type="file"],.stargate-maint-control input[type="file"]{max-width:100%!important}',
        '}'
      ].join(''));
    };

    var bin = s.option(form.Value, 'singbox_bin', _('sing-box binary'));
    bin.default = '/usr/bin/sing-box';

    var currentVersion = s.option(form.DummyValue, '_current_version', _('Current version'));
    currentVersion.rawhtml = true;
    currentVersion.cfgvalue = function() {
      return E('span', { 'class': 'stargate-maint-version' }, status.singbox || _('not detected'));
    };

    var upgradeActions = s.option(form.DummyValue, '_upgrade_actions', _('Component upgrades'));
    upgradeActions.rawhtml = true;
    upgradeActions.cfgvalue = function() {
      var binaryInput = E('input', { 'type': 'file', 'aria-label': _('sing-box binary') });
      return E('div', { 'class': 'stargate-inline-form' }, [
        binaryInput,
        E('button', {
          'type': 'button',
          'class': 'btn cbi-button cbi-button-action',
          'click': ui.createHandlerFn(this, function(ev) {
            return uploadMaintenanceFile(
              L.url('admin/services/stargate/singbox_upgrade'),
              binaryInput,
              'binary',
              'upgrade',
              _('Replace sing-box with this file?'),
              ev.currentTarget
            );
          })
        }, _('Upload upgrade')),
        E('button', {
          'type': 'button',
          'class': 'btn cbi-button',
          'click': ui.createHandlerFn(this, function() {
            return runMaintenanceAction('singbox-rollback', _('Rollback sing-box?'), _('Rollback'));
          })
        }, _('Rollback'))
      ]);
    };

    var backup = m.section(form.NamedSection, 'safety', 'safety', _('Backup restore'));
    backup.anonymous = true;

    var actions = backup.option(form.DummyValue, '_actions', '');
    actions.rawhtml = true;
    actions.cfgvalue = function() {
      var archiveInput = E('input', { 'type': 'file', 'accept': '.tar.gz,.tgz,application/gzip', 'aria-label': _('Restore backup file') });
      return E('div', { 'class': 'stargate-maint-panel' }, [
        E('style', {}, [
          '#cbi-stargate-safety-_actions{display:block!important;margin:0!important;padding:0!important;border:0!important;width:100%!important;line-height:normal!important}',
          '#cbi-stargate-safety-_actions>.cbi-value-title{display:none!important}',
          '#cbi-stargate-safety-_actions>.cbi-value-field{display:block!important;margin:0!important;width:100%!important}'
        ].join('')),
        E('div', { 'class': 'stargate-maint-row' }, [
          E('div', { 'class': 'stargate-maint-label' }, _('Create backup file')),
          E('div', { 'class': 'stargate-maint-control' }, E('a', { 'class': 'cbi-button cbi-button-apply', 'href': L.url('admin/services/stargate/backup_download') }, _('Download backup')))
        ]),
        E('div', { 'class': 'stargate-maint-row' }, [
          E('div', { 'class': 'stargate-maint-label' }, _('Restore backup file')),
          E('div', { 'class': 'stargate-maint-control' }, [
            archiveInput,
            E('button', {
              'type': 'button',
              'class': 'btn cbi-button cbi-button-action',
              'click': ui.createHandlerFn(this, function(ev) {
                return uploadMaintenanceFile(
                  L.url('admin/services/stargate/backup_restore'),
                  archiveInput,
                  'archive',
                  'restore',
                  _('Replace current configuration with this backup?'),
                  ev.currentTarget
                );
              })
            }, _('Restore backup'))
          ])
        ]),
        E('div', { 'class': 'stargate-maint-row' }, [
          E('div', { 'class': 'stargate-maint-label' }, _('Restore default config')),
          E('div', { 'class': 'stargate-maint-control' }, E('button', {
            'type': 'button',
            'class': 'btn cbi-button cbi-button-negative',
            'click': ui.createHandlerFn(this, function() {
              return runMaintenanceAction('reset-defaults', _('Reset Stargate config to defaults and stop the service?'), _('Reset'));
            })
          }, _('Reset')))
        ]),
        E('div', { 'class': 'stargate-maint-row' }, [
          E('div', { 'class': 'stargate-maint-label' }, _('Rollback generated config')),
          E('div', { 'class': 'stargate-maint-control' }, E('button', {
            'type': 'button',
            'class': 'btn cbi-button',
            'click': ui.createHandlerFn(this, function() {
              return runMaintenanceAction('rollback', _('Rollback generated configuration?'), _('Rollback'));
            })
          }, _('Rollback')))
        ])
      ]);
    };

    return m.render();
  }
});
