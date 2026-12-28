// Asks YouTube for things the pages don't show: comments, channels, playlists, chapters, transcripts.
// Runs inside the hidden home page, so it uses the sign-in that is already there. Every call returns plain data.
(() => {
  if (!/(^|\.)youtube\.com$/.test(location.hostname) || window.__role !== 'home') return;
  const parse = JSON.parse; // page.js wraps this later and would mix these answers into the Home feed
  const text = t => typeof t === 'string' ? t : t?.simpleText || t?.content || (t?.runs || []).map(r => r.text).join('') || '';
  const all = (root, key) => { // every value stored under key, in reading order
    const out = [], walk = o => { if (!o || typeof o !== 'object') return; if (!Array.isArray(o) && o[key] !== undefined) out.push(o[key]); for (const x of Object.values(o)) walk(x); };
    walk(root); return out;
  };
  const first = (root, key) => all(root, key)[0];
  const pic = o => { const u = (first(o, 'thumbnails') || first(o, 'sources') || []).at(-1)?.url || ''; return u.startsWith('//') ? 'https:' + u : u; };

  const call = async (path, body, guest = false) => { // guest asks without the sign-in
    const c = window.ytcfg?.get?.('INNERTUBE_CONTEXT')?.client;
    if (!c) throw Error('YouTube is still loading');
    const headers = { 'Content-Type': 'application/json', 'X-Origin': location.origin, ...(guest ? {} : { 'X-Goog-Visitor-Id': c.visitorData || '' }) };
    const sid = (document.cookie.match(/(?:^|; )(?:SAPISID|__Secure-3PAPISID)=([^;]+)/) || [])[1];
    if (sid && !guest) {
      const t = Math.floor(Date.now() / 1000), sum = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(`${t} ${sid} ${location.origin}`));
      headers.Authorization = `SAPISIDHASH ${t}_${[...new Uint8Array(sum)].map(b => b.toString(16).padStart(2, '0')).join('')}`;
      headers['X-Goog-AuthUser'] = String(ytcfg.get('SESSION_INDEX') || 0);
      if (ytcfg.get('DELEGATED_SESSION_ID')) headers['X-Goog-PageId'] = ytcfg.get('DELEGATED_SESSION_ID');
    }
    const client = { clientName: 'WEB', clientVersion: '2.' + c.clientVersion.replace(/^2\./, ''), hl: 'en', gl: c.gl, ...(guest ? {} : { visitorData: c.visitorData }) };
    const r = await fetch(`/youtubei/v1/${path}?prettyPrint=false`, { method: 'POST', credentials: guest ? 'omit' : 'include', headers, body: JSON.stringify({ context: { client }, ...body }) });
    let j = null; try { j = parse(await r.text()); } catch {}
    if (!r.ok || !j) throw Error(j?.error?.message || `YouTube answered ${r.status}`);
    return j;
  };

  const videos = root => {
    const out = [], seen = new Set();
    const walk = o => {
      if (!o || typeof o !== 'object') return;
      const v = o.videoRenderer || o.gridVideoRenderer || o.playlistVideoRenderer || o.compactVideoRenderer || o.videoWithContextRenderer, l = o.lockupViewModel;
      let x;
      if (v?.videoId) x = { id: v.videoId, title: text(v.title || v.headline), channel: text(v.shortBylineText || v.ownerText || v.longBylineText), channelId: first(v.shortBylineText || v.ownerText, 'browseId') || '',
        info: [text(v.shortViewCountText), text(v.publishedTimeText)].filter(Boolean).join(' · '), length: text(v.lengthText), avatar: pic(v.channelThumbnailSupportedRenderers), watched: first(v.thumbnailOverlays, 'percentDurationWatched') || 0 };
      else if (l && /VIDEO$/.test(l.contentType || '')) {
        const m = l.metadata?.lockupMetadataViewModel, rows = (m?.metadata?.contentMetadataViewModel?.metadataRows || []).map(r => (r.metadataParts || []).map(p => text(p.text)).filter(Boolean)).filter(r => r.length);
        const by = rows.length > 1 ? rows.shift() : []; // on a channel's own page there is no name row
        x = { id: l.contentId, title: text(m?.title), channel: by[0] || '', channelId: '', info: rows.flat().join(' · '), length: text(first(l.contentImage, 'thumbnailBadgeViewModel')?.text), avatar: pic(m?.image), watched: first(l.contentImage, 'startPercent') || 0 };
      }
      if (x) { if (x.title && !seen.has(x.id)) { seen.add(x.id); out.push(x); } return; }
      for (const k in o) if (!/^(reelShelfRenderer|shortsLockupViewModel|adSlotRenderer)$/.test(k)) walk(o[k]);
    };
    walk(root); return out;
  };
  const lists = root => {
    const seen = new Set();
    return [...all(root, 'lockupViewModel').filter(l => /PLAYLIST|ALBUM|PODCAST/.test(l.contentType || '')).map(l => ({ id: l.contentId, title: text(l.metadata?.lockupMetadataViewModel?.title), count: text(first(l.contentImage, 'thumbnailBadgeViewModel')?.text), picture: pic(l.contentImage) })),
      ...[...all(root, 'gridPlaylistRenderer'), ...all(root, 'playlistRenderer')].map(p => ({ id: p.playlistId, title: text(p.title), count: text(p.videoCountText || p.videoCount), picture: pic(p.thumbnail || p.thumbnails) }))
    ].filter(p => p.id && p.title && !seen.has(p.id) && seen.add(p.id));
  };
  const next = root => { const c = all(root, 'continuationItemRenderer').at(-1); return first(c, 'token') || ''; };

  const comments = j => {
    const of = key => Object.fromEntries(all(j, key).map(e => [e.key, e]));
    const bodies = of('commentEntityPayload'), surfaces = of('engagementToolbarSurfaceEntityPayload'), states = of('engagementToolbarStateEntityPayload');
    const read = (m, thread) => {
      const e = bodies[m?.commentKey]; if (!e) return null;
      const s = surfaces[m.toolbarSurfaceKey], state = states[m.toolbarStateKey]?.likeState || '';
      return { id: e.properties.commentId, text: text(e.properties.content), when: e.properties.publishedTime || '', author: e.author.displayName || '', authorId: e.author.channelId || '', avatar: e.author.avatarThumbnailUrl || '',
        creator: !!e.author.isCreator, likes: (e.toolbar.likeCountNotliked || '').trim(), liked: state === 'TOOLBAR_LIKE_STATE_LIKED', pinned: !!m.pinnedText, hearted: /_HEARTED$/.test(states[m.toolbarStateKey]?.heartState || '') && !/UNHEARTED/.test(states[m.toolbarStateKey]?.heartState || ''),
        replies: thread ? (e.toolbar.replyCount || '').trim() : '', more: thread?.replies ? first(thread.replies, 'token') || '' : '',
        like: first(s?.likeCommand, 'action') || '', unlike: first(s?.unlikeCommand, 'action') || '', reply: first(s?.replyCommand, 'createReplyParams') || '' };
    };
    const threads = all(j, 'commentThreadRenderer'), head = first(j, 'commentsHeaderRenderer');
    const items = (threads.length ? threads.map(t => read(t.commentViewModel?.commentViewModel, t)) : all(j, 'commentViewModel').map(m => read(m.commentViewModel || m))).filter(Boolean);
    const out = { items, next: '' };
    for (const a of j.onResponseReceivedEndpoints || []) { // the list's own "more" token, not one belonging to a comment's replies
      const row = (a.reloadContinuationItemsCommand || a.appendContinuationItemsAction)?.continuationItems?.at(-1)?.continuationItemRenderer;
      if (row) out.next = first(row, 'token') || out.next;
    }
    if (head) Object.assign(out, { count: text(head.countText).replace(/\s*Comments?$/i, ''), create: first(head.createRenderer, 'createCommentParams') || '',
      sorts: (first(head.sortMenu, 'subMenuItems') || []).map(s => ({ title: text(s.title), token: first(s.serviceEndpoint, 'token') || '', on: !!s.selected })) });
    return out;
  };

  let guestSearch = false; // the next pages of a search must be asked for the same way as the first
  window.__yt = {
    async watch({ id }) {
      const j = await call('next', { videoId: id }), section = all(j, 'itemSectionRenderer').find(s => s.sectionIdentifier === 'comment-item-section');
      const seen = new Set(), secs = s => s.split(':').reduce((a, b) => a * 60 + +b, 0);
      const chapters = all(j, 'macroMarkersListItemRenderer').map(m => ({ title: text(m.title), time: first(m.onTap, 'startTimeSeconds') ?? secs(text(m.timeDescription)), picture: pic(m.thumbnail) })).filter(c => c.title && !seen.has(c.time) && seen.add(c.time)).sort((a, b) => a.time - b.time);
      const owner = first(j, 'videoOwnerRenderer'), info = first(j, 'videoPrimaryInfoRenderer'), more = first(j, 'videoSecondaryInfoRenderer');
      return { comments: first(section, 'token') || '', chapters, transcript: first(j, 'getTranscriptEndpoint')?.params || '', subscribers: text(owner?.subscriberCountText), avatar: pic(owner?.thumbnail), channelId: first(owner, 'browseId') || '',
        views: text(first(info?.viewCount, 'viewCount')), date: text(info?.dateText), about: text(more?.attributedDescription) };
    },
    comments: async ({ token }) => comments(await call('next', { continuation: token })),
    async comment({ params, text: t }) { const j = await call('comment/create_comment', { createCommentParams: params, commentText: t }); return sent(j); },
    async reply({ params, text: t }) { const j = await call('comment/create_comment_reply', { createReplyParams: params, commentText: t }); return sent(j); },
    async act({ action }) { await call('comment/perform_comment_action', { actions: [action] }); return {}; },
    async channel({ id }) {
      const j = await call('browse', { browseId: id }), h = first(j.header, 'pageHeaderViewModel'), meta = all(h?.metadata, 'metadataParts').flat().map(p => text(p.text)).filter(Boolean);
      const about = first(j, 'channelMetadataRenderer');
      return { id: about?.externalId || id, name: about?.title || text(first(h?.title, 'text')), handle: meta.find(m => m[0] === '@') || '', facts: meta.filter(m => m[0] !== '@').join(' · '), about: about?.description || '', avatar: pic(h?.image), banner: pic(h?.banner),
        subscribed: !!first(j.frameworkUpdates, 'subscriptionStateEntity')?.subscribed,
        tabs: all(j, 'tabRenderer').map(t => ({ title: t.title || '', params: t.endpoint?.browseEndpoint?.params || '' })).filter(t => ['Videos', 'Live', 'Playlists'].includes(t.title)) };
    },
    async tab({ id, params }) {
      const j = await call('browse', { browseId: id, params }), open = all(j, 'tabRenderer').find(t => t.selected) || j;
      const chips = [...all(open, 'chipCloudChipRenderer'), ...all(open, 'chipViewModel')].map(c => ({ title: text(c.text), token: first(c, 'token') || '', on: !!(c.isSelected || c.selected) })).filter(c => c.token);
      return { videos: videos(open), lists: lists(open), next: next(open), sorts: chips };
    },
    async more({ token, kind }) { const j = await call(kind === 'search' ? 'search' : 'browse', { continuation: token }, kind === 'search' && guestSearch); return { videos: videos(j), lists: lists(j), next: next(j) }; },
    // YouTube sometimes answers a search with nothing in it. Ask once more, then without the sign-in, before saying nothing was found.
    async search({ query, params }) {
      const tries = [], body = { query, ...(params ? { params } : {}) };
      let out, problem;
      for (const guest of [false, false, true]) {
        try {
          const j = await call('search', body, guest);
          const channels = all(j, 'channelRenderer').map(c => ({ id: c.channelId, name: text(c.title), avatar: pic(c.thumbnail), facts: [text(c.subscriberCountText), text(c.videoCountText)].filter(Boolean).join(' · ') }));
          out = { videos: videos(j), lists: lists(j), channels, next: next(j) };
          const n = out.videos.length + out.lists.length + channels.length, kinds = {};
          if (!n) JSON.stringify(j, (k, x) => { if (/(Renderer|Model)$/.test(k)) kinds[k] = (kinds[k] || 0) + 1; return x; });
          tries.push({ guest, found: n, kinds });
          guestSearch = guest;
          if (n) break;
        } catch (e) { problem = e; tries.push({ guest, error: String(e.message).slice(0, 80) }); }
        if (!guest) await new Promise(r => setTimeout(r, 300));
      }
      window.webkit?.messageHandlers?.player?.postMessage({ searchCheck: tries }); // counts and names of pieces only, never the words
      if (!out) throw problem;
      return out;
    },
    async list({ id }) { const j = await call('browse', { browseId: 'VL' + id }); return { videos: videos(j), next: next(j) }; },
    async subscribe({ id, on }) { await call(on ? 'subscription/subscribe' : 'subscription/unsubscribe', { channelIds: [id] }); return {}; },
    async lists() { return { lists: lists(await call('browse', { browseId: 'FEplaylist_aggregation' })) }; },
    async newList({ title, video }) { const j = await call('playlist/create', { title, privacyStatus: 'PRIVATE', videoIds: video ? [video] : [] }); return { id: j.playlistId || '' }; },
    async listEdit({ id, video, on }) { await call('browse/edit_playlist', { playlistId: id, actions: [on ? { action: 'ACTION_ADD_VIDEO', addedVideoId: video } : { action: 'ACTION_REMOVE_VIDEO_BY_VIDEO_ID', removedVideoId: video }] }); return {}; },
  };
  const sent = j => {
    const status = all(j, 'status').find(s => typeof s === 'string') || '';
    if (/FAIL|ERROR/.test(status)) throw Error('YouTube did not accept the comment');
    return { item: comments(j).items[0] || null };
  };
})();
