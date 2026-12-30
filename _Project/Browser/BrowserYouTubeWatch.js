// Keep the YouTube watch player, controls and account session together. Only
// take over from a matching, clear on-demand video when its decoder fails.
(() => {
    if (location.origin !== 'https://www.youtube.com') return;
    const media = Symbol.for('com.hhq365.tvbro.watchMedia');
    const protectedVideo = window[Symbol.for('com.hhq365.tvbro.protection')];
    const main = p => p?.querySelector('video.html5-main-video') || p?.querySelector('video');
    const ad = p => p.matches('.ad-showing,.ad-interrupting');
    const bridge = () => window.webkit?.messageHandlers?.tvBroHLS;
    let active;

    function matches(p, id) {
        if (!p?.isConnected || p.closest('ytd-miniplayer,ytd-video-preview,#video-preview')) return false;
        const owner = p.closest('ytd-watch-flexy[video-id]');
        const response = p.getPlayerResponse?.(), data = p.getVideoData?.();
        return (!owner || owner.getAttribute('video-id') === id) &&
            (!data?.video_id || data.video_id === id) && !data?.isLive &&
            response?.videoDetails?.videoId === id && !response.videoDetails.isLive &&
            !response.videoDetails.isLiveContent && response.playabilityStatus?.status === 'OK' &&
            !response.streamingData?.licenseInfos && !protectedVideo?.protectedOnly(response, id);
    }

    function candidate(p, id) {
        const state = window[media]?.(id);
        if (!bridge() || !matches(p, id) || !p.getPlayerResponse().streamingData?.adaptiveFormats?.length ||
            !state || state === 'failed' || p.matches('.ytp-error') || main(p)?.error) return;
        // The watch page can briefly have just a progressive 360p URL before
        // attaching the adaptive player. Avoid committing to that reduced menu.
        const levels = p.getAvailableQualityLevels?.();
        if (state === 'attached' || (state === 'ready' && main(p) &&
            Array.isArray(levels) && levels.filter(q => q !== 'auto').length > 1)) return 'original';
        return 'wait';
    }

    function leave() {
        clearInterval(active?.timer);
        clearTimeout(active?.playRetry);
        active = null;
    }

    function current() {
        if (!active || location.pathname !== '/watch') return;
        const ids = new URLSearchParams(location.search).getAll('v');
        if (ids.length !== 1 || ids[0] !== active.id) return;
        const p = document.getElementById('movie_player');
        if (matches(p, active.id) && !ad(p)) return p;
    }

    function post(op, seconds, paused) {
        bridge()?.postMessage({op, videoID: active.id, seconds, paused})?.catch(() => {});
    }

    function handoff(p, paused) {
        if (!active || active.failed || document.hidden || !p || ad(p)) return;
        active.failed = true;
        clearInterval(active.timer);
        // Only use the confirmed content clock. An initialization time, a
        // preview or the position of a speculative seek can belong elsewhere.
        post('fallback', active.seconds ?? active.start, paused || !active.requested);
    }

    function pause(p) {
        p.pauseVideo?.();
        const v = main(p);
        if (v && !v.paused) v.pause();
    }

    function applyStart(p) {
        if (active.pending == null || ad(p)) return;
        const start = active.pending;
        active.pending = null;
        if (Math.abs((main(p)?.currentTime || 0) - start) >= 1) p.seekTo?.(start, true);
        // A seek during the preroll-to-content transition may set WebKit's
        // playPending flag on an otherwise paused, restored tab.
        if (!active.requested) pause(p);
    }

    function check() {
        const p = current();
        if (!p || document.hidden || active.failed) return;
        applyStart(p);
        const v = main(p), state = p.getPlayerState?.();
        if (state === 0 || v?.ended) { clearInterval(active.timer); return; }
        if (window[media]?.(active.id) === 'failed' || p.matches('.ytp-error') ||
            (v?.error && v.error.code !== 1)) {
            handoff(p, state === 2 || !active.requested);
            return;
        }
        // Do not count time waiting for a user, a pause or a preroll.
        if (state === 2 || state === 5 || (!active.requested && state !== 1 && state !== 3)) {
            clearInterval(active.timer);
            active.timer = null;
            return;
        }
        if (v?.videoWidth && v.readyState >= 2 && v.currentTime > 0 && !v.paused && !v.seeking) {
            clearInterval(active.timer);
            return;
        }
        if (++active.wait >= 15) handoff(p, false);
    }

    function begin(p, id, requested, resume, linkStart) {
        leave();
        const response = p.getPlayerResponse();
        const duration = Number(response.videoDetails.lengthSeconds);
        const start = resume || linkStart;
        const seconds = start >= 0 && start < duration ? start : 0;
        const config = response.playerConfig?.playbackStartConfig;
        const saved = Math.floor(config?.startSeconds ?? config?.startPosition?.streamTimeMillis / 1000);
        const fallback = start < 0 && saved > 0 && saved < duration ? saved : seconds;
        active = {id, requested, start: fallback, wait: 0, last: 0,
                  pending: start >= 0 && start < duration ? start : null};
        if (requested) active.timer = setInterval(check, 1000);
        // A restored tab is cued. Only a selection of this exact video
        // authorizes us to press Play, never a title/toolbar refresh.
        if (!requested) pause(p);
        applyStart(p);
        if (requested && !document.hidden && p.getPlayerState?.() !== 1) p.playVideo?.();
    }

    function observe(event) {
        if (!active || active.failed) return;
        const p = current(), v = event.target;
        if (!p || v !== main(p) || v.duration === Infinity) return;
        if (event.type === 'error') { check(); return; }
        if (active.pending != null) {
            if (event.type !== 'pause') applyStart(p);
            return;
        }
        if (event.type === 'play' || event.type === 'playing') {
            // YouTube can queue Play after an initial seek. Only an explicit
            // Play action may start a tab restored from the saved session.
            if (!active.requested) { pause(p); return; }
            if (event.type === 'playing') clearTimeout(active.playRetry);
            active.finished = false;
            if (!active.timer) active.timer = setInterval(check, 1000);
        }
        const ended = v.ended || p.getPlayerState?.() === 0;
        if (active.finished || window[Symbol.for('com.hhq365.tvbro.pendingPosition')]?.(v)) return;
        if (!ended && (v.error || v.seeking || v.readyState < 2 || !Number.isFinite(v.duration) ||
            !Number.isFinite(v.currentTime) || v.currentTime < 1 || v.currentTime >= v.duration)) return;
        if (event.type === 'playing' || (event.type === 'timeupdate' && v.videoWidth && !v.paused))
            clearInterval(active.timer);
        active.seconds = ended ? 0 : Math.floor(v.currentTime + 1e-6);
        const now = performance.now();
        if (!ended && event.type === 'timeupdate' && now - active.last < 2000) return;
        active.last = now;
        post('position', active.seconds, ended || v.paused);
        if (ended) {
            clearInterval(active.timer);
            active.timer = null;
            active.finished = true;
            active.wait = 0;
        }
    }
    for (const event of ['play', 'playing', 'loadedmetadata', 'pause', 'timeupdate', 'ended', 'error'])
        document.addEventListener(event, observe, true);
    document.addEventListener('tvbro-watch-failed', ({detail}) => {
        if (active && detail?.videoID === active.id && window[media]?.(active.id) === 'failed')
            handoff(current(), !!detail.paused);
    });
    function suspend() {
        if (!active) return;
        clearTimeout(active.playRetry);
        clearInterval(active.timer);
        active.timer = null;
        active.requested = false;
        active.wait = 0;
    }
    function userPlay() {
        if (!active || active.failed) return;
        active.requested = true;
        clearTimeout(active.playRetry);
        const p = current();
        // Auto can replace a cued decoder immediately after a preroll and
        // lose the first Play. Retry only an explicit Play on that title.
        if (p?.getPlayerState?.() !== -1 || !main(p)?.paused) return;
        active.playRetry = setTimeout(() => {
            if (!document.hidden && !active.failed && current() === p &&
                p.getPlayerState?.() === -1 && main(p)?.paused) p.playVideo?.();
        }, 1000);
    }
    document.addEventListener('click', event => {
        if (event.target.closest?.('#movie_player .ytp-play-button,#movie_player .ytp-large-play-button,#movie_player video'))
            userPlay();
    }, true);
    window[Symbol.for('com.hhq365.tvbro.watchPage')] = {candidate, begin, leave, userPlay, suspend};
})();

// The foreground embed and watch page have separate JS contexts. Keep only
// this visit's last confirmed position, never a reference to an old player.
(() => {
    if (!['https://www.youtube.com', 'https://youtube.com', 'https://m.youtube.com'].includes(location.origin)) return;
    const cover = window[Symbol.for('com.hhq365.tvbro.watchCover')];
    const protection = window[Symbol.for('com.hhq365.tvbro.protection')];
    let session;

    function watch(id) {
        const url = new URL(location.href), ids = url.searchParams.getAll('v');
        return url.pathname === '/watch' && !url.username && !url.password && ids.length === 1 && ids[0] === id;
    }

    function current(id) {
        const root = document.querySelector('ytd-watch-flexy[video-id=' + CSS.escape(id) + ']') || document;
        const p = [...root.querySelectorAll('#movie_player')].find(el =>
            !el.closest('ytd-miniplayer,ytd-video-preview,#video-preview,yt-lockup-view-model,ytd-rich-item-renderer'));
        const owner = p?.closest('ytd-watch-flexy[video-id]');
        const data = p?.getVideoData?.(), response = p?.getPlayerResponse?.();
        const ids = [data?.video_id, response?.videoDetails?.videoId];
        if (!p || (owner && owner.getAttribute('video-id') !== id) ||
            !ids.includes(id) || ids.some(value => value && value !== id)) return;
        const v = p.querySelector('video.html5-main-video') || p.querySelector('video');
        return {p, v, data, response};
    }

    function pause({p, v}) {
        try { p.pauseVideo?.(); } catch {}
        if (v && !v.paused) v.pause();
    }

    function commit() {
        const {id, time, ended} = session;
        if (time == null || !watch(id) || session.href !== location.href || session.applied === time) return;
        const player = current(id);
        if (!player) return;
        const {p, v, data, response} = player, details = response?.videoDetails;
        if (p.matches('.ad-showing,.ad-interrupting') || data?.isLive || details?.isLive || details?.isLiveContent ||
            (response?.playabilityStatus?.status && response.playabilityStatus.status !== 'OK') ||
            response?.streamingData?.licenseInfos || protection?.protectedOnly(response, id) ||
            p.getPlayerState?.() === 1 || (v && !v.paused)) return;
        const duration = v?.duration || p.getDuration?.() || Number(details?.lengthSeconds);
        if (!Number.isFinite(duration) || duration <= 0 || time > duration + 2 || (ended && time < duration - 2)) return;
        const target = ended ? duration : Math.min(time, duration);
        // YouTube treats seekTo(..., false) as scrubbing. It can change
        // the displayed position without moving the decoder. Commit once
        // on exit and keep the page paused even if a segment is requested.
        try {
            if (typeof p.seekTo === 'function') p.seekTo(target, true);
            else if (v?.readyState >= 1) v.currentTime = target;
            else return;
            session.applied = time;
        } catch {
            // A failed watch decoder may have already detached its media.
        } finally {
            pause(player);
        }
    }

    function leave() {
        if (!session) return;
        try { commit(); } finally { session = null; }
    }

    window[Symbol.for('com.hhq365.tvbro.handoff')] = (id, token, action, time, ended) => {
        if (action === 'take') {
            if (!cover || !watch(id)) return;
            session = {id, token, href: location.href};
            window[Symbol.for('com.hhq365.tvbro.watchPage')]?.leave();
            cover(true);
            const player = current(id);
            if (player) pause(player);
            return;
        }
        if (!session || session.id !== id || session.token !== token || !watch(id) || session.href !== location.href) return;
        if (Number.isFinite(time) && time >= 0 && time <= 2147483647) {
            session.time = time;
            session.ended = ended;
        }
        if (action === 'sync') commit();
        if (action === 'release') leave();
    };
    // Same-document YouTube links can change the video before the native
    // URL observer fires. Flush the old title while the DOM still matches.
    document.addEventListener('yt-navigate-start', leave, true);
    addEventListener('pagehide', leave);
    addEventListener('popstate', () => {
        if (session && session.href !== location.href) session = null;
    });
})();
