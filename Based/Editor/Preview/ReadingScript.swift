import Foundation

/// Based's script for the reading keys (#147), in every preview's page. It runs in Based's own script world, also where
/// the page's scripts are off: the page can't call it or change it.
///
/// They do share the document, though, and an element can stand in for a property of it: `<form name="activeElement">`
/// is then what `document.activeElement` gives. So the document is read through its prototype.
nonisolated enum ReadingScript {
    /// Told whether something in the page that is typed in has the keyboard.
    static let fieldMessage = "basedField"

    static let source = """
    window.basedReading = (() => {
      const getter = name => {
        const get = Object.getOwnPropertyDescriptor(Document.prototype, name)?.get;
        return () => get?.call(document) ?? null;
      };
      const activeElement = getter('activeElement'), scrollingElement = getter('scrollingElement');
      const all = selector => Array.from(Document.prototype.querySelectorAll.call(document, selector));
      const at = (x, y) => Document.prototype.elementFromPoint.call(document, x, y);
      const make = name => Document.prototype.createElement.call(document, name);
      const box = el => Element.prototype.getBoundingClientRect.call(el);
      const up = el => el.parentElement instanceof Element ? el.parentElement : null;

      const canScroll = el => el.scrollHeight > el.clientHeight + 1 && /^(auto|scroll|overlay)$/.test(getComputedStyle(el).overflowY);
      const isPage = el => el === scrollingElement();
      const viewHeight = el => isPage(el) ? window.innerHeight : el.clientHeight;
      // The page, or, when that has nothing to scroll, the box in the middle of it that has.
      const scroller = () => {
        const page = scrollingElement() ?? document.documentElement;
        if (page.scrollHeight > window.innerHeight + 1) return page;
        for (let el = at(window.innerWidth / 2, window.innerHeight / 2); el; el = up(el)) { if (canScroll(el)) return el; }
        return page;
      };
      const go = (el, y, behavior = 'instant') => el.scrollTo({ top: y, behavior });
      const isStill = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

      // Where a scroll that is still under way ends, for the next one to go on from.
      let goal = null;
      const goalOf = el => goal && goal.el === el && performance.now() < goal.until ? goal.y : el.scrollTop;

      const field = el => {
        while (el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
        if (!el) return false;
        if (el.isContentEditable === true) return true;
        const name = el.localName;
        if (name === 'input') return !/^(button|submit|reset|checkbox|radio|image|file|color)$/.test(String(el.type));
        return ['textarea', 'select', 'iframe', 'frame', 'object', 'embed', 'audio', 'video'].includes(name);
      };
      let said = null;
      const say = () => {
        const now = field(activeElement());
        if (now === said) return;
        said = now;
        window.webkit.messageHandlers.basedField?.postMessage(now);
      };
      // Once the keyboard has got to where it's going. A frame taking it only shows as the window losing it.
      for (const event of ['focusin', 'focusout', 'focus', 'blur']) window.addEventListener(event, () => setTimeout(say, 0), true);

      // Every link is followed by a click, also from Return and from its letter. WebKit goes to a place in the page
      // without waiting for the answer on it, so asked for after that, the place would be the new one.
      let clickedAt = null;
      window.addEventListener('click', () => { clickedAt = scroller().scrollTop; }, true);

      let links = [], hints = null;
      const clear = () => { hints?.host.remove(); hints = null; links = []; };
      const isInView = el => {
        const style = getComputedStyle(el);
        if (style.visibility !== 'visible' || style.pointerEvents === 'none') return null;
        for (const rect of Element.prototype.getClientRects.call(el)) {
          const left = Math.max(rect.left, 0), right = Math.min(rect.right, window.innerWidth);
          const top = Math.max(rect.top, 0), bottom = Math.min(rect.bottom, window.innerHeight);
          if (right - left < 2 || bottom - top < 2) continue;
          // Not one that lies under something else, as a bar that stays at the top.
          const hit = at((left + right) / 2, (top + bottom) / 2);
          if (hit && (Node.prototype.contains.call(el, hit) || Node.prototype.contains.call(hit, el))) return { left, top };
        }
        return null;
      };

      return {
        line(count) { goal = null; const el = scroller(); go(el, el.scrollTop + 40 * count); },
        halfPage(count) {
          const el = scroller();
          const y = Math.min(Math.max(goalOf(el) + count * viewHeight(el) / 2, 0), el.scrollHeight - viewHeight(el));
          goal = { el, y, until: performance.now() + 400 };
          go(el, y, isStill() ? 'instant' : 'smooth');
        },
        top() { goal = null; go(scroller(), 0); },
        bottom() { goal = null; const el = scroller(); go(el, el.scrollHeight); },
        // To the next heading under the top of the view, or the last one over it. False when there's none.
        heading(direction) {
          goal = null;
          const el = scroller(), start = isPage(el) ? 0 : box(el).top, gap = 12;
          const places = all('h1, h2, h3, h4, h5, h6')
            .filter(h => Element.prototype.getClientRects.call(h).length > 0 && (isPage(el) || Node.prototype.contains.call(el, h)))
            .map(h => box(h).top - start - Math.max(gap, parseFloat(getComputedStyle(h).scrollMarginTop) || 0));
          // One that is all but there already isn't the next.
          const place = direction > 0 ? places.find(y => y > 20) : places.findLast(y => y < -4);
          if (place === undefined) return false;
          go(el, el.scrollTop + place);
          return true;
        },
        place() { return scroller().scrollTop; },
        // The place a link was just followed from.
        placeLeft() { const y = clickedAt ?? scroller().scrollTop; clickedAt = null; return y; },
        goTo(y) { goal = null; go(scroller(), y); },
        isInField() { return field(activeElement()); },
        leaveField() { const el = activeElement(); if (el) HTMLElement.prototype.blur.call(el); },

        // The links in view, in reading order; as many get a hint as there are labels.
        findLinks(limit) {
          clear();
          for (const el of all('a[href], summary')) {
            const place = isInView(el);
            if (place) links.push({ el, place });
            if (links.length === limit) break;
          }
          return links.length;
        },
        showHints(labels) {
          const host = make('based-hints');
          for (const [name, value] of [['all', 'initial'], ['position', 'fixed'], ['inset', '0'], ['pointer-events', 'none'], ['z-index', '2147483647']]) {
            host.style.setProperty(name, value, 'important');
          }
          // Out of reach of the page's styles.
          const root = Element.prototype.attachShadow.call(host, { mode: 'closed' });
          const tags = links.slice(0, labels.length).map(({ place }, i) => {
            const tag = make('span');
            tag.textContent = labels[i].toUpperCase();
            Object.assign(tag.style, {
              position: 'absolute', left: Math.max(place.left - 4, 2) + 'px', top: Math.max(place.top - 6, 2) + 'px',
              font: '600 11px/15px ui-monospace, monospace', padding: '0 4px', borderRadius: '4px',
              color: '#1C1C1E', background: '#FFD84D', border: '1px solid rgba(0, 0, 0, 0.35)', boxShadow: '0 1px 3px rgba(0, 0, 0, 0.35)'
            });
            root.append(tag);
            return tag;
          });
          Node.prototype.appendChild.call(document.documentElement, host);
          hints = { host, tags, labels };
        },
        narrowHints(typed) {
          hints?.tags.forEach((tag, i) => { tag.style.display = hints.labels[i].startsWith(typed) ? '' : 'none'; });
        },
        openLink(index) {
          const el = links[index]?.el;
          clear();
          if (!el || !el.isConnected) return false;
          HTMLElement.prototype.focus.call(el);
          HTMLElement.prototype.click.call(el);
          return true;
        },
        clearHints: clear
      };
    })();
    """
}
