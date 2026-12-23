// Pointer and Back events for the foreground YouTube embed only.
(() => {
    if (location.origin !== 'https://www.youtube.com' || !location.pathname.startsWith('/embed/')) return;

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
            if (r.width && Number.isFinite(duration) && duration > 0 && !player.classList.contains('ad-showing'))
                player.seekTo?.(Math.max(0, Math.min(1, (x - r.x) / r.width)) * duration, true);
            return 'handled';
        }
        const target = hit?.closest(button);
        if (!target) return 'toggle';
        target.click();
        return 'handled';
    };
})();
