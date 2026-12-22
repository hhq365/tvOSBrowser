#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// One request per instance. Start and cancel on the main thread.
@interface BrowserTabIconLoader : NSObject
- (void)loadURL:(NSURL *)url
    fallbackURL:(nullable NSURL *)fallbackURL
     completion:(void (^)(UIImage * _Nullable image))completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
