// YouTube starts eager image downloads even for cards that a fast swipe has
// already passed. Defer new card URLs before WebKit queues the requests.
(() => {
    if (!['https://www.youtube.com', 'https://youtube.com', 'https://m.youtube.com'].includes(location.origin)
        || !window.IntersectionObserver) return;

    const proto = HTMLImageElement.prototype;
    const src = Object.getOwnPropertyDescriptor(proto, 'src');
    if (!src?.configurable || !src.set) return;

    const listPath = /^\/(?:$|results$|playlist$|feed(?:\/|$)|@|channel\/|c\/|user\/)/;
    const cards = 'ytd-rich-item-renderer,ytd-video-renderer,ytd-playlist-video-renderer,ytm-video-with-context-renderer,yt-lockup-view-model';
    const waiting = new WeakMap();
    const visible = new Map();
    let active = 0, idleTimer = 0, dwellTimer = 0;

    function load(img, url) {
        active++;
        const finish = () => {
            clearTimeout(timeout);
            img.removeEventListener('load', finish);
            img.removeEventListener('error', finish);
            active--;
            drain();
        };
        // Detached cards and abandoned requests may never deliver either event.
        const timeout = setTimeout(finish, 8000);
        img.addEventListener('load', finish);
        img.addEventListener('error', finish);
        src.set.call(img, url);
    }

    function drain() {
        clearTimeout(dwellTimer);
        if (!listPath.test(location.pathname)) return;
        for (const [img, entered] of visible) {
            if (active >= (idleTimer ? 2 : 6)) break;
            // Skip cards that merely cross the viewport during a flick. On a
            // long, slow scroll, let cards load after half a second in view.
            // Map order lets one timer serve all cards, oldest first.
            if (idleTimer) {
                const remaining = entered + 500 - performance.now();
                if (remaining > 0) {
                    dwellTimer = setTimeout(drain, Math.ceil(remaining));
                    break;
                }
            }
            const url = waiting.get(img);
            visible.delete(img);
            waiting.delete(img);
            viewport.unobserve(img);
            if (url && img.isConnected && !img.hasAttribute('src') && !img.srcset) load(img, url);
        }
    }

    const viewport = new IntersectionObserver(entries => {
        const now = performance.now();
        for (const {target: img, isIntersecting} of entries) {
            if (isIntersecting && waiting.has(img)) visible.set(img, now);
            else visible.delete(img);
        }
        drain();
    });

    function setThumbnail(url) {
        if (typeof url === 'string' && /^https:\/\/i[0-9]?\.ytimg\.com\/vi(?:_webp)?\//.test(url)
            && this.isConnected && !this.hasAttribute('src') && !this.srcset
            && listPath.test(location.pathname) && this.closest(cards)) {
            waiting.set(this, url);
            viewport.observe(this);
            return;
        }
        if (waiting.delete(this)) {
            viewport.unobserve(this);
            visible.delete(this);
        }
        src.set.call(this, url);
    }

    // Only intercept assignments during list scrolling. Leave the initial page,
    // player, avatars, and images that already have a source alone.
    function restore() {
        idleTimer = 0;
        if (Object.getOwnPropertyDescriptor(proto, 'src')?.set === setThumbnail) {
            Object.defineProperty(proto, 'src', src);
        }
        drain();
    }
    // A same-document Back can reveal the previous grid without a scroll.
    addEventListener('yt-navigate-finish', drain);
    addEventListener('scroll', () => {
        if (!idleTimer) {
            if (!listPath.test(location.pathname)) return;
            const current = Object.getOwnPropertyDescriptor(proto, 'src');
            if (!current?.configurable || current.set !== src.set) return;
            Object.defineProperty(proto, 'src', {...src, set: setThumbnail});
        }
        clearTimeout(idleTimer);
        idleTimer = setTimeout(restore, 300);
    }, {passive: true});
})();
