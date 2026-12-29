#import <XCTest/XCTest.h>
#import "Browser/BrowserRemoteInputController.h"

// Fire the inactivity timeout without sleeping or waiting for WebKit.
@interface BrowserRemoteInputController (VideoCursorTests)
@property (nonatomic, readonly) NSTimer *videoCursorTimer;
- (BOOL)applyManualScrollDelta:(CGPoint)delta;
@end

@interface BrowserRemoteEventFixture : NSObject
@property (nonatomic) CGPoint location;
@property (nonatomic) UIPressPhase phase;
@property (nonatomic) UIPressType type;
@end

@implementation BrowserRemoteEventFixture
- (CGPoint)locationInView:(UIView *)view { return self.location; }
@end

@interface BrowserVideoCursorTests : XCTestCase {
    UIView *_root;
    UIScrollView *_page;
    BrowserRemoteInputController *_input;
    BOOL _listActive;
    BOOL _supportsCursor;
    void (^_menuCheck)(BOOL);
    NSMutableArray *_actions;
}
@end

@implementation BrowserVideoCursorTests

- (void)setUp {
    [super setUp];
    _root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1920, 1080)];
    _page = [[UIScrollView alloc] initWithFrame:_root.bounds];
    _page.contentSize = CGSizeMake(3840, 2160);
    _supportsCursor = YES;
    _actions = [NSMutableArray array];
    _input = [[BrowserRemoteInputController alloc] initWithHost:(id)self rootView:_root];
    [_root addSubview:_input.cursorView];
    [_input refreshInteractionState];
}

- (void)tearDown {
    [_input hideVideoCursor];
    [super tearDown];
}

// The host starts with an active video and no other native controls in focus.
- (BOOL)browserRemoteInputControllerVideoActive { return !_listActive; }
- (BOOL)browserRemoteInputControllerSupportsVideoCursor { return !_listActive && _supportsCursor; }
- (BOOL)browserRemoteInputControllerHomeActive { return NO; }
- (BOOL)browserRemoteInputControllerTopBarFocusActive { return NO; }
- (BOOL)browserRemoteInputControllerTabOverviewVisible { return NO; }
- (UIViewController *)browserRemoteInputControllerPresentedViewController { return nil; }
- (UIScrollView *)browserRemoteInputControllerActiveScrollView { return _page; }
- (CGFloat)browserRemoteInputControllerLimitScrollY:(CGFloat)target { return target; }
- (void)browserRemoteInputControllerWillMove {}
- (BOOL)browserRemoteInputControllerReachedEndAtY:(CGFloat)y {
    if (!_listActive || y < _page.contentSize.height - _page.bounds.size.height) return NO;
    [_actions addObject:@(y)];
    return YES;
}
- (void)browserRemoteInputControllerSetWebInteractionEnabled:(BOOL)enabled {}
- (void)browserRemoteInputControllerCancelHover {}
- (void)browserRemoteInputControllerHoverAtPoint:(CGPoint)point completion:(void (^)(BOOL))completion { completion(YES); }
- (void)browserRemoteInputControllerCheckVideoMenu:(void (^)(BOOL))completion { _menuCheck = [completion copy]; }
- (void)browserRemoteInputControllerHandleVideoPress:(UIPressType)type { [_actions addObject:@(type)]; }
- (void)browserRemoteInputControllerSelectVideoAtPoint:(CGPoint)point { [_actions addObject:[NSValue valueWithCGPoint:point]]; }
- (void)browserRemoteInputControllerHandlePlayPausePress { [_actions addObject:@(UIPressTypePlayPause)]; }

- (void)swipeBy:(CGPoint)delta {
    BrowserRemoteEventFixture *touch = [BrowserRemoteEventFixture new];
    NSSet *touches = [NSSet setWithObject:touch];
    [_input handleTouchesBegan:touches withEvent:(id)touch];
    touch.location = delta;
    [_input handleTouchesMoved:touches withEvent:(id)touch];
    [_input handleTouchesEnded];
}

- (void)press:(UIPressType)type {
    BrowserRemoteEventFixture *press = [BrowserRemoteEventFixture new];
    NSSet *presses = [NSSet setWithObject:press];
    press.type = type;
    press.phase = UIPressPhaseBegan;
    if (type == UIPressTypeSelect) [_input handleGlobalSelectPress:(id)press];
    [_input handlePressesBegan:presses withEvent:(id)press];
    press.phase = UIPressPhaseEnded;
    if (type == UIPressTypeSelect) [_input handleGlobalSelectPress:(id)press];
    [_input handlePressesEnded:presses withEvent:(id)press];
}

- (void)testDownwardSwipeWaitsForListHeightToRecover {
    _page.contentSize = CGSizeMake(3840, 1080);
    _page.contentOffset = CGPointMake(100, 950);
    XCTAssertFalse([_input applyManualScrollDelta:CGPointMake(0, 90)]);
    XCTAssertEqualWithAccuracy(_page.contentOffset.y, 950, 0.1);
    // A valid horizontal move must also leave the out-of-range axis alone.
    XCTAssertTrue([_input applyManualScrollDelta:CGPointMake(40, 0)]);
    XCTAssertTrue(CGPointEqualToPoint(_page.contentOffset, CGPointMake(140, 950)));

    _page.contentSize = CGSizeMake(3840, 2160);
    XCTAssertTrue([_input applyManualScrollDelta:CGPointMake(0, 90)]);
    XCTAssertEqualWithAccuracy(_page.contentOffset.y, 1040, 0.1);
    XCTAssertTrue([_input applyManualScrollDelta:CGPointMake(0, 90)]);
    XCTAssertEqualWithAccuracy(_page.contentOffset.y, 1080, 0.1);
    XCTAssertFalse([_input applyManualScrollDelta:CGPointMake(0, 90)]);
}

- (void)testEachNewCursorSwipeCanRetryPastAShrunkenListEndWithoutJumping {
    _listActive = YES;
    [_input refreshInteractionState];
    _input.cursorView.frame = CGRectMake(960, 1072, 64, 64);
    for (NSNumber *height in @[@2159.5, @1080]) {
        NSUInteger before = _actions.count;
        _page.contentSize = CGSizeMake(3840, height.doubleValue);
        _page.contentOffset = CGPointMake(0, 1080);
        BrowserRemoteEventFixture *touch = [BrowserRemoteEventFixture new];
        NSSet *touches = [NSSet setWithObject:touch];
        [_input handleTouchesBegan:touches withEvent:(id)touch];
        for (int i = 0; i < 3; i++) {
            touch.location = CGPointMake(0, 30 * i);
            [_input handleTouchesMoved:touches withEvent:(id)touch];
        }
        [_input handleTouchesEnded];
        XCTAssertFalse([_input applyManualScrollDelta:CGPointMake(0, 50)]);
        XCTAssertEqualWithAccuracy(_page.contentOffset.y, 1080, 0.1);
        XCTAssertEqual(_actions.count, before + 1);
        XCTAssertEqualObjects(_actions.lastObject, @1080);
    }
}

- (void)testSelectOnlyTargetsVideoControlsAfterDeliberateMovement {
    CGRect pageCursor = _input.cursorView.frame;
    [self swipeBy:CGPointMake(2, 3)];
    [self press:UIPressTypeSelect];
    XCTAssertEqualObjects(_actions, @[@(UIPressTypeSelect)]);

    [self swipeBy:CGPointMake(1800, 1200)];
    UIView *pointer = _root.subviews.lastObject;
    XCTAssertFalse(pointer.hidden);
    XCTAssertTrue(CGAffineTransformIsIdentity(pointer.transform));
    XCTAssertTrue(CGPointEqualToPoint(pointer.frame.origin, CGPointMake(1912, 1072)));
    XCTAssertTrue(_input.cursorView.hidden);
    XCTAssertTrue(CGRectEqualToRect(pageCursor, _input.cursorView.frame));
    XCTAssertTrue(CGPointEqualToPoint(_page.contentOffset, CGPointZero));
    [_actions removeAllObjects];
    [self press:UIPressTypeSelect];
    [self press:UIPressTypeRightArrow];
    [self press:UIPressTypePlayPause];
    XCTAssertEqualObjects(_actions, (@[[NSValue valueWithCGPoint:pointer.frame.origin],
                                      @(UIPressTypeRightArrow), @(UIPressTypePlayPause)]));
}

- (void)testBottomControlsKeepArrowDirectionAndClickAtItsTip {
    [self swipeBy:CGPointMake(-940, 525)];
    UIView *pointer = _root.subviews.lastObject;
    XCTAssertTrue(CGAffineTransformIsIdentity(pointer.transform));
    [self press:UIPressTypeSelect];
    [self swipeBy:CGPointMake(1880, 0)];
    XCTAssertTrue(CGAffineTransformIsIdentity(pointer.transform));
    [self press:UIPressTypeSelect];
    [self swipeBy:CGPointMake(-940, -525)];
    [self press:UIPressTypeSelect];
    XCTAssertEqualObjects(_actions, (@[[NSValue valueWithCGPoint:CGPointMake(20, 1065)],
                                      [NSValue valueWithCGPoint:CGPointMake(1900, 1065)],
                                      [NSValue valueWithCGPoint:CGPointMake(960, 540)]]));
    XCTAssertTrue(CGPointEqualToPoint(_page.contentOffset, CGPointZero));
}

- (void)testMenuPinsPointerAndLateReplyCannotHideANewSwipe {
    [self swipeBy:CGPointMake(200, 0)];
    [_input.videoCursorTimer fire];
    XCTAssertNotNil(_menuCheck);
    if (!_menuCheck) return;
    _menuCheck(YES);
    XCTAssertEqual(_root.subviews.count, 2u);
    [_input.videoCursorTimer fire];
    [self swipeBy:CGPointMake(50, 0)];
    _menuCheck(NO);
    XCTAssertEqual(_root.subviews.count, 2u);
    [_input.videoCursorTimer fire];
    _menuCheck(NO);
    XCTAssertEqual(_root.subviews.count, 1u);
    [self press:UIPressTypeSelect];
    XCTAssertEqualObjects(_actions, @[@(UIPressTypeSelect)]);
}

- (void)testInterruptedSelectDoesNotClickInTheNextPlayer {
    [self swipeBy:CGPointMake(200, 0)];
    BrowserRemoteEventFixture *press = [BrowserRemoteEventFixture new];
    press.type = UIPressTypeSelect;
    press.phase = UIPressPhaseBegan;
    [_input handleGlobalSelectPress:(id)press];
    [_input hideVideoCursor];
    [self swipeBy:CGPointMake(0, 100)];
    XCTAssertEqual(_root.subviews.count, 2u);
    press.phase = UIPressPhaseEnded;
    [_input handleGlobalSelectPress:(id)press];
    [_input handlePressesEnded:[NSSet setWithObject:(id)press] withEvent:(id)press];
    XCTAssertEqual(_actions.count, 0u);
}

- (void)testOtherVideoPlayersKeepTheirPlaybackShortcut {
    _supportsCursor = NO;
    [self swipeBy:CGPointMake(100, 100)];
    XCTAssertEqual(_root.subviews.count, 1u);
    [self press:UIPressTypeSelect];
    XCTAssertEqualObjects(_actions, @[@(UIPressTypeSelect)]);
}

@end
