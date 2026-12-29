// The watch page owns protected playback, including any FairPlay negotiation.
// Only inspect the current title's format labels. Never handle keys or media.
(() => {
    if (!['https://www.youtube.com', 'https://youtube.com', 'https://m.youtube.com'].includes(location.origin)) return;

    function protectedOnly(response, id) {
        if (response?.videoDetails?.videoId !== id || response?.playabilityStatus?.status !== 'OK') return false;
        const data = response.streamingData;
        if (!data) return false;
        let found = false;
        for (const tracks of [data.formats, data.adaptiveFormats, data.hlsFormats]) {
            if (tracks == null) continue;
            if (!Array.isArray(tracks)) return false;
            for (const track of tracks) {
                const encrypted = Array.isArray(track?.drmFamilies) &&
                    track.drmFamilies.some(name => typeof name === 'string' && name.trim());
                if (!encrypted && !/^DRM_TRACK_TYPE_(?:SD|HD|UHD|AUDIO)$/.test(track?.drmTrackType)) return false;
                found = true;
            }
        }
        return found;
    }

    // Back can leave the same watch player in the list. Remember only the
    // last protected title and weakly mark media that we paused there.
    let watching, returned, retry;
    let stopped = new WeakMap();
    function navigate(from, to, list) {
        reset();
        if (from) {
            returned = list && watching === from ? from : undefined;
            stopped = new WeakMap();
        }
        if (to && to !== returned) returned = undefined;
        watching = retry = undefined;
    }

    function stopForList(media) {
        if (returned && !stopped.has(media)) stopped.set(media, media.autoplay);
    }

    function started(media) {
        stopped.delete(media);
    }

    // Resume metadata can arrive before the format list. Give this title
    // the existing startup grace period before allowing an embed to take over.
    function waitingForFormats(response, id) {
        if (returned !== id || (response?.playabilityStatus?.status || 'OK') !== 'OK') return false;
        const data = response?.streamingData;
        return !data?.formats?.length && !data?.adaptiveFormats?.length && !data?.hlsFormats?.length;
    }

    // Sample only while the original player is starting. An ad may run for
    // longer than the entire startup timeout, and its picture proves nothing
    // about the feature. A paused or cued player is waiting for the viewer.
    let since, lastCheck, lastVideo, lastTime;
    function reset(result = 'wait') {
        since = lastCheck = lastVideo = lastTime = undefined;
        return result;
    }

    function check(id, player, requested, now = performance.now(), start = null) {
        if (watching !== id) {
            watching = id;
            retry = requested && returned === id;
            returned = undefined;
        }
        const response = player?.getPlayerResponse?.();
        const status = response?.playabilityStatus?.status;
        if (status && status !== 'OK' && status !== 'ERROR') return reset('stop');
        const ids = [player?.getVideoData?.()?.video_id, response?.videoDetails?.videoId];
        if (!player || ids.some(value => value && value !== id) || !ids.includes(id) ||
            document.hidden || player.matches('.ad-showing,.ad-interrupting')) return reset();

        const video = player.querySelector('video.html5-main-video') || player.querySelector('video');
        if (status === 'ERROR' || player.matches('.ytp-error') ||
            player.querySelector('.ytp-error-content-wrap')?.getClientRects().length ||
            (video?.error && video.error.code !== 1)) return reset('failed');
        const state = player.getPlayerState?.();
        if (state === 0 || video?.ended) return reset('stop');
        if (retry && stopped.has(video)) {
            const autoplay = stopped.get(video);
            stopped.delete(video);
            if (video.paused && state !== 1 && state !== 3 && !video.seeking) {
                if (autoplay) video.autoplay = true;
                player.playVideo?.();
                return reset();
            }
        }
        if (state === 2 || state === 5 || (!requested && state !== 1 && state !== 3 && (!video || video.paused)))
            return reset();

        if (lastCheck != null && now - lastCheck > 2500) reset();
        since ??= now;
        lastCheck = now;
        if (video && video.videoWidth && video.readyState >= 2 && !video.paused && !video.seeking) {
            if (lastVideo === video && video.currentTime > lastTime) return reset('playing');
            lastVideo = video;
            lastTime = video.currentTime;
        }
        // A reused player can remain in BUFFERING with no decodable frame.
        // Ask YouTube once for a fresh load of this title, keeping the page
        // and the original timeout. Never restart a playing or paused movie.
        if (retry && now - since >= 6000 && state === 3 && video && video.readyState < 2 &&
            !video.seeking && protectedOnly(response, id) && typeof player.loadVideoById === 'function') {
            retry = false;
            const time = start ?? video.currentTime;
            const options = {videoId: id};
            if (Number.isFinite(time) && time >= 0) options.startSeconds = time;
            try { player.loadVideoById(options); } catch {}
        }
        return now - since >= 12000 ? reset('failed') : 'wait';
    }

    window[Symbol.for('com.hhq365.tvbro.protection')] = {
        protectedOnly, check, reset, navigate, stopForList, started, waitingForFormats
    };
})();
