#import "BrowserScrollHistory.h"
#import "BrowserWebView.h"
#import "BrowserYouTubePlayer.h"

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
    NSObject *_restoreToken;
    BOOL _interruptedBeforeCommit;
    BOOL _resumeAfterCommit;
    CFTimeInterval _deadline;
    NSUInteger _stableSamples;
    CGFloat _lastLayoutHeight;
    CGFloat _targetY;
}

- (instancetype)initWithPage:(BrowserWebView *)page {
    if ((self = [super init])) {
        _page = page;
        // Two visits to the same URL can have different positions. Let WebKit
        // discard the corresponding record when it prunes a history entry.
        _positions = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                            valueOptions:NSPointerFunctionsStrongMemory];
    }
    return self;
}

- (void)navigationStarted {
    _interruptedBeforeCommit = NO;
    // Home can reload its current entry from popstate. Discard callbacks
    // from the outgoing document, but keep the pending restoration.
    if (_restoreToken) _resumeAfterCommit = YES;
    _restoreToken = nil;
}

- (void)cancelRestoration {
    // During a slow navigation the user can move the pointer before the new
    // history item is available. Don't move it back when the page arrives.
    if (_page.isLoading && !_page.pageURL) _interruptedBeforeCommit = YES;
    _resumeAfterCommit = NO;
    _restoreToken = nil;
}

- (void)savePosition {
    // Rapid Back / Forward can leave before the previous target is reachable.
    // Keep that target until the user takes over or restoration settles.
    if (!_currentItem || !_page.pageURL || _restoreToken) return;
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
    if (BrowserYouTubeIsListURL(_page.pageURL) && [cardTop isKindOfClass:NSNumber.class] && isfinite(cardTop.doubleValue)) {
        position.videoID = BrowserYouTubeVideoID(link, NULL);
        position.cardTop = cardTop.doubleValue;
    }
}

- (void)didNavigateToItem:(id)item {
    BOOL interrupted = _interruptedBeforeCommit;
    _interruptedBeforeCommit = NO;
    if (!item || (item == _currentItem && !_resumeAfterCommit)) return;
    _resumeAfterCommit = NO;
    _currentItem = item;
    _restoreToken = nil;
    if (interrupted) return;
    BrowserHistoryPosition *position = [_positions objectForKey:item];
    if (!position) return;
    if (position.cursorOrigin && self.cursorView) {
        CGRect frame = self.cursorView.frame;
        frame.origin = position.cursorOrigin.CGPointValue;
        self.cursorView.frame = frame;
    }
    if (!BrowserYouTubeIsListURL(_page.pageURL)) position.videoID = nil;
    _stableSamples = 0;
    _lastLayoutHeight = 0;
    _targetY = position.offset.y;
    _deadline = CACurrentMediaTime() + (position.videoID ? 30 : 5);
    _restoreToken = [NSObject new];
    [self restorePosition:_restoreToken];
}

- (void)restorePosition:(NSObject *)token {
    if (_restoreToken != token || !_page) return;
    if (CACurrentMediaTime() >= _deadline || _page.scrollView.dragging) {
        [self cancelRestoration];
        return;
    }
    BrowserHistoryPosition *position = [_positions objectForKey:_currentItem];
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
    BrowserHistoryPosition *position = [_positions objectForKey:_currentItem];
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
    BOOL moved = fabs(next.y - scroll.contentOffset.y) > 0.5 || fabs(next.x - scroll.contentOffset.x) > 0.5;
    if (moved) [scroll setContentOffset:next animated:NO];

    BOOL reached = next.y >= target.y - 1 && next.x >= target.x - 1;
    if (!moved && reached && (!position.videoID || (found && stableLayout)) && !_page.isLoading) {
        if (++_stableSamples >= (found ? 6 : 3)) {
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
