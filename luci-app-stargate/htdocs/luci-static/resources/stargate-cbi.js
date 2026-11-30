'use strict';
(function() {
  var form = document.querySelector('form[name="cbi"]');
  if (!form) return;
  form.id = 'stargate-cbi-form';
  function syncSurface() {
    var section = form.querySelector('.cbi-section');
    while (section) {
      var color = getComputedStyle(section).backgroundColor;
      if (color !== 'rgba(0, 0, 0, 0)' && color !== 'transparent') {
        form.style.setProperty('--sg-surface', color);
        break;
      }
      section = section.parentElement;
    }
  }
  syncSurface();
  window.addEventListener('load', syncSurface);
  window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', syncSurface);
  var feedback = document.getElementById('stargate-feedback');
  function message(text, kind) {
    if (!feedback) return;
    feedback.textContent = text;
    feedback.classList.remove('sg-feedback-ok', 'sg-feedback-err');
    if (kind === 'ok') feedback.classList.add('sg-feedback-ok');
    else if (kind === 'err') feedback.classList.add('sg-feedback-err');
    feedback.scrollIntoView({ block: 'nearest' });
  }
  function setWorkingState(button) {
    if (!button) return;
    var label = button.dataset.working || 'Working...';
    button.disabled = true;
    button.setAttribute('aria-busy', 'true');
    if (button.tagName === 'INPUT') button.value = label;
    else button.textContent = label;
  }
  function setHidden(name, value) {
    var input = form.querySelector('input[name="' + name + '"]');
    if (!input) {
      input = document.createElement('input');
      input.type = 'hidden';
      input.name = name;
      form.appendChild(input);
    }
    input.value = value;
  }
  document.addEventListener('click', function(ev) {
    var button = ev.target.closest('[data-stargate-action]');
    if (!button || button.disabled) return;
    ev.preventDefault();
    if (button.dataset.confirm && !window.confirm(button.dataset.confirm)) return;
    var field = button.dataset.field;
    if (field) setHidden(field, button.dataset.stargateAction);
    if (button.dataset.node) setHidden('node_id', button.dataset.node);
    if (button.dataset.portNode) setHidden('port_node_id', button.dataset.portNode);
    setWorkingState(button);
    if (typeof form.requestSubmit === 'function') form.requestSubmit();
    else form.submit();
  });
  document.querySelectorAll('[data-upload-url]').forEach(function(button) {
    button.addEventListener('click', async function() {
      var noFileMsg = button.dataset.msgNoFile || 'Please select a file first.';
      var workingMsg = button.dataset.msgWorking || 'Processing, please wait...';
      var doneMsg = button.dataset.msgDone || 'Operation completed.';
      var failedMsg = button.dataset.msgFailed || 'Operation failed';
      var fileInput = document.getElementById(button.dataset.file);
      var file = fileInput && fileInput.files && fileInput.files[0];
      if (!file) { message(noFileMsg, 'err'); return; }
      if (button.dataset.confirm && !window.confirm(button.dataset.confirm)) return;
      var tokenEl = form.querySelector('[name="token"]');
      var token = tokenEl ? tokenEl.value : '';
      var data = new FormData();
      data.append('token', token);
      data.append(button.dataset.uploadAction, '1');
      data.append(button.dataset.fileField, file);
      var origText = button.tagName === 'INPUT' ? button.value : button.textContent;
      setWorkingState(button);
      message(workingMsg);
      try {
        var headers = {};
        if (token) headers['X-CSRF-Token'] = token;
        var response = await fetch(button.dataset.uploadUrl, {
          method: 'POST',
          headers: headers,
          body: data
        });
        var result = null;
        try { result = await response.json(); } catch (_err) { result = null; }
        if (!response.ok) {
          throw new Error((result && result.output) || ('HTTP ' + response.status));
        }
        if (!result || !result.ok) {
          throw new Error((result && result.output) || failedMsg);
        }
        message(result.output || doneMsg, 'ok');
        window.setTimeout(function() { window.location.reload(); }, 800);
      } catch (e) {
        message(failedMsg + ': ' + (e && e.message ? e.message : String(e)), 'err');
      } finally {
        button.disabled = false;
        button.removeAttribute('aria-busy');
        if (button.tagName === 'INPUT') button.value = origText;
        else button.textContent = origText;
      }
    });
  });
  document.querySelectorAll('.stargate-node-field').forEach(function(field, index) {
    var label = field.querySelector('label'), input = field.querySelector('input,select,textarea');
    if (!label || !input) return;
    if (!input.id) input.id = 'stargate-field-' + index;
    label.htmlFor = input.id;
    input.autocomplete = 'off';
    if (input.name && input.name.endsWith('_port')) {
      input.type = 'number';
      input.min = '1';
      input.max = '65535';
    }
  });
  document.querySelectorAll('.stargate-node-dialog').forEach(function(dialog) {
    dialog.setAttribute('role', 'dialog');
    dialog.setAttribute('aria-modal', 'true');
    var titleEl = dialog.querySelector('.stargate-node-dialog-title');
    if (titleEl) dialog.setAttribute('aria-label', titleEl.textContent);
    var closeBtn = dialog.querySelector('.stargate-node-x');
    if (closeBtn && !closeBtn.getAttribute('aria-label')) {
      closeBtn.setAttribute('aria-label', closeBtn.dataset.labelClose || 'Close');
    }
    dialog.addEventListener('keydown', function(ev) {
      if (ev.key !== 'Tab') return;
      var fields = Array.from(dialog.querySelectorAll('button,input,select,textarea')).filter(function(el) {
        return !el.disabled && el.offsetParent;
      });
      if (!fields.length) return;
      var first = fields[0], last = fields[fields.length - 1];
      if (ev.shiftKey && document.activeElement === first) { ev.preventDefault(); last.focus(); }
      else if (!ev.shiftKey && document.activeElement === last) { ev.preventDefault(); first.focus(); }
    });
  });
  function setModalFormBinding(modal, attach) {
    if (!modal) return;
    modal.querySelectorAll('input,select,textarea,button').forEach(function(input) {
      if (attach) input.setAttribute('form', form.id);
      else input.removeAttribute('form');
    });
  }
  document.querySelectorAll('.stargate-node-modal').forEach(function(modal) {
    setModalFormBinding(modal, modal.classList.contains('stargate-node-modal-open'));
    document.body.appendChild(modal);
  });
  var previousFocus;
  var openModal = window.stargateOpenNodeModal, closeModal = window.stargateCloseNodeModal;
  if (openModal) {
    window.stargateOpenNodeModal = function(id) {
      previousFocus = document.activeElement;
      setModalFormBinding(document.getElementById(id), true);
      openModal(id);
    };
  }
  if (closeModal) {
    window.stargateCloseNodeModal = function(el) {
      var modal = el;
      while (modal && (!modal.classList || !modal.classList.contains('stargate-node-modal'))) {
        modal = modal.parentNode;
      }
      setModalFormBinding(modal, false);
      closeModal(el);
      if (previousFocus && previousFocus.focus) previousFocus.focus();
    };
  }
})();
