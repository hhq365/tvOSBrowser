#import <UIKit/UIKit.h>

@class BrowserWebView;

// Owned by a single browsing tab. Both sizes use the same embedded web view.
@interface BrowserYouTubePlayerView : UIView

@property (nonatomic, readonly) NSURLRequest *request;
@property (nonatomic, getter=isFullScreen) BOOL fullScreen;

+ (void)attachRequest:(NSURLRequest *)request toPage:(BrowserWebView *)page;
- (void)resumeLayout;
- (void)suspend;
- (BOOL)hoverAtPoint:(CGPoint)point completion:(void (^)(BOOL))completion;
- (BOOL)selectAtPoint:(CGPoint)point;
- (BOOL)control:(UIPressType)press;
- (void)reloadPlayer;

@end
