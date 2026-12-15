import WebKit

// Frames that belong to another site, set right on the page they sit in.
//
// WebKit, like every browser, paints an opaque backdrop behind a frame
// whose document's colour scheme differs from the frame element's: a dark
// page (color-scheme: dark) holding a document that says nothing about its
// scheme gets a white rectangle behind it. Google's "Sign in with Google"
// card is exactly that — a rounded dark card in a white box on ChatGPT and
// every other dark site. The fix is to give the frame element the scheme of
// what's in it — `color-scheme: light` in WebKit; `normal`, which Chrome takes
// for the same, leaves WebKit's box where it is (tried side by side). Here it's
// made for Google's sign-in frames only: those never declare a dark scheme, so
// matching them can only take the box away, where doing it to every frame
// could put one behind a frame that is dark on purpose.

enum Frames {
    /// At document start there is no head yet. Inserting a style element
    /// makes it the first child of html, ahead of the head that sign-in
    /// pages expect when hydrating the document. Keep the rule off the DOM.
    static let script = """
    (() => {
      if (!('adoptedStyleSheets' in document)) return;
      const sheet = new CSSStyleSheet();
      sheet.replaceSync('iframe[src^="https://accounts.google.com/gsi/"]{color-scheme:light!important;}');
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
    })();
    """

    /// At the start of the main document, in Browse's own isolated world.
    @MainActor static var userScript: WKUserScript {
        WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Web.world)
    }

    /// Isolates unreferenced high-frequency CSS custom properties written on
    /// `<html>` / `<body>` (e.g. `--sy` scroll trackers) as non-inheriting via
    /// `@property` so WebKit skips full-DOM inherited style invalidation on every
    /// scroll frame. Runs strictly in `Web.world` with zero scroll/wheel listeners
    /// and automatically reverts if a later stylesheet references the variable.
    static let rootCustomPropertyGuard = #"""
    (() => {
      if (window.__browseRootVarOpt) return;
      window.__browseRootVarOpt = true;

      const STYLE_ID = '__browse_root_var_opt';
      const lastValues = new Map();
      const bursts = new Map();
      const candidates = new Set();
      const decided = new Set();
      const isolated = new Set();
      const watched = new Set();
      let styleEl = null;
      let sheetMo = null;
      let sheetSig = '';
      let cachedCssText = null;
      let hasUnreadable = false;

      function collectStyleSheets(rootNode, out) {
        if (rootNode.styleSheets) {
          for (let i = 0; i < rootNode.styleSheets.length; i++) out.push(rootNode.styleSheets[i]);
        }
        if (rootNode.adoptedStyleSheets) {
          for (let i = 0; i < rootNode.adoptedStyleSheets.length; i++) out.push(rootNode.adoptedStyleSheets[i]);
        }
      }

      function hasPendingLinkSheets() {
        if (document.readyState === 'complete') return false;
        const links = document.querySelectorAll('link[rel~="stylesheet"]');
        for (let i = 0; i < links.length; i++) {
          if (!links[i].disabled && !links[i].sheet) return true;
        }
        return false;
      }

      function currentSheetSig() {
        return document.styleSheets.length + ':' + (document.adoptedStyleSheets ? document.adoptedStyleSheets.length : 0);
      }

      function appendRules(rules, out) {
        for (let j = 0; j < rules.length; j++) {
          const rule = rules[j];
          out.push(rule.cssText);
          if (rule.styleSheet) {
            try {
              if (!appendRules(rule.styleSheet.cssRules, out)) return false;
            } catch {
              hasUnreadable = true;
              return false;
            }
          }
        }
        return true;
      }

      function scanAllCSS() {
        const sheets = [];
        collectStyleSheets(document, sheets);
        const all = document.getElementsByTagName('*');
        for (let i = 0; i < all.length; i++) {
          const sr = all[i].shadowRoot;
          if (sr) collectStyleSheets(sr, sheets);
        }
        sheetSig = currentSheetSig();
        hasUnreadable = false;
        const parts = [];
        for (let i = 0; i < sheets.length; i++) {
          const sheet = sheets[i];
          if (sheet.ownerNode && sheet.ownerNode.id === STYLE_ID) continue;
          try {
            if (!appendRules(sheet.cssRules, parts)) {
              cachedCssText = null;
              return;
            }
          } catch {
            hasUnreadable = true;
            cachedCssText = null;
            return;
          }
        }
        cachedCssText = parts.join('\n');
      }

      // Several root variables can change together in one frame. Check all
      // candidates against the same sheets and read each inline style once.
      function unreferenced(props, refresh = false) {
        const safe = new Map();
        if (refresh || currentSheetSig() !== sheetSig || cachedCssText === null) scanAllCSS();
        if (hasUnreadable || cachedCssText === null) return safe;
        for (const prop of props) {
          const esc = prop.replace(/[-/\\^$*+?.()|[\]{}]/g, '\\$&');
          const varRe = new RegExp('var\\(\\s*' + esc + '\\s*[,)]');
          if (varRe.test(cachedCssText)) continue;
          const propRe = new RegExp('@property\\s+' + esc + '(?![a-zA-Z0-9_-])');
          if (!propRe.test(cachedCssText)) safe.set(prop, varRe);
        }
        if (!safe.size) return safe;
        const styled = document.querySelectorAll('[style]');
        for (let i = 0; i < styled.length && safe.size; i++) {
          const el = styled[i];
          if (watched.has(el)) continue;
          const txt = el.getAttribute('style');
          if (!txt || !txt.includes('var(')) continue;
          for (const [prop, re] of safe) {
            if (txt.includes(prop) && re.test(txt)) safe.delete(prop);
          }
        }
        return safe;
      }

      // Most pages never need isolation. Until one does, let them change
      // the body and load resources without waking a stylesheet watcher.
      function linkLoaded(e) {
        if (e.target && e.target.tagName === 'LINK') revalidate();
      }

      function watchSheets() {
        if (!sheetMo) {
          sheetMo = new MutationObserver(() => {
            if (currentSheetSig() !== sheetSig) revalidate();
          });
          document.addEventListener('load', linkLoaded, true);
        }
        sheetMo.observe(document.head || document.documentElement, { childList: true });
        if (document.body) sheetMo.observe(document.body, { childList: true });
      }

      function unwatchSheets() {
        if (!sheetMo) return;
        sheetMo.disconnect();
        sheetMo = null;
        document.removeEventListener('load', linkLoaded, true);
      }

      function rebuildStyle() {
        if (isolated.size === 0) {
          unwatchSheets();
          if (styleEl && styleEl.parentNode) styleEl.remove();
          styleEl = null;
          sheetSig = currentSheetSig();
          return;
        }
        try {
          if (!styleEl) {
            styleEl = document.createElement('style');
            styleEl.id = STYLE_ID;
          }
          let css = '';
          for (const p of isolated) {
            css += '@property ' + p + '{syntax:"*";inherits:false;}\n';
          }
          styleEl.textContent = css;
          if (!styleEl.parentNode) {
            (document.head || document.documentElement).appendChild(styleEl);
          }
          sheetSig = currentSheetSig();
          if (!sheetMo) watchSheets();
        } catch {
          isolated.clear();
          unwatchSheets();
          if (styleEl && styleEl.parentNode) styleEl.remove();
          styleEl = null;
        }
      }

      function inspectTarget(el) {
        if (!el || !el.style) return;
        const st = el.style;
        const prefix = el === document.body ? 'b:' : 'h:';
        const now = performance.now();
        for (let i = 0; i < st.length; i++) {
          const name = st[i];
          if (!name || !name.startsWith('--') || decided.has(name)) continue;
          const key = prefix + name;
          const val = st.getPropertyValue(name);
          const prev = lastValues.get(key);
          if (prev === undefined) {
            lastValues.set(key, val);
            continue;
          }
          if (prev !== val) {
            lastValues.set(key, val);
            let b = bursts.get(key);
            if (!b || (now - b.since) > 500) {
              b = { count: 1, since: now };
              bursts.set(key, b);
              continue;
            }
            b.count++;
            if (b.count >= 2) candidates.add(name);
          }
        }
      }

      function revalidate() {
        if (isolated.size === 0) return;
        const safe = hasPendingLinkSheets() ? new Map() : unreferenced(isolated, true);
        let changed = false;
        for (const p of isolated) {
          if (!safe.has(p)) {
            isolated.delete(p);
            changed = true;
          }
        }
        if (changed) rebuildStyle();
      }

      function attach() {
        const root = document.documentElement;
        if (!root) return;
        const mo = new MutationObserver((records) => {
          // Each record sees the final inline style. Only html and body
          // are observed, so at most two distinct targets need inspection.
          let first;
          candidates.clear();
          for (let i = 0; i < records.length; i++) {
            const target = records[i].target;
            if (target === first) continue;
            inspectTarget(target);
            if (first) break;
            first = target;
          }
          if (!candidates.size || hasPendingLinkSheets()) return;
          for (const name of candidates) decided.add(name);
          const safe = unreferenced(candidates);
          if (!safe.size) return;
          for (const name of safe.keys()) isolated.add(name);
          rebuildStyle();
        });
        function watch(el) {
          if (!el || watched.has(el)) return;
          watched.add(el);
          inspectTarget(el);
          mo.observe(el, { attributes: true, attributeFilter: ['style'] });
        }
        watch(root);
        if (document.body) {
          watch(document.body);
        } else {
          document.addEventListener('DOMContentLoaded', () => {
            watch(document.body);
            // Isolation can start before the parser creates head or body.
            if (sheetMo) watchSheets();
          }, { once: true });
        }
        window.addEventListener('load', revalidate, { once: true });
      }

      if (document.documentElement) attach();
      else document.addEventListener('DOMContentLoaded', attach, { once: true });
    })();
    """#
}
