import Foundation

/// The app's own scripts. They run in a separate world: pages can neither see nor change them.
enum PageScript {
    static let handler = "tap"

    /// Reports what lies under the finger at every touch and click, before the page's own handlers run.
    static let tapWatch = """
    (() => {
      let veil = null;
      const shows = el => {                       // anything to see in this element?
        for (let e = el; e; e = e.parentElement)
          if (parseFloat(getComputedStyle(e).opacity) < 0.1) return false;
        const s = getComputedStyle(el);
        if (s.visibility === 'hidden') return false;
        if (s.backgroundImage !== 'none') return true;
        const c = s.backgroundColor.match(/[\\d.]+/g) || [];
        if (c.length === 3 || (c.length === 4 && +c[3] > 0.1)) return true;
        if ((el.innerText || '').trim()) return true;
        return /^(IMG|SVG|VIDEO|CANVAS|INPUT|TEXTAREA|SELECT|AUDIO|IFRAME|EMBED|OBJECT)$/i.test(el.tagName)
          || !!el.querySelector('img,svg,video,canvas,input,textarea,select,iframe');
      };
      const pressable = 'a[href],button,input,select,textarea,label,summary,video,audio,[role=button],[role=link],[role=tab],[role=menuitem],[onclick]';
      const look = (el, x, y) => {
        const link = el.closest('a[href]'), body = document.body, root = document.documentElement;
        const top = link || el;
        if (top !== body && top !== root && !shows(top)) {
          const r = top.getBoundingClientRect(), s = getComputedStyle(top);
          const large = r.width * r.height >= innerWidth * innerHeight * 0.5;
          const under = document.elementsFromPoint(x, y).filter(e => !top.contains(e) && !e.contains(top));
          const covers = under.some(e => e.closest(pressable) || e.tagName === 'IFRAME');
          if (s.position === 'fixed' || large || covers) { veil = top; return 'veil'; }
        }
        if (link) return 'link';
        if (el.closest(pressable) || getComputedStyle(el).cursor === 'pointer') return 'control';
        return 'plain';
      };
      const tell = e => {
        const p = e.touches ? e.touches[0] : e, el = e.composedPath()[0];
        if (!e.isTrusted || !p || !(el instanceof Element)) return;
        let kind = 'plain';
        try { kind = look(el, p.clientX, p.clientY); } catch {}
        webkit.messageHandlers.tap.postMessage(kind);
      };
      addEventListener('touchstart', tell, { capture: true, passive: true });
      addEventListener('click', tell, { capture: true });
      // Called after a veil's move was stopped, so that the next press reaches the page.
      globalThis.__kamiLift = () => { if (veil) { veil.style.setProperty('display', 'none', 'important'); veil = null; } };
    })();
    """

    static let lift = "globalThis.__kamiLift && globalThis.__kamiLift()"

    /// What a bookmark keeps besides the title.
    static let details = """
    (() => {
      const meta = n => (document.querySelector(`meta[name="${n}"],meta[property="${n}"]`) || {}).content || '';
      const icon = document.querySelector('link[rel~="apple-touch-icon"]') || document.querySelector('link[rel="apple-touch-icon-precomposed"]');
      const small = [...document.querySelectorAll('link[rel~="icon"]')].filter(l => !/svg/i.test(l.type + l.href)).pop();
      return { summary: (meta('description') || meta('og:description')).slice(0, 300), icon: icon ? icon.href : '', small: small ? small.href : '' };
    })()
    """

    static let selection = """
    (() => {
      const e = document.activeElement;
      if (e && typeof e.selectionStart === 'number' && e.selectionEnd > e.selectionStart) return e.value.slice(e.selectionStart, e.selectionEnd);
      return String(getSelection());
    })()
    """

    private static func json<T: Encodable>(_ value: T) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    static func list(_ words: [String]) -> String { json(words) }

    /// Takes parts of pages away with a style sheet of its own, so a page's rules about scripts do not matter.
    static func hide(_ selectors: [String: [String]]) -> String {
        """
        (() => {
          const all = \(json(selectors)), mine = all[location.hostname.toLowerCase()] || [];
          const sheet = globalThis.__kamiHide || (globalThis.__kamiHide = new CSSStyleSheet());
          while (sheet.cssRules.length) sheet.deleteRule(0);
          for (const s of mine) try { sheet.insertRule(s + '{display:none!important}'); } catch {}
          const put = () => { if (!document.adoptedStyleSheets.includes(sheet)) document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]; };
          if (mine.length) { put(); addEventListener('DOMContentLoaded', put); addEventListener('load', put); }
        })();
        """
    }

    /// Parts of a page that open when their heading is pressed, such as the sections of Wikipedia. What is in them is
    /// there all along and only hidden. Found by how they are built, so it works before and after the page's own scripts.
    /// `openAll` and `back`: open while a page is saved, so that their pictures come. `tap`, `reveal`: in a kept page,
    /// whose own scripts are off; the taps come from the app.
    static let folds = """
    globalThis.__kamiFolds = globalThis.__kamiFolds || (() => {
      const changed = new WeakMap(), names = ['hidden', 'style', 'class', 'open', 'aria-expanded'];
      let opened = [];
      const flat = e => { const r = e.getClientRects(); return r.length > 0 && e.offsetHeight <= 1 && e.scrollHeight > e.offsetHeight + 4; };
      const isOpen = ({ b, kind }) => kind === 'details' ? b.open : kind === 'table' ? !b.classList.contains('mw-collapsed')
        : !b.hasAttribute('hidden') && getComputedStyle(b).display !== 'none' && !flat(b);
      const pairs = () => {
        const found = [], known = new Set();
        const add = (c, b, kind) => { if (c && b && c !== b && !b.contains(c) && !known.has(b)) { known.add(b); found.push({ c, b, kind }); } };
        const row = c => c.closest('.section-heading,.collapsible-heading') || c;
        for (const b of document.querySelectorAll('details')) { const c = b.querySelector('summary'); if (c && !known.has(b)) { known.add(b); found.push({ c, b, kind: 'details' }); } }
        for (const b of document.querySelectorAll('.mw-collapsible')) { const c = b.querySelector('.mw-collapsible-toggle'); if (c && !known.has(b)) { known.add(b); found.push({ c, b, kind: 'table' }); } }
        for (const b of document.querySelectorAll('.collapsible-block')) { const c = b.previousElementSibling; if (c && c.matches('.section-heading,.collapsible-heading')) add(c, b); }
        for (const c of document.querySelectorAll('[aria-expanded]')) {
          if (c.localName === 'summary') continue;
          const ids = (c.getAttribute('aria-controls') || '').split(/\\s+/).filter(Boolean).map(i => document.getElementById(i)).filter(Boolean);
          if (ids.length) { for (const b of ids) add(row(c), b); continue; }
          const b = c.nextElementSibling || (c.parentElement && c.parentElement.children.length === 1 ? c.parentElement.nextElementSibling : null);
          if (b && (b.textContent.trim() || b.querySelector('img')) && (c.getAttribute('aria-expanded') === 'true' || !isOpen({ b }))) add(row(c), b);
        }
        for (const b of document.querySelectorAll('[hidden=until-found]')) add(b.previousElementSibling, b);
        return found;
      };
      const undo = b => {
        for (const [e, values] of (changed.get(b) || []).reverse()) names.forEach((n, i) => { if (values[i] === null) e.removeAttribute(n); else e.setAttribute(n, values[i]); });
        changed.delete(b);
      };
      /// `live`: for good, with what the heading shows of it.
      const set = (pair, on, live) => {
        const { c, b, kind } = pair;
        if (changed.has(b)) { undo(b); if (isOpen(pair) === on) return; }
        const log = [], touch = e => { log.push([e, names.map(n => e.getAttribute(n))]); return e.style; };
        changed.set(b, log);
        touch(b);
        if (kind === 'details') { b.open = on; return; }
        const own = { TR: 'table-row', TBODY: 'table-row-group', TABLE: 'table', LI: 'list-item', SPAN: 'inline' }[b.tagName] || 'block';
        if (kind === 'table') {
          b.classList.toggle('mw-collapsed', !on);
          const rows = b.tagName === 'TABLE' ? [...b.rows].filter(r => r.closest('table') === b && !r.contains(c)) : [...b.querySelectorAll('.mw-collapsible-content')].filter(e => e.closest('.mw-collapsible') === b);
          for (const r of rows) touch(r).setProperty('display', on ? (r.tagName === 'TR' ? 'table-row' : 'block') : 'none', 'important');
        } else if (on) {
          b.removeAttribute('hidden');
          if (b.matches('.collapsible-block')) b.classList.add('open-block');
          if (getComputedStyle(b).display === 'none') b.style.setProperty('display', own, 'important');
          if (flat(b)) for (const [n, v] of [['height', 'auto'], ['max-height', 'none'], ['overflow', 'visible']]) b.style.setProperty(n, v, 'important');
          const s = getComputedStyle(b);
          if (s.visibility === 'hidden') b.style.setProperty('visibility', 'visible', 'important');
          if (s.opacity === '0') b.style.setProperty('opacity', '1', 'important');
        } else b.style.setProperty('display', 'none', 'important');
        if (!live) return;
        for (const e of [c, ...c.querySelectorAll('[aria-expanded]')]) if (e.hasAttribute('aria-expanded')) { touch(e); e.setAttribute('aria-expanded', on); }
        if (c.matches('.section-heading,.collapsible-heading')) { touch(c); c.classList.toggle('open-block', on); }
        const sign = c.querySelector('.indicator');
        if (sign) touch(sign).setProperty('transform', on ? 'rotate(180deg)' : 'none', 'important');
      };
      /// By their words, so that they are found again in the same page opened a second time.
      const named = () => {
        const count = {};
        return pairs().map(p => { const t = p.c.textContent.trim().replace(/\\s+/g, ' ').slice(0, 60); count[t] = (count[t] || 0) + 1; return [t + '#' + count[t], p]; });
      };
      const menu = 'nav,header,dialog,[role=navigation],[role=menu],[role=menubar],[role=dialog],[role=listbox],[role=tablist]';
      return {
        open() { return named().filter(([, p]) => isOpen(p)).map(([n]) => n); },
        openAll() {
          // Again for those that lie in others.
          for (let round = 0; round < 3; round++) {
            const shut = pairs().filter(p => !isOpen(p) && !changed.has(p.b) && !p.c.closest(menu) && !p.b.closest(menu) && !['true', 'menu', 'listbox', 'dialog'].includes(p.c.getAttribute('aria-haspopup'))
              && !['fixed', 'absolute'].includes(getComputedStyle(p.b).position));
            if (!shut.length) break;
            for (const p of shut) { set(p, true, false); opened.push(p.b); }
          }
          return opened.length;
        },
        /// As they were, but with those open that the person had open.
        back(open) {
          for (const b of opened.reverse()) undo(b);
          opened = [];
          const want = new Set(open);
          if (want.size) for (const [n, p] of named()) if (want.has(n) && !isOpen(p)) set(p, true, true);
          return 0;
        },
        /// Both in parts of the width of the view.
        tap(x, y) {
          const e = document.elementFromPoint(x * visualViewport.width + visualViewport.offsetLeft, y * visualViewport.width + visualViewport.offsetTop);
          if (!e || e.closest('summary,input,select,textarea,label')) return false;
          const link = e.closest('a[href]'), button = e.closest('button');
          const at = pairs().filter(p => p.kind !== 'details' && p.c.contains(e)).sort((a, b) => a.c.contains(b.c) ? 1 : -1)[0];
          if (!at) return false;
          if (link && !(/^(#|javascript:)/.test(link.getAttribute('href')) && link.contains(at.c))) return false;
          if (button && !button.contains(at.c) && !button.hasAttribute('aria-expanded')) return false;
          set(at, !isOpen(at), true);
          return true;
        },
        /// Opens what a place on the page lies in, and goes there.
        reveal(id) {
          let e = document.getElementById(id);
          if (!e) try { e = document.getElementById(decodeURIComponent(id)); } catch {}
          if (!e) return false;
          const shut = pairs().filter(p => p.b.contains(e) && !isOpen(p));
          for (const p of shut) set(p, true, true);
          if (shut.length) e.scrollIntoView();
          return shut.length > 0;
        },
      };
    })(); 0
    """

    /// The links of a kept page. Works without the page's own scripts; taps are not listened to here.
    /// `show` marks those that are kept, and, while choosing, those that can be and those that are chosen.
    static let links = """
    globalThis.__kamiLinks = globalThis.__kamiLinks || (() => {
      const plain = u => u.split('#')[0], sheet = new CSSStyleSheet();
      const all = () => [...document.querySelectorAll('a[href]')].filter(a => typeof a.href === 'string' && /^https?:/.test(a.href) && plain(a.href) !== plain(document.URL));
      const words = a => (a.innerText || (a.querySelector('img[alt]') || {}).alt || a.title || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
      const name = 'data-kami-link';
      for (const rule of [
        `a[${name}=kept]::after{content:"✓";content:"✓" / "";display:inline-block;width:16px;height:16px;margin-left:4px;border-radius:8px;background:#2e7d4f;color:#fff;font:700 11px/16px -apple-system,sans-serif;text-align:center;text-indent:0;letter-spacing:0;vertical-align:middle}`,
        `a[${name}=open]{outline:2px dashed rgba(207,61,34,.55)!important;outline-offset:2px!important}`,
        `a[${name}=chosen]{outline:3px solid rgb(207,61,34)!important;outline-offset:2px!important;background-color:rgba(207,61,34,.18)!important}`,
      ]) sheet.insertRule(rule);
      return {
        show(kept, chosen, choosing) {
          if (!document.adoptedStyleSheets.includes(sheet)) document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
          const have = new Set(kept), want = new Set(chosen);
          for (const a of all()) {
            const u = plain(a.href), is = have.has(u) ? 'kept' : !choosing ? null : want.has(u) ? 'chosen' : 'open';
            if (is) a.setAttribute(name, is); else a.removeAttribute(name);
          }
        },
        /// Each address once, with its words. `seen`: only those on the screen.
        list(seen) {
          const found = new Map();
          for (const a of all()) {
            const r = [...a.getClientRects()].filter(r => r.width > 1 && r.height > 1);
            if (!r.length || (seen && !r.some(r => r.bottom > 0 && r.top < innerHeight))) continue;
            const u = plain(a.href), t = words(a);
            if (!found.get(u)) found.set(u, t);
          }
          return [...found].map(([url, title]) => ({ url, title }));
        },
      };
    })(); 0
    """
    static func showLinks(kept: [String], chosen: [String], choosing: Bool) -> String {
        "__kamiLinks.show(\(json(kept)), \(json(chosen)), \(choosing))"
    }

    /// Each script stands alone: a mistake in one leaves the others working.
    static func own(_ script: OwnScript) -> String {
        """
        ((site, host) => {
          if (site !== '*' && host !== site && !host.endsWith('.' + site)) return;
        \(script.code)
        })(\(json(script.site)), location.hostname.toLowerCase());
        """
    }

    /// Choosing a part to take away. A clear sheet lies over the page, so that frames can be chosen too and
    /// nothing on the page reacts.
    static let pick = """
    (() => {
      if (globalThis.__kamiPick) globalThis.__kamiPick.stop();
      const root = document.documentElement, make = css => { const d = document.createElement('div'); for (const k in css) d.style.setProperty(k, css[k], 'important'); root.append(d); return d; };
      const sheet = make({ position: 'fixed', inset: '0', 'z-index': '2147483646', background: 'transparent', display: 'block' });
      const frame = make({ position: 'fixed', 'z-index': '2147483647', 'pointer-events': 'none', display: 'none', background: 'rgba(207,61,34,.25)', border: '2px solid rgb(207,61,34)', 'box-sizing': 'border-box' });
      let path = [], at = 0;
      const draw = () => {
        const e = path[at];
        if (!e) return frame.style.setProperty('display', 'none', 'important');
        const r = e.getBoundingClientRect();
        for (const [k, v] of Object.entries({ display: 'block', left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' })) frame.style.setProperty(k, v, 'important');
      };
      const one = (parent, s) => { try { return parent.querySelectorAll(s).length === 1; } catch { return false; } };
      const name = el => {
        const parts = [];
        for (let e = el; e && e !== document.body && e !== root; e = e.parentElement) {
          if (e.id && !/\\d{3,}/.test(e.id) && one(document, '#' + CSS.escape(e.id))) return ['#' + CSS.escape(e.id), ...parts].join(' > ');
          let s = CSS.escape(e.localName) + [...e.classList].filter(c => !/\\d{3,}/.test(c)).slice(0, 3).map(c => '.' + CSS.escape(c)).join('');
          const all = [...e.parentElement.children];
          if (all.filter(x => x.matches(s)).length > 1) s += `:nth-child(${all.indexOf(e) + 1})`;
          parts.unshift(s);
          if (parts.length > 1 && one(document, parts.join(' > '))) return parts.join(' > ');
        }
        return ['body', ...parts].join(' > ');
      };
      const choose = e => {
        e.preventDefault(); e.stopImmediatePropagation();
        const el = document.elementsFromPoint(e.clientX, e.clientY).find(x => x !== sheet && x !== frame && x !== root && x !== document.body);
        path = []; at = 0;
        for (let p = el; p && p !== document.body && p !== root; p = p.parentElement) path.push(p);
        draw();
      };
      sheet.addEventListener('click', choose, true);
      addEventListener('scroll', draw, { capture: true, passive: true });
      globalThis.__kamiPick = {
        wider() {
          const now = path[at] && path[at].getBoundingClientRect();
          while (at + 1 < path.length) { at++; const r = path[at].getBoundingClientRect(); if (Math.abs(r.width - now.width) + Math.abs(r.height - now.height) > 2) break; }
          draw();
        },
        narrower() { if (at > 0) at--; draw(); },
        chosen() { const e = path[at]; return e ? { selector: name(e), words: (e.innerText || e.alt || e.localName).trim().replace(/\\s+/g, ' ').slice(0, 60) } : null; },
        stop() { sheet.remove(); frame.remove(); removeEventListener('scroll', draw, { capture: true }); globalThis.__kamiPick = null; },
      };
    })();
    """

    /// Follows the pictures of a page: which are still on their way, and which are only stand-ins for one that a script
    /// of the page puts in later. `fill` puts it in where that script does not.
    static let pictures = """
    globalThis.__kamiPictures = (() => {
      const names = ['data-src', 'data-original', 'data-lazy-src', 'data-lazy', 'data-original-src', 'data-actualsrc', 'data-hi-res-src', 'data-image', 'data-img', 'data-echo', 'data-url'];
      const sets = ['data-srcset', 'data-lazy-srcset', 'data-original-set'], backs = ['data-bg', 'data-background-image', 'data-background', 'data-bg-src'];
      const like = v => { v = (v || '').trim(); return v && v.length < 4000 && !/^(data|blob|javascript):|[\\s{}<>]/i.test(v) && (/^(https?:)?\\/\\/|^\\.{0,2}\\//i.test(v) || /\\.(jpe?g|png|webp|gif|avif|svg|bmp)([?#]|$)/i.test(v)) ? v : null; };
      const full = v => { try { return v && new URL(v, document.baseURI).href; } catch { return null; } };
      const last = v => like((v || '').trim().split(/,\\s+/).pop().trim().split(/\\s+/)[0]);
      const wish = i => {
        for (const n of names) { const v = like(i.getAttribute(n)); if (v) return full(v); }
        for (const n of sets) { const v = last(i.getAttribute(n)); if (v) return full(v); }
        const p = i.parentElement;
        if (p && p.localName === 'picture') for (const s of p.querySelectorAll('source')) for (const n of sets) { const v = last(s.getAttribute(n)); if (v) return full(v); }
        const no = i.nextElementSibling, m = no && no.localName === 'noscript' && no.textContent.match(/<img[^>]*?\\ssrc=["']([^"']+)/i);
        return m ? full(like(m[1].replace(/&amp;/g, '&'))) : null;
      };
      const standIn = i => {
        const u = i.currentSrc || i.src;
        if (u && !u.startsWith('data:') && !(i.complete && i.naturalWidth <= 64)) return null;
        const w = wish(i);
        return w && w !== u ? w : null;
      };
      const late = i => ((i.currentSrc || i.src) && !i.complete) || standIn(i);
      const near = e => { const r = e.getBoundingClientRect(); return r.bottom > -20 && r.top < innerHeight + 20; };
      const shown = where => [...document.images].filter(i => i.getClientRects().length && (!where || near(i)));
      const filled = new WeakSet();
      return {
        filled,
        /// How many of those on the screen are not there yet.
        here() {
          for (const i of document.querySelectorAll('img[loading=lazy],iframe[loading=lazy]')) i.loading = 'eager';
          return shown(true).filter(late).length;
        },
        left() { return shown(false).filter(late).length; },
        /// Changes when the page has grown or has more pictures.
        sign() { return document.images.length * 1000000 + Math.min(999999, document.documentElement.scrollHeight); },
        fill(where) {
          let count = 0;
          for (const i of shown(where)) {
            const w = standIn(i);
            if (!w || filled.has(i)) continue;
            filled.add(i); count++;
            if (i.parentElement && i.parentElement.localName === 'picture') for (const s of i.parentElement.querySelectorAll('source')) s.remove();
            i.removeAttribute('srcset'); i.removeAttribute('sizes');
            i.src = w;
            // Many stay unseen until the script of the page says so.
            if (getComputedStyle(i).opacity === '0') i.style.setProperty('opacity', '1', 'important');
          }
          for (const n of backs) for (const e of document.querySelectorAll('[' + n + ']')) {
            const v = full(like(e.getAttribute(n).replace(/^url\\(["']?|["']?\\)$/g, '')));
            if (v && (!where || near(e)) && getComputedStyle(e).backgroundImage === 'none') { e.style.backgroundImage = `url("${v}")`; count++; }
          }
          return count;
        },
      };
    })(); 0
    """

    /// Makes the page stand on its own before it is kept: one address for each picture, whatever chose it.
    /// Gives back the addresses of everything it shows, and of the pictures that would be missed.
    static let settlePictures = """
    const all = new Set(), seen = new Set();
    const whole = u => { try { const x = new URL(u, document.baseURI); x.hash = ''; return /^https?:$/.test(x.protocol) ? x.href : null; } catch { return null; } };
    const add = u => { const a = u && whole(u); if (a) all.add(a); return a; };
    for (const n of document.querySelectorAll('noscript')) n.remove();
    for (const i of [...document.images]) {
      let u = i.currentSrc || i.src;
      if (!u) continue;
      const shows = i.getClientRects().length > 0 && (i.naturalWidth > 1 || !i.complete || (globalThis.__kamiPictures && __kamiPictures.filled.has(i)));
      if (u.startsWith('blob:')) try {
        const b = await (await fetch(u)).blob();
        if (b.size < 8e6) u = await new Promise((done, no) => { const r = new FileReader(); r.onload = () => done(r.result); r.onerror = no; r.readAsDataURL(b); });
      } catch {}
      if (i.srcset || (i.parentElement && i.parentElement.localName === 'picture')) {
        // Without the choices the picture would show in its raw size.
        if (i.naturalWidth && !i.hasAttribute('width') && !i.hasAttribute('height')) { const w = i.naturalWidth, h = i.naturalHeight; i.width = w; i.height = h; }
        i.src = u;
        i.removeAttribute('srcset'); i.removeAttribute('sizes');
        if (i.parentElement && i.parentElement.localName === 'picture') for (const s of i.parentElement.querySelectorAll('source')) s.remove();
      } else if (i.src !== u) i.src = u;
      i.removeAttribute('crossorigin'); i.removeAttribute('loading');
      const a = add(u);
      if (a && shows) seen.add(a);
    }
    const inside = v => { for (const m of (v || '').matchAll(/url\\("([^"]+)"\\)/g)) add(m[1]); };
    let count = 0;
    for (const e of document.querySelectorAll('body, body *')) {
      if (++count > 6000) break;
      for (const p of [null, '::before', '::after']) {
        const s = getComputedStyle(e, p);
        if (p && s.content === 'none') continue;
        inside(s.backgroundImage); inside(s.listStyleImage); inside(s.webkitMaskImage);
      }
    }
    for (const v of document.querySelectorAll('video[poster]')) add(v.poster);
    for (const v of document.querySelectorAll('svg image')) add(v.href && v.href.baseVal);
    for (const v of document.querySelectorAll('link[rel~=stylesheet]')) add(v.href);
    return { all: [...all], seen: [...seen] };
    """

    /// Takes away the bars that stay while a page scrolls: menus, "open the app", questions about cookies.
    /// `first`: at the top of the page, before anything is measured. Afterwards only those that come up on the way.
    static func holdBars(first: Bool) -> String { """
    (() => {
      const held = globalThis.__kamiHeld = globalThis.__kamiHeld || [], first = \(first);
      const set = (e, name, value) => { held.push([e, name, e.style.getPropertyValue(name), e.style.getPropertyPriority(name)]); e.style.setProperty(name, value, 'important'); };
      const wide = innerWidth, tall = innerHeight, words = document.body.innerText.length;
      for (const e of document.querySelectorAll('body *')) {
        const s = getComputedStyle(e);
        if (s.display === 'none' || (s.position !== 'fixed' && s.position !== 'sticky')) continue;
        const r = e.getBoundingClientRect();
        if (s.position === 'fixed') {
          if (r.width > wide * 0.6 && r.height > tall * 0.6) {
            // Some sites have the whole page in such a part, others the picture behind it.
            const top = document.elementFromPoint(wide / 2, tall / 2);
            if (e.innerText.length > words / 2 || !top || !e.contains(top)) continue;
          }
          set(e, 'display', 'none');
        } else {
          // The menu at the top goes. Headings that only stop there for a while stay, once, where they belong.
          const menu = first && r.width > wide * 0.8 && r.height < tall * 0.35 && !e.closest('table') && (r.top + scrollY < 160 || (s.bottom !== 'auto' && s.top === 'auto'));
          if (menu) set(e, 'display', 'none'); else set(e, 'position', 'static');
        }
      }
    })();
    """ }
    static let releaseBars = """
    (() => { for (const [e, name, v, p] of (globalThis.__kamiHeld || []).reverse()) e.style.setProperty(name, v, p); globalThis.__kamiHeld = null; })();
    """

    /// Text and links of a page, for the search inside a site. `read` takes a document, `parse` the bytes of one:
    /// a parsed document runs nothing and loads nothing.
    static let read = #"""
    globalThis.__kamiRead ||= (() => {
      const none = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'SVG', 'TEXTAREA', 'SELECT', 'IFRAME', 'OBJECT', 'HEAD', 'MATH', 'CANVAS', 'VIDEO', 'AUDIO']);
      const inline = new Set(['A', 'ABBR', 'B', 'BDI', 'BDO', 'CITE', 'CODE', 'DATA', 'DEL', 'DFN', 'EM', 'FONT', 'I', 'INS', 'KBD', 'LABEL', 'MARK', 'Q', 'RB', 'RUBY',
        'S', 'SAMP', 'SMALL', 'SPAN', 'STRONG', 'SUB', 'SUP', 'TIME', 'TT', 'U', 'VAR', 'WBR', 'IMG', 'PICTURE']);
      const read = (doc, address) => {
        const lines = [];
        let line = '', size = 0;
        const end = () => {
          const text = line.replace(/\s+/g, ' ').trim();
          if (text) { lines.push(text); size += text.length; }
          line = '';
        };
        const walk = node => {
          for (let n = node.firstChild; n && size < 400000; n = n.nextSibling) {
            if (n.nodeType === 3) { line += n.data; continue; }
            if (n.nodeType !== 1) continue;
            const tag = n.tagName.toUpperCase();
            if (none.has(tag) || tag === 'RT' || tag === 'RP') continue;
            const block = !inline.has(tag);
            if (block) end();
            walk(n);
            if (block) end();
          }
        };
        if (doc.body) walk(doc.body);
        end();
        let base = address;
        try { base = new URL(doc.querySelector('base[href]')?.getAttribute('href') || '', address).href; } catch {}
        const links = [];
        for (const a of doc.querySelectorAll('a[href], area[href]')) {
          if (links.length >= 3000) break;
          if (a.hasAttribute('download') && !/\.pdf/i.test(a.getAttribute('href'))) continue;
          try {
            const url = new URL(a.getAttribute('href'), base);
            if (!/^https?:$/.test(url.protocol)) continue;
            url.hash = '';
            links.push([url.href, (a.textContent || a.getAttribute('aria-label') || '').replace(/\s+/g, ' ').trim().slice(0, 200), /nofollow/i.test(a.rel || '') ? '1' : '']);
          } catch {}
        }
        return { title: (doc.querySelector('title')?.textContent || '').replace(/\s+/g, ' ').trim(), lines, links, size, scripts: doc.querySelectorAll('script').length };
      };
      const parse = (base64, charset, address) => {
        const raw = atob(base64), bytes = new Uint8Array(raw.length);
        for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
        const mark = bytes[0] === 0xEF && bytes[1] === 0xBB ? 'utf-8' : bytes[0] === 0xFE && bytes[1] === 0xFF ? 'utf-16be' : bytes[0] === 0xFF && bytes[1] === 0xFE ? 'utf-16le' : '';
        const told = /<meta[^>]+charset\s*=\s*["']?\s*([\w-]+)/i.exec(raw.slice(0, 4096))?.[1] || /<\?xml[^>]+encoding\s*=\s*["']([\w-]+)/i.exec(raw.slice(0, 200))?.[1];
        let decoder;
        for (const name of [mark, charset, told, 'utf-8']) {
          if (!name) continue;
          try { decoder = new TextDecoder(name); break; } catch {}
        }
        return read(new DOMParser().parseFromString(decoder.decode(bytes), 'text/html'), address);
      };
      return { read, parse };
    })();
    """#

    /// Colours the words on a page and goes to the line that the search showed. Waits for text that comes late.
    static func show(_ words: [String], line: String) -> String { """
    (() => {
      const words = \(json(words)), wanted = \(json(line));

    """ + #"""
      const plain = s => s.normalize('NFKC').toLowerCase();
      const token = globalThis.__kamiShow = {};
      let touched = false;
      for (const kind of ['touchstart', 'wheel']) addEventListener(kind, () => { touched = true; }, { once: true, passive: true });
      const look = () => {
        // The text without its spaces, and where each letter stands.
        let text = '';
        const at = [], gap = [];
        let space = false;
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT,
          n => /^(SCRIPT|STYLE|NOSCRIPT|TEXTAREA|RT|RP)$/.test(n.parentElement?.tagName || '') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT);
        for (let n; (n = walker.nextNode());) {
          for (let i = 0; i < n.data.length; i++) {
            if (/\s/.test(n.data[i])) { space = true; continue; }
            for (const c of plain(n.data[i])) for (let k = 0; k < c.length; k++) { text += c[k]; at.push([n, i]); gap.push(space); space = false; }
          }
        }
        const range = (from, length) => {
          const r = document.createRange();
          r.setStart(...at[from]);
          r.setEnd(at[from + length - 1][0], at[from + length - 1][1] + 1);
          return r;
        };
        const found = [];
        for (const word of words) {
          for (let i = text.indexOf(word); i >= 0 && found.length < 2000; i = text.indexOf(word, i + word.length)) {
            // Letters of two words are not one word.
            let whole = true;
            for (let k = i + 1; k < i + word.length; k++) if (gap[k]) { whole = false; break; }
            if (whole) found.push({ at: i, range: range(i, word.length) });
          }
        }
        if (!found.length) return false;
        found.sort((a, b) => a.at - b.at);
        if (globalThis.Highlight && CSS.highlights) {
          CSS.highlights.set('kami-found', new Highlight(...found.map(f => f.range)));
          if (!document.getElementById('kami-found')) {
            const style = document.createElement('style');
            style.id = 'kami-found';
            style.textContent = '::highlight(kami-found) { background-color: #ffd84d; color: #000; }';
            document.documentElement.append(style);
          }
        }
        const part = plain(wanted.replace(/^…|…$/g, '')).replace(/\s/g, ''), from = part ? text.indexOf(part) : -1;
        const goal = (from >= 0 && found.find(f => f.at >= from && f.at < from + part.length)) || found[0];
        for (let e = goal.range.startContainer.parentElement; e; e = e.parentElement) {
          if (e.tagName === 'DETAILS') e.open = true;
          if (e.getAttribute('hidden') === 'until-found') { e.dispatchEvent(new Event('beforematch', { bubbles: true })); e.removeAttribute('hidden'); }
        }
        const go = () => {
          if (touched || globalThis.__kamiShow !== token) return;
          let box = goal.range.getBoundingClientRect();
          if (!box.height) box = found.map(f => f.range.getBoundingClientRect()).find(b => b.height) || box;
          if (box.height && (box.top < 60 || box.bottom > innerHeight - 60)) scrollBy({ top: box.top - innerHeight / 3, behavior: 'instant' });
        };
        go();
        // Pictures that come in push the place away.
        for (const wait of [400, 1200, 2500]) setTimeout(go, wait);
        return true;
      };
      let tries = 0;
      const again = () => { if (globalThis.__kamiShow === token && document.body && !look() && ++tries < 12) setTimeout(again, 500); };
      again();
    })();
    """# }

    /// The words of a page, piece by piece, for the translation.
    static let words = """
    (() => {
      const skip = 'script,style,noscript,textarea,code,pre,svg,[translate=no],.notranslate';
      const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      const nodes = [];
      while (walk.nextNode() && nodes.length < 4000) {
        const n = walk.currentNode, t = n.data.trim();
        if (t.length < 2 || !/\\p{L}/u.test(t) || !n.parentElement || n.parentElement.closest(skip)) continue;
        nodes.push([n, n.data]);
      }
      globalThis.__kamiWords = nodes;
      return { lang: document.documentElement.lang || '', words: nodes.map(n => n[1].trim()) };
    })()
    """
    /// Arguments: at, words.
    static let putWords = """
    const nodes = globalThis.__kamiWords || [];
    words.forEach((w, i) => { const n = nodes[at + i]; if (n) n[0].data = n[1].replace(/^(\\s*)[\\s\\S]*?(\\s*)$/, (_, a, b) => a + w + b); });
    """
    static let originalWords = "(() => { for (const [n, t] of globalThis.__kamiWords || []) n.data = t; globalThis.__kamiWords = null; })();"
}
