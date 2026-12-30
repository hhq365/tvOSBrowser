#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// One controller belongs to one WebView. Call on the main
// thread. A missing WebKit reply API leaves the existing MP4 path available.
@interface BrowserHLSBridge : NSObject

+ (nullable instancetype)installOnContentController:(id)controller;
// Browsing tabs must match the current top-level watch URL, including SPA changes.
- (void)bindWatchView:(id)view onEvent:(void (^)(NSString *videoID, NSString *event, NSInteger seconds, BOOL paused))handler;
- (void)reset;
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
