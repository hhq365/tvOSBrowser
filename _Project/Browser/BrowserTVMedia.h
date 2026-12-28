#import <UIKit/UIKit.h>

@class BrowserWebView;
@class BrowserDOMInteractionService;

@interface BrowserTVMedia : NSObject

@property (nonatomic, copy) void (^onVideoMode)(void);
@property (nonatomic, copy) void (^onDownload)(NSURL *url);

- (void)showVideosInWebView:(BrowserWebView *)webView from:(UIViewController *)host;
- (BOOL)controlVideoInWebView:(BrowserWebView *)webView press:(UIPressType)press;
- (BOOL)hasVideoInWebView:(BrowserWebView *)webView;
- (BOOL)usesPlayerControlsInWebView:(BrowserWebView *)webView;
- (BOOL)expandVideoInWebView:(BrowserWebView *)webView;
- (BOOL)handleVideoControlAtPoint:(CGPoint)point inWebView:(BrowserWebView *)webView
                     usingDOMService:(BrowserDOMInteractionService *)dom;
- (void)checkPlayerMenuInWebView:(BrowserWebView *)webView completion:(void (^)(BOOL visible))completion;
// Returns NO when the page player has closed or the user selected its exit button.
- (BOOL)selectFullScreenPlayerAtPoint:(CGPoint)point inWebView:(BrowserWebView *)webView
                       usingDOMService:(BrowserDOMInteractionService *)dom;
- (void)exitFullscreenInWebView:(BrowserWebView *)webView;

@end
