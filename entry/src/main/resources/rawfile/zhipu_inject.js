'use strict';
(function () {
  if ((location.origin !== 'https://chatglm.cn' && location.origin !== 'https://original.chatglm.cn') ||
      window !== top || window.__fqZhipuActive) return;
  window.__fqZhipuActive = true;

  var done = false, prompt = '', sending = false, captured = false;
  var wait = function (ms) { return new Promise(function (resolve) { setTimeout(resolve, ms); }); };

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
  function fail(code) { finish({ error: code }); }

  function isChatUrl(url) {
    if (typeof url !== 'string' || !url) return false;
    return url.indexOf('/chatglm/') >= 0 && url.indexOf('stream') >= 0
      && url.indexOf('stop_stream') < 0 && url.indexOf('continue_stream') < 0;
  }

  // 智谱清言 SSE：data: {"parts":[{"role":"assistant","content":[{"type":"text","text":"..."}]}],"status":"init|finish"}
  // 同一 logic_id 的 text 可能重复推送全量或增量，按「重复忽略 / 前缀替换 / 否则拼接」合并。
  function parseResponse(raw) {
    var textMap = {};
    var order = [];
    var errorText = '';
    var doneFlag = false;

    function appendPartText(key, value) {
      if (typeof value !== 'string' || value.length === 0) return;
      if (!(key in textMap)) {
        textMap[key] = value;
        order.push(key);
        return;
      }
      var prev = textMap[key];
      if (value === prev || prev.indexOf(value) === 0) return;
      if (value.indexOf(prev) === 0) {
        textMap[key] = value;
      } else {
        textMap[key] = prev + value;
      }
    }

    function errorDesc(e) {
      if (!e) return '';
      if (typeof e === 'string') return e;
      if (typeof e === 'object') return String(e.message || e.code || e.type || 'error');
      return String(e);
    }

    function handleEvent(obj) {
      if (!obj || typeof obj !== 'object') return;
      var status = typeof obj.status === 'string' ? obj.status : '';
      if (status === 'error' || status === 'intervene' || obj.event === 'FatalError') {
        errorText = errorDesc(obj.last_error) || errorDesc(obj.message) || status;
        doneFlag = true;
        return;
      }
      if (status === 'finish') doneFlag = true;
      var parts = obj.parts;
      if (!Array.isArray(parts)) return;
      for (var i = 0; i < parts.length; i++) {
        var part = parts[i];
        if (!part || part.role !== 'assistant') continue;
        var baseKey = String(part.logic_id || part.id || 'main');
        var content = part.content;
        if (!Array.isArray(content)) continue;
        for (var j = 0; j < content.length; j++) {
          var item = content[j];
          if (!item || item.type !== 'text') continue;
          appendPartText(baseKey + ':' + j, item.text || '');
        }
      }
    }

    try {
      var lines = raw.split(/\r?\n/);
      for (var i = 0; i < lines.length; i++) {
        var line = lines[i].trim();
        if (!line) continue;
        if (line.indexOf('event:') === 0) {
          if (line.indexOf('FatalError') >= 0 || line.indexOf('error') >= 0) {
            errorText = 'stream error';
          }
          continue;
        }
        if (line.indexOf('data:') === 0) {
          var data = line.substring(5).trim();
          if (!data) continue;
          if (data === '[DONE]') { doneFlag = true; continue; }
          try { handleEvent(JSON.parse(data)); } catch (e) {}
        } else if (line.charAt(0) === '{') {
          try { handleEvent(JSON.parse(line)); } catch (e2) {}
        }
      }
    } catch (e3) {}

    var text = '';
    for (var k = 0; k < order.length; k++) text += textMap[order[k]];
    if (text.trim()) return { text: text };
    if (errorText) return { error: 'upstream' };
    return { error: 'reply' };
  }

  function parseAndFinish(text) {
    if (done) return;
    finish(parseResponse(text || ''));
  }

  /** 透传并旁路收集流式响应正文；ArkWeb 下对流式 Response 直接 clone().text() 可能失败。 */
  function tapResponse(resp) {
    if (resp.body && resp.body.getReader && typeof ReadableStream !== 'undefined') {
      try {
        var reader = resp.body.getReader();
        var decoder = typeof TextDecoder !== 'undefined' ? new TextDecoder() : null;
        var raw = '';
        var stream = new ReadableStream({
          pull: function (controller) {
            return reader.read().then(function (res) {
              if (res.done) {
                if (decoder) {
                  try { raw += decoder.decode(); } catch (eDec) {}
                }
                parseAndFinish(raw);
                controller.close();
                return;
              }
              if (decoder) {
                try { raw += decoder.decode(res.value, { stream: true }); } catch (eChunk) {}
              }
              controller.enqueue(res.value);
            }, function (err) {
              fail('reply');
              try { controller.error(err); } catch (eCtl) {}
            });
          }
        });
        return new Response(stream, {
          status: resp.status,
          statusText: resp.statusText,
          headers: resp.headers
        });
      } catch (eWrap) {
        // 包装失败时退回 clone 读取
      }
    }
    var clone = resp.clone ? resp.clone() : resp;
    clone.text().then(function (text) {
      parseAndFinish(text);
    }, function () {
      fail('reply');
    });
    return resp;
  }

  // ---- 网络拦截：由页面自身携带登录态/访客凭证发起请求，脚本只截获响应正文 ----
  var origFetch = window.fetch;
  window.fetch = function (input, init) {
    var url = typeof input === 'string' ? input : ((input && input.url) ? input.url : '');
    var pending = origFetch.apply(this, arguments);
    if (sending && !captured && isChatUrl(url)) {
      captured = true;
      return pending.then(function (resp) {
        if (!resp) { fail('reply'); return resp; }
        if (resp.status === 401) { fail('unauthorized'); return resp; }
        if (resp.status === 403) { fail('forbidden'); return resp; }
        if (resp.status === 429) { fail('rate'); return resp; }
        if (!resp.ok) { fail('upstream'); return resp; }
        return tapResponse(resp);
      }, function (err) { fail('upstream'); throw err; });
    }
    return pending;
  };

  var xhrProto = XMLHttpRequest.prototype;
  var xhrOpen = xhrProto.open, xhrSend = xhrProto.send;
  xhrProto.open = function (method, url) {
    this.__fqZhipuUrl = url;
    return xhrOpen.apply(this, arguments);
  };
  xhrProto.send = function (body) {
    if (sending && !captured && isChatUrl(this.__fqZhipuUrl)) {
      captured = true;
      this.addEventListener('load', function () {
        if (this.status === 401) { fail('unauthorized'); return; }
        if (this.status === 403) { fail('forbidden'); return; }
        if (this.status === 429) { fail('rate'); return; }
        if (this.status !== 200) { fail('upstream'); return; }
        try { parseAndFinish(this.responseText || ''); } catch (e) { fail('reply'); }
      });
      this.addEventListener('error', function () { fail('upstream'); });
      this.addEventListener('timeout', function () { fail('upstream'); });
      this.addEventListener('abort', function () { fail('upstream'); });
    }
    return xhrSend.apply(this, arguments);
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

  function findTextarea() {
    var list = document.querySelectorAll('textarea');
    for (var i = 0; i < list.length; i++) {
      var ph = list[i].placeholder || '';
      if (ph.indexOf('聊天') >= 0 || ph.indexOf('chat') >= 0) return list[i];
    }
    // 移动版（/miniapp/home）：输入框无 placeholder，位于 #search-input-box 内
    var mobileBox = document.querySelector('#search-input-box textarea');
    if (mobileBox) return mobileBox;
    var hiddenBox = document.querySelector('textarea.scroll-display-none');
    if (hiddenBox) return hiddenBox;
    return list.length > 0 ? list[0] : null;
  }

  /** 合成 pointer/mouse 事件序列：移动版发送控件由按下事件驱动，单纯 click() 不生效。 */
  function clickLikeUser(el) {
    var rect = el.getBoundingClientRect();
    var opts = {
      bubbles: true, cancelable: true, view: window,
      clientX: rect.x + rect.width / 2, clientY: rect.y + rect.height / 2,
      button: 0, buttons: 1
    };
    try { el.dispatchEvent(new PointerEvent('pointerdown', opts)); } catch (e1) {}
    el.dispatchEvent(new MouseEvent('mousedown', opts));
    try { el.dispatchEvent(new PointerEvent('pointerup', opts)); } catch (e2) {}
    el.dispatchEvent(new MouseEvent('mouseup', opts));
    el.dispatchEvent(new MouseEvent('click', opts));
  }

  function fillInput(box, text) {
    try {
      box.focus();
      var desc = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value');
      if (desc && desc.set) desc.set.call(box, text);
      else box.value = text;
      box.dispatchEvent(new Event('input', { bubbles: true }));
      box.dispatchEvent(new Event('change', { bubbles: true }));
    } catch (e) {}
  }

  async function submit() {
    try {
      if (location.pathname.indexOf('/login') === 0 || location.pathname.indexOf('/sign') === 0) {
        return fail('login');
      }
    } catch (e0) {}
    prompt = await waitPrompt();
    if (!prompt) return fail('input');
    await wait(400);
    var box = null;
    for (var i = 0; i < 100; i++) {
      box = findTextarea();
      if (box) break;
      await wait(100);
    }
    if (!box) return fail('input');
    sending = true;
    captured = false;
    fillInput(box, prompt);
    await wait(450);
    var button = document.querySelector('button[aria-label="发送"], [role="button"][aria-label="发送"]');
    var mobileSend = button ? null
      : (document.querySelector('.button-right-inner') || document.querySelector('.send-button-right'));
    if (button) {
      var cls = String(button.className || '');
      for (var j = 0; j < 20 && cls.indexOf('disabled') >= 0; j++) {
        await wait(100);
        cls = String(button.className || '');
      }
      button.click();
    } else if (mobileSend) {
      clickLikeUser(mobileSend);
    } else {
      box.dispatchEvent(new KeyboardEvent('keydown', {
        key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true
      }));
    }
    for (var k = 0; k < 80 && !captured; k++) await wait(100);
    if (!captured) {
      fail(document.querySelector('input[type="password"],input[type="tel"]') ? 'login' : 'send');
    }
  }

  submit().catch(function () { fail('input'); });
})();
