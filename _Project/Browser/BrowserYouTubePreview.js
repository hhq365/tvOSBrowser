// Resolve the card without firing hover events in the signed-in watch session.
// The native cursor calls this again after the dwell and while the preview runs.
(() => {
    if (!['https://www.youtube.com', 'https://youtube.com', 'https://m.youtube.com'].includes(location.origin)) return;

    const cards = 'ytd-rich-item-renderer,ytd-video-renderer,ytd-playlist-video-renderer,ytm-video-with-context-renderer,yt-lockup-view-model';
    let current;

    function watchLink(element, expectedID) {
        const link = element?.closest('a[href]');
        if (link?.ownerDocument !== document || link.origin !== location.origin || link.pathname !== '/watch'
            || link.username || link.password || !link.closest(cards)) return;
        const ids = new URL(link.href).searchParams.getAll('v');
        if (ids.length === 1 && /^[\w-]{11}$/.test(ids[0]) && (!expectedID || ids[0] === expectedID)) return link;
    }

    function cancel() { current = null; }

    window[Symbol.for('com.hhq365.tvbro.preview')] = (element, x, y) => {
        if (x !== undefined) {
            const link = watchLink(element);
            current = link && {link, href: link.href, page: location.href, x, y};
            return current?.href;
        }
        if (!current || document.hidden || location.href !== current.page) return;
        const {link, href} = current;
        if (link.href !== href || watchLink(document.elementFromPoint(current.x, current.y)) !== link) return;
        // The title and thumbnail may be different links for the same video.
        const card = link.closest(cards);
        const id = new URL(href).searchParams.get('v');
        const image = [...card.querySelectorAll('a[href] img')].find(img => watchLink(img, id));
        if (!image) return;
        const r = image.getBoundingClientRect();
        const header = document.querySelector('#masthead-container,ytm-mobile-topbar-renderer');
        if (header && r.top < header.getBoundingClientRect().bottom) return;
        return {href, frame: [r.left, r.top, r.width, r.height, innerWidth]};
    };

    addEventListener('scroll', cancel, {passive: true, capture: true});
    for (const type of ['click', 'popstate', 'yt-navigate-start', 'pagehide', 'visibilitychange']) {
        addEventListener(type, cancel, true);
    }
})();
