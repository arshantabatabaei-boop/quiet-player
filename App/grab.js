// Only in the hidden saving page: hands every piece the player loads to the app, and keeps the page silent.
(() => {
  if (!/(^|\.)youtube\.com$/.test(location.hostname)) return;
  window.__grab = true;
  const send = m => window.webkit?.messageHandlers?.player?.postMessage(m);
  // Only formats that Photos understands. YouTube has these up to 1080p.
  const ok = t => /avc1|mp4a/.test(t) || !/codecs/.test(t);
  for (const M of new Set([window.MediaSource, window.ManagedMediaSource])) if (M) {
    const can = M.isTypeSupported.bind(M), add = M.prototype.addSourceBuffer;
    M.isTypeSupported = t => ok(t) && can(t);
    M.prototype.addSourceBuffer = function (t) { const b = add.call(this, t); b.__track = /^audio/.test(t) ? 'audio' : 'video'; send({ cut: b.__track }); return b; };
  }
  const mc = navigator.mediaCapabilities;
  if (mc) { const ask = mc.decodingInfo.bind(mc); mc.decodingInfo = async c => { const r = await ask(c), t = c?.video?.contentType || c?.audio?.contentType || ''; return t && !ok(t) ? { ...r, supported: false, smooth: false, powerEfficient: false } : r; }; }
  const code = u => { let s = ''; for (let i = 0; i < u.length; i += 32768) s += String.fromCharCode.apply(null, u.subarray(i, i + 32768)); return btoa(s); };
  if (window.SourceBuffer) {
    const P = SourceBuffer.prototype, append = P.appendBuffer, abort = P.abort;
    P.appendBuffer = function (d) {
      const u = d instanceof ArrayBuffer ? new Uint8Array(d) : new Uint8Array(d.buffer, d.byteOffset, d.byteLength);
      for (let i = 0; i < u.length; i += 1 << 20) send({ piece: code(u.subarray(i, i + (1 << 20))), track: this.__track });
      return append.call(this, d);
    };
    P.abort = function () { send({ cut: this.__track }); return abort.call(this); };
  }
  const video = () => document.querySelector('video');
  // Tells the app how far the player has loaded from where it stands. The app decides where to jump next.
  setInterval(() => {
    const v = video(); if (!v || !v.currentSrc || !isFinite(v.duration) || !v.duration) return;
    v.muted = true; if (v.paused) v.play().catch(() => {});
    let end = v.currentTime;
    for (let i = 0; i < v.buffered.length; i++) if (v.buffered.start(i) <= v.currentTime + 0.5 && v.buffered.end(i) > end) end = v.buffered.end(i);
    send({ at: v.currentTime, loaded: end, total: v.duration, id: new URLSearchParams(location.search).get('v') || '' });
  }, 600);
  window.__jump = t => { const v = video(); if (v) v.currentTime = t; };
})();
