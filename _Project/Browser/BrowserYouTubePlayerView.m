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
@property (nonatomic) UIView *loadingCover;
@property (nonatomic) UIActivityIndicatorView *spinner;
@property (nonatomic) UILabel *loadError;
@property (nonatomic) BOOL retriedLoad;
@property (nonatomic) BOOL retryOnResume;
@property (nonatomic) NSUInteger loadGeneration;
@property (nonatomic) CGRect documentFrame;
@property (nonatomic) CGFloat headerHeight;
@property (nonatomic) NSTimer *layoutTimer;
@property (nonatomic) BOOL measuring;
@property (nonatomic) CFTimeInterval nextPositionCheck;
@property (nonatomic) NSUInteger positionCheck;
@property (nonatomic, copy) NSString *handoffToken;
@property (nonatomic) BOOL detaching;
@property (nonatomic) NSTimeInterval lastCachedTime;
@end

@implementation BrowserYouTubePlayerView

+ (void)showOnPage:(BrowserWebView *)page whileActive:(BOOL (^)(void))stillActive {
    if (page.youTubePlayer) {
        [page.youTubePlayer startWhileActive:stillActive];
        return;
    }
    // Once the original page has been uncovered, toolbar changes must not
    // replace it with a new overlay, even if the slot eventually appears.
    [page evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.watchCover')]?.('expired')" completion:^(id expired) {
        if ([expired isEqual:@YES] || !stillActive() || page.youTubePlayer) return;
        [[self prepareOnPage:page] startWhileActive:stillActive];
    }];
}

- (void)startWhileActive:(BOOL (^)(void))stillActive {
    // Measure the slot and show one indicator while YouTube resolves the
    // start position. Suspending the watch page earlier cancels autoplay.
    [self resumeLayout];
    if (self.request) return;
    BrowserWebView *page = self.page;
    [page resolveYouTubePlayerForPage:page.pageURL completion:^(NSURLRequest *request) {
        if (page.youTubePlayer != self) return;
        if (!request || !stillActive()) {
            [self removeFromSuperview];
            return;
        }
        self.request = request;
        [self measurePlayer];
    }];
}

+ (instancetype)prepareOnPage:(BrowserWebView *)page {
    BrowserYouTubePlayerView *view = [self new];
    view.page = page;
    view.navigationURL = BrowserYouTubePlayerRequest(page.pageURL, NSBundle.mainBundle.bundleIdentifier).URL;
    view.userInteractionEnabled = NO;
    view.clipsToBounds = YES;
    view.backgroundColor = UIColor.blackColor;
    view.accessibilityIdentifier = @"TVBro.YouTubePlayer";
    view.loadingCover = [UIView new];
    view.loadingCover.backgroundColor = UIColor.blackColor;
    view.loadingCover.userInteractionEnabled = NO;
    [view addSubview:view.loadingCover];
    view.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    view.spinner.color = UIColor.whiteColor;
    [view.loadingCover addSubview:view.spinner];
    [view.spinner startAnimating];
    page.youTubePlayer = view;
    [page addSubview:view];
    [page.scrollView addObserver:view forKeyPath:@"contentOffset" options:0 context:BrowserPlayerScrollContext];
    return view;
}

- (void)willMoveToSuperview:(UIView *)newSuperview {
    if (!newSuperview && self.superview) {
        [self.page.scrollView removeObserver:self forKeyPath:@"contentOffset" context:BrowserPlayerScrollContext];
        BOOL ownsPage = self.page.youTubePlayer == self;
        self.detaching = YES;
        self.player.delegate = nil;
        // Request the final clock while this overlay still owns the page.
        if (self.layoutTimer) [self suspend];
        else if (ownsPage && self.player) [self capturePositionBeforeSuspending:YES completion:nil];
        if (self.page.youTubePlayer == self) self.page.youTubePlayer = nil;
        [self.player stopLoading];
        // Suspending the embed can run the main loop. A new player may have
        // taken over the page while the old one was shutting down.
        if (ownsPage && self.player && !self.page.youTubePlayer) [self.page setMediaPlaybackSuspended:NO];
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
    [self cancelStartupChecks];
    [self capturePositionBeforeSuspending:YES completion:nil];
    [self.player setMediaPlaybackSuspended:YES];
    [self.player pauseAllMediaPlayback];
}

// Take one compositor snapshot of the visible page, including the clipped
// video surface. The embed can then stop and release its decoder as usual.
- (UIView *)watchPageSnapshot {
    BrowserWebView *page = self.page;
    if (!self.window || self.hidden || self.fullScreen || !self.player || self.loadError ||
        !self.loadingCover.hidden || page.hidden || page.youTubePlayer != self ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
        !CGRectIntersectsRect([self convertRect:self.bounds toView:self.window], self.window.bounds)) return nil;
    return [page snapshotViewAfterScreenUpdates:NO];
}

- (void)takeOverWatchPlayer {
    if (!self.player || self.page.youTubePlayer != self) return;
    self.handoffToken = NSUUID.UUID.UUIDString;
    self.lastCachedTime = -1;
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.handoff')]?.('%@','%@','take')",
        self.navigationURL.lastPathComponent, self.handoffToken];
    [self.page evaluateJavaScript:script completion:^(__unused id result) {}];
}

- (void)syncPositionToPageWithCompletion:(dispatch_block_t)completion {
    [self capturePositionBeforeSuspending:NO completion:completion];
}

// Cache the confirmed clock for SPA departures. Only commit on exit,
// suspension or completion. A seek must never start the hidden player.
- (void)sendPosition:(double)time ended:(BOOL)ended sync:(BOOL)sync completion:(dispatch_block_t)completion {
    if (!sync && !ended && self.lastCachedTime == time) {
        completion();
        return;
    }
    self.lastCachedTime = time;
    NSString *action = self.detaching ? @"release" : (sync || ended ? @"sync" : @"cache");
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.handoff')]?.('%@','%@','%@',%.6f,%@)",
        self.navigationURL.lastPathComponent, self.handoffToken, action, time, ended ? @"true" : @"false"];
    [self.page evaluateJavaScript:script completion:^(__unused id result) { completion(); }];
}

- (void)capturePositionBeforeSuspending:(BOOL)suspending completion:(dispatch_block_t)completion {
    BrowserWebView *page = self.page;
    NSURL *url = page.pageURL;
    NSURL *source = self.player.pageURL;
    NSString *videoID = BrowserYouTubeVideoID(url, NULL);
    if (page.youTubePlayer != self || !self.handoffToken || self.loadError || ![url.path isEqual:@"/watch"] ||
        !videoID || ![self.navigationURL.lastPathComponent isEqual:videoID] ||
        ![source.scheme isEqual:@"https"] || ![source.host isEqual:@"www.youtube.com"] ||
        source.user || source.password || (source.port && source.port.integerValue != 443) ||
        ![source.path isEqual:self.navigationURL.path]) {
        if (completion) completion();
        return;
    }
    NSUInteger check = ++self.positionCheck;
    NSUInteger generation = self.loadGeneration;
    NSInteger previous = BrowserYouTubeResumeSeconds(page.youTubeResume, url);
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.position')]?.('%@',%@,%ld,true)",
        videoID, suspending ? @"true" : @"false", (long)previous];

    // Keep a detached decoder alive only for the final read. Navigation
    // must still finish if either WebKit process has stopped responding.
    BOOL sync = suspending || completion != nil;
    __weak typeof(self) weakSelf = self;
    __block BrowserYouTubePlayerView *held = sync ? self : nil;
    __block dispatch_block_t pending = completion;
    dispatch_block_t finish = ^{
        held = nil;
        dispatch_block_t done = pending;
        pending = nil;
        if (done) done();
    };
    if (sync) {
        // A timer tick must not supersede the pending exit sample.
        self.nextPositionCheck = CACurrentMediaTime() + 2;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), finish);
    }
    [self.player evaluateJavaScript:script completion:^(id value) {
        typeof(self) view = sync ? held : weakSelf;
        BrowserWebView *tab = view.page;
        BOOL ownsPage = tab.youTubePlayer == view;
        if (!view || view.positionCheck != check || view.loadGeneration != generation ||
            (!ownsPage && (!view.detaching || tab.youTubePlayer)) || ![tab.pageURL isEqual:url] ||
            ![view.player.pageURL isEqual:source]) {
            finish();
            return;
        }
        if (!sync && view.layoutTimer && [value isEqual:@"protected"]) {
            BOOL requested = view.player.userStartedEmbed || [view.player.embedRequest.URL.query containsString:@"autoplay=1"];
            [tab tryProtectedYouTubePlayback:videoID requested:requested afterEmbed:YES];
            finish();
            return;
        }
        if (!value && sync && view.lastCachedTime >= 0) {
            // A mid-roll or an outstanding seek has no content clock.
            // Flush the last confirmed sample for this visit if available.
            NSString *flush = [NSString stringWithFormat:
                @"window[Symbol.for('com.hhq365.tvbro.handoff')]?.('%@','%@','%@')",
                videoID, view.handoffToken, view.detaching ? @"release" : @"sync"];
            [tab evaluateJavaScript:flush completion:^(__unused id result) { finish(); }];
            return;
        }
        NSArray *sample = value;
        if (![sample isKindOfClass:NSArray.class] || sample.count != 3 ||
            ![sample[0] isKindOfClass:NSNumber.class] || ![sample[1] isKindOfClass:NSNumber.class] ||
            sample[0] == (id)kCFBooleanTrue || sample[0] == (id)kCFBooleanFalse ||
            sample[1] == (id)kCFBooleanTrue || sample[1] == (id)kCFBooleanFalse ||
            (sample[2] != (id)kCFBooleanTrue && sample[2] != (id)kCFBooleanFalse)) {
            finish();
            return;
        }
        double time = [sample[1] doubleValue];
        BOOL ended = [sample[2] boolValue];
        if (!isfinite(time) || time < 0 || time > INT32_MAX || (ended && !time) ||
            [sample[0] doubleValue] != (ended ? 0 : floor(time))) {
            finish();
            return;
        }
        NSInteger seconds = [sample[0] integerValue];
        // A final sample can arrive just after removal. The ownership,
        // generation and URL checks above still guard that last write.
        if (seconds != previous && BrowserYouTubeResumeSeconds(tab.youTubeResume, url) == previous) {
            tab.youTubeResume = BrowserYouTubeResumeRecord(url, seconds);
            if (suspending && [tab.delegate respondsToSelector:@selector(webViewDidSuspendYouTubePlayback:)])
                [tab.delegate webViewDidSuspendYouTubePlayback:tab];
        }
        [view sendPosition:time ended:ended sync:sync completion:finish];
    }];
}

- (void)resumeLayout {
    if (self.layoutTimer) return;
    [self.player setMediaPlaybackSuspended:NO];
    // The watch page replaces its placeholder after commit and can reflow as
    // recommendations load. Never block the remote or scroll loop on WebKit.
    __weak typeof(self) weakSelf = self;
    self.layoutTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        // Also sample in full screen, where layout measurements are skipped.
        if (weakSelf.player && CACurrentMediaTime() >= weakSelf.nextPositionCheck) {
            weakSelf.nextPositionCheck = CACurrentMediaTime() + 2;
            [weakSelf capturePositionBeforeSuspending:NO completion:nil];
        }
        [weakSelf measurePlayer];
    }];
    if (self.retryOnResume) {
        [self retryPlayer];
    } else if (self.player && self.spinner.isAnimating) {
        [self performSelector:@selector(finishStartup) withObject:nil afterDelay:12];
        [self checkPlayerContent];
    }
    [self measurePlayer];
}

- (void)measurePlayer {
    if (self.measuring || !self.page.window || self.fullScreen) return;
    self.measuring = YES;
    NSUInteger generation = self.loadGeneration;
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.watchFrame')]?.('%@')", self.navigationURL.lastPathComponent];
    __weak typeof(self) weakSelf = self;
    [self.page evaluateJavaScript:script completion:^(id result) {
        typeof(self) view = weakSelf;
        view.measuring = NO;
        if (view.loadGeneration != generation || !view.layoutTimer || view.fullScreen || view.page.youTubePlayer != view) return;
        if ([result isEqual:@"expired"]) {
            if (!view.player) [view removeFromSuperview];
            return;
        }
        CGFloat width = CGRectGetWidth(view.page.bounds);
        NSArray *metrics = result;
        CGRect frame = BrowserYouTubePlayerFrame(metrics, width);
        if (CGRectIsEmpty(frame)) return;
        view.documentFrame = frame;
        CGFloat header = metrics.count > 5 && [metrics[5] isKindOfClass:NSNumber.class] ? [metrics[5] doubleValue] : 0;
        view.headerHeight = isfinite(header) ? MAX(0, header * width / [metrics[4] doubleValue]) : 0;
        [view updatePosition];
        if (view.request && !view.player) [view loadPlayer];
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
    CGRect content = CGRectOffset(target, -self.frame.origin.x, -self.frame.origin.y);
    self.player.frame = content;
    self.loadingCover.frame = content;
    self.spinner.center = CGPointMake(CGRectGetMidX(self.loadingCover.bounds), CGRectGetMidY(self.loadingCover.bounds));
}

- (void)setFullScreen:(BOOL)fullScreen {
    if (_fullScreen == fullScreen || !self.player) return;
    _fullScreen = fullScreen;
    [self updatePosition];
    if (!fullScreen) [self syncPositionToPageWithCompletion:^{}];
}

- (void)loadPlayer {
    // On tvOS the desktop embed can stop receiving media after the first
    // minute. Keep the mobile player profile local to this foreground view.
    self.player = [[BrowserWebView alloc] initForEmbeddedPlaybackWithUserAgent:BrowserPreferencesStore.mobileUserAgent];
    // Suspend only after finding a usable slot. If measurement times out,
    // the page's own fallback must still be able to play.
    [self takeOverWatchPlayer];
    [self.page setMediaPlaybackSuspended:YES];
    if (self.page.youTubePlayer != self) return;
    self.player.delegate = self;
    self.player.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.player.scrollView.scrollEnabled = NO;
    [self insertSubview:self.player belowSubview:self.loadingCover];
    [self updatePosition];
    [self reloadPlayer];
}

- (void)cancelStartupChecks {
    // A retry can commit at the same URL before a previous probe returns.
    self.loadGeneration++;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkPlayerContent) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(finishStartup) object:nil];
}

- (void)beginStartup {
    [self cancelStartupChecks];
    [self.loadError removeFromSuperview];
    self.loadError = nil;
    self.retryOnResume = NO;
    self.loadingCover.hidden = NO;
    [self.spinner startAnimating];
    if (self.layoutTimer) [self performSelector:@selector(finishStartup) withObject:nil afterDelay:12];
}

- (void)loadPlayerRequest:(NSURLRequest *)request {
    if (!self.player || self.page.youTubePlayer != self) return;
    [self beginStartup];
    [self.player loadRequest:request];
}

- (void)webViewDidStartLoad:(id)webView {
    // A codec retry can replace the document without calling loadPlayerRequest:.
    if (webView == self.player && self.page.youTubePlayer == self && !self.loadError)
        [self beginStartup];
}

- (void)updateContentFiltering {
    [self.player updateContentFiltering];
}

- (void)reloadPlayer {
    self.retriedLoad = NO;
    if (BrowserYouTubeResumeSeconds(self.page.youTubeResume, self.page.pageURL)) [self retryPlayer];
    else [self loadPlayerRequest:self.request];
}

- (void)retryPlayer {
    // Preserve the requested start, codec fallback and app Referer. After
    // startup the lost process can no longer tell us whether playback was
    // paused, so never replay the original autoplay flag in that case.
    NSURLRequest *request = self.player.embedRequest ?: self.request;
    NSInteger seconds = BrowserYouTubeResumeSeconds(self.page.youTubeResume, self.page.pageURL);
    if (seconds || self.retryOnResume || !self.spinner.isAnimating)
        request = BrowserYouTubePausedRequest(request, seconds);
    [self loadPlayerRequest:request];
}

- (void)revealPlayer {
    [self cancelStartupChecks];
    [self.spinner stopAnimating];
    self.loadingCover.hidden = YES;
    if (!self.loadError) {
        [self.player evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.embedVisible')]?.()"
                            completion:^(__unused id value) {}];
    }
}

- (void)finishStartup {
    if (!self.layoutTimer || !self.spinner.isAnimating || self.page.youTubePlayer != self) return;
    NSURL *url = self.player.pageURL;
    // Keep the spinner until a slow navigation actually commits. Once there
    // is content, let YouTube show its own controls, prompts and buffering.
    if (!url && self.player.isLoading) {
        [self performSelector:_cmd withObject:nil afterDelay:2];
        return;
    }
    if (!url) {
        [self playerUnavailable];
        return;
    }
    if (self.player.isLoading || ![url isEqual:self.player.embedRequest.URL]) {
        [self revealPlayer];
        return;
    }
    NSUInteger generation = self.loadGeneration;
    __weak typeof(self) weakSelf = self;
    [self.player evaluateJavaScript:
        @"document.readyState==='complete' && !!document.body && !document.body.innerText.trim() && "
         "!document.body.querySelector(':not(script):not(style):not(noscript):not(link)')"
        completion:^(id empty) {
            typeof(self) view = weakSelf;
            if (!view || view.loadGeneration != generation || view.page.youTubePlayer != view ||
                ![view.player.pageURL isEqual:url]) return;
            if ([empty isEqual:@YES]) [view playerUnavailable];
            else [view revealPlayer];
        }];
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
    if (!url || !self.layoutTimer || self.loadError || self.page.youTubePlayer != self) return;
    NSUInteger generation = self.loadGeneration;
    __weak typeof(self) weakSelf = self;
    [self.player checkYouTubeEmbedWithCompletion:^(BOOL ready, BOOL restricted) {
        typeof(self) view = weakSelf;
        if (!view || view.loadGeneration != generation || view.page.youTubePlayer != view ||
            ![view.player.pageURL isEqual:url]) return;
        if (restricted && [url.path isEqual:view.request.URL.path]) {
            [view.page restoreYouTubePageForVideoID:url.lastPathComponent];
        } else if (ready) {
            [view revealPlayer];
        } else if (view.spinner.isAnimating) {
            [NSObject cancelPreviousPerformRequestsWithTarget:view selector:@selector(checkPlayerContent) object:nil];
            [view performSelector:@selector(checkPlayerContent) withObject:nil afterDelay:0.1];
        }
    }];
}

- (void)webViewDidLoseContentProcess:(id)webView {
    if (webView == self.player) [self playerUnavailable];
}

- (void)playerUnavailable {
    NSError *error = [NSError errorWithDomain:BrowserContentProcessErrorDomain code:1
        userInfo:@{NSLocalizedDescriptionKey: @"The embedded player stopped responding."}];
    [self webView:self.player didFailLoadWithError:error];
}

- (void)webView:(id)webView didFailLoadWithError:(NSError *)error {
    if (webView != self.player || self.page.youTubePlayer != self || self.loadError ||
        self.retryOnResume || error.code == NSURLErrorCancelled) return;
    BOOL transient = [error.domain isEqualToString:NSURLErrorDomain] &&
        (error.code == NSURLErrorNetworkConnectionLost || error.code == NSURLErrorTimedOut);
    if (!self.retriedLoad && (transient || [error.domain isEqual:BrowserContentProcessErrorDomain])) {
        self.retriedLoad = YES;
        if (self.layoutTimer) [self retryPlayer];
        else self.retryOnResume = YES;
        return;
    }
    UILabel *notice = [[UILabel alloc] initWithFrame:self.player.bounds];
    notice.backgroundColor = UIColor.blackColor;
    notice.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    notice.textColor = UIColor.whiteColor;
    notice.textAlignment = NSTextAlignmentCenter;
    notice.numberOfLines = 0;
    notice.text = [NSString stringWithFormat:@"YouTube could not load.\n%@\nPress Select to retry.", error.localizedDescription];
    [self.player addSubview:notice];
    self.loadError = notice;
    [self.player pauseAllMediaPlayback];
    [self revealPlayer];
}

- (BOOL)control:(UIPressType)press {
    if (!self.player) return YES;
    if (press == UIPressTypeUpArrow) {
        self.fullScreen = !self.fullScreen;
        return YES;
    }
    if (press == UIPressTypeLeftArrow || press == UIPressTypeRightArrow) {
        [self.player evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.playerControls')]?.('seek')"
                            completion:^(__unused id value) {}];
    } else if (press == UIPressTypeDownArrow) {
        NSString *result = [self.player stringByEvaluatingJavaScriptFromString:
            @"window[Symbol.for('com.hhq365.tvbro.playerControls')]?.('mute')"];
        if ([result isEqualToString:@"handled"]) return YES;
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
             "if(state===1 || (state===3 && v && !v.paused && v.readyState>0)){p.pauseVideo();return 'pause'}"
             "p.playVideo();return 'play'})()"];
        if ([action isEqualToString:@"retry"]) [self reloadPlayer];
        else if ([action isEqualToString:@"play"] || [action isEqualToString:@"pause"]) {
            self.player.userStartedEmbed = self.layoutTimer && [action isEqualToString:@"play"];
            [self capturePositionBeforeSuspending:NO completion:nil];
        }
        if (action.length) return YES;
    }
    return [[BrowserTVMedia new] controlVideoInWebView:self.player press:press];
}

- (void)checkSettingsVisible:(void (^)(BOOL))completion {
    if (!self.player || !self.fullScreen || self.hidden) {
        completion(NO);
        return;
    }
    [self.player evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.playerControls')]?.('settingsVisible')"
                        completion:^(id result) {
        completion([result isEqual:@YES]);
    }];
}

- (BOOL)dismissSettingsIfVisible {
    if (!self.player || self.loadError || self.hidden || !self.window) return NO;
    NSString *action = [self.player stringByEvaluatingJavaScriptFromString:
        @"window[Symbol.for('com.hhq365.tvbro.playerControls')]?.('back')"];
    return [action isEqualToString:@"handled"];
}

// Translate the virtual remote pointer to the embedded web view's own viewport.
- (BOOL)handlePoint:(CGPoint)point hoverCompletion:(void (^)(BOOL))completion {
    BOOL select = completion == nil;
    if (!self.player || self.hidden || !CGRectContainsPoint(self.frame, point)) return NO;
    if (self.loadError) {
        if (select) [self reloadPlayer];
        else completion(YES);
        return YES;
    }
    CGPoint local = [self.player convertPoint:point fromView:self.page];
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.playerControls')]?.('%@',%.5f,%.5f)",
        select ? @"select" : @"hover", local.x / self.player.bounds.size.width, local.y / self.player.bounds.size.height];
    if (completion) {
        [self.player evaluateJavaScript:script completion:^(__unused id result) { completion(YES); }];
        return YES;
    }
    NSString *action = [self.player stringByEvaluatingJavaScriptFromString:script];
    if ([action isEqualToString:@"fullscreen"]) self.fullScreen = !self.fullScreen;
    else if ([action isEqualToString:@"toggle"]) [self control:UIPressTypeSelect];
    return YES;
}

- (BOOL)hoverAtPoint:(CGPoint)point completion:(void (^)(BOOL))completion {
    return [self handlePoint:point hoverCompletion:completion];
}

- (BOOL)selectAtPoint:(CGPoint)point {
    return [self handlePoint:point hoverCompletion:nil];
}

@end
