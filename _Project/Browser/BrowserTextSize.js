// Page text size is independent of page zoom and the embedded player.
(() => {
    const key = Symbol.for('com.hhq365.tvbro.textSize');
    if (['https://www.youtube.com', 'https://youtube.com', 'https://m.youtube.com'].includes(location.origin)) {
        // YouTube replaces text on navigation and appends cards and comments
        // after load. A single stylesheet covers both without walking the feed.
        const title = ':is(ytd-rich-item-renderer,yt-lockup-view-model,ytd-video-renderer,' +
            'ytd-compact-video-renderer,ytd-playlist-video-renderer,ytm-video-with-context-renderer) ' +
            ':is(#video-title,.ytLockupMetadataViewModelTitle,.yt-lockup-metadata-view-model__title)';
        const comment = ':is(ytd-comments,ytd-comment-view-model,ytd-comment-renderer) #content-text';
        const sheet = document.createElement('style');
        window[key] = percent => {
            if (percent === 100) {
                if (!sheet.isConnected) return;
                sheet.remove();
            } else {
                if (sheet.isConnected && sheet.dataset.percent === String(percent)) return;
                sheet.dataset.percent = String(percent);
                // Scale the two desktop type styles, including the two-line
                // title cap. Leave thumbnails, controls and grid geometry alone.
                const scale = percent / 100;
                sheet.textContent = `
                    ${title} {
                        font-size: ${16 * scale}px !important;
                        line-height: ${22 * scale}px !important;
                        max-height: ${44 * scale}px !important;
                    }
                    ${comment} {
                        font-size: ${14 * scale}px !important;
                        line-height: ${20 * scale}px !important;
                    }
                    :is(${title},${comment}) :is(span,a,yt-attributed-string,yt-formatted-string) {
                        font-size: inherit !important;
                        line-height: inherit !important;
                    }`;
                if (!sheet.isConnected) (document.head || document.documentElement)?.append(sheet);
            }
            window[Symbol.for('com.hhq365.tvbro.grid')]?.resetRows();
        };
        return;
    }

    // Custom elements can shadow the native style property with unrelated
    // values. Skip them without interrupting the rest of the page.
    const originals = new WeakMap();
    let adjusted = false;
    window[key] = percent => {
        for (const root of [document.documentElement, document.body]) {
            root?.style.setProperty('-webkit-text-size-adjust', percent + '%', 'important');
            root?.style.setProperty('text-size-adjust', percent + '%', 'important');
        }
        if (!document.body || (percent === 100 && !adjusted)) return;
        const updates = [];
        // Read all inherited sizes before resizing any parent.
        for (const element of document.querySelectorAll('body, body *')) {
            const style = element.style;
            if (!(style instanceof CSSStyleDeclaration) || element.matches('script,style,noscript')) continue;
            let original = originals.get(element);
            if (!original) {
                if (percent === 100) continue;
                const px = parseFloat(getComputedStyle(element).fontSize);
                if (!Number.isFinite(px) || px <= 0) continue;
                original = {px, value: style.fontSize, priority: style.getPropertyPriority('font-size')};
                originals.set(element, original);
            }
            updates.push([element, original]);
        }
        for (const [element, original] of updates) {
            if (percent === 100) {
                element.style.setProperty('font-size', original.value, original.priority);
                originals.delete(element);
            } else {
                element.style.setProperty('font-size', original.px * percent / 100 + 'px', 'important');
            }
        }
        adjusted = percent !== 100;
    };
})();
