#import <UIKit/UIKit.h>

@class BrowserWebView;

NS_ASSUME_NONNULL_BEGIN

// The grid's loading indicator takes over when the retained frame expires.
static const NSTimeInterval BrowserGridSnapshotLifetime = 6;

// One history per browsing web view. Playback embeds have no history to restore.
@interface BrowserScrollHistory : NSObject

@property (nonatomic, weak, nullable) UIView *cursorView;
@property (nonatomic, readonly) BOOL showingListSnapshot;
@property (nonatomic, readonly) BOOL coveringGridRecovery;
@property (nonatomic, readonly) BOOL awaitingListDocument;

- (instancetype)initWithPage:(BrowserWebView *)page;
- (void)recordSelection:(nullable NSURL *)link cardTop:(nullable NSNumber *)cardTop;
- (void)savePosition;
@property (nonatomic, readonly) CGPoint sessionOffset;
- (void)restoreTabOffset:(CGPoint)offset;
- (void)resetGridLimit;
- (void)releaseListCaches;
- (CGFloat)limitScrollY:(CGFloat)y;
- (BOOL)reachedGridEndAtY:(CGFloat)y;
- (void)preserveListPositionForRecovery;
- (void)preserveListPositionForRecoveryFromProcessLoss:(BOOL)processLoss;
- (void)dismissListSnapshot;
- (void)navigationStarted;
- (void)didNavigateToItem:(nullable id)item;
- (void)didNavigateToItem:(nullable id)item fromTop:(BOOL)fromTop;
// User motion can take over a committed list. A tap can only hit-test a
// document that was already visible before this input.
- (BOOL)beginUserInteraction;
- (void)cancelRestoration;

@end

NS_ASSUME_NONNULL_END
