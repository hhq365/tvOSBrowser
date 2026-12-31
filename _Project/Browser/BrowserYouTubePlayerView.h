#import <UIKit/UIKit.h>

@class BrowserWebView;

// Owned by a single browsing tab. Both sizes use the same embedded web view.
@interface BrowserYouTubePlayerView : UIView

// Identifies the video and explicit link time, independent of playback state.
@property (nonatomic, readonly) NSURL *navigationURL;
@property (nonatomic, getter=isFullScreen) BOOL fullScreen;

+ (void)showOnPage:(BrowserWebView *)page whileActive:(BOOL (^)(void))stillActive;
- (void)resumeLayout;
- (void)suspend;
- (UIView *)watchPageSnapshot;
// Capture the foreground player's clock before the watch document changes.
- (void)syncPositionToPageWithCompletion:(dispatch_block_t)completion;
- (BOOL)hoverAtPoint:(CGPoint)point completion:(void (^)(BOOL))completion;
- (BOOL)selectAtPoint:(CGPoint)point;
- (BOOL)dismissSettingsIfVisible;
- (void)checkSettingsVisible:(void (^)(BOOL visible))completion;
- (BOOL)control:(UIPressType)press;
- (void)updateContentFiltering;
- (void)reloadPlayer;

@end
