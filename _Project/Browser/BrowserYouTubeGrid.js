// Keep the continuation trigger near the last real row. YouTube may reserve
// several screens of skeletons before it has a single new video to show.
(() => {
    if (!['https://www.youtube.com', 'https://youtube.com'].includes(location.origin)) return;
    const grid = 'ytd-browse:not([hidden]) ytd-rich-grid-renderer';
    const home = 'ytd-browse[page-subtype=home]:not([hidden]) ytd-rich-grid-renderer > #contents';
    const video = 'ytd-rich-item-renderer:not([is-slim-media]):not([is-post]):not([is-shorts-grid])';
    const ghost = '#ghost-cards,ytd-ghost-grid-renderer,yt-ghost-grid-view-model';
    const tile = '.ytdGhostGridViewModelGhostCardLayout,.ytdGhostGridRendererGhostCard,.ghost-card.ytd-ghost-grid-renderer';
    const loadingBlock = ':is(' + ghost + ',div:has(> :is(' + tile + '):first-child))';
    const loader = 'ytd-continuation-item-renderer,' + loadingBlock + ',' + tile;
    const sheet = document.createElement('style');
    let columns, enabled, contents;

    // Give full-width shelves their own row. Video cards can then flow
    // forward into every available cell without CSS dense placement
    // searching from row one for every card on every append.
    function placeShelves() {
        let videos = 0, shelves = 0;
        for (const el of contents.children) {
            if (el.matches(video)) {
                if (!el.hidden) videos++;
                continue;
            }
            if (el.matches('style,script,template,' + loader)) continue;
            // A hidden shelf can be shown again without a childList change.
            // Keep its row distinct from the following visible shelf.
            const row = String(Math.ceil(videos / columns) + ++shelves);
            if (el.style.getPropertyValue('--tvbro-row') !== row) el.style.setProperty('--tvbro-row', row);
        }
    }
    const changes = new MutationObserver(placeShelves);
    function trackHome() {
        const next = enabled && columns && location.pathname === '/' ? document.querySelector(grid + ' > #contents') : null;
        if (next === contents) return;
        changes.disconnect();
        contents = next;
        if (contents) {
            changes.observe(contents, {childList: true});
            placeShelves();
        }
    }

    function configure(isGrid, count) {
        const previous = contents;
        const changed = columns !== count;
        enabled = isGrid;
        columns = count;
        trackHome();
        if (changed && contents && previous === contents) placeShelves();
        if (!enabled) {
            sheet.remove();
            return;
        }
        if (sheet.isConnected && sheet.dataset.columns === String(count)) return;
        sheet.dataset.columns = String(count);
        // Trim only trailing loading blocks, never the first loading screen,
        // the continuation trigger itself, or a real row of cards.
        let css = grid + ' > #contents > ' + loadingBlock + ':not(:first-child)' +
            '{max-height:8vh!important;overflow:hidden!important}';
        if (count) {
            const cards = grid + ' > #contents > ' + video;
            css += cards + ',' + grid + ' :is(' + ghost + ',' + tile + ')' +
                '{--ytd-rich-grid-items-per-row:' + count + '!important}' +
                cards + '{margin-inline:calc(var(--ytd-rich-grid-item-margin,16px) / 2)!important}' +
                home + '{display:grid!important;grid-template-columns:repeat(' + count + ',minmax(0,1fr));grid-auto-flow:row!important}' +
                home + ' > :not(' + video + '){grid-column:1/-1;grid-row-start:var(--tvbro-row,auto)}' +
                home + ' > ' + video + '{width:auto!important;min-width:0}';
        }
        sheet.textContent = css;
        if (!sheet.isConnected) (document.head || document.documentElement)?.append(sheet);
    }

    // Titles can arrive several screens before their covers. Sample a few
    // visible cards, never the entire feed. Missing or failed images must
    // not become a hard scroll boundary or block the continuation trigger.
    function waitingForCovers(list) {
        const seen = new Set();
        let waiting = 0, ready = 0;
        for (const y of [0.4, 0.76]) {
            for (const x of [0.29, 0.56, 0.83]) {
                const card = document.elementFromPoint(x * innerWidth, y * innerHeight)?.closest(video);
                if (!card || card.parentElement !== list || seen.has(card)) continue;
                seen.add(card);
                const cover = card.querySelector('yt-thumbnail-view-model,ytd-thumbnail,#thumbnail,a.yt-lockup-view-model__content-image');
                const img = cover ? cover.querySelector('img') : card.querySelector('a[href*="/watch"] img');
                if (!img) {
                    if (cover && cover.clientWidth >= card.clientWidth / 2) waiting++;
                    continue;
                }
                if (Math.max(img.clientWidth, cover?.clientWidth || 0) < card.clientWidth / 2) continue;
                if (!img.complete || (!img.currentSrc && !img.hasAttribute('src'))) waiting++;
                else if (img.naturalWidth > 1) ready++;
            }
        }
        return waiting >= 2 && waiting > ready;
    }

    // A page can swap skeletons for cards without changing scrollHeight.
    // The tail bounds the scroll range. Covers only affect its speed.
    function sample() {
        if (!enabled || !innerWidth) return null;
        if (!contents?.isConnected || !contents.matches(grid + ' > #contents')) trackHome();
        const list = contents || document.querySelector(grid + ' > #contents');
        let edge = -1, pending = false, trigger = 0;
        if (list) {
            let item = list.lastElementChild;
            for (let n = 0; item && n < 48; n++, item = item.previousElementSibling) {
                if (item.hidden || item.matches('style,script,template')) continue;
                if (item.localName === 'ytd-continuation-item-renderer') {
                    trigger = item.getBoundingClientRect().top + scrollY;
                    pending = true;
                    continue;
                }
                if (item.matches(loadingBlock + ',' + tile)) {
                    edge = 0;
                    pending = true;
                    continue;
                }
                if (item.localName !== 'ytd-rich-item-renderer') {
                    edge = -1;
                    break;
                }
                const linked = item.querySelector('a[href]');
                if (!pending && linked) break;
                const rect = item.getBoundingClientRect();
                if (!rect.width || !rect.height) continue;
                if (!linked && !item.textContent.trim()) {
                    // These cards are already being populated. The marker
                    // after them belongs to the following batch.
                    trigger = 0;
                    pending = true;
                    continue;
                }
                if (pending) {
                    // Include the continuation marker even with extra spacing
                    // below the last row. It needs to enter the viewport.
                    edge = Math.max(rect.bottom + scrollY, trigger - 0.1 * innerHeight) / innerWidth;
                }
                break;
            }
        }
        return [scrollY / innerWidth, edge, !!list && waitingForCovers(list)];
    }

    window[Symbol.for('com.hhq365.tvbro.grid')] = {configure, sample};
    addEventListener('DOMContentLoaded', trackHome);
    addEventListener('yt-navigate-finish', trackHome);
})();
