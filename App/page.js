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
  // Role is set by the app: home and search feed the native lists, player shows only the picture, account is a normal page.
  const role = window.__role || 'account';
  const send = m => window.webkit?.messageHandlers?.player?.postMessage(m);
  const text = t => t?.simpleText || t?.content || (t?.runs || []).map(r => r.text).join('') || '';
  const dig = (o, key) => { // first value stored under key, however deep
    const q = [o];
    while (q.length) { const x = q.shift(); if (!x || typeof x !== 'object') continue; if (x[key] !== undefined) return x[key]; q.push(...Object.values(x)); }
  };
  const fromVideo = v => ({
    id: v.videoId, title: text(v.headline || v.title), channel: text(v.shortBylineText || v.longBylineText),
    info: [text(v.shortViewCountText), text(v.publishedTimeText)].filter(Boolean).join(' · '),
    length: text(v.lengthText) || text(dig(v.thumbnailOverlays, 'thumbnailOverlayTimeStatusRenderer')?.text),
    avatar: dig(v.channelThumbnail, 'thumbnails')?.at(-1)?.url || '',
    watched: dig(v.thumbnailOverlays, 'percentDurationWatched') || 0,
  });
  const fromLockup = l => {
    const m = l.metadata?.lockupMetadataViewModel;
    const rows = (m?.metadata?.contentMetadataViewModel?.metadataRows || []).map(x => (x.metadataParts || []).map(y => text(y.text)).filter(Boolean));
    return { id: l.contentId, title: text(m?.title), channel: rows[0]?.[0] || '', info: rows.slice(1).flat().join(' · '),
      length: text(dig(l.contentImage, 'thumbnailBadgeViewModel')?.text), avatar: dig(m?.image, 'url') || '', watched: dig(l.contentImage, 'startPercent') || 0 };
  };
  const collect = root => {
    if (role === 'account' || !root || typeof root !== 'object') return;
    const found = [], stack = [root];
    while (stack.length) {
      const o = stack.pop();
      if (!o || typeof o !== 'object') continue;
      const v = o.videoWithContextRenderer || o.compactVideoRenderer || o.videoRenderer, l = o.lockupViewModel;
      if (v?.videoId && !dig(v.navigationEndpoint, 'reelWatchEndpoint')) found.push(fromVideo(v));
      else if (l?.contentId && /VIDEO$/.test(l.contentType || '')) found.push(fromLockup(l));
      else for (const x of Object.values(o).reverse()) stack.push(x);
    }
    const videos = found.filter(v => v.title);
    if (videos.length) send({ videos, page: location.pathname + location.search });
  };
  const inspectPlayer = r => {
    if (role !== 'player' || !r?.playabilityStatus) return;
    const d = r.videoDetails, st = r.playabilityStatus;
    if (d?.videoId) send({ now: { id: d.videoId, title: d.title || '', channel: d.author || '' } });
    if (st.status !== 'OK') send({ blocked: text(st.reason) || st.reason || 'This video can’t be played here.' });
  };
  const safe = v => { try { clean(v); collect(v); inspectPlayer(v); return v; } catch (e) { console.error('clean failed', e); return v; } };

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
  window.__more = () => window.scrollTo(0, document.documentElement.scrollHeight);
  if (role === 'home' || role === 'search') {
    document.addEventListener('play', e => e.target.pause(), true); // no preview clips behind the native lists
  }
  if (role === 'player') {
    let last = 0;
    const tell = force => {
      const v = video(), t = Date.now(); if (!v || (!force && t - last < 400)) return; last = t;
      send({ playing: !v.paused, time: v.currentTime || 0, duration: isFinite(v.duration) ? v.duration : 0 });
    };
    for (const e of ['playing', 'seeked', 'durationchange', 'ended']) document.addEventListener(e, () => tell(true), true);
    document.addEventListener('timeupdate', () => tell(false), true);
    // The delay tells a pause caused by locking the phone from one the user made.
    document.addEventListener('pause', () => setTimeout(() => tell(true), 700), true);
    let tries = 0;
    const start = setInterval(() => { const v = video(); if (++tries > 40 || (v && v.currentTime > 0)) return clearInterval(start); v?.play().catch(() => {}); }, 300);
  }
  addEventListener('load', () => setTimeout(() => send({ signedIn: !!window.ytcfg?.get?.('LOGGED_IN') }), 300));

  // In-page navigation does not pass through the app, so Shorts taps are stopped here too.
  document.addEventListener('click', e => {
    if (isShort(e.target.closest?.('a')?.getAttribute('href'))) { e.preventDefault(); e.stopImmediatePropagation(); }
  }, true);
  const style = document.createElement('style');
  style.textContent = 'ytm-reel-shelf-renderer,ytm-shorts-lockup-view-model,ytm-ad-slot-renderer,ytm-promoted-video-renderer,ytm-pivot-bar-item-renderer:has(.pivot-shorts){display:none!important}' + (role === 'player' ? 'html,body{background:#000!important;overflow:hidden!important}body *{visibility:hidden!important}video{visibility:visible!important;position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;object-fit:contain!important;transform:none!important}.caption-window,.caption-window *{visibility:visible!important}' : '');
  const addStyle = () => document.documentElement && (document.documentElement.append(style), true);
  if (!addStyle()) new MutationObserver((_, o) => { if (addStyle()) o.disconnect(); }).observe(document, { childList: true });
})();
