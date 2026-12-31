#import <UIKit/UIKit.h>
#import "BrowserScrollHistory.h"

NS_ASSUME_NONNULL_BEGIN

@class BrowserYouTubePlayerView;

FOUNDATION_EXPORT NSErrorDomain const BrowserContentProcessErrorDomain;

@protocol BrowserWebViewDelegate <NSObject>

@optional
- (void)webView:(id)webView offerDownload:(NSURL *)url;
- (BOOL)webView:(id _Nonnull)webView shouldStartLoadWithRequest:(NSURLRequest * _Nullable)request navigationType:(NSInteger)navigationType;
- (BOOL)webView:(id _Nonnull)webView shouldCreateNewTabWithRequest:(NSURLRequest * _Nullable)request navigationType:(NSInteger)navigationType;
- (void)webViewDidStartLoad:(id _Nonnull)webView;
- (void)webViewDidChangePageURL:(id)webView;
- (void)webViewDidChangePageHistory:(BrowserWebView *)webView;
- (void)webViewDidChangeTitle:(id)webView;
- (void)webViewNeedsYouTubeFallback:(BrowserWebView *)webView;
- (void)webViewDidEncounterYouTubeEmbedRestriction:(id)webView;
- (void)webViewWillRestoreYouTubePlayer:(BrowserWebView *)webView;
// Return NO if another panel currently owns the screen.
- (BOOL)webViewShowProtectedYouTubeFailure:(BrowserWebView *)webView;
- (void)webViewDidLoseContentProcess:(id)webView;
- (BOOL)webViewMayRecoverYouTubePage:(BrowserWebView *)webView;
- (void)webViewDidSuspendYouTubePlayback:(id)webView;
- (void)webViewDidChangeBlockedAdCount:(id)webView;
- (void)webViewDidFinishLoad:(id _Nonnull)webView;
- (void)webView:(id _Nonnull)webView didFailLoadWithError:(NSError * _Nonnull)error;

@end

@interface BrowserWebView : UIView

@property (nullable, nonatomic, weak) id<BrowserWebViewDelegate> delegate;
@property (nullable, nonatomic, weak) BrowserYouTubePlayerView *youTubePlayer;
@property (nullable, nonatomic, copy) NSDictionary *youTubeResume;
@property (nullable, nonatomic, readonly, strong) NSURLRequest *request;
// The app-issued embed request, including the active codec retry and Referer.
@property (nullable, nonatomic, readonly, copy) NSURLRequest *embedRequest;
// Only a Play action on the remote can start a previously cued embed.
@property (nonatomic) BOOL userStartedEmbed;
// The committed top-level page, including same-document history changes.
@property (nullable, nonatomic, readonly, copy) NSURL *pageURL;
@property (nullable, nonatomic, readonly, strong) UIScrollView *scrollView;
@property (nullable, nonatomic, readonly) BrowserScrollHistory *scrollHistory;
@property (nonatomic, readonly) BOOL waitingForListRecovery;
@property (nonatomic, readonly) BOOL canReloadYouTubeGrid;
@property (nonatomic, readonly) BOOL conservingGridResources;
@property (nullable, nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, getter=canGoBack) BOOL canGoBack;
@property (nonatomic, readonly, getter=canGoForward) BOOL canGoForward;
@property (nonatomic, readonly) BOOL canStepBack;
@property (nonatomic, readonly) BOOL canStepForward;
@property (nonatomic, readonly, getter=isLoading) BOOL loading;
@property (nonatomic, readonly) NSUInteger blockedAdCount;
@property (nonatomic) BOOL scalesPageToFit;
// Per-tab page zoom, independent of the text-size preference. 100 restores automatic fitting.
@property (nonatomic) NSInteger zoomPercent;

- (instancetype)initWithCoder:(NSCoder *)coder NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithUserAgent:(NSString * _Nullable)userAgent
      allowsInlineMediaPlayback:(BOOL)allowsInlineMediaPlayback NS_DESIGNATED_INITIALIZER;
// For an embedded player only, never a browsing tab.
- (instancetype)initForEmbeddedPlaybackWithUserAgent:(NSString *)userAgent;

// Run the original page action once the foreground embed's position has
// been handed back. A newer navigation supersedes an outstanding action.
- (void)afterPlayerExit:(dispatch_block_t)action;
- (void)loadRequest:(NSURLRequest * _Nullable)request;
- (void)loadYouTubeHome:(NSURL *)url;
// Returns YES if a retained watch page was covering the current document.
- (BOOL)dismissWatchSnapshot;
// HTTP(S) hosts inherit the global setting until overridden. Setting the
// current default removes the override.
+ (BOOL)adBlockingEnabledForURL:(nullable NSURL *)url;
+ (void)setAdBlockingEnabled:(BOOL)enabled forURL:(NSURL *)url;
- (void)updateContentFiltering;
// Reuse the current tab for videos and creator spaces, including script-opened cards.
- (BOOL)handleBilibiliSelection:(nullable NSURL *)url;
- (void)cancelBilibiliSelection;
- (void)updateTextFontSize:(NSUInteger)percent;
- (void)updateYouTubeColumns;
- (void)refreshPageTitle;
- (void)evaluateYouTubeHoverScript:(NSString *)script completion:(void (^)(BOOL interactive))completion;
- (void)cancelYouTubePreview;
- (void)handleMemoryWarning;
// Only a deliberate link selection may start a watch page automatically.
- (void)requestYouTubePlaybackForURL:(NSURL *)url;
- (void)requestYouTubePlaybackForURL:(NSURL *)url cardResume:(nullable NSDictionary *)card;
- (void)cancelYouTubePlaybackRequest;
- (void)resolveYouTubePlayerForPage:(NSURL *)url completion:(void (^)(NSURLRequest * _Nullable request))completion;
- (void)checkYouTubeEmbedWithCompletion:(void (^)(BOOL ready, BOOL restricted))completion;
- (void)restoreYouTubePageForVideoID:(NSString *)videoID;
- (void)tryProtectedYouTubePlayback:(NSString *)videoID requested:(BOOL)requested afterEmbed:(BOOL)afterEmbed;
- (void)resumeProtectedYouTubeCheck;
- (void)stopLoading;
// The toolbar refresh is distinct from reloading after recovery or a settings change.
- (void)reloadFromTop;
- (void)reload;
- (void)recoverYouTubePageIfNeeded;
- (void)checkForEmptyYouTubePageWhileActive:(BOOL (^)(void))stillActive;
// Send a single step to the page even if WebKit reports no toolbar history.
- (void)goBack;
- (void)goForward;
- (void)goBackFromRemote;
- (nullable NSString *)stringByEvaluatingJavaScriptFromString:(NSString * _Nonnull)script;
- (void)evaluateJavaScript:(NSString *)script completion:(void (^)(id _Nullable result))completion;
- (void)resolvePageIconURL:(void (^)(NSURL * _Nullable url))completion;
- (NSString * _Nonnull)runtimeMediaPreferenceReport;
- (void)setUserAgent:(NSString * _Nullable)userAgent;
- (void)pauseAllMediaPlayback;
- (void)setMediaPlaybackSuspended:(BOOL)suspended;

+ (NSArray<NSHTTPCookie *> * _Nonnull)allCookies;
+ (void)clearCachedDataWithCompletion:(void (^ _Nullable)(void))completion;
+ (void)clearCookiesWithCompletion:(void (^ _Nullable)(void))completion;
+ (void)resetWebsiteDataWithCompletion:(void (^ _Nullable)(void))completion;

@end

NS_ASSUME_NONNULL_END
