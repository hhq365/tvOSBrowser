#import "BrowserScrollHistory.h"
#import "BrowserWebView.h"
#import "BrowserYouTubePlayer.h"

static char BrowserListOffsetContext;
static char BrowserListSizeContext;

@interface BrowserHistoryPosition : NSObject
@property (nonatomic) CGPoint offset;
@property (nonatomic) NSValue *cursorOrigin;
@property (nonatomic, copy) NSString *videoID;
// Relative to viewport width to match the DOM to tvOS coordinate conversion.
@property (nonatomic) CGFloat cardTop;
@end

@implementation BrowserHistoryPosition
@end

@implementation BrowserScrollHistory {
    __weak BrowserWebView *_page;
    NSMapTable<id, BrowserHistoryPosition *> *_positions;
    id _currentItem;
    __weak UIScrollView *_scroll;
    NSURL *_listURL;
    CGPoint _listOffset;
    NSURL *_recoveryURL;
    BrowserHistoryPosition *_recoveryPosition;
    UIView *_listSnapshot;
    UIView *_gridFrame;
    CGFloat _gridFrameY;
    CFTimeInterval _lastFrameTime;
    BOOL _coveringGridRecovery;
    BOOL _recoveringLostGrid;
    BrowserHistoryPosition *_restoringPosition;
    NSObject *_restoreToken;
    BOOL _interruptedBeforeCommit;
    BOOL _resumeAfterCommit;
    CFTimeInterval _deadline;
    NSUInteger _stableSamples;
    CGFloat _lastLayoutHeight;
    CGFloat _targetY;
    BOOL _grid;
    BOOL _gridResizePending;
    NSObject *_gridProbe;
    CFTimeInterval _lastProbe;
    CGFloat _gridEnd;
    CGFloat _confirmedY;
    CFTimeInterval _lastScroll;
    CGFloat _scrollBudget;
    BOOL _waitingForCovers;
}

- (instancetype)initWithPage:(BrowserWebView *)page {
    if ((self = [super init])) {
        _page = page;
        _scroll = page.scrollView;
        [_scroll addObserver:self forKeyPath:@"contentOffset" options:0 context:&BrowserListOffsetContext];
        [_scroll addObserver:self forKeyPath:@"contentSize" options:NSKeyValueObservingOptionOld context:&BrowserListSizeContext];
        // Two visits to the same URL can have different positions. Let WebKit
        // discard the corresponding record when it prunes a history entry.
        _positions = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                            valueOptions:NSPointerFunctionsStrongMemory];
    }
    return self;
}

- (void)dealloc {
    [_scroll removeObserver:self forKeyPath:@"contentOffset" context:&BrowserListOffsetContext];
    [_scroll removeObserver:self forKeyPath:@"contentSize" context:&BrowserListSizeContext];
}

// WebKit resets the offset, then the document size, *before* reporting a
// process loss. Defer only the zero sample to distinguish teardown from a
// deliberate return to the top. Never wait for JavaScript on this path.
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context == &BrowserListSizeContext) {
        if (!_grid || _gridResizePending) return;
        CGFloat oldHeight = [change[NSKeyValueChangeOldKey] CGSizeValue].height;
        if (_scroll.contentSize.height <= oldHeight ||
            ![self atGridEndAtY:_scroll.contentOffset.y contentHeight:oldHeight]) return;
        // A batch arrived while resting at the limit. Refresh the bound
        // before the next short swipe, without replaying any blocked input.
        _gridResizePending = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            typeof(self) history = weakSelf;
            if (!history) return;
            history->_gridResizePending = NO;
            if (history->_grid) [history sampleGridAtTime:CACurrentMediaTime()];
        });
        return;
    }
    if (context != &BrowserListOffsetContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    if (!_listURL || _recoveryPosition) return;
    CGPoint offset = _scroll.contentOffset;
    if (!isfinite(offset.x) || !isfinite(offset.y)) return;
    if (!CGPointEqualToPoint(offset, _listOffset)) [_page cancelYouTubePreview];
    if (offset.y > 0) {
        _listOffset = offset;
        // A frame a full screen away can no longer cover this position.
        if (_gridFrame && fabs(_gridFrameY - offset.y) >= CGRectGetHeight(_page.bounds)) _gridFrame = nil;
    } else if (_listOffset.y > 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UIScrollView *scroll = self->_scroll;
            if (scroll.contentOffset.y <= 0 && scroll.contentSize.height > CGRectGetHeight(scroll.bounds)) {
                self->_listOffset = CGPointZero;
                self->_gridFrame = nil;
            }
        });
    }
}

- (void)releaseListCaches {
    // Leave any visible recovery overlay and the current scroll position alone.
    _gridFrame = nil;
    _lastFrameTime = CACurrentMediaTime(); // Throttle pending capture callbacks too.
    [_page cancelYouTubePreview];
}

- (void)resetGridLimit {
    _gridProbe = nil;
    _gridFrame = nil;
    _lastProbe = 0;
    _gridEnd = 0;
    _confirmedY = _scroll.contentOffset.y;
    _lastScroll = 0;
    _waitingForCovers = NO;
    if (_grid) [self sampleGridAtTime:CACurrentMediaTime()];
}

// The native scroll view may already include several rows of placeholders.
// A missing WebKit reply must not freeze the last measured limit forever.
// Replace a stale probe only on demand, never replay a blocked swipe.
- (void)sampleGridAtTime:(CFTimeInterval)now {
    if (_lastProbe && now - _lastProbe < (_gridProbe ? 1.25 : 0.1)) return;
    _lastProbe = now;
    NSObject *token = _gridProbe = [NSObject new];
    __weak typeof(self) weakSelf = self;
    [_page evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.grid')]?.sample()"
        completion:^(id sample) {
            BrowserScrollHistory *history = weakSelf;
            if (!history || history->_gridProbe != token) return;
            history->_gridProbe = nil;
            UIScrollView *scroll = history->_scroll;
            CGFloat width = CGRectGetWidth(scroll.bounds);
            if (![sample isKindOfClass:NSArray.class] || [sample count] != 3 ||
                ![sample[0] isKindOfClass:NSNumber.class] || ![sample[1] isKindOfClass:NSNumber.class] ||
                !isfinite([sample[0] doubleValue]) || !isfinite([sample[1] doubleValue]) || width <= 0) {
                history->_gridEnd = CGFLOAT_MAX;
                history->_confirmedY = scroll.contentOffset.y;
                history->_waitingForCovers = NO;
                return;
            }
            history->_confirmedY = [sample[0] doubleValue] * width;
            history->_waitingForCovers = [sample[2] isEqual:@YES];
            CGFloat bottom = [sample[1] doubleValue] * width;
            // Leave a small strip for the continuation trigger to intersect.
            history->_gridEnd = bottom < 0 ? CGFLOAT_MAX : bottom - 0.88 * CGRectGetHeight(scroll.bounds);
            CGFloat height = CGRectGetHeight(scroll.bounds);
            CGFloat end = MIN(history->_gridEnd, scroll.contentSize.height - height);
            if (history->_lastScroll && (history->_waitingForCovers || history->_confirmedY >= end - 0.35 * height)) {
                [history rememberGridFrame];
            }
        }];
}

- (CGFloat)limitScrollY:(CGFloat)y {
    if (!_grid) return y;
    UIScrollView *scroll = _scroll;
    CGFloat current = scroll.contentOffset.y, height = CGRectGetHeight(scroll.bounds);
    if (y <= current || height <= 0) return y;
    CFTimeInterval now = CACurrentMediaTime();
    [self sampleGridAtTime:now];
    // Direct touch and repeated key events can outpace the compositor even
    // when inertia is limited. Allow a short burst, never bank blocked input.
    CGFloat speed = _waitingForCovers ? 0.65 : 3;
    CGFloat burst = height * (_waitingForCovers ? 0.06 : 0.18);
    _scrollBudget = _lastScroll ? MIN(burst, _scrollBudget + (now - _lastScroll) * speed * height) : burst;
    _lastScroll = now;
    CGFloat limit = MIN(_gridEnd, _confirmedY + height * 0.65);
    CGFloat next = MAX(current, MIN(MIN(y, limit), current + _scrollBudget));
    _scrollBudget -= next - current;
    return next;
}

// A grid can end at the last real row, before WebKit's trailing placeholders.
// Do not depend on the throttled layout probe to catch a single short press.
- (BOOL)atGridEndAtY:(CGFloat)y contentHeight:(CGFloat)contentHeight {
    if (!_grid) return NO;
    CGFloat height = CGRectGetHeight(_scroll.bounds);
    CGFloat end = MAX(0, contentHeight - height);
    if (_gridEnd != 0) end = MIN(end, _gridEnd);
    return height > 0 && y >= end - 1;
}

- (BOOL)reachedGridEndAtY:(CGFloat)y {
    if (![self atGridEndAtY:y contentHeight:_scroll.contentSize.height]) return NO;
    [_page evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.grid')]?.retry?.()"
                    completion:^(__unused id result) {}];
    return YES;
}

- (BOOL)showingListSnapshot {
    return _listSnapshot != nil;
}

- (BOOL)coveringGridRecovery {
    return _coveringGridRecovery && _listSnapshot.alpha > 0;
}

- (BOOL)awaitingListDocument {
    return _recoveryPosition != nil && !_page.pageURL;
}

- (void)dismissListSnapshot {
    [_listSnapshot removeFromSuperview];
    _listSnapshot = nil;
    _coveringGridRecovery = NO;
    _gridFrame = nil;
}

- (void)fadeListSnapshot {
    UIView *snapshot = _listSnapshot;
    if (!snapshot || !snapshot.alpha) return;
    [UIView animateWithDuration:0.15 animations:^{
        snapshot.alpha = 0;
    } completion:^(__unused BOOL finished) {
        if (self->_listSnapshot == snapshot && !snapshot.alpha) [self dismissListSnapshot];
    }];
}

- (void)checkVisibleListContent:(NSObject *)token {
    // A placeholder grid can already be tall enough to reach the saved
    // offset. Only probe while covering a recovery, never during a swipe.
    __weak typeof(self) weakSelf = self;
    // A slow subresource can delay didFinish after the grid has painted.
    // Until then require a visible cover or dialog, not just a title.
    BOOL loadingGrid = _grid && _page.isLoading;
    NSString *script = [NSString stringWithFormat:
        @"(()=>{const loading=%d,waitForCover=%d;"
         "const visible=el=>{const r=el.getBoundingClientRect();"
            "if(!r.width || !r.height || r.bottom<=0 || r.top>=innerHeight || r.right<=0 || r.left>=innerWidth)return false;"
            "if(!loading)return true;"
            "if(el.checkVisibility)return el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true});"
            "const style=getComputedStyle(el);return style.visibility==='visible' && style.opacity!=='0'};"
         "for(const card of document.querySelectorAll('" BROWSER_YOUTUBE_CARD_SELECTOR ",yt-lockup-view-model,[role=dialog]')){"
            "if(!visible(card))continue;"
            "if(card.matches('[role=dialog]'))return true;"
            "if(waitForCover){"
                "const cover=card.querySelector('yt-thumbnail-view-model img,ytd-thumbnail img,#thumbnail img,a[href*=\"/watch\"] img');"
                "if(cover?.naturalWidth>1 && cover.clientWidth>=card.getBoundingClientRect().width/2 && (!loading || visible(cover)))return true;"
                "continue;"
            "}"
            "if(card.innerText?.trim() || card.querySelector('img')?.naturalWidth)return true;"
         "}return false})()", loadingGrid, _grid && (loadingGrid || _stableSamples < 5)];
    [_page evaluateJavaScript:script
        completion:^(id visible) {
            BrowserScrollHistory *history = weakSelf;
            if (history && history->_restoreToken == token && history->_stableSamples && [visible isEqual:@YES]) {
                [history fadeListSnapshot];
            }
        }];
}

- (BOOL)canCaptureList {
    BrowserWebView *page = _page;
    UIWindow *window = page.window;
    return window && !page.hidden && !page.youTubePlayer && _listOffset.y > 0 &&
        [_listURL isEqual:page.pageURL] && UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
        CGRectIntersectsRect([page convertRect:page.bounds toView:window], window.bounds);
}

- (void)rememberGridFrame {
    // The compositor may have cleared its layers by the time WebKit reports
    // termination. Retain one recent frame only when the grid falls behind.
    CFTimeInterval now = CACurrentMediaTime();
    if (_listSnapshot || _restoreToken || now - _lastFrameTime < 1 || _page.conservingGridResources ||
        ![self canCaptureList]) return;
    _lastFrameTime = now;
    _gridFrameY = _scroll.contentOffset.y;
    _gridFrame = [_page snapshotViewAfterScreenUpdates:NO];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BrowserScrollHistory *history = weakSelf;
        if (history && history->_lastFrameTime == now) history->_gridFrame = nil;
    });
}

- (void)keepVisibleList {
    // Never resurrect an expiring frame if another failure arrives mid-fade.
    if (_listSnapshot) return;
    if (![self canCaptureList]) return;
    BrowserWebView *page = _page;
    UIView *snapshot = fabs(_gridFrameY - _listOffset.y) < CGRectGetHeight(page.bounds) ? _gridFrame : nil;
    if (!snapshot) snapshot = [page snapshotViewAfterScreenUpdates:NO];
    if (!snapshot && _grid) {
        snapshot = [UIView new];
        snapshot.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1];
    }
    if (!snapshot) return;
    snapshot.frame = page.bounds;
    snapshot.userInteractionEnabled = NO;
    snapshot.accessibilityElementsHidden = YES;
    [page addSubview:snapshot];
    _listSnapshot = snapshot;
    _coveringGridRecovery = _grid;
    // Bound the lifetime of this frame, including backoff before commit.
    // A retry that reuses it must not reset the clock.
    [self expireSnapshotAfter:_grid ? BrowserGridSnapshotLifetime : 3];
    if (!_grid) return;
    // Long retries should remain distinguishable from a frozen page.
    __weak UIView *frame = snapshot;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        UIView *view = frame;
        if (!view.window || !view.alpha) return;
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        spinner.frame = CGRectMake(CGRectGetWidth(view.bounds) - 84, 28, 56, 56);
        spinner.color = UIColor.whiteColor;
        spinner.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.82];
        spinner.layer.cornerRadius = 28;
        [view addSubview:spinner];
        [spinner startAnimating];
    });
}

- (void)expireSnapshotAfter:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    __weak UIView *frame = _listSnapshot;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BrowserScrollHistory *history = weakSelf;
        if (frame && history && history->_listSnapshot == frame) [history fadeListSnapshot];
    });
}

- (void)preserveListPositionForRecovery {
    [self preserveListPositionForRecoveryFromProcessLoss:NO];
}

- (void)preserveListPositionForRecoveryFromProcessLoss:(BOOL)processLoss {
    if (!_listURL || _recoveryPosition) return;
    // If chasing the saved row loses a second WebContent process after
    // commit, don't fetch the same batches yet again. Precommit retries
    // still share their original pending position and deadline.
    BOOL fromTop = processLoss && _grid && _recoveringLostGrid && _restoringPosition;
    _recoveringLostGrid = processLoss && _grid;
    [self keepVisibleList];
    _grid = NO;
    [self resetGridLimit];
    _recoveryURL = _listURL;
    _recoveryPosition = fromTop ? [BrowserHistoryPosition new] : _restoringPosition;
    if (!_recoveryPosition) {
        _recoveryPosition = [BrowserHistoryPosition new];
        _recoveryPosition.offset = _listOffset;
    }
    _restoreToken = nil;
    _restoringPosition = nil;
}

- (void)navigationStarted {
    _grid = NO;
    [self resetGridLimit];
    _listURL = nil;
    _listOffset = CGPointZero;
    _interruptedBeforeCommit = NO;
    // Home can reload its current entry from popstate. Discard callbacks
    // from the outgoing document, but keep the pending restoration.
    if (_restoreToken) _resumeAfterCommit = YES;
    _restoreToken = nil;
    _restoringPosition = nil;
}

- (BOOL)beginUserInteraction {
    if ([_page dismissWatchSnapshot]) return NO;
    if (_page.waitingForListRecovery) return NO;
    BOOL covered = self.showingListSnapshot;
    if (covered && !_page.pageURL) return NO;
    [self cancelRestoration];
    return !covered;
}

- (void)cancelRestoration {
    _recoveringLostGrid = NO;
    if (_listSnapshot) [self dismissListSnapshot];
    // During a slow navigation the user can move the pointer before the new
    // history item is available. Don't move it back when the page arrives.
    if (_page.isLoading && !_page.pageURL) _interruptedBeforeCommit = YES;
    _resumeAfterCommit = NO;
    _restoreToken = nil;
    _restoringPosition = nil;
    _recoveryPosition = nil;
    _recoveryURL = nil;
}

- (void)savePosition {
    // Rapid Back / Forward can leave before the previous target is reachable.
    // Keep that target until the user takes over or restoration settles.
    if (!_currentItem || !_page.pageURL || _restoreToken || _recoveryPosition) return;
    CGPoint offset = _page.scrollView.contentOffset;
    if (!isfinite(offset.x) || !isfinite(offset.y)) return;
    BrowserHistoryPosition *position = [_positions objectForKey:_currentItem];
    if (!position) {
        position = [BrowserHistoryPosition new];
        [_positions setObject:position forKey:_currentItem];
    }
    if (!CGPointEqualToPoint(offset, position.offset)) position.videoID = nil;
    position.offset = offset;
    if (self.cursorView) position.cursorOrigin = [NSValue valueWithCGPoint:self.cursorView.frame.origin];
}

- (void)recordSelection:(NSURL *)link cardTop:(NSNumber *)cardTop {
    // A site can handle a click with pushState, without a navigation callback.
    [self cancelRestoration];
    [self savePosition];
    if (!_currentItem) return;
    BrowserHistoryPosition *position = [_positions objectForKey:_currentItem];
    position.videoID = nil;
    if (BrowserYouTubeIsHomeURL(_page.pageURL)) return;
    if (BrowserYouTubeIsListURL(_page.pageURL) && [cardTop isKindOfClass:NSNumber.class] && isfinite(cardTop.doubleValue)) {
        position.videoID = BrowserYouTubeVideoID(link, NULL);
        position.cardTop = cardTop.doubleValue;
    }
}

- (void)didNavigateToItem:(id)item {
    [self didNavigateToItem:item fromTop:NO];
}

- (void)didNavigateToItem:(id)item fromTop:(BOOL)fromTop {
    NSURL *url = _page.pageURL;
    if (!url) return;
    if (![_listURL isEqual:url] || _recoveryPosition) {
        if (![_recoveryURL isEqual:url]) [self dismissListSnapshot];
        _listURL = BrowserYouTubeIsListURL(url) ? url : nil;
        _listOffset = CGPointZero;
        _grid = BrowserYouTubeIsGridURL(url);
        [self resetGridLimit];
    }
    // A reload may retain the current entry or replace it. Only this one
    // recovery can cross entry identities, and never across a redirect.
    BrowserHistoryPosition *recovery = [_recoveryURL isEqual:url] ? _recoveryPosition : nil;
    _recoveryURL = nil;
    _recoveryPosition = nil;
    BOOL interrupted = _interruptedBeforeCommit;
    _interruptedBeforeCommit = NO;
    // A manual refresh can reuse the same history entry. Discard only
    // its old anchor, and correct WebKit's delayed scroll after layout.
    if (fromTop) {
        [self cancelRestoration];
        _currentItem = item;
        if (item) [_positions removeObjectForKey:item];
        if (!interrupted) [self startRestoringPosition:[BrowserHistoryPosition new] recovery:NO];
        return;
    }
    if (!recovery && (!item || (item == _currentItem && !_resumeAfterCommit))) return;
    _resumeAfterCommit = NO;
    _currentItem = item;
    _restoreToken = nil;
    _restoringPosition = nil;
    if (interrupted) return;
    if (recovery && item) [_positions setObject:recovery forKey:item];
    BrowserHistoryPosition *position = recovery ?: [_positions objectForKey:item];
    if (!position) return;
    if (position.cursorOrigin && self.cursorView) {
        CGRect frame = self.cursorView.frame;
        frame.origin = position.cursorOrigin.CGPointValue;
        self.cursorView.frame = frame;
    }
    // Home can replace its recommendations within the same history entry.
    // Leave Back/Forward scrolling to WebKit and YouTube, including late layout.
    if (!recovery && BrowserYouTubeIsHomeURL(url)) return;
    [self startRestoringPosition:position recovery:recovery != nil];
}

// WebKit can report a finished navigation before the first content size arrives.
// Keep the intended offset across session saves until layout or user input settles it.
- (CGPoint)sessionOffset {
    return _restoringPosition ? _restoringPosition.offset : _scroll.contentOffset;
}

- (void)restoreTabOffset:(CGPoint)offset {
    if (_restoreToken || _recoveryPosition || CGPointEqualToPoint(offset, CGPointZero)) return;
    BrowserHistoryPosition *position = [BrowserHistoryPosition new];
    position.offset = offset;
    if (_currentItem) [_positions setObject:position forKey:_currentItem];
    [self startRestoringPosition:position recovery:NO];
}

- (void)startRestoringPosition:(BrowserHistoryPosition *)position recovery:(BOOL)recovery {
    if (!recovery) _recoveringLostGrid = NO;
    _restoringPosition = position;
    if (!BrowserYouTubeIsListURL(_page.pageURL)) position.videoID = nil;
    _stableSamples = 0;
    _lastLayoutHeight = 0;
    _targetY = position.offset.y;
    if (_grid) [self resetGridLimit];
    _deadline = CACurrentMediaTime() + (position.videoID ? 30 : (recovery ? 15 : 5));
    _restoreToken = [NSObject new];
    [self restorePosition:_restoreToken];
}

- (void)restorePosition:(NSObject *)token {
    if (_restoreToken != token || !_page) return;
    if (CACurrentMediaTime() >= _deadline || _page.scrollView.dragging) {
        [self cancelRestoration];
        return;
    }
    BrowserHistoryPosition *position = _restoringPosition;
    if (!position.videoID) {
        [self applyPosition:token cardTop:nil];
        return;
    }

    // A retained watch page can still have links to the selected video while
    // YouTube is restoring its grid. Only the list card can anchor that row.
    NSString *script = [NSString stringWithFormat:
        @"(()=>{const id='%@',expected=%.6f,grid=%d;let nearest=null,distance=Infinity;"
         "for(const link of document.querySelectorAll('a[href*=\"'+id+'\"]')){"
            "const url=new URL(link.href);"
            "if(url.searchParams.get('v')!==id && url.pathname!=='/shorts/'+id && url.pathname!=='/live/'+id)continue;"
            "const card=link.closest('" BROWSER_YOUTUBE_CARD_SELECTOR "');"
            "if(grid && !card?.closest('ytd-rich-grid-renderer'))continue;"
            "const rect=(card||link).getBoundingClientRect();"
            "if(!rect.height || !rect.width || !innerWidth)continue;"
            "const top=(rect.top+scrollY)/innerWidth,d=Math.abs(top-expected);"
            "if(d<distance){distance=d;nearest=top;}"
         "}return nearest;})()", position.videoID, position.cardTop + position.offset.y / MAX(1, CGRectGetWidth(_page.bounds)),
        BrowserYouTubeIsGridURL(_page.pageURL)];
    __weak typeof(self) weakSelf = self;
    [_page evaluateJavaScript:script completion:^(id top) {
        [weakSelf applyPosition:token cardTop:top];
    }];
}

- (void)applyPosition:(NSObject *)token cardTop:(NSNumber *)top {
    if (_restoreToken != token) return;
    UIScrollView *scroll = _page.scrollView;
    if (!scroll || scroll.dragging || CACurrentMediaTime() >= _deadline) {
        [self cancelRestoration];
        return;
    }
    BrowserHistoryPosition *position = _restoringPosition;
    CGPoint target = position.offset;
    BOOL found = [top isKindOfClass:NSNumber.class] && isfinite(top.doubleValue);
    CGSize size = scroll.contentSize;
    // Keep the last calibrated offset while the grid changes height. A new
    // batch below the card must not undo a correction for a shelf above it.
    BOOL stableLayout = fabs(size.height - _lastLayoutHeight) < 1;
    if (found && stableLayout) {
        _targetY = (top.doubleValue - position.cardTop) * CGRectGetWidth(_page.bounds);
    }
    target.y = _targetY;
    _lastLayoutHeight = size.height;

    // Moving to the current end triggers the next batch on infinite lists.
    // Keep the original target until the list is tall enough to reach it.
    CGPoint available = CGPointMake(MAX(0, size.width - CGRectGetWidth(scroll.bounds)),
                                    MAX(0, size.height - CGRectGetHeight(scroll.bounds)));
    CGPoint next = CGPointMake(MIN(MAX(0, target.x), available.x), MIN(MAX(0, target.y), available.y));
    if (_grid && next.y > scroll.contentOffset.y) {
        // Wait for the first measurement, then follow loaded batches only.
        // Keep the original target even when the next batch is still empty.
        if (!stableLayout) _gridEnd = 0;
        [self sampleGridAtTime:CACurrentMediaTime()];
        next.y = MAX(scroll.contentOffset.y, MIN(next.y, _gridEnd));
        // Don't chain jumps through new batches on a stale measurement.
        if (next.y > scroll.contentOffset.y) _gridEnd = next.y;
    }
    BOOL moved = fabs(next.y - scroll.contentOffset.y) > 0.5 || fabs(next.x - scroll.contentOffset.x) > 0.5;
    if (moved) [scroll setContentOffset:next animated:NO];

    BOOL reached = next.y >= target.y - 1 && next.x >= target.x - 1;
    BOOL canCheckGrid = _grid && stableLayout && _listSnapshot.alpha > 0;
    if (!moved && reached && (!position.videoID || (found && stableLayout)) && (!_page.isLoading || canCheckGrid)) {
        _stableSamples++;
        if (stableLayout && _listSnapshot.alpha > 0) [self checkVisibleListContent:token];
        if (!_listSnapshot && _stableSamples >= (found ? 6 : 3)) {
            [self cancelRestoration];
            return;
        }
    } else {
        _stableSamples = 0;
    }

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        [weakSelf restorePosition:token];
    });
}

@end
