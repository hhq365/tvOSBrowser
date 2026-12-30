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
    // Only the home grid uses shelf placement and parks distant cards.
    let columns, enabled, activeGrid, contents, batch;

    // Reloading the HTML can return exactly the previous recommendations.
    // YouTube's own navigation requests a fresh feed and scrolls it to the
    // top when it arrives. Do not use the home logo on other lists.
    window[Symbol.for('com.hhq365.tvbro.refresh')] = () => {
        if (location.pathname !== '/' || !document.querySelector(home)) return false;
        const chips = [...document.querySelectorAll('ytd-feed-filter-chip-bar-renderer yt-chip-cloud-chip-renderer')];
        const selected = chips.find(chip => chip.hasAttribute('selected') ||
            chip.querySelector('button[aria-selected=true]'));
        if (selected && selected !== chips[0]) {
            // Reapply the current topic in one turn. The logo alone would
            // leave "Recently uploaded" and other topics on "All".
            const all = chips[0].querySelector('button');
            const topic = selected.querySelector('button');
            if (!all || !topic || all.disabled || topic.disabled) return false;
            all.click();
            topic.click();
            return true;
        }
        const logo = document.querySelector('ytd-masthead a#logo[href]');
        if (!logo || logo.origin !== location.origin || logo.pathname !== '/' ||
            (logo.target && logo.target !== '_self') || logo.hasAttribute('download')) return false;
        logo.click();
        return true;
    };

    // Only a continuation POST belongs to the trailing loader. In particular,
    // the same browse endpoint also serves navigation and changes of filter.
    const send = window.fetch.bind(window);
    function trailingMarker(list) {
        let item = list?.lastElementChild;
        for (let n = 0; item && n < 48; n++, item = item.previousElementSibling) {
            if (item.localName === 'ytd-continuation-item-renderer') return item;
            if (!item.hidden && !item.matches('style,script,template,' + loader)) break;
        }
    }
    function continuation(marker) {
        return marker?.data?.continuationEndpoint?.continuationCommand?.token;
    }

    async function isContinuation(request, token) {
        try {
            const copy = request.clone();
            const body = copy.headers.get('content-encoding') === 'gzip'
                ? new Response(copy.body.pipeThrough(new DecompressionStream('gzip'))) : copy;
            const data = await body.json();
            return data?.continuation === token && !data.browseId;
        } catch {
            return false;
        }
    }

    function cancelBatch() { batch?.cancel(); }
    const answered = new WeakMap();
    function lastCardLink(marker) {
        let item = marker.previousElementSibling;
        for (let n = 0; item && n < 48; n++, item = item.previousElementSibling) {
            if (item.hidden || item.matches('style,script,template,' + loader)) continue;
            return item.matches(video) ? item.querySelector('a[href]') : null;
        }
    }
    function retry() {
        if (batch) return batch.resume?.();
        if (!enabled || document.hidden) return;
        trackGrid();
        measureTail();
        const marker = early;
        if (!marker || marker.hasAttribute('data-tvbro-recheck')) return;
        const rect = marker.getBoundingClientRect();
        if (rect.top >= innerHeight || rect.bottom <= 0) return;
        const prior = answered.get(marker);
        if (prior && prior.token === continuation(marker)) {
            // HTTP success doesn't guarantee that YouTube applied the batch.
            // Give it time to render, then allow one deliberate Down to
            // recheck an unchanged tail. Never replay a failed/rate-limited POST.
            if (!prior.link || performance.now() < prior.after ||
                lastCardLink(marker) !== prior.link || prior.link.href !== prior.href) return;
            prior.link = null;
        }
        // A fresh Down at the limit cannot scroll the marker back into view.
        // Give YouTube a new intersection without moving the list or issuing
        // a second request for a continuation it has already sent.
        marker.setAttribute('data-tvbro-recheck', '');
        requestAnimationFrame(() => requestAnimationFrame(() => marker.removeAttribute('data-tvbro-recheck')));
    }
    addEventListener('yt-navigate-start', cancelBatch);
    addEventListener('pagehide', cancelBatch);

    // Keep YouTube's original promise so it appends the response itself.
    // While paused there is no running request or timer and the old rows
    // remain interactive. Never send the body or credentials to native code.
    async function loadBatch(request, marker, token) {
        const url = location.href, list = marker.parentNode;
        const current = () => enabled && location.href === url && list.isConnected &&
            marker === trailingMarker(list) && continuation(marker) === token &&
            list.matches(grid + ' > #contents');
        if (!await isContinuation(request, token)) return send(request);
        const abort = () => new DOMException('Grid changed', 'AbortError');
        if (!current() || request.signal.aborted || batch?.current()) throw abort();
        cancelBatch();
        const link = lastCardLink(marker);
        const href = link?.href;
        return new Promise((resolve, reject) => {
            let timer, attempt, retried = false;
            const job = batch = {current, cancel: () => finish(null, abort())};
            const changes = new MutationObserver(() => { if (!current()) job.cancel(); });
            changes.observe(list, {childList: true});
            request.signal.addEventListener('abort', job.cancel);

            function finish(response, error) {
                if (batch !== job) return;
                batch = null;
                clearTimeout(timer);
                changes.disconnect();
                request.signal.removeEventListener('abort', job.cancel);
                marker.removeAttribute('data-tvbro-paused');
                if (error) {
                    attempt?.abort();
                    reject(error);
                } else {
                    const canRecheck = response.ok && !response.headers.has('retry-after') &&
                        answered.get(marker)?.token !== token;
                    answered.set(marker, canRecheck ? {token, link, href, after: performance.now() + 1500} : {token});
                    resolve(response);
                }
            }

            function failed() {
                if (batch !== job) return;
                clearTimeout(timer);
                attempt.abort();
                attempt = null;
                if (!current()) return job.cancel();
                if (!retried) {
                    retried = true;
                    timer = setTimeout(start, 1000);
                } else {
                    marker.setAttribute('data-tvbro-paused', '');
                    job.resume = () => {
                        job.resume = null;
                        retried = false;
                        start();
                    };
                }
            }

            async function start() {
                if (!current() || request.signal.aborted) return job.cancel();
                marker.removeAttribute('data-tvbro-paused');
                const controller = attempt = new AbortController();
                timer = setTimeout(failed, 8000);
                try {
                    const response = await send(request.clone(), {signal: controller.signal});
                    // A connection may stall after headers arrive. Check the
                    // body before giving the still-readable response to YouTube.
                    if (response.ok && response.body) {
                        // Drain incrementally. The original stream already
                        // buffers a copy for YouTube, avoid a second full buffer.
                        const reader = response.clone().body.getReader();
                        while (!(await reader.read()).done) {
                            if (controller.signal.aborted) {
                                reader.cancel().catch(() => {});
                                return;
                            }
                        }
                    }
                    if (batch !== job || attempt !== controller) return;
                    if (!current()) return job.cancel();
                    if ([408, 500, 502, 503, 504].includes(response.status) &&
                        !response.headers.has('retry-after')) return failed();
                    finish(response);
                } catch (error) {
                    if (batch !== job || attempt !== controller) return;
                    if (error?.name === 'AbortError') finish(null, error);
                    else failed();
                }
            }
            start();
        });
    }

    window.fetch = async function(input, init) {
        const path = '/youtubei/v1/browse';
        if (!enabled || (init?.method || input?.method) !== 'POST') return send(input, init);
        const raw = String(input?.url || input);
        if (!raw.includes(path)) return send(input, init);
        const url = new URL(raw, document.baseURI);
        if (url.origin !== location.origin || url.pathname !== path) return send(input, init);
        const marker = trailingMarker(document.querySelector(grid + ' > #contents'));
        const token = continuation(marker);
        if (typeof token !== 'string' || !token || !marker.previousElementSibling) return send(input, init);
        return loadBatch(new Request(input, init), marker, token);
    };

    // Give full-width shelves their own row. Video cards can then flow
    // forward into every available cell without CSS dense placement
    // searching from row one for every card on every append.
    function placeShelves() {
        if (!columns) return;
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

    // Home retains hundreds of cards after a long scroll. Drop the render
    // trees of distant rows without removing YouTube's links or event handlers.
    // Keep their exact border-box heights, including fractional pixels.
    function reveal(card) {
        if (!card.hasAttribute('data-tvbro-parked')) return;
        card.removeAttribute('data-tvbro-parked');
        card.style.removeProperty('--tvbro-card-height');
    }
    // Leave new rows below the viewport alone until they approach it.
    const approached = new WeakSet();
    const rows = window.IntersectionObserver && new IntersectionObserver(entries => {
        for (const {target: card, boundingClientRect: rect, isIntersecting} of entries) {
            if (card.parentNode !== contents) continue;
            if (isIntersecting) {
                approached.add(card);
                reveal(card);
            } else if ((rect.bottom < 0 || approached.has(card)) && rect.height && rect.width &&
                card.matches(video + ':not(:focus-within)') && contents.matches(home) &&
                card.querySelector(':scope > yt-lockup-view-model:only-child a[href]')) {
                card.style.setProperty('--tvbro-card-height', rect.height + 'px');
                card.setAttribute('data-tvbro-parked', '');
            }
        }
    }, {rootMargin: '900px 0px'});

    function watchCard(card) {
        if (card.localName === 'ytd-rich-item-renderer') rows?.observe(card);
    }
    function resetRows() {
        if (!rows) return;
        rows.disconnect();
        rows.takeRecords(); // Discard measurements from the previous layout.
        if (!contents) return;
        for (const card of contents.children) {
            reveal(card);
            watchCard(card);
        }
    }

    // A sidebar toggle, zoom, column or text size change can resize every old row.
    // Appending a batch only changes height and needs no full remeasurement.
    let width;
    const resize = window.ResizeObserver && new ResizeObserver(([entry]) => {
        if (entry?.target !== activeGrid || !entry.contentRect.width) return;
        if (contents && width && width !== entry.contentRect.width) resetRows();
        width = entry.contentRect.width;
        measureTail();
    });
    const changes = new MutationObserver(records => {
        scheduleTail();
        if (!contents) return;
        for (const {addedNodes, removedNodes} of records) {
            for (const card of removedNodes) {
                if (card.nodeType !== 1) continue;
                rows?.unobserve(card);
                approached.delete(card);
                reveal(card);
            }
            for (const card of addedNodes) watchCard(card);
        }
        placeShelves();
    });
    function trackGrid() {
        const next = enabled ? document.querySelector(grid + ' > #contents') : null;
        const nextHome = location.pathname === '/' ? next : null;
        if (next === activeGrid && contents === nextHome) return;
        changes.disconnect();
        filling.disconnect();
        resize?.disconnect();
        alignMarker(null);
        width = 0;
        activeGrid = next;
        contents = nextHome;
        resetRows();
        if (next) {
            changes.observe(next, {childList: true});
            resize?.observe(next);
            if (contents) placeShelves();
            scheduleTail();
        }
    }

    function configure(isGrid, count) {
        const previous = contents;
        const changed = columns !== count;
        enabled = isGrid;
        if (batch && !batch.current()) cancelBatch();
        columns = count;
        trackGrid();
        if (changed && contents && previous === contents) {
            resetRows();
            placeShelves();
        }
        if (!enabled) {
            sheet.remove();
            return;
        }
        if (sheet.isConnected && sheet.dataset.columns === String(count)) return;
        sheet.dataset.columns = String(count);
        // Trim only trailing loading blocks, keeping the first screen intact.
        const marker = grid + ' > #contents > ytd-continuation-item-renderer';
        let css = grid + ' > #contents > ' + loadingBlock + ':not(:first-child)' +
            '{max-height:8vh!important;overflow:hidden!important}' +
            marker + '[data-tvbro-paused]{visibility:hidden!important}' +
            marker + '[data-tvbro-recheck]{translate:0 calc(-100% - 110vh)!important}' +
            marker + '[data-tvbro-early]{margin-top:calc(-1 * var(--tvbro-lead))!important;' +
                'padding-top:var(--tvbro-lead)!important;pointer-events:none!important}' +
            marker + '[data-tvbro-early] > #button{pointer-events:auto!important}';
        const parked = home + ' > ' + video + '[data-tvbro-parked]:not(:focus-within)';
        css += parked + '{box-sizing:border-box!important;height:var(--tvbro-card-height)!important}' +
            parked + ' > yt-lockup-view-model:only-child{display:none!important}';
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

    // Extend YouTube's own intersection target to the top of the last row.
    // Equal padding keeps its spinner and placeholders below the videos.
    let early, frame;
    function alignMarker(marker, distance) {
        if (early && early !== marker) {
            early.removeAttribute('data-tvbro-early');
            early.style.removeProperty('--tvbro-lead');
        }
        early = marker;
        if (!marker || marker.hasAttribute('data-tvbro-recheck')) return;
        const old = parseFloat(marker.style.getPropertyValue('--tvbro-lead')) || 0;
        const lead = Math.max(0, Math.ceil(distance + old));
        if (lead === old) return;
        marker.style.setProperty('--tvbro-lead', lead + 'px');
        marker.setAttribute('data-tvbro-early', '');
    }

    function scheduleTail() {
        if (frame) return;
        frame = requestAnimationFrame(() => {
            frame = null;
            measureTail();
        });
    }

    // A card can receive its link after scrolling stops, without resizing
    // the grid. Watch only the unfinished tail, never the entire feed.
    const filling = new MutationObserver(scheduleTail);
    function measureTail() {
        filling.disconnect();
        let edge = -1, pending = false, trigger = 0;
        let marker, distance;
        if (activeGrid) {
            let item = activeGrid.lastElementChild;
            for (let n = 0; item && n < 48; n++, item = item.previousElementSibling) {
                if (item.hidden || item.matches('style,script,template')) continue;
                if (item.localName === 'ytd-continuation-item-renderer') {
                    trigger = item.getBoundingClientRect().top + scrollY;
                    pending = true;
                    marker = item;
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
                if (!linked && trigger) {
                    filling.observe(item, {childList: true, subtree: true, attributeFilter: ['href']});
                }
                if (!linked && !item.textContent.trim()) {
                    // These cards are already being populated. The marker
                    // after them belongs to the following batch.
                    trigger = 0;
                    pending = true;
                    continue;
                }
                if (pending) {
                    if (linked && trigger && marker.data?.trigger === 'CONTINUATION_TRIGGER_ON_ITEM_SHOWN' &&
                        continuation(marker)) {
                        distance = trigger - scrollY - rect.top;
                        trigger = 0;
                    }
                    edge = Math.max(rect.bottom + scrollY, trigger - 0.1 * innerHeight) / innerWidth;
                }
                break;
            }
        }
        alignMarker(distance == null ? null : marker, distance);
        return edge;
    }

    function sample() {
        if (!enabled || !innerWidth) return null;
        if (!activeGrid?.isConnected || !activeGrid.matches(grid + ' > #contents')) trackGrid();
        return [scrollY / innerWidth, measureTail(), !!activeGrid && waitingForCovers(activeGrid)];
    }

    window[Symbol.for('com.hhq365.tvbro.grid')] = {configure, sample, retry, resetRows};
    addEventListener('DOMContentLoaded', trackGrid);
    addEventListener('yt-navigate-finish', trackGrid);
})();
