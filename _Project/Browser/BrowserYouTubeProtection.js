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

    // Sample only while the original player is starting. An ad may run for
    // longer than the entire startup timeout, and its picture proves nothing
    // about the feature. A paused or cued player is waiting for the viewer.
    let since, lastCheck, lastVideo, lastTime;
    function reset(result = 'wait') {
        since = lastCheck = lastVideo = lastTime = undefined;
        return result;
    }

    function check(id, player, requested, now = performance.now()) {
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
        return now - since >= 12000 ? reset('failed') : 'wait';
    }

    window[Symbol.for('com.hhq365.tvbro.protection')] = { protectedOnly, check, reset };
})();
