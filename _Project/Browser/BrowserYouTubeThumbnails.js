// YouTube starts eager image downloads even for cards that a fast swipe has
// already passed. Defer new card URLs before WebKit queues the requests.
(() => {
    if (!['https://www.youtube.com', 'https://youtube.com', 'https://m.youtube.com'].includes(location.origin)
        || !window.IntersectionObserver) return;

    const proto = HTMLImageElement.prototype;
    const src = Object.getOwnPropertyDescriptor(proto, 'src');
    if (!src?.configurable || !src.set) return;

    const waiting = new WeakMap();
    const visible = new Set();
    let active = 0, idleTimer = 0;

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
        for (const img of visible) {
            if (active >= 6) break;
            const url = waiting.get(img);
            visible.delete(img);
            waiting.delete(img);
            viewport.unobserve(img);
            if (url && img.isConnected && !img.hasAttribute('src') && !img.srcset) load(img, url);
        }
    }

    const viewport = new IntersectionObserver(entries => {
        for (const {target: img, isIntersecting} of entries) {
            if (isIntersecting) visible.add(img);
            else visible.delete(img);
        }
        drain();
    });

    function setThumbnail(url) {
        if (typeof url === 'string' && /^https:\/\/i[0-9]?\.ytimg\.com\/vi(?:_webp)?\//.test(url)
            && this.isConnected && !this.hasAttribute('src') && !this.srcset
            && this.closest('ytd-rich-item-renderer,ytd-video-renderer,ytm-video-with-context-renderer')) {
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
    }
    addEventListener('scroll', () => {
        if (!idleTimer) {
            if (!/^\/(?:$|results$|playlist$|feed(?:\/|$)|@|channel\/|c\/|user\/)/.test(location.pathname)) return;
            const current = Object.getOwnPropertyDescriptor(proto, 'src');
            if (!current?.configurable || current.set !== src.set) return;
            Object.defineProperty(proto, 'src', {...src, set: setThumbnail});
        }
        clearTimeout(idleTimer);
        idleTimer = setTimeout(restore, 300);
    }, {passive: true});
})();
