#import <UIKit/UIKit.h>

@class BrowserTabViewModel;

@interface BrowserTVBar : UIView

@property (nonatomic, copy) void (^onAction)(NSString *action, NSInteger tabIndex);
@property (nonatomic, copy) void (^onPreview)(NSInteger tabIndex);
@property (nonatomic, readonly) CGFloat barHeight;
@property (nonatomic, readonly) UIView *preferredItem;

+ (NSArray<NSString *> *)hiddenActions;
+ (NSArray<NSString *> *)actionOrder;
+ (NSUInteger)topActionCount;
+ (void)saveActionOrder:(NSArray<NSString *> *)order;
- (void)updateWithTabs:(NSArray<BrowserTabViewModel *> *)tabs
           activeIndex:(NSInteger)index
               address:(NSString *)address
               canBack:(BOOL)back
            canForward:(BOOL)forward
               loading:(BOOL)loading
           zoomPercent:(NSInteger)zoom
            adBlocking:(BOOL)adBlocking
        blockedAdCount:(NSUInteger)count;
- (void)updateBlockedAdCount:(NSUInteger)count;
- (void)updateYouTubeColumnsForURL:(NSURL *)url;
- (void)updateIconForTab:(BrowserTabViewModel *)tab;
- (void)updateTitleForTab:(BrowserTabViewModel *)tab;
- (void)setBarsVisible:(BOOL)visible;
- (void)prepareToOpen;
- (void)focusTabs;
- (void)endPreview;

@end
