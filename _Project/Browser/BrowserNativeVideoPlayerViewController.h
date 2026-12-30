#import <AVKit/AVKit.h>

@class BrowserWebView;

NS_ASSUME_NONNULL_BEGIN

@interface BrowserNativeVideoPlayerViewController : AVPlayerViewController

// Direct page media only. YouTube controls and the adapter's private HLS
// fragments belong to their web player throughout playback.
+ (BOOL)requiresWebPlayerInWebView:(BrowserWebView *)page;
+ (BOOL)canOpenPageVideoURL:(NSURL *)URL inWebView:(BrowserWebView *)page;
- (void)takeOverVideoInWebView:(BrowserWebView *)page;

- (instancetype)initWithURL:(NSURL *)URL title:(nullable NSString *)title;
- (instancetype)initWithURL:(NSURL *)URL
                      title:(nullable NSString *)title
             requestHeaders:(nullable NSDictionary<NSString *, NSString *> *)requestHeaders
                    cookies:(nullable NSArray<NSHTTPCookie *> *)cookies NS_DESIGNATED_INITIALIZER;

- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
