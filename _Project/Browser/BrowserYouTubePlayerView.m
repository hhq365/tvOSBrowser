#import "BrowserYouTubePlayerView.h"

#import "BrowserPreferencesStore.h"
#import "BrowserTVMedia.h"
#import "BrowserWebView.h"
#import "BrowserYouTubePlayer.h"

static void *BrowserPlayerScrollContext = &BrowserPlayerScrollContext;

@interface BrowserYouTubePlayerView () <BrowserWebViewDelegate>
@property (nonatomic, weak) BrowserWebView *page;
@property (nonatomic, readwrite) NSURL *navigationURL;
@property (nonatomic) NSURLRequest *request;
@property (nonatomic) BrowserWebView *player;
@property (nonatomic) UIActivityIndicatorView *spinner;
@property (nonatomic) UILabel *loadError;
@property (nonatomic) BOOL retriedLoad;
@property (nonatomic) CGRect documentFrame;
@property (nonatomic) CGFloat headerHeight;
@property (nonatomic) NSTimer *layoutTimer;
@property (nonatomic) BOOL measuring;
@end

@implementation BrowserYouTubePlayerView

+ (void)attachRequest:(NSURLRequest *)request toPage:(BrowserWebView *)page {
    BrowserYouTubePlayerView *view = [self new];
    view.page = page;
    view.navigationURL = BrowserYouTubePlayerRequest(page.pageURL, NSBundle.mainBundle.bundleIdentifier).URL;
    view.request = request;
    view.userInteractionEnabled = NO;
    view.clipsToBounds = YES;
    view.backgroundColor = UIColor.blackColor;
    view.accessibilityIdentifier = @"TVBro.YouTubePlayer";
    // The watch page can replace its video after the embed starts. Only the
    // embedded web view should ever produce audio during this visit.
    [page setMediaPlaybackSuspended:YES];
    page.youTubePlayer = view;
    [page addSubview:view];
    [page.scrollView addObserver:view forKeyPath:@"contentOffset" options:0 context:BrowserPlayerScrollContext];
    [view resumeLayout];
}

- (void)willMoveToSuperview:(UIView *)newSuperview {
    if (!newSuperview && self.superview) {
        [self.page.scrollView removeObserver:self forKeyPath:@"contentOffset" context:BrowserPlayerScrollContext];
        BOOL ownsPage = self.page.youTubePlayer == self;
        if (ownsPage) self.page.youTubePlayer = nil;
        self.player.delegate = nil;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPlayerContent) object:nil];
        [self suspend];
        [self.player stopLoading];
        // Suspending the embed can run the main loop. A new player may have
        // taken over the page while the old one was shutting down.
        if (ownsPage && !self.page.youTubePlayer) [self.page setMediaPlaybackSuspended:NO];
    }
    [super willMoveToSuperview:newSuperview];
}

- (void)dealloc {
    [_layoutTimer invalidate];
}

- (void)suspend {
    if (!self.layoutTimer) return;
    [self.layoutTimer invalidate];
    self.layoutTimer = nil;
    [self.player setMediaPlaybackSuspended:YES];
    [self.player pauseAllMediaPlayback];
}

- (void)resumeLayout {
    if (self.layoutTimer) return;
    [self.player setMediaPlaybackSuspended:NO];
    // The watch page replaces its placeholder after commit and can reflow as
    // recommendations load. Never block the remote or scroll loop on WebKit.
    __weak typeof(self) weakSelf = self;
    self.layoutTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        [weakSelf measurePlayer];
    }];
    [self measurePlayer];
}

- (void)measurePlayer {
    if (self.measuring || !self.page.window || self.fullScreen) return;
    self.measuring = YES;
    NSString *script = @"(()=>{"
        "const p=document.querySelector('#movie_player') || document.querySelector('#player-container-inner, #player-container-id');"
        "if(!p) return null;"
        "const r=p.getBoundingClientRect();"
        "if(r.width<100 || r.height<60 || (r.width>=innerWidth-1 && r.height>=innerHeight-1)) return null;"
        "const masthead=document.querySelector('#masthead-container,ytm-mobile-topbar-renderer');"
        "return [r.left+scrollX,r.top+scrollY,r.width,r.height,innerWidth,masthead?.getBoundingClientRect().bottom||0];"
        "})()";
    __weak typeof(self) weakSelf = self;
    [self.page evaluateJavaScript:script completion:^(NSArray *result) {
        typeof(self) view = weakSelf;
        view.measuring = NO;
        if (!view.layoutTimer || view.fullScreen || view.page.youTubePlayer != view) return;
        CGFloat width = CGRectGetWidth(view.page.bounds);
        CGRect frame = BrowserYouTubePlayerFrame(result, width);
        if (CGRectIsEmpty(frame)) return;
        view.documentFrame = frame;
        CGFloat header = result.count > 5 && [result[5] isKindOfClass:NSNumber.class] ? [result[5] doubleValue] : 0;
        view.headerHeight = isfinite(header) ? MAX(0, header * width / [result[4] doubleValue]) : 0;
        [view updatePosition];
        if (!view.player) [view loadPlayer];
    }];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == BrowserPlayerScrollContext) {
        if (!self.fullScreen) [self updatePosition];
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    }
}

- (void)updatePosition {
    CGRect viewport = self.page.bounds;
    CGPoint offset = self.page.scrollView.contentOffset;
    CGRect target = self.fullScreen ? viewport : CGRectOffset(self.documentFrame, -offset.x, -offset.y);
    if (!self.fullScreen) {
        viewport = UIEdgeInsetsInsetRect(viewport, UIEdgeInsetsMake(self.headerHeight, 0, 0, 0));
    }
    // Clip at the fixed YouTube header. Scrolling must not resize the player.
    CGRect visible = CGRectIntersection(viewport, target);
    self.hidden = CGRectIsEmpty(visible);
    self.frame = self.hidden ? target : visible;
    self.player.frame = CGRectOffset(target, -self.frame.origin.x, -self.frame.origin.y);
}

- (void)setFullScreen:(BOOL)fullScreen {
    if (_fullScreen == fullScreen || !self.player) return;
    _fullScreen = fullScreen;
    [self updatePosition];
}

- (void)loadPlayer {
    self.player = [[BrowserWebView alloc] initForEmbeddedPlaybackWithUserAgent:BrowserPreferencesStore.desktopUserAgent];
    self.player.delegate = self;
    self.player.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.player.scrollView.scrollEnabled = NO;
    [self addSubview:self.player];
    [self updatePosition];
    // Leave the underlying slot covered across relayouts and while navigating
    // away. The embedded web view still shows its own playback errors.
    [self.page evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.watchCover')]?.(true)"
                       completion:^(__unused id result) {}];
    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    self.spinner.center = CGPointMake(CGRectGetMidX(self.player.bounds), CGRectGetMidY(self.player.bounds));
    self.spinner.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
        UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [self.player addSubview:self.spinner];
    [self reloadPlayer];
}

- (void)reloadPlayer {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPlayerContent) object:nil];
    [self.loadError removeFromSuperview];
    self.loadError = nil;
    self.retriedLoad = NO;
    [self.spinner startAnimating];
    [self.player loadRequest:self.request];
}

- (void)webViewDidChangePageURL:(id)webView {
    [self checkPlayerContent];
}

- (void)webViewDidFinishLoad:(id)webView {
    // The embed configuration can arrive after the first visible controls.
    [self checkPlayerContent];
}

- (void)checkPlayerContent {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:_cmd object:nil];
    NSURL *url = self.player.pageURL;
    if (!url || self.page.youTubePlayer != self) return;
    __weak typeof(self) weakSelf = self;
    [self.player checkYouTubeEmbedWithCompletion:^(BOOL ready, BOOL restricted) {
        typeof(self) view = weakSelf;
        if (!view || view.page.youTubePlayer != view || ![view.player.pageURL isEqual:url]) return;
        if (restricted && [url.path isEqual:view.request.URL.path]) {
            [view.page restoreYouTubePageForVideoID:url.lastPathComponent];
        } else if (ready || !view.player.isLoading) {
            [view.spinner stopAnimating];
        } else if (view.spinner.isAnimating) {
            [view performSelector:@selector(checkPlayerContent) withObject:nil afterDelay:0.5];
        }
    }];
}

- (void)webView:(id)webView didFailLoadWithError:(NSError *)error {
    if (error.code == NSURLErrorCancelled) return;
    if (!self.retriedLoad && [error.domain isEqualToString:NSURLErrorDomain] &&
        (error.code == NSURLErrorNetworkConnectionLost || error.code == NSURLErrorTimedOut)) {
        self.retriedLoad = YES;
        [self.player loadRequest:self.request];
        return;
    }
    [self.spinner stopAnimating];
    UILabel *notice = [[UILabel alloc] initWithFrame:self.player.bounds];
    notice.backgroundColor = UIColor.blackColor;
    notice.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    notice.textColor = UIColor.whiteColor;
    notice.textAlignment = NSTextAlignmentCenter;
    notice.numberOfLines = 0;
    notice.text = [NSString stringWithFormat:@"YouTube could not load.\n%@\nPress Select to retry.", error.localizedDescription];
    [self.player addSubview:notice];
    self.loadError = notice;
}

- (BOOL)control:(UIPressType)press {
    if (press == UIPressTypeUpArrow) {
        self.fullScreen = !self.fullScreen;
        return YES;
    }
    if (press == UIPressTypeSelect || press == UIPressTypePlayPause) {
        if (self.loadError) {
            [self reloadPlayer];
            return YES;
        }
        // During startup YouTube can report buffering even though its video
        // is still paused on the poster. Never send pause in that case.
        NSString *action = [self.player stringByEvaluatingJavaScriptFromString:
            @"(()=>{const p=document.querySelector('#movie_player'),v=p?.querySelector('video');"
             "if(v?.error && !v.currentTime)return 'retry';"
             "if(!p?.playVideo || !p?.getPlayerState)return '';"
             "const state=p.getPlayerState();"
             "if(state===1 || (state===3 && v && !v.paused && v.readyState>0))p.pauseVideo();"
             "else p.playVideo();"
             "return 'handled'})()"];
        if ([action isEqualToString:@"retry"]) [self reloadPlayer];
        if (action.length) return YES;
    }
    return [[BrowserTVMedia new] controlVideoInWebView:self.player press:press];
}

// Translate the virtual remote pointer to the embedded web view's own viewport.
- (BOOL)handlePoint:(CGPoint)point hoverCompletion:(void (^)(BOOL))completion {
    BOOL select = completion == nil;
    if (!self.player || self.hidden || !CGRectContainsPoint(self.frame, point)) return NO;
    CGPoint local = [self.player convertPoint:point fromView:self.page];
    NSString *script = [NSString stringWithFormat:
        @"(()=>{const x=%.5f*innerWidth,y=%.5f*innerHeight,p=document.querySelector('#movie_player');"
         "if(!p)return '';"
         "const opts={bubbles:true,cancelable:true,view:window,clientX:x,clientY:y};"
         "const controls=document.querySelector('.player-controls-content');"
         // A normal tap lets YouTube auto-hide its overlay. The accessibility
         // toggle pins it open, even across fullscreen changes in this web view.
         "if(controls && getComputedStyle(controls).visibility==='hidden')controls.click();"
         "else p.dispatchEvent(new MouseEvent('mousemove',opts));"
         "if(!%d)return '';"
         "const hit=document.elementFromPoint(x,y);"
         "if(hit?.closest('.ytp-fullscreen-button,button.fullscreen-icon'))return 'fullscreen';"
         "if(hit?.closest('.ytmCuedOverlayPlayButton,.ytp-large-play-button'))return 'toggle';"
         "const slider=hit?.closest('.ytp-progress-bar,.ytPlayerProgressBarDragContainer');"
         "if(slider){const r=slider.getBoundingClientRect(),d=p.getDuration?.();"
            "if(r.width && Number.isFinite(d) && d>0 && !p.classList.contains('ad-showing'))"
                "p.seekTo?.(Math.max(0,Math.min(1,(x-r.x)/r.width))*d,true);"
            "return 'handled'}"
         "const button=hit?.closest('button,[role=menuitem],[role=menuitemradio],[role=menuitemcheckbox]');"
         "if(button){button.click();return 'handled'}"
         "return 'toggle'})()", local.x / self.player.bounds.size.width, local.y / self.player.bounds.size.height, select];
    if (completion) {
        [self.player evaluateJavaScript:script completion:^(__unused id result) { completion(YES); }];
        return YES;
    }
    NSString *action = [self.player stringByEvaluatingJavaScriptFromString:script];
    if ([action isEqualToString:@"fullscreen"]) self.fullScreen = YES;
    else if ([action isEqualToString:@"toggle"] || (select && self.loadError)) [self control:UIPressTypeSelect];
    return YES;
}

- (BOOL)hoverAtPoint:(CGPoint)point completion:(void (^)(BOOL))completion {
    return [self handlePoint:point hoverCompletion:completion];
}

- (BOOL)selectAtPoint:(CGPoint)point {
    return [self handlePoint:point hoverCompletion:nil];
}

@end
