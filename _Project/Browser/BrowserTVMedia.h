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
- (BOOL)expandVideoForControlAtPoint:(CGPoint)point inWebView:(BrowserWebView *)webView
                     usingDOMService:(BrowserDOMInteractionService *)dom;
- (void)exitFullscreenInWebView:(BrowserWebView *)webView;

@end
