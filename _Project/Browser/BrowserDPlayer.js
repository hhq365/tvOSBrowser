// Use the page's DPlayer instance and video. Never construct a second player.
function tvBroDPlayer(root, video) {
    const doc = root.ownerDocument, win = doc.defaultView;
    function show(x = 0, y = 0) {
        // DPlayer restarts its hide timer on mousemove. The remote's virtual
        // pointer cannot set :hover, so enable its desktop controls as well.
        root.dispatchEvent(new win.MouseEvent('mousemove', {view: win, clientX: x, clientY: y}));
        const timer = Symbol.for('com.hhq365.tvbro.dplayerHover');
        const name = 'dplayer-show-controller';
        if (!root[timer] && root.classList.contains(name)) return;
        win.clearTimeout(root[timer]);
        root.classList.add(name);
        root[timer] = win.setTimeout(() => {
            root.classList.remove(name);
            delete root[timer];
        }, 3000);
    }
    if (!video) return {show};

    // Sites can replace their instance when the source changes. Never send
    // commands to a different player, even if it has the expected global name.
    let dp;
    for (const key of ['a_dp', 'dp']) {
        const instance = Object.getOwnPropertyDescriptor(win, key)?.value;
        if (instance?.container === root && instance.video === video) {
            dp = instance;
            break;
        }
    }
    const full = dp?.fullScreen;
    const api = typeof full?.request === 'function' && typeof full.cancel === 'function';
    // A private instance can still expose DPlayer's own web-fullscreen button.
    const button = root.querySelector('.dplayer-full button.dplayer-full-in-icon');
    const active = () => root.classList.contains('dplayer-fulled');
    const lock = 'dplayer-web-fullscreen-fix';
    function exit() {
        try {
            if (active()) {
                if (api) full.cancel('web');
                else button.click();
            }
        } catch (_) { /* The site may have destroyed the player on a source change. */ }
        // DPlayer can leave the page locked if its container was removed.
        root.classList.remove('dplayer-fulled');
        if (!doc.querySelector('.dplayer.dplayer-fulled')) doc.body?.classList.remove(lock);
    }
    function enter() {
        if (!api && (!button || button.disabled || button.closest('.dplayer') !== root)) return false;
        if (active() || doc.body?.classList.contains(lock)) return false;
        try {
            if (api) full.request('web');
            else button.click();
            // A transformed ancestor can confine even a fixed-position player.
            const r = video.getBoundingClientRect();
            if (active() && Math.abs(r.left) <= 1 && Math.abs(r.top) <= 1 &&
                Math.abs(r.width - win.innerWidth) <= 1 && Math.abs(r.height - win.innerHeight) <= 1) {
                show();
                return true;
            }
        } catch (_) { /* Restore before trying the in-page fallback. */ }
        exit();
        return false;
    }
    function control(command, target) {
        show();
        if (command === 'toggle' && typeof dp?.toggle === 'function') dp.toggle();
        else if ((command === 'back' || command === 'forward') && typeof dp?.seek === 'function') dp.seek(target);
        else if (command === 'mute' && dp?.template?.volumeButtonIcon && root.contains(dp.template.volumeButtonIcon)) dp.template.volumeButtonIcon.click();
        else return false;
        return true;
    }
    return {enter, exit, control, show};
}
