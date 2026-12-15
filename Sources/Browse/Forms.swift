import WebKit

// What the page says about itself that a browser has to know: where the
// keyboard is, whether it is about to take the screen, and whether there is a
// sign-in on it — and when one has just been sent, so the password can be
// offered a place in the keychain.
//
// Filling goes through the field's own setter and fires the events a keystroke
// would. Assigning to .value behind a framework's back leaves it thinking the
// box is still empty, which is a sign-in button that stays grey.

final class FormRelay: NSObject, WKScriptMessageHandler {
    static let name = "officeForms"

    weak var tab: Tab?

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let kind = body["kind"] as? String
        else { return }
        MainActor.assumeIsolated {
            switch kind {
            case "form":
                tab?.foundSignIn()
            case "submit":
                tab?.sentSignIn(
                    user: body["user"] as? String ?? "",
                    password: body["password"] as? String ?? ""
                )
            case "settled":
                tab?.settleSignIn(navigated: false)
            case "focus":
                // Set only when it changes: every assignment to a published
                // value redraws whatever watches the tab, same value or not.
                let typing = body["typing"] as? Bool ?? false
                if tab?.typing != typing { tab?.typing = typing }
                // Which sign-in box the caret is in, and where it sits on the
                // page — so a list of accounts can hang from it.
                // A box of a name and password, or one the page marks for
                // passkeys alone ("webauthn"), which takes no password.
                if let rect = body["rect"] as? [String: Double],
                   let x = rect["x"], let y = rect["y"], let w = rect["w"], let h = rect["h"] {
                    tab?.fieldFocused(CGRect(x: x, y: y, width: w, height: h), passwords: body["passwords"] as? Bool ?? true)
                } else {
                    tab?.fieldFocused(nil)
                }
            case "fullscreen":
                if WindowFullScreen.shared.fills(tab?.built) { break }
                tab?.immersed = body["on"] as? Bool ?? false
            case "fillsWindow":
                if let tab { WindowFullScreen.shared.page(tab, fills: body["on"] as? Bool ?? false) }
            default:
                break
            }
        }
    }

    /// Whether sites are offered passkeys here (Settings › Passwords).
    ///
    /// A build without Apple's browser entitlement can't do them: WebKit then
    /// answers isUserVerifyingPlatformAuthenticatorAvailable() with false,
    /// yet the API object exists, so sites offer the passkey path and strand
    /// you there. Taken away, they go straight to the password. Signed with
    /// the entitlement, as releases are, this is on, and Search carries out
    /// the sites' requests itself (see Passkeys.swift).
    static var passkeysOffered: Bool {
        get { Store.settings.bool(forKey: "passkeys") }
        set { Store.settings.set(newValue, forKey: "passkeys") }
    }

    static let script = """
    (function () {
      if (window.__officeForms) return;

      // The collection stays current when the page adds or removes fields.
      var liveInputs = document.getElementsByTagName('input');

      // A click, focus and Enter can each walk the same fields. Reuse only
      // a finding of no password inputs, until a mutation or a short timeout.
      var emptyTimer = null;
      var changes = new MutationObserver(forgetEmpty);
      function forgetEmpty() {
        changes.disconnect();
        clearTimeout(emptyTimer);
        emptyTimer = null;
      }
      function needsScan() {
        // Synchronous edits can precede the observer callback. A deletion
        // cannot introduce a password. Check only the inserted branches,
        // falling back to the live list for batch renders or type changes.
        var records = changes.takeRecords();
        var password = 'input[type="password" i]';
        if (records.length > 8) return true;
        for (var i = 0; i < records.length; i++) {
          var record = records[i];
          if (record.type === 'attributes' || record.addedNodes.length > 8) return true;
          for (var j = 0; j < record.addedNodes.length; j++) {
            var node = record.addedNodes[j];
            // Named controls can shadow nodeType and methods on their form.
            if (typeof node.nodeType !== 'number') return true;
            if (node.nodeType === 1 && (Element.prototype.matches.call(node, password) ||
                Element.prototype.querySelector.call(node, password))) return true;
          }
        }
        return false;
      }
      function stillEmpty() {
        if (emptyTimer === null) return false;
        if (!needsScan()) return true;
        forgetEmpty();
        return false;
      }
      function passwordInput(visible, interactive) {
        if (stillEmpty()) return null;
        var count = liveInputs.length;
        var hidden = false;
        for (var i = 0; i < count; i++) {
          var b = liveInputs[i];
          if (b.type !== 'password') continue;
          if (!visible) return b;
          var r = b.getBoundingClientRect();
          if (r.width > 0 && r.height > 0) return b;
          hidden = true;
        }
        // Never cache a visibility result. A hidden password can become
        // visible through CSS alone, without any change to the inputs.
        // On small forms, wait for repeated activity or a sign-in that's
        // still settling. Large sheets benefit from the first focus onward.
        if (interactive && !hidden && (count >= 64 || (count > 1 && (told || clickTimer)))) {
          changes.observe(document, {subtree: true, childList: true, attributeFilter: ['type']});
          emptyTimer = setTimeout(forgetEmpty, 600);
        }
        return null;
      }

      // Discovery does not need to find a username or inspect its label.
      function hasPassword() { return !!passwordInput(true, false); }

      // The password box, and the last box before it that could hold a name.
      function pair(interactive) {
        var pass = passwordInput(true, interactive);
        if (!pass) return null;
        var scope = pass.form || (pass.closest && pass.closest('form')) || document;
        var all = scope === document ? liveInputs : Element.prototype.querySelectorAll.call(scope, 'input');
        function caption(el) {
          var up = el;
          for (var k = 0; up && k < 3; k++, up = up.parentElement) {
            var before = up.previousElementSibling;
            if (!before) continue;
            var controls = 'input, select, textarea, button';
            if (Element.prototype.matches.call(before, controls) || Element.prototype.querySelector.call(before, controls)) return '';
            var said = (before.textContent || '').replace(/\\s+/g, ' ').trim();
            return said.length <= 40 ? said.toLowerCase() : '';
          }
          return '';
        }
        var whoCaption = /user|login|log-in|logon|e-?mail|courriel|correo|identifi|account|compte|cuenta|konto|phone|mobile|usuario|utente/;
        var user = null;
        var captionedUser = null;
        for (var i = 0; i < all.length; i++) {
          if (all[i] === pass) break;
          var kind = (all[i].type || 'text').toLowerCase();
          if (kind === 'text' || kind === 'email' || kind === 'tel') {
            user = all[i];
            if (kind === 'email' || whoCaption.test(caption(all[i]))) captionedUser = all[i];
          }
        }
        return { user: captionedUser || user, pass: pass };
      }

      function put(box, value) {
        if (!box) return;
        var setter = Object.getOwnPropertyDescriptor(
          window.HTMLInputElement.prototype, 'value'
        );
        if (setter && setter.set) { setter.set.call(box, value); } else { box.value = value; }
        box.dispatchEvent(new Event('input', { bubbles: true }));
        box.dispatchEvent(new Event('change', { bubbles: true }));
      }

      // What was typed by hand and not yet sent, box by box. A page whose
      // boxes still hold it is not put to sleep: waking it couldn't bring
      // that back. A box emptied by sending — a chat's composer — no longer
      // counts, and neither does a search box.
      var typed = [];
      document.addEventListener('input', function (e) {
        if (!e.isTrusted) return;
        var el = e.target;
        if (!el || typed.indexOf(el) >= 0) return;
        typed.push(el);
        if (typed.length > 40) typed.shift();
      }, true);
      function unsaved() {
        for (var i = 0; i < typed.length; i++) {
          var el = typed[i];
          if (!el.isConnected) continue;
          var tag = (el.tagName || '').toLowerCase();
          if (tag === 'textarea') {
            if (el.value.trim() && el.value !== el.defaultValue) return true;
          } else if (tag === 'input') {
            var kind = (el.type || 'text').toLowerCase();
            if (['text', 'email', 'url', 'tel', 'number'].indexOf(kind) < 0) continue;
            if (el.value.trim() && el.value !== el.defaultValue) return true;
          } else if (el.isContentEditable) {
            if ((el.textContent || '').trim()) return true;
          }
        }
        return false;
      }

      window.__officeForms = {
        unsaved: unsaved,
        fill: function (user, password) {
          var both = pair();
          if (!both) return false;
          if (both.user && !both.user.value) put(both.user, user);
          put(both.pass, password);
          return true;
        },
        // Whether there is still a sign-in on the page. Asked after a
        // password went out, to tell a sign-in that took from one refused.
        hasPassword: hasPassword
      };

      // What is in the boxes when they are sent. Said every time — a click
      // on "show password" says it too — because the browser only listens
      // once the page has moved on, and keeps the last thing it heard.
      function offer(both) {
        if (!both || !both.pass.value) return;
        window.webkit.messageHandlers.officeForms.postMessage({
          kind: 'submit',
          user: both.user ? both.user.value : '',
          password: both.pass.value
        });
      }

      function offerCurrent() { offer(pair()); }
      document.addEventListener('submit', offerCurrent, true);
      document.addEventListener('keydown', function (e) {
        if (e.key !== 'Enter') return;
        var el = document.activeElement;
        if (!el || (el.tagName || '').toLowerCase() !== 'input') return;
        var both = pair(true);
        if (both && (el === both.pass || el === both.user)) offer(both);
      }, true);
      // Plenty of sign-in buttons aren't in a form and never fire submit.
      var clickTimer = null;
      document.addEventListener('click', function (e) {
        if ((clickTimer || told) && stillEmpty()) return;
        var el = e.target;
        if (!el || !el.closest) return;
        // Most clicks cannot submit a password or reveal a sign-in form.
        // Check the target before reading the page's live input collection.
        var button = el.localName === 'button';
        var action = button ? el : el.closest('button, input[type="submit"], [role="button"], a, [role="link"]');
        if (!action) return;
        var submit = button || action.closest('button, input[type="submit"], [role="button"]');
        if (!submit && (told || clickTimer)) return;
        // A click can change visibility before the next turn. Avoid layout here.
        if (passwordInput(false, true)) {
          if (submit) setTimeout(offerCurrent, 0);
          return;
        }
        if (!told && !clickTimer && action.closest('button, a, [role="button"], [role="link"]')) {
          clickTimer = setTimeout(function () { clickTimer = null; tell(); }, 600);
        }
      }, true);

      var told = false;
      var observing = false;
      // Track the lifetime of an announced login form only while on screen.
      var settling = null;
      var scanTimer = null;
      var observer = new MutationObserver(function () {
        if (!told || scanTimer) return;
        scanTimer = setTimeout(scanMutation, 400);
      });
      function watchSettled() {
        if (observing || !document.documentElement) return;
        observing = true;
        observer.observe(document.documentElement, { childList: true, subtree: true });
      }
      function stopSettled() {
        if (!observing) return;
        observing = false;
        observer.disconnect();
      }
      function announceForm() {
        told = true;
        watchSettled();
        window.webkit.messageHandlers.officeForms.postMessage({ kind: 'form' });
      }
      function tell() {
        if (!told && hasPassword()) announceForm();
      }
      if (document.readyState === 'complete') { tell(); }
      else { window.addEventListener('load', tell); }
      // A form the page builds for itself, a moment after it loads — or the
      // password step of a sign-in that asks for the name first.
      setTimeout(tell, 700);
      setTimeout(tell, 2200);
      function scanMutation() {
        scanTimer = null;
        if (!told) return;
        if (hasPassword()) return;
        told = false;
        stopSettled();
        clearTimeout(settling);
        settling = setTimeout(function () {
          if (hasPassword()) {
            told = true;
            watchSettled();
            return;
          }
          window.webkit.messageHandlers.officeForms.postMessage({ kind: 'settled' });
        }, 400);
      }

      // Whether the caret is somewhere on the page that takes typing.
      //
      // The browser gives Tab to its own row of tabs, which is right until you
      // are filling something in: plenty of fields offer a completion you take
      // with Tab, and stealing the key there would make them unusable.
      function editable(el) {
        if (!el) return false;
        var tag = (el.tagName || '').toLowerCase();
        if (tag === 'textarea') return true;
        if (el.isContentEditable === true) return true;
        if (el.getAttribute && el.getAttribute('role') === 'textbox') return true;
        // A document that types into a frame of its own — Google Docs keeps
        // the caret there. ⌘⇧V is that document's paste, so the frame counts.
        if (tag === 'iframe') {
          try { return editable(el.contentDocument && el.contentDocument.activeElement); }
          catch (e) { return false; }
        }
        if (tag !== 'input') return false;
        var kind = (el.type || 'text').toLowerCase();
        return ['text', 'search', 'email', 'url', 'tel', 'password', 'number',
                'date', 'datetime-local', 'month', 'week', 'time'].indexOf(kind) >= 0;
      }

      // What was last said, so a scroll can keep quiet when nothing moved
      // that anyone is listening for.
      var said = null;
      var trackingRect = false;
      // A box the page says takes a passkey: autocomplete="username webauthn".
      function forPasskeys(el) {
        return !!(el && (el.tagName || '').toLowerCase() === 'input' &&
          /(^|\\s)webauthn(\\s|$)/i.test(el.getAttribute('autocomplete') || ''));
      }
      function caret(scrolled) {
        var el = document.activeElement;
        var isInput = !!(el && (el.tagName || '').toLowerCase() === 'input');
        var both = isInput ? pair(true) : null;
        if (!told && both) announceForm();
        var rect = null;
        var passwords = !!(both && (el === both.user || el === both.pass));
        if (passwords || (isInput && forPasskeys(el))) {
          var r = el.getBoundingClientRect();
          if (r.width > 0 && r.height > 0) rect = { x: r.left, y: r.top, w: r.width, h: r.height };
        }
        var nextTrack = rect !== null;
        if (nextTrack !== trackingRect) {
          trackingRect = nextTrack;
          if (nextTrack) {
            window.addEventListener('scroll', moved, { passive: true, capture: true });
            window.addEventListener('resize', moved, { passive: true });
          } else {
            window.removeEventListener('scroll', moved, true);
            window.removeEventListener('resize', moved);
          }
        }
        var typing = editable(el);
        var now = typing + (rect ? ' ' + passwords + ' ' + rect.x + ' ' + rect.y + ' ' + rect.w + ' ' + rect.h : '');
        // The native side needs a new anchor when a sign-in field regains
        // focus. Ordinary fields only need to report changes in typing state.
        if ((scrolled === true || !rect) && now === said) return;
        said = now;
        window.webkit.messageHandlers.officeForms.postMessage({
          kind: 'focus',
          typing: typing,
          rect: rect,
          passwords: passwords
        });
      }

      // Only attach scroll/resize listeners while a sign-in or passkey popup
      // is actively anchored — zero idle scroll listeners during 120 Hz scrolling.
      var moving = false;
      function moved() {
        if (!trackingRect || moving) return;
        moving = true;
        requestAnimationFrame(function () { moving = false; caret(true); });
      }

      // Going full screen, announced before it happens rather than after.
      //
      // WebKit puts the video in a window of its own and slides ours away
      // behind it. For a frame or two ours is still on screen, and everything
      // this browser draws is white — which is the pale band across the top of
      // the animation. Knowing a moment early is enough to paint it black.
      function immersed() {
        var on = !!(document.fullscreenElement || document.webkitFullscreenElement);
        window.webkit.messageHandlers.officeForms.postMessage({
          kind: 'fullscreen', on: on
        });
      }
      document.addEventListener('fullscreenchange', immersed, true);
      document.addEventListener('webkitfullscreenchange', immersed, true);

      // The asking, caught before the animation starts.
      ['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen']
        .forEach(function (name) {
          var was = Element.prototype[name];
          if (!was) return;
          Element.prototype[name] = function () {
            window.webkit.messageHandlers.officeForms.postMessage({
              kind: 'fullscreen', on: true
            });
            return was.apply(this, arguments);
          };
        });

      var lastActive = null;
      var caretTimer = null;
      function checkCaretSoon() {
        if (caretTimer !== null) return;
        caretTimer = setTimeout(function () { caretTimer = null; caret(); }, 0);
      }
      // A restored document keeps its JavaScript state, but navigation
      // clears the tab's native typing state.
      window.addEventListener('pageshow', function (e) {
        if (e.persisted) { said = null; caret(); }
      });
      document.addEventListener('focusin', caret, true);
      document.addEventListener('focusout', checkCaretSoon, true);
      document.addEventListener('mouseup', function () {
        if (document.activeElement === lastActive && !trackingRect) return;
        lastActive = document.activeElement;
        checkCaretSoon();
      }, true);
      caret();
    })();
    """
}
