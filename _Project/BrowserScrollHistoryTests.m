#import <XCTest/XCTest.h>
#import "Browser/BrowserWebView.h"

@protocol BrowserHistoryFixtureLoader
- (id)loadHTMLString:(NSString *)html baseURL:(NSURL *)url;
@end

@interface BrowserScrollHistoryTests : XCTestCase <BrowserWebViewDelegate>
@property (nonatomic) XCTestExpectation *loaded;
@end

@implementation BrowserScrollHistoryTests

- (void)webViewDidFinishLoad:(BrowserWebView *)webView {
    [self.loaded fulfill];
}

- (BrowserWebView *)newPage {
    self.continueAfterFailure = NO;
    BrowserWebView *page = [[BrowserWebView alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    page.frame = CGRectMake(0, 0, 1280, 720);
    [page layoutIfNeeded];
    page.delegate = self;
    return page;
}

- (void)waitForPage:(BrowserWebView *)page offset:(CGFloat)y {
    [self waitForExpectationsWithTimeout:8 handler:nil];
    NSPredicate *laidOut = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return page.scrollView.contentSize.height >= 4900 && fabs(page.scrollView.contentOffset.y - y) < 1;
    }];
    [self expectationForPredicate:laidOut evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (BrowserWebView *)listFixture {
    BrowserWebView *page = [self newPage];
    self.loaded = [self expectationWithDescription:@"Offline list"];
    id<BrowserHistoryFixtureLoader> runtime = [page valueForKey:@"runtimeWebView"];
    [runtime loadHTMLString:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<style>body{height:5000px;margin:0} ytd-video-renderer{display:block;position:absolute;top:1800px;width:500px;height:200px}</style>"
         "<ytd-video-renderer><a href='/watch?v=d1cjv4So_Ys'>Video</a></ytd-video-renderer>"
         "<script>history.scrollRestoration='manual'</script>"
        baseURL:[NSURL URLWithString:@"https://www.youtube.com/results?search_query=list"]];
    [self waitForPage:page offset:0];
    return page;
}

- (NSURLRequest *)requestForPage:(NSString *)title {
    NSString *html = [NSString stringWithFormat:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<title>%@</title><body style='height:5000px'>"
         "<script>history.scrollRestoration='manual';addEventListener('pageshow',()=>scrollTo(0,0))</script>", title];
    NSString *content = [[html dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    NSString *url = [@"data:text/html;base64," stringByAppendingString:content];
    return [NSURLRequest requestWithURL:[NSURL URLWithString:url]];
}

- (void)testRepeatedVisitsUseEntryIdentityAndRestoreThePointer {
    BrowserWebView *page = [self newPage];
    UIView *cursor = [[UIView alloc] initWithFrame:CGRectMake(400, 350, 64, 64)];
    page.scrollHistory.cursorView = cursor;
    NSURLRequest *list = [self requestForPage:@"List"];
    self.loaded = [self expectationWithDescription:@"First visit"];
    [page loadRequest:list];
    [self waitForPage:page offset:0];
    page.scrollView.contentOffset = CGPointMake(0, 1350);
    self.loaded = [self expectationWithDescription:@"Detail"];
    [page loadRequest:[self requestForPage:@"Detail"]];
    [self waitForPage:page offset:0];
    cursor.frame = CGRectMake(105, 240, 64, 64);
    page.scrollView.contentOffset = CGPointMake(0, 2850);
    self.loaded = [self expectationWithDescription:@"Second visit"];
    [page loadRequest:list];
    [self waitForPage:page offset:0];
    page.scrollView.contentOffset = CGPointMake(0, 3200);
    self.loaded = [self expectationWithDescription:@"Back to detail"];
    [page goBack];
    [self waitForPage:page offset:2850];
    self.loaded = [self expectationWithDescription:@"Back to first visit"];
    [page goBack];
    [self waitForPage:page offset:1350];
    XCTAssertTrue(CGPointEqualToPoint(cursor.frame.origin, CGPointMake(400, 350)));
    self.loaded = [self expectationWithDescription:@"Forward to detail"];
    [page goForward];
    [self waitForPage:page offset:2850];
    XCTAssertTrue(CGPointEqualToPoint(cursor.frame.origin, CGPointMake(105, 240)));
    self.loaded = [self expectationWithDescription:@"Forward to second visit"];
    [page goForward];
    [self waitForPage:page offset:3200];
}

- (void)testReorderedVideoRetainsItsViewportPositionAcrossRapidNavigation {
    BrowserWebView *page = [self listFixture];
    BrowserScrollHistory *history = page.scrollHistory;
    id list = [NSObject new], watch = [NSObject new];
    [history didNavigateToItem:list];
    page.scrollView.contentOffset = CGPointMake(0, 1500);
    [history recordSelection:[NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"]
                     cardTop:@(300.0 / 1280)];
    [history didNavigateToItem:watch];
    page.scrollView.contentOffset = CGPointZero;
    [page stringByEvaluatingJavaScriptFromString:@"document.querySelector('ytd-video-renderer').style.top='2400px'"];
    [history didNavigateToItem:list];
    // Leave again while the first asynchronous card lookup is still in flight.
    [history savePosition];
    [history didNavigateToItem:watch];
    [history didNavigateToItem:list];
    NSPredicate *matched = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return fabs(page.scrollView.contentOffset.y - 2100) < 1;
    }];
    [self expectationForPredicate:matched evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testUserMovementCancelsOutstandingRestoration {
    BrowserWebView *page = [self listFixture];
    BrowserScrollHistory *history = page.scrollHistory;
    id list = [NSObject new], watch = [NSObject new];
    [history didNavigateToItem:list];
    page.scrollView.contentOffset = CGPointMake(0, 1500);
    [history recordSelection:[NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"]
                     cardTop:@(300.0 / 1280)];
    [history didNavigateToItem:watch];
    [history didNavigateToItem:list];
    [history cancelRestoration];
    page.scrollView.contentOffset = CGPointMake(0, 475);
    // The next JavaScript evaluation finishes after the in-flight card lookup.
    [page stringByEvaluatingJavaScriptFromString:@"document.title"];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 475, 1);
}

@end
