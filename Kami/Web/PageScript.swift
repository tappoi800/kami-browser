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
}
