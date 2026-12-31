#import <XCTest/XCTest.h>
#import "Browser/BrowserRemoteInputController.h"
#import "Browser/BrowserWebView.h"
#import "Browser/BrowserYouTubePlayer.h"

@protocol BrowserHistoryFixtureLoader
- (id)loadHTMLString:(NSString *)html baseURL:(NSURL *)url;
@end

@interface BrowserWebView (HistoryProcessLossTest)
- (void)webViewWebContentProcessDidTerminate:(id)webView;
- (void)webView:(id)webView didStartProvisionalNavigation:(id)navigation;
- (void)webView:(id)webView didCommitNavigation:(id)navigation;
- (void)webView:(id)webView didFinishNavigation:(id)navigation;
- (void)webView:(id)webView didFailProvisionalNavigation:(id)navigation withError:(NSError *)error;
- (void)webView:(id)webView decidePolicyForNavigationAction:(id)action decisionHandler:(void (^)(NSInteger))handler;
@end

@interface BrowserListNavigationAction : NSObject
@property (nonatomic) NSURLRequest *request;
@property (nonatomic) NSInteger navigationType;
@end

@implementation BrowserListNavigationAction
@end

// Keep both kinds of recovery offline. Tests supply the navigation callbacks.
@interface BrowserStalledGrid : BrowserWebView
@property (nonatomic) NSUInteger requests;
@property (nonatomic) NSURLRequest *freshRequest;
@property (nonatomic) XCTestExpectation *reloadExpected;
@property (nonatomic) NSMutableArray<void (^)(id)> *pendingSamples;
@end

@implementation BrowserStalledGrid
- (void)reload {
    [self.reloadExpected fulfill];
}

- (void)loadRequest:(NSURLRequest *)request {
    self.requests++;
    self.freshRequest = request;
}

- (void)evaluateJavaScript:(NSString *)script completion:(void (^)(id))completion {
    if (self.pendingSamples && [script containsString:@"com.hhq365.tvbro.grid"] && [script containsString:@".sample()"]) {
        [self.pendingSamples addObject:[completion copy]];
        return;
    }
    [super evaluateJavaScript:script completion:completion];
}
@end

@interface BrowserRemoteInputController (GridTest)
- (BOOL)applyManualScrollDelta:(CGPoint)delta;
@end

@interface BrowserGridRemoteHost : NSObject
@property (nonatomic) BrowserWebView *page;
@end

@implementation BrowserGridRemoteHost
- (UIScrollView *)browserRemoteInputControllerActiveScrollView { return self.page.scrollView; }
- (CGFloat)browserRemoteInputControllerLimitScrollY:(CGFloat)y { return [self.page.scrollHistory limitScrollY:y]; }
- (BOOL)browserRemoteInputControllerReachedEndAtY:(CGFloat)y { return [self.page.scrollHistory reachedGridEndAtY:y]; }
- (BOOL)browserRemoteInputControllerVideoActive { return NO; }
- (BOOL)browserRemoteInputControllerTopBarFocusActive { return NO; }
- (BOOL)browserRemoteInputControllerHomeActive { return NO; }
- (BOOL)browserRemoteInputControllerTabOverviewVisible { return NO; }
- (UIViewController *)browserRemoteInputControllerPresentedViewController { return nil; }
- (void)browserRemoteInputControllerSetWebInteractionEnabled:(BOOL)enabled { self.page.userInteractionEnabled = enabled; }
- (void)browserRemoteInputControllerWillMove { [self.page.scrollHistory beginUserInteraction]; }
- (void)browserRemoteInputControllerCancelHover {}
@end

@interface BrowserGridDownPress : NSObject
@end

@implementation BrowserGridDownPress
- (UIPressType)type { return UIPressTypeDownArrow; }
@end

@interface BrowserScrollHistoryTests : XCTestCase <BrowserWebViewDelegate>
@property (nonatomic) XCTestExpectation *loaded;
@property (nonatomic) NSError *loadError;
@end

@implementation BrowserScrollHistoryTests

- (void)webView:(id)webView didFailLoadWithError:(NSError *)error {
    self.loadError = error;
}

- (void)webViewDidFinishLoad:(BrowserWebView *)webView {
    [self.loaded fulfill];
}

- (BrowserWebView *)newPage {
    return [self newPageOfClass:BrowserWebView.class];
}

- (BrowserWebView *)newPageOfClass:(Class)pageClass {
    self.continueAfterFailure = NO;
    BrowserWebView *page = [[pageClass alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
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

- (NSURLRequest *)requestForHTML:(NSString *)html {
    NSString *content = [[html dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    NSString *url = [@"data:text/html;base64," stringByAppendingString:content];
    return [NSURLRequest requestWithURL:[NSURL URLWithString:url]];
}

- (NSURLRequest *)requestForPage:(NSString *)title {
    NSString *html = [NSString stringWithFormat:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<title>%@</title><body style='height:5000px'>"
         "<script>history.scrollRestoration='manual';addEventListener('pageshow',()=>scrollTo(0,0))</script>", title];
    return [self requestForHTML:html];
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
         "function populate(){grid.innerHTML=card.repeat(132);"
            "grid.children[73].innerHTML='<a id=video href='+url+'>Video</a>'}"
         "populate();"
         "function rowSize(){return [...grid.children].filter(c=>c.offsetTop===grid.firstChild.offsetTop).length}"
         "let cursorX;"
         "function atCursor(){const a=document.getElementById('video');"
            "return a && document.elementFromPoint(cursorX,100)===a && a.parentElement.getBoundingClientRect().top===-20}"
         "</script>"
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
    // A new feed starts at the top. Do not chase an unloaded row or
    // override a later position chosen by the site, even if the card reappears.
    [page stringByEvaluatingJavaScriptFromString:@"grid.innerHTML=card.repeat(60);scrollTo(0,0)"];
    [page.scrollHistory didNavigateToItem:list];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.9]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 0, 1);
    XCTAssertEqualWithAccuracy(page.scrollHistory.sessionOffset.y, 0, 1);
    [page stringByEvaluatingJavaScriptFromString:@"populate();scrollTo(0,450)"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.9]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 450, 1);
    XCTAssertEqual([[page stringByEvaluatingJavaScriptFromString:@"rowSize()"] integerValue], expected);
}

- (void)testHomeReturnAutoColumns { [self checkHomeReturnWithColumns:0]; }
- (void)testHomeReturnTwoColumns { [self checkHomeReturnWithColumns:2]; }
- (void)testHomeReturnThreeColumns { [self checkHomeReturnWithColumns:3]; }
- (void)testHomeReturnFourColumns { [self checkHomeReturnWithColumns:4]; }
- (void)testHomeReturnFiveColumns { [self checkHomeReturnWithColumns:5]; }
- (void)testHomeReturnSixColumns { [self checkHomeReturnWithColumns:6]; }

- (UIWindow *)fixtureWindow {
    // Remote UI tests leave Browser in front of the test runner. WebKit
    // suspends rendering and intersection events for background windows.
    UIApplication *app = UIApplication.sharedApplication;
    if (app.applicationState == UIApplicationStateBackground) {
        [[[XCUIApplication alloc] initWithBundleIdentifier:NSBundle.mainBundle.bundleIdentifier] activate];
    }
    NSPredicate *active = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        UIWindowScene *scene = (UIWindowScene *)app.connectedScenes.anyObject;
        return app.applicationState == UIApplicationStateActive && scene.keyWindow != nil;
    }];
    [self expectationForPredicate:active evaluatedWithObject:app handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    return ((UIWindowScene *)app.connectedScenes.anyObject).keyWindow;
}

- (void)testManualReloadReturnsToTopWithoutReplacingBackAndForwardPositions {
    BrowserWebView *page = [self newPage];
    page.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.fixtureWindow addSubview:page];
    [self addTeardownBlock:^{ [page removeFromSuperview]; }];
    self.loaded = [self expectationWithDescription:@"Previous entry"];
    [page loadRequest:[self requestForPage:@"Previous"]];
    [self waitForPage:page offset:0];
    page.scrollView.contentOffset = CGPointMake(0, 950);

    // Leave WebKit's own scroll restoration enabled for this entry.
    self.loaded = [self expectationWithDescription:@"Long page"];
    [page loadRequest:[self requestForHTML:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<body style='height:5000px;margin:0'>"]];
    [self waitForPage:page offset:0];
    page.scrollView.contentOffset = CGPointMake(0, 1800);
    NSString *entries = [page stringByEvaluatingJavaScriptFromString:@"history.length"];
    self.loaded = [self expectationWithDescription:@"Manual reload"];
    [page reloadFromTop];
    [self waitForExpectationsWithTimeout:8 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"history.length"], entries);

    // The site writes its old position after load. Wait for that write and
    // the correction, so an initial zero before layout cannot pass the test.
    [page stringByEvaluatingJavaScriptFromString:@"setTimeout(()=>{scrollTo(0,1800);window.lateY=scrollY},0)"];
    NSPredicate *atTop = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"window.lateY===1800 && scrollY===0"] boolValue] &&
            fabs(page.scrollView.contentOffset.y) < 1;
    }];
    [self expectationForPredicate:atTop evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertEqualWithAccuracy(page.scrollHistory.sessionOffset.y, 0, 1);

    XCTAssertTrue([page.scrollHistory beginUserInteraction]);
    page.scrollView.contentOffset = CGPointMake(0, 630);
    self.loaded = [self expectationWithDescription:@"Back to previous entry"];
    [page goBack];
    [self waitForPage:page offset:950];
    self.loaded = [self expectationWithDescription:@"Forward to new position on refreshed page"];
    [page goForward];
    [self waitForPage:page offset:630];
}

- (BrowserWebView *)feedForManualRefresh:(NSString *)url markup:(NSString *)markup {
    BrowserWebView *page = [self newPage];
    page.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.fixtureWindow addSubview:page];
    [self addTeardownBlock:^{ [page removeFromSuperview]; }];
    self.loaded = [self expectationWithDescription:@"Home feed"];
    id<BrowserHistoryFixtureLoader> runtime = [page valueForKey:@"runtimeWebView"];
    NSString *html = [@"<!doctype html><meta name=viewport content='width=device-width,initial-scale=1'>"
                       "<body style='height:5000px;margin:0'>" stringByAppendingString:markup];
    [runtime loadHTMLString:html baseURL:[NSURL URLWithString:url]];
    [self waitForPage:page offset:0];
    [page stringByEvaluatingJavaScriptFromString:@"scrollTo(0,1200)"];
    return page;
}

- (void)testYouTubeManualRefreshUsesTheHomeFeedOnly {
    BrowserWebView *page = [self feedForManualRefresh:@"https://www.youtube.com/" markup:
        @"<ytd-masthead><a id=logo href='/'>Home</a></ytd-masthead>"
         "<ytd-browse page-subtype=home><ytd-rich-grid-renderer><div id=contents></div></ytd-rich-grid-renderer></ytd-browse>"
         "<script>let clicks=0;document.querySelector('#logo').onclick=e=>{e.preventDefault();clicks++;scrollTo(0,0)}</script>"];
    [page reloadFromTop];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[clicks,scrollY].join()"], @"1,0");
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);
    // A topic is reapplied without following the logo back to the default feed.
    [page stringByEvaluatingJavaScriptFromString:
        @"const bar=document.createElement('ytd-feed-filter-chip-bar-renderer');"
         "bar.innerHTML='<yt-chip-cloud-chip-renderer><button>All</button></yt-chip-cloud-chip-renderer>"
                         "<yt-chip-cloud-chip-renderer selected><button>Recent</button></yt-chip-cloud-chip-renderer>';"
         "document.body.prepend(bar);let topics=[];bar.onclick=e=>topics.push(e.target.textContent)"];
    [page reloadFromTop];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"topics.join()"], @"All,Recent");
    // A retained home grid must not navigate a channel page back to Home.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/@example/videos');window[Symbol.for('com.hhq365.tvbro.refresh')]()"], @"0");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"clicks"], @"1");
}

- (void)testBilibiliManualRefreshWaitsForTheNewRecommendations {
    BrowserWebView *page = [self feedForManualRefresh:@"https://www.bilibili.com/" markup:
        @"<div class=recommended-container_floor-aside><div class=feed-roll-btn>"
         "<button class=roll-btn>Swap</button></div><div class=feed-card>"
         "<h3 class=bili-video-card__info--tit><a href='/video/first'>First</a></h3></div></div>"
         "<script>let swaps=0;document.querySelector('button').onclick=()=>swaps++</script>"];
    [page reloadFromTop];
    [page reloadFromTop];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[swaps,scrollY].join()"], @"1,1200");
    [page stringByEvaluatingJavaScriptFromString:@"document.querySelector('a').href='/video/next'"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[swaps,scrollY].join()"], @"1,0");
    // Scrolling again while the swap is in flight takes priority.
    [page reloadFromTop];
    [page stringByEvaluatingJavaScriptFromString:@"scrollTo(0,500);document.querySelector('a').href='/video/third'"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[swaps,scrollY].join()"], @"2,500");
}

- (BrowserWebView *)gridWithPendingBatch {
    return [self gridWithPendingBatchInPage:[self newPage]];
}

- (BrowserWebView *)gridWithPendingBatchInPage:(BrowserWebView *)page {
    NSInteger previous = BrowserYouTubeColumnCount();
    [self addTeardownBlock:^{ BrowserSetYouTubeColumnCount(previous); }];
    BrowserSetYouTubeColumnCount(3);
    page.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.fixtureWindow addSubview:page];
    [page layoutIfNeeded];
    [self addTeardownBlock:^{ [page removeFromSuperview]; }];
    self.loaded = [self expectationWithDescription:@"YouTube grid awaiting the next batch"];
    id<BrowserHistoryFixtureLoader> runtime = [page valueForKey:@"runtimeWebView"];
    [runtime loadHTMLString:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<meta http-equiv='Content-Security-Policy' content=\"img-src data:\">"
         "<style>body{margin:0}#contents{display:flex;flex-wrap:wrap}"
         "ytd-rich-item-renderer{height:240px;width:25%}#loading{height:1800px;width:100%}"
         "ytd-continuation-item-renderer{height:12px;width:100%}</style>"
         "<ytd-browse page-subtype=home><ytd-rich-grid-renderer><div id=contents></div></ytd-rich-grid-renderer></ytd-browse>"
         "<script>const grid=document.querySelector('#contents'),empty='<ytd-rich-item-renderer></ytd-rich-item-renderer>',"
         "card='<ytd-rich-item-renderer><a href=/watch?v=d1cjv4So_Ys>Video</a></ytd-rich-item-renderer>';"
         "grid.innerHTML=card.repeat(12)+'<div id=loading><div class=ytdGhostGridRendererGhostCard></div></div>'"
         "+'<ytd-continuation-item-renderer></ytd-continuation-item-renderer>';"
         "let requested=false;new IntersectionObserver(([e])=>{if(e.isIntersecting)requested=true}).observe(grid.lastChild);"
         "</script>" baseURL:[NSURL URLWithString:@"https://www.youtube.com/"]];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    return page;
}

- (void)testPartialLastRowTriggersTheNextBatchAsSoonAsItAppears {
    BrowserWebView *page = [self gridWithPendingBatch];
    [page stringByEvaluatingJavaScriptFromString:
        @"grid.style.paddingTop='40px';grid.children[11].remove();"
         "const marker=grid.lastElementChild,height=grid.offsetHeight;"
         "marker.data={trigger:'CONTINUATION_TRIGGER_ON_ITEM_SHOWN',"
             "continuationEndpoint:{continuationCommand:{token:'next'}}};"
         "grid.append(document.createElement('style'))"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"requested"], @"0");
    // Reveal just four pixels of row four, then leave the remote alone.
    [page stringByEvaluatingJavaScriptFromString:@"scrollTo(0,44)"];
    NSPredicate *visible = [NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"requested"] boolValue];
    }];
    [self expectationForPredicate:visible evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"scrollY===44 && grid.offsetHeight===height && "
         "document.elementFromPoint(100,718).closest('ytd-rich-item-renderer')===grid.children[9]"], @"1");
    // Never advance across empty rows still being filled by the current batch.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"grid.children[11].insertAdjacentHTML('beforebegin',empty.repeat(18));"
         "window[Symbol.for('com.hhq365.tvbro.grid')].sample();"
         "marker.getBoundingClientRect().top>innerHeight*2"], @"1");
}

- (void)testDownAtAFullLastRowRechecksAMissedIntersectionWithoutScrolling {
    BrowserWebView *page = [self gridWithPendingBatch];
    [page stringByEvaluatingJavaScriptFromString:
        @"const marker=grid.lastElementChild;let shown=0;"
         "marker.data={trigger:'CONTINUATION_TRIGGER_ON_ITEM_SHOWN',"
             "continuationEndpoint:{continuationCommand:{token:'next'}}};"
         "new IntersectionObserver(entries=>{for(const e of entries)if(e.isIntersecting)shown++}).observe(marker);"
         "scrollTo(0,document.scrollingElement.scrollHeight)"];
    NSPredicate *first = [NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"shown===1"] boolValue];
    }];
    [self expectationForPredicate:first evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    CGFloat bottom = page.scrollView.contentOffset.y;
    XCTAssertGreaterThan(bottom, 240);
    XCTAssertTrue([page.scrollHistory reachedGridEndAtY:bottom]);
    NSPredicate *again = [NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"shown===2"] boolValue];
    }];
    [self expectationForPredicate:again evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, bottom, 1);
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);

    // Appending while stationary should unlock the very next short swipe.
    [page stringByEvaluatingJavaScriptFromString:
        @"document.getElementById('loading').insertAdjacentHTML('beforebegin',card.repeat(12))"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, bottom, 1);
    XCTAssertEqualWithAccuracy([page.scrollHistory limitScrollY:bottom+90], bottom+90, 1);
}

- (void)testGridRechecksAnUnchangedRowWhenItsLastLinkArrives {
    BrowserWebView *page = [self gridWithPendingBatch];
    [page stringByEvaluatingJavaScriptFromString:
        @"const marker=grid.lastElementChild,link=grid.children[11].firstElementChild;"
         "marker.data={trigger:'CONTINUATION_TRIGGER_ON_ITEM_SHOWN',"
             "continuationEndpoint:{continuationCommand:{token:'next'}}};"
         "link.removeAttribute('href');window[Symbol.for('com.hhq365.tvbro.grid')].sample();"
         "scrollTo(0,10)"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"requested"], @"0");
    [page stringByEvaluatingJavaScriptFromString:@"link.href='/watch?v=d1cjv4So_Ys'"];
    NSPredicate *ready = [NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"requested && scrollY===10"] boolValue];
    }];
    [self expectationForPredicate:ready evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

// Install the bundled script over an offline transport. Construct a Request
// on every send so a second attempt cannot reuse an already consumed body.
- (void)startGridRequests:(NSString *)commands inPage:(BrowserWebView *)page {
    NSURL *url = [[NSBundle bundleForClass:BrowserWebView.class] URLForResource:@"BrowserYouTubeGrid" withExtension:@"js"];
    NSString *source = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    XCTAssertNotNil(source);
    NSString *script = [NSString stringWithFormat:
        @"window.gridResult=null;(async()=>{"
         "const endpoint='/youtubei/v1/browse?prettyPrint=false',marker=grid.lastElementChild,requests=[];"
         "marker.data={continuationEndpoint:{continuationCommand:{token:'next'}}};"
         "const body=JSON.stringify({context:{client:{clientName:'WEB'}},continuation:'next'});"
         "const post={method:'POST',headers:{'Content-Type':'application/json'},body};"
         "let reply=async()=>new Response(null,{status:503});"
         "window.fetch=(input,init)=>{const req=new Request(input,init);requests.push(req);return reply(req)};"
         "%@\n"
         "const api=window[Symbol.for('com.hhq365.tvbro.grid')];api.configure(true,3);"
         "marker.scrollIntoView({block:'end'});api.sample();"
         "const paused=()=>marker.hasAttribute('data-tvbro-paused');"
         "const until=async fn=>{for(let i=0;i<150;i++){if(fn())return;"
            "await new Promise(r=>setTimeout(r,20))}throw Error('Timed out: '+fn)};"
         "%@})().then(x=>window.gridResult=String(x),e=>window.gridResult=String(e));true", source, commands];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:script], @"1");
}

- (NSString *)runGridRequests:(NSString *)commands inPage:(BrowserWebView *)page {
    [self startGridRequests:commands inPage:page];
    NSPredicate *finished = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"window.gridResult!==null"] isEqual:@"1"];
    }];
    [self expectationForPredicate:finished evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:6 handler:nil];
    return [page stringByEvaluatingJavaScriptFromString:@"window.gridResult"];
}

- (void)testGridLeavesUnrelatedRequestsAndRateLimitsAlone {
    BrowserWebView *page = [self gridWithPendingBatch];
    NSString *result = [self runGridRequests:
        @"const statuses=[];"
         "statuses.push((await fetch(endpoint,{...post,body:JSON.stringify({context:{},browseId:'home'})})).status);"
         "statuses.push((await fetch('https://www.youtube.com.example.org'+endpoint,post)).status);"
         "statuses.push((await fetch('/youtubei/v1/player',post)).status);"
         "api.configure(false,0);statuses.push((await fetch(endpoint,post)).status);api.configure(true,3);"
         "marker.data.trigger='CONTINUATION_TRIGGER_ON_ITEM_SHOWN';grid.append(document.createElement('style'));"
         "reply=async()=>new Response(null,{status:429});"
         "statuses.push((await fetch(endpoint,post)).status);"
         "await new Promise(r=>setTimeout(r,1600));api.retry();"
         "if(marker.hasAttribute('data-tvbro-recheck'))return 'retried rate limit';"
         "return [...statuses,requests.length,paused()].join(',')" inPage:page];
    XCTAssertEqualObjects(result, @"503,503,503,503,429,5,false");
}

- (void)testGridRechecksACompletedBatchOnlyOnceAndOnlyWithoutNewRows {
    BrowserWebView *page = [self gridWithPendingBatch];
    NSString *result = [self runGridRequests:
        @"marker.data.trigger='CONTINUATION_TRIGGER_ON_ITEM_SHOWN';"
         "marker.scrollIntoView({block:'end'});api.sample();"
         "const recheck=()=>{api.retry();return marker.hasAttribute('data-tvbro-recheck')};"
         "const settle=()=>new Promise(r=>setTimeout(r,1600));"
         "reply=async()=>new Response('{}');"
         "await fetch(endpoint,post);"
         "if(recheck())return 'interrupted rendering';"
         "await settle();"
         "if(!recheck())return 'missed unchanged tail';"
         "await until(()=>!marker.hasAttribute('data-tvbro-recheck'));"
         "if(recheck())return 'repeated recheck';"
         // Retain the marker and token while YouTube appends the next card.
         "marker.data.continuationEndpoint.continuationCommand.token='another';"
         "await fetch(endpoint,{...post,body:JSON.stringify({continuation:'another'})});"
         "marker.insertAdjacentHTML('beforebegin',card.replace('d1cjv4So_Ys','abcd1234567'));"
         "marker.scrollIntoView({block:'end'});api.sample();"
         "await settle();"
         "if(recheck())return 'rechecked new rows';"
         "return requests.length" inPage:page];
    // The site decides whether to request another batch after an intersection.
    XCTAssertEqualObjects(result, @"2");
}

- (void)testGridDiscardsLateResponsesAfterAbortOrLeavingTheList {
    BrowserWebView *page = [self gridWithPendingBatch];
    NSString *result = [self runGridRequests:
        // The fake transport deliberately answers even after cancellation.
        @"for(const action of ['abort','remove','navigate']){"
            "const controller=new AbortController();let deliver;"
            "reply=()=>new Promise(resolve=>deliver=resolve);"
            "const pending=fetch(endpoint,{...post,signal:controller.signal}).then(()=> 'late',e=>e.name);"
            "await until(()=>deliver);"
            "if(action==='abort')controller.abort();"
            "if(action==='remove')marker.remove();"
            "if(action==='navigate'){dispatchEvent(new Event('yt-navigate-start'));history.pushState({},'','/watch?v=d1cjv4So_Ys')}"
            "deliver(new Response('old'));"
            "const outcome=await pending;if(outcome!=='AbortError'||paused())return action+': '+outcome;"
            "if(action==='remove')grid.append(marker);"
         "}return requests.length" inPage:page];
    XCTAssertEqualObjects(result, @"3");
}

- (void)testGridDoesNotRetryFilterChangesOrReuseAReplacedContinuation {
    BrowserWebView *page = [self gridWithPendingBatch];
    NSString *result = [self runGridRequests:
        @"const pending=fetch(endpoint,post).then(()=> 'late',e=>e.name);"
         "await until(paused);"
         "const filter=await fetch(endpoint,{...post,body:JSON.stringify({continuation:'filter'})});"
         "if(!paused()||filter.status!==503)return 'intercepted filter';"
         "marker.data.continuationEndpoint.continuationCommand.token='different';api.retry();"
         "return [await pending,requests.length,paused()].join(',')" inPage:page];
    XCTAssertEqualObjects(result, @"AbortError,3,false");
}

- (void)testGridRetriesAStalledBodyAndIgnoresItsLateCompletion {
    BrowserWebView *page = [self gridWithPendingBatch];
    [self startGridRequests:
        @"let aborted=false;"
         "reply=async req=>{"
            "if(requests.length===2)return new Response('next');"
            "return new Response(new ReadableStream({start(stream){"
                "req.signal.addEventListener('abort',()=>{aborted=true;stream.close()})"
            "}}))"
         "};"
         "const response=await fetch(endpoint,post);"
         "return [await response.text(),aborted,requests.length,paused()].join(',')" inPage:page];
    NSPredicate *done = [NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"gridResult!==null"] boolValue];
    }];
    [self expectationForPredicate:done evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:13 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"gridResult"], @"next,true,2,false");
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);
}

- (void)testGridResumesTheOriginalCompressedContinuationOnce {
    BrowserWebView *page = [self gridWithPendingBatch];
    XCTSkipUnless([[page stringByEvaluatingJavaScriptFromString:
        @"!!(window.CompressionStream&&window.DecompressionStream)"] boolValue], @"WebKit lacks gzip streams");
    NSString *result = [self runGridRequests:
        @"const zip=await new Response(new Blob([body]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer();"
         "const original=grid.firstElementChild;"
         "const pending=fetch(new Request(endpoint,{method:'POST',credentials:'include',body:zip,"
            "headers:{'Content-Type':'application/json','Content-Encoding':'gzip'}})).then(async response=>{"
            "if(await response.text()==='new')marker.insertAdjacentHTML('beforebegin',card)});"
         "await until(paused);if(requests.length!==2)return 'automatic sends: '+requests.length;"
         "reply=async()=>new Response('new');api.retry();api.retry();await pending;api.retry();"
         "for(const req of requests){"
            "if(req.credentials!=='include'||req.headers.get('Content-Encoding')!=='gzip')return 'lost settings';"
            "if(await new Response(req.body.pipeThrough(new DecompressionStream('gzip'))).text()!==body)return 'lost body';"
         "}"
         "return [requests.length,paused(),original===grid.firstElementChild,"
            "grid.querySelectorAll('ytd-rich-item-renderer').length].join(',')" inPage:page];
    XCTAssertEqualObjects(result, @"3,false,true,13");
    XCTAssertFalse(page.waitingForListRecovery);
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);
}

- (void)testOnlyNewDownAtBottomResumesAFailedBatch {
    BrowserWebView *page = [self gridWithPendingBatch];
    BrowserGridRemoteHost *host = [BrowserGridRemoteHost new];
    host.page = page;
    BrowserRemoteInputController *remote = [[BrowserRemoteInputController alloc] initWithHost:(id)host rootView:page];
    [remote setCursorModeEnabled:NO];
    [self startGridRequests:
        @"window.count=()=>requests.length;window.isPaused=paused;"
         "reply=async()=>{if(requests.length<=2)throw new TypeError('offline');return new Response('ok')};"
         "const response=await fetch(endpoint,post);return response.text()" inPage:page];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    BrowserGridDownPress *press = [BrowserGridDownPress new];
    NSSet *down = [NSSet setWithObject:press];
    [remote handlePressesBegan:(id)down withEvent:(id)press];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.5]];
    [remote handlePressesEnded:(id)down withEvent:(id)press];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"isPaused() && count()===2"], @"1");
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);
    XCTAssertFalse(page.waitingForListRecovery);
    CGFloat bottom = page.scrollView.contentOffset.y;
    XCTAssertGreaterThan(bottom, 150);
    XCTAssertTrue([remote applyManualScrollDelta:CGPointMake(0, -150)]);
    [remote handlePressesBegan:(id)down withEvent:(id)press];
    [remote handlePressesEnded:(id)down withEvent:(id)press];
    XCTAssertLessThan(page.scrollView.contentOffset.y, bottom);
    // Coasting to the very end must not count as another gesture.
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    [remote applyManualScrollDelta:CGPointMake(0, 150)];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, bottom, 1);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"count()"], @"2");
    [remote handlePressesBegan:(id)down withEvent:(id)press];
    [remote handlePressesEnded:(id)down withEvent:(id)press];
    NSPredicate *done = [NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"gridResult==='ok' && count()===3 && !isPaused()"] boolValue];
    }];
    [self expectationForPredicate:done evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, bottom, 1);
}

- (void)testGridStartsVisibleCoversDuringContinuousScrolling {
    BrowserWebView *page = [self gridWithPendingBatch];
    // Keep the swipe active. The previous 500ms dwell skipped an entire
    // row at the maximum scroll speed, even when the network was idle.
    [page stringByEvaluatingJavaScriptFromString:
        @"const swipe=()=>dispatchEvent(new Event('scroll'));swipe();"
         "const timer=setInterval(swipe,50);grid.innerHTML=card.repeat(60);"
         "for(const a of grid.querySelectorAll('a')){"
           "const img=document.createElement('img');img.style.cssText='width:100%;height:200px';"
           "a.prepend(img);img.src='https://i.ytimg.com/vi/d1cjv4So_Ys/hq720.jpg'"
         "}"
         "setTimeout(()=>{clearInterval(timer);window.started=!!document.images[0].src;"
         "window.far=!!document.images[59].src},380)"];
    NSPredicate *sampled = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:@"typeof window.started==='boolean'"] boolValue];
    }];
    [self expectationForPredicate:sampled evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[started,far].join(',')"], @"true,false");
}

- (void)testGridResamplesOnInputAfterAMissingReplyAndIgnoresTheLateLimit {
    BrowserStalledGrid *page = (id)[self newPageOfClass:BrowserStalledGrid.class];
    [self gridWithPendingBatchInPage:page];
    BrowserScrollHistory *history = page.scrollHistory;
    page.pendingSamples = [NSMutableArray array];
    [history resetGridLimit];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    [history limitScrollY:90];
    XCTAssertEqual(page.pendingSamples.count, 1u);

    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.2]];
    [history limitScrollY:90];
    XCTAssertEqual(page.pendingSamples.count, 2u);
    // The fresh reply permits scrolling. A stale empty grid would pin it at zero.
    page.pendingSamples[1](@[@0, @(-1), @NO]);
    page.pendingSamples[0](@[@0, @0, @NO]);
    XCTAssertEqualWithAccuracy([history limitScrollY:90], 90, 1);
}

- (void)testGridWithTitlesAndNoCoversSlowsWithoutLocking {
    BrowserWebView *page = [self gridWithPendingBatch];
    [page stringByEvaluatingJavaScriptFromString:
        @"grid.innerHTML=card.repeat(90);"
         "for(const a of grid.querySelectorAll('a'))a.insertAdjacentHTML('afterbegin','<img style=\"display:block;width:100%;height:200px\">');"
         "const behind=()=>window[Symbol.for('com.hhq365.tvbro.grid')].sample()[2]"];
    [page.scrollHistory resetGridLimit];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"behind()"], @"1");
    void (^swipe)(void) = ^{
        for (int i = 0; i < 30; i++) {
            CGFloat y = [page.scrollHistory limitScrollY:5000];
            page.scrollView.contentOffset = CGPointMake(0, y);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.016]];
        }
    };
    swipe();
    CGFloat slow = page.scrollView.contentOffset.y;
    XCTAssertGreaterThan(slow, 100);
    XCTAssertLessThan(slow, 480);
    // Broken images and missing thumbnails must not block the feed.
    [page stringByEvaluatingJavaScriptFromString:@"for(const img of document.images)img.src='data:,'"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"behind()"], @"0");
    swipe();
    XCTAssertGreaterThan(page.scrollView.contentOffset.y - slow, 650);
}

- (void)testFastDownStopsOnVideosAndAllowsContinuationWithoutReplayingInput {
    BrowserWebView *page = [self gridWithPendingBatch];
    BrowserGridRemoteHost *host = [BrowserGridRemoteHost new];
    host.page = page;
    BrowserRemoteInputController *remote = [[BrowserRemoteInputController alloc] initWithHost:(id)host rootView:page];
    page.userInteractionEnabled = YES;
    XCTAssertFalse(page.scrollView.scrollEnabled);
    void (^swipe)(void) = ^{
        for (int i = 0; i < 32; i++) {
            [remote applyManualScrollDelta:CGPointMake(0, 200)];
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.016]];
        }
    };
    swipe();
    CGFloat stopped = page.scrollView.contentOffset.y;
    // Four loaded rows end at 960. The trigger must enter the 720pt viewport.
    XCTAssertGreaterThan(stopped, 240);
    XCTAssertLessThan(stopped, 330);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"requested"], @"1");
    XCTAssertFalse([remote applyManualScrollDelta:CGPointMake(0, 200)]);
    XCTAssertTrue([remote applyManualScrollDelta:CGPointMake(0, -80)]);
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, stopped - 80, 1);

    // A row can have its final height before receiving its video links.
    [page stringByEvaluatingJavaScriptFromString:
        @"const marker=grid.lastChild.outerHTML;grid.innerHTML=card.repeat(12)+empty.repeat(18)+marker"];
    swipe();
    stopped = page.scrollView.contentOffset.y;
    XCTAssertEqualWithAccuracy(stopped, 960 - 0.88 * 720, 1);
    CGFloat height = page.scrollView.contentSize.height;
    [page stringByEvaluatingJavaScriptFromString:@"grid.innerHTML=card.repeat(30)+marker"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentSize.height, height, 1);
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, stopped, 1);
    swipe();
    XCTAssertGreaterThan(page.scrollView.contentOffset.y, stopped + 300);

    [page stringByEvaluatingJavaScriptFromString:@"history.pushState({},'', '/watch?v=d1cjv4So_Ys')"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertTrue(page.scrollView.scrollEnabled);
    XCTAssertEqual([page.scrollHistory limitScrollY:4000], 4000);
}

- (void)testHomeBackLeavesRestorationToWebKitAndThePage {
    for (NSString *mode in @[@"auto", @"manual"]) {
        BrowserWebView *page = [self newPage];
        // loadHTMLString alone does not create a WebKit history list.
        self.loaded = [self expectationWithDescription:@"Start navigation history"];
        [page loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]]];
        [self waitForExpectationsWithTimeout:6 handler:nil];
        [self gridWithPendingBatchInPage:page];
        [page stringByEvaluatingJavaScriptFromString:
            @"history.replaceState({},'', '/feed');grid.innerHTML=card.repeat(48)"];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
        [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
            @"history.pushState({home:true},'', '/');history.scrollRestoration='%@';scrollTo(0,1200);"
             "addEventListener('popstate',()=>{"
                 "if(location.pathname==='/' && history.scrollRestoration==='manual'){"
                     "grid.innerHTML=card.replaceAll('d1cjv4So_Ys','YE7VzlLtp-4').repeat(48);"
                     "setTimeout(()=>scrollTo(0,360),250)"
                 "}"
             "})", mode]];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
        XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 1200, 1);
        [page.scrollHistory recordSelection:[NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"]
                                    cardTop:@(240.0 / 1280)];
        [page stringByEvaluatingJavaScriptFromString:
            @"history.pushState({watch:true},'', '/watch?v=d1cjv4So_Ys');scrollTo(0,0)"];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 0, 1);
        XCTAssertTrue(page.canGoBack);
        [page goBack];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.5]];
        XCTAssertEqualObjects(page.pageURL.path, @"/");
        CGFloat expected = [mode isEqual:@"auto"] ? 1200 : 360;
        XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, expected, 1);
        XCTAssertEqualWithAccuracy(page.scrollHistory.sessionOffset.y, expected, 1);
    }
}

- (void)testHomeReloadDuringBackDoesNotReapplyOldOffset {
    BrowserWebView *page = [self gridWithPendingBatch];
    [self scrollGridBeforeLoss:page];
    BrowserListNavigationAction *action = [BrowserListNavigationAction new];
    action.request = [NSURLRequest requestWithURL:page.pageURL];
    action.navigationType = 3;
    [page webView:page decidePolicyForNavigationAction:action decisionHandler:nil];
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);
    [page.scrollHistory navigationStarted];
    page.scrollView.contentOffset = CGPointZero;
    [page.scrollHistory didNavigateToItem:[NSObject new]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 0, 1);
    XCTAssertEqualWithAccuracy(page.scrollHistory.sessionOffset.y, 0, 1);
}

- (void)testGridReturnWaitsForVideoLinksAtTheSavedOffset {
    BrowserWebView *page = [self gridWithPendingBatch];
    // Subscription grids still use TV Bro's per-entry scroll restoration.
    [page stringByEvaluatingJavaScriptFromString:@"history.replaceState({},'', '/feed/subscriptions')"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"pageURL.path == '/feed/subscriptions'"]
             evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    id list = [NSObject new], watch = [NSObject new];
    BrowserScrollHistory *history = page.scrollHistory;
    [history didNavigateToItem:list];
    [page stringByEvaluatingJavaScriptFromString:@"grid.innerHTML=card.repeat(30)"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    page.scrollView.contentOffset = CGPointMake(0, 1300);
    [history savePosition];
    [history didNavigateToItem:watch];
    page.scrollView.contentOffset = CGPointZero;
    [page stringByEvaluatingJavaScriptFromString:@"grid.innerHTML=card.repeat(12)+empty.repeat(18)"];
    [history didNavigateToItem:list];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.8]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 960 - 0.88 * 720, 1);
    [page stringByEvaluatingJavaScriptFromString:@"grid.innerHTML=card.repeat(30)"];
    NSPredicate *restored = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return fabs(page.scrollView.contentOffset.y - 1300) < 1;
    }];
    [self expectationForPredicate:restored evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testRepeatedDownCannotOutrunWebKitWhenTheReportedPositionStopsAdvancing {
    BrowserWebView *page = [self gridWithPendingBatch];
    [page stringByEvaluatingJavaScriptFromString:
        @"grid.innerHTML=card.repeat(90);"
         "const api=window[Symbol.for('com.hhq365.tvbro.grid')],read=api.sample;"
         "api.sample=()=>[0,-1,false]"];
    [page.scrollHistory resetGridLimit];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    // A burst delivered in the same frame cannot skip a whole screen.
    for (int frame = 0; frame < 20; frame++) {
        for (int i = 0; i < 10; i++) {
            CGFloat y = [page.scrollHistory limitScrollY:3000];
            page.scrollView.contentOffset = CGPointMake(0, y);
        }
        if (!frame) XCTAssertLessThan(page.scrollView.contentOffset.y, 180);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    CGFloat stopped = page.scrollView.contentOffset.y;
    XCTAssertEqualWithAccuracy(stopped, 720 * 0.65, 1);
    [page stringByEvaluatingJavaScriptFromString:@"api.sample=read"];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
    [page.scrollHistory limitScrollY:3000];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, stopped, 1);
    XCTAssertGreaterThan([page.scrollHistory limitScrollY:3000], stopped);
}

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
    page.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.fixtureWindow addSubview:page];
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

- (void)scrollGridBeforeLoss:(BrowserWebView *)page {
    // didFinish can precede the first WebKit layout and its initial offset.
    NSPredicate *laidOut = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return page.scrollView.contentSize.height >= 1000;
    }];
    [self expectationForPredicate:laidOut evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    page.scrollView.contentOffset = CGPointMake(0, 280);
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 280, 1);
}

- (void)testGridGestureRevealsCommittedPageWithoutSelectingAnUnseenCard {
    BrowserWebView *page = [self gridWithPendingBatch];
    BrowserScrollHistory *history = page.scrollHistory;
    [self scrollGridBeforeLoss:page];
    id runtime = [page valueForKey:@"runtimeWebView"];
    [page webViewWebContentProcessDidTerminate:runtime];
    id replacement = [NSObject new];
    [page webView:runtime didStartProvisionalNavigation:replacement];
    XCTAssertFalse([history beginUserInteraction]);
    XCTAssertTrue(history.awaitingListDocument);
    XCTAssertTrue(history.coveringGridRecovery);
    [page webView:runtime didCommitNavigation:replacement];
    XCTAssertTrue(page.isLoading);
    XCTAssertFalse(page.waitingForListRecovery);
    XCTAssertTrue(history.showingListSnapshot);
    XCTAssertFalse([history beginUserInteraction]);
    XCTAssertFalse(history.showingListSnapshot);
    XCTAssertTrue([history beginUserInteraction]);
    page.scrollView.contentOffset = CGPointMake(0, 80);
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 80, 1);
}

- (void)testGridOnlyAbandonsTheRowOnProcessLossDuringCommittedProcessRecovery {
    BrowserWebView *page = [self gridWithPendingBatch];
    [self scrollGridBeforeLoss:page];
    BrowserScrollHistory *history = page.scrollHistory;
    id runtime = [page valueForKey:@"runtimeWebView"];
    void (^commitReplacement)(void) = ^{
        id navigation = [NSObject new];
        [page webView:runtime didStartProvisionalNavigation:navigation];
        [page webView:runtime didCommitNavigation:navigation];
    };

    // A site reload is not an earlier process loss.
    [history preserveListPositionForRecovery];
    commitReplacement();
    [page webViewWebContentProcessDidTerminate:runtime];
    [page webView:runtime didStartProvisionalNavigation:[NSObject new]];
    [page webViewWebContentProcessDidTerminate:runtime];
    commitReplacement();
    XCTAssertEqualWithAccuracy(history.sessionOffset.y, 280, 1);
    XCTAssertTrue(history.coveringGridRecovery);

    // This time WebKit committed and the restoration is in progress.
    [page webViewWebContentProcessDidTerminate:runtime];
    commitReplacement();
    XCTAssertEqualWithAccuracy(history.sessionOffset.y, 0, 1);
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 0, 1);

    // Taking control starts a new visit to the row, with a fresh recovery.
    [history beginUserInteraction];
    page.scrollView.contentOffset = CGPointMake(0, 160);
    [page webViewWebContentProcessDidTerminate:runtime];
    commitReplacement();
    XCTAssertEqualWithAccuracy(history.sessionOffset.y, 160, 1);
}

- (void)testLoadingGridRevealsAPaintedCoverBeforeNavigationFinishes {
    BrowserWebView *page = [self gridWithPendingBatch];
    [self scrollGridBeforeLoss:page];
    id runtime = [page valueForKey:@"runtimeWebView"], navigation = [NSObject new];
    [page webViewWebContentProcessDidTerminate:runtime];
    [page webView:runtime didStartProvisionalNavigation:navigation];
    [page webView:runtime didCommitNavigation:navigation];
    [page stringByEvaluatingJavaScriptFromString:
        @"const cover=new Image();cover.style.cssText='display:block;width:100%;height:180px;opacity:0';"
         "grid.children[6].firstChild.prepend(cover);"
         "cover.src='data:image/svg+xml,'+encodeURIComponent('<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"320\" height=\"180\"><rect width=\"320\" height=\"180\" fill=\"blue\"/></svg>')"];
    // Wait beyond the usual title-only grace period. A hidden, decoded
    // thumbnail must not reveal the document while it is still loading.
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.7]];
    XCTAssertTrue(page.scrollHistory.coveringGridRecovery);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"cover.naturalWidth>1"], @"1");
    [page stringByEvaluatingJavaScriptFromString:@"cover.style.opacity=1"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"showingListSnapshot == NO"]
             evaluatedWithObject:page.scrollHistory handler:nil];
    [self waitForExpectationsWithTimeout:2 handler:nil];
    XCTAssertTrue(page.isLoading);
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 280, 1);
}

- (void)testStoppingAnOrdinaryNavigationCanRestoreThePreviousPage {
    BrowserWebView *page = [self listFixture];
    NSURL *previous = page.pageURL;
    id runtime = [page valueForKey:@"runtimeWebView"], navigation = [NSObject new];
    [page webView:runtime didStartProvisionalNavigation:navigation];
    [page stopLoading];
    XCTAssertFalse(page.isLoading);
    NSError *cancelled = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
    [page webView:runtime didFailProvisionalNavigation:navigation withError:cancelled];
    XCTAssertEqualObjects(page.pageURL, previous);
    XCTAssertFalse(page.waitingForListRecovery);
}

- (void)checkTemporaryGridFrameSuppression:(BrowserStalledGrid *)page {
    XCTAssertTrue(page.conservingGridResources);
    CFTimeInterval remaining = [[page valueForKey:@"conserveGridUntil"] doubleValue] - CACurrentMediaTime();
    XCTAssertGreaterThan(remaining, 55);
    XCTAssertLessThanOrEqual(remaining, 60);
    BrowserScrollHistory *history = page.scrollHistory;
    // Deliver the same near-end measurement on both sides of the cooldown.
    // Bypass the independent one-second throttle on consecutive snapshots.
    void (^measure)(void) = ^{
        [history setValue:@0 forKey:@"lastFrameTime"];
        page.pendingSamples = [NSMutableArray array];
        [history resetGridLimit];
        [history limitScrollY:300];
        XCTAssertEqual(page.pendingSamples.count, 1u);
        page.pendingSamples.firstObject(@[@(280.0 / 1280), @(960.0 / 1280), @YES]);
        page.pendingSamples = nil;
    };
    measure();
    XCTAssertNil([history valueForKey:@"gridFrame"]);
    [page setValue:@0 forKey:@"conserveGridUntil"];
    XCTAssertFalse(page.conservingGridResources);
    measure();
    XCTAssertNotNil([history valueForKey:@"gridFrame"]);
}

- (void)testRepeatedGridProcessLossLeavesTimeToRestoreTheCurrentRow {
    BrowserStalledGrid *page = (id)[self newPageOfClass:BrowserStalledGrid.class];
    [self gridWithPendingBatchInPage:page];
    self.loaded = nil;
    id runtime = [page valueForKey:@"runtimeWebView"];
    // The fifth loss used to wait the full eight-second recovery deadline.
    // Also cover counts that previously hit the longest backoff.
    for (NSNumber *previous in @[@4, @8]) {
        [self scrollGridBeforeLoss:page];
        [page setValue:page.pageURL forKey:@"lastRecoveryURL"];
        [page setValue:@(NSProcessInfo.processInfo.systemUptime) forKey:@"lastRecoveryTime"];
        [page setValue:previous forKey:@"recoveryAttempts"];
        page.reloadExpected = [self expectationWithDescription:@"Reload the grid at its saved row"];
        [page webViewWebContentProcessDidTerminate:runtime];
        [page recoverYouTubePageIfNeeded];
        [self waitForExpectationsWithTimeout:1.6 handler:nil];
        XCTAssertEqual(page.requests, 0u);
        XCTAssertEqualObjects([page valueForKeyPath:@"gridRecovery.fromTop"], @NO);

        id navigation = [NSObject new];
        [page webView:runtime didStartProvisionalNavigation:navigation];
        page.scrollView.contentOffset = CGPointZero;
        [page webView:runtime didCommitNavigation:navigation];
        [page webView:runtime didFinishNavigation:navigation];
        XCTAssertFalse(page.waitingForListRecovery);
        XCTAssertEqualWithAccuracy(page.scrollHistory.sessionOffset.y, 280, 1);
        // Another swipe starts a separate visit, after the replacement committed.
        [page.scrollHistory beginUserInteraction];
    }
    XCTAssertNil(self.loadError);
    [self scrollGridBeforeLoss:page];
    [self checkTemporaryGridFrameSuppression:page];
}

- (void)testStalledGridRecoveryCannotKeepTheSnapshotOrRetryForever {
    BrowserStalledGrid *page = (id)[self newPageOfClass:BrowserStalledGrid.class];
    [self gridWithPendingBatchInPage:page];
    NSURL *url = page.pageURL;
    [self scrollGridBeforeLoss:page];
    id runtime = [page valueForKey:@"runtimeWebView"];
    [page webViewWebContentProcessDidTerminate:runtime];
    id stalled = [NSObject new];
    [page webView:runtime didStartProvisionalNavigation:stalled];
    XCTAssertTrue(page.waitingForListRecovery);
    XCTAssertTrue(page.scrollHistory.coveringGridRecovery);
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3]];
    // A second loss must not restart the eight-second timeout.
    [page webViewWebContentProcessDidTerminate:runtime];
    [page webView:runtime didStartProvisionalNavigation:stalled];
    NSPredicate *progress = [NSPredicate predicateWithBlock:^BOOL(BrowserWebView *view, NSDictionary *bindings) {
        return [[view valueForKeyPath:@"gridRecovery.progress"] isAnimating];
    }];
    [self expectationForPredicate:progress evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    UIActivityIndicatorView *indicator = [page valueForKeyPath:@"gridRecovery.progress"];
    XCTAssertFalse(indicator.userInteractionEnabled);
    XCTAssertEqual(indicator.superview, page);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"requests == 1"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:7 handler:nil];
    XCTAssertNil(indicator.superview);
    [self expectationForPredicate:progress evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:2 handler:nil];
    indicator = [page valueForKeyPath:@"gridRecovery.progress"];
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);
    XCTAssertFalse(page.scrollHistory.awaitingListDocument);
    XCTAssertFalse(page.waitingForListRecovery);
    XCTAssertEqualObjects(page.freshRequest.URL, url);
    XCTAssertEqualObjects(page.freshRequest.HTTPMethod, @"GET");
    XCTAssertNil(self.loadError);

    id fresh = [NSObject new];
    [page webView:runtime didStartProvisionalNavigation:fresh];
    NSError *cancelled = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
    [page webView:runtime didFailProvisionalNavigation:stalled withError:cancelled];
    XCTAssertTrue(page.isLoading);
    XCTAssertNil(self.loadError);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"loadError != nil"] evaluatedWithObject:self handler:nil];
    [self waitForExpectationsWithTimeout:10 handler:nil];
    XCTAssertEqualObjects(self.loadError.domain, BrowserContentProcessErrorDomain);
    XCTAssertNil(indicator.superview);
    XCTAssertFalse(page.isLoading);
    XCTAssertFalse(page.waitingForListRecovery);
    XCTAssertEqual(page.requests, 1u);
}

- (void)testGridMemoryWarningDropsOnlyTheSpareFrame {
    BrowserStalledGrid *page = (id)[self newPageOfClass:BrowserStalledGrid.class];
    [self gridWithPendingBatchInPage:page];
    BrowserScrollHistory *history = page.scrollHistory;
    [self scrollGridBeforeLoss:page];
    [history limitScrollY:300];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"gridFrame != nil"] evaluatedWithObject:history handler:nil];
    [self waitForExpectationsWithTimeout:2 handler:nil];
    [page handleMemoryWarning];
    XCTAssertNil([history valueForKey:@"gridFrame"]);
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 280, 1);
    XCTAssertFalse(page.waitingForListRecovery);
    [self checkTemporaryGridFrameSuppression:page];
    [page webViewWebContentProcessDidTerminate:[page valueForKey:@"runtimeWebView"]];
    XCTAssertTrue(history.coveringGridRecovery);
    [page handleMemoryWarning];
    XCTAssertTrue(history.coveringGridRecovery);
}

- (void)testGridRecoveryKeepsTheLastFrameAcrossSlowRetryAndTitleOnlyRows {
    BrowserWebView *page = [self gridWithPendingBatch];
    BrowserScrollHistory *history = page.scrollHistory;
    NSURL *url = page.pageURL;
    id<BrowserHistoryFixtureLoader> runtime = [page valueForKey:@"runtimeWebView"];
    [self scrollGridBeforeLoss:page];
    [history limitScrollY:300];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 280, 1);
    UIView *cached = [history valueForKey:@"gridFrame"];
    XCTAssertNotNil(cached);
    // WebKit clears the scroll position and content before reporting loss.
    page.scrollView.contentOffset = CGPointZero;
    page.scrollView.contentSize = page.bounds.size;
    [page webViewWebContentProcessDidTerminate:runtime];
    XCTAssertTrue(history.coveringGridRecovery);
    UIView *lastFrame = page.subviews.lastObject;
    XCTAssertEqual(lastFrame, cached);
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3.4]];
    XCTAssertTrue(history.coveringGridRecovery);
    XCTAssertEqual(page.subviews.lastObject, lastFrame);

    self.loaded = [self expectationWithDescription:@"Rebuilt grid"];
    [runtime loadHTMLString:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<style>body{margin:0}ytd-rich-item-renderer{height:240px}img{display:block;width:100%;height:200px}</style>"
         "<ytd-browse page-subtype=home><ytd-rich-grid-renderer><div id=contents></div></ytd-rich-grid-renderer></ytd-browse>"
         "<script>document.querySelector('#contents').innerHTML="
         "'<ytd-rich-item-renderer><a href=/watch?v=d1cjv4So_Ys><img>Video</a></ytd-rich-item-renderer>'.repeat(18)</script>"
        baseURL:url];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.9]];
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 280, 1);
    XCTAssertTrue(history.coveringGridRecovery);
    [page stringByEvaluatingJavaScriptFromString:
        @"document.images[6].src='data:image/svg+xml,'+encodeURIComponent('<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"320\" height=\"180\"><rect width=\"320\" height=\"180\" fill=\"blue\"/></svg>')"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"showingListSnapshot == NO"]
             evaluatedWithObject:history handler:nil];
    [self waitForExpectationsWithTimeout:2 handler:nil];
    XCTAssertFalse(history.coveringGridRecovery);
    XCTAssertEqualWithAccuracy(page.scrollView.contentOffset.y, 280, 1);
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
