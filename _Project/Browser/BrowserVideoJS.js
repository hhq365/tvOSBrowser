// Use the existing Video.js instance. Calling videojs(root) could initialize
// another player and replace the site's media session.
function tvBroVideoJS(root, video) {
    const doc = root.ownerDocument;
    let player;
    try {
        player = root.player || (root.id && doc.defaultView.videojs?.getPlayer?.(root.id));
        if (!player || player.el() !== root || player.isDisposed?.()) return null;
    } catch (_) { return null; }

    function show() {
        player.reportUserActivity?.();
        player.userActive?.(true);
    }
    if (!video) return {show};
    if (root.querySelector('video.vjs-tech') !== video ||
        typeof player.enterFullWindow !== 'function' || typeof player.exitFullWindow !== 'function') return null;

    // Older Video.js releases leave fullscreen state to the caller. Newer
    // releases already update the button and emit the event themselves.
    function syncFullscreen(on) {
        if (typeof player.isFullscreen === 'function' && !!player.isFullscreen() !== on) {
            player.isFullscreen(on);
        }
        if (root.classList.contains('vjs-fullscreen') !== on) player.trigger?.('fullscreenchange');
    }

    const html = doc.documentElement;
    const overflow = html.style.overflow;
    let owned = false, endSession;
    function exit() {
        if (!owned) return;
        owned = false;
        try {
            if (endSession) {
                player.off?.('dispose', endSession);
                player.off?.('exitFullWindow', endSession);
            }
            if (!player.isDisposed?.()) {
                if (player.isFullWindow) player.exitFullWindow();
                syncFullscreen(false);
            }
        } finally {
            // A site can dispose the player before detaching the video.
            root.classList.remove('vjs-fullscreen');
            doc.body?.classList.remove('vjs-full-window');
            if (html.style.overflow === 'hidden') html.style.overflow = overflow;
        }
    }
    function enter(close) {
        try {
            if (player.isFullWindow || player.isFullscreen?.() || doc.body?.classList.contains('vjs-full-window')) {
                return false;
            }
            // requestFullscreen() can select webkitEnterFullscreen on tvOS,
            // which reports success even when the video stays inline.
            owned = true;
            player.enterFullWindow();
            syncFullscreen(true);
            const r = video.getBoundingClientRect();
            if (player.isFullWindow && Math.abs(r.left) <= 1 && Math.abs(r.top) <= 1 &&
                Math.abs(r.width - innerWidth) <= 1 && Math.abs(r.height - innerHeight) <= 1) {
                show();
                // The page can leave full-window mode or replace its player
                // while keeping the same video element in the document.
                endSession = close;
                player.on?.('dispose', close);
                player.on?.('exitFullWindow', close);
                return true;
            }
        } catch (_) { /* Restore this attempt before falling back to page layout. */ }
        try { exit(); } catch (_) { /* The site may have replaced the player. */ }
        return false;
    }
    function control(command, target) {
        if (!owned || player.isDisposed?.()) return false;
        show();
        switch (command) {
            case 'toggle':
                if (typeof player.paused !== 'function' || typeof player.play !== 'function' ||
                    typeof player.pause !== 'function') return false;
                if (player.paused()) player.play()?.catch?.(() => {});
                else player.pause();
                break;
            case 'back': case 'forward':
                if (typeof player.currentTime !== 'function') return false;
                player.currentTime(target);
                break;
            case 'mute':
                if (typeof player.muted !== 'function') return false;
                player.muted(!player.muted());
                break;
            default: return false;
        }
        return true;
    }
    return {show, enter, exit, control};
}

// Video.js 10 puts controls in the skin's open shadow tree, with the media
// slotted into it. The <video-player> provides state but has no layout box.
const tvBroVideoJSMedia = 'video,hls-video,native-hls-video,hlsjs-video';
function tvBroVideoJS10(hit) {
    const owners = 'video-player,live-video-player,div.media-skin.media-container:is([data-preset="video"],[data-preset="live-video"])';
    let owner, control;
    for (let node = hit; node; ) {
        control ||= node.closest('media-fullscreen-button,button.media-fullscreen-button,media-play-button,button.media-play-button,media-time-slider,.media-time-slider');
        owner = node.closest(owners);
        if (owner) break;
        const tree = node.getRootNode();
        node = tree.nodeType === 11 ? tree.host : null;
    }
    if (!owner) return null;
    try {
        // React skins have the same container and controls in the light DOM.
        const html = owner.matches('video-player,live-video-player');
        const store = html ? owner.store : null;
        const container = html ? store?.target?.container : owner;
        if (!container || (html && !container.matches('media-container'))) return null;
        const root = container.closest(owners) === owner ? container : container.getRootNode().host;
        if (root?.closest(owners) !== owner) return null;
        const media = root.querySelectorAll(tvBroVideoJSMedia);
        const video = media[0];
        if (media.length !== 1 || video.closest(owners) !== owner || (html && store.target.media !== video) ||
            typeof video.play !== 'function' || typeof video.pause !== 'function') return null;
        if (control && (!container.contains(control) || control.disabled ||
            control.matches('[disabled],[data-disabled],[aria-disabled="true"],[hidden]'))) control = null;
        function show(x = 0, y = 0) {
            if (typeof store?.toggleControls === 'function') store.toggleControls(true);
            else {
                const win = container.ownerDocument.defaultView;
                container.dispatchEvent(new win.PointerEvent('pointermove', {
                    bubbles: true, pointerType: 'mouse', clientX: x, clientY: y
                }));
            }
        }
        return {root, video, control, show};
    } catch (_) { return null; }
}

// The lightweight v10 HLS engine requires MSE. Only on a user play request,
// let its existing empty <video> handle a plain HLS URL on native-only WebKit.
function tvBroPrepareVideoJSHLS(media) {
    if (media.localName !== 'hls-video' || !media.paused) return;
    const win = media.ownerDocument.defaultView;
    if (win.MediaSource || win.ManagedMediaSource || win.WebKitMediaSource) return;
    const video = media.shadowRoot?.querySelector('video');
    // WebKit can keep the previous currentSrc even after removeAttribute
    // and load(). NETWORK_EMPTY and the actual source nodes tell us more.
    if (!video || video.networkState !== video.NETWORK_EMPTY || video.srcObject || video.mediaKeys || video.readyState ||
        video.hasAttribute('src') || video.querySelector('source') || !video.canPlayType('application/vnd.apple.mpegurl')) return;
    function plainURL() {
        const source = media.source;
        if (!source?.src || source.drm || source.engine) return;
        let url;
        try { url = new URL(source.src, media.baseURI); } catch (_) { return; }
        if (/^https?:$/.test(url.protocol) && /\.m3u8$/i.test(url.pathname)) return url.href;
    }
    const url = plainURL();
    if (!url) return;
    video.src = url;
    // Re-rendering the same source also emits sourcechange. Release only
    // the URL we attached, and only when the site actually changes it.
    media.addEventListener('sourcechange', function changed() {
        const owned = video.getAttribute('src') === url;
        if (owned && plainURL() === url) return;
        media.removeEventListener('sourcechange', changed);
        if (!owned) return;
        video.removeAttribute('src');
        video.load();
    });
    return true;
}

// Slider drags require a real captured pointer. A Select press cannot
// capture one, so seek directly without sending a click to the play surface.
function tvBroSeekVideoJS10({video, control, show}, x) {
    const rect = control.getBoundingClientRect();
    if (!rect.width || !Number.isFinite(video.duration) || video.duration <= 0) return false;
    // The DOM hit test starts with a point in the top window.
    for (let win = control.ownerDocument.defaultView; win !== window && win.frameElement; win = win.parent) {
        x -= win.frameElement.getBoundingClientRect().left;
    }
    const fraction = Math.max(0, Math.min(1, (x - rect.left) / rect.width));
    video.currentTime = fraction * video.duration;
    show();
    return true;
}
