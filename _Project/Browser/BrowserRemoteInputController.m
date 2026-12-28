#import "BrowserRemoteInputController.h"

static const NSTimeInterval BrowserVideoCursorTimeout = 3.0;

static CGFloat BrowserManualScrollOffset(CGFloat offset, CGFloat delta, CGFloat length, CGFloat viewport) {
    // WebKit can briefly report a shorter document while keeping the old offset.
    // Clamping against that size would turn a downward swipe into a jump to the top.
    if (!isfinite(offset) || !isfinite(length) || !isfinite(viewport) || viewport <= 0 ||
        offset < 0 || offset > length - viewport) return offset;
    return MIN(MAX(offset + delta, 0), length - viewport);
}

static UIImage *BrowserDefaultCursor(void) {
    static UIImage *image;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        image = [UIImage imageNamed:@"Cursor"];
    });
    return image;
}

static UIImage *BrowserPointerCursor(void) {
    static UIImage *image;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        image = [UIImage imageNamed:@"Pointer"];
    });
    return image;
}

@interface BrowserRemoteInputController ()

@property (nonatomic, weak) id<BrowserRemoteInputControllerHost> host;
@property (nonatomic, weak) UIView *rootView;
@property (nonatomic, readwrite) UIImageView *cursorView;
@property (nonatomic, readwrite) UIPanGestureRecognizer *manualScrollPanRecognizer;
@property (nonatomic, readwrite) UITapGestureRecognizer *playPauseDoubleTapRecognizer;
@property (nonatomic, readwrite, getter=isCursorModeEnabled) BOOL cursorModeEnabled;
@property (nonatomic) CGPoint lastTouchLocation;
@property (nonatomic) NSTimer *hoverTimer;
@property (nonatomic) NSObject *hoverToken;
@property (nonatomic) BOOL hoverPending;
@property (nonatomic) CADisplayLink *manualScrollDisplayLink;
@property (nonatomic) CGPoint manualScrollVelocity;
@property (nonatomic) CFTimeInterval manualScrollLastTimestamp;
@property (nonatomic) CFTimeInterval manualScrollLastMovementTimestamp;
@property (nonatomic) BOOL canRetryAtEnd;
@property (nonatomic) BOOL pageOwnsSelect;
@property (nonatomic) BOOL videoOwnsSelect;
@property (nonatomic) UIImageView *videoCursor;
@property (nonatomic) NSTimer *videoCursorTimer;
@property (nonatomic) NSValue *videoSelectPoint;
@property (nonatomic) CFTimeInterval lastSelectPressTimestamp;
@property (nonatomic) BOOL awaitingSecondSelectPress;
@property (nonatomic) CFTimeInterval menuBegan;
@property (nonatomic) BOOL contextTriggered;
@property (nonatomic) NSTimer *arrowTimer;
@property (nonatomic) UIPressType heldArrow;
@property (nonatomic) NSUInteger arrowSteps;

@end

@implementation BrowserRemoteInputController

- (instancetype)initWithHost:(id<BrowserRemoteInputControllerHost>)host
                    rootView:(UIView *)rootView {
    self = [super init];
    if (self) {
        _host = host;
        _rootView = rootView;
        _lastTouchLocation = CGPointMake(-1, -1);
        _cursorModeEnabled = YES;

        _cursorView = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 64, 64)];
        _cursorView.center = CGPointMake(CGRectGetMidX([UIScreen mainScreen].bounds), CGRectGetMidY([UIScreen mainScreen].bounds));
        _cursorView.image = BrowserDefaultCursor();

        _playPauseDoubleTapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handlePlayPauseDoubleTap:)];
        _playPauseDoubleTapRecognizer.numberOfTapsRequired = 2;
        _playPauseDoubleTapRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        [rootView addGestureRecognizer:_playPauseDoubleTapRecognizer];

        _manualScrollPanRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleManualScrollPan:)];
        _manualScrollPanRecognizer.allowedTouchTypes = @[ @(UITouchTypeIndirect) ];
        _manualScrollPanRecognizer.cancelsTouchesInView = NO;
        _manualScrollPanRecognizer.enabled = NO;
        [rootView addGestureRecognizer:_manualScrollPanRecognizer];
    }
    return self;
}

- (void)setCursorModeEnabled:(BOOL)cursorModeEnabled {
    BOOL wasCursorModeEnabled = self.cursorModeEnabled;
    _cursorModeEnabled = cursorModeEnabled;
    self.lastTouchLocation = CGPointMake(-1, -1);
    [self stopManualScrollInertia];
    [self refreshInteractionState];
    if (!wasCursorModeEnabled && cursorModeEnabled) {
        [self.host browserRemoteInputControllerPersistSession];
    }
}

- (BOOL)hasNativeFocus {
    return [self.host browserRemoteInputControllerTopBarFocusActive] ||
           [self.host browserRemoteInputControllerHomeActive] ||
           [self.host browserRemoteInputControllerVideoActive] ||
           [self.host browserRemoteInputControllerPresentedViewController] != nil;
}

- (void)refreshInteractionState {
    if (self.videoCursor && ![self.host browserRemoteInputControllerSupportsVideoCursor]) [self hideVideoCursor];
    UIScrollView *scrollView = [self.host browserRemoteInputControllerActiveScrollView];
    BOOL controlsActive = [self.host browserRemoteInputControllerTopBarFocusActive] ||
        [self.host browserRemoteInputControllerHomeActive] || [self.host browserRemoteInputControllerVideoActive];
    if (controlsActive) {
        [self cancelHeldPress];
        self.awaitingSecondSelectPress = NO;
        [self stopManualScrollInertia];
        self.lastTouchLocation = CGPointMake(-1, -1);
    }
    BOOL shouldAllowWebInteraction = !self.cursorModeEnabled &&
        ![self.host browserRemoteInputControllerTabOverviewVisible] &&
        !controlsActive;
    scrollView.scrollEnabled = shouldAllowWebInteraction;
    self.manualScrollPanRecognizer.enabled = shouldAllowWebInteraction;
    [self.host browserRemoteInputControllerSetWebInteractionEnabled:shouldAllowWebInteraction];
    self.cursorView.hidden = !self.cursorModeEnabled ||
        [self.host browserRemoteInputControllerTabOverviewVisible] ||
        controlsActive;
    if (self.cursorView.hidden && !self.videoCursor) [self cancelHover];
}

// Keep the page pointer (including its saved history position) independent
// from the temporary pointer over a full-screen player.
- (void)hideVideoCursor {
    // Leaving the player or suspending the app may interrupt a held Select.
    self.videoOwnsSelect = NO;
    self.videoSelectPoint = nil;
    [self.videoCursorTimer invalidate];
    self.videoCursorTimer = nil;
    if (!self.videoCursor) return;
    [self cancelHover];
    [self.videoCursor removeFromSuperview];
    self.videoCursor = nil;
}

- (void)resetVideoCursorTimeout {
    if (!self.videoCursor) return;
    if (self.videoCursorTimer.valid) {
        self.videoCursorTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:BrowserVideoCursorTimeout];
        return;
    }
    __weak typeof(self) weakSelf = self;
    self.videoCursorTimer = [NSTimer scheduledTimerWithTimeInterval:BrowserVideoCursorTimeout repeats:NO block:^(NSTimer *timer) {
        [weakSelf.host browserRemoteInputControllerCheckVideoMenu:^(BOOL visible) {
            typeof(self) self = weakSelf;
            // A new swipe or a different player invalidates an in-flight check.
            if (!self || self.videoCursorTimer != timer) return;
            self.videoCursorTimer = nil;
            if (visible || self.videoSelectPoint) [self resetVideoCursorTimeout];
            else [self hideVideoCursor];
        }];
    }];
}

- (void)showVideoCursor {
    if (!self.videoCursor) {
        self.videoCursor = [[UIImageView alloc] initWithFrame:self.cursorView.bounds];
        self.videoCursor.image = BrowserDefaultCursor();
        // The layer position is always the arrow tip, even when it points down.
        self.videoCursor.layer.anchorPoint = CGPointZero;
        self.videoCursor.layer.position = CGPointMake(CGRectGetMidX(self.rootView.bounds), CGRectGetMidY(self.rootView.bounds));
        [self.rootView addSubview:self.videoCursor];
    }
    [self resetVideoCursorTimeout];
}

- (BOOL)applyManualScrollDelta:(CGPoint)delta {
    if (!isfinite(delta.x) || !isfinite(delta.y) || CGPointEqualToPoint(delta, CGPointZero)) return NO;
    UIScrollView *scrollView = [self.host browserRemoteInputControllerActiveScrollView];
    if (scrollView == nil) {
        return NO;
    }

    CGPoint contentOffset = scrollView.contentOffset;
    CGSize size = scrollView.contentSize, viewport = scrollView.bounds.size;
    CGPoint nextOffset = CGPointMake(BrowserManualScrollOffset(contentOffset.x, delta.x, size.width, viewport.width),
                                     BrowserManualScrollOffset(contentOffset.y, delta.y, size.height, viewport.height));
    if (nextOffset.y > contentOffset.y) {
        nextOffset.y = [self.host browserRemoteInputControllerLimitScrollY:nextOffset.y];
    }
    // Even a swipe with zero remaining scroll range can ask for the next
    // batch. Consume it once at the edge, including while still loading.
    if (self.canRetryAtEnd && delta.y > 0 && contentOffset.y >= 0 &&
        contentOffset.y <= MAX(0, size.height - viewport.height) &&
        [self.host browserRemoteInputControllerReachedEndAtY:nextOffset.y]) {
        self.canRetryAtEnd = NO;
    }
    // A held direction can reach the current end before the next batch arrives.
    if (!isfinite(nextOffset.x) || !isfinite(nextOffset.y) || CGPointEqualToPoint(contentOffset, nextOffset)) return NO;
    [scrollView setContentOffset:nextOffset animated:NO];
    return YES;
}

- (void)stopManualScrollInertia {
    [self.manualScrollDisplayLink invalidate];
    self.manualScrollDisplayLink = nil;
    self.manualScrollVelocity = CGPointZero;
    self.manualScrollLastTimestamp = 0;
    self.manualScrollLastMovementTimestamp = 0;
}

- (void)startManualScrollInertiaWithVelocity:(CGPoint)velocity {
    [self stopManualScrollInertia];
    if (!isfinite(velocity.x) || !isfinite(velocity.y)) return;
    if (fabs(velocity.x) < 25.0 && fabs(velocity.y) < 25.0) {
        return;
    }

    // Limit a flick to three viewports per second, even on a slow frame.
    CGFloat limit = 3 * CGRectGetHeight(self.rootView.bounds);
    self.manualScrollVelocity = CGPointMake(MAX(-limit, MIN(velocity.x, limit)),
                                           MAX(-limit, MIN(velocity.y, limit)));
    self.manualScrollLastTimestamp = 0;
    self.manualScrollDisplayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(handleManualScrollDisplayLink:)];
    [self.manualScrollDisplayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)handleManualScrollDisplayLink:(CADisplayLink *)displayLink {
    if (self.cursorModeEnabled ||
        [self.host browserRemoteInputControllerTabOverviewVisible] ||
        [self.host browserRemoteInputControllerTopBarFocusActive]) {
        [self stopManualScrollInertia];
        return;
    }

    if (self.manualScrollLastTimestamp <= 0) {
        self.manualScrollLastTimestamp = displayLink.timestamp;
        return;
    }

    CFTimeInterval deltaTime = displayLink.timestamp - self.manualScrollLastTimestamp;
    self.manualScrollLastTimestamp = displayLink.timestamp;

    CGFloat stepTime = MIN(deltaTime, 1.0 / 20);
    CGPoint step = CGPointMake(self.manualScrollVelocity.x * stepTime, self.manualScrollVelocity.y * stepTime);
    BOOL didMove = [self applyManualScrollDelta:step];

    CGFloat decay = pow(0.92, deltaTime * 60.0);
    self.manualScrollVelocity = CGPointMake(self.manualScrollVelocity.x * decay, self.manualScrollVelocity.y * decay);

    if (!didMove ||
        (fabs(self.manualScrollVelocity.x) < 10.0 && fabs(self.manualScrollVelocity.y) < 10.0)) {
        [self stopManualScrollInertia];
        [self.host browserRemoteInputControllerPersistSession];
    }
}

// UIKit may deliver Select to the focused button, the web view, or both the
// root and a button. Only a press that began on the page may click the DOM.
- (void)handleGlobalSelectPress:(UIPress *)press {
    if (press.phase == UIPressPhaseBegan) {
        self.videoOwnsSelect = [self.host browserRemoteInputControllerVideoActive] &&
            ![self.host browserRemoteInputControllerPresentedViewController];
        // A Select that starts with the cursor hidden is always a playback
        // command, even if the finger shifts slightly before release.
        self.videoSelectPoint = self.videoOwnsSelect && self.videoCursor ?
            [NSValue valueWithCGPoint:self.videoCursor.layer.position] : nil;
        if (self.videoSelectPoint) [self resetVideoCursorTimeout];
        self.pageOwnsSelect = !self.hasNativeFocus && ![self.host browserRemoteInputControllerTabOverviewVisible];
        self.contextTriggered = NO;
        if (self.pageOwnsSelect && self.cursorModeEnabled) {
            [self performSelector:@selector(showContextMenu) withObject:nil afterDelay:0.58];
        }
    } else if (press.phase == UIPressPhaseEnded || press.phase == UIPressPhaseCancelled) {
        if (press.phase == UIPressPhaseCancelled) {
            self.videoOwnsSelect = NO;
            self.videoSelectPoint = nil;
        }
        BOOL click = self.pageOwnsSelect && press.phase == UIPressPhaseEnded && !self.contextTriggered && !self.hasNativeFocus;
        [self cancelHeldPress];
        if (click) [self handleSelectPressEnded];
    }
}

- (void)handleDeferredSelectPressAction {
    if (!self.awaitingSecondSelectPress) {
        return;
    }

    self.awaitingSecondSelectPress = NO;
    self.lastTouchLocation = CGPointMake(-1, -1);

    if (self.hasNativeFocus) {
        return;
    }

    if ([self.host browserRemoteInputControllerTabOverviewVisible]) {
        [self.host browserRemoteInputControllerHandleTabOverviewSelectionAtPoint:self.cursorView.frame.origin];
        return;
    }

    [self.host browserRemoteInputControllerHandlePrimaryAction];
}

- (void)handleSelectPressEnded {
    CFTimeInterval now = CACurrentMediaTime();
    if (self.awaitingSecondSelectPress && (now - self.lastSelectPressTimestamp) < 0.35) {
        self.awaitingSecondSelectPress = NO;
        self.lastSelectPressTimestamp = now;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(handleDeferredSelectPressAction) object:nil];
        if (![self.host browserRemoteInputControllerTabOverviewVisible]) {
            [self setCursorModeEnabled:!self.cursorModeEnabled];
        }
        return;
    }

    self.awaitingSecondSelectPress = YES;
    self.lastSelectPressTimestamp = now;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(handleDeferredSelectPressAction) object:nil];
    [self performSelector:@selector(handleDeferredSelectPressAction) withObject:nil afterDelay:0.3];
}

- (void)handlePlayPauseDoubleTap:(UITapGestureRecognizer *)sender {
    if (sender.state != UIGestureRecognizerStateEnded) {
        return;
    }
    if (self.hasNativeFocus) {
        return;
    }
    if ([self.host browserRemoteInputControllerTabOverviewVisible]) {
        [self.host browserRemoteInputControllerDismissTabOverview];
        return;
    }
    [self.host browserRemoteInputControllerHandleAdvancedMenuPress];
}

- (void)handleManualScrollPan:(UIPanGestureRecognizer *)gestureRecognizer {
    if (self.cursorModeEnabled ||
        [self.host browserRemoteInputControllerTabOverviewVisible] ||
        [self.host browserRemoteInputControllerTopBarFocusActive]) {
        return;
    }

    if (gestureRecognizer.state == UIGestureRecognizerStateBegan) {
        [self.host browserRemoteInputControllerWillMove];
        [self stopManualScrollInertia];
        self.canRetryAtEnd = YES;
    }

    CGPoint translation = [gestureRecognizer translationInView:self.rootView];
    if (!CGPointEqualToPoint(translation, CGPointZero)) {
        BOOL moved = [self applyManualScrollDelta:CGPointMake(-translation.x, -translation.y)];
        [gestureRecognizer setTranslation:CGPointZero inView:self.rootView];
        self.manualScrollLastMovementTimestamp = moved ? CACurrentMediaTime() : 0;
    }

    if (gestureRecognizer.state == UIGestureRecognizerStateEnded) {
        self.canRetryAtEnd = NO;
        CFTimeInterval timeSinceLastMovement = CACurrentMediaTime() - self.manualScrollLastMovementTimestamp;
        CGPoint velocity = [gestureRecognizer velocityInView:self.rootView];
        if (timeSinceLastMovement < 0.08) {
            [self startManualScrollInertiaWithVelocity:CGPointMake(-velocity.x, -velocity.y)];
        } else {
            [self stopManualScrollInertia];
        }
        [self.host browserRemoteInputControllerPersistSession];
    } else if (gestureRecognizer.state == UIGestureRecognizerStateCancelled ||
               gestureRecognizer.state == UIGestureRecognizerStateFailed) {
        self.canRetryAtEnd = NO;
        [self stopManualScrollInertia];
        [self.host browserRemoteInputControllerPersistSession];
    }
}

- (void)cancelHeldPress {
    if (self.arrowTimer) self.canRetryAtEnd = NO;
    self.pageOwnsSelect = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showContextMenu) object:nil];
    [self.arrowTimer invalidate];
    self.arrowTimer = nil;
}

- (void)showContextMenu {
    if (self.hasNativeFocus || [self.host browserRemoteInputControllerTabOverviewVisible]) return;
    self.contextTriggered = YES;
    self.awaitingSecondSelectPress = NO;
    [self.host browserRemoteInputControllerHandleContextPress];
}

- (void)cancelHover {
    [self.host browserRemoteInputControllerCancelHover];
    [self.hoverTimer invalidate];
    self.hoverTimer = nil;
    self.hoverToken = nil;
    self.hoverPending = NO;
}

// Never pump the main run loop from a touch or key repeat. While WebKit is busy
// keep only the latest position, and defer hit testing until edge scrolling stops.
- (void)performHover {
    self.hoverTimer = nil;
    if (self.hoverToken || !self.hoverPending) return;
    self.hoverPending = NO;
    if (!self.videoCursor && (self.cursorView.hidden || self.hasNativeFocus)) return;
    if (self.videoCursor && ![self.host browserRemoteInputControllerSupportsVideoCursor]) return;
    NSObject *token = [NSObject new];
    self.hoverToken = token;
    __weak typeof(self) weakSelf = self;
    CGPoint tip = self.videoCursor ? self.videoCursor.layer.position : self.cursorView.frame.origin;
    [self.host browserRemoteInputControllerHoverAtPoint:tip completion:^(BOOL link) {
        typeof(self) self = weakSelf;
        if (self.hoverToken != token) return;
        self.hoverToken = nil;
        if (self.hoverPending) {
            if (!self.hoverTimer) [self performHover];
        } else if (!self.cursorView.hidden && !self.hasNativeFocus) {
            self.cursorView.image = link ? BrowserPointerCursor() : BrowserDefaultCursor();
        }
    }];
}

- (void)scheduleHoverWhileScrolling:(BOOL)scrolling {
    self.hoverPending = YES;
    if (scrolling) self.cursorView.image = BrowserDefaultCursor();
    if (self.hoverTimer) {
        if (scrolling) self.hoverTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:0.12];
        return;
    }
    __weak typeof(self) weakSelf = self;
    self.hoverTimer = [NSTimer scheduledTimerWithTimeInterval:scrolling ? 0.12 : 1.0 / 30
                                                     repeats:NO block:^(__unused NSTimer *timer) {
        [weakSelf performHover];
    }];
}

- (void)moveCursorByX:(CGFloat)dx y:(CGFloat)dy {
    if (!isfinite(dx) || !isfinite(dy) || (dx == 0 && dy == 0)) return;
    UIImageView *video = self.videoCursor;
    CGSize size = self.rootView.bounds.size;
    if (video) {
        CGPoint tip = video.layer.position;
        tip.x = MIN(MAX(tip.x + dx, 0), size.width - 1);
        tip.y = MIN(MAX(tip.y + dy, 0), size.height - 1);
        // Mirror the arrow around its tip instead of clipping it at the controls.
        video.transform = CGAffineTransformMakeScale(tip.x + video.bounds.size.width > size.width ? -1 : 1,
                                                    tip.y + video.bounds.size.height > size.height ? -1 : 1);
        video.layer.position = tip;
        [self scheduleHoverWhileScrolling:NO];
        return;
    }
    [self.host browserRemoteInputControllerWillMove];
    CGRect frame = self.cursorView.frame;
    CGFloat x = frame.origin.x + dx, y = frame.origin.y + dy;
    frame.origin.x = MIN(MAX(x, 0), size.width - 8);
    frame.origin.y = MIN(MAX(y, 0), size.height - 8);
    self.cursorView.frame = frame;
    CGPoint overflow = CGPointMake(x - frame.origin.x, y - frame.origin.y);
    [self applyManualScrollDelta:overflow];
    [self scheduleHoverWhileScrolling:!CGPointEqualToPoint(overflow, CGPointZero)];
}

- (void)stepArrow {
    if ([self.host browserRemoteInputControllerVideoActive]) {
        [self.host browserRemoteInputControllerHandleVideoPress:self.heldArrow];
        return;
    }
    if (self.hasNativeFocus || [self.host browserRemoteInputControllerTabOverviewVisible]) {
        [self cancelHeldPress];
        return;
    }
    CGFloat distance = self.cursorModeEnabled ? MIN(16 + self.arrowSteps * 2, 52) : 90;
    self.arrowSteps++;
    CGFloat dx = self.heldArrow == UIPressTypeLeftArrow ? -distance : self.heldArrow == UIPressTypeRightArrow ? distance : 0;
    CGFloat dy = self.heldArrow == UIPressTypeUpArrow ? -distance : self.heldArrow == UIPressTypeDownArrow ? distance : 0;
    if (!self.cursorModeEnabled) {
        [self.host browserRemoteInputControllerWillMove];
        [self applyManualScrollDelta:CGPointMake(dx, dy)];
        return;
    }
    [self moveCursorByX:dx y:dy];
}

- (void)handlePressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    UIPress *press = presses.anyObject;
    if (!press || [self.host browserRemoteInputControllerPresentedViewController]) return;
    if (press.type == UIPressTypeMenu) self.menuBegan = CACurrentMediaTime();
    if (self.hasNativeFocus && ![self.host browserRemoteInputControllerVideoActive]) return;
    BOOL horizontal = press.type == UIPressTypeLeftArrow || press.type == UIPressTypeRightArrow;
    BOOL video = [self.host browserRemoteInputControllerVideoActive];
    if (horizontal || press.type == UIPressTypeUpArrow || press.type == UIPressTypeDownArrow) {
        [self cancelHeldPress];
        [self stopManualScrollInertia];
        self.heldArrow = press.type;
        self.canRetryAtEnd = !video && press.type == UIPressTypeDownArrow;
        self.arrowSteps = 0;
        if (video && !horizontal) {
            [self stepArrow];
            return;
        }
        // Video controls can still run synchronous JavaScript. A key-up during
        // that evaluation must cancel the pending repeat too.
        __weak typeof(self) weakSelf = self;
        NSTimer *repeat = [NSTimer timerWithTimeInterval:video ? 0.32 : 0.055 repeats:YES block:^(__unused NSTimer *timer) {
            [weakSelf stepArrow];
        }];
        self.arrowTimer = repeat;
        [self stepArrow];
        if (self.arrowTimer != repeat) return;
        repeat.fireDate = [NSDate dateWithTimeIntervalSinceNow:0.35];
        [[NSRunLoop mainRunLoop] addTimer:repeat forMode:NSDefaultRunLoopMode];
    }
}

- (BOOL)handlePressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    UIPress *press = presses.anyObject;
    if (!press) return NO;
    [self cancelHeldPress];
    if ([self.host browserRemoteInputControllerTabOverviewVisible]) {
        if (press.type == UIPressTypeMenu || press.type == UIPressTypePlayPause) {
            [self.host browserRemoteInputControllerDismissTabOverview];
            return YES;
        }
        return NO;
    }
    if ([self.host browserRemoteInputControllerPresentedViewController]) return NO;
    [self resetVideoCursorTimeout];
    if (press.type == UIPressTypeMenu) {
        if (self.menuBegan > 0 && CACurrentMediaTime() - self.menuBegan >= 0.55)
            [self.host browserRemoteInputControllerHandleLongMenuPress];
        else
            [self.host browserRemoteInputControllerHandleMenuPress];
        self.menuBegan = 0;
        return YES;
    }
    if (press.type == UIPressTypePlayPause) {
        [self.host browserRemoteInputControllerHandlePlayPausePress];
        return YES;
    }
    if ([self.host browserRemoteInputControllerVideoActive]) {
        // A toolbar button can enter video mode during this very Select.
        if (press.type == UIPressTypeSelect && self.videoOwnsSelect) {
            self.videoOwnsSelect = NO;
            NSValue *point = self.videoSelectPoint;
            self.videoSelectPoint = nil;
            if (point) {
                if (self.videoCursor && [self.host browserRemoteInputControllerSupportsVideoCursor]) {
                    [self.host browserRemoteInputControllerSelectVideoAtPoint:point.CGPointValue];
                }
            } else {
                [self.host browserRemoteInputControllerHandleVideoPress:press.type];
            }
        }
        return YES;
    }
    if (self.hasNativeFocus) return NO;
    if (press.type == UIPressTypeSelect) return YES;
    return press.type == UIPressTypeUpArrow || press.type == UIPressTypeDownArrow ||
           press.type == UIPressTypeLeftArrow || press.type == UIPressTypeRightArrow;
}

- (BOOL)handleTouchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if ([self.host browserRemoteInputControllerSupportsVideoCursor]) {
        self.lastTouchLocation = [touches.anyObject locationInView:self.rootView];
        return YES;
    }
    if (self.hasNativeFocus) {
        return NO;
    }
    if ([self.host browserRemoteInputControllerTabOverviewVisible]) {
        return NO;
    }
    if (!self.cursorModeEnabled) {
        return NO;
    }
    self.canRetryAtEnd = YES;
    self.lastTouchLocation = CGPointMake(-1, -1);
    return YES;
}

- (BOOL)handleTouchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if ([self.host browserRemoteInputControllerSupportsVideoCursor]) {
        CGPoint location = [touches.anyObject locationInView:self.rootView];
        CGPoint previous = self.lastTouchLocation;
        if (CGPointEqualToPoint(previous, CGPointMake(-1, -1))) {
            self.lastTouchLocation = location;
            return YES;
        }
        CGFloat dx = location.x - previous.x, dy = location.y - previous.y;
        // Ignore the small amount of motion that often accompanies a click.
        if (self.videoOwnsSelect || (!self.videoCursor && hypot(dx, dy) < 8)) return YES;
        self.lastTouchLocation = location;
        [self showVideoCursor];
        [self moveCursorByX:dx y:dy];
        return YES;
    }
    if (self.hasNativeFocus) {
        return NO;
    }
    if ([self.host browserRemoteInputControllerTabOverviewVisible]) {
        return NO;
    }
    if (!self.cursorModeEnabled) {
        return NO;
    }

    for (UITouch *touch in touches) {
        CGPoint location = [touch locationInView:self.rootView];

        if (self.lastTouchLocation.x == -1 && self.lastTouchLocation.y == -1) {
            self.lastTouchLocation = location;
            [self scheduleHoverWhileScrolling:NO];
        } else {
            CGFloat xDiff = location.x - self.lastTouchLocation.x;
            CGFloat yDiff = location.y - self.lastTouchLocation.y;
            [self moveCursorByX:xDiff y:yDiff];
            self.lastTouchLocation = location;
        }

        break;
    }

    return YES;
}

- (void)handleTouchesEnded {
    self.canRetryAtEnd = NO;
    self.lastTouchLocation = CGPointMake(-1, -1);
}

@end
