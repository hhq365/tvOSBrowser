#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// One controller belongs to one foreground YouTube embed. Call on the main
// thread. A missing WebKit reply API leaves the existing MP4 path available.
@interface BrowserHLSBridge : NSObject

+ (nullable instancetype)installOnContentController:(id)controller;
- (void)reset;
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
