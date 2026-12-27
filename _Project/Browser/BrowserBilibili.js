// Bilibili's gear opens on mouseenter, which a remote click does not generate.
(() => {
    if (!['https://www.bilibili.com', 'https://bilibili.com', 'https://m.bilibili.com'].includes(location.origin)) return;
    let active = null;

    function betweenGearAndMenu(x, y) {
        const menu = active.querySelector('.bpx-player-ctrl-setting-box')?.getBoundingClientRect();
        if (!menu?.height) return false;
        const button = active.getBoundingClientRect();
        return y >= menu.bottom && y <= button.top &&
            x >= Math.min(button.left, menu.left) && x <= Math.max(button.right, menu.right);
    }

    window[Symbol.for('com.hhq365.tvbro.bilibili')] = (hit, x, y, select = false) => {
        const player = hit?.ownerDocument === document && hit.closest('.bpx-player-container');
        const button = player && hit.closest('.bpx-player-ctrl-setting');
        const mouse = (type, bubbles = false) => new MouseEvent(type, {view: window, clientX: x, clientY: y, bubbles});
        if (active && active !== button) {
            // The progress bar spans the gap. Don't send it a seek preview on the way up.
            if (!select && player && active.isConnected && betweenGearAndMenu(x, y)) return true;
            active.dispatchEvent(mouse('mouseleave'));
            active = null;
        }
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
    };
})();
