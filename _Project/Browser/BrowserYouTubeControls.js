// Pointer and Back events for the foreground YouTube embed only.
(() => {
    if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;

    // Read the foreground element's absolute video time, including the MP4
    // adapter's offset. The hidden watch player and ads have separate clocks.
    const id = location.pathname.slice('/embed/'.length);
    const params = new URL(location.href).searchParams;
    const start = Number(params.get('start'));
    // Only a cued player should tell the decoder to retry with autoplay off.
    const requested = Number.isSafeInteger(start) && start > 0 ? start : 0;
    let suspendedAt = params.get('autoplay') === '0' ? requested : 0;
    let autoplayStart = params.get('autoplay') === '1' ? requested : 0;
    let corrections = 0, correctedSource, confirmedSource;
    let soughtToStart = false;
    let guarding = params.has('autoplay') && params.get('controls') !== '0';
    const restoreSound = new Set();
    const mainVideo = p => p?.querySelector('video.html5-main-video') || p?.querySelector('video');
    function content(checkProtection = false) {
        const p = document.getElementById('movie_player');
        if (!p || p.matches('.ad-showing,.ad-interrupting')) return;
        const v = mainVideo(p);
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

    const pending = v => window[Symbol.for('com.hhq365.tvbro.pendingPosition')]?.(v);
    // A reset clock may already have advanced while the decoder was loading.
    const nearZero = v => v.currentTime < Math.min(3, autoplayStart);
    function waitingForStart(v) {
        if (!autoplayStart || !v || !nearZero(v) || confirmedSource === (v.currentSrc || v)) return false;
        const video = content();
        if (video?.v !== v || v.error || v.ended) return false;
        const { p, data, response } = video;
        const duration = v.duration || p.getDuration?.();
        return (data?.video_id === id || response?.videoDetails?.videoId === id) &&
            !response?.videoDetails?.isLiveContent && !response?.streamingData?.licenseInfos &&
            (!response?.playabilityStatus?.status || response.playabilityStatus.status === 'OK') &&
            Number.isFinite(duration) && autoplayStart < duration;
    }
    window[Symbol.for('com.hhq365.tvbro.waitingForStart')] = waitingForStart;
    window[Symbol.for('com.hhq365.tvbro.startupTime')] = v =>
        guarding && autoplayStart && v && v === content()?.v ? autoplayStart : 0;

    window[Symbol.for('com.hhq365.tvbro.position')] = (expected, suspend, previous, handoff = false) => {
        if (expected !== id || location.pathname !== '/embed/' + id) return;
        const video = content(!suspend);
        if (!video || video === 'protected') return video;
        const { p, v, data, response } = video;
        // Do not overwrite a known resume point with a hidden audio clock.
        if (handoff && guarding && (!v.videoWidth || waitingForStart(v))) return;
        const duration = v.duration || p.getDuration?.(), time = v.currentTime;
        // A finished movie has no local resume point, but the watch page
        // must receive its real end time, not a seek back to the beginning.
        function sample(resume, seconds, ended = false) {
            if (!handoff) return resume;
            if (!(data?.video_id || response?.videoDetails?.videoId) ||
                response?.videoDetails?.isLiveContent || response?.streamingData?.licenseInfos ||
                (response?.playabilityStatus?.status && response.playabilityStatus.status !== 'OK') ||
                window[Symbol.for('com.hhq365.tvbro.protection')]?.protectedOnly(response, id) ||
                pending(v) ||
                v.error || v.seeking || !Number.isFinite(duration) || duration <= 0) return;
            return [resume, seconds, ended];
        }
        if (v.ended || p.getPlayerState?.() === 0) {
            suspendedAt = autoplayStart = 0;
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
        if (!suspendedAt && !autoplayStart) return;
        const video = content();
        if (!video || video.v !== target || target.seeking || pending(target)) return;
        const seconds = suspendedAt || autoplayStart;
        if (suspendedAt) {
            suspendedAt = autoplayStart = 0;
            if (target.currentTime >= 1) return;
        } else if (!nearZero(target)) {
            // The same element can switch from HTTP to a Blob and restart
            // at zero before the first picture is actually uncovered.
            if (!guarding) autoplayStart = 0;
            else confirmedSource = target.currentSrc || target;
            return;
        } else {
            // At most one correction per initial source and one for its
            // replacement. Repeated playing events must never loop a seek.
            const src = target.currentSrc || target;
            if (corrections >= 2 || correctedSource === src || !waitingForStart(target)) return;
            correctedSource = src;
            corrections++;
        }
        if (seconds < (target.duration || video.p.getDuration?.())) {
            if (video.p.seekTo) video.p.seekTo(seconds, true);
            else target.currentTime = seconds;
        }
    }, true);

    // The native loading cover can outlive the first audible decoder frame.
    // Mute before play(), including a site unmute in the same task. Preserve
    // explicit mutes and never call play() when the cover comes off.
    if (guarding) {
        const proto = HTMLMediaElement.prototype, play = proto.play;
        const muted = Object.getOwnPropertyDescriptor(proto, 'muted');
        const events = ['loadstart', 'play', 'playing', 'volumechange', 'loadeddata', 'seeked', 'timeupdate', 'resize'];
        let visible = false;
        function silence(media, wantsSound = false) {
            const silent = muted.get.call(media);
            if (!silent || wantsSound) restoreSound.add(media);
            if (!silent) muted.set.call(media, true);
        }
        function beforePlay() {
            if (guarding) silence(this);
            return play.apply(this, arguments);
        }
        function setMuted(value) {
            if (guarding && !value) return silence(this, true);
            restoreSound.delete(this);
            muted.set.call(this, value);
        }
        function guard(event) {
            if (event?.target instanceof HTMLMediaElement) silence(event.target);
            if (event?.type === 'loadstart' && autoplayStart && event.target === mainVideo(document.getElementById('movie_player')))
                confirmedSource = correctedSource = undefined;
            if (!visible || !guarding) return;
            // The watchdog can uncover prompts or a buffering player. Wait
            // for a picture even then, without starting a paused video.
            const p = document.getElementById('movie_player');
            const v = mainVideo(p);
            if (!v?.videoWidth || v.readyState < 2 || v.error || v.seeking ||
                p.matches('.ytp-error') || pending(v) || waitingForStart(v)) return;
            if (autoplayStart && !v.paused && v.currentTime >= 1 && content()?.v === v) autoplayStart = 0;
            guarding = false;
            for (const type of events) document.removeEventListener(type, guard, true);
            if (proto.play === beforePlay) proto.play = play;
            if (Object.getOwnPropertyDescriptor(proto, 'muted').set === setMuted)
                Object.defineProperty(proto, 'muted', muted);
            for (const media of restoreSound) if (media === v || media.paused) muted.set.call(media, false);
            restoreSound.clear();
        }
        proto.play = beforePlay;
        if (muted.configurable) Object.defineProperty(proto, 'muted', { ...muted, set: setMuted });
        for (const type of events) document.addEventListener(type, guard, true);
        window[Symbol.for('com.hhq365.tvbro.embedVisible')] = () => { visible = true; guard(); };
    }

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
        if (action === 'seek') {
            if (content()) suspendedAt = autoplayStart = 0;
            return '';
        }
        if (action === 'mute') {
            const v = mainVideo(document.getElementById('movie_player'));
            if (!guarding || !v) return '';
            // The remote toggles the user's choice, not the temporary mute.
            v.muted = restoreSound.has(v) || !v.muted;
            return 'handled';
        }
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
                suspendedAt = autoplayStart = 0;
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
