#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@protocol BrowserRemoteInputControllerHost <NSObject>

- (nullable UIScrollView *)browserRemoteInputControllerActiveScrollView;
- (CGFloat)browserRemoteInputControllerLimitScrollY:(CGFloat)target;
- (BOOL)browserRemoteInputControllerReachedEndAtY:(CGFloat)y;
- (void)browserRemoteInputControllerWillMove;
- (nullable UIViewController *)browserRemoteInputControllerPresentedViewController;
- (BOOL)browserRemoteInputControllerTopBarFocusActive;
- (BOOL)browserRemoteInputControllerHomeActive;
- (BOOL)browserRemoteInputControllerVideoActive;
- (BOOL)browserRemoteInputControllerSupportsVideoCursor;
- (void)browserRemoteInputControllerSelectVideoAtPoint:(CGPoint)point;
- (void)browserRemoteInputControllerCheckVideoMenu:(void (^)(BOOL visible))completion;
- (void)browserRemoteInputControllerHandleVideoPress:(UIPressType)type;
- (void)browserRemoteInputControllerHandleContextPress;
- (void)browserRemoteInputControllerHandleLongMenuPress;
- (BOOL)browserRemoteInputControllerTabOverviewVisible;
- (BOOL)browserRemoteInputControllerHandleTabOverviewSelectionAtPoint:(CGPoint)point;
- (void)browserRemoteInputControllerDismissTabOverview;
- (void)browserRemoteInputControllerHandlePrimaryAction;
- (void)browserRemoteInputControllerHandleMenuPress;
- (void)browserRemoteInputControllerHandlePlayPausePress;
- (void)browserRemoteInputControllerHandleAdvancedMenuPress;
- (void)browserRemoteInputControllerHoverAtPoint:(CGPoint)point completion:(void (^)(BOOL link))completion;
- (void)browserRemoteInputControllerCancelHover;
- (void)browserRemoteInputControllerSetWebInteractionEnabled:(BOOL)enabled;
- (void)browserRemoteInputControllerPersistSession;

@end

@interface BrowserRemoteInputController : NSObject

@property (nonatomic, readonly) UIImageView *cursorView;
@property (nonatomic, readonly) UIPanGestureRecognizer *manualScrollPanRecognizer;
@property (nonatomic, readonly) UITapGestureRecognizer *playPauseDoubleTapRecognizer;
@property (nonatomic, readonly, getter=isCursorModeEnabled) BOOL cursorModeEnabled;

- (instancetype)initWithHost:(id<BrowserRemoteInputControllerHost>)host
                    rootView:(UIView *)rootView NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

- (void)cancelHeldPress;
- (void)stopManualScrollInertia;
- (void)cancelHover;
- (void)hideVideoCursor;
- (void)handleGlobalSelectPress:(UIPress *)press;
- (void)handlePressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event;
- (BOOL)handlePressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event;
- (BOOL)handleTouchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event;
- (BOOL)handleTouchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event;
- (void)handleTouchesEnded;
- (void)setCursorModeEnabled:(BOOL)cursorModeEnabled;
- (void)refreshInteractionState;

@end

NS_ASSUME_NONNULL_END
