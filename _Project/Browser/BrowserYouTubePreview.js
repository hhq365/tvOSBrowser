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

    // Read only the selected card, before YouTube recycles it during navigation.
    // The title and thumbnail can point to the same video with different data.
    window[Symbol.for('com.hhq365.tvbro.cardResume')] = element => {
        try {
            const link = watchLink(element);
            if (!link) return;
            const url = new URL(link.href), video = url.searchParams.get('v');
            if (url.searchParams.has('t') || url.searchParams.has('start')) return;
            const card = link.closest(cards);
            const model = card.data ?? card.closest('ytd-rich-item-renderer')?.data;
            const data = model?.content?.videoRenderer ?? model?.content?.lockupViewModel ?? model;
            if (data?.videoId && data.videoId !== video) return;
            const endpoints = [link.data?.watchEndpoint, data?.navigationEndpoint?.watchEndpoint,
                data?.rendererContext?.commandContext?.onTap?.innertubeCommand?.watchEndpoint];
            if (endpoints.some(ep => ep?.videoId && ep.videoId !== video)) return;
            for (const ep of endpoints) {
                if (ep?.videoId !== video) continue;
                const response = ep.unserializedPrefetchData?.playerResponse;
                const config = response?.videoDetails?.videoId === video && response.playerConfig?.playbackStartConfig;
                const seconds = Number(ep.startTimeSeconds ?? config?.startSeconds
                    ?? Math.floor(config?.startPosition?.streamTimeMillis / 1000));
                if (Number.isSafeInteger(seconds) && seconds > 0) return {video, seconds};
            }

            const overlay = data?.thumbnailOverlays?.find(item => item.thumbnailOverlayResumePlaybackRenderer);
            let percent = overlay?.thumbnailOverlayResumePlaybackRenderer.percentDurationWatched;
            if (percent == null) {
                // The modern watched bar is a full-width track. Only its colored
                // segment measures progress. Ignore preview and player seek bars.
                const track = '.ytThumbnailOverlayProgressBarHostWatchedProgressBar';
                const bar = card.querySelector('ytd-thumbnail-overlay-resume-playback-renderer #progress,'
                    + track + ' .ytThumbnailOverlayProgressBarHostWatchedProgressBarSegment');
                if (!bar || bar.closest(cards) !== card) return;
                const anchor = bar.closest('a[href]');
                if (anchor && !watchLink(anchor, video)) return;
                const width = bar.getBoundingClientRect().width;
                const total = (bar.closest(track) || bar.parentElement).getBoundingClientRect().width;
                if (width > 0 && total > width) percent = Math.round(width * 100 / total);
            }
            if (Number.isInteger(percent) && percent > 0 && percent < 100) return {video, percent};
        } catch {
            // Missing or changing renderer data must never block the click.
        }
    };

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
