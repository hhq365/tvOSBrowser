// Bilibili's account menu and player settings open on mouseenter.
(() => {
    if (!['https://www.bilibili.com', 'https://bilibili.com', 'https://m.bilibili.com',
          'https://space.bilibili.com', 'https://search.bilibili.com', 'https://t.bilibili.com'].includes(location.origin)) return;
    let active = null;
    let account = null;

    // The home feed's swap button refreshes the recommendation block in
    // place. Wait for new links so a failed swap leaves the reader in place.
    let swapping = false;
    window[Symbol.for('com.hhq365.tvbro.refresh')] = () => {
        if (location.pathname !== '/' || !['www.bilibili.com', 'bilibili.com'].includes(location.hostname)) return false;
        const feed = document.querySelector('.recommended-container_floor-aside');
        const button = feed?.querySelector('.feed-roll-btn button.roll-btn');
        if (!button) return false;
        if (swapping || button.disabled) return true;
        const links = () => Array.from(feed.querySelectorAll('.feed-card .bili-video-card__info--tit a[href]'),
            a => a.pathname);
        const old = links();
        if (!old.length) return false;
        const y = scrollY;
        const observer = new MutationObserver(() => {
            if (!links().some(link => !old.includes(link))) return;
            finish();
            if (location.pathname === '/' && Math.abs(scrollY - y) < 2) scrollTo(0, 0);
        });
        function finish() {
            observer.disconnect();
            clearTimeout(timeout);
            removeEventListener('pagehide', finish);
            swapping = false;
        }
        const timeout = setTimeout(finish, 10000);
        addEventListener('pagehide', finish);
        swapping = true;
        observer.observe(feed, {childList:true, subtree:true, attributes:true, attributeFilter:['href']});
        button.click();
        return true;
    };

    // The signed-in header avatar links to the user's space. Keep that URL
    // available for a long press, without treating the panel's links as triggers.
    function accountTrigger(hit) {
        if (hit?.ownerDocument !== document) return null;
        const wrap = hit.closest('.header-avatar-wrap > .v-popover-wrap');
        if (!wrap || hit.closest('.v-popover')) return null;
        const avatar = wrap.querySelector('.header-avatar-wrap--container a.header-entry-mini[href]');
        return avatar?.hostname === 'space.bilibili.com' ? wrap : null;
    }

    function betweenGearAndMenu(x, y) {
        const menu = active.querySelector('.bpx-player-ctrl-setting-box')?.getBoundingClientRect();
        if (!menu?.height) return false;
        const button = active.getBoundingClientRect();
        return y >= menu.bottom && y <= button.top &&
            x >= Math.min(button.left, menu.left) && x <= Math.max(button.right, menu.right);
    }

    function handle(hit, x, y, select = false) {
        const player = hit?.ownerDocument === document && hit.closest('.bpx-player-container');
        const button = player && hit.closest('.bpx-player-ctrl-setting');
        const mouse = (type, bubbles = false) => new MouseEvent(type, {view: window, clientX: x, clientY: y, bubbles});
        if (active && active !== button) {
            // The progress bar spans the gap. Don't send it a seek preview on the way up.
            if (!select && player && active.isConnected && betweenGearAndMenu(x, y)) return true;
            active.dispatchEvent(mouse('mouseleave'));
            active = null;
        }
        if (account && (!account.isConnected || !account.contains(hit))) {
            account.dispatchEvent(mouse('mouseleave'));
            account = null;
        }
        const trigger = accountTrigger(hit);
        if (trigger) {
            if (trigger !== account || (select && !trigger.querySelector('.avatar-panel-popover')?.offsetHeight)) {
                trigger.dispatchEvent(mouse('mouseenter'));
                account = trigger;
            }
            return true;
        }
        // The logout row is a div. Show a pointer and leave activation to the site.
        if (!select && hit?.closest('.avatar-panel-popover .logout-item')) return true;
        if (!player) return false;
        if (!select) hit.dispatchEvent(mouse('mousemove', true));
        if (!button) return false;
        const inMenu = hit.closest('.bpx-player-ctrl-setting-box');
        if (button !== active || (select && !inMenu)) {
            button.dispatchEvent(mouse('mouseenter'));
            active = button;
        }
        // The site's switches and "more settings" link need the normal click sequence.
        return !select || !inMenu;
    }
    handle.isAccountTrigger = hit => !!accountTrigger(hit);
    window[Symbol.for('com.hhq365.tvbro.bilibili')] = handle;
})();
