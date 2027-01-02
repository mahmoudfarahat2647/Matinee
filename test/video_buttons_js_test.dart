import 'dart:convert';
import 'dart:io';

import 'package:downloader/presentation/browser/video_buttons_js.dart';
import 'package:flutter_test/flutter_test.dart';

Future<bool> _hasNode() async {
  try {
    final ProcessResult result = await Process.run('node', <String>[
      '--version',
    ]);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

const String _fakeDomHarness = r'''
var calls = [];
var observers = [];
var activeIntervals = {};
var nextIntervalId = 1;
var pendingTimeouts = [];
var nextTimeoutId = 1;
var docListeners = {};
var winListeners = {};

function setInterval(fn, ms) {
  var id = nextIntervalId++;
  activeIntervals[id] = { fn: fn, ms: ms };
  return id;
}

function clearInterval(id) {
  delete activeIntervals[id];
}

function tickIntervals() {
  var ids = Object.keys(activeIntervals);
  for (var i = 0; i < ids.length; i++) {
    var entry = activeIntervals[ids[i]];
    if (entry && entry.fn) {
      entry.fn();
    }
  }
}

function setTimeout(fn, ms) {
  var id = nextTimeoutId++;
  pendingTimeouts.push({ id: id, fn: fn, ms: ms });
  return id;
}

function clearTimeout(id) {
  pendingTimeouts = pendingTimeouts.filter(function(t) { return t.id !== id; });
}

function flushTimeouts() {
  var guard = 0;
  while (pendingTimeouts.length > 0 && guard < 20) {
    guard++;
    var batch = pendingTimeouts.slice();
    pendingTimeouts = [];
    for (var i = 0; i < batch.length; i++) {
      batch[i].fn();
    }
  }
}

function matchesSelector(el, sel) {
  if (!el || !el.tagName) return false;
  return el.tagName.toLowerCase() === String(sel).toLowerCase();
}

function collectMatching(root, sel, out) {
  for (var i = 0; i < root.childNodes.length; i++) {
    var child = root.childNodes[i];
    if (matchesSelector(child, sel)) {
      out.push(child);
    }
    collectMatching(child, sel, out);
  }
}

function mkEl(tag, opts) {
  opts = opts || {};
  var el = {
    tagName: String(tag).toUpperCase(),
    nodeType: 1,
    parentNode: null,
    childNodes: [],
    style: opts.style || {},
    attrs: {},
    textContent: opts.textContent || '',
    src: opts.src || '',
    currentSrc: opts.currentSrc || '',
    href: opts.href || '',
    allowFullscreen: !!opts.allowFullscreen,
    clientLeft: opts.clientLeft || 0,
    clientTop: opts.clientTop || 0,
    scrollLeft: opts.scrollLeft || 0,
    scrollTop: opts.scrollTop || 0,
    _computed: opts.computed || null,
    _rect: opts.rect || { left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 },
    _listeners: {},
    get firstChild() {
      return this.childNodes.length > 0 ? this.childNodes[0] : null;
    },
    get children() {
      return this.childNodes;
    },
    appendChild: function(child) {
      if (child.parentNode && child.parentNode.removeChild) {
        child.parentNode.removeChild(child);
      }
      child.parentNode = this;
      this.childNodes.push(child);
      return child;
    },
    removeChild: function(child) {
      var idx = this.childNodes.indexOf(child);
      if (idx !== -1) {
        this.childNodes.splice(idx, 1);
        child.parentNode = null;
      }
      return child;
    },
    getAttribute: function(name) {
      return Object.prototype.hasOwnProperty.call(this.attrs, name)
        ? this.attrs[name]
        : null;
    },
    setAttribute: function(name, value) {
      this.attrs[name] = String(value);
      if (name === 'src' && !this.src) {
        this.src = String(value);
      }
    },
    removeAttribute: function(name) {
      delete this.attrs[name];
    },
    querySelectorAll: function(sel) {
      var out = [];
      collectMatching(this, sel, out);
      return out;
    },
    getBoundingClientRect: function() {
      return this._rect;
    },
    addEventListener: function(type, fn, capture) {
      if (!this._listeners[type]) {
        this._listeners[type] = [];
      }
      this._listeners[type].push({ fn: fn, capture: !!capture });
    },
    removeEventListener: function(type, fn, capture) {
      var list = this._listeners[type];
      if (!list) return;
      var cap = !!capture;
      for (var i = list.length - 1; i >= 0; i--) {
        if (list[i].fn === fn && list[i].capture === cap) {
          list.splice(i, 1);
        }
      }
    }
  };
  if (opts.attrs) {
    var keys = Object.keys(opts.attrs);
    for (var i = 0; i < keys.length; i++) {
      el.attrs[keys[i]] = String(opts.attrs[keys[i]]);
    }
  }
  return el;
}

function mkVideo(opts) {
  opts = opts || {};
  return mkEl('video', {
    src: opts.src || '',
    currentSrc: opts.currentSrc || '',
    rect: opts.rect || { left: 10, top: 20, right: 330, bottom: 200, width: 320, height: 180 },
    computed: opts.computed || { visibility: 'visible', display: 'block', position: 'static' },
    style: opts.style || {},
    attrs: opts.attrs || {}
  });
}

function mkIframe(opts) {
  opts = opts || {};
  var attrs = opts.attrs || {};
  if (opts.src !== undefined && !Object.prototype.hasOwnProperty.call(attrs, 'src')) {
    attrs.src = opts.src;
  }
  if (opts.allow !== undefined) {
    attrs.allow = opts.allow;
  }
  return mkEl('iframe', {
    src: opts.src || '',
    allowFullscreen: !!opts.allowFullscreen,
    rect: opts.rect || { left: 10, top: 20, right: 330, bottom: 200, width: 320, height: 180 },
    computed: opts.computed || { visibility: 'visible', display: 'block', position: 'static' },
    style: opts.style || {},
    attrs: attrs
  });
}

function mkLink(href, text) {
  return mkEl('a', {
    href: href,
    attrs: { href: href },
    textContent: text || ''
  });
}

function listenersFor(node, type) {
  if (node === window) {
    return winListeners[type] ? winListeners[type].slice() : [];
  }
  if (node === document) {
    return docListeners[type] ? docListeners[type].slice() : [];
  }
  return node._listeners && node._listeners[type] ? node._listeners[type].slice() : [];
}

function dispatchDomEvent(target, type, opts) {
  opts = opts || {};
  var evt = {
    type: type,
    target: target,
    isTrusted: opts.isTrusted !== false,
    defaultPrevented: false,
    stopped: false,
    immediateStopped: false,
    preventDefault: function() { this.defaultPrevented = true; },
    stopPropagation: function() { this.stopped = true; },
    stopImmediatePropagation: function() { this.immediateStopped = true; this.stopped = true; }
  };
  var chain = [];
  var cur = target;
  while (cur) {
    chain.push(cur);
    cur = cur.parentNode;
  }
  chain.push(document);
  chain.push(window);
  // Capture phase: window -> document -> ancestors -> target.
  for (var i = chain.length - 1; i >= 0; i--) {
    var node = chain[i];
    var list = listenersFor(node, type);
    for (var j = 0; j < list.length; j++) {
      if (list[j].capture) {
        list[j].fn.call(node, evt);
        if (evt.immediateStopped) return evt;
      }
    }
    if (evt.stopped) return evt;
  }
  // Bubble phase: target -> ancestors -> document -> window.
  for (var k = 0; k < chain.length; k++) {
    var bNode = chain[k];
    var bList = listenersFor(bNode, type);
    for (var m = 0; m < bList.length; m++) {
      if (!bList[m].capture) {
        bList[m].fn.call(bNode, evt);
        if (evt.immediateStopped) return evt;
      }
    }
    if (evt.stopped) return evt;
  }
  return evt;
}

function dispatchDocEvent(type) {
  var list = docListeners[type] ? docListeners[type].slice() : [];
  for (var i = 0; i < list.length; i++) {
    list[i].fn({ type: type, target: document });
  }
}

function getComputedStyle(el) {
  if (el && el._computed) {
    return el._computed;
  }
  return {
    visibility: (el && el.style && el.style.visibility) || 'visible',
    display: (el && el.style && el.style.display) || 'block',
    position: (el && el.style && el.style.position) || 'static'
  };
}

function MutationObserver(callback) {
  this.callback = callback;
  this.target = null;
  this.options = null;
  observers.push(this);
}
MutationObserver.prototype.observe = function(target, options) {
  this.target = target;
  this.options = options;
};
MutationObserver.prototype.disconnect = function() {};

var resizeObservers = [];
function ResizeObserver(callback) {
  this.callback = callback;
  this.observed = [];
  this.unobserved = [];
  resizeObservers.push(this);
}
ResizeObserver.prototype.observe = function(target) {
  this.observed.push(target);
};
ResizeObserver.prototype.unobserve = function(target) {
  this.unobserved.push(target);
};
ResizeObserver.prototype.disconnect = function() {};

var docEl = mkEl('html');
var bodyEl = mkEl('body', { rect: { left: 0, top: 0, right: 400, bottom: 800, width: 400, height: 800 } });
docEl.appendChild(bodyEl);

var document = {
  nodeType: 9,
  documentElement: docEl,
  body: bodyEl,
  fullscreenElement: null,
  webkitFullscreenElement: null,
  createElement: function(tag) { return mkEl(tag); },
  createElementNS: function(ns, tag) {
    var el = mkEl(tag);
    el.namespaceURI = ns;
    return el;
  },
  querySelectorAll: function(sel) {
    var out = [];
    collectMatching(docEl, sel, out);
    return out;
  },
  addEventListener: function(type, fn, capture) {
    if (!docListeners[type]) docListeners[type] = [];
    docListeners[type].push({ fn: fn, capture: !!capture });
  },
  removeEventListener: function(type, fn, capture) {
    var list = docListeners[type];
    if (!list) return;
    var cap = !!capture;
    for (var i = list.length - 1; i >= 0; i--) {
      if (list[i].fn === fn && list[i].capture === cap) {
        list.splice(i, 1);
      }
    }
  }
};

var window = {
  innerWidth: 400,
  innerHeight: 800,
  location: { href: 'https://example.com/feed' },
  getComputedStyle: getComputedStyle,
  flutter_inappwebview: {
    callHandler: function(name, payload) {
      calls.push({ name: name, payload: payload });
    }
  },
  addEventListener: function(type, fn, capture) {
    if (!winListeners[type]) winListeners[type] = [];
    winListeners[type].push({ fn: fn, capture: !!capture });
  },
  removeEventListener: function(type, fn, capture) {
    var list = winListeners[type];
    if (!list) return;
    var cap = !!capture;
    for (var i = list.length - 1; i >= 0; i--) {
      if (list[i].fn === fn && list[i].capture === cap) {
        list.splice(i, 1);
      }
    }
  }
};

function findHosts(root) {
  var out = [];
  function walk(node) {
    for (var i = 0; i < node.childNodes.length; i++) {
      var child = node.childNodes[i];
      if (child.__matineeOwned && child.tagName === 'DIV' && child.getAttribute('role') !== 'dialog') {
        out.push(child);
      } else {
        walk(child);
      }
    }
  }
  walk(root || document.body);
  return out;
}

function findPanel(host) {
  for (var i = 0; i < host.childNodes.length; i++) {
    if (host.childNodes[i].getAttribute('role') === 'dialog') {
      return host.childNodes[i];
    }
  }
  return null;
}

function findByRole(root, role) {
  var out = [];
  function walk(node) {
    for (var i = 0; i < node.childNodes.length; i++) {
      var child = node.childNodes[i];
      if (child.getAttribute && child.getAttribute('role') === role) {
        out.push(child);
      }
      walk(child);
    }
  }
  walk(root);
  return out;
}

function textOf(node) {
  if (!node) return '';
  var out = node.textContent || '';
  for (var i = 0; i < node.childNodes.length; i++) {
    out += textOf(node.childNodes[i]);
  }
  return out;
}

function findButtonByText(root, label) {
  var btns = findByRole(root, 'button');
  for (var i = 0; i < btns.length; i++) {
    if (textOf(btns[i]).indexOf(label) !== -1) {
      return btns[i];
    }
  }
  return null;
}

function findButtonByAria(root, ariaLabel) {
  var btns = findByRole(root, 'button');
  for (var i = 0; i < btns.length; i++) {
    if (btns[i].getAttribute('aria-label') === ariaLabel) {
      return btns[i];
    }
  }
  return null;
}
''';

Future<Map<String, dynamic>> _runVideoButtonsJs(
  String setupJs,
  String testJs, {
  String? token,
}) async {
  final String injected = token == null
      ? kVideoButtonsJs
      : '(function(__mvbToken){\n$kVideoButtonsJs\n})(${jsonEncode(token)});';
  final String script = '$_fakeDomHarness\n$setupJs\n$injected\n$testJs\n';
  final ProcessResult result = await Process.run('node', <String>[
    '-e',
    script,
  ]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  return Map<String, dynamic>.from(
    jsonDecode(result.stdout.toString()) as Map<dynamic, dynamic>,
  );
}

void main() {
  group('kVideoButtonsJs static checks', () {
    test('uses strict ES5 and CSP-safe DOM APIs only', () {
      const List<String> forbidden = <String>[
        'let ',
        'const ',
        '=>',
        '`',
        '<style',
        'innerHTML',
        'outerHTML',
        'insertAdjacentHTML',
        '.closest(',
        'Object.assign',
        'Array.from',
        '.includes(',
        '.startsWith(',
        '.endsWith(',
        '?.',
        '??',
        'Promise',
        'eval(',
        'new Function',
        'class ',
        'Symbol',
        'Always use what I pick',
        '__matineeOnClick',
      ];
      for (final String token in forbidden) {
        expect(
          kVideoButtonsJs.contains(token),
          isFalse,
          reason: 'Forbidden token found in kVideoButtonsJs: $token',
        );
      }
      expect(kVideoButtonsJs.startsWith('(function() {'), isTrue);
      expect(kVideoButtonsJs.trimRight().endsWith('})();'), isTrue);
      expect(RegExp(r'\bfor\s*\([^)]*\bof\b').hasMatch(kVideoButtonsJs), isFalse);
      expect(RegExp(r'\.\.\.[a-zA-Z_]').hasMatch(kVideoButtonsJs), isFalse);
      expect(
        RegExp(r'''setAttribute\(\s*['"]on[a-z]+['"]''', caseSensitive: false)
            .hasMatch(kVideoButtonsJs),
        isFalse,
      );
    });
  });

  group('kVideoButtonsJs behavior', () {
    test(
      'adds buttons only for large visible videos and is idempotent',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card1 = mkEl('div', { rect: { left: 0, top: 0, right: 360, bottom: 240, width: 360, height: 240 } });
var big = mkVideo({ src: 'https://cdn.example/big.mp4', rect: { left: 10, top: 20, right: 330, bottom: 200, width: 320, height: 180 } });
card1.appendChild(big);
document.body.appendChild(card1);

var card2 = mkEl('div');
var small = mkVideo({ src: 'https://cdn.example/small.mp4', rect: { left: 0, top: 0, right: 120, bottom: 80, width: 120, height: 80 } });
card2.appendChild(small);
document.body.appendChild(card2);

var card3 = mkEl('div');
var hidden = mkVideo({ src: 'https://cdn.example/hidden.mp4', computed: { visibility: 'hidden', display: 'block', position: 'static' } });
card3.appendChild(hidden);
document.body.appendChild(card3);

var card4 = mkEl('div');
var none = mkVideo({ src: 'https://cdn.example/none.mp4', computed: { visibility: 'visible', display: 'none', position: 'static' } });
card4.appendChild(none);
document.body.appendChild(card4);
''',
          '''
$kVideoButtonsJs
var hosts = findHosts(document.body);
var btn = hosts.length ? hosts[0].childNodes[0] : null;
process.stdout.write(JSON.stringify({
  hostCount: hosts.length,
  parentPos: card1.style.position === undefined ? null : card1.style.position,
  hostInBody: hosts[0].parentNode === document.body,
  hostLeft: hosts[0].style.left,
  hostTop: hosts[0].style.top,
  hostWidth: hosts[0].style.width,
  hostHeight: hosts[0].style.height,
  btnTop: btn.style.top,
  btnRight: btn.style.right,
  btnBg: btn.style.backgroundColor,
  btnRole: btn.getAttribute('role'),
  btnType: btn.getAttribute('type'),
  btnAria: btn.getAttribute('aria-label'),
  minWidth: btn.style.minWidth,
  minHeight: btn.style.minHeight
}));
''',
        );

        expect(result['hostCount'], 1);
        expect(result['parentPos'], isNull);
        expect(result['hostInBody'], isTrue);
        expect(result['hostLeft'], '10px');
        expect(result['hostTop'], '20px');
        expect(result['hostWidth'], '320px');
        expect(result['hostHeight'], '180px');
        expect(result['btnTop'], '8px');
        expect(result['btnRight'], '8px');
        expect(result['btnBg'], '#ff8a75');
        expect(result['btnRole'], 'button');
        expect(result['btnType'], 'button');
        expect(result['btnAria'], 'Download video');
        expect(result['minWidth'], '44px');
        expect(result['minHeight'], '44px');
      },
    );

    test(
      'adds buttons for dynamic videos via MutationObserver and cleans up removed ones',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card1 = mkEl('div');
var v1 = mkVideo({ src: 'https://cdn.example/1.mp4' });
card1.appendChild(v1);
document.body.appendChild(card1);
''',
          r'''
var initialHosts = findHosts(document.body);
var initialCount = initialHosts.length;

// Put v1 into reading state to verify cleanup clears spinner and sends cancel.
dispatchDomEvent(initialHosts[0].childNodes[0], 'click', { isTrusted: true });
var v1Id = calls[0].payload.videoId;
window.__matineeVideoButtons.update({ state: 'reading', videoId: v1Id, requestId: 1 });
var activeWhileReading = Object.keys(activeIntervals).length;

// Mutation inside our own host must be ignored (including detached children whose target is owned).
var ownedNode = mkEl('span');
ownedNode.__matineeOwned = true;
var detachedChild = mkEl('span');
observers[0].callback([
  { type: 'childList', target: ownedNode, addedNodes: [ownedNode], removedNodes: [] },
  { type: 'childList', target: ownedNode, addedNodes: [], removedNodes: [detachedChild] }
]);
var timeoutsForOwned = pendingTimeouts.length;

// Dynamically add v2.
var card2 = mkEl('div');
var v2 = mkVideo({ src: 'https://cdn.example/2.mp4' });
card2.appendChild(v2);
document.body.appendChild(card2);
observers[0].callback([{ type: 'childList', addedNodes: [card2], removedNodes: [] }]);
flushTimeouts();
var countAfterAdd = findHosts(document.body).length;

// Remove v1.
document.body.removeChild(card1);
observers[0].callback([{ type: 'childList', addedNodes: [], removedNodes: [card1] }]);
flushTimeouts();
var countAfterRemove = findHosts(document.body).length;

process.stdout.write(JSON.stringify({
  initialCount: initialCount,
  activeWhileReading: activeWhileReading,
  timeoutsForOwned: timeoutsForOwned,
  countAfterAdd: countAfterAdd,
  countAfterRemove: countAfterRemove,
  activeAfterRemove: Object.keys(activeIntervals).length,
  lastAction: calls[calls.length - 1].payload.action,
  lastVideoId: calls[calls.length - 1].payload.videoId,
  lastRequestId: calls[calls.length - 1].payload.requestId
}));
''',
        );

        expect(result['initialCount'], 1);
        expect(result['activeWhileReading'], 1);
        expect(result['timeoutsForOwned'], 0);
        expect(result['countAfterAdd'], 2);
        expect(result['countAfterRemove'], 1);
        expect(result['activeAfterRemove'], 0);
        expect(result['lastAction'], 'cancel');
        expect(result['lastVideoId'], isA<String>());
        expect(result['lastRequestId'], 1);
      },
    );

    test(
      'blocks trusted pointer/click events from reaching site and ignores untrusted events',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var siteClicks = 0;
var sitePointerDowns = 0;
var docCaptureClicks = 0;
document.addEventListener('click', function() { docCaptureClicks++; }, true);
var card = mkEl('div');
card.addEventListener('click', function() { siteClicks++; }, false);
card.addEventListener('pointerdown', function() { sitePointerDowns++; }, false);
var video = mkVideo({ src: 'https://cdn.example/v.mp4' });
card.appendChild(video);
document.body.appendChild(card);
''',
          r'''
var host = findHosts(document.body)[0];
var btn = host.childNodes[0];

// Untrusted click does nothing in our button (and is not intercepted by us).
dispatchDomEvent(btn, 'click', { isTrusted: false });
var callsAfterUntrusted = calls.length;
siteClicks = 0;
sitePointerDowns = 0;
docCaptureClicks = 0;

// Verify all 7 events stop propagation, and only non-touch events call preventDefault.
var evts = ['click', 'pointerdown', 'pointerup', 'mousedown', 'mouseup', 'touchstart', 'touchend'];
var blocked = {};
for (var i = 0; i < evts.length; i++) {
  var evtName = evts[i];
  var e = dispatchDomEvent(btn, evtName, { isTrusted: true });
  var expectsPrevent = evtName !== 'touchstart' && evtName !== 'touchend';
  blocked[evtName] = (e.defaultPrevented === expectsPrevent) && e.stopped && e.immediateStopped;
}

// Open choices panel and verify blank panel tap is blocked while scroll gestures stay scrollable.
var videoId = calls[0].payload.videoId;
window.__matineeVideoButtons.update({
  state: 'choices',
  videoId: videoId,
  requestId: 1,
  choices: [{ id: 'c1', name: 'Great', description: '1080p', size: '12 MB' }],
  allOptions: [],
  showAllOnly: false
});
var panel = findPanel(host);
var panelClick = dispatchDomEvent(panel, 'click', { isTrusted: true });
var panelTouch = dispatchDomEvent(panel, 'touchstart', { isTrusted: true });
var panelPointer = dispatchDomEvent(panel, 'pointerdown', { isTrusted: true });

process.stdout.write(JSON.stringify({
  callsAfterUntrusted: callsAfterUntrusted,
  totalCalls: calls.length,
  siteClicks: siteClicks,
  sitePointerDowns: sitePointerDowns,
  docCaptureClicks: docCaptureClicks,
  blocked: blocked,
  panelBlocked: panelClick.defaultPrevented && panelClick.stopped && panelClick.immediateStopped,
  panelTouchBlocked: !panelTouch.defaultPrevented && panelTouch.stopped && panelTouch.immediateStopped,
  panelPointerBlocked: !panelPointer.defaultPrevented && panelPointer.stopped && panelPointer.immediateStopped
}));
''',
        );

        expect(result['callsAfterUntrusted'], 0);
        expect(result['totalCalls'], 1);
        expect(result['siteClicks'], 0);
        expect(result['sitePointerDowns'], 0);
        expect(result['docCaptureClicks'], 0);
        expect(result['panelBlocked'], isTrue);
        expect(result['panelTouchBlocked'], isTrue);
        expect(result['panelPointerBlocked'], isTrue);
        final Map<String, dynamic> blocked = Map<String, dynamic>.from(
          result['blocked'] as Map<dynamic, dynamic>,
        );
        for (final String evt in const <String>[
          'click',
          'pointerdown',
          'pointerup',
          'mousedown',
          'mouseup',
          'touchstart',
          'touchend',
        ]) {
          expect(blocked[evt], isTrue, reason: 'Event not blocked: $evt');
        }
      },
    );

    test(
      'extracts same-origin post link from nearest single-video container and stops at multi-video container',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
// Feed wrapper holds two large videos and a shared link (must not leak).
var feed = mkEl('div');
feed.appendChild(mkLink('https://example.com/shared-feed-post', 'Shared'));

// Card 1 has invalid links, a cross-origin link, an author link, and a post link.
var card1 = mkEl('div');
var v1Wrap = mkEl('div');
var v1 = mkVideo({ src: 'https://cdn.example/v1.mp4' });
v1Wrap.appendChild(v1);
card1.appendChild(v1Wrap);
card1.appendChild(mkLink('#', 'Hash'));
card1.appendChild(mkLink('javascript:void(0)', 'JS'));
card1.appendChild(mkLink('mailto:test@example.com', 'Mail'));
card1.appendChild(mkLink('', 'Empty'));
card1.appendChild(mkLink('https://other.example/posts/999', 'Other'));
card1.appendChild(mkLink('/author/alice', 'Alice'));
card1.appendChild(mkLink('/posts/12345', 'Post'));
feed.appendChild(card1);

// Card 2 has no link of its own; must stop at feed and return null.
var card2 = mkEl('div');
var v2 = mkVideo({ src: 'https://cdn.example/v2.mp4' });
card2.appendChild(v2);
feed.appendChild(card2);

document.body.appendChild(feed);
''',
          r'''
var hosts = findHosts(document.body);
dispatchDomEvent(hosts[0].childNodes[0], 'click', { isTrusted: true });
dispatchDomEvent(hosts[1].childNodes[0], 'click', { isTrusted: true });
process.stdout.write(JSON.stringify({
  firstPostLink: calls[0].payload.postLink,
  firstSinglePlayer: calls[0].payload.singlePlayer,
  secondPostLink: calls[1].payload.postLink,
  secondSinglePlayer: calls[1].payload.singlePlayer
}));
''',
        );

        expect(result['firstPostLink'], 'https://example.com/posts/12345');
        expect(result['firstSinglePlayer'], isFalse);
        expect(result['secondPostLink'], isNull);
        expect(result['secondSinglePlayer'], isFalse);
      },
    );

    test(
      'handles fullscreen and non-fullscreen iframes and ignores non-http(s) iframe src',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var box1 = mkEl('div');
box1.appendChild(mkIframe({ src: 'https://player.example/embed/1', allowFullscreen: true }));
document.body.appendChild(box1);

var box2 = mkEl('div');
box2.appendChild(mkIframe({ src: '/embed/2', allow: 'autoplay; Fullscreen; picture-in-picture' }));
document.body.appendChild(box2);

var box3 = mkEl('div');
box3.appendChild(mkIframe({ src: 'https://ads.example/banner', allow: 'encrypted-media; picture-in-picture' }));
document.body.appendChild(box3);

var box4 = mkEl('div');
box4.appendChild(mkIframe({ src: 'about:blank', allowFullscreen: true }));
document.body.appendChild(box4);

var box5 = mkEl('div');
box5.appendChild(mkIframe({ src: 'https://player.example/tiny', allowFullscreen: true, rect: { left: 0, top: 0, right: 100, bottom: 60, width: 100, height: 60 } }));
document.body.appendChild(box5);
''',
          r'''
var hosts = findHosts(document.body);
dispatchDomEvent(hosts[0].childNodes[0], 'click', { isTrusted: true });
dispatchDomEvent(hosts[1].childNodes[0], 'click', { isTrusted: true });
process.stdout.write(JSON.stringify({
  hostCount: hosts.length,
  first: calls[0].payload,
  second: calls[1].payload
}));
''',
        );

        expect(result['hostCount'], 2);
        expect(
          (result['first'] as Map<dynamic, dynamic>)['postLink'],
          'https://player.example/embed/1',
        );
        expect(
          (result['first'] as Map<dynamic, dynamic>)['videoFileUrl'],
          isNull,
        );
        expect(
          (result['second'] as Map<dynamic, dynamic>)['postLink'],
          'https://example.com/embed/2',
        );
        expect(
          (result['second'] as Map<dynamic, dynamic>)['videoFileUrl'],
          isNull,
        );
      },
    );

    test(
      'extracts http(s) videoFileUrl, rejects blob/data, and computes singlePlayer',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
// Single large video with blob currentSrc and small preview sibling.
var card = mkEl('div');
var v = mkVideo({ currentSrc: 'blob:https://example.com/uuid-1', src: 'https://cdn.example/ignored.mp4' });
card.appendChild(v);
card.appendChild(mkVideo({ src: 'https://cdn.example/thumb.mp4', rect: { left: 0, top: 0, right: 100, bottom: 60, width: 100, height: 60 } }));
document.body.appendChild(card);
''',
          r'''
var host = findHosts(document.body)[0];
var btn = host.childNodes[0];

// blob: currentSrc -> null, singlePlayer -> true.
dispatchDomEvent(btn, 'click', { isTrusted: true });
var blobResult = calls[calls.length - 1].payload;

// data: src -> null.
v.currentSrc = '';
v.src = 'data:video/mp4;base64,AAAA';
dispatchDomEvent(btn, 'click', { isTrusted: true });
var dataResult = calls[calls.length - 1].payload;

// <source> fallback -> https URL.
v.src = '';
v.appendChild(mkEl('source', { src: 'https://cdn.example/from-source.mp4' }));
dispatchDomEvent(btn, 'click', { isTrusted: true });
var sourceResult = calls[calls.length - 1].payload;

process.stdout.write(JSON.stringify({
  blobUrl: blobResult.videoFileUrl,
  blobSingle: blobResult.singlePlayer,
  dataUrl: dataResult.videoFileUrl,
  sourceUrl: sourceResult.videoFileUrl
}));
''',
        );

        expect(result['blobUrl'], isNull);
        expect(result['blobSingle'], isTrue);
        expect(result['dataUrl'], isNull);
        expect(result['sourceUrl'], 'https://cdn.example/from-source.mp4');
      },
    );

    test(
      'hides buttons during fullscreen and restores them on exit',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card = mkEl('div');
var v = mkVideo({ src: 'https://cdn.example/v.mp4' });
card.appendChild(v);
document.body.appendChild(card);
''',
          r'''
var host = findHosts(document.body)[0];
var before = host.style.display;
document.fullscreenElement = v;
dispatchDocEvent('fullscreenchange');
var during = host.style.display;
document.fullscreenElement = null;
dispatchDocEvent('fullscreenchange');
var after = host.style.display;

document.webkitFullscreenElement = v;
dispatchDocEvent('webkitfullscreenchange');
var duringWebkit = host.style.display;
document.webkitFullscreenElement = null;
dispatchDocEvent('webkitfullscreenchange');
var afterWebkit = host.style.display;

process.stdout.write(JSON.stringify({
  before: before,
  during: during,
  after: after,
  duringWebkit: duringWebkit,
  afterWebkit: afterWebkit
}));
''',
        );

        expect(result['before'], 'block');
        expect(result['during'], 'none');
        expect(result['after'], 'block');
        expect(result['duringWebkit'], 'none');
        expect(result['afterWebkit'], 'block');
      },
    );

    test(
      'supports full reading, choices, all qualities, failed, retry, close, and theme updates',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card1 = mkEl('div');
var v1 = mkVideo({ src: 'https://cdn.example/1.mp4' });
card1.appendChild(v1);
document.body.appendChild(card1);

var card2 = mkEl('div');
var v2 = mkVideo({ src: 'https://cdn.example/2.mp4' });
card2.appendChild(v2);
document.body.appendChild(card2);
''',
          r'''
var hosts = findHosts(document.body);
var btn1 = hosts[0].childNodes[0];
var btn2 = hosts[1].childNodes[0];

// Tap v1 -> reading with spinning SVG + Cancel -> tapping again cancels.
dispatchDomEvent(btn1, 'click', { isTrusted: true });
var id1 = calls[0].payload.videoId;
dispatchDomEvent(btn2, 'click', { isTrusted: true });
var id2 = calls[1].payload.videoId;

window.__matineeVideoButtons.update({ state: 'reading', videoId: id1, requestId: 10 });
var readingAria = btn1.getAttribute('aria-label');
var readingText = textOf(btn1);
tickIntervals();
var spinnerTransform = btn1.childNodes[0].style.transform;

// Reading v2 resets v1 back to idle (only one non-idle video at a time).
window.__matineeVideoButtons.update({ state: 'reading', videoId: id2, requestId: 11 });
var v1ResetAria = btn1.getAttribute('aria-label');

// Cancel v2 via button tap.
dispatchDomEvent(btn2, 'click', { isTrusted: true });
var cancelPayload = calls[calls.length - 1].payload;
var intervalsAfterCancel = Object.keys(activeIntervals).length;

// Choices with All qualities & Back toggle.
window.__matineeVideoButtons.update({
  state: 'choices',
  videoId: id1,
  requestId: 12,
  choices: [
    { id: 'great', name: 'Great', description: '1080p', size: '24 MB' },
    { id: 'sound', name: 'Sound', description: 'Audio only', size: '' }
  ],
  allOptions: [
    { id: 'f1080', name: '1080p MP4', description: 'H.264', size: '24 MB' },
    { id: 'f720', name: '720p MP4', description: 'H.264', size: null }
  ],
  showAllOnly: false
});
var choicesPanel = findPanel(hosts[0]);
var choicesText = textOf(choicesPanel);
var closeBtnAria = findButtonByAria(choicesPanel, 'Close').getAttribute('aria-label');
var allBtn = findButtonByText(choicesPanel, 'All qualities');
var allBtnMinH = allBtn.style.minHeight;
dispatchDomEvent(allBtn, 'click', { isTrusted: true });

var allPanel = findPanel(hosts[0]);
var allText = textOf(allPanel);
var backBtn = findButtonByText(allPanel, 'Back');
dispatchDomEvent(backBtn, 'click', { isTrusted: true });
var backToChoicesText = textOf(findPanel(hosts[0]));

// Configure theme while panel is open.
window.__matineeVideoButtons.configure({
  accent: '#c23f2c',
  onAccent: '#ffffff',
  surface: '#ffffff',
  text: '#251b1d',
  secondaryText: '#6d5e60',
  border: 'rgba(0,0,0,0.2)'
});
var themedSurface = findPanel(hosts[0]).style.backgroundColor;
var themedBtnBg = btn2.style.backgroundColor;

// Pick a choice -> sends pick and resets to idle.
var greatBtn = findButtonByText(findPanel(hosts[0]), 'Great');
dispatchDomEvent(greatBtn, 'click', { isTrusted: true });
var pickPayload = calls[calls.length - 1].payload;
var panelAfterPick = findPanel(hosts[0]);

// showAllOnly (Original) hides All qualities and Back buttons.
window.__matineeVideoButtons.update({
  state: 'choices',
  videoId: id1,
  requestId: 13,
  choices: [],
  allOptions: [{ id: 'orig', name: 'Original', description: 'MP4', size: '5 MB' }],
  showAllOnly: true
});
var origPanel = findPanel(hosts[0]);
var origText = textOf(origPanel);
var origHasAll = !!findButtonByText(origPanel, 'All qualities');
var origHasBack = !!findButtonByText(origPanel, 'Back');
dispatchDomEvent(findButtonByAria(origPanel, 'Close'), 'click', { isTrusted: true });
var closePayload = calls[calls.length - 1].payload;

// Failed with canRetry: true -> Retry button sends retry; XSS rendered as text.
window.__matineeVideoButtons.update({
  state: 'failed',
  videoId: id1,
  requestId: 14,
  message: '<img src=x onerror=alert(1)> Could not read',
  canRetry: true
});
var failPanel = findPanel(hosts[0]);
var failText = textOf(failPanel);
var retryBtn = findButtonByText(failPanel, 'Retry');
var hasRetryTrue = !!retryBtn;
dispatchDomEvent(retryBtn, 'click', { isTrusted: true });
var retryPayload = calls[calls.length - 1].payload;

// Failed with canRetry: false -> no Retry button.
window.__matineeVideoButtons.update({
  state: 'failed',
  videoId: id1,
  requestId: 15,
  message: 'Live stream',
  canRetry: false
});
var hasRetryFalse = !!findButtonByText(findPanel(hosts[0]), 'Retry');

// Global idle reset (videoId: null).
window.__matineeVideoButtons.update({ state: 'idle', videoId: null, requestId: 16 });
var panelAfterResetAll = findPanel(hosts[0]);

process.stdout.write(JSON.stringify({
  readingAria: readingAria,
  readingText: readingText,
  spinnerTransform: spinnerTransform,
  v1ResetAria: v1ResetAria,
  cancelPayload: cancelPayload,
  intervalsAfterCancel: intervalsAfterCancel,
  choicesText: choicesText,
  closeBtnAria: closeBtnAria,
  allBtnMinH: allBtnMinH,
  allText: allText,
  backToChoicesText: backToChoicesText,
  themedSurface: themedSurface,
  themedBtnBg: themedBtnBg,
  pickPayload: pickPayload,
  panelAfterPick: panelAfterPick,
  origText: origText,
  origHasAll: origHasAll,
  origHasBack: origHasBack,
  closePayload: closePayload,
  failText: failText,
  hasRetryTrue: hasRetryTrue,
  retryPayload: retryPayload,
  hasRetryFalse: hasRetryFalse,
  panelAfterResetAll: panelAfterResetAll
}));
''',
        );

        expect(result['readingAria'], 'Cancel reading video');
        expect(result['readingText'], 'Cancel');
        expect(result['spinnerTransform'], 'rotate(18deg)');
        expect(result['v1ResetAria'], 'Download video');
        expect(
          (result['cancelPayload'] as Map<dynamic, dynamic>)['action'],
          'cancel',
        );
        expect(
          (result['cancelPayload'] as Map<dynamic, dynamic>)['requestId'],
          11,
        );
        expect(result['intervalsAfterCancel'], 0);
        expect(result['choicesText'], contains('Great'));
        expect(result['choicesText'], contains('24 MB'));
        expect(result['choicesText'], contains('All qualities'));
        expect(result['choicesText'], isNot(contains('Always use what I pick')));
        expect(result['closeBtnAria'], 'Close');
        expect(result['allBtnMinH'], '44px');
        expect(result['allText'], contains('1080p MP4'));
        expect(result['allText'], contains('Back'));
        expect(result['backToChoicesText'], contains('All qualities'));
        expect(result['themedSurface'], '#ffffff');
        expect(result['themedBtnBg'], '#c23f2c');
        expect(
          (result['pickPayload'] as Map<dynamic, dynamic>)['action'],
          'pick',
        );
        expect(
          (result['pickPayload'] as Map<dynamic, dynamic>)['choiceId'],
          'great',
        );
        expect(
          (result['pickPayload'] as Map<dynamic, dynamic>)['requestId'],
          12,
        );
        expect(result['panelAfterPick'], isNull);
        expect(result['origText'], contains('Original'));
        expect(result['origHasAll'], isFalse);
        expect(result['origHasBack'], isFalse);
        expect(
          (result['closePayload'] as Map<dynamic, dynamic>)['action'],
          'close',
        );
        expect(
          (result['closePayload'] as Map<dynamic, dynamic>)['requestId'],
          13,
        );
        expect(
          result['failText'],
          contains('<img src=x onerror=alert(1)> Could not read'),
        );
        expect(result['hasRetryTrue'], isTrue);
        expect(
          (result['retryPayload'] as Map<dynamic, dynamic>)['action'],
          'retry',
        );
        expect(
          (result['retryPayload'] as Map<dynamic, dynamic>)['requestId'],
          14,
        );
        expect(result['hasRetryFalse'], isFalse);
        expect(result['panelAfterResetAll'], isNull);
      },
    );

    test(
      'resets open panel to idle and sends close when video src or postLink changes',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card = mkEl('div');
var v = mkVideo({ currentSrc: 'https://cdn.example/a.mp4' });
var link = mkLink('https://example.com/posts/1', 'Post 1');
card.appendChild(v);
card.appendChild(link);
document.body.appendChild(card);
''',
          r'''
var host = findHosts(document.body)[0];
var btn = host.childNodes[0];

// Case 1: currentSrc changes while choices panel is open -> loadedmetadata closes it.
dispatchDomEvent(btn, 'click', { isTrusted: true });
var vid = calls[0].payload.videoId;
window.__matineeVideoButtons.update({
  state: 'choices',
  videoId: vid,
  requestId: 20,
  choices: [{ id: 'c1', name: 'Great', description: '', size: '10 MB' }],
  allOptions: [],
  showAllOnly: false
});
v.currentSrc = 'https://cdn.example/b.mp4';
dispatchDomEvent(v, 'loadedmetadata', { isTrusted: true });
var srcChangePanel = findPanel(host);
var srcChangePayload = calls[calls.length - 1].payload;

// Case 2: postLink changes while failed panel is open -> scan() closes it.
dispatchDomEvent(btn, 'click', { isTrusted: true });
window.__matineeVideoButtons.update({
  state: 'failed',
  videoId: vid,
  requestId: 21,
  message: 'Failed',
  canRetry: true
});
link.attrs.href = 'https://example.com/posts/2';
link.href = 'https://example.com/posts/2';
window.__matineeVideoButtons.scan();
var linkChangePanel = findPanel(host);
var linkChangePayload = calls[calls.length - 1].payload;

process.stdout.write(JSON.stringify({
  srcChangePanel: srcChangePanel,
  srcChangePayload: srcChangePayload,
  linkChangePanel: linkChangePanel,
  linkChangePayload: linkChangePayload
}));
''',
        );

        expect(result['srcChangePanel'], isNull);
        expect(
          (result['srcChangePayload'] as Map<dynamic, dynamic>)['action'],
          'close',
        );
        expect(
          (result['srcChangePayload'] as Map<dynamic, dynamic>)['requestId'],
          20,
        );
        expect(result['linkChangePanel'], isNull);
        expect(
          (result['linkChangePayload'] as Map<dynamic, dynamic>)['action'],
          'close',
        );
        expect(
          (result['linkChangePayload'] as Map<dynamic, dynamic>)['requestId'],
          21,
        );
      },
    );

    test(
      'returns null postLink when container only has an author link (finding 1)',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card = mkEl('div');
card.appendChild(mkVideo({ src: 'https://cdn.example/v.mp4' }));
card.appendChild(mkLink('/some.author', 'Author'));
document.body.appendChild(card);
''',
          r'''
var host = findHosts(document.body)[0];
dispatchDomEvent(host.childNodes[0], 'click', { isTrusted: true });
process.stdout.write(JSON.stringify({ postLink: calls[0].payload.postLink }));
''',
        );

        expect(result['postLink'], isNull);
      },
    );

    test(
      'stops on multiple distinct post links and merges same post links ignoring fragment (finding 2)',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> distinctResult = await _runVideoButtonsJs(
          r'''
var main = mkEl('main');
main.appendChild(mkVideo({ src: 'https://cdn.example/main.mp4' }));
var related = mkEl('aside');
related.appendChild(mkLink('/watch?v=A', 'Video A'));
related.appendChild(mkLink('/watch?v=B', 'Video B'));
main.appendChild(related);
document.body.appendChild(main);
''',
          r'''
var host = findHosts(document.body)[0];
dispatchDomEvent(host.childNodes[0], 'click', { isTrusted: true });
process.stdout.write(JSON.stringify({ postLink: calls[0].payload.postLink }));
''',
        );
        expect(distinctResult['postLink'], isNull);

        final Map<String, dynamic> samePostResult = await _runVideoButtonsJs(
          r'''
var card = mkEl('div');
card.appendChild(mkVideo({ src: 'https://cdn.example/main.mp4' }));
card.appendChild(mkLink('/watch?v=A', 'Title'));
card.appendChild(mkLink('/watch?v=A#comments', 'Comments'));
document.body.appendChild(card);
''',
          r'''
var host = findHosts(document.body)[0];
dispatchDomEvent(host.childNodes[0], 'click', { isTrusted: true });
process.stdout.write(JSON.stringify({ postLink: calls[0].payload.postLink }));
''',
        );
        expect(samePostResult['postLink'], 'https://example.com/watch?v=A');
      },
    );

    test(
      'cancels reading and refuses stale choices or failed panel when video changes (finding 3)',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card = mkEl('div');
var v = mkVideo({ currentSrc: 'https://cdn.example/a.mp4' });
card.appendChild(v);
document.body.appendChild(card);
''',
          r'''
var host = findHosts(document.body)[0];
var btn = host.childNodes[0];

// Case 1: changing currentSrc while reading sends cancel and resets to idle.
dispatchDomEvent(btn, 'click', { isTrusted: true });
var vid = calls[0].payload.videoId;
window.__matineeVideoButtons.update({ state: 'reading', videoId: vid, requestId: 30 });
v.currentSrc = 'https://cdn.example/b.mp4';
dispatchDomEvent(v, 'loadedmetadata', { isTrusted: true });
var readingCancelPayload = calls[calls.length - 1].payload;
var readingResetAria = btn.getAttribute('aria-label');
var intervalsAfterCancel = Object.keys(activeIntervals).length;

// Case 2: choices arriving after currentSrc changed since tap do not open a panel.
dispatchDomEvent(btn, 'click', { isTrusted: true });
v.currentSrc = 'https://cdn.example/c.mp4';
window.__matineeVideoButtons.update({
  state: 'choices',
  videoId: vid,
  requestId: 31,
  choices: [{ id: 'c1', name: 'Great', description: '', size: '10 MB' }],
  allOptions: [],
  showAllOnly: false
});
var staleChoicesPanel = findPanel(host);
var staleChoicesPayload = calls[calls.length - 1].payload;

// Case 3: failed arriving after currentSrc changed since tap does not open a panel.
dispatchDomEvent(btn, 'click', { isTrusted: true });
v.currentSrc = 'https://cdn.example/d.mp4';
window.__matineeVideoButtons.update({
  state: 'failed',
  videoId: vid,
  requestId: 32,
  message: 'Old error',
  canRetry: true
});
var staleFailedPanel = findPanel(host);
var staleFailedPayload = calls[calls.length - 1].payload;

process.stdout.write(JSON.stringify({
  readingCancelPayload: readingCancelPayload,
  readingResetAria: readingResetAria,
  intervalsAfterCancel: intervalsAfterCancel,
  staleChoicesPanel: staleChoicesPanel,
  staleChoicesPayload: staleChoicesPayload,
  staleFailedPanel: staleFailedPanel,
  staleFailedPayload: staleFailedPayload
}));
''',
        );

        expect(
          (result['readingCancelPayload'] as Map<dynamic, dynamic>)['action'],
          'cancel',
        );
        expect(
          (result['readingCancelPayload'] as Map<dynamic, dynamic>)['requestId'],
          30,
        );
        expect(result['readingResetAria'], 'Download video');
        expect(result['intervalsAfterCancel'], 0);
        expect(result['staleChoicesPanel'], isNull);
        expect(
          (result['staleChoicesPayload'] as Map<dynamic, dynamic>)['action'],
          'close',
        );
        expect(
          (result['staleChoicesPayload'] as Map<dynamic, dynamic>)['requestId'],
          31,
        );
        expect(result['staleFailedPanel'], isNull);
        expect(
          (result['staleFailedPayload'] as Map<dynamic, dynamic>)['action'],
          'close',
        );
        expect(
          (result['staleFailedPayload'] as Map<dynamic, dynamic>)['requestId'],
          32,
        );
      },
    );

    test(
      'places host in nearest already-positioned ancestor without changing site styles (finding 5)',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var outer = mkEl('div', {
  rect: { left: 20, top: 50, right: 380, bottom: 290, width: 360, height: 240 },
  computed: { visibility: 'visible', display: 'block', position: 'relative' }
});
var inner = mkEl('div', {
  rect: { left: 20, top: 50, right: 380, bottom: 50, width: 360, height: 0 },
  computed: { visibility: 'visible', display: 'block', position: 'static' }
});
var v = mkVideo({
  src: 'https://cdn.example/v.mp4',
  rect: { left: 30, top: 70, right: 350, bottom: 250, width: 320, height: 180 }
});
inner.appendChild(v);
outer.appendChild(inner);
document.body.appendChild(outer);
''',
          r'''
var host = findHosts(document.body)[0];
process.stdout.write(JSON.stringify({
  innerPos: inner.style.position === undefined ? null : inner.style.position,
  hostInOuter: host.parentNode === outer,
  hostLeft: host.style.left,
  hostTop: host.style.top,
  hostWidth: host.style.width,
  hostHeight: host.style.height
}));
''',
        );

        expect(result['innerPos'], isNull);
        expect(result['hostInOuter'], isTrue);
        expect(result['hostLeft'], '10px');
        expect(result['hostTop'], '20px');
        expect(result['hostWidth'], '320px');
        expect(result['hostHeight'], '180px');
      },
    );

    test(
      'repositions on loadedmetadata/resize/ResizeObserver and detects revealed videos (finding 6)',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card = mkEl('div');
var v = mkVideo({
  src: 'https://cdn.example/v.mp4',
  rect: { left: 0, top: 0, right: 300, bottom: 150, width: 300, height: 150 }
});
card.appendChild(v);
var unrelated = mkEl('div');
var hiddenBox = mkEl('div', {
  computed: { visibility: 'visible', display: 'none', position: 'static' }
});
var revealed = mkVideo({
  src: 'https://cdn.example/revealed.mp4',
  computed: { visibility: 'visible', display: 'none', position: 'static' },
  rect: { left: 0, top: 200, right: 320, bottom: 380, width: 320, height: 180 }
});
hiddenBox.appendChild(revealed);
document.body.appendChild(card);
document.body.appendChild(unrelated);
document.body.appendChild(hiddenBox);
''',
          r'''
var host = findHosts(document.body)[0];
var ro = resizeObservers[0];
var observedInitial = ro ? ro.observed.indexOf(v) !== -1 : false;

// Move & resize video and fire loadedmetadata without scrolling.
v._rect = { left: 10, top: 40, right: 370, bottom: 680, width: 360, height: 640 };
dispatchDomEvent(v, 'loadedmetadata', { isTrusted: true });
flushTimeouts();
var afterMeta = {
  left: host.style.left,
  top: host.style.top,
  width: host.style.width,
  height: host.style.height
};

// Unrelated style mutation must not schedule a scan.
observers[0].callback([{ type: 'attributes', attributeName: 'style', target: unrelated }]);
var timeoutsForUnrelated = pendingTimeouts.length;

// Revealing a video via class/style mutation must add its button without a scroll.
revealed._computed = { visibility: 'visible', display: 'block', position: 'static' };
observers[0].callback([{ type: 'attributes', attributeName: 'class', target: hiddenBox }]);
flushTimeouts();
var hostCountAfterReveal = findHosts(document.body).length;

// Removing v must unobserve it from ResizeObserver.
card.removeChild(v);
window.__matineeVideoButtons.scan();
var unobservedV = ro ? ro.unobserved.indexOf(v) !== -1 : false;

process.stdout.write(JSON.stringify({
  observedInitial: observedInitial,
  afterMeta: afterMeta,
  timeoutsForUnrelated: timeoutsForUnrelated,
  hostCountAfterReveal: hostCountAfterReveal,
  unobservedV: unobservedV
}));
''',
        );

        expect(result['observedInitial'], isTrue);
        expect(result['afterMeta'], <String, dynamic>{
          'left': '10px',
          'top': '40px',
          'width': '360px',
          'height': '640px',
        });
        expect(result['timeoutsForUnrelated'], 0);
        expect(result['hostCountAfterReveal'], 2);
        expect(result['unobservedV'], isTrue);
      },
    );

    test(
      'keeps token in closure, uses captured callHandler, and locks global API (finding 9)',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card = mkEl('div');
card.appendChild(mkVideo({ src: 'https://cdn.example/v.mp4' }));
document.body.appendChild(card);
''',
          r'''
// Tamper with bridge and global API after injection.
var intercepted = false;
window.flutter_inappwebview.callHandler = function() { intercepted = true; };
var originalApi = window.__matineeVideoButtons;
var originalUpdate = originalApi.update;
try { window.__matineeVideoButtons = { fake: true }; } catch (e) {}
try { window.__matineeVideoButtons.update = function() {}; } catch (e) {}

var host = findHosts(document.body)[0];
var btn = host.childNodes[0];

// Emit tap, cancel, retry, pick, close and confirm all carry the closure token.
dispatchDomEvent(btn, 'click', { isTrusted: true });
var vid = calls[calls.length - 1].payload.videoId;
originalApi.update({ state: 'reading', videoId: vid, requestId: 1 });
dispatchDomEvent(btn, 'click', { isTrusted: true });
originalApi.update({ state: 'failed', videoId: vid, requestId: 2, message: 'err', canRetry: true });
dispatchDomEvent(findButtonByText(findPanel(host), 'Retry'), 'click', { isTrusted: true });
originalApi.update({
  state: 'choices',
  videoId: vid,
  requestId: 3,
  choices: [{ id: 'c1', name: 'Great', description: '', size: '5 MB' }],
  allOptions: [],
  showAllOnly: false
});
dispatchDomEvent(findButtonByText(findPanel(host), 'Great'), 'click', { isTrusted: true });
originalApi.update({ state: 'failed', videoId: vid, requestId: 4, message: 'err', canRetry: false });
dispatchDomEvent(findButtonByAria(findPanel(host), 'Close'), 'click', { isTrusted: true });

var tokens = [];
var actions = [];
for (var i = 0; i < calls.length; i++) {
  actions.push(calls[i].payload.action);
  tokens.push(calls[i].payload.token);
}

process.stdout.write(JSON.stringify({
  intercepted: intercepted,
  apiLocked: window.__matineeVideoButtons === originalApi,
  updateLocked: window.__matineeVideoButtons.update === originalUpdate,
  hasTokenOnWindow: Object.prototype.hasOwnProperty.call(window, '__mvbToken'),
  actions: actions,
  tokens: tokens
}));
''',
          token: 'tok_abc123',
        );

        expect(result['intercepted'], isFalse);
        expect(result['apiLocked'], isTrue);
        expect(result['updateLocked'], isTrue);
        expect(result['hasTokenOnWindow'], isFalse);
        expect(result['actions'], <String>[
          'tap',
          'cancel',
          'retry',
          'pick',
          'close',
        ]);
        expect(result['tokens'], <String>[
          'tok_abc123',
          'tok_abc123',
          'tok_abc123',
          'tok_abc123',
          'tok_abc123',
        ]);
      },
    );

    test(
      'finds post link on wrapping anchor element in a multi-video grid (finding 10)',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var grid = mkEl('div');
var a1 = mkLink('/watch/1', '');
a1.appendChild(mkVideo({ src: 'https://cdn.example/1.mp4' }));
var a2 = mkLink('/watch/2', '');
a2.appendChild(mkVideo({ src: 'https://cdn.example/2.mp4' }));
grid.appendChild(a1);
grid.appendChild(a2);
document.body.appendChild(grid);
''',
          r'''
var hosts = findHosts(document.body);
dispatchDomEvent(hosts[0].childNodes[0], 'click', { isTrusted: true });
dispatchDomEvent(hosts[1].childNodes[0], 'click', { isTrusted: true });
process.stdout.write(JSON.stringify({
  first: calls[0].payload.postLink,
  second: calls[1].payload.postLink
}));
''',
        );

        expect(result['first'], 'https://example.com/watch/1');
        expect(result['second'], 'https://example.com/watch/2');
      },
    );

    test(
      'exposes no callable properties on Matinee DOM nodes and only triggers actions on trusted click',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final Map<String, dynamic> result = await _runVideoButtonsJs(
          r'''
var card = mkEl('div');
card.appendChild(mkVideo({ src: 'https://cdn.example/v.mp4' }));
document.body.appendChild(card);
''',
          r'''
var baselineKeys = {};
var sampleEl = mkEl('div');
var sampleNames = Object.getOwnPropertyNames(sampleEl);
for (var bi = 0; bi < sampleNames.length; bi++) {
  if (typeof sampleEl[sampleNames[bi]] === 'function') {
    baselineKeys[sampleNames[bi]] = true;
  }
}

var exposed = [];
var auditCallsAdded = 0;
function auditSubtree(root, label) {
  var before = calls.length;
  function walk(node) {
    if (!node) return;
    var names = Object.getOwnPropertyNames(node);
    for (var i = 0; i < names.length; i++) {
      var k = names[i];
      if (baselineKeys[k]) continue;
      var val = node[k];
      if (typeof val === 'function') {
        exposed.push(label + ':' + node.tagName + '.' + k);
        try { val.call(node); } catch (e) {}
      }
    }
    for (var c = 0; c < node.childNodes.length; c++) {
      walk(node.childNodes[c]);
    }
  }
  walk(root);
  auditCallsAdded += calls.length - before;
}

var host = findHosts(document.body)[0];
var btn = host.childNodes[0];

// Idle state audit + untrusted click ignored.
auditSubtree(host, 'idle');
dispatchDomEvent(btn, 'click', { isTrusted: false });
var callsAfterIdleUntrusted = calls.length;

// Trusted click on button -> tap.
dispatchDomEvent(btn, 'click', { isTrusted: true });
var vid = calls[0].payload.videoId;

// Reading state audit.
window.__matineeVideoButtons.update({ state: 'reading', videoId: vid, requestId: 1 });
auditSubtree(host, 'reading');

// Choices state audit + untrusted clicks ignored.
window.__matineeVideoButtons.update({
  state: 'choices',
  videoId: vid,
  requestId: 2,
  choices: [{ id: 'great', name: 'Great', description: '1080p', size: '24 MB' }],
  allOptions: [{ id: 'f720', name: '720p MP4', description: 'H.264', size: '12 MB' }],
  showAllOnly: false
});
auditSubtree(host, 'choices');
var choicesPanel = findPanel(host);
dispatchDomEvent(findButtonByText(choicesPanel, 'Great'), 'click', { isTrusted: false });
dispatchDomEvent(findButtonByText(choicesPanel, 'All qualities'), 'click', { isTrusted: false });
dispatchDomEvent(findButtonByAria(choicesPanel, 'Close'), 'click', { isTrusted: false });
var callsAfterChoicesUntrusted = calls.length;

// Trusted All qualities -> audit all view -> untrusted Back ignored -> trusted Back.
dispatchDomEvent(findButtonByText(findPanel(host), 'All qualities'), 'click', { isTrusted: true });
var allPanel = findPanel(host);
var allOpened = !!findButtonByText(allPanel, 'Back');
auditSubtree(host, 'all');
dispatchDomEvent(findButtonByText(allPanel, 'Back'), 'click', { isTrusted: false });
var backUntrustedStayed = !!findButtonByText(findPanel(host), 'Back');
dispatchDomEvent(findButtonByText(findPanel(host), 'Back'), 'click', { isTrusted: true });
var backReturned = !!findButtonByText(findPanel(host), 'All qualities');

// Trusted pick choice.
dispatchDomEvent(findButtonByText(findPanel(host), 'Great'), 'click', { isTrusted: true });

// Failed state audit + untrusted Retry ignored + trusted Retry + trusted Close.
window.__matineeVideoButtons.update({
  state: 'failed',
  videoId: vid,
  requestId: 3,
  message: 'Could not read',
  canRetry: true
});
auditSubtree(host, 'failed');
var failPanel = findPanel(host);
var callsBeforeRetryUntrusted = calls.length;
dispatchDomEvent(findButtonByText(failPanel, 'Retry'), 'click', { isTrusted: false });
var callsAfterRetryUntrusted = calls.length;
dispatchDomEvent(findButtonByText(failPanel, 'Retry'), 'click', { isTrusted: true });
dispatchDomEvent(findButtonByAria(findPanel(host), 'Close'), 'click', { isTrusted: true });

var actions = [];
for (var i = 0; i < calls.length; i++) {
  actions.push(calls[i].payload.action);
}

process.stdout.write(JSON.stringify({
  exposed: exposed,
  auditCallsAdded: auditCallsAdded,
  callsAfterIdleUntrusted: callsAfterIdleUntrusted,
  callsAfterChoicesUntrusted: callsAfterChoicesUntrusted,
  callsAfterRetryUntrusted: callsAfterRetryUntrusted,
  callsBeforeRetryUntrusted: callsBeforeRetryUntrusted,
  allOpened: allOpened,
  backUntrustedStayed: backUntrustedStayed,
  backReturned: backReturned,
  actions: actions
}));
''',
          token: 'tok_sec',
        );

        expect(result['exposed'], isEmpty);
        expect(result['auditCallsAdded'], 0);
        expect(result['callsAfterIdleUntrusted'], 0);
        expect(result['callsAfterChoicesUntrusted'], 1);
        expect(
          result['callsAfterRetryUntrusted'],
          result['callsBeforeRetryUntrusted'],
        );
        expect(result['allOpened'], isTrue);
        expect(result['backUntrustedStayed'], isTrue);
        expect(result['backReturned'], isTrue);
        expect(result['actions'], <String>['tap', 'pick', 'retry', 'close']);
      },
    );

    test(
      'returns true on initial install and false on re-injection while rescanning',
      () async {
        if (!await _hasNode()) {
          markTestSkipped('Node.js is not installed');
          return;
        }

        final String wrapped =
            '(function(__mvbToken){\nreturn $kVideoButtonsJs\n})(${jsonEncode('tok_reinject')});';
        final String script = '''
$_fakeDomHarness
var card1 = mkEl('div');
card1.appendChild(mkVideo({ src: 'https://cdn.example/1.mp4' }));
document.body.appendChild(card1);
var firstResult = $wrapped
var hostsAfterFirst = findHosts(document.body).length;
var card2 = mkEl('div');
card2.appendChild(mkVideo({ src: 'https://cdn.example/2.mp4' }));
document.body.appendChild(card2);
var secondResult = $wrapped
var hostsAfterSecond = findHosts(document.body).length;
process.stdout.write(JSON.stringify({
  firstResult: firstResult,
  hostsAfterFirst: hostsAfterFirst,
  secondResult: secondResult,
  hostsAfterSecond: hostsAfterSecond
}));
''';
        final ProcessResult processResult = await Process.run('node', <String>[
          '-e',
          script,
        ]);
        expect(processResult.exitCode, 0, reason: processResult.stderr.toString());
        final Map<String, dynamic> result = Map<String, dynamic>.from(
          jsonDecode(processResult.stdout.toString()) as Map<dynamic, dynamic>,
        );

        expect(result['firstResult'], isTrue);
        expect(result['hostsAfterFirst'], 1);
        expect(result['secondResult'], isFalse);
        expect(result['hostsAfterSecond'], 2);
      },
    );
  });
}
