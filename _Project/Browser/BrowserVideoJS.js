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
