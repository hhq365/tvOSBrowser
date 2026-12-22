#import <UIKit/UIKit.h>

@class BrowserWebView;

@interface BrowserTVMedia : NSObject

@property (nonatomic, copy) void (^onVideoMode)(void);
@property (nonatomic, copy) void (^onDownload)(NSURL *url);

- (void)showVideosInWebView:(BrowserWebView *)webView from:(UIViewController *)host;
- (BOOL)controlVideoInWebView:(BrowserWebView *)webView press:(UIPressType)press;
- (BOOL)hasVideoInWebView:(BrowserWebView *)webView;

@end
