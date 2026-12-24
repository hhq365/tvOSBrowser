#import <UIKit/UIKit.h>

@interface BrowserTabViewModel : NSObject

@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, copy) NSString *requestURL;
@property (nonatomic, copy) NSString *previousURL;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *URLString;
@property (nonatomic, copy) NSDictionary *youTubeResume;
@property (nonatomic, strong) UIImage *snapshotImage;
@property (nonatomic, readonly) UIImage *siteIcon;
@property (nonatomic) CGPoint savedScrollOffset;
@property (nonatomic) BOOL hasSavedScrollOffset;
@property (nonatomic) BOOL needsScrollRestore;

- (instancetype)initWithSessionRepresentation:(NSDictionary *)sessionRepresentation;
- (NSDictionary *)sessionRepresentation;
- (void)updateIconForPage:(NSURL *)pageURL declaredURL:(NSURL *)iconURL onChange:(dispatch_block_t)onChange;

@end
