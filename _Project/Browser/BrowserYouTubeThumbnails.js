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
    const thumbnailURL = /^https:\/\/i[0-9]?\.ytimg\.com\/vi(?:_webp)?\//;
    let active = 0, idleTimer = 0, dwellTimer = 0, releaseTimer = 0, conserveUntil = 0;

    // The signed-in home feed keeps old cards in the DOM. Let WebKit drop
    // decoded covers and channel icons. Leave the account avatar alone.
    // Restore well before they scroll back into view, from cache if possible.
    const channelIcon = /^https:\/\/yt3\.(?:ggpht|googleusercontent)\.com\//;
    function homeImage(img) {
        if (img.srcset || img.closest('picture')) return false;
        if (thumbnailURL.test(img.src)) return img.closest('ytd-browse[page-subtype=home] ytd-rich-item-renderer');
        return channelIcon.test(img.src) &&
            img.closest('ytd-browse[page-subtype=home] ytd-rich-item-renderer > yt-lockup-view-model');
    }
    const parked = new WeakMap();
    const nearby = new IntersectionObserver(entries => {
        for (const {target: img, isIntersecting} of entries) {
            const saved = parked.get(img);
            if (isIntersecting) {
                if (!saved) continue;
                parked.delete(img);
                if (!img.hasAttribute('src') && !img.srcset && !waiting.has(img))
                    src.set.call(img, saved);
                continue;
            }
            if (saved || !img.isConnected || !img.complete || !homeImage(img)) continue;
            parked.set(img, img.src);
            img.removeAttribute('src');
        }
    }, {rootMargin: '500px 0px'});
    document.addEventListener('load', ({target: img}) => {
        if (!(img instanceof HTMLImageElement) || location.pathname !== '/' || !homeImage(img)) return;
        parked.delete(img);
        // A recycled image can finish loading another URL while still offscreen.
        // Observe it afresh even when its intersection has never changed.
        nearby.unobserve(img);
        nearby.observe(img);
    }, true);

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
        const limit = idleTimer ? 2 : (performance.now() < conserveUntil ? 3 : 6);
        for (const [img, entered] of visible) {
            if (active >= limit) break;
            // At three screens per second a whole row can leave the screen
            // in under 500ms. Start visible grid covers before that happens.
            if (idleTimer) {
                const dwell = img.closest('ytd-rich-grid-renderer') ? 100 : 500;
                const remaining = entered + dwell - performance.now();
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
        for (const {target: img, isIntersecting, time} of entries) {
            if (isIntersecting && waiting.has(img)) visible.set(img, time);
            else visible.delete(img);
        }
        drain();
    });

    function setThumbnail(url) {
        parked.delete(this);
        if (typeof url === 'string' && thumbnailURL.test(url)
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

    // A continuation often arrives after scrolling stops at the last row.
    // Load visible cards promptly, but keep late offscreen images deferred.
    function restore() {
        releaseTimer = 0;
        conserveUntil = 0;
        if (Object.getOwnPropertyDescriptor(proto, 'src')?.set === setThumbnail) {
            Object.defineProperty(proto, 'src', src);
        }
    }
    function settled() {
        idleTimer = 0;
        releaseTimer = setTimeout(restore, Math.max(2200, conserveUntil - performance.now()));
        drain();
    }
    function intercept() {
        const current = Object.getOwnPropertyDescriptor(proto, 'src');
        if (current?.set === setThumbnail) return true;
        if (!current?.configurable || current.set !== src.set) return false;
        Object.defineProperty(proto, 'src', {...src, set: setThumbnail});
        return true;
    }

    // A replacement home page may start a whole batch of image decodes
    // before the first scroll. Use the visible-only queue from the outset.
    window[Symbol.for('com.hhq365.tvbro.deferCovers')] = milliseconds => {
        if (location.pathname !== '/' || !Number.isFinite(milliseconds) || milliseconds <= 0 || !intercept()) return;
        conserveUntil = performance.now() + Math.min(60000, milliseconds);
        clearTimeout(releaseTimer);
        if (!idleTimer) releaseTimer = setTimeout(restore, conserveUntil - performance.now());
    };
    // A same-document Back can reveal the previous grid without a scroll.
    addEventListener('yt-navigate-finish', () => {
        if (location.pathname !== '/' && conserveUntil) {
            conserveUntil = 0;
            clearTimeout(releaseTimer);
            if (!idleTimer) restore();
        }
        if (listPath.test(location.pathname)) return drain();
        clearTimeout(idleTimer);
        clearTimeout(releaseTimer);
        idleTimer = 0;
        restore();
    });
    addEventListener('scroll', () => {
        if (!listPath.test(location.pathname)) return;
        if (!idleTimer && !releaseTimer && !intercept()) return;
        clearTimeout(releaseTimer);
        releaseTimer = 0;
        clearTimeout(idleTimer);
        idleTimer = setTimeout(settled, 300);
    }, {passive: true});
})();
