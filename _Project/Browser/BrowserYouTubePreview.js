// A virtual cursor does not generate mouseenter. Let YouTube decide whether
// this card has an inline preview, keeping the regular watch link underneath.
(() => {
    if (!['https://www.youtube.com', 'https://youtube.com', 'https://m.youtube.com'].includes(location.origin)) return;

    const cards = 'ytd-rich-item-renderer,ytd-video-renderer,ytd-playlist-video-renderer,ytm-video-with-context-renderer';
    const overlay = '#video-preview,ytd-video-preview,#inline-preview-player';
    const style = document.createElement('style');
    style.textContent = `:is(${overlay}),:is(${overlay}) *{pointer-events:none!important}`;
    let pending, active, requested = false;

    function watchLink(element) {
        const link = element?.closest('a[href]');
        if (link?.ownerDocument !== document || link.origin !== location.origin || link.pathname !== '/watch'
            || link.username || link.password || !link.closest(cards)) return;
        const ids = new URL(link.href).searchParams.getAll('v');
        if (ids.length === 1 && /^[\w-]{11}$/.test(ids[0])) return link;
    }

    // The preview node may be reused, or created after the cursor has left.
    function silence(media) {
        if (!media.muted) media.muted = true;
        if (!active && !media.paused) media.pause();
    }
    function guard({target}) {
        if (requested && target instanceof HTMLMediaElement && target.closest(overlay)) silence(target);
    }
    for (const type of ['loadstart', 'play', 'playing', 'volumechange']) document.addEventListener(type, guard, true);

    function send({path, x, y}, entering) {
        const emit = (node, type, bubbles) => node.dispatchEvent(new MouseEvent(type, {
            view: window, clientX: x, clientY: y, bubbles, composed: true
        }));
        emit(path[0], entering ? 'mouseover' : 'mouseout', true);
        // mouseenter/leave do not bubble. YouTube listens at different levels
        // on the search results and the home grid.
        if (entering) {
            for (const node of [...path].reverse()) emit(node, 'mouseenter', false);
            emit(path[0], 'mousemove', true);
        } else {
            for (const node of path) emit(node, 'mouseleave', false);
        }
    }

    function cancel() {
        clearTimeout(pending);
        if (!active) return;
        const previous = active;
        active = null;
        document.querySelectorAll(`:is(${overlay}) :is(video,audio)`).forEach(silence);
        send(previous, false);
        style.remove();
    }

    window[Symbol.for('com.hhq365.tvbro.preview')] = (element, x, y) => {
        const link = watchLink(element);
        if (active && link === active.link && link.href === active.href) return;
        cancel();
        if (!link || !Number.isFinite(x) || !Number.isFinite(y)) return;
        const href = link.href, page = location.href;
        pending = setTimeout(() => {
            if (document.hidden || location.href !== page || link.href !== href) return;
            const hit = document.elementFromPoint(x, y);
            if (watchLink(hit) !== link) return;
            const path = [];
            for (let node = hit; node; node = node.parentElement) {
                path.push(node);
                if (node.matches(cards)) break;
            }
            requested = true;
            active = {link, href, path, x, y};
            document.documentElement.append(style);
            document.querySelectorAll(`:is(${overlay}) :is(video,audio)`).forEach(silence);
            send(active, true);
        }, 400);
    };

    addEventListener('scroll', cancel, {passive: true});
    for (const type of ['popstate', 'yt-navigate-start', 'pagehide']) addEventListener(type, cancel);
    document.addEventListener('visibilitychange', cancel);
})();
