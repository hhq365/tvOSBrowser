#import <UIKit/UIKit.h>

@class BrowserNavigationService;
@class BrowserWebView;

NS_ASSUME_NONNULL_BEGIN

@interface BrowserTVSearch : UIViewController

@property (nonatomic, copy, nullable) void (^onRequest)(NSURLRequest *request);
- (void)beginDictationInput;

- (instancetype)initWithWebView:(BrowserWebView *)webView
              navigationService:(BrowserNavigationService *)service
                     findInPage:(BOOL)find;

@end

NS_ASSUME_NONNULL_END
