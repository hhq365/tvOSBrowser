// Manage the original player when YouTube explicitly disallows embedding.
// Ordinary videos use the embed and the separate position handoff below.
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
        clearInterval(active.timer);
        active.timer = null;
        // Keep tracking the page if its decoder recovers. Only retry in
        // the embed if a subsequent response explicitly allows it.
        if (p.getPlayerResponse()?.playabilityStatus?.playableInEmbed !== true) return;
        active.failed = true;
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
        if (!matches(p, id)) return;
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
    window[Symbol.for('com.hhq365.tvbro.watchPage')] = {
        begin, leave, userPlay, suspend,
        finishedVideoID: () => active?.finished ? active.id : null
    };
})();

// The foreground embed and watch page have separate JS contexts. Keep only
// this visit's last confirmed position, never a reference to an old player.
(() => {
    if (!['https://www.youtube.com', 'https://youtube.com', 'https://m.youtube.com'].includes(location.origin)) return;
    const cover = window[Symbol.for('com.hhq365.tvbro.watchCover')];
    const protection = window[Symbol.for('com.hhq365.tvbro.protection')];
    let session;

    // YouTube can update a fragment or tracking parameter without changing
    // playback. Only the same video and explicit start may share a handoff.
    function watchKey(id) {
        const url = new URL(location.href), ids = url.searchParams.getAll('v');
        if (url.pathname !== '/watch' || url.username || url.password || ids.length !== 1 || ids[0] !== id) return;
        return JSON.stringify([id, url.searchParams.getAll('t'), url.searchParams.getAll('start')]);
    }

    function matchesSession() {
        return session && session.key === watchKey(session.id);
    }

    function watchID(url) {
        if (!url) return;
        try {
            const page = new URL(url, document.baseURI), ids = page.searchParams.getAll('v');
            if (page.origin === location.origin && !page.username && !page.password && page.pathname === '/watch' &&
                ids.length === 1 && /^[\w-]{11}$/.test(ids[0])) return ids[0];
        } catch {}
    }

    // WebKit's toolbar history can skip a video after a navigation without a
    // user gesture. The Navigation API exposes the immediate same-origin entries.
    window[Symbol.for('com.hhq365.tvbro.watchHistory')] = () => {
        const nav = window.navigation, current = nav?.currentEntry;
        if (!current) return;
        const id = watchID(location.href), entries = nav.entries();
        function anotherVideo(entry) {
            const other = watchID(entry?.url);
            return !!other && other !== id;
        }
        return {back: !!id && anotherVideo(entries[current.index - 1]), forward: anotherVideo(entries[current.index + 1])};
    };

    // Preserve the finished entry if YouTube replaces it with a recommendation.
    // A history change alone never authorizes the next player to start.
    function followsCompletion(url) {
        const id = session?.ended && matchesSession() ? session.id :
            window[Symbol.for('com.hhq365.tvbro.watchPage')]?.finishedVideoID?.();
        if (!id || id !== watchID(location.href)) return false;
        const next = watchID(url);
        return next && next !== id;
    }
    const replace = history.replaceState, push = history.pushState;
    history.replaceState = function (state, title, url) {
        const append = this === history && url != null && followsCompletion(url);
        return (append ? push : replace).apply(this, arguments);
    };

    // location.replace() loads a new document without calling replaceState.
    window.navigation?.addEventListener('navigate', event => {
        if (!event.isTrusted || event.navigationType !== 'replace' || event.destination.sameDocument || !event.cancelable ||
            event.defaultPrevented || event.userInitiated || event.formData || event.downloadRequest != null ||
            document.readyState !== 'complete' || !followsCompletion(event.destination.url)) return;
        event.preventDefault();
        location.assign(event.destination.url);
    });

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
        if (time == null || !matchesSession() || session.applied === time) return;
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
            const key = watchKey(id);
            if (!cover || !key) return;
            session = {id, token, key};
            window[Symbol.for('com.hhq365.tvbro.watchPage')]?.leave();
            cover(true);
            const player = current(id);
            if (player) pause(player);
            return;
        }
        if (!matchesSession() || session.id !== id || session.token !== token) return;
        if (Number.isFinite(time) && time >= 0 && time <= 2147483647) {
            session.time = time;
            session.ended = ended;
        }
        if (action === 'sync') commit();
        if (action === 'release') leave();
    };
    // A remote click can trigger YouTube's router before WebKit reports a
    // navigation. Keep the hit element across the asynchronous clock read.
    // Reusing the pointer coordinates could select a different link on reflow.
    let nextTicket = 0;
    window[Symbol.for('com.hhq365.tvbro.watchClick')] = {
        defer(target, click) {
            if (!matchesSession() || !target?.isConnected) return;
            session.pending = null;
            const link = target.closest('a[href]');
            const href = link?.href;
            if (link) {
                if (link.hasAttribute('download') || !/^https?:/.test(href) ||
                    link.getAttribute('href').startsWith('#')) return;
            } else if (!target.closest('[role=link],button[type=submit],form button:not([type]),input[type=submit],' +
                '#search-icon-legacy,.ytSearchboxComponentSearchButton,.ytSuggestionComponentSuggestion,' +
                '[role=listbox] [role=option]')) return;
            const ticket = ++nextTicket;
            const destination = link?.target;
            session.pending = {
                ticket,
                run() {
                    if (target.isConnected && target.closest('a[href]') === link &&
                        link?.href === href && link?.target === destination) click();
                }
            };
            return ticket;
        },
        activate(ticket, dispatch) {
            if (!matchesSession() || session.pending?.ticket !== ticket) return;
            const pending = session.pending;
            session.pending = null;
            // If the last clock read timed out, use the confirmed sample.
            // commit() skips an identical position already applied by sync.
            commit();
            if (dispatch) pending.run();
        }
    };

    // Also flush the last confirmed sample for navigations started by the
    // site itself. A cancelled navigation must leave this session usable.
    document.addEventListener('yt-navigate-start', () => {
        if (session) commit();
    }, true);
    addEventListener('pagehide', leave);
    function discardStaleSession() {
        if (!matchesSession()) session = null;
    }
    addEventListener('popstate', discardStaleSession);
    addEventListener('yt-navigate-finish', discardStaleSession);
})();

// YouTube scrolls the checked row into view, often leaving 2160p above
// the clip when Auto is selected. The remote moves a pointer, not a wheel.
// Keep the site's controls and fit the open list to the player instead.
(() => {
    if (location.origin !== 'https://www.youtube.com') return;
    const selector = '#movie_player .ytp-settings-menu[data-tvbro-fit]';
    const splitMenu = '#movie_player .ytp-settings-menu[data-tvbro-fit="split"]';
    const sheet = document.createElement('style');
    sheet.textContent = `
        ${selector},
        ${selector} .ytp-panel {
            height: var(--tvbro-panel) !important;
            max-height: none !important;
        }
        ${selector} .ytp-panel-menu {
            height: auto !important;
            padding-block: 6px !important;
        }
        ${selector} .ytp-menuitem {
            height: var(--tvbro-row) !important;
        }
        ${splitMenu},
        ${splitMenu} .ytp-panel {
            width: var(--tvbro-width) !important;
        }
        ${splitMenu} .ytp-panel-menu {
            display: grid !important;
            grid-template-columns: repeat(2, minmax(0, 1fr));
        }
        ${splitMenu} .ytp-menuitem {
            display: table !important;
            width: 100% !important;
        }`;

    let popup;
    function stop() {
        resize.disconnect();
        changes.disconnect();
        popup?.removeAttribute('data-tvbro-fit');
        popup = null;
    }
    function fit() {
        const player = popup?.closest('#movie_player');
        if (!player?.isConnected || !popup.offsetWidth || location.pathname !== '/watch') return stop();
        const panel = popup.querySelector('.ytp-panel');
        const list = panel?.querySelector('.ytp-panel-menu');
        const header = panel?.querySelector('.ytp-panel-header');
        const quality = panel?.classList.contains('ytp-quality-menu');
        // Only the main settings page and its quality choices. Captions and
        // playback speed have their own layouts and controls.
        if (!list || (header && !quality)) return popup.removeAttribute('data-tvbro-fit');
        const count = [...list.querySelectorAll(':scope > .ytp-menuitem')].filter(row => row.offsetHeight).length;
        if (!count) return popup.removeAttribute('data-tvbro-fit');

        // Reserve space for the control bar, a top margin and the two 6px
        // list insets. Use two columns before the choices get hard to hit.
        const bottom = parseFloat(getComputedStyle(popup).bottom) || 0;
        const space = Math.min(player.clientHeight, innerHeight, player.getBoundingClientRect().bottom) - bottom - 12;
        const extra = (header?.offsetHeight || 0) + 12;
        const split = quality && space - extra < count * 36 && player.clientWidth >= 420;
        const rows = split ? Math.ceil(count / 2) : count;
        const height = Math.min(48, Math.floor((space - extra) / rows));
        if (height < 24) return popup.removeAttribute('data-tvbro-fit');
        popup.style.setProperty('--tvbro-row', height + 'px');
        popup.style.setProperty('--tvbro-panel', (height * rows + extra) + 'px');
        if (split) popup.style.setProperty('--tvbro-width', Math.min(502, player.clientWidth - 32) + 'px');
        popup.dataset.tvbroFit = split ? 'split' : 'single';
        panel.scrollTop = 0;
    }
    const resize = new ResizeObserver(fit);
    const changes = new MutationObserver(fit);
    addEventListener('pagehide', stop);
    document.addEventListener('yt-navigate-start', stop, true);
    document.addEventListener('click', event => {
        const hit = event.target.closest?.('.ytp-settings-button,.ytp-settings-menu');
        const player = hit?.closest('#movie_player');
        if (!player || location.pathname !== '/watch') return;
        requestAnimationFrame(() => {
            if (!player.isConnected || location.pathname !== '/watch') return;
            const menu = player.querySelector('.ytp-settings-menu');
            if (!menu) return;
            if (!sheet.isConnected) document.head.append(sheet);
            if (menu !== popup) {
                stop();
                popup = menu;
                resize.observe(player);
                resize.observe(menu);
                changes.observe(menu, {childList: true, subtree: true});
            }
            fit();
        });
    }, true);
})();
