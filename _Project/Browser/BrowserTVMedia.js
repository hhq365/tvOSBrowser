// Evaluated in the page by BrowserTVMedia. Only the command and numeric video ID
// come from the app. Keep the actual media and its playback session in WebKit.
function tvBroMedia(command, id, hit, x) {
    const youtubeSelector = '#movie_player.html5-video-player';
    const youtube = hit?.closest(youtubeSelector);
    // Seek through YouTube to preserve its playback session and ad boundaries.
    function seekYouTube() {
        const bar = hit.closest('.ytp-progress-bar');
        if (!bar) return false;
        if (youtube.matches('.ad-showing,.ad-interrupting') || bar.matches('[aria-disabled="true"]')) return true;
        const duration = youtube.getDuration?.(), rect = bar.getBoundingClientRect();
        if (rect.width && Number.isFinite(duration) && duration > 0 && typeof youtube.seekTo === 'function') {
            const fraction = Math.max(0, Math.min(1, (x - rect.left) / rect.width));
            youtube.seekTo(fraction * duration, true);
            return true;
        }
        return false;
    }
    // Browser fullscreen can leave tvOS in fullscreen state without showing
    // a fullscreen player. Only intercept controls belonging to this media.
    const fullscreenButton = '.dplayer button.dplayer-full-icon, .dplayer button.dplayer-full-in-icon, .video-js .vjs-fullscreen-control';
    if (command === 'playerClick') {
        // The site may have replaced the player between the swipe and Select.
        const active = window[Symbol.for('com.hhq365.tvbro.video')]?.presentation;
        if (!active) return 'exit';
        if (youtube && youtube === active.player) {
            // YouTube can mark its native fullscreen button unavailable on tvOS.
            if (hit.closest('.ytp-fullscreen-button')) return 'exit';
            if (hit.closest(':disabled,[aria-disabled="true"]') || seekYouTube()) return 'ignore';
            return 'click';
        }
        if (!hit || hit.closest(':disabled,[aria-disabled="true"]')) return 'ignore';
        const root = hit.closest('.dplayer,.video-js');
        const modern = root ? null : tvBroVideoJS10(hit);
        if ((root || modern?.root) !== active.player) return 'ignore';
        if (hit.closest(fullscreenButton) || modern?.control?.matches('media-fullscreen-button,button.media-fullscreen-button')) return 'exit';
        if (modern?.control?.matches('media-time-slider,.media-time-slider')) {
            tvBroSeekVideoJS10(modern, x);
            return 'ignore';
        }
        return 'click';
    }
    let controlVideo;
    if (command === 'selectControl') {
        if (youtube) {
            if (seekYouTube()) return 'inline';
            if (!hit.closest('.ytp-fullscreen-button')) return '0';
            controlVideo = youtube.querySelector('video.html5-main-video') || youtube.querySelector('video');
            if (!controlVideo) return '0';
        } else if (hit?.closest('.dplayer,.video-js')) {
            const button = hit.closest(fullscreenButton);
            if (!button || button.disabled || button.matches('[aria-disabled="true"]')) return '0';
            const player = button.closest('.dplayer,.video-js');
            controlVideo = player.matches('.video-js') ? player.querySelector('video.vjs-tech') :
                player.querySelector('video.dplayer-video-current') || player.querySelector('video');
            if (!controlVideo || controlVideo.closest('.dplayer,.video-js') !== player) return '0';
        } else {
            const modern = tvBroVideoJS10(hit);
            if (!modern) return '0';
            if (modern.control?.matches('media-time-slider,.media-time-slider')) {
                return tvBroSeekVideoJS10(modern, x) ? 'inline' : '0';
            }
            // During failed MSE startup the skin can hide its Play button
            // and leave only the HLS component's empty video surface.
            if (modern.control?.matches('media-play-button,button.media-play-button') ||
                (hit.localName === 'video' && hit.getRootNode().host === modern.video)) {
                if (!tvBroPrepareVideoJSHLS(modern.video)) return '0';
                // Attaching the native source can already start autoplay.
                // A second toggle from the button would immediately pause it.
                modern.video.play().catch(() => {});
                return 'inline';
            }
            if (!modern.control) return '0';
            controlVideo = modern.video;
        }
    }
    const key = Symbol.for('com.hhq365.tvbro.video');
    const state = window[key] || (window[key] = {ids: new WeakMap(), next: Date.now(), selected: 0});
    if (command === 'playerControls') return state.presentation?.adapter || state.presentation?.show ? '1' : '0';
    const videos = [];
    function collect(doc) {
        if (!doc) return;
        for (const v of doc.querySelectorAll(tvBroVideoJSMedia)) {
            if (v.localName === 'video' || tvBroVideoJS10(v)?.video === v) videos.push(v);
        }
        for (const frame of doc.querySelectorAll('iframe,frame')) {
            try { collect(frame.contentDocument); } catch (_) { /* Cross-origin frame */ }
        }
    }
    function uid(v) {
        if (!state.ids.has(v)) state.ids.set(v, ++state.next);
        return state.ids.get(v);
    }
    const playing = v => !v.paused && !v.ended;
    function bestVideo() {
        let best = null, score = -1;
        for (const v of videos) {
            // Video.js media components use display:contents.
            const r = (v.localName === 'video' ? v : tvBroVideoJS10(v)?.root || v).getBoundingClientRect();
            const area = Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0)) *
                         Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0));
            const value = area + (playing(v) ? innerWidth * innerHeight + 1 : 0);
            if (value > score) { best = v; score = value; }
        }
        return best;
    }

    // Prefer a single-video player with its own captions and controls. Never
    // enlarge a page-wide feed or move the video into another DOM subtree.
    function playerFor(video) {
        const watchPlayer = video.closest(youtubeSelector);
        if (watchPlayer) return watchPlayer;
        const rect = video.getBoundingClientRect();
        let player = video;
        let node = video.parentElement;
        for (let depth = 0; node && depth < 6; depth++, node = node.parentElement) {
            if (node.matches('body,html')) break;
            const box = node.getBoundingClientRect();
            if (rect.width && rect.height && (box.width > rect.width * 1.5 || box.height > rect.height * 1.5)) break;
            if (node.querySelectorAll('video').length > 1) break;
            const name = node.id + ' ' + node.className + ' ' + node.localName;
            if (/player|video-js|plyr|video[-_]?(?:container|wrapper)/i.test(name)) player = node;
            if (node.querySelector('[class*="caption" i],[class*="subtitle" i],[class*="controls" i],[role="toolbar"],button')) {
                return node;
            }
        }
        return player;
    }

    // Use CSSOM instead of inserting a <style> (often blocked by the site's CSP).
    // Restore exact inline styles when unchanged and keep unrelated site updates.
    function styleForSession(node, rules, cleanup) {
        const style = node.style;
        const original = node.getAttribute('style');
        const saved = [];
        for (const [name, value] of Object.entries(rules)) {
            const old = style.getPropertyValue(name), priority = style.getPropertyPriority(name);
            style.setProperty(name, value, 'important');
            saved.push([name, old, priority, style.getPropertyValue(name)]);
        }
        // Reading the attribute flushes WebKit's pending CSSOM serialization.
        const applied = node.getAttribute('style');
        cleanup.push(() => {
            if (node.getAttribute('style') === applied) {
                if (original === null) node.removeAttribute('style');
                else node.setAttribute('style', original);
                return;
            }
            for (const [name, old, priority, value] of saved) {
                if (style.getPropertyPriority(name) === 'important' && style.getPropertyValue(name) === value) {
                    style.setProperty(name, old, priority);
                }
            }
        });
    }

    function nativeActive(video) {
        const doc = video.ownerDocument;
        return doc.fullscreenElement || doc.webkitFullscreenElement || video.webkitDisplayingFullscreen;
    }
    function exitNative(video) {
        const doc = video.ownerDocument;
        try {
            if (doc.fullscreenElement) doc.exitFullscreen().catch(() => {});
            else if (doc.webkitFullscreenElement) doc.webkitExitFullscreen();
            else if (video.webkitDisplayingFullscreen) video.webkitExitFullscreen();
        } catch (_) { /* The document may already have navigated away. */ }
    }

    function present(video, inPage) {
        const cleanup = [];
        const session = {video, close};
        state.presentation = session;
        function close() {
            if (state.presentation !== session) return;
            state.presentation = null;
            while (cleanup.length) {
                try { cleanup.pop()(); } catch (_) { /* A frame may have navigated. */ }
            }
        }
        function listen(target, name, handler) {
            target.addEventListener(name, handler);
            cleanup.push(() => target.removeEventListener(name, handler));
        }
        const reset = {
            transform: 'none', translate: 'none', rotate: 'none', scale: 'none', perspective: 'none',
            filter: 'none', '-webkit-backdrop-filter': 'none', 'will-change': 'auto', contain: 'none',
            'content-visibility': 'visible', 'clip-path': 'none', clip: 'auto', zoom: '1',
            'transition-property': 'none', 'animation-name': 'none'
        };
        const fill = {
            ...reset, top: '0', left: '0', right: 'auto', bottom: 'auto', width: '100%', height: '100%',
            'min-width': '0', 'min-height': '0', 'max-width': 'none', 'max-height': 'none',
            margin: '0', padding: '0', 'border-width': '0', 'box-sizing': 'border-box',
            'border-radius': '0', 'aspect-ratio': 'auto', visibility: 'visible', opacity: '1', display: 'block'
        };
        const fitVideo = {'object-fit': 'contain', 'object-position': 'center'};
        function expandLayer(target, element) {
            const doc = target.ownerDocument, win = doc.defaultView;
            const x = win.scrollX, y = win.scrollY;
            cleanup.push(() => {
                if (win.scrollX !== x || win.scrollY !== y) win.scrollTo(x, y);
            });
            // A transformed, clipped or contained ancestor otherwise confines a
            // fixed descendant to a small box. Leave siblings in the document.
            for (let node = target.parentElement; node; node = node.parentElement) {
                const root = node === doc.documentElement;
                styleForSession(node, {
                    ...reset, 'z-index': '2147483647', overflow: root ? 'hidden' : 'visible',
                    visibility: 'hidden', 'scroll-behavior': 'auto'
                }, cleanup);
            }
            styleForSession(target, {
                ...fill, position: 'fixed', 'z-index': '2147483647', overflow: 'hidden',
                background: 'black', ...(target === video ? fitVideo : {})
            }, cleanup);
            for (let node = element; node !== target; node = node.parentElement) {
                styleForSession(node, {...fill, position: 'absolute', ...(node === video ? fitVideo : {})}, cleanup);
            }
        }

        // Cancel asynchronous fallback on Back, removal, tab navigation or a
        // second Up. Observe the ancestor chain, not every change on the page.
        const modern = tvBroVideoJS10(video);
        const root = video.closest('.dplayer,.video-js');
        const player = modern?.root || root || playerFor(video);
        session.player = player;
        const layers = [];
        const observer = new MutationObserver(() => {
            if (!player.contains(video) || layers.some(({target}) => !target.isConnected)) close();
        });
        cleanup.push(() => observer.disconnect());
        let element = video;
        while (element) {
            const win = element.ownerDocument.defaultView;
            layers.push({target: element === video ? player : element, element});
            listen(win, 'pagehide', close);
            for (let parent = element.parentNode; parent; parent = parent.parentNode) {
                observer.observe(parent, {childList: true});
            }
            element = win.frameElement;
        }

        let expanded = false;
        function expand() {
            if (state.presentation !== session || expanded) return;
            if (!video.isConnected || nativeActive(video)) return close();
            expanded = true;
            try {
                for (const layer of layers) expandLayer(layer.target, layer.element);
            } catch (_) { close(); }
        }
        // Let the player manage its controls and scroll restoration. A child
        // frame needs the in-page fallback to fill the outer viewport too.
        if (root && layers.length === 1) {
            const adapter = tvBroPagePlayer(root, video);
            if (adapter?.enter(close)) {
                session.adapter = adapter;
                cleanup.push(adapter.exit);
                return;
            }
        }
        if (modern) {
            expand();
            session.show = modern.show;
            modern.show();
            return;
        }
        if (player.matches(youtubeSelector)) {
            const view = player.ownerDocument.defaultView;
            // CSS expansion does not resize the viewport. Ask YouTube to
            // measure its pixel-sized seek bar after both layout changes.
            const resize = () => {
                if (player.isConnected) view.dispatchEvent(new view.Event('resize'));
            };
            cleanup.push(resize);
            expand();
            if (state.presentation !== session) return;
            resize();
            session.show = () => player.dispatchEvent(new view.MouseEvent('mousemove', {
                view, bubbles: true, clientX: view.innerWidth / 2, clientY: view.innerHeight / 2
            }));
            return;
        }
        if (inPage || root) {
            expand();
            // A CSS-expanded player (e.g. inside a frame) still owns its controls.
            if (root) session.show = tvBroPagePlayer(root)?.show;
            return;
        }
        const doc = video.ownerDocument;
        const onNative = () => { if (nativeActive(video)) close(); };
        listen(doc, 'fullscreenchange', onNative);
        listen(doc, 'webkitfullscreenchange', onNative);
        listen(video, 'webkitbeginfullscreen', close);
        listen(doc, 'fullscreenerror', expand);
        listen(doc, 'webkitfullscreenerror', expand);
        // Older WebKit versions may silently ignore a request and return void.
        const timer = setTimeout(expand, 750);
        cleanup.push(() => clearTimeout(timer));
        try {
            const request = video.requestFullscreen || video.webkitRequestFullscreen || video.webkitEnterFullscreen;
            if (!request) return expand();
            const result = request.call(video);
            if (result && result.then) result.then(onNative, expand);
            else onNative();
        } catch (_) { expand(); }
    }

    if (controlVideo) {
        // Preserve playback and target the button's own video.
        if (state.presentation) state.presentation.close();
        present(controlVideo, true);
        return state.presentation ? '1' : '0';
    }
    collect(document);
    const active = state.presentation;
    if (command === 'exit' || (command === 'fullscreen' && active)) {
        if (active) active.close();
        const current = active?.video || videos.find(nativeActive);
        if (current) exitNative(current);
        return '1';
    }
    if (!videos.length) return '0';
    if (command === 'has') return '1';
    if (command === 'list') return JSON.stringify(videos.map(v => {
        const source = v.querySelector('source[src]');
        const url = v.currentSrc || v.src || (source && source.src) || '';
        return {
            id: uid(v), playing: playing(v),
            title: (v.title || v.getAttribute('aria-label') || v.ownerDocument.title || 'Video').slice(0, 120),
            url: /^https?:[/][/]/i.test(url) ? url : '',
            duration: v.duration === Infinity ? 'Live' : Number.isFinite(v.duration) ?
                Math.floor(v.duration / 60) + ':' + String(Math.floor(v.duration) % 60).padStart(2, '0') : ''
        };
    }));

    let video = videos.find(v => uid(v) === (id || state.selected));
    if (id && !video) return '0';
    if (!id && active) video = active.video;
    if (!video) video = bestVideo();
    const adapter = active?.adapter;
    const player = video.closest(youtubeSelector);
    const watch = player?.playVideo && player.pauseVideo && window[Symbol.for('com.hhq365.tvbro.watchPage')];
    function play() {
        if (watch) {
            watch.userPlay();
            player.playVideo();
        } else {
            tvBroPrepareVideoJSHLS(video);
            video.play().catch(() => {});
        }
    }
    try {
        if (command === 'select' || (command === 'expand' && id)) {
            if (active) active.close();
            state.selected = uid(video);
            for (const v of videos) if (v !== video && playing(v)) v.pause();
            if (!playing(video)) play();
        }
        if (command !== 'expand') active?.show?.();
        switch (command) {
            case 'toggle':
                if (adapter?.control(command)) break;
                if (!playing(video)) play();
                else if (watch) player.pauseVideo();
                else video.pause();
                break;
            case 'back': case 'forward': {
                const ranges = video.seekable;
                const lo = ranges.length ? ranges.start(0) : 0;
                const hi = ranges.length ? ranges.end(ranges.length - 1) : video.duration;
                const target = video.currentTime + (command === 'back' ? -10 : 10);
                const time = Math.max(lo, Number.isFinite(hi) ? Math.min(hi, target) : target);
                if (!adapter?.control(command, time)) video.currentTime = time;
                break;
            }
            case 'mute':
                if (!adapter?.control(command)) video.muted = !video.muted;
                break;
            case 'fullscreen': case 'expand':
                if (active) active.close();
                if (nativeActive(video)) {
                    if (command === 'fullscreen') exitNative(video);
                } else {
                    present(video, command === 'expand');
                }
                break;
        }
    } catch (_) {
        if (state.presentation) state.presentation.close();
        return '0';
    }
    return '1';
}
