/// JavaScript injected into pages in the Browser tab to draw per-video
/// download buttons and inline quality/error panels (issue #81).
///
/// The script is strict ES5 and CSP-safe: it creates no `<style>` elements,
/// never uses `innerHTML`/`outerHTML`/`insertAdjacentHTML`, and uses only DOM
/// creation APIs, `textContent`, inline styles, and `createElementNS` for SVG
/// icons. Re-injecting it is idempotent, triggers a rescan, and returns `false`;
/// the initial installation returns `true`.
///
/// Dart communicates with the script through the non-writable
/// `window.__matineeVideoButtons` API:
/// - `configure(theme)` updates `{ accent, onAccent, surface, text,
///   secondaryText, border }` for existing and future buttons/panels.
/// - `scan()` re-scans `<video>` and eligible `<iframe>` elements, updates
///   positions, cleans up removed videos, and resets entries whose video changed.
/// - `update(msg)` applies `{ state: 'idle'|'reading'|'choices'|'failed', ... }`.
///
/// Dart should wrap injection in `(function(__mvbToken){ return ... })(<token>)`
/// so the per-page token stays in closure scope only. Every message sent to Dart
/// via the captured `window.flutter_inappwebview.callHandler('videoButton', ...)`
/// reference includes `token` alongside action `'tap'`, `'cancel'`, `'retry'`,
/// `'pick'`, or `'close'`.
const String kVideoButtonsJs = r'''
(function() {
  if (window.__matineeVideoButtons) {
    window.__matineeVideoButtons.scan();
    return false;
  }

  var HANDLER_NAME = 'videoButton';
  var MIN_WIDTH = 160;
  var MIN_HEIGHT = 90;
  var SVG_NS = 'http://www.w3.org/2000/svg';
  var BLOCKED_EVENTS = [
    'click',
    'pointerdown',
    'pointerup',
    'mousedown',
    'mouseup',
    'touchstart',
    'touchend'
  ];
  var THEME_KEYS = [
    'accent',
    'onAccent',
    'surface',
    'text',
    'secondaryText',
    'border'
  ];

  var theme = {
    accent: '#ff8a75',
    onAccent: '#35100a',
    surface: '#2b2427',
    text: '#fbf3f1',
    secondaryText: '#b3a5a5',
    border: 'rgba(179, 165, 165, 0.35)'
  };

  var entries = [];
  var actionRegistry = [];
  var nextId = 1;
  var isScanning = false;
  var scanTimer = null;
  var scrollTimer = null;
  var pageToken = (typeof __mvbToken === 'string' && __mvbToken.length > 0)
    ? __mvbToken
    : null;
  var bridge = window.flutter_inappwebview || null;
  var nativeCallHandler = (
    bridge && typeof bridge.callHandler === 'function'
  ) ? bridge.callHandler : null;
  var resizeObserver = null;

  function trimStr(value) {
    return String(value === null || value === undefined ? '' : value)
      .replace(/^\s+|\s+$/g, '');
  }

  function isArray(value) {
    return Object.prototype.toString.call(value) === '[object Array]';
  }

  function arrayContains(list, target) {
    for (var i = 0; i < list.length; i++) {
      if (list[i] === target) {
        return true;
      }
    }
    return false;
  }

  function findEntryById(videoId) {
    for (var i = 0; i < entries.length; i++) {
      if (entries[i].id === videoId) {
        return entries[i];
      }
    }
    return null;
  }

  function findEntryByEl(el) {
    for (var i = 0; i < entries.length; i++) {
      if (entries[i].el === el) {
        return entries[i];
      }
    }
    return null;
  }

  function isOwnedNode(node) {
    var cur = node;
    while (cur) {
      if (cur.__matineeOwned) {
        return true;
      }
      cur = cur.parentNode;
    }
    return false;
  }

  function readComputedStyle(el) {
    try {
      if (typeof getComputedStyle === 'function') {
        return getComputedStyle(el);
      }
      if (window.getComputedStyle) {
        return window.getComputedStyle(el);
      }
    } catch (e) {}
    return null;
  }

  function isElementVisible(el) {
    var cs = readComputedStyle(el);
    if (cs) {
      if (cs.visibility === 'hidden' || cs.visibility === 'collapse') {
        return false;
      }
      if (cs.display === 'none') {
        return false;
      }
    }
    if (el.style) {
      if (el.style.display === 'none' || el.style.visibility === 'hidden') {
        return false;
      }
    }
    return true;
  }

  function hasMinSize(el) {
    if (!el || typeof el.getBoundingClientRect !== 'function') {
      return false;
    }
    var rect = el.getBoundingClientRect();
    if (!rect) {
      return false;
    }
    return (
      typeof rect.width === 'number' &&
      typeof rect.height === 'number' &&
      isFinite(rect.width) &&
      isFinite(rect.height) &&
      rect.width >= MIN_WIDTH &&
      rect.height >= MIN_HEIGHT
    );
  }

  function getBaseHref() {
    try {
      if (window.location && window.location.href) {
        return String(window.location.href);
      }
    } catch (e) {}
    return '';
  }

  function isHttpUrl(url) {
    return /^https?:\/\/[^\/\s?#]+/i.test(url);
  }

  function parseUrlParts(url) {
    var m = String(url || '').match(/^(https?):\/\/([^\/\s?#]+)([^#?]*)/i);
    if (!m) {
      return null;
    }
    return {
      protocol: m[1].toLowerCase() + ':',
      host: m[2].toLowerCase(),
      origin: m[1].toLowerCase() + '://' + m[2].toLowerCase(),
      path: m[3] || '/'
    };
  }

  function originOf(url) {
    var parts = parseUrlParts(url);
    if (!parts) {
      return null;
    }
    var host = parts.host;
    if (parts.protocol === 'http:' && /:80$/.test(host)) {
      host = host.slice(0, -3);
    } else if (parts.protocol === 'https:' && /:443$/.test(host)) {
      host = host.slice(0, -4);
    }
    return parts.protocol + '//' + host;
  }

  function normalizeDotSegments(url) {
    var match = String(url || '').match(/^(https?:\/\/[^\/\s?#]+)([^?#]*)(.*)$/i);
    if (!match) {
      return url;
    }
    var origin = match[1];
    var path = match[2] || '/';
    var rest = match[3] || '';
    var parts = path.split('/');
    var stack = [];
    var trailingSlash = path.length > 1 && path.charAt(path.length - 1) === '/';
    for (var i = 0; i < parts.length; i++) {
      var seg = parts[i];
      if (!seg || seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (stack.length > 0) {
          stack.pop();
        }
      } else {
        stack.push(seg);
      }
    }
    var rebuilt = '/' + stack.join('/');
    if (trailingSlash && rebuilt.charAt(rebuilt.length - 1) !== '/') {
      rebuilt += '/';
    }
    return origin + rebuilt + rest;
  }

  function resolveUrl(raw, base) {
    var value = trimStr(raw);
    if (!value) {
      return null;
    }
    if (value.charAt(0) === '#') {
      return null;
    }
    if (/^[a-z][a-z0-9+.\-]*:/i.test(value)) {
      if (!/^https?:/i.test(value)) {
        return null;
      }
      return isHttpUrl(value) ? value : null;
    }
    var baseUrl = base || getBaseHref();
    var baseParts = parseUrlParts(baseUrl);
    if (!baseParts) {
      return null;
    }
    if (value.indexOf('//') === 0) {
      var protoRel = baseParts.protocol + value;
      return isHttpUrl(protoRel) ? protoRel : null;
    }
    var out;
    if (value.charAt(0) === '/') {
      out = baseParts.origin + value;
    } else if (value.charAt(0) === '?') {
      out = baseParts.origin + baseParts.path + value;
    } else {
      var dir = baseParts.path.replace(/[^\/]*$/, '');
      out = baseParts.origin + (dir || '/') + value;
    }
    return normalizeDotSegments(out);
  }

  function getAttr(el, name) {
    if (!el || typeof el.getAttribute !== 'function') {
      return null;
    }
    return el.getAttribute(name);
  }

  function getIframeSrc(frame) {
    var attr = getAttr(frame, 'src');
    if (attr !== null && attr !== undefined && trimStr(attr) !== '') {
      return attr;
    }
    return frame && frame.src ? String(frame.src) : '';
  }

  function allowsFullscreen(frame) {
    if (!frame) {
      return false;
    }
    if (frame.allowFullscreen) {
      return true;
    }
    var allow = getAttr(frame, 'allow');
    if (!allow) {
      return false;
    }
    var parts = String(allow).split(';');
    for (var i = 0; i < parts.length; i++) {
      var directive = trimStr(parts[i]).toLowerCase();
      if (!directive) {
        continue;
      }
      var tokens = directive.split(/\s+/);
      if (tokens[0] === 'fullscreen') {
        return true;
      }
    }
    return false;
  }

  function isLargeVideo(el) {
    return isElementVisible(el) && hasMinSize(el);
  }

  function isEligibleIframe(el) {
    if (!isElementVisible(el) || !hasMinSize(el)) {
      return false;
    }
    if (!allowsFullscreen(el)) {
      return false;
    }
    return !!resolveUrl(getIframeSrc(el), getBaseHref());
  }

  function countLargePlayersIn(root) {
    if (!root || typeof root.querySelectorAll !== 'function') {
      return 0;
    }
    var count = 0;
    var i;
    var vs = root.querySelectorAll('video');
    for (i = 0; i < vs.length; i++) {
      if (isLargeVideo(vs[i])) {
        count++;
      }
    }
    var fs = root.querySelectorAll('iframe');
    for (i = 0; i < fs.length; i++) {
      if (isEligibleIframe(fs[i])) {
        count++;
      }
    }
    return count;
  }

  function looksLikePostOrVideoLink(url) {
    var parts = parseUrlParts(url);
    if (!parts) {
      return false;
    }
    var qIndex = url.indexOf('?');
    var suffix = parts.path + (qIndex !== -1 ? url.slice(qIndex) : '');
    var lower = suffix.toLowerCase();
    return (
      /\/(watch|reel|reels|videos?|posts?|shorts|status|p|tv|story|share)(\/|\?|$|[0-9])/i.test(lower) ||
      /[?&](v|story_fbid|fbid|video_id)=/i.test(lower)
    );
  }

  function stripFragment(url) {
    var s = String(url || '');
    var hashIdx = s.indexOf('#');
    return hashIdx === -1 ? s : s.slice(0, hashIdx);
  }

  function resolveSameOriginPostLink(a, base, pageOrigin) {
    if (!a) {
      return null;
    }
    var rawHref = '';
    var attrHref = getAttr(a, 'href');
    if (attrHref !== null && attrHref !== undefined) {
      rawHref = attrHref;
    } else if (a.href) {
      rawHref = a.href;
    }
    var resolved = resolveUrl(rawHref, base);
    if (!resolved) {
      return null;
    }
    if (pageOrigin && originOf(resolved) !== pageOrigin) {
      return null;
    }
    if (!looksLikePostOrVideoLink(resolved)) {
      return null;
    }
    return resolved;
  }

  function findPostLink(el, isFrame) {
    var base = getBaseHref();
    if (isFrame) {
      return resolveUrl(getIframeSrc(el), base);
    }
    var pageOrigin = originOf(base);
    var container = el ? el.parentNode : null;
    var body = document.body || null;
    var docEl = document.documentElement || null;
    while (container && container !== body && container !== docEl && container !== document) {
      if (countLargePlayersIn(container) > 1) {
        return null;
      }
      if (container.tagName && String(container.tagName).toUpperCase() === 'A') {
        var selfLink = resolveSameOriginPostLink(container, base, pageOrigin);
        if (selfLink) {
          return selfLink;
        }
      }
      var links = typeof container.querySelectorAll === 'function'
        ? container.querySelectorAll('a')
        : [];
      var foundLink = null;
      var foundKey = null;
      for (var i = 0; i < links.length; i++) {
        var resolved = resolveSameOriginPostLink(links[i], base, pageOrigin);
        if (!resolved) {
          continue;
        }
        var key = stripFragment(resolved);
        if (foundKey === null) {
          foundKey = key;
          foundLink = resolved;
        } else if (key !== foundKey) {
          return null;
        }
      }
      if (foundLink !== null) {
        return foundLink;
      }
      container = container.parentNode;
    }
    return null;
  }

  function getVideoFileUrl(el, isFrame) {
    if (isFrame || !el) {
      return null;
    }
    var base = getBaseHref();
    var direct = el.currentSrc || el.src || '';
    if (direct) {
      return resolveUrl(direct, base);
    }
    if (typeof el.querySelectorAll === 'function') {
      var sources = el.querySelectorAll('source');
      for (var i = 0; i < sources.length; i++) {
        var s = sources[i];
        var sUrl = s && s.src ? s.src : getAttr(s, 'src');
        var resolved = resolveUrl(sUrl, base);
        if (resolved) {
          return resolved;
        }
      }
    }
    return null;
  }

  function currentMediaSrc(el, isFrame) {
    if (!el) {
      return '';
    }
    if (isFrame) {
      return String(getIframeSrc(el) || '');
    }
    return String(el.currentSrc || el.src || '');
  }

  function isFullscreen() {
    return !!(document.fullscreenElement || document.webkitFullscreenElement);
  }

  function sendToApp(payload) {
    if (!nativeCallHandler || !bridge) {
      return;
    }
    try {
      payload.token = pageToken;
      nativeCallHandler.call(bridge, HANDLER_NAME, payload);
    } catch (e) {}
  }

  function createSvgEl(tag) {
    if (typeof document.createElementNS === 'function') {
      return document.createElementNS(SVG_NS, tag);
    }
    return document.createElement(tag);
  }

  function createDownloadIcon() {
    var svg = createSvgEl('svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('width', '20');
    svg.setAttribute('height', '20');
    svg.setAttribute('fill', 'none');
    svg.setAttribute('stroke', theme.onAccent);
    svg.setAttribute('stroke-width', '2.2');
    svg.setAttribute('stroke-linecap', 'round');
    svg.setAttribute('stroke-linejoin', 'round');
    svg.setAttribute('aria-hidden', 'true');
    if (svg.style) {
      svg.style.display = 'block';
      svg.style.pointerEvents = 'none';
    }
    var path = createSvgEl('path');
    path.setAttribute('d', 'M12 4v11m0 0l-4-4m4 4l4-4M5 19h14');
    svg.appendChild(path);
    return svg;
  }

  function createSpinnerIcon() {
    var svg = createSvgEl('svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('width', '18');
    svg.setAttribute('height', '18');
    svg.setAttribute('fill', 'none');
    svg.setAttribute('aria-hidden', 'true');
    if (svg.style) {
      svg.style.display = 'block';
      svg.style.marginRight = '6px';
      svg.style.pointerEvents = 'none';
      svg.style.transformOrigin = '50% 50%';
    }
    var track = createSvgEl('circle');
    track.setAttribute('cx', '12');
    track.setAttribute('cy', '12');
    track.setAttribute('r', '9');
    track.setAttribute('stroke', theme.onAccent);
    track.setAttribute('stroke-opacity', '0.3');
    track.setAttribute('stroke-width', '2.5');
    svg.appendChild(track);
    var arc = createSvgEl('path');
    arc.setAttribute('d', 'M12 3a9 9 0 0 1 9 9');
    arc.setAttribute('stroke', theme.onAccent);
    arc.setAttribute('stroke-width', '2.5');
    arc.setAttribute('stroke-linecap', 'round');
    svg.appendChild(arc);
    return svg;
  }

  function clearChildren(el) {
    if (!el) {
      return;
    }
    while (el.firstChild) {
      unregisterActionsInside(el.firstChild);
      el.removeChild(el.firstChild);
    }
    if (el.children && el.children.length) {
      while (el.children.length > 0) {
        unregisterActionsInside(el.children[0]);
        el.removeChild(el.children[0]);
      }
    }
  }

  function stopSpinner(entry) {
    if (entry.spinnerTimer !== null && entry.spinnerTimer !== undefined) {
      if (typeof clearInterval === 'function') {
        clearInterval(entry.spinnerTimer);
      }
      entry.spinnerTimer = null;
    }
    entry.spinnerSvg = null;
  }

  function startSpinner(entry, svg) {
    stopSpinner(entry);
    entry.spinnerSvg = svg;
    if (typeof setInterval !== 'function') {
      return;
    }
    var angle = 0;
    entry.spinnerTimer = setInterval(function() {
      angle = (angle + 18) % 360;
      if (entry.spinnerSvg && entry.spinnerSvg.style) {
        entry.spinnerSvg.style.transform = 'rotate(' + angle + 'deg)';
        entry.spinnerSvg.style.webkitTransform = 'rotate(' + angle + 'deg)';
      }
    }, 30);
  }

  function resetButtonStyle(btn) {
    var s = btn.style;
    if (!s) {
      return;
    }
    s.appearance = 'none';
    s.webkitAppearance = 'none';
    s.boxSizing = 'border-box';
    s.margin = '0';
    s.border = '0';
    s.outline = 'none';
    s.boxShadow = 'none';
    s.cursor = 'pointer';
    s.pointerEvents = 'auto';
    s.fontFamily = 'inherit';
    s.fontSize = '14px';
    s.fontWeight = '600';
    s.lineHeight = '1.2';
    s.textTransform = 'none';
    s.letterSpacing = 'normal';
    s.userSelect = 'none';
    s.webkitTapHighlightColor = 'transparent';
    s.display = 'inline-flex';
    s.alignItems = 'center';
    s.justifyContent = 'center';
  }

  function isInsideOrEqual(node, root) {
    var cur = node;
    while (cur) {
      if (cur === root) {
        return true;
      }
      cur = cur.parentNode;
    }
    return false;
  }

  function registerAction(el, onClick) {
    if (!el) {
      return;
    }
    for (var i = 0; i < actionRegistry.length; i++) {
      if (actionRegistry[i].el === el) {
        actionRegistry[i].onClick = onClick;
        return;
      }
    }
    actionRegistry.push({ el: el, onClick: onClick });
  }

  function unregisterActionsInside(root) {
    if (!root) {
      return;
    }
    var kept = [];
    for (var i = 0; i < actionRegistry.length; i++) {
      if (!isInsideOrEqual(actionRegistry[i].el, root)) {
        kept.push(actionRegistry[i]);
      }
    }
    actionRegistry = kept;
  }

  function findRegisteredAction(el) {
    for (var i = 0; i < actionRegistry.length; i++) {
      if (actionRegistry[i].el === el) {
        return actionRegistry[i].onClick;
      }
    }
    return null;
  }

  function bindBlockedButton(el, onClick) {
    el.__matineeOwned = true;
    registerAction(el, onClick);
  }

  function findActionForTarget(target) {
    var cur = target;
    while (cur) {
      var action = findRegisteredAction(cur);
      if (typeof action === 'function') {
        return action;
      }
      if (cur.__matineeOwned && getAttr(cur, 'role') === 'dialog') {
        return null;
      }
      cur = cur.parentNode;
    }
    return null;
  }

  function isInsideScrollablePanel(target) {
    var cur = target;
    while (cur) {
      if (cur.__matineeOwned && getAttr(cur, 'role') === 'dialog') {
        return true;
      }
      cur = cur.parentNode;
    }
    return false;
  }

  function installWindowBlockers() {
    var target = typeof window.addEventListener === 'function' ? window : document;
    if (!target || typeof target.addEventListener !== 'function') {
      return;
    }
    for (var i = 0; i < BLOCKED_EVENTS.length; i++) {
      (function(evtName) {
        target.addEventListener(evtName, function(e) {
          if (!e || !e.target || !isOwnedNode(e.target)) {
            return;
          }
          if (!e.isTrusted) {
            return;
          }
          var isTouch = evtName === 'touchstart' || evtName === 'touchend';
          var isScrollablePanelEvent =
            isInsideScrollablePanel(e.target) &&
            (
              isTouch ||
              evtName === 'pointerdown' ||
              evtName === 'pointerup' ||
              evtName === 'mousedown' ||
              evtName === 'mouseup'
            );
          if (!isTouch && !isScrollablePanelEvent && typeof e.preventDefault === 'function') {
            e.preventDefault();
          }
          if (typeof e.stopPropagation === 'function') {
            e.stopPropagation();
          }
          if (typeof e.stopImmediatePropagation === 'function') {
            e.stopImmediatePropagation();
          }
          if (evtName === 'click' && e && e.isTrusted) {
            var actionFn = findActionForTarget(e.target);
            if (typeof actionFn === 'function') {
              actionFn(e);
            }
          }
        }, true);
      })(BLOCKED_EVENTS[i]);
    }
  }

  function removePanel(entry) {
    if (entry.panel) {
      unregisterActionsInside(entry.panel);
      if (entry.panel.parentNode && typeof entry.panel.parentNode.removeChild === 'function') {
        entry.panel.parentNode.removeChild(entry.panel);
      }
      entry.panel = null;
    }
  }

  function snapshotMedia(entry) {
    entry.lastSrc = currentMediaSrc(entry.el, entry.isFrame);
    entry.lastPostLink = findPostLink(entry.el, entry.isFrame);
  }

  function renderIdleButton(entry) {
    stopSpinner(entry);
    removePanel(entry);
    var btn = entry.btn;
    clearChildren(btn);
    resetButtonStyle(btn);
    btn.setAttribute('role', 'button');
    btn.setAttribute('type', 'button');
    btn.setAttribute('aria-label', 'Download video');
    var s = btn.style;
    s.position = 'absolute';
    s.top = '8px';
    s.right = '8px';
    s.width = '44px';
    s.height = '44px';
    s.minWidth = '44px';
    s.minHeight = '44px';
    s.padding = '0';
    s.borderRadius = '9999px';
    s.backgroundColor = theme.accent;
    s.color = theme.onAccent;
    s.boxShadow = '0 2px 8px rgba(0, 0, 0, 0.35)';
    btn.appendChild(createDownloadIcon());
  }

  function renderReadingButton(entry) {
    removePanel(entry);
    var btn = entry.btn;
    clearChildren(btn);
    resetButtonStyle(btn);
    btn.setAttribute('role', 'button');
    btn.setAttribute('type', 'button');
    btn.setAttribute('aria-label', 'Cancel reading video');
    var s = btn.style;
    s.position = 'absolute';
    s.top = '8px';
    s.right = '8px';
    s.width = 'auto';
    s.height = '44px';
    s.minWidth = '44px';
    s.minHeight = '44px';
    s.padding = '0 14px';
    s.borderRadius = '9999px';
    s.backgroundColor = theme.accent;
    s.color = theme.onAccent;
    s.boxShadow = '0 2px 8px rgba(0, 0, 0, 0.35)';
    var spinner = createSpinnerIcon();
    btn.appendChild(spinner);
    var label = document.createElement('span');
    label.textContent = 'Cancel';
    if (label.style) {
      label.style.color = theme.onAccent;
      label.style.pointerEvents = 'none';
      label.style.whiteSpace = 'nowrap';
    }
    btn.appendChild(label);
    startSpinner(entry, spinner);
  }

  function setEntryIdle(entry) {
    entry.state = 'idle';
    entry.requestId = null;
    entry.lastSrc = null;
    entry.lastPostLink = null;
    entry.showingAll = false;
    entry.choicesData = null;
    entry.failedData = null;
    renderIdleButton(entry);
  }

  function resetOtherEntries(exceptEntry) {
    for (var i = 0; i < entries.length; i++) {
      var other = entries[i];
      if (other !== exceptEntry && other.state !== 'idle') {
        setEntryIdle(other);
      }
    }
  }

  function createPanelShell(entry) {
    var panel = document.createElement('div');
    panel.__matineeOwned = true;
    panel.setAttribute('role', 'dialog');
    var s = panel.style;
    s.position = 'absolute';
    s.top = '8px';
    s.right = '8px';
    s.boxSizing = 'border-box';
    s.minWidth = '200px';
    s.maxWidth = '280px';
    s.maxHeight = '260px';
    s.overflowY = 'auto';
    s.padding = '8px';
    s.borderRadius = '16px';
    s.backgroundColor = theme.surface;
    s.color = theme.text;
    s.border = '1px solid ' + theme.border;
    s.boxShadow = '0 6px 20px rgba(0, 0, 0, 0.45)';
    s.pointerEvents = 'auto';
    if (entry.el && typeof entry.el.getBoundingClientRect === 'function') {
      var r = entry.el.getBoundingClientRect();
      if (r && isFinite(r.width) && r.width > 0) {
        var maxW = Math.max(120, Math.min(280, Math.floor(r.width - 16)));
        s.maxWidth = maxW + 'px';
        s.minWidth = Math.min(200, maxW) + 'px';
      }
      if (r && isFinite(r.height) && r.height > 0) {
        s.maxHeight = Math.max(88, Math.floor(r.height - 16)) + 'px';
      }
    }
    return panel;
  }

  function createPanelHeader(entry, titleText) {
    var header = document.createElement('div');
    if (header.style) {
      header.style.display = 'flex';
      header.style.alignItems = 'center';
      header.style.justifyContent = 'space-between';
      header.style.marginBottom = '4px';
    }
    var title = document.createElement('span');
    title.textContent = titleText;
    if (title.style) {
      title.style.fontSize = '13px';
      title.style.fontWeight = '600';
      title.style.color = theme.secondaryText;
      title.style.paddingLeft = '6px';
      title.style.paddingRight = '6px';
    }
    header.appendChild(title);

    var closeBtn = document.createElement('button');
    resetButtonStyle(closeBtn);
    closeBtn.setAttribute('role', 'button');
    closeBtn.setAttribute('type', 'button');
    closeBtn.setAttribute('aria-label', 'Close');
    closeBtn.textContent = '\u00d7';
    if (closeBtn.style) {
      closeBtn.style.width = '44px';
      closeBtn.style.height = '44px';
      closeBtn.style.minWidth = '44px';
      closeBtn.style.minHeight = '44px';
      closeBtn.style.borderRadius = '9999px';
      closeBtn.style.backgroundColor = 'transparent';
      closeBtn.style.color = theme.text;
      closeBtn.style.fontSize = '22px';
      closeBtn.style.flexShrink = '0';
    }
    bindBlockedButton(closeBtn, function() {
      var reqId = entry.requestId;
      setEntryIdle(entry);
      sendToApp({
        action: 'close',
        videoId: entry.id,
        requestId: reqId
      });
    });
    header.appendChild(closeBtn);
    return header;
  }

  function createPanelActionButton(labelText, isPrimary, onClick) {
    var btn = document.createElement('button');
    resetButtonStyle(btn);
    btn.setAttribute('role', 'button');
    btn.setAttribute('type', 'button');
    btn.textContent = labelText;
    var s = btn.style;
    s.width = '100%';
    s.minWidth = '44px';
    s.minHeight = '44px';
    s.padding = '8px 12px';
    s.marginTop = '4px';
    s.borderRadius = '12px';
    if (isPrimary) {
      s.backgroundColor = theme.accent;
      s.color = theme.onAccent;
    } else {
      s.backgroundColor = 'transparent';
      s.color = theme.accent;
      s.border = '1px solid ' + theme.border;
    }
    bindBlockedButton(btn, onClick);
    return btn;
  }

  function renderChoicesPanel(entry) {
    stopSpinner(entry);
    removePanel(entry);
    if (entry.btn && entry.btn.style) {
      entry.btn.style.display = 'none';
    }
    var data = entry.choicesData;
    if (!data) {
      return;
    }
    var choices = data.choices;
    var allOptions = data.allOptions;
    var showAllOnly = data.showAllOnly;
    var showAll = entry.showingAll || showAllOnly || choices.length === 0;
    var items = showAll ? allOptions : choices;

    var panel = createPanelShell(entry);
    panel.appendChild(createPanelHeader(entry, showAll && !showAllOnly ? 'All qualities' : 'Quality'));

    for (var i = 0; i < items.length; i++) {
      (function(item) {
        if (!item || typeof item !== 'object') {
          return;
        }
        var row = document.createElement('button');
        resetButtonStyle(row);
        row.setAttribute('role', 'button');
        row.setAttribute('type', 'button');
        var rs = row.style;
        rs.width = '100%';
        rs.minWidth = '44px';
        rs.minHeight = '44px';
        rs.padding = '8px 12px';
        rs.marginTop = '4px';
        rs.borderRadius = '12px';
        rs.backgroundColor = 'transparent';
        rs.color = theme.text;
        rs.border = '1px solid ' + theme.border;
        rs.justifyContent = 'space-between';
        rs.textAlign = 'left';

        var textCol = document.createElement('span');
        if (textCol.style) {
          textCol.style.display = 'flex';
          textCol.style.flexDirection = 'column';
          textCol.style.alignItems = 'flex-start';
          textCol.style.pointerEvents = 'none';
        }
        var nameEl = document.createElement('span');
        nameEl.textContent = String(item.name === null || item.name === undefined ? '' : item.name);
        if (nameEl.style) {
          nameEl.style.color = theme.text;
          nameEl.style.fontSize = '14px';
          nameEl.style.fontWeight = '600';
          nameEl.style.pointerEvents = 'none';
        }
        textCol.appendChild(nameEl);

        if (
          item.description !== null &&
          item.description !== undefined &&
          trimStr(item.description) !== ''
        ) {
          var descEl = document.createElement('span');
          descEl.textContent = String(item.description);
          if (descEl.style) {
            descEl.style.color = theme.secondaryText;
            descEl.style.fontSize = '12px';
            descEl.style.fontWeight = '400';
            descEl.style.marginTop = '2px';
            descEl.style.pointerEvents = 'none';
          }
          textCol.appendChild(descEl);
        }
        row.appendChild(textCol);

        if (
          item.size !== null &&
          item.size !== undefined &&
          trimStr(item.size) !== ''
        ) {
          var sizeEl = document.createElement('span');
          sizeEl.textContent = String(item.size);
          if (sizeEl.style) {
            sizeEl.style.color = theme.secondaryText;
            sizeEl.style.fontSize = '12px';
            sizeEl.style.fontWeight = '500';
            sizeEl.style.marginLeft = '10px';
            sizeEl.style.whiteSpace = 'nowrap';
            sizeEl.style.pointerEvents = 'none';
          }
          row.appendChild(sizeEl);
        }

        bindBlockedButton(row, function() {
          var reqId = entry.requestId;
          var choiceId = item.id;
          setEntryIdle(entry);
          sendToApp({
            action: 'pick',
            videoId: entry.id,
            requestId: reqId,
            choiceId: choiceId
          });
        });
        panel.appendChild(row);
      })(items[i]);
    }

    if (!showAll && allOptions.length > 0) {
      panel.appendChild(
        createPanelActionButton('All qualities', false, function() {
          entry.showingAll = true;
          renderChoicesPanel(entry);
        })
      );
    } else if (showAll && !showAllOnly && choices.length > 0) {
      panel.appendChild(
        createPanelActionButton('Back', false, function() {
          entry.showingAll = false;
          renderChoicesPanel(entry);
        })
      );
    }

    entry.panel = panel;
    entry.host.appendChild(panel);
  }

  function renderFailedPanel(entry) {
    stopSpinner(entry);
    removePanel(entry);
    if (entry.btn && entry.btn.style) {
      entry.btn.style.display = 'none';
    }
    var data = entry.failedData;
    if (!data) {
      return;
    }

    var panel = createPanelShell(entry);
    panel.appendChild(createPanelHeader(entry, ''));

    var msgEl = document.createElement('div');
    msgEl.textContent = String(data.message === null || data.message === undefined ? '' : data.message);
    if (msgEl.style) {
      msgEl.style.color = theme.text;
      msgEl.style.fontSize = '14px';
      msgEl.style.padding = '4px 6px 8px 6px';
      msgEl.style.lineHeight = '1.35';
    }
    panel.appendChild(msgEl);

    if (data.canRetry === true) {
      panel.appendChild(
        createPanelActionButton('Retry', true, function() {
          sendToApp({
            action: 'retry',
            videoId: entry.id,
            requestId: entry.requestId
          });
        })
      );
    }

    entry.panel = panel;
    entry.host.appendChild(panel);
  }

  function applyThemeToEntry(entry) {
    if (entry.state === 'reading') {
      renderReadingButton(entry);
    } else if (entry.state === 'choices') {
      renderChoicesPanel(entry);
    } else if (entry.state === 'failed') {
      renderFailedPanel(entry);
    } else {
      renderIdleButton(entry);
    }
  }

  function hasVideoChanged(entry) {
    if (entry.lastSrc === null) {
      return false;
    }
    var curSrc = currentMediaSrc(entry.el, entry.isFrame);
    var curPostLink = findPostLink(entry.el, entry.isFrame);
    return curSrc !== entry.lastSrc || curPostLink !== entry.lastPostLink;
  }

  function checkVideoChanged(entry) {
    if (
      entry.state !== 'reading' &&
      entry.state !== 'choices' &&
      entry.state !== 'failed'
    ) {
      return false;
    }
    if (!hasVideoChanged(entry)) {
      return false;
    }
    var reqId = entry.requestId;
    var action = entry.state === 'reading' ? 'cancel' : 'close';
    setEntryIdle(entry);
    sendToApp({
      action: action,
      videoId: entry.id,
      requestId: reqId
    });
    return true;
  }

  function isPositioned(node) {
    if (!node || node.nodeType !== 1) {
      return false;
    }
    var cs = readComputedStyle(node);
    var pos = cs && cs.position
      ? cs.position
      : (node.style && node.style.position ? node.style.position : '');
    return !!pos && pos !== 'static';
  }

  function getHostParent(el) {
    var body = document.body || document.documentElement || null;
    if (!el) {
      return body;
    }
    var op = el.offsetParent;
    if (
      op &&
      op.nodeType === 1 &&
      op !== document &&
      op !== document.documentElement
    ) {
      if (op === body || isPositioned(op)) {
        return op;
      }
    }
    var cur = el.parentNode;
    while (cur && cur !== document && cur !== document.documentElement && cur !== body) {
      if (isPositioned(cur)) {
        return cur;
      }
      cur = cur.parentNode;
    }
    return body;
  }

  function positionEntry(entry, visible) {
    var host = entry.host;
    var hs = host.style;
    if (!hs) {
      return;
    }
    if (!visible || isFullscreen()) {
      hs.display = 'none';
      return;
    }
    var parent = getHostParent(entry.el);
    if (!parent) {
      hs.display = 'none';
      return;
    }
    if (host.parentNode !== parent && typeof parent.appendChild === 'function') {
      parent.appendChild(host);
    }
    hs.display = 'block';
    hs.position = 'absolute';
    hs.zIndex = '1000';
    hs.pointerEvents = 'none';
    hs.boxSizing = 'border-box';
    hs.margin = '0';
    hs.padding = '0';
    hs.border = '0';
    hs.background = 'transparent';

    var elRect = typeof entry.el.getBoundingClientRect === 'function'
      ? entry.el.getBoundingClientRect()
      : null;
    var parentRect = typeof parent.getBoundingClientRect === 'function'
      ? parent.getBoundingClientRect()
      : null;
    if (elRect && parent === document.body && !isPositioned(parent)) {
      var winX = typeof window.pageXOffset === 'number'
        ? window.pageXOffset
        : ((document.documentElement && document.documentElement.scrollLeft) || 0);
      var winY = typeof window.pageYOffset === 'number'
        ? window.pageYOffset
        : ((document.documentElement && document.documentElement.scrollTop) || 0);
      hs.left = (elRect.left + winX) + 'px';
      hs.top = (elRect.top + winY) + 'px';
      hs.width = elRect.width + 'px';
      hs.height = elRect.height + 'px';
    } else if (elRect && parentRect) {
      var clientLeft = parent.clientLeft || 0;
      var clientTop = parent.clientTop || 0;
      var scrollLeft = parent.scrollLeft || 0;
      var scrollTop = parent.scrollTop || 0;
      hs.left = (elRect.left - parentRect.left - clientLeft + scrollLeft) + 'px';
      hs.top = (elRect.top - parentRect.top - clientTop + scrollTop) + 'px';
      hs.width = elRect.width + 'px';
      hs.height = elRect.height + 'px';
    } else if (elRect) {
      hs.left = '0px';
      hs.top = '0px';
      hs.width = elRect.width + 'px';
      hs.height = elRect.height + 'px';
    } else {
      hs.left = '0px';
      hs.top = '0px';
      hs.right = '0px';
      hs.bottom = '0px';
    }
  }

  function createEntry(el, isFrame) {
    var host = document.createElement('div');
    host.__matineeOwned = true;
    if (host.style) {
      host.style.position = 'absolute';
      host.style.zIndex = '1000';
      host.style.pointerEvents = 'none';
      host.style.fontFamily = '-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif';
      host.style.lineHeight = '1.3';
      host.style.textAlign = 'left';
      host.style.direction = 'ltr';
    }

    var btn = document.createElement('button');
    var entry = {
      id: 'mvb_' + (nextId++),
      el: el,
      isFrame: isFrame,
      host: host,
      btn: btn,
      panel: null,
      state: 'idle',
      requestId: null,
      lastSrc: null,
      lastPostLink: null,
      showingAll: false,
      choicesData: null,
      failedData: null,
      spinnerTimer: null,
      spinnerSvg: null,
      onMediaChange: null,
      onResize: null
    };

    bindBlockedButton(btn, function() {
      if (entry.state === 'reading') {
        var reqId = entry.requestId;
        setEntryIdle(entry);
        sendToApp({
          action: 'cancel',
          videoId: entry.id,
          requestId: reqId
        });
        return;
      }
      if (entry.state !== 'idle') {
        return;
      }
      snapshotMedia(entry);
      sendToApp({
        action: 'tap',
        videoId: entry.id,
        postLink: entry.lastPostLink,
        videoFileUrl: getVideoFileUrl(entry.el, entry.isFrame),
        singlePlayer: countLargePlayersIn(document) === 1
      });
    });

    if (!isFrame && typeof el.addEventListener === 'function') {
      entry.onMediaChange = function() {
        checkVideoChanged(entry);
        scheduleScan();
      };
      entry.onResize = function() {
        scheduleScan();
      };
      el.addEventListener('loadedmetadata', entry.onMediaChange, false);
      el.addEventListener('emptied', entry.onMediaChange, false);
      el.addEventListener('resize', entry.onResize, false);
    }

    if (resizeObserver && typeof resizeObserver.observe === 'function') {
      try {
        resizeObserver.observe(el);
      } catch (e) {}
    }

    host.appendChild(btn);
    renderIdleButton(entry);
    positionEntry(entry, true);
    entries.push(entry);
    return entry;
  }

  function destroyEntry(entry) {
    stopSpinner(entry);
    removePanel(entry);
    if (resizeObserver && typeof resizeObserver.unobserve === 'function') {
      try {
        resizeObserver.unobserve(entry.el);
      } catch (e) {}
    }
    if (entry.el && typeof entry.el.removeEventListener === 'function') {
      if (entry.onMediaChange) {
        entry.el.removeEventListener('loadedmetadata', entry.onMediaChange, false);
        entry.el.removeEventListener('emptied', entry.onMediaChange, false);
      }
      if (entry.onResize) {
        entry.el.removeEventListener('resize', entry.onResize, false);
      }
    }
    entry.onMediaChange = null;
    entry.onResize = null;
    if (entry.btn) {
      unregisterActionsInside(entry.btn);
    }
    if (entry.host) {
      unregisterActionsInside(entry.host);
      if (entry.host.parentNode && typeof entry.host.parentNode.removeChild === 'function') {
        entry.host.parentNode.removeChild(entry.host);
      }
    }
  }

  function scan() {
    if (isScanning || typeof document.querySelectorAll !== 'function') {
      return;
    }
    isScanning = true;
    try {
      var vs = document.querySelectorAll('video');
      var fs = document.querySelectorAll('iframe');
      var allVideos = [];
      var allFrames = [];
      var eligible = [];
      var i;

      for (i = 0; i < vs.length; i++) {
        allVideos.push(vs[i]);
        if (isLargeVideo(vs[i])) {
          eligible.push({ el: vs[i], isFrame: false });
        }
      }
      for (i = 0; i < fs.length; i++) {
        allFrames.push(fs[i]);
        if (isEligibleIframe(fs[i])) {
          eligible.push({ el: fs[i], isFrame: true });
        }
      }

      var kept = [];
      for (i = 0; i < entries.length; i++) {
        var entry = entries[i];
        var stillInDom = entry.isFrame
          ? arrayContains(allFrames, entry.el)
          : arrayContains(allVideos, entry.el);
        if (!stillInDom) {
          if (entry.state === 'reading') {
            sendToApp({
              action: 'cancel',
              videoId: entry.id,
              requestId: entry.requestId
            });
          } else if (entry.state === 'choices' || entry.state === 'failed') {
            sendToApp({
              action: 'close',
              videoId: entry.id,
              requestId: entry.requestId
            });
          }
          destroyEntry(entry);
          continue;
        }
        checkVideoChanged(entry);
        var visible = entry.isFrame
          ? isEligibleIframe(entry.el)
          : isLargeVideo(entry.el);
        positionEntry(entry, visible);
        kept.push(entry);
      }
      entries = kept;

      for (i = 0; i < eligible.length; i++) {
        var item = eligible[i];
        if (!findEntryByEl(item.el)) {
          createEntry(item.el, item.isFrame);
        }
      }
    } finally {
      isScanning = false;
    }
  }

  function configure(nextTheme) {
    if (!nextTheme || typeof nextTheme !== 'object') {
      return;
    }
    for (var i = 0; i < THEME_KEYS.length; i++) {
      var key = THEME_KEYS[i];
      if (typeof nextTheme[key] === 'string' && trimStr(nextTheme[key]) !== '') {
        theme[key] = nextTheme[key];
      }
    }
    for (var j = 0; j < entries.length; j++) {
      applyThemeToEntry(entries[j]);
    }
  }

  function update(msg) {
    if (!msg || typeof msg !== 'object') {
      return;
    }
    var state = msg.state;
    if (state === 'idle') {
      if (msg.videoId === null || msg.videoId === undefined) {
        for (var i = 0; i < entries.length; i++) {
          setEntryIdle(entries[i]);
        }
        return;
      }
      var idleTarget = findEntryById(msg.videoId);
      if (!idleTarget) {
        return;
      }
      if (
        typeof msg.requestId === 'number' &&
        typeof idleTarget.requestId === 'number' &&
        msg.requestId < idleTarget.requestId
      ) {
        return;
      }
      setEntryIdle(idleTarget);
      return;
    }

    var target = findEntryById(msg.videoId);
    if (!target) {
      return;
    }

    if (state === 'reading') {
      if (target.lastSrc !== null && hasVideoChanged(target)) {
        setEntryIdle(target);
        sendToApp({
          action: 'cancel',
          videoId: target.id,
          requestId: msg.requestId
        });
        return;
      }
      resetOtherEntries(target);
      if (target.lastSrc === null) {
        snapshotMedia(target);
      }
      target.state = 'reading';
      target.requestId = msg.requestId;
      target.showingAll = false;
      target.choicesData = null;
      target.failedData = null;
      renderReadingButton(target);
      return;
    }

    if (state === 'choices') {
      if (target.lastSrc !== null && hasVideoChanged(target)) {
        setEntryIdle(target);
        sendToApp({
          action: 'close',
          videoId: target.id,
          requestId: msg.requestId
        });
        return;
      }
      resetOtherEntries(target);
      if (target.lastSrc === null) {
        snapshotMedia(target);
      }
      var choices = isArray(msg.choices) ? msg.choices : [];
      var allOptions = isArray(msg.allOptions) ? msg.allOptions : [];
      var showAllOnly = !!msg.showAllOnly;
      target.state = 'choices';
      target.requestId = msg.requestId;
      target.choicesData = {
        choices: choices,
        allOptions: allOptions,
        showAllOnly: showAllOnly
      };
      target.failedData = null;
      target.showingAll = showAllOnly || choices.length === 0;
      renderChoicesPanel(target);
      return;
    }

    if (state === 'failed') {
      if (target.lastSrc !== null && hasVideoChanged(target)) {
        setEntryIdle(target);
        sendToApp({
          action: 'close',
          videoId: target.id,
          requestId: msg.requestId
        });
        return;
      }
      resetOtherEntries(target);
      if (target.lastSrc === null) {
        snapshotMedia(target);
      }
      target.state = 'failed';
      target.requestId = msg.requestId;
      target.choicesData = null;
      target.failedData = {
        message: msg.message,
        canRetry: msg.canRetry === true
      };
      renderFailedPanel(target);
    }
  }

  function scheduleScan() {
    if (typeof setTimeout !== 'function') {
      scan();
      return;
    }
    if (scanTimer !== null) {
      return;
    }
    scanTimer = setTimeout(function() {
      scanTimer = null;
      scan();
    }, 50);
  }

  function scheduleScrollScan() {
    if (typeof setTimeout !== 'function') {
      scan();
      return;
    }
    if (scrollTimer !== null) {
      return;
    }
    scrollTimer = setTimeout(function() {
      scrollTimer = null;
      scan();
    }, 100);
  }

  function targetIsOrContainsPlayer(node) {
    if (!node || node.nodeType !== 1) {
      return false;
    }
    var tag = node.tagName ? String(node.tagName).toUpperCase() : '';
    if (tag === 'VIDEO' || tag === 'IFRAME') {
      return true;
    }
    if (typeof node.querySelector === 'function') {
      return !!node.querySelector('video, iframe');
    }
    if (typeof node.querySelectorAll === 'function') {
      return (
        node.querySelectorAll('video').length > 0 ||
        node.querySelectorAll('iframe').length > 0
      );
    }
    return false;
  }

  function hasExternalMutation(mutations) {
    if (!mutations) {
      return true;
    }
    for (var i = 0; i < mutations.length; i++) {
      var m = mutations[i];
      if (!m) {
        continue;
      }
      if (m.type === 'attributes') {
        if (isOwnedNode(m.target)) {
          continue;
        }
        var attrName = m.attributeName ? String(m.attributeName).toLowerCase() : '';
        if (attrName === 'style' || attrName === 'class' || attrName === 'hidden') {
          if (!targetIsOrContainsPlayer(m.target)) {
            continue;
          }
        }
        return true;
      }
      if (m.type === 'childList') {
        if (isOwnedNode(m.target)) {
          continue;
        }
        var added = m.addedNodes || [];
        var removed = m.removedNodes || [];
        var j;
        for (j = 0; j < added.length; j++) {
          if (!isOwnedNode(added[j])) {
            return true;
          }
        }
        for (j = 0; j < removed.length; j++) {
          if (!isOwnedNode(removed[j])) {
            return true;
          }
        }
        continue;
      }
      return true;
    }
    return false;
  }

  function onFullscreenChange() {
    var hide = isFullscreen();
    for (var i = 0; i < entries.length; i++) {
      var entry = entries[i];
      if (hide) {
        if (entry.host && entry.host.style) {
          entry.host.style.display = 'none';
        }
      } else {
        var visible = entry.isFrame
          ? isEligibleIframe(entry.el)
          : isLargeVideo(entry.el);
        positionEntry(entry, visible);
      }
    }
  }

  function defineLocked(obj, name, value) {
    if (typeof Object.defineProperty === 'function') {
      try {
        Object.defineProperty(obj, name, {
          value: value,
          writable: false,
          configurable: false,
          enumerable: false
        });
        return true;
      } catch (e) {}
    }
    return false;
  }

  var api = {};
  if (!defineLocked(api, 'configure', configure)) {
    api.configure = configure;
  }
  if (!defineLocked(api, 'scan', scan)) {
    api.scan = scan;
  }
  if (!defineLocked(api, 'update', update)) {
    api.update = update;
  }
  if (typeof Object.freeze === 'function') {
    try {
      Object.freeze(api);
    } catch (e) {}
  }
  if (!defineLocked(window, '__matineeVideoButtons', api)) {
    window.__matineeVideoButtons = api;
  }

  installWindowBlockers();

  if (typeof document.addEventListener === 'function') {
    document.addEventListener('fullscreenchange', onFullscreenChange, false);
    document.addEventListener('webkitfullscreenchange', onFullscreenChange, false);
    document.addEventListener('scroll', scheduleScrollScan, true);
  }
  if (typeof window.addEventListener === 'function') {
    window.addEventListener('resize', scheduleScrollScan, false);
  }

  if (typeof ResizeObserver === 'function') {
    try {
      resizeObserver = new ResizeObserver(function() {
        if (!isScanning) {
          scheduleScan();
        }
      });
    } catch (e) {
      resizeObserver = null;
    }
  }

  if (typeof MutationObserver === 'function') {
    try {
      var observer = new MutationObserver(function(mutations) {
        if (isScanning) {
          return;
        }
        if (hasExternalMutation(mutations)) {
          scheduleScan();
        }
      });
      var root = document.documentElement || document.body || document;
      if (root && typeof observer.observe === 'function') {
        observer.observe(root, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: ['src', 'allow', 'allowfullscreen', 'style', 'class', 'hidden']
        });
      }
    } catch (e) {}
  }

  scan();
  return true;
})();
''';
