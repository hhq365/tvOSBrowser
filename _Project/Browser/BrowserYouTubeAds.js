// The watch player and the fallback embed can both serve ads. Keep the
// account's tracking, format selection and content clock entirely separate.
(() => {
    if (location.origin !== 'https://www.youtube.com') return;
    let enabled = false;
    function filter(player) {
        if (!enabled || !(player?.adPlacements || player?.playerAds || player?.adSlots)) return;
        const details = player.videoDetails;
        if (!details || !/^[\w-]{11}$/.test(details.videoId) || details.isLive || details.isLiveContent ||
            player.playabilityStatus?.status !== 'OK' || !player.streamingData || player.streamingData.licenseInfos ||
            window[Symbol.for('com.hhq365.tvbro.protection')]?.protectedOnly(player, details.videoId)) return;
        // Only remove the player's own ad schedules. Do not rewrite the API
        // response as text or touch the playback or watchtime endpoints.
        for (const key of ['playerAds', 'adPlacements', 'adSlots']) {
            if (Array.isArray(player[key])) delete player[key];
        }
    }

    const skip = '.ytp-skip-ad-button,.ytp-ad-skip-button-modern,.ytp-ad-skip-button';
    const isPlayerPage = () => location.pathname === '/watch' || location.pathname.startsWith('/embed/');
    let player, inAd = false, clicked, frame;
    const observer = new MutationObserver(() => {
        // Coalesce changes to the countdown, availability and the player's
        // controls. The video can be paused when Skip becomes available.
        if (!frame) frame = requestAnimationFrame(() => { frame = 0; check(player); });
    });
    function reset() {
        observer.disconnect();
        if (frame) cancelAnimationFrame(frame);
        frame = 0;
        player = clicked = null;
        inAd = false;
    }
    function check(root) {
        if (!enabled || !isPlayerPage() || !root?.isConnected ||
            root.closest('ytd-miniplayer,ytd-video-preview,#video-preview')) return reset();
        const active = root.matches('.ad-showing,.ad-interrupting');
        if (root !== player || active !== inAd) {
            reset();
            player = root;
            inAd = active;
            // Outside an ad, observe just one element's class, never the
            // whole document or the player's constantly changing subtree.
            observer.observe(root, active ? {
                childList: true, subtree: true, attributes: true,
                attributeFilter: ['class', 'hidden', 'disabled', 'aria-hidden', 'aria-disabled', 'style']
            } : {attributes: true, attributeFilter: ['class']});
        }
        if (!active) return;
        for (const button of root.querySelectorAll(skip)) {
            if (!(button instanceof HTMLElement) || button.matches(':disabled') ||
                button.closest('[hidden],[aria-hidden=true],[aria-disabled=true],a[href]')) continue;
            if (button.checkVisibility ? !button.checkVisibility({checkOpacity:true,checkVisibilityCSS:true})
                                       : getComputedStyle(button).opacity === '0') continue;
            const r = button.getBoundingClientRect();
            if (!r.width || !r.height || !button.contains(document.elementFromPoint(r.x + r.width/2, r.y + r.height/2))) continue;
            if (button !== clicked) {
                clicked = button;
                button.click();
            }
            return;
        }
        clicked = null;
    }
    function media(event) {
        if (!(event.target instanceof HTMLVideoElement) || !isPlayerPage()) return;
        const root = event.target.closest('#movie_player');
        if (root && (root !== player || inAd || root.matches('.ad-showing,.ad-interrupting'))) check(root);
    }
    function bind() {
        check(document.getElementById('movie_player'));
    }
    function setEnabled(value) {
        if (enabled === value) return;
        enabled = value;
        const method = enabled ? 'addEventListener' : 'removeEventListener';
        for (const type of ['playing', 'timeupdate', 'loadedmetadata']) document[method](type, media, true);
        for (const type of ['DOMContentLoaded', 'yt-navigate-finish', 'pageshow']) window[method](type, bind, true);
        for (const type of ['pagehide', 'yt-navigate-start']) window[method](type, reset, true);
        if (enabled) bind();
        else reset();
    }
    window[Symbol.for('com.hhq365.tvbro.youtubeAds')] = {setEnabled, filter};
})();
