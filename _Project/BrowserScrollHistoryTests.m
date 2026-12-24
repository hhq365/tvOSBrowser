#import <XCTest/XCTest.h>
#import "Browser/BrowserWebView.h"
#import "Browser/BrowserYouTubePlayer.h"

@protocol BrowserHistoryFixtureLoader
- (id)loadHTMLString:(NSString *)html baseURL:(NSURL *)url;
@end

@interface BrowserWebView (HistoryProcessLossTest)
- (void)webViewWebContentProcessDidTerminate:(id)webView;
- (void)webView:(id)webView didStartProvisionalNavigation:(id)navigation;
- (void)webView:(id)webView decidePolicyForNavigationAction:(id)action decisionHandler:(void (^)(NSInteger))handler;
@end

@interface BrowserListNavigationAction : NSObject
@property (nonatomic) NSURLRequest *request;
@property (nonatomic) NSInteger navigationType;
@end

@implementation BrowserListNavigationAction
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

- (void)testBackAfterSameDocumentNavigationRestoresListAndCursor {
    BrowserWebView *page = [self newPage];
    self.loaded = [self expectationWithDescription:@"List with client-side navigation"];
    [page loadRequest:[self requestForPage:@"List"]];
    [self waitForPage:page offset:0];
    UIView *cursor = [[UIView alloc] initWithFrame:CGRectMake(440, 310, 64, 64)];
    page.scrollHistory.cursorView = cursor;
    page.scrollView.contentOffset = CGPointMake(0, 2540);
    [page.scrollHistory recordSelection:nil cardTop:nil];
    [page stringByEvaluatingJavaScriptFromString:
        @"location.hash='watch';addEventListener('popstate',()=>scrollTo(0,0))"];
    NSPredicate *watch = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return page.canGoBack;
    }];
    [self expectationForPredicate:watch evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    cursor.frame = CGRectMake(95, 105, 64, 64);
    page.scrollView.contentOffset = CGPointZero;
    [page goBack];
    NSPredicate *restored = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return page.canGoForward && fabs(page.scrollView.contentOffset.y - 2540) < 1 &&
               CGPointEqualToPoint(cursor.frame.origin, CGPointMake(440, 310));
    }];
    [self expectationForPredicate:restored evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
}

- (void)checkHomeReturnWithColumns:(NSInteger)columns {
    NSInteger previous = BrowserYouTubeColumnCount();
    [self addTeardownBlock:^{ BrowserSetYouTubeColumnCount(previous); }];
    BrowserSetYouTubeColumnCount(columns);
    BrowserWebView *page = [self newPage];
    self.loaded = [self expectationWithDescription:@"YouTube home grid"];
    id<BrowserHistoryFixtureLoader> runtime = [page valueForKey:@"runtimeWebView"];
    [runtime loadHTMLString:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<style>body{margin:0 0 0 160px}nav{position:fixed;inset:0 auto 0 0;width:160px}"
         "header{position:fixed;inset:0 0 auto;height:80px;z-index:1}"
         "#contents{display:flex;flex-wrap:wrap}section{width:100%}"
         "ytd-rich-item-renderer{display:block;width:25%;height:240px}#video{display:block;height:190px}</style>"
         "<nav>Home</nav><header>Categories</header>"
         "<ytd-browse page-subtype='home'><ytd-rich-grid-renderer><div id='contents'></div></ytd-rich-grid-renderer></ytd-browse>"
         "<script>history.scrollRestoration='manual';"
         "const grid=document.getElementById('contents'),url='/watch?v=d1cjv4So_Ys';"
         "const card='<ytd-rich-item-renderer></ytd-rich-item-renderer>';"
         "function populate(withShelf){"
            "grid.innerHTML=card.repeat(132);"
            "grid.children[73].innerHTML='<a id=video href='+url+'>Video</a>';"
            "if(!withShelf)return;"
            "grid.children[4].insertAdjacentHTML('beforebegin','<section style=\"height:120px\"></section>');"
            // Appending more recommendations below the restored row must not
            // undo the correction for the new shelf above it.
            "addEventListener('scroll',function onRow(){"
                "if(!atCursor())return;"
                "removeEventListener('scroll',onRow);"
                "addEventListener('scroll',()=>{if(!atCursor())jumped=true});"
                "grid.insertAdjacentHTML('beforeend',card.repeat(12));"
                "setTimeout(()=>appended=true,700);"
            "});"
         "}"
         "let jumped=false,appended=false;"
         "populate(false);"
         "function rowSize(){return [...grid.children].filter(c=>c.offsetTop===grid.firstChild.offsetTop).length}"
         "let cursorX;"
         "function atCursor(){const a=document.getElementById('video');"
            "return a && document.elementFromPoint(cursorX,100)===a && a.parentElement.getBoundingClientRect().top===-20}"
         "function restoreGrid(){"
            "grid.innerHTML=card.repeat(60);scrollTo(0,0);"
            // A link to the same video outside the grid is not the saved card.
            "document.body.insertAdjacentHTML('beforeend','<a style=\"position:fixed;top:0\" href='+url+'>Player</a>');"
            "addEventListener('scroll',function more(){"
                "if(scrollY+innerHeight<document.documentElement.scrollHeight-1)return;"
                "removeEventListener('scroll',more);setTimeout(()=>populate(true),250);"
            "});"
         "}</script>"
        baseURL:[NSURL URLWithString:@"https://www.youtube.com/"]];
    [self waitForPage:page offset:0];
    // Auto must respect the site's default, four columns in this fixture.
    NSInteger expected = columns ?: 4;
    XCTAssertEqual([[page stringByEvaluatingJavaScriptFromString:@"rowSize()"] integerValue], expected);
    [page stringByEvaluatingJavaScriptFromString:
        @"const rect=document.getElementById('video').getBoundingClientRect();cursorX=rect.left+rect.width/2"];
    // loadHTMLString does not create a back/forward list entry.
    id list = [NSObject new], watch = [NSObject new];
    [page.scrollHistory didNavigateToItem:list];
    // Keep the same thumbnail partly behind the fixed header at every width.
    CGFloat originalY = (73 / expected) * 240 + 20;
    page.scrollView.contentOffset = CGPointMake(0, originalY);
    NSPredicate *selected = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"atCursor()"] boolValue];
    }];
    [self expectationForPredicate:selected evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    [page.scrollHistory recordSelection:[NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"]
                               cardTop:@(-20.0 / 1280)];
    [page.scrollHistory didNavigateToItem:watch];
    page.scrollView.contentOffset = CGPointZero;
    [page stringByEvaluatingJavaScriptFromString:@"restoreGrid()"];
    [page.scrollHistory didNavigateToItem:list];
    NSPredicate *returned = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"appended && atCursor()"] boolValue];
    }];
    [self expectationForPredicate:returned evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"jumped"], @"0");
    XCTAssertEqual([[page stringByEvaluatingJavaScriptFromString:@"rowSize()"] integerValue], expected);
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, originalY + 120, 1);
}

- (void)testHomeReturnAutoColumns { [self checkHomeReturnWithColumns:0]; }
- (void)testHomeReturnTwoColumns { [self checkHomeReturnWithColumns:2]; }
- (void)testHomeReturnThreeColumns { [self checkHomeReturnWithColumns:3]; }
- (void)testHomeReturnFourColumns { [self checkHomeReturnWithColumns:4]; }
- (void)testHomeReturnFiveColumns { [self checkHomeReturnWithColumns:5]; }
- (void)testHomeReturnSixColumns { [self checkHomeReturnWithColumns:6]; }

- (void)testListReloadDuringBackRestartsRestorationForTheSameEntry {
    BrowserWebView *page = [self listFixture];
    BrowserScrollHistory *history = page.scrollHistory;
    id list = [NSObject new], watch = [NSObject new];
    [history didNavigateToItem:list];
    page.scrollView.contentOffset = CGPointMake(0, 1500);
    [history recordSelection:[NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"]
                     cardTop:@(300.0 / 1280)];
    [history didNavigateToItem:watch];
    page.scrollView.contentOffset = CGPointZero;
    [history didNavigateToItem:list];
    // A popstate handler reloads the list before the first lookup completes.
    [history navigationStarted];
    [history didNavigateToItem:list];
    NSPredicate *restored = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return fabs(page.scrollView.contentOffset.y - 1500) < 1;
    }];
    [self expectationForPredicate:restored evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (BrowserWebView *)visibleListAtOffset:(CGFloat)offset {
    BrowserWebView *page = [self listFixture];
    UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
    page.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [scene.keyWindow addSubview:page];
    [page layoutIfNeeded];
    [self addTeardownBlock:^{ [page removeFromSuperview]; }];
    page.scrollView.contentOffset = CGPointMake(0, offset);
    // A last displayed frame only exists after UIKit presents the view.
    [page stringByEvaluatingJavaScriptFromString:
        @"requestAnimationFrame(()=>requestAnimationFrame(()=>window.painted=true))"];
    NSPredicate *painted = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"window.painted"] boolValue];
    }];
    [self expectationForPredicate:painted evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    return page;
}

- (void)testProcessLossRestoresLastOffsetAsNewBatchesArrive {
    BrowserWebView *page = [self visibleListAtOffset:2500];
    NSURL *url = page.pageURL;
    id<BrowserHistoryFixtureLoader> runtime = [page valueForKey:@"runtimeWebView"];
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);
    // WebKit clears the offset and layout before delivering termination.
    page.scrollView.contentOffset = CGPointZero;
    page.scrollView.contentSize = page.bounds.size;
    [page webViewWebContentProcessDidTerminate:runtime];
    XCTAssertNil(page.pageURL);
    XCTAssertTrue(page.waitingForListRecovery);
    [page webView:runtime didStartProvisionalNavigation:nil];
    XCTAssertTrue(page.waitingForListRecovery);
    XCTAssertTrue(page.scrollHistory.showingListSnapshot);
    XCTAssertFalse(page.subviews.lastObject.userInteractionEnabled);
    self.loaded = [self expectationWithDescription:@"Replacement document"];
    [runtime loadHTMLString:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<style>body{height:1700px;margin:0;background:white}</style><body><script>"
         "addEventListener('scroll',()=>{if(scrollY+innerHeight>=1699)window.requestedMore=true})"
         "</script>" baseURL:url];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    NSPredicate *firstBatch = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"window.requestedMore"] boolValue];
    }];
    [self expectationForPredicate:firstBatch evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:2 handler:nil];
    XCTAssertFalse(page.waitingForListRecovery);
    XCTAssertTrue(page.scrollHistory.showingListSnapshot);
    [page stringByEvaluatingJavaScriptFromString:
        @"document.body.style.height='5000px';"
         "document.body.innerHTML='<ytd-video-renderer style=\"position:absolute;top:2700px\">Video</ytd-video-renderer>'"];
    NSPredicate *revealed = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return !page.scrollHistory.showingListSnapshot && fabs(page.scrollView.contentOffset.y - 2500) < 1;
    }];
    [self expectationForPredicate:revealed evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
}

- (void)testListSnapshotWaitsForVisibleContentAtTheRestoredOffset {
    BrowserWebView *page = [self visibleListAtOffset:2500];
    BrowserScrollHistory *history = page.scrollHistory;
    BrowserListNavigationAction *action = [BrowserListNavigationAction new];
    action.request = [NSURLRequest requestWithURL:page.pageURL];
    [page webView:page decidePolicyForNavigationAction:action decisionHandler:nil];
    XCTAssertFalse(history.showingListSnapshot);
    action.navigationType = 3; // WKNavigationTypeReload
    [page webView:page decidePolicyForNavigationAction:action decisionHandler:nil];
    XCTAssertTrue(history.showingListSnapshot);
    [history navigationStarted];
    page.scrollView.contentOffset = CGPointZero;
    [history didNavigateToItem:[NSObject new]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 2500, 1);
    // The document is tall enough, but its only card is above the viewport.
    NSPredicate *revealed = [NSPredicate predicateWithFormat:@"showingListSnapshot == NO"];
    [self expectationForPredicate:revealed evaluatedWithObject:history handler:nil].inverted = YES;
    [self waitForExpectationsWithTimeout:1.2 handler:nil];
    XCTAssertTrue(history.showingListSnapshot);
    [page stringByEvaluatingJavaScriptFromString:@"document.querySelector('ytd-video-renderer').style.top='2700px'"];
    [self expectationForPredicate:revealed evaluatedWithObject:history handler:nil];
    [self waitForExpectationsWithTimeout:1.5 handler:nil];
}

- (void)testListSnapshotDismissalAndSlowRecovery {
    BrowserWebView *page = [self visibleListAtOffset:2100];
    BrowserScrollHistory *history = page.scrollHistory;
    [history preserveListPositionForRecovery];
    XCTAssertTrue(history.showingListSnapshot);
    [history cancelRestoration];
    XCTAssertFalse(history.showingListSnapshot);
    [history preserveListPositionForRecovery];
    XCTAssertTrue(history.showingListSnapshot);
    [page stopLoading];
    XCTAssertFalse(history.showingListSnapshot);
    [history cancelRestoration];

    // Never hold a frozen frame indefinitely. The offset still survives.
    [history preserveListPositionForRecovery];
    [history navigationStarted];
    page.scrollView.contentOffset = CGPointZero;
    XCTAssertTrue(history.showingListSnapshot);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"showingListSnapshot == NO"]
             evaluatedWithObject:history handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    [history didNavigateToItem:[NSObject new]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 2100, 1);
}

- (void)testListRecoveryMatchesSameOrReplacedEntryAndAllowsUserTakeover {
    BrowserWebView *page = [self listFixture];
    BrowserScrollHistory *history = page.scrollHistory;
    id item = [NSObject new];
    [history didNavigateToItem:item];
    for (id destination in @[item, [NSObject new]]) {
        page.scrollView.contentOffset = CGPointMake(0, 2100);
        [history preserveListPositionForRecovery];
        page.scrollView.contentOffset = CGPointZero;
        [history savePosition];
        [history navigationStarted];
        [history didNavigateToItem:destination];
        XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 2100, 1);
        [history cancelRestoration];
    }
    [history preserveListPositionForRecovery];
    [history navigationStarted];
    [history cancelRestoration];
    page.scrollView.contentOffset = CGPointMake(0, 400);
    [history didNavigateToItem:[NSObject new]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 400, 1);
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
