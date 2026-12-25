#import <UIKit/UIKit.h>

@class BrowserWebView;

NS_ASSUME_NONNULL_BEGIN

// One history per browsing web view. Playback embeds have no history to restore.
@interface BrowserScrollHistory : NSObject

@property (nonatomic, weak, nullable) UIView *cursorView;
@property (nonatomic, readonly) BOOL showingListSnapshot;
@property (nonatomic, readonly) BOOL coveringGridRecovery;
@property (nonatomic, readonly) BOOL awaitingListDocument;

- (instancetype)initWithPage:(BrowserWebView *)page;
- (void)recordSelection:(nullable NSURL *)link cardTop:(nullable NSNumber *)cardTop;
- (void)savePosition;
- (void)resetGridLimit;
- (CGFloat)limitScrollY:(CGFloat)y;
- (void)preserveListPositionForRecovery;
- (void)dismissListSnapshot;
- (void)navigationStarted;
- (void)didNavigateToItem:(nullable id)item;
- (void)cancelRestoration;

@end

NS_ASSUME_NONNULL_END
