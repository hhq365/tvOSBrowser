#import <UIKit/UIKit.h>

@interface BrowserTVHome : UIView
@property (nonatomic, copy) void (^onAction)(NSString *action, NSString *value);
@property (nonatomic, readonly) UIView *preferredItem;
- (void)refreshWithEngine:(NSString *)engine;
@end
