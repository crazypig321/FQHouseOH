'use strict';
(function () {
  if (location.origin !== 'https://chat.deepseek.com' || window !== top || window.__fqDeepSeekActive) return;
  window.__fqDeepSeekActive = true;

  var done = false, sent = false, challenge = false;
  var prompt = '';
  var wait = function (ms) { return new Promise(function (resolve) { setTimeout(resolve, ms); }); };

  // 结果写入隐藏 DOM 节点，由应用侧 runJavaScript 轮询读取（DOM 在注入脚本与页面主世界间共享）。
  function finish(result) {
    if (done) return;
    done = true;
    try {
      var payload;
      if (result && typeof result.text === 'string' && result.text.trim()) {
        payload = JSON.stringify({ text: result.text });
      } else {
        payload = JSON.stringify({ error: (result && result.error) || 'reply' });
      }
      var el = document.getElementById('__fqds_result');
      if (!el && document.documentElement) {
        el = document.createElement('pre');
        el.id = '__fqds_result';
        el.style.display = 'none';
        document.documentElement.appendChild(el);
      }
      if (el) el.textContent = payload;
    } catch (e) {}
  }
  function fail(code) {
    finish({ error: code });
  }

  function markChallenge() {
    challenge = true;
    sent = false;
    try {
      if (document.documentElement) document.documentElement.setAttribute('data-fqds-challenge', '1');
    } catch (e) {}
  }

  function readReply(raw) {
    var fragments = [], path = '', status = '', event = '', complete = false, activeIndex = -1;
    function update(patch, base) {
      if (!patch || typeof patch !== 'object') return;
      base = base || '';
      var value = patch.v;
      if (value && value.response) {
        var r = value.response;
        if (r.thinking_enabled || r.search_enabled || r.search_triggered) throw new Error('mode');
        status = r.quasi_status === 'FINISHED' ? 'FINISHED' : (r.status || '');
        fragments = r.fragments || [{ type: 'RESPONSE', content: r.content || '' }];
        activeIndex = fragments.length - 1;
        path = '';
        return;
      }
      if (patch.p == null && typeof value === 'string') {
        var part = fragments[activeIndex];
        if (part && part.type === 'RESPONSE') part.content = (part.content || '') + value;
        return;
      }
      if (patch.p != null) path = (base + patch.p).replace(/^response(?:\/|$)/, '');
      if (patch.o === 'BATCH' && Array.isArray(value)) {
        var prefix = path ? path + '/' : '';
        for (var i = 0; i < value.length; i++) update(value[i], prefix);
      } else if (path === 'status' || (path === 'quasi_status' && value === 'FINISHED')) {
        status = value;
      } else if ((path === 'thinking_enabled' || path === 'search_enabled' || path === 'search_triggered') && value === true) {
        throw new Error('mode');
      } else if (path === 'fragments' && Array.isArray(value)) {
        fragments = patch.o === 'APPEND' ? fragments.concat(value) : value;
        activeIndex = fragments.length - 1;
      } else if (typeof value === 'string') {
        var match = /^fragments\/(-?\d+)\/content$/.exec(path);
        if (path !== 'content' && !match) return;
        var idx = match ? Number(match[1]) : -1;
        activeIndex = idx === -1 ? fragments.length - 1 : idx;
        var target = fragments[activeIndex];
        if (target && target.type === 'RESPONSE') {
          target.content = (patch.o === 'SET' ? '' : (target.content || '')) + value;
        }
      }
    }
    var rows = raw.split(/\r?\n/);
    for (var i = 0; i < rows.length; i++) {
      var line = rows[i];
      if (!line) { event = ''; continue; }
      if (line.startsWith('event:')) {
        event = line.slice(6).trim();
        if (event === 'error') throw new Error('upstream');
        if (event === 'finish' || (event === 'close' && !status)) complete = true;
      } else if (line.startsWith('data:')) {
        var data = line.slice(5).trim();
        if (data === '[DONE]') complete = true;
        else if (data && (!event || event === 'message')) update(JSON.parse(data));
      }
    }
    if (status !== 'FINISHED' && !(complete && (!status || status === 'WIP'))) throw new Error('incomplete');
    var text = fragments.filter(function (f) { return f.type === 'RESPONSE'; })
      .map(function (f) { return f.content || ''; }).join('');
    if (!text.trim()) throw new Error('empty');
    return text;
  }

  function receive(status, text) {
    if (status === 401) return fail('unauthorized');
    if (status === 403) return fail('forbidden');
    if (status === 429) return fail('rate');
    if (status !== 200) return fail('upstream');
    try {
      var obj = JSON.parse(text);
      if (obj && (obj.code === 40303 || obj.msg === 'CHALLENGE_REQUIRED')) {
        markChallenge();
        return;
      }
    } catch (eJson) {}
    try { finish({ text: readReply(text) }); }
    catch (e) {
      fail(e.message === 'mode' ? 'mode' : 'reply');
    }
  }

  function isChat(url) {
    try {
      var u = new URL(url, location.href);
      return u.origin === location.origin && /^\/api\/v0\/chat\/completion\/?$/.test(u.pathname);
    } catch (e) {
      return false;
    }
  }

  function lockBody(body) {
    if (done || sent) throw new Error('duplicate');
    var data = JSON.parse(body);
    if (!data.chat_session_id || (!challenge && data.parent_message_id != null) ||
        typeof data.prompt !== 'string' || data.prompt.trim() !== prompt.trim() ||
        (data.ref_file_ids && data.ref_file_ids.length)) {
      throw new Error('unexpected request');
    }
    sent = true;
    return JSON.stringify(Object.assign({}, data, {
      model_type: 'default', thinking_enabled: false, search_enabled: false
    }));
  }

  var opened = new WeakMap();
  var proto = XMLHttpRequest.prototype;
  var open = proto.open, send = proto.send;
  proto.open = function (method, url) {
    opened.set(this, isChat(url));
    return open.apply(this, arguments);
  };
  proto.send = function (body) {
    if (!opened.get(this)) return send.apply(this, arguments);
    try {
      var locked = lockBody(body);
      this.addEventListener('load', function () {
        try {
          var text = this.responseType === 'arraybuffer'
            ? new TextDecoder().decode(this.response) : this.responseText;
          receive(this.status, text);
        } catch (e) { fail('reply'); }
      });
      ['error', 'timeout', 'abort'].forEach(function (event) {
        this.addEventListener(event, function () { fail('upstream'); });
      }.bind(this));
      return send.call(this, locked);
    } catch (e) {
      fail('payload');
      this.abort();
    }
  };

  var originalFetch = window.fetch;
  window.fetch = async function (input, init) {
    var url = input instanceof Request ? input.url : input;
    if (!isChat(url)) return originalFetch.apply(this, arguments);
    var request;
    try {
      var source = new Request(input, init);
      var raw = await source.clone().text();
      request = new Request(source, { body: lockBody(raw) });
    } catch (e) {
      fail('payload');
      throw e;
    }
    try {
      var response = await originalFetch.call(window, request);
      response.clone().text().then(function (text) {
        receive(response.status, text);
      }, function () { fail('reply'); });
      return response;
    } catch (e) {
      fail('upstream');
      throw e;
    }
  };

  async function waitPrompt() {
    for (var i = 0; i < 80; i++) {
      try {
        var root = document.documentElement;
        var p = root ? root.getAttribute('data-fqds-prompt') : null;
        if (typeof p === 'string' && p.trim()) return p;
      } catch (e) {}
      await wait(100);
    }
    return '';
  }

  async function submit() {
    if (/^\/(sign_in|sign_up|login)(\/|$)/.test(location.pathname)) return fail('login');
    prompt = await waitPrompt();
    if (!prompt) return fail('input');
    await wait(500);
    if (/^\/(sign_in|sign_up|login)(\/|$)/.test(location.pathname)) return fail('login');
    var box = null;
    for (var i = 0; i < 80; i++) {
      if (/^\/(sign_in|sign_up|login)(\/|$)/.test(location.pathname)) return fail('login');
      box = document.querySelector('textarea:not([disabled]):not([readonly])');
      if (box) break;
      await wait(100);
    }
    if (!box) return fail('input');
    if (/\/chat\/s\//.test(location.pathname) || document.querySelector('.ds-markdown')) return fail('session');
    box.focus();
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(box, prompt);
    box.dispatchEvent(new Event('input', { bubbles: true }));
    await wait(180);
    if (box.value.trim() !== prompt.trim()) return fail('input');
    var parent = box.parentElement, clicked = false;
    for (var n = 0; parent && n < 7 && parent !== document.body; n++, parent = parent.parentElement) {
      var button = parent.querySelector('[role="button"].ds-button--primary, button[type="submit"], [aria-label="发送"], [aria-label="Send"]');
      if (button && !button.disabled && button.getAttribute('aria-disabled') !== 'true') {
        clicked = true;
        button.click();
        break;
      }
    }
    if (!clicked) {
      box.dispatchEvent(new KeyboardEvent('keydown', {
        key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true
      }));
    }
    await wait(9000);
    if (!sent && !challenge) fail(document.querySelector('input[type="password"],input[type="tel"]') ? 'login' : 'send');
  }

  submit().catch(function () { fail('input'); });
})();
