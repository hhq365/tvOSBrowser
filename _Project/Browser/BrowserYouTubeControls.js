// Pointer and Back events for the foreground YouTube embed only.
(() => {
    if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;

    // Read the foreground element's absolute video time, including the MP4
    // adapter's offset. The hidden watch player and ads have separate clocks.
    const id = location.pathname.slice('/embed/'.length);
    const params = new URL(location.href).searchParams;
    const start = Number(params.get('start'));
    // A newly created, cued player can also ignore its start on the first Play.
    let suspendedAt = params.get('autoplay') === '0' && Number.isSafeInteger(start) && start > 0 ? start : 0;
    let soughtToStart = false;
    function content(checkProtection = false) {
        const p = document.getElementById('movie_player');
        if (!p || p.matches('.ad-showing,.ad-interrupting')) return;
        const v = p?.querySelector('video.html5-main-video') || p?.querySelector('video');
        const data = p.getVideoData?.(), response = p.getPlayerResponse?.(), details = response?.videoDetails;
        if ([data?.video_id, details?.videoId].some(value => value && value !== id) ||
            data?.isLive || details?.isLive || v?.duration === Infinity) return;
        // A cued embed may receive its first format list only after Play.
        // YouTube can already have removed the video on decoder failure.
        if (checkProtection && !v?.videoWidth && ![0, 2, 5].includes(p.getPlayerState?.()) &&
            window[Symbol.for('com.hhq365.tvbro.protection')]?.protectedOnly(response, id))
            return 'protected';
        if (v && !p.matches('.ytp-error')) return { p, v, data, response };
    }

    window[Symbol.for('com.hhq365.tvbro.position')] = (expected, suspend, previous, handoff = false) => {
        if (expected !== id || location.pathname !== '/embed/' + id) return;
        const video = content(!suspend);
        if (!video || video === 'protected') return video;
        const { p, v, data, response } = video;
        const duration = v.duration || p.getDuration?.(), time = v.currentTime;
        // A finished movie has no local resume point, but the watch page
        // must receive its real end time, not a seek back to the beginning.
        function sample(resume, seconds, ended = false) {
            if (!handoff) return resume;
            if (!(data?.video_id || response?.videoDetails?.videoId) ||
                response?.videoDetails?.isLiveContent || response?.streamingData?.licenseInfos ||
                (response?.playabilityStatus?.status && response.playabilityStatus.status !== 'OK') ||
                window[Symbol.for('com.hhq365.tvbro.protection')]?.protectedOnly(response, id) ||
                window[Symbol.for('com.hhq365.tvbro.pendingPosition')]?.(v) ||
                v.error || v.seeking || !Number.isFinite(duration) || duration <= 0) return;
            return [resume, seconds, ended];
        }
        if (v.ended || p.getPlayerState?.() === 0) {
            suspendedAt = 0;
            return sample(0, duration, true);
        }
        if (soughtToStart && (v.seeking || time < 1)) return sample(0, 0);
        const valid = !v.error && !v.seeking && v.readyState >= 2 &&
            Number.isFinite(duration) && time >= 1 && time < duration;
        // A decoder reset to zero must not erase a previously confirmed pause.
        if (valid) soughtToStart = false;
        if (suspend) suspendedAt = valid ? Math.floor(time) : previous;
        return valid ? sample(Math.floor(time), time) : undefined;
    };
    // The adapter can need a new decoder before we see another playing event.
    window[Symbol.for('com.hhq365.tvbro.suspendedTime')] = v =>
        suspendedAt && v && v === content()?.v ? suspendedAt : 0;

    // A surviving WebView may have lost its network stream. Wait for Play,
    // and seek only if that same video actually restarted at zero.
    document.addEventListener('playing', ({target}) => {
        if (!suspendedAt) return;
        const video = content();
        if (!video || video.v !== target || target.seeking) return;
        const seconds = suspendedAt;
        suspendedAt = 0;
        if (target.currentTime < 1 && seconds < (target.duration || video.p.getDuration?.())) {
            if (video.p.seekTo) video.p.seekTo(seconds, true);
            else target.currentTime = seconds;
        }
    }, true);

    // Replace the gear with a thin cross. Keep the same 48px pointer target
    // as the adjacent controls and retain YouTube's localized close action.
    document.addEventListener('DOMContentLoaded', () => {
        const style = document.createElement('style');
        style.textContent = `
            body:has(bottom-sheet-container[role="dialog"] > ytw-scrim) .player-settings-icon {
                opacity: 0 !important;
            }
            bottom-sheet-container[role="dialog"] > button.close-button:empty {
                position: fixed; inset: 0 24px auto auto; z-index: 101;
                width: 48px; height: 48px; padding: 0; background: transparent;
            }
            bottom-sheet-container[role="dialog"] > button.close-button:empty::before,
            bottom-sheet-container[role="dialog"] > button.close-button:empty::after {
                content: ''; position: absolute; top: 23px; left: 13px;
                width: 22px; height: 2px; border-radius: 1px; background: white;
                transform: rotate(45deg);
            }
            bottom-sheet-container[role="dialog"] > button.close-button:empty::after { transform: rotate(-45deg); }
        `;
        document.head.append(style);
    }, {once: true});

    function openSheet() {
        // The container itself measures 0×0. Its fixed backdrop covers the player.
        for (const scrim of document.querySelectorAll('bottom-sheet-container[role="dialog"] > ytw-scrim')) {
            const style = getComputedStyle(scrim);
            if (scrim.offsetWidth && scrim.offsetHeight && style.visibility === 'visible' && style.pointerEvents !== 'none')
                return scrim;
        }
    }

    window[Symbol.for('com.hhq365.tvbro.playerControls')] = (action, left, top) => {
        const scrim = openSheet();
        if (action === 'settingsVisible') return !!scrim;
        if (action === 'back') {
            if (!scrim) return '';
            scrim.click();
            return 'handled';
        }

        const x = left * innerWidth, y = top * innerHeight;
        const button = 'button,[role=menuitem],[role=menuitemradio],[role=menuitemcheckbox],[role=switch]';
        if (scrim) {
            // Consume the whole overlay, including padding and the drag handle.
            // Never send a tap or a hover through it to the underlying video.
            if (action === 'select') {
                const hit = document.elementFromPoint(x, y);
                if (scrim.contains(hit)) scrim.click();
                else if (scrim.parentElement.contains(hit)) hit.closest(button)?.click();
            }
            return 'handled';
        }

        const player = document.getElementById('movie_player');
        if (!player) return '';
        const controls = document.querySelector('.player-controls-content');
        // A normal tap lets YouTube auto-hide its overlay. The accessibility
        // toggle pins it open, even across fullscreen changes in this web view.
        if (controls && getComputedStyle(controls).visibility === 'hidden') controls.click();
        else player.dispatchEvent(new MouseEvent('mousemove', {
            bubbles: true, cancelable: true, view: window, clientX: x, clientY: y
        }));
        if (action !== 'select') return '';

        const hit = document.elementFromPoint(x, y);
        if (hit?.closest('.ytp-fullscreen-button,button.fullscreen-icon')) return 'fullscreen';
        if (hit?.closest('.ytmCuedOverlayPlayButton,.ytp-large-play-button')) return 'toggle';
        const slider = hit?.closest('.ytp-progress-bar,.ytPlayerProgressBarDragContainer');
        if (slider) {
            const r = slider.getBoundingClientRect(), duration = player.getDuration?.();
            if (r.width && Number.isFinite(duration) && duration > 0 && !player.matches('.ad-showing,.ad-interrupting')) {
                const time = Math.max(0, Math.min(1, (x - r.x) / r.width)) * duration;
                suspendedAt = 0;
                soughtToStart = time < 1;
                player.seekTo?.(time, true);
            }
            return 'handled';
        }
        const target = hit?.closest(button);
        if (!target) return 'toggle';
        target.click();
        return 'handled';
    };
})();
