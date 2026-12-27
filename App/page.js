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
  const text = t => typeof t === 'string' ? t : t?.simpleText || t?.content || (t?.runs || []).map(r => r.text).join('') || '';
  const dig = (o, key) => { // first value stored under key, however deep
    const q = [o];
    while (q.length) { const x = q.shift(); if (!x || typeof x !== 'object') continue; if (x[key] !== undefined) return x[key]; q.push(...Object.values(x)); }
  };
  const fromVideo = v => ({
    id: v.videoId, title: text(v.headline || v.title), channel: text(v.shortBylineText || v.longBylineText) || ((dig(v.channelThumbnail, 'label') || '').match(/^Go to channel (.+)/) || [])[1] || '',
    info: [text(v.shortViewCountText), text(v.publishedTimeText)].filter(Boolean).join(' · '),
    length: text(v.lengthText) || text(dig(v.thumbnailOverlays, 'thumbnailOverlayTimeStatusRenderer')?.text) || text(dig(v, 'thumbnailBadgeViewModel')?.text),
    avatar: dig(v.channelThumbnail, 'thumbnails')?.at(-1)?.url || '',
    watched: dig(v.thumbnailOverlays, 'percentDurationWatched') || 0,
  });
  const fromLockup = l => {
    const m = l.metadata?.lockupMetadataViewModel;
    const rows = (m?.metadata?.contentMetadataViewModel?.metadataRows || []).map(x => (x.metadataParts || []).map(y => text(y.text)).filter(Boolean));
    return { id: l.contentId, title: text(m?.title), channel: rows[0]?.[0] || '', info: rows.slice(1).flat().join(' · '),
      length: text(dig(l.contentImage, 'thumbnailBadgeViewModel')?.text), avatar: dig(m?.image, 'url') || '', watched: dig(l.contentImage, 'startPercent') || 0 };
  };
  const kinds = {}; // names of the list pieces YouTube sent, never their contents: shows what the app fails to recognise
  const collect = root => {
    if (role === 'account' || !root || typeof root !== 'object') return;
    const found = [], stack = [root];
    while (stack.length) {
      const o = stack.pop();
      if (!o || typeof o !== 'object') continue;
      if (role === 'home' && o.pivotBarItemRenderer) { // YouTube's own "You" button carries the account picture
        const face = dig(o.pivotBarItemRenderer, 'thumbnails')?.at(-1)?.url;
        if (face) send({ face: face.startsWith('//') ? 'https:' + face : face });
      }
      for (const k in o) if (/(Renderer|Model)$/.test(k)) kinds[k] = (kinds[k] || 0) + 1;
      const v = o.videoWithContextRenderer || o.compactVideoRenderer || o.videoRenderer || o.playlistVideoRenderer || o.gridVideoRenderer, l = o.lockupViewModel;
      if (v?.videoId && !dig(v.navigationEndpoint, 'reelWatchEndpoint')) found.push(fromVideo(v));
      else if (l?.contentId && /VIDEO$/.test(l.contentType || '')) found.push(fromLockup(l));
      else for (const x of Object.values(o).reverse()) stack.push(x);
    }
    const videos = found.filter(v => v.title);
    if (videos.length) send({ videos, page: location.pathname + location.search });
  };
  // Second source: whatever video cards the page has drawn, in case the data uses a shape not known above.
  const collectDrawn = () => {
    const videos = [];
    for (const a of document.querySelectorAll('a[href*="/watch?v="]')) {
      const card = a.closest('ytm-rich-item-renderer,ytm-video-with-context-renderer,ytm-compact-video-renderer,ytm-playlist-video-renderer,yt-lockup-view-model,ytm-media-item');
      const title = card?.querySelector('h3,h4,.media-item-headline')?.textContent.trim();
      if (!title || card.closest('ytm-ad-slot-renderer') || card.querySelector('ytm-ad-slot-renderer,a[href*="/shorts/"]')) continue;
      const parts = [...card.querySelectorAll('.ytmBadgeAndBylineRendererItemByline,.ytm-badge-and-byline-item-byline,.yt-content-metadata-view-model__metadata-text')].map(e => e.textContent.trim()).filter(Boolean);
      videos.push({ id: new URL(a.href).searchParams.get('v'), title, channel: parts[0] || '', info: parts.slice(1).join(' · '),
        length: card.querySelector('ytm-thumbnail-overlay-time-status-renderer .ytBadgeShapeText,ytm-thumbnail-overlay-time-status-renderer,.badge-shape-wiz__text,.yt-badge-shape__text')?.textContent.trim() || '', avatar: '', watched: 0 });
    }
    if (videos.length) send({ videos, page: location.pathname + location.search });
  };
  const inspectPlayer = r => {
    if (role !== 'player' || !r?.playabilityStatus) return;
    const d = r.videoDetails, st = r.playabilityStatus;
    if (d?.videoId) send({ now: { id: d.videoId, title: d.title || '', channel: d.author || '', channelId: d.channelId || '' } });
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
  // Step back up first: YouTube only loads more when its loading row comes into view again.
  window.__more = () => {
    const end = document.documentElement.scrollHeight;
    window.scrollTo(0, Math.max(0, end - 2500));
    setTimeout(() => { window.scrollTo(0, document.documentElement.scrollHeight); }, 120);
    if (role !== 'player') setTimeout(() => { collectDrawn(); send({ kinds, drawn: document.querySelectorAll('a[href*="/watch?v="]').length }); }, 700);
  };
  if (role !== 'player' && role !== 'account') {
    document.addEventListener('play', e => e.target.pause(), true); // no preview clips behind the native lists
  }
  if (role === 'player') {
    let last = 0;
    const tell = force => {
      const v = video(), t = Date.now(); if (!v || (!force && t - last < 400)) return; last = t;
      send({ id: new URLSearchParams(location.search).get('v') || '', playing: !v.paused, time: v.currentTime || 0, duration: isFinite(v.duration) ? v.duration : 0 });
    };
    for (const e of ['playing', 'seeked', 'durationchange', 'ended']) document.addEventListener(e, () => tell(true), true);
    document.addEventListener('timeupdate', () => tell(false), true);
    // The delay tells a pause caused by locking the phone from one the user made.
    document.addEventListener('pause', () => setTimeout(() => tell(true), 700), true);
    // Everything around the video is flattened, or YouTube's page crops the picture to its own layout.
    const flatten = () => {
      const v = video(); if (!v || v.parentElement?.dataset.up === '1') return;
      document.querySelectorAll('[data-up]').forEach(e => delete e.dataset.up);
      for (let e = v.parentElement; e; e = e.parentElement) e.dataset.up = '1';
    };
    const cover = () => { // without this the page keeps clear of the notch
      const m = document.querySelector('meta[name=viewport]');
      if (m && !/viewport-fit=cover/.test(m.content)) m.content += ',viewport-fit=cover';
    };
    new MutationObserver(() => { flatten(); cover(); }).observe(document, { childList: true, subtree: true });
    window.__captions = want => {
      document.documentElement.classList.toggle('cc', want);
      const m = mp(); if (want && m?.isSubtitlesOn?.() === false) (m.toggleSubtitlesOn || m.toggleSubtitles)?.call(m);
    };

    // YouTube starts videos muted when no finger pressed play. This app has no mute button, so muted is always wrong.
    const mp = () => document.querySelector('#movie_player');
    const unmute = () => { const v = video(), m = mp(); if (!v || !v.currentSrc) return; if (m?.isMuted?.()) m.unMute(); if (v.muted) v.muted = false; if ((m?.getVolume?.() ?? 100) < 100) m.setVolume(100); };
    for (const e of ['loadedmetadata', 'playing', 'volumechange']) document.addEventListener(e, unmute, true);

    // Volume boost and tones. Only wired in when asked for, because the sound can't be unwired from a video afterwards.
    let rack;
    window.__sound = async (boost, bass, mid, treble) => {
      const v = video(); if (!v || !v.currentSrc) return;
      if (rack?.v !== v) {
        if (boost === 1 && !bass && !mid && !treble) return;
        const c = rack?.c || new AudioContext();
        if (c.state !== 'running') await Promise.race([c.resume(), new Promise(r => setTimeout(r, 2000))]).catch(() => {});
        if (c.state !== 'running') { rack = { c }; return send({ soundProblem: c.state }); } // wiring it now would silence the video
        if (rack?.v === v) return window.__sound(boost, bass, mid, treble);
        const tone = (type, f) => { const n = c.createBiquadFilter(); n.type = type; n.frequency.value = f; return n; };
        const r = { c, v, bass: tone('lowshelf', 150), mid: tone('peaking', 1200), treble: tone('highshelf', 5000), gain: c.createGain(), limit: c.createDynamicsCompressor() };
        r.limit.threshold.value = -3; r.limit.ratio.value = 20; r.limit.knee.value = 0; r.limit.attack.value = 0.002; // stops a loud boost from crackling
        c.createMediaElementSource(v).connect(r.bass).connect(r.mid).connect(r.treble).connect(r.gain).connect(r.limit).connect(c.destination);
        c.onstatechange = () => { if (c.state !== 'running' && !v.paused) c.resume().catch(() => {}); };
        rack = r;
      }
      rack.bass.gain.value = bass; rack.mid.gain.value = mid; rack.treble.gain.value = treble; rack.gain.gain.value = boost;
      send({ sound: true });
    };
    document.addEventListener('playing', () => { if (rack?.v && rack.c.state !== 'running') rack.c.resume().catch(() => {}); }, true);

    // 'best' holds the highest quality the video has, instead of letting YouTube lower it.
    let applied = '';
    const wanted = () => localStorage.getItem('player-quality') || 'best';
    const applyQuality = () => {
      const m = mp(), all = (m?.getAvailableQualityData?.() || []).filter(q => q.isPlayable !== false && !q.paygatedQualityDetails && q.quality !== 'auto');
      if (!all.length) return;
      const w = wanted(), at = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
      const pick = w === 'auto' ? 'auto' : w === 'best' ? all[0].quality : (all.find(q => at.indexOf(q.quality) >= at.indexOf(w)) || all.at(-1)).quality;
      const key = m.getVideoData?.()?.video_id + pick;
      if (key !== applied) { applied = key; m.setPlaybackQualityRange?.(pick, pick); }
      send({ qualities: all.map(q => ({ id: q.quality, label: q.qualityLabel })), quality: w, height: video()?.videoHeight || 0 });
    };
    window.__setQuality = w => { localStorage.setItem('player-quality', w); applied = ''; applyQuality(); };
    window.__setSpeed = r => { mp()?.setPlaybackRate?.(r); const v = video(); if (v) v.playbackRate = r; };
    document.addEventListener('playing', () => { applyQuality(); setTimeout(applyQuality, 1500); }, true);
    document.addEventListener('resize', applyQuality, true);

    // Like and subscribe press YouTube's own buttons, so they count on the account as usual.
    const press = { like: 'like-button-view-model button', dislike: 'dislike-button-view-model button', subscribe: 'yt-subscribe-button-view-model button,ytm-subscribe-button-renderer button' };
    const on = k => document.querySelector(press[k])?.getAttribute('aria-pressed') === 'true';
    let subscribed;
    const tellActions = () => {
      if (!document.querySelector(press.like)) return;
      subscribed ??= !!dig(window.ytInitialData?.frameworkUpdates, 'subscriptionStateEntity')?.subscribed;
      send({ actions: { liked: on('like'), disliked: on('dislike'), subscribed, likes: document.querySelector(press.like).textContent.trim() } });
    };
    window.__press = k => {
      if (k === 'subscribe' && subscribed) return; // pressing again would open a hidden menu
      document.querySelector(press[k])?.click(); if (k === 'subscribe') subscribed = true;
      for (const ms of [300, 1500]) setTimeout(tellActions, ms);
    };
    for (const ms of [1500, 3000, 6000]) setTimeout(tellActions, ms);
    let tries = 0;
    const start = setInterval(() => { const v = video(); if (++tries > 40 || (v && v.currentTime > 0)) return clearInterval(start); v?.play().catch(() => {}); }, 300);
  }
  if (role !== 'account') addEventListener('load', () => { for (const ms of [1500, 4000]) setTimeout(collectDrawn, ms); });
  addEventListener('load', () => setTimeout(() => {
    const b = window.ytInitialData?.topbar?.mobileTopbarRenderer?.topbarButtons || [];
    send({ signedIn: !!window.ytcfg?.get?.('LOGGED_IN'), face: dig(b.find(x => x.topbarMenuButtonRenderer?.avatar)?.topbarMenuButtonRenderer.avatar, 'thumbnails')?.at(-1)?.url || '' });
  }, 300));

  // Name and picture, from the page's own sign-in. Two routes, because YouTube changes these often.
  const pageData = html => {
    const m = html.match(/ytInitialData\s*=\s*'((?:[^'\\]|\\.)*)'/);
    if (m) return parse(m[1].replace(/\\x([0-9a-fA-F]{2})/g, (_, h) => String.fromCharCode(parseInt(h, 16))).replace(/\\(['\\/])/g, '$1'));
    const o = html.match(/ytInitialData\s*=\s*(\{.*?\});\s*<\/script>/s);
    return o ? parse(o[1]) : null;
  };
  window.__account = async () => {
    const tried = [], picture = o => (dig(o, 'thumbnails') || dig(o, 'sources'))?.at(-1)?.url || '';
    const found = (name, handle, face) => { send({ accountCheck: tried.concat('found').join(', '), name, handle, face: face.startsWith('//') ? 'https:' + face : face }); return true; };
    try {
      const sid = (document.cookie.match(/(?:^|; )(?:SAPISID|__Secure-3PAPISID)=([^;]+)/) || [])[1];
      const c = ytcfg.get('INNERTUBE_CONTEXT')?.client;
      if (sid && c) {
        const t = Math.floor(Date.now() / 1000), sum = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(`${t} ${sid} ${location.origin}`));
        const headers = { 'Content-Type': 'application/json', 'X-Origin': location.origin, 'X-Goog-AuthUser': String(ytcfg.get('SESSION_INDEX') || 0),
          Authorization: `SAPISIDHASH ${t}_${[...new Uint8Array(sum)].map(b => b.toString(16).padStart(2, '0')).join('')}` };
        if (ytcfg.get('DELEGATED_SESSION_ID')) headers['X-Goog-PageId'] = ytcfg.get('DELEGATED_SESSION_ID');
        const r = await fetch('/youtubei/v1/account/account_menu?prettyPrint=false', { method: 'POST', credentials: 'include', headers,
          body: JSON.stringify({ context: { client: { clientName: 'WEB', clientVersion: c.clientVersion, hl: c.hl, gl: c.gl } } }) });
        const j = await r.json().catch(() => null), h = dig(j, 'activeAccountHeaderRenderer');
        if (h && text(h.accountName)) return found(text(h.accountName), text(h.channelHandle), picture(h.accountPhoto));
        tried.push(`menu ${r.status} ${j?.error?.status || ''}`);
      } else tried.push('menu no session');
    } catch (e) { tried.push('menu ' + e.name); }
    try {
      const r = await fetch('/feed/library', { credentials: 'include' }), head = pageData(await r.text())?.header;
      const v = dig(head, 'pageHeaderViewModel'), name = text(dig(v?.title, 'text')) || text(dig(head, 'pageTitle')) || (typeof dig(head, 'pageTitle') === 'string' ? dig(head, 'pageTitle') : '');
      const old = dig(head, 'activeAccountHeaderRenderer');
      if (ytcfg.get('LOGGED_IN') && (name || old)) return found(name || text(old.accountName), (JSON.stringify(v?.metadata || '').match(/@[\w.\-]+/) || [''])[0], picture(v?.image || old));
      const names = new Set(); JSON.stringify(head || {}, (k, x) => { if (/(Renderer|Model)$/.test(k)) names.add(k); return x; });
      tried.push(`page ${r.status} ${[...names].slice(0, 8).join('/') || 'no header'}`);
    } catch (e) { tried.push('page ' + e.name); }
    send({ accountCheck: tried.join(', ') });
  };
  if (role === 'home') addEventListener('load', () => { for (const ms of [2000, 5000]) setTimeout(() => {
    const img = [...document.querySelectorAll('ytm-pivot-bar-renderer img,ytm-mobile-topbar-renderer img')].find(i => /(ggpht|googleusercontent)\.com/.test(i.src));
    if (img && window.ytcfg?.get?.('LOGGED_IN')) send({ face: img.src });
  }, ms); });
  if (role === 'home') addEventListener('load', () => setTimeout(() => { if (window.ytcfg?.get?.('LOGGED_IN')) window.__account(); }, 800));

  // In-page navigation does not pass through the app, so Shorts taps are stopped here too.
  document.addEventListener('click', e => {
    if (isShort(e.target.closest?.('a')?.getAttribute('href'))) { e.preventDefault(); e.stopImmediatePropagation(); }
  }, true);
  const style = document.createElement('style');
  style.textContent = 'ytm-reel-shelf-renderer,ytm-shorts-lockup-view-model,ytm-ad-slot-renderer,ytm-promoted-video-renderer,ytm-pivot-bar-item-renderer:has(.pivot-shorts){display:none!important}' + (role === 'player' ? 'html,body{background:#000!important;overflow:hidden!important}body *{visibility:hidden!important}video{visibility:visible!important;position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;object-fit:var(--fit,contain)!important;transform:none!important}[data-up]{position:static!important;overflow:visible!important;clip:auto!important;clip-path:none!important;transform:none!important;translate:none!important;scale:none!important;contain:none!important;container-type:normal!important;content-visibility:visible!important;filter:none!important;backdrop-filter:none!important;perspective:none!important;will-change:auto!important;mask:none!important;opacity:1!important;display:block!important}[data-up]>:not([data-up]):not(video):not(.ytp-caption-window-container){opacity:0!important}.ytp-caption-window-container{position:fixed!important;inset:0!important}html:not(.cc) .ytp-caption-window-container{display:none!important}html.cc .caption-window,html.cc .caption-window *{visibility:visible!important}' : '');
  const addStyle = () => document.documentElement && (document.documentElement.append(style), true);
  if (!addStyle()) new MutationObserver((_, o) => { if (addStyle()) o.disconnect(); }).observe(document, { childList: true });
})();
