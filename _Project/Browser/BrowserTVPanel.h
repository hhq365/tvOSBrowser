#import <UIKit/UIKit.h>

@interface BrowserTVPanel : UIViewController

- (instancetype)initWithSection:(NSString *)section URL:(NSURL *)url title:(NSString *)title;
/// Called after dismissal. An empty action indicates that only a refresh is needed.
@property (nonatomic, copy) void (^onAction)(NSString *action, NSString *value);

@end
