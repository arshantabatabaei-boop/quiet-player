(() => {
  if (!/(^|\.)youtube\.com$/.test(location.hostname)) return; // never touch Google's sign-in page

  const AD_KEYS = ['adPlacements', 'adSlots', 'playerAds', 'adBreakHeartbeatParams'];
  const DROP = ['reelShelfRenderer', 'reelItemRenderer', 'shortsLockupViewModel', 'adSlotRenderer', 'promotedVideoRenderer'];
  const isShort = u => typeof u === 'string' && /^(https?:\/\/[^/]*youtube\.com)?\/shorts(\/|$|\?)/.test(u);

  // True for a list entry that is only a Short, a Shorts shelf or an ad.
  const unwanted = o => {
    if (!o || typeof o !== 'object') return false;
    if (DROP.some(k => k in o)) return true;
    const inner = o.richItemRenderer?.content || o.richSectionRenderer?.content;
    if (inner) return unwanted(inner);
    const shelf = o.richShelfRenderer || o.gridShelfViewModel;
    if (shelf && (shelf.isShorts || (shelf.contents || []).some(unwanted))) return true;
    const item = o.videoWithContextRenderer || o.compactVideoRenderer || o.videoRenderer;
    if (item && isShort(item.navigationEndpoint?.commandMetadata?.webCommandMetadata?.url)) return true;
    return o.pivotBarItemRenderer?.pivotIdentifier === 'FEshorts';
  };

  const clean = root => {
    const stack = [root];
    while (stack.length) {
      const o = stack.pop();
      if (!o || typeof o !== 'object') continue;
      if (Array.isArray(o)) {
        for (let i = o.length - 1; i >= 0; i--) if (unwanted(o[i])) o.splice(i, 1);
      } else {
        for (const k of AD_KEYS) if (k in o) delete o[k];
      }
      for (const k in o) if (o[k] && typeof o[k] === 'object') stack.push(o[k]);
    }
    return root;
  };
  const safe = v => { try { return clean(v); } catch (e) { console.error('clean failed', e); return v; } };

  const parse = JSON.parse;
  JSON.parse = function (...a) { return safe(parse.apply(this, a)); };
  const json = Response.prototype.json;
  Response.prototype.json = function () { return json.call(this).then(safe); };
  for (const name of ['ytInitialPlayerResponse', 'ytInitialData']) {
    let value;
    Object.defineProperty(window, name, { configurable: true, get: () => value, set: v => { value = safe(v); } });
  }

  // Page always believes it is on screen, so it does not pause itself when the phone locks.
  Object.defineProperty(document, 'hidden', { get: () => false });
  Object.defineProperty(document, 'visibilityState', { get: () => 'visible' });
  for (const t of ['visibilitychange', 'webkitvisibilitychange', 'pagehide'])
    window.addEventListener(t, e => e.stopImmediatePropagation(), true);

  const video = () => document.querySelector('video');
  window.__resume = () => { for (const ms of [0, 250, 1000]) setTimeout(() => { const v = video(); if (v && v.paused) v.play().catch(() => {}); }, ms); };
  const tell = playing => window.webkit?.messageHandlers?.player?.postMessage({ playing });
  document.addEventListener('playing', () => tell(true), true);
  // Delay lets a pause caused by locking be told apart from one the user made.
  document.addEventListener('pause', () => setTimeout(() => { if (video()?.paused) tell(false); }, 1500), true);

  // In-page navigation does not pass through the app, so Shorts taps are stopped here too.
  document.addEventListener('click', e => {
    if (isShort(e.target.closest?.('a')?.getAttribute('href'))) { e.preventDefault(); e.stopImmediatePropagation(); }
  }, true);
  const style = document.createElement('style');
  style.textContent = 'ytm-reel-shelf-renderer,ytm-shorts-lockup-view-model,ytm-ad-slot-renderer,ytm-promoted-video-renderer,ytm-pivot-bar-item-renderer:has(.pivot-shorts){display:none!important}';
  const addStyle = () => document.documentElement && (document.documentElement.append(style), true);
  if (!addStyle()) new MutationObserver((_, o) => { if (addStyle()) o.disconnect(); }).observe(document, { childList: true });
})();
