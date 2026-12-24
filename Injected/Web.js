// Injected at the start of every page of a WKWebView (see Web.m). Reports to Simulacro what
// the console writes and the fetch and XMLHttpRequest calls.
// ponytail: a stream of server-sent events is logged when it opens, with its headers and without its messages.
(function () {
  if (window.__simulacro) return;
  window.__simulacro = true;
  const send = (m) => { try { webkit.messageHandlers.simulacro.postMessage(m); } catch (e) {} };
  const text = (v) => {
    if (typeof v === 'string') return v;
    if (v instanceof Error) return v.stack || String(v);
    try { const j = JSON.stringify(v); return j === undefined ? String(v) : j; } catch (e) { return String(v); }
  };

  ['log', 'info', 'warn', 'error', 'debug'].forEach((level) => {
    const original = console[level];
    console[level] = function (...args) {
      send({ kind: 'console', level, message: clip(args.map(text).join(' ')), page: location.href });
      return original.apply(console, args);
    };
  });
  addEventListener('error', (e) => send({
    kind: 'console', level: 'error', page: location.href,
    message: (e.message || 'Error') + (e.filename ? ' (' + e.filename + ':' + e.lineno + ')' : ''),
  }));
  addEventListener('unhandledrejection', (e) => send({
    kind: 'console', level: 'error', page: location.href, message: 'Unhandled promise rejection: ' + text(e.reason),
  }));

  // One line per loaded page: leaves a record of the web view even if the page writes nothing to the console.
  if (window === window.top) addEventListener('DOMContentLoaded', () => send({
    kind: 'console', level: 'page', page: location.href, message: 'Page loaded: ' + (document.title || location.host || location.href),
  }));

  const CAP = 262144;
  const clip = (s) => {
    if (s == null) return '';
    if (typeof s !== 'string') return '<non-text body>';
    return s.length > CAP ? s.slice(0, CAP) + '\n… (' + s.length + ' characters in total)' : s;
  };
  const headersOf = (h) => { const o = {}; try { new Headers(h || {}).forEach((v, k) => { o[k] = v; }); } catch (e) {} return o; };
  // Reads at most CAP characters and then lets go: a stream that never ends (server-sent events) would otherwise be
  // buffered whole, forever, and its entry would never be logged.
  const bodyOf = async (response) => {
    if (!response.body) return clip(await response.text());
    const reader = response.body.getReader(), decoder = new TextDecoder();
    let body = '';
    for (;;) {
      const { done, value } = await reader.read();
      if (done) return body;
      body += decoder.decode(value, { stream: true });
      if (body.length > CAP) { reader.cancel(); return body.slice(0, CAP) + '\n… (cut at ' + CAP + ' characters)'; }
    }
  };
  const textual = (type) => !type || /json|text|xml|javascript|html|urlencoded/i.test(type);
  const absolute = (u) => { try { return new URL(u, location.href).href; } catch (e) { return String(u); } };

  const realFetch = window.fetch;
  if (realFetch) window.fetch = function (input, init) {
    const start = Date.now();
    const request = input instanceof Request ? input : null;
    const entry = {
      kind: 'net', page: location.href,
      method: String((init && init.method) || (request && request.method) || 'GET').toUpperCase(),
      url: absolute(request ? request.url : input),
      requestHeaders: Object.assign(headersOf(request && request.headers), headersOf(init && init.headers)),
      requestBody: clip(init && init.body),
    };
    const done = (more) => send(Object.assign(entry, more, { ms: Date.now() - start }));
    return realFetch.apply(this, arguments).then((response) => {
      const result = { status: response.status, responseHeaders: headersOf(response.headers) };
      // Copying a stream splits it in two, and the page closing its half would not close the connection.
      if (/event-stream/i.test(response.headers.get('content-type') || '')) done(Object.assign(result, { responseBody: '<event stream>' }));
      else if (!textual(response.headers.get('content-type'))) done(Object.assign(result, { responseBody: '<binary body>' }));
      else bodyOf(response.clone()).then((t) => done(Object.assign(result, { responseBody: t })), () => done(result));
      return response;
    }, (error) => { done({ status: 0, error: String(error) }); throw error; });
  };

  const X = XMLHttpRequest.prototype, open = X.open, sendX = X.send, setHeader = X.setRequestHeader;
  X.open = function (method, url) {
    this.__simulacro = { kind: 'net', page: location.href, method: String(method).toUpperCase(), url: absolute(url), requestHeaders: {} };
    return open.apply(this, arguments);
  };
  X.setRequestHeader = function (key, value) {
    if (this.__simulacro) this.__simulacro.requestHeaders[key] = String(value);
    return setHeader.apply(this, arguments);
  };
  X.send = function (body) {
    const entry = this.__simulacro, start = Date.now();
    if (entry) {
      entry.requestBody = clip(body);
      this.addEventListener('loadend', () => {
        entry.status = this.status;
        entry.responseHeaders = {};
        (this.getAllResponseHeaders() || '').trim().split(/\r?\n/).forEach((line) => {
          const i = line.indexOf(':');
          if (i > 0) entry.responseHeaders[line.slice(0, i).trim()] = line.slice(i + 1).trim();
        });
        let body = '';
        try {
          body = this.responseType === '' || this.responseType === 'text' ? this.responseText
            : this.responseType === 'json' ? JSON.stringify(this.response) : '<' + this.responseType + ' body>';
        } catch (e) {}
        entry.responseBody = clip(body);
        if (this.status === 0) entry.error = 'Network failure or request cancelled';
        entry.ms = Date.now() - start;
        send(entry);
      }, { once: true }); // a page may send the same object again and again
    }
    return sendX.apply(this, arguments);
  };
})();
