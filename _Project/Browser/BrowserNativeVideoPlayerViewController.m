#import "BrowserNativeVideoPlayerViewController.h"
#import "BrowserNativeVideoAssetLoader.h"
#import "BrowserWebView.h"
#import "BrowserYouTubePlayer.h"

#import <AVFoundation/AVFoundation.h>

static NSString * const kBrowserNativeVideoPlayerLogPrefix = @"[NativeVideoPlayer]";
static NSString * const kBrowserNativePlayerInputLogPrefix = @"[InputTrace][NativePlayer]";

static NSString *BrowserNativePlayerPressTypeString(UIPressType type) {
    switch (type) {
        case UIPressTypeMenu: return @"Menu";
        case UIPressTypePlayPause: return @"PlayPause";
        case UIPressTypeSelect: return @"Select";
        case UIPressTypeUpArrow: return @"Up";
        case UIPressTypeDownArrow: return @"Down";
        case UIPressTypeLeftArrow: return @"Left";
        case UIPressTypeRightArrow: return @"Right";
        default: return [NSString stringWithFormat:@"Type-%ld", (long)type];
    }
}

static NSString *BrowserNativePlayerPressPhaseString(UIPressPhase phase) {
    switch (phase) {
        case UIPressPhaseBegan: return @"Began";
        case UIPressPhaseChanged: return @"Changed";
        case UIPressPhaseStationary: return @"Stationary";
        case UIPressPhaseEnded: return @"Ended";
        case UIPressPhaseCancelled: return @"Cancelled";
        default: return [NSString stringWithFormat:@"Phase-%ld", (long)phase];
    }
}

@interface BrowserNativeVideoPlayerViewController ()

@property (nonatomic, strong) NSURL *videoURL;
@property (nonatomic, copy) NSString *videoTitle;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *requestHeaders;
@property (nonatomic, copy) NSArray<NSHTTPCookie *> *requestCookies;
@property (nonatomic, strong) BrowserNativeVideoAssetLoader *assetLoader;
@property (nonatomic, weak) BrowserWebView *sourcePage;
@property (nonatomic, copy) NSURL *sourceDocument;
@property (nonatomic, copy) NSString *sourceToken;
@property (nonatomic, weak) AVPlayerItem *sourceItem;
@property (nonatomic) NSTimeInterval startTime;
@property (nonatomic) NSTimeInterval pageDuration;
@property (nonatomic) BOOL readingPosition;
@property (nonatomic) BOOL awaitingStart;
@property (nonatomic) BOOL played;
@property (nonatomic) BOOL finished;

@end

@implementation BrowserNativeVideoPlayerViewController

- (void)log:(NSString *)format, ... NS_FORMAT_FUNCTION(1,2) {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    NSLog(@"%@ %@", kBrowserNativeVideoPlayerLogPrefix, message);
}

- (instancetype)initWithURL:(NSURL *)URL title:(NSString *)title {
    return [self initWithURL:URL title:title requestHeaders:nil cookies:nil];
}

- (instancetype)initWithURL:(NSURL *)URL
                      title:(NSString *)title
             requestHeaders:(NSDictionary<NSString *,NSString *> *)requestHeaders
                    cookies:(NSArray<NSHTTPCookie *> *)cookies {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _videoURL = URL;
        _videoTitle = [title copy] ?: @"";
        _requestHeaders = [requestHeaders copy] ?: @{};
        _requestCookies = [cookies copy] ?: @[];
        self.modalPresentationStyle = UIModalPresentationFullScreen;
    }
    return self;
}

+ (BOOL)requiresWebPlayerInWebView:(BrowserWebView *)page {
    NSURL *document = page.pageURL ?: page.request.URL;
    NSString *host = document.host.lowercaseString;
    return page.youTubePlayer || BrowserYouTubeVideoID(document, NULL) ||
        [host isEqual:@"youtube.com"] || [host hasSuffix:@".youtube.com"] ||
        [host isEqual:@"youtube-nocookie.com"] || [host hasSuffix:@".youtube-nocookie.com"];
}

+ (BOOL)canOpenPageVideoURL:(NSURL *)URL inWebView:(BrowserWebView *)page {
    if (!URL.host.length || URL.user || URL.password ||
        ![@[@"http", @"https"] containsObject:URL.scheme.lowercaseString] ||
        [self requiresWebPlayerInWebView:page]) return NO;
    // A tvBro playlist contains only the chunks currently buffered by the
    // web player. It expires on navigation and has a different time origin.
    if ([URL.pathExtension.lowercaseString isEqual:@"m4s"] ||
        ([URL.host.lowercaseString hasSuffix:@".googlevideo.com"] && [URL.path isEqual:@"/videoplayback"])) return NO;
    if ([@[@"127.0.0.1", @"localhost", @"::1"] containsObject:URL.host.lowercaseString] &&
        URL.pathComponents.count > 2 && [[NSUUID alloc] initWithUUIDString:URL.pathComponents[1]]) return NO;
    return YES;
}

// Match one top-level video twice, including its DOM identity. A same-URL
// reload, a reused element or a second takeover invalidates the old owner.
- (NSString *)pageVideoScriptForExit:(BOOL)exit time:(double)time duration:(double)duration {
    NSArray *arguments = @[self.sourceDocument.absoluteString, self.videoURL.absoluteString, self.sourceToken,
                           @(exit), @(time), @(duration)];
    NSData *json = [NSJSONSerialization dataWithJSONObject:arguments options:0 error:nil];
    if (!json) return nil;
    return [NSString stringWithFormat:
        @"(([href,url,token,exit,time,duration])=>{"
         "if(location.href!==href)return;"
         "const key=Symbol.for('com.hhq365.tvbro.nativePlayer');"
         "if(exit && document[key]!==token)return;"
         "if(exit)delete document[key];else document[key]=token;"
         "const match=v=>{"
            "if(v.currentSrc)return v.currentSrc===url&&(!v.src||v.src===url);"
            "return v.src?v.src===url:[...v.querySelectorAll('source[src]')].some(s=>s.src===url);"
         "};"
         "const matches=[...document.querySelectorAll('video')].filter(match);"
         "if(matches.length!==1)return;"
         "const v=matches[0];"
         "if(v.srcObject||v.mediaKeys||v.error||v.seeking||v.duration===Infinity||"
            "v.closest('.ad-showing,.ad-interrupting,.vjs-ad-playing,.ima-ad-container,[data-ad-slot]'))return;"
         "const sources=JSON.stringify([v.src,...[...v.querySelectorAll('source[src]')].map(s=>s.src)]);"
         "if(!exit){"
            "v.pause();v[key]={token,sources,clock:v.currentTime};"
            "return [v.ended?0:v.currentTime,Number.isFinite(v.duration)?v.duration:0];"
         "}"
         "const owner=v[key];if(owner?.token!==token)return;"
         "delete v[key];"
         "if(!v.paused||owner.sources!==sources||Math.abs(owner.clock-v.currentTime)>1||"
            "!Number.isFinite(v.duration)||v.duration<=0||Math.abs(v.duration-duration)>2||time<=0||time>duration)return;"
         "v.currentTime=time===duration?v.duration:Math.min(time,v.duration);"
         "if(!v.paused)v.pause();"
        "})(%@)", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]];
}

- (void)takeOverVideoInWebView:(BrowserWebView *)page {
    if (![self.class canOpenPageVideoURL:self.videoURL inWebView:page]) return;
    self.sourcePage = page;
    self.sourceDocument = page.pageURL;
    if (self.sourceDocument) {
        self.sourceToken = NSUUID.UUID.UUIDString;
        self.readingPosition = YES;
        __weak typeof(self) weakSelf = self;
        void (^finish)(id) = ^(id result) {
            typeof(self) view = weakSelf;
            if (!view.readingPosition) return;
            view.readingPosition = NO;
            if ([result isKindOfClass:NSArray.class] && [result count] == 2 &&
                [result[0] isKindOfClass:NSNumber.class] && [result[1] isKindOfClass:NSNumber.class] &&
                [view.sourcePage.pageURL isEqual:view.sourceDocument]) {
                double time = [result[0] doubleValue], duration = [result[1] doubleValue];
                if (isfinite(duration) && duration <= INT32_MAX && isfinite(time) && time > 0 && time < duration) {
                    view.startTime = time;
                    view.pageDuration = duration;
                }
            }
            [view startPlayerIfReady];
        };
        [page evaluateJavaScript:[self pageVideoScriptForExit:NO time:0 duration:0] completion:finish];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ finish(nil); });
    }
    [page pauseAllMediaPlayback];
}

- (void)startPlayerIfReady {
    if (!self.awaitingStart || self.readingPosition) return;
    AVPlayerItem *item = self.player.currentItem;
    if (self.startTime > 0 && item.status == AVPlayerItemStatusUnknown) return;
    self.awaitingStart = NO;
    double duration = CMTimeGetSeconds(item.duration);
    if (self.startTime > 0 && self.startTime < duration && fabs(duration - self.pageDuration) <= 2 &&
        [self.sourcePage.pageURL isEqual:self.sourceDocument]) {
        [self.player seekToTime:CMTimeMakeWithSeconds(self.startTime, 600)
                toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }
    self.startTime = 0;
    [self.player play];
}

- (void)returnPositionToPage {
    BrowserWebView *page = self.sourcePage;
    if (!self.sourceToken || ![page.pageURL isEqual:self.sourceDocument] || page.youTubePlayer) return;
    AVPlayerItem *item = self.player.currentItem;
    double time = CMTimeGetSeconds(item.currentTime), duration = CMTimeGetSeconds(item.duration);
    if (item == self.sourceItem && item.status == AVPlayerItemStatusReadyToPlay && (self.played || self.finished) &&
        isfinite(duration) && duration > 0 && duration <= INT32_MAX && isfinite(time) && time >= 0 && time <= duration + 0.5) {
        time = self.finished ? duration : MIN(time, duration);
    } else {
        time = duration = 0;
    }
    NSString *script = [self pageVideoScriptForExit:YES time:time duration:duration];
    self.sourceToken = nil;
    [page evaluateJavaScript:script completion:^(__unused id result) {}];
}

- (void)handlePlayerItemDidPlayToEnd:(NSNotification *)notification {
    self.finished = YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.view.backgroundColor = UIColor.blackColor;
    self.showsPlaybackControls = YES;
    AVPlayerItem *playerItem = nil;
    if (self.requestHeaders.count > 0 || self.requestCookies.count > 0) {
        NSMutableDictionary *assetOptions = [NSMutableDictionary dictionary];
        if (self.requestHeaders.count > 0) {
            assetOptions[@"AVURLAssetHTTPHeaderFieldsKey"] = self.requestHeaders;
            NSString *userAgent = self.requestHeaders[@"User-Agent"];
            if (userAgent.length > 0) {
                assetOptions[@"AVURLAssetHTTPUserAgentKey"] = userAgent;
            }
        }
        if (self.requestCookies.count > 0) {
            assetOptions[@"AVURLAssetHTTPCookiesKey"] = self.requestCookies;
        }
        self.assetLoader = [[BrowserNativeVideoAssetLoader alloc] initWithRequestHeaders:self.requestHeaders cookies:self.requestCookies];
        NSURL *assetURL = [self.assetLoader assetURLForPlaybackURL:self.videoURL];
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:assetURL options:assetOptions];
        [self.assetLoader attachToAsset:asset];
        playerItem = [AVPlayerItem playerItemWithAsset:asset];
        [self log:@"using request headers %@ cookies=%lu", self.requestHeaders, (unsigned long)self.requestCookies.count];
    } else {
        playerItem = [AVPlayerItem playerItemWithURL:self.videoURL];
    }
    self.sourceItem = playerItem;
    self.player = [AVPlayer playerWithPlayerItem:playerItem];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handlePlayerItemDidPlayToEnd:)
        name:AVPlayerItemDidPlayToEndTimeNotification object:playerItem];
    [self log:@"created player url=%@", self.videoURL.absoluteString ?: @""];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handlePlayerItemFailedToPlayToEndTime:)
                                                 name:AVPlayerItemFailedToPlayToEndTimeNotification
                                               object:self.player.currentItem];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handlePlayerItemNewErrorLogEntry:)
                                                 name:AVPlayerItemNewErrorLogEntryNotification
                                               object:self.player.currentItem];

    [self.player.currentItem addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew context:NULL];
    if (@available(tvOS 10.0, *)) {
        [self.player addObserver:self
                      forKeyPath:@"timeControlStatus"
                         options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew
                         context:NULL];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    NSLog(@"%@ viewDidAppear", kBrowserNativePlayerInputLogPrefix);
    self.awaitingStart = YES;
    [self startPlayerIfReady];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    NSLog(@"%@ viewWillDisappear", kBrowserNativePlayerInputLogPrefix);
    self.awaitingStart = NO;
    [self log:@"viewWillDisappear pause"];
    [self.player pause];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || !self.presentingViewController) [self returnPositionToPage];
}

- (void)dealloc {
    @try {
        [self.player.currentItem removeObserver:self forKeyPath:@"status"];
    } @catch (__unused NSException *exception) {}
    @try {
        [self.player removeObserver:self forKeyPath:@"timeControlStatus"];
    } @catch (__unused NSException *exception) {}
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)togglePlayback {
    if (self.player.rate > 0.0) {
        [self log:@"toggle pause"];
        [self.player pause];
    } else {
        [self log:@"toggle play"];
        [self.player play];
    }
}

- (void)skipByInterval:(NSTimeInterval)delta {
    if (self.player.currentItem == nil) {
        return;
    }

    NSTimeInterval currentTime = CMTimeGetSeconds(self.player.currentTime);
    if (!isfinite(currentTime)) {
        currentTime = 0.0;
    }

    NSTimeInterval duration = CMTimeGetSeconds(self.player.currentItem.duration);
    NSTimeInterval targetTime = currentTime + delta;
    if (isfinite(duration) && duration > 0.0) {
        targetTime = MIN(MAX(targetTime, 0.0), MAX(duration - 0.05, 0.0));
    } else {
        targetTime = MAX(targetTime, 0.0);
    }

    [self log:@"seek delta=%0.3f from=%0.3f to=%0.3f", delta, currentTime, targetTime];
    CMTime seekTime = CMTimeMakeWithSeconds(targetTime, NSEC_PER_SEC);
    [self.player seekToTime:seekTime toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
}

- (void)scrubByHorizontalDelta:(CGFloat)delta {
    // Approximate touch-surface horizontal movement to timeline seek.
    NSTimeInterval secondsDelta = (NSTimeInterval)delta / 4.0;
    if (fabs(secondsDelta) < 0.01) {
        return;
    }
    [self skipByInterval:secondsDelta];
}

- (void)closePlayer {
    [self log:@"close player"];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)handlePlayerItemFailedToPlayToEndTime:(NSNotification *)notification {
    NSError *error = notification.userInfo[AVPlayerItemFailedToPlayToEndTimeErrorKey];
    [self log:@"failedToPlayToEnd error=%@", error];
}

- (void)handlePlayerItemNewErrorLogEntry:(NSNotification *)notification {
    AVPlayerItemErrorLog *errorLog = self.player.currentItem.errorLog;
    AVPlayerItemErrorLogEvent *lastEvent = errorLog.events.lastObject;
    [self log:@"errorLog domain=%@ status=%ld comment=%@ serverAddress=%@ playbackSessionID=%@",
     lastEvent.errorDomain ?: @"",
     (long)lastEvent.errorStatusCode,
     lastEvent.errorComment ?: @"",
     lastEvent.serverAddress ?: @"",
     lastEvent.playbackSessionID ?: @""];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary<NSKeyValueChangeKey,id> *)change context:(void *)context {
    if (object == self.player.currentItem && [keyPath isEqualToString:@"status"]) {
        switch (self.player.currentItem.status) {
            case AVPlayerItemStatusUnknown:
                [self log:@"item status=unknown error=%@", self.player.currentItem.error];
                break;
            case AVPlayerItemStatusReadyToPlay: {
                dispatch_async(dispatch_get_main_queue(), ^{ [self startPlayerIfReady]; });
                [self log:@"item status=ready duration=%f likelyToKeepUp=%d bufferEmpty=%d",
                 CMTimeGetSeconds(self.player.currentItem.duration),
                 self.player.currentItem.isPlaybackLikelyToKeepUp,
                 self.player.currentItem.isPlaybackBufferEmpty];
                break;
            }
            case AVPlayerItemStatusFailed:
                [self log:@"item status=failed error=%@", self.player.currentItem.error];
                break;
        }
        return;
    }

    if (object == self.player && [keyPath isEqualToString:@"timeControlStatus"]) {
        if (@available(tvOS 10.0, *)) {
            NSString *status = @"unknown";
            switch (self.player.timeControlStatus) {
                case AVPlayerTimeControlStatusPaused:
                    status = @"paused";
                    break;
                case AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate:
                    status = @"waiting";
                    break;
                case AVPlayerTimeControlStatusPlaying:
                    self.played = YES;
                    self.finished = NO;
                    status = @"playing";
                    break;
            }
            [self log:@"timeControlStatus=%@ reason=%@", status, self.player.reasonForWaitingToPlay ?: @""];
            return;
        }
    }

    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    UIPress *press = presses.anyObject;
    if (press != nil && (press.type == UIPressTypeMenu || press.type == UIPressTypePlayPause || press.type == UIPressTypeSelect)) {
        NSLog(@"%@ pressesBegan type=%@ phase=%@",
              kBrowserNativePlayerInputLogPrefix,
              BrowserNativePlayerPressTypeString(press.type),
              BrowserNativePlayerPressPhaseString(press.phase));
    }
    [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    UIPress *press = presses.anyObject;
    if (press != nil && (press.type == UIPressTypeMenu || press.type == UIPressTypePlayPause || press.type == UIPressTypeSelect)) {
        NSLog(@"%@ pressesEnded type=%@ phase=%@",
              kBrowserNativePlayerInputLogPrefix,
              BrowserNativePlayerPressTypeString(press.type),
              BrowserNativePlayerPressPhaseString(press.phase));
    }
    [super pressesEnded:presses withEvent:event];
}

@end
