#import <XCTest/XCTest.h>
#import "Browser/BrowserWebView.h"

@interface BrowserZoomTests : XCTestCase <BrowserWebViewDelegate>
@property (nonatomic) XCTestExpectation *loaded;
@end

@implementation BrowserZoomTests

- (void)webViewDidFinishLoad:(id)webView {
    [self.loaded fulfill];
}

- (CGFloat)effectiveZoom:(BrowserWebView *)view {
    id runtime = [view valueForKey:@"runtimeWebView"];
    if ([runtime respondsToSelector:NSSelectorFromString(@"pageZoom")]) {
        return [[runtime valueForKey:@"pageZoom"] doubleValue];
    }
    return [[view stringByEvaluatingJavaScriptFromString:@"document.documentElement.style.zoom || '1'"] doubleValue];
}

- (void)testTabZoomSurvivesLayoutAndReload {
    self.continueAfterFailure = NO;
    BrowserWebView *tab = [[BrowserWebView alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.frame = CGRectMake(0, 0, 1280, 720);
    tab.delegate = self;
    self.loaded = [self expectationWithDescription:@"Local page"];
    [tab loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"data:text/html,%3Cp%3ETest%3C/p%3E"]]];
    [self waitForExpectationsWithTimeout:10 handler:nil];
    XCTAssertEqual(tab.zoomPercent, 100);
    tab.zoomPercent = 25;
    XCTAssertEqualWithAccuracy([self effectiveZoom:tab], 0.5, 0.001);
    tab.zoomPercent = 250;
    XCTAssertEqualWithAccuracy([self effectiveZoom:tab], 2, 0.001);
    tab.zoomPercent = 125;
    tab.scalesPageToFit = YES;
    tab.frame = CGRectMake(0, 0, 960, 540);
    [tab layoutIfNeeded];
    XCTAssertEqualWithAccuracy([self effectiveZoom:tab], 1.25, 0.001);
    self.loaded = [self expectationWithDescription:@"Reload"];
    [tab reload];
    [self waitForExpectationsWithTimeout:10 handler:nil];
    XCTAssertEqualWithAccuracy([self effectiveZoom:tab], 1.25, 0.001);
    tab.scalesPageToFit = NO;
    tab.zoomPercent = 100;
    XCTAssertEqualWithAccuracy([self effectiveZoom:tab], 1, 0.001);

    BrowserWebView *player = [[BrowserWebView alloc] initForEmbeddedPlaybackWithUserAgent:@"TVBroTest"];
    player.zoomPercent = 150;
    XCTAssertEqual(player.zoomPercent, 100);
    XCTAssertEqualWithAccuracy([self effectiveZoom:player], 1, 0.001);
}

@end
