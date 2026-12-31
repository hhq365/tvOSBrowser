#import <XCTest/XCTest.h>
#import "Browser/BrowserWebView.h"
#import "Browser/BrowserPageActionCoordinator.h"
#import "Browser/BrowserDOMInteractionService.h"
#import "Browser/BrowserYouTubePlayer.h"

// Load local HTML under a test origin.
@protocol BrowserFixtureLoader
- (id)loadHTMLString:(NSString *)html baseURL:(NSURL *)baseURL;
@end

@interface BrowserWebView (ProcessLossTest)
- (void)webViewWebContentProcessDidTerminate:(id)webView;
- (void)webView:(id)webView didStartProvisionalNavigation:(id)navigation;
- (void)webView:(id)webView didFailProvisionalNavigation:(id)navigation withError:(NSError *)error;
- (void)webView:(id)webView didFailNavigation:(id)navigation withError:(NSError *)error;
- (void)webView:(id)webView didFinishNavigation:(id)navigation;
- (id)webView:(id)webView createWebViewWithConfiguration:(id)configuration
    forNavigationAction:(id)navigationAction windowFeatures:(id)windowFeatures;
- (void)webView:(id)webView decidePolicyForNavigationAction:(id)action
    preferences:(id)preferences decisionHandler:(void (^)(NSInteger, id))handler;
@end

// Count reloads without navigating the offline fixture to a real YouTube URL.
@interface BrowserListFixture : BrowserWebView
@property (nonatomic) NSUInteger reloadCount;
@end

@implementation BrowserListFixture
- (void)reload { self.reloadCount++; }
@end

// Simulate the WebKit toolbar omitting entries created without a gesture.
@interface BrowserPageHistoryFixture : BrowserWebView
@end

@implementation BrowserPageHistoryFixture
- (BOOL)canGoBack { return NO; }
- (BOOL)canGoForward { return NO; }
@end

@interface BrowserStartupFixture : BrowserWebView
@property (nonatomic) NSURLRequest *retriedRequest;
@end

@implementation BrowserStartupFixture
- (void)loadRequest:(NSURLRequest *)request { self.retriedRequest = request; }
@end

// Stand in for WebKit's navigation action and a delegate with no free tabs.
@interface BrowserWindowActionFixture : NSObject <BrowserWebViewDelegate>
@property (nonatomic) NSInteger navigationType;
@property (nonatomic) NSURLRequest *request;
@property (nonatomic, getter=isMainFrame) BOOL mainFrame;
@property (nonatomic) NSUInteger newTabRequests;
@property (nonatomic) NSInteger autoplayPolicy;
@end

@implementation BrowserWindowActionFixture
- (id)sourceFrame { return self; }
- (id)targetFrame { return self; }
- (void)_setAutoplayPolicy:(NSInteger)policy { self.autoplayPolicy = policy; }
- (BOOL)webView:(id)view shouldCreateNewTabWithRequest:(NSURLRequest *)request navigationType:(NSInteger)type {
    self.newTabRequests++;
    return NO;
}
@end

// The preview is a separate instance of the same class. Exercise its real
// configuration and injected scripts without contacting the video service.
@interface BrowserHoverFixture : BrowserListFixture
@property (nonatomic) BOOL withholdPlaybackReply;
@property (nonatomic, copy) void (^lateReply)(id);
@end

@implementation BrowserHoverFixture
- (void)evaluateJavaScript:(NSString *)script completion:(void (^)(id))completion {
    if (self.withholdPlaybackReply && [script containsString:@"videoWidth"]) {
        self.lateReply = completion;
        return;
    }
    [super evaluateJavaScript:script completion:completion];
}

- (void)loadRequest:(NSURLRequest *)request {
    if (![request.URL.path hasPrefix:@"/embed/"]) {
        [super loadRequest:request];
        return;
    }
    id<BrowserFixtureLoader> runtime = [self valueForKey:@"runtimeWebView"];
    [runtime loadHTMLString:@"<video></video>" baseURL:request.URL];
}
@end

// Hold the embed's final clock read so a test can change the page or select
// a second target before releasing the original remote action.
@interface BrowserWatchExitFixture : NSObject <BrowserWebViewDelegate>
@property (nonatomic) NSUInteger loadCount;
@property (nonatomic) NSURLRequest *lastLoad;
@property (nonatomic) UIView *snapshot;
@property (nonatomic, copy) dispatch_block_t pending;
@property (nonatomic) NSURL *openedURL;
@end

@implementation BrowserWatchExitFixture
- (UIView *)watchPageSnapshot { return self.snapshot; }
// Intercept real WebKit navigations before they contact YouTube.
- (BOOL)webView:(id)view shouldStartLoadWithRequest:(NSURLRequest *)request navigationType:(NSInteger)type {
    self.lastLoad = request;
    self.loadCount++;
    return NO;
}
- (void)syncPositionToPageWithCompletion:(dispatch_block_t)completion { self.pending = completion; }
- (void)suspend {}
- (NSURLRequest *)requestForURLString:(NSString *)url {
    return [NSURLRequest requestWithURL:[NSURL URLWithString:url]];
}
- (BOOL)browserPageActionCoordinatorCreateNewTabWithRequest:(NSURLRequest *)request {
    self.openedURL = request.URL;
    return YES;
}
- (BOOL)handleSelectPressForVideoAtCursor { return NO; }
- (void)select:(NSInteger)x on:(BrowserWebView *)page {
    BrowserPageActionCoordinator *actions = [[BrowserPageActionCoordinator alloc]
        initWithHost:(id)self domInteractionService:[BrowserDOMInteractionService new]
        navigationService:(id)self videoPlaybackCoordinator:(id)self];
    [actions handlePageSelectionAtDOMPoint:CGPointMake(x, 10) webView:page];
}
- (void)reply:(double)time on:(BrowserWebView *)page {
    [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"hand(id,'test','sync',%f,false)", time]];
    dispatch_block_t done = self.pending;
    self.pending = nil;
    if (done) done();
}
@end

// Drive a real WebKit navigation offline, leaving Home empty until the test
// supplies visible content. The outgoing player goes away during the load.
@interface BrowserHomeFixture : BrowserWebView
@property (nonatomic) NSObject *pendingNavigation;
@end

@implementation BrowserHomeFixture
- (id)loadAfterPlayerExit:(NSURLRequest *)request {
    self.youTubePlayer = nil;
    if (self.pendingNavigation) return self.pendingNavigation;
    id<BrowserFixtureLoader> runtime = [self valueForKey:@"runtimeWebView"];
    return [runtime loadHTMLString:@"<!doctype html><body></body>" baseURL:request.URL];
}
@end

@interface BrowserAdFilterTests : XCTestCase <BrowserWebViewDelegate>
@property (nonatomic) XCTestExpectation *loaded;
@property (nonatomic) NSUInteger embedRestrictionCount;
@property (nonatomic) NSUInteger protectedPlaybackFailures;
@property (nonatomic) NSUInteger processLossCount;
@property (nonatomic) NSError *recoveryError;
@property (nonatomic) BOOL inactiveTab;
@end

@implementation BrowserAdFilterTests

- (void)setUp {
    [super setUp];
    self.continueAfterFailure = NO;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id saved = [defaults objectForKey:@"TVBlockAds"];
    NSDictionary *overrides = [defaults dictionaryForKey:@"TVBlockAdsByHost"];
    id columns = [defaults objectForKey:BrowserYouTubeColumnsKey];
    [self addTeardownBlock:^{
        if (columns) [defaults setObject:columns forKey:BrowserYouTubeColumnsKey];
        else [defaults removeObjectForKey:BrowserYouTubeColumnsKey];
        if (saved) [defaults setObject:saved forKey:@"TVBlockAds"];
        else [defaults removeObjectForKey:@"TVBlockAds"];
        if (overrides) [defaults setObject:overrides forKey:@"TVBlockAdsByHost"];
        else [defaults removeObjectForKey:@"TVBlockAdsByHost"];
    }];
    [defaults setBool:YES forKey:@"TVBlockAds"];
    BrowserSetYouTubeColumnCount(0);
    [defaults removeObjectForKey:@"TVBlockAdsByHost"];
}

- (void)webViewDidFinishLoad:(id)webView {
    // Same-document YouTube navigations can report completion again.
    XCTestExpectation *loaded = self.loaded;
    self.loaded = nil;
    [loaded fulfill];
}

- (void)webViewDidEncounterYouTubeEmbedRestriction:(id)webView {
    self.embedRestrictionCount++;
}

- (BOOL)webViewShowProtectedYouTubeFailure:(BrowserWebView *)page {
    self.protectedPlaybackFailures++;
    return YES;
}

- (void)webViewDidLoseContentProcess:(BrowserWebView *)webView {
    self.processLossCount++;
}

- (void)webView:(id)webView didFailLoadWithError:(NSError *)error {
    self.recoveryError = error;
}

- (BOOL)webViewMayRecoverYouTubePage:(BrowserWebView *)webView {
    return !self.inactiveTab;
}

- (BrowserWebView *)webViewForPlayback:(BOOL)playback {
    BrowserWebView *view = playback ? [[BrowserWebView alloc] initForEmbeddedPlaybackWithUserAgent:@"TVBroTest"] :
        [[BrowserWebView alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    view.frame = CGRectMake(0, 0, 1280, 720);
    [view layoutIfNeeded];
    view.delegate = self;
    self.loaded = [self expectationWithDescription:@"Initial navigation after rule compilation"];
    [view loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]]];
    [self waitForExpectationsWithTimeout:10 handler:nil];
    return view;
}

- (void)loadHTML:(NSString *)html inView:(BrowserWebView *)view url:(NSString *)url {
    self.loaded = [self expectationWithDescription:@"Local HTML fixture"];
    id<BrowserFixtureLoader> runtime = [view valueForKey:@"runtimeWebView"];
    [runtime loadHTMLString:html baseURL:[NSURL URLWithString:url]];
    [self waitForExpectationsWithTimeout:10 handler:nil];
}

- (NSString *)pageIconURLStringForView:(BrowserWebView *)view {
    XCTestExpectation *resolved = [self expectationWithDescription:@"Page icon URL"];
    __block NSString *value = nil;
    [view resolvePageIconURL:^(NSURL *url) {
        value = url.absoluteString;
        [resolved fulfill];
    }];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    return value;
}

- (void)testBilibiliAccountMenuOpensWithoutNavigatingOrClickingLogout {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    NSString *html =
        @"<!doctype html><div class='bili-header__bar'><div class='right-entry'><div class='right-entry__main'>"
         "<div class='header-avatar-wrap'><div class='v-popover-wrap'><div class='header-avatar-wrap--container'>"
         "<a class='header-entry-mini' target='_blank' href='https://space.bilibili.com/42'><span>Avatar</span></a>"
         "</div></div></div></div></div></div>"
         "<template><div class='v-popover'><div class='v-popover-content avatar-popover'><div class='avatar-panel-popover'>"
         "<a href='https://space.bilibili.com/42'>Space</a><div class='logout-item'><span>退出登录</span></div>"
         "</div></div></div></template><button style='position:fixed;top:400px'>Outside</button>"
         "<script>const wrap=document.querySelector('.v-popover-wrap');let clicks=0;"
         "wrap.onclick=e=>{e.preventDefault();clicks++};"
         "wrap.onmouseenter=()=>{if(!wrap.querySelector('.v-popover'))wrap.append(document.querySelector('template').content.cloneNode(true))};"
         "wrap.onmouseleave=()=>wrap.querySelector('.v-popover')?.remove();</script>";
    [self loadHTML:html inView:tab url:@"https://www.bilibili.com/"];
    NSString *result = [tab stringByEvaluatingJavaScriptFromString:
        @"(()=>{const handle=window[Symbol.for('com.hhq365.tvbro.bilibili')];"
         "const move=(el,select=false)=>{const r=el.getBoundingClientRect();return handle(el,r.left+r.width/2,r.top+r.height/2,select)};"
         "const avatar=wrap.querySelector('a'),icon=avatar.firstElementChild;"
         "if(!handle.isAccountTrigger(avatar)||!handle.isAccountTrigger(icon)||!move(icon,true))return 'avatar';"
         "const logout=wrap.querySelector('.logout-item span'),space=wrap.querySelector('.avatar-panel-popover a');"
         "if(!logout||!space||handle.isAccountTrigger(logout)||handle.isAccountTrigger(space))return 'menu';"
         "if(!move(logout)||clicks||!logout.isConnected)return 'hover logout';"
         "if(move(logout,true)!==false||clicks||!logout.isConnected)return 'select logout';"
         "logout.click();if(clicks!==1)return 'click logout';"
         "if(move(space,true)!==false||clicks!==1)return 'space';"
         "move(document.querySelector('button'));if(wrap.querySelector('.v-popover'))return 'leave';"
         "move(icon);return wrap.querySelector('.logout-item')&&clicks===1?'ok':'hover'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testBilibiliAccountMenuLeavesLoginAndCreatorAvatarsAlone {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadHTML:@"<div class='bili-header__bar'><div class='header-avatar-unlogin-wrap'><span>登录</span></div></div>"
                    "<a href='https://space.bilibili.com/42'><span>UP 主</span></a>"
             inView:tab url:@"https://www.bilibili.com/video/av123"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"(()=>{const handle=window[Symbol.for('com.hhq365.tvbro.bilibili')];"
         "return String([...document.querySelectorAll('span')].every(el=>!handle.isAccountTrigger(el)&&!handle(el,10,10,true)))})()"],
        @"true");
}

- (void)testBilibiliSettingsOpensOnSelectAndKeepsPanelControlsClickable {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    NSString *html =
        @"<!doctype html><div class='bpx-player-container' style='position:fixed;inset:0'>"
         "<div class='bpx-player-control-wrap' style='position:absolute;top:320px;width:640px;height:40px'>"
         "<div class='bpx-player-ctrl-setting' style='position:absolute;left:500px;width:40px;height:40px'>"
         "<svg width='40' height='40'></svg>"
         "<div class='bpx-player-ctrl-setting-box' hidden style='position:absolute;bottom:48px;right:0;width:160px;height:80px'>"
         "<button style='width:100%;height:100%'>Toggle</button></div></div></div></div>"
         "<script>const gear=document.querySelector('.bpx-player-ctrl-setting'),panel=gear.lastElementChild;"
         "gear.onmouseenter=()=>panel.hidden=false;gear.onmouseleave=()=>panel.hidden=true;"
         "let clicks=0;panel.firstElementChild.onclick=()=>clicks++;</script>";
    [self loadHTML:html inView:tab url:@"https://www.bilibili.com/video/av123"];
    NSString *result = [tab stringByEvaluatingJavaScriptFromString:
        @"(()=>{const handle=window[Symbol.for('com.hhq365.tvbro.bilibili')];"
         "const move=(x,y,select=false)=>handle(document.elementFromPoint(x,y),x,y,select);"
         "if(move(520,340,true)!==true || panel.hidden)return 'direct select';"
         "move(520,316);if(panel.hidden)return 'gap';"
         "if(move(480,260,true)!==false || panel.hidden)return 'panel select';"
         "document.elementFromPoint(480,260).click();if(clicks!==1)return 'toggle';"
         "move(40,40);if(!panel.hidden)return 'leave';"
         "move(520,340);return panel.hidden?'hover':'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
    [self loadHTML:html inView:tab url:@"https://www.bilibili.com.example.org/video/av123"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"typeof window[Symbol.for('com.hhq365.tvbro.bilibili')]"], @"undefined");
}

- (void)testBilibiliVideoSelectionReusesTabForPlaybackLinks {
    BrowserStartupFixture *tab = [[BrowserStartupFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    [tab setValue:[NSURL URLWithString:@"https://search.bilibili.com/all"] forKey:@"pageURL"];
    for (NSString *href in @[@"https://www.bilibili.com/video/BV1xx411c7mD/?p=2&t=30#reply",
                             @"https://m.bilibili.com/video/av123",
                             @"https://www.bilibili.com/bangumi/play/ep321",
                             @"https://www.bilibili.com/bangumi/play/ss456/"]) {
        NSURL *url = [NSURL URLWithString:href];
        XCTAssertTrue([tab handleBilibiliSelection:url]);
        XCTAssertEqualObjects(tab.retriedRequest.URL, url);
        tab.retriedRequest = nil;
    }
    for (NSString *href in @[@"https://www.bilibili.com/video/av123/other",
                             @"https://www.bilibili.com/login",
                             @"https://www.bilibili.com.example.org/video/av123",
                             @"https://user@www.bilibili.com/video/av123",
                             @"https://www.bilibili.com:8080/video/av123",
                             @"http://www.bilibili.com/video/av123"]) {
        XCTAssertFalse([tab handleBilibiliSelection:[NSURL URLWithString:href]]);
        XCTAssertNil(tab.retriedRequest);
    }
    [tab setValue:[NSURL URLWithString:@"https://example.org/"] forKey:@"pageURL"];
    XCTAssertFalse([tab handleBilibiliSelection:[NSURL URLWithString:@"https://www.bilibili.com/video/av123"]]);
    XCTAssertNil(tab.retriedRequest);
}

- (void)testBilibiliCreatorSpaceReusesTabOnlyForProfileLinks {
    BrowserStartupFixture *tab = [[BrowserStartupFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    for (NSString *page in @[@"https://www.bilibili.com/", @"https://www.bilibili.com/video/av123",
                             @"https://search.bilibili.com/all", @"https://space.bilibili.com/42/upload/video"]) {
        [tab setValue:[NSURL URLWithString:page] forKey:@"pageURL"];
        for (NSString *href in @[@"https://space.bilibili.com/123456",
                                 @"https://space.bilibili.com/123456/?spm_id_from=333.1007#top",
                                 @"https://space.bilibili.com/123456/upload/video?keyword=a%20b&page=2",
                                 @"https://m.bilibili.com/space/123456/dynamic"]) {
            NSURL *url = [NSURL URLWithString:href];
            XCTAssertTrue([tab handleBilibiliSelection:url]);
            XCTAssertEqualObjects(tab.retriedRequest.URL.absoluteString, href);
            tab.retriedRequest = nil;
        }
    }
    for (NSString *href in @[@"https://space.bilibili.com/", @"https://space.bilibili.com/login",
                             @"https://space.bilibili.com/123abc", @"https://space.bilibili.com/123/%2Fother",
                             @"http://space.bilibili.com/123", @"https://space.bilibili.com:8080/123",
                             @"https://user@space.bilibili.com/123", @"https://space.bilibili.com.example.org/123",
                             @"https://www.bilibili.com/123", @"https://m.bilibili.com/123"]) {
        XCTAssertFalse([tab handleBilibiliSelection:[NSURL URLWithString:href]]);
        XCTAssertNil(tab.retriedRequest);
    }
    [tab setValue:[NSURL URLWithString:@"https://example.org/"] forKey:@"pageURL"];
    XCTAssertFalse([tab handleBilibiliSelection:[NSURL URLWithString:@"https://space.bilibili.com/123"]]);
    XCTAssertNil(tab.retriedRequest);
}

- (void)testBilibiliAudiblePlaybackRequiresMatchingMainFrameSelection {
    BrowserStartupFixture *tab = [[BrowserStartupFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    [tab setValue:[NSURL URLWithString:@"https://space.bilibili.com/42"] forKey:@"pageURL"];
    NSURL *video = [NSURL URLWithString:@"https://www.bilibili.com/video/av123?p=2"];
    BrowserWindowActionFixture *action = [[BrowserWindowActionFixture alloc] init];
    action.mainFrame = YES;
    action.navigationType = -1;
    NSInteger (^policyForURL)(NSURL *) = ^NSInteger(NSURL *url) {
        action.request = [NSURLRequest requestWithURL:url];
        action.autoplayPolicy = 0;
        [tab webView:nil decidePolicyForNavigationAction:action preferences:action decisionHandler:^(NSInteger policy, id prefs) {
            XCTAssertEqual(policy, 1);
            XCTAssertEqual(prefs, action);
        }];
        return action.autoplayPolicy;
    };
    XCTAssertEqual(policyForURL(video), 0);
    XCTAssertTrue([tab handleBilibiliSelection:video]);
    action.mainFrame = NO;
    XCTAssertEqual(policyForURL(video), 0);
    action.mainFrame = YES;
    XCTAssertEqual(policyForURL(video), 1);
    XCTAssertEqual(policyForURL(video), 0);
    [tab handleBilibiliSelection:video];
    XCTAssertEqual(policyForURL([NSURL URLWithString:@"https://www.bilibili.com/video/av123?p=3"]), 0);
    XCTAssertEqual(policyForURL(video), 0);
    [tab handleBilibiliSelection:video];
    [tab pauseAllMediaPlayback];
    XCTAssertEqual(policyForURL(video), 0);
    NSURL *shortURL = [NSURL URLWithString:@"https://www.bilibili.com/video/BV1xx411c7mD?p=2&t=30#reply"];
    NSURL *canonical = [NSURL URLWithString:@"https://www.bilibili.com/video/BV1xx411c7mD/?p=2&t=30#reply"];
    XCTAssertTrue([tab handleBilibiliSelection:shortURL]);
    XCTAssertEqualObjects(tab.retriedRequest.URL, canonical);
    XCTAssertEqual(policyForURL(canonical), 1);
    [tab handleBilibiliSelection:shortURL];
    action.navigationType = 3;
    XCTAssertEqual(policyForURL(canonical), 0);
    action.navigationType = -1;
    NSURL *space = [NSURL URLWithString:@"https://space.bilibili.com/456"];
    XCTAssertTrue([tab handleBilibiliSelection:space]);
    XCTAssertEqual(policyForURL(space), 0);
}

- (void)testBilibiliScriptWindowRequiresRecentMainFrameSelection {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id saved = [defaults objectForKey:@"TVBlockPopups"];
    [self addTeardownBlock:^{
        if (saved) [defaults setObject:saved forKey:@"TVBlockPopups"];
        else [defaults removeObjectForKey:@"TVBlockPopups"];
    }];
    [defaults setBool:NO forKey:@"TVBlockPopups"];
    BrowserStartupFixture *tab = [[BrowserStartupFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    NSURL *page = [NSURL URLWithString:@"https://www.bilibili.com/"];
    [tab setValue:page forKey:@"pageURL"];
    BrowserWindowActionFixture *action = [[BrowserWindowActionFixture alloc] init];
    action.mainFrame = YES;
    action.navigationType = -1;
    action.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://www.bilibili.com/video/av123"]];
    tab.delegate = action;
    void (^openWindow)(void) = ^{
        [tab webView:nil createWebViewWithConfiguration:nil forNavigationAction:action windowFeatures:nil];
    };
    XCTAssertFalse([tab handleBilibiliSelection:nil]);
    openWindow();
    XCTAssertEqualObjects(tab.retriedRequest, action.request);
    XCTAssertEqual(action.newTabRequests, 0u);
    tab.retriedRequest = nil;
    openWindow();
    XCTAssertNil(tab.retriedRequest);
    XCTAssertEqual(action.newTabRequests, 1u);

    [tab handleBilibiliSelection:nil];
    [tab cancelBilibiliSelection];
    openWindow();
    XCTAssertNil(tab.retriedRequest);
    [tab handleBilibiliSelection:nil];
    [tab setValue:@(-1) forKey:@"bilibiliWindowDeadline"];
    openWindow();
    XCTAssertNil(tab.retriedRequest);
    NSURLRequest *video = action.request;
    NSMutableURLRequest *post = [video mutableCopy];
    post.HTTPMethod = @"POST";
    action.request = post;
    [tab handleBilibiliSelection:nil];
    openWindow();
    XCTAssertNil(tab.retriedRequest);
    action.request = video;
    action.mainFrame = NO;
    [tab handleBilibiliSelection:nil];
    openWindow();
    XCTAssertNil(tab.retriedRequest);
    action.mainFrame = YES;
    [tab handleBilibiliSelection:nil];
    [tab webView:nil didStartProvisionalNavigation:nil];
    [tab setValue:page forKey:@"pageURL"];
    openWindow();
    XCTAssertNil(tab.retriedRequest);
    action.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://space.bilibili.com/42/?from=video"]];
    [tab handleBilibiliSelection:nil];
    openWindow();
    XCTAssertEqualObjects(tab.retriedRequest, action.request);
    tab.retriedRequest = nil;
    [defaults setBool:YES forKey:@"TVBlockPopups"];
    [tab handleBilibiliSelection:nil];
    openWindow();
    XCTAssertNil(tab.retriedRequest);
    action.navigationType = 0; // A clicked link is still permitted.
    [tab handleBilibiliSelection:nil];
    openWindow();
    XCTAssertEqualObjects(tab.retriedRequest, action.request);
}

- (void)testPageIconFollowsRelativeLinksAndDynamicChanges {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadHTML:@"<link rel='icon' href='site.png'>" inView:tab url:@"https://example.org/news/story"];
    XCTAssertEqualObjects([self pageIconURLStringForView:tab], @"https://example.org/news/site.png");
    [tab stringByEvaluatingJavaScriptFromString:
        @"document.head.innerHTML = \"<base href='/assets/'><link rel='shortcut icon' href='new.ico?v=2'>\""];
    XCTAssertEqualObjects([self pageIconURLStringForView:tab], @"https://example.org/assets/new.ico?v=2");
}

- (void)testRepeatedListLossBacksOffWithoutAnAlert {
    BrowserListFixture *tab = [[BrowserListFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    [self loadHTML:@"<p>Videos</p>" inView:tab url:@"https://www.youtube.com/results?search_query=demo"];
    id runtime = [tab valueForKey:@"runtimeWebView"];
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 0u);
    [tab webViewWebContentProcessDidTerminate:runtime];
    XCTAssertEqual(tab.reloadCount, 0u);
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 1u);
    [tab webViewWebContentProcessDidTerminate:runtime];
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 1u);
    XCTAssertNil(self.recoveryError);
    XCTAssertTrue(tab.waitingForListRecovery);
    // Control refreshes must not bypass the delay or schedule duplicates.
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 1u);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"reloadCount == 2"] evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertFalse(tab.waitingForListRecovery);
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 2u);
    XCTAssertNil(self.recoveryError);
}

- (void)testDelayedListRecoveryWaitsForTheActiveTabAndSurvivesOnlyItsOwnVisit {
    BrowserListFixture *tab = [[BrowserListFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    NSString *url = @"https://www.youtube.com/feed/subscriptions";
    [self loadHTML:@"<p>Videos</p>" inView:tab url:url];
    id runtime = [tab valueForKey:@"runtimeWebView"];
    [tab webViewWebContentProcessDidTerminate:runtime];
    [tab recoverYouTubePageIfNeeded];
    [tab webViewWebContentProcessDidTerminate:runtime];
    self.inactiveTab = YES;
    NSPredicate *retried = [NSPredicate predicateWithFormat:@"reloadCount > 1"];
    [self expectationForPredicate:retried evaluatedWithObject:tab handler:nil].inverted = YES;
    [self waitForExpectationsWithTimeout:1.5 handler:nil];
    XCTAssertTrue(tab.waitingForListRecovery);
    self.inactiveTab = NO;
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 2u);
    [tab webViewWebContentProcessDidTerminate:runtime];
    [self loadHTML:@"<p>New visit</p>" inView:tab url:url];
    XCTAssertFalse(tab.waitingForListRecovery);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"reloadCount > 2"]
              evaluatedWithObject:tab handler:nil].inverted = YES;
    [self waitForExpectationsWithTimeout:2.3 handler:nil];
    XCTAssertNil(self.recoveryError);
}

- (void)testListNetworkFailureRetriesOnlyTheFailedGET {
    BrowserStartupFixture *tab = [[BrowserStartupFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    id runtime = [tab valueForKey:@"runtimeWebView"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:@"https://www.youtube.com/results?search_query=demo"]];
    [request setValue:@"TVBroTest" forHTTPHeaderField:@"User-Agent"];
    [tab setValue:request forKey:@"lastRequest"];
    NSError *timeout = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut
                                      userInfo:@{NSURLErrorFailingURLErrorKey:request.URL}];
    [tab webView:runtime didStartProvisionalNavigation:nil];
    [tab webView:runtime didFailProvisionalNavigation:nil withError:timeout];
    [tab recoverYouTubePageIfNeeded];
    XCTAssertNil(tab.retriedRequest);
    XCTAssertNil(self.recoveryError);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"retriedRequest != nil"] evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects(tab.retriedRequest.URL, request.URL);
    XCTAssertEqualObjects(tab.retriedRequest.allHTTPHeaderFields, request.allHTTPHeaderFields);
    XCTAssertEqualObjects(tab.retriedRequest.HTTPMethod, @"GET");
    tab.retriedRequest = nil;
    [tab webView:runtime didStartProvisionalNavigation:nil];
    [tab webView:runtime didFailNavigation:nil withError:timeout];
    XCTAssertTrue(tab.waitingForListRecovery);
    [tab stopLoading];
    XCTAssertFalse(tab.waitingForListRecovery);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"retriedRequest != nil"]
              evaluatedWithObject:tab handler:nil].inverted = YES;
    [self waitForExpectationsWithTimeout:2.3 handler:nil];
}

- (void)testListNetworkRetryRejectsFormsOtherURLsAndPermanentErrors {
    BrowserStartupFixture *tab = [[BrowserStartupFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    id runtime = [tab valueForKey:@"runtimeWebView"];
    NSURL *list = [NSURL URLWithString:@"https://www.youtube.com/"];
    NSURL *other = [NSURL URLWithString:@"https://www.youtube.com.example.org/"];
    for (NSArray *sample in @[@[list, @"POST", list, @(NSURLErrorNetworkConnectionLost)],
                              @[list, @"GET", other, @(NSURLErrorTimedOut)],
                              @[other, @"GET", other, @(NSURLErrorTimedOut)],
                              @[list, @"GET", list, @(NSURLErrorCancelled)],
                              @[list, @"GET", list, @(NSURLErrorServerCertificateUntrusted)]]) {
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:sample[0]];
        request.HTTPMethod = sample[1];
        [tab setValue:request forKey:@"lastRequest"];
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:[sample[3] integerValue]
                                         userInfo:@{NSURLErrorFailingURLErrorKey:sample[2]}];
        [tab webView:runtime didStartProvisionalNavigation:nil];
        [tab webView:runtime didFailProvisionalNavigation:nil withError:error];
        XCTAssertFalse(tab.waitingForListRecovery);
        XCTAssertEqual(self.recoveryError, error);
    }
}

- (void)testEarlierListTimeoutCannotInterruptANewVisitToTheSameURL {
    BrowserStartupFixture *tab = [[BrowserStartupFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    id runtime = [tab valueForKey:@"runtimeWebView"];
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/"];
    [tab setValue:[NSURLRequest requestWithURL:url] forKey:@"lastRequest"];
    NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNetworkConnectionLost
                                     userInfo:@{NSURLErrorFailingURLStringErrorKey:url.absoluteString}];
    id old = [NSObject new], current = [NSObject new];
    [tab webView:runtime didStartProvisionalNavigation:old];
    [tab webView:runtime didStartProvisionalNavigation:current];
    [tab webView:runtime didFailProvisionalNavigation:old withError:error];
    XCTAssertTrue(tab.isLoading);
    XCTAssertFalse(tab.waitingForListRecovery);
    XCTAssertNil(self.recoveryError);
    [tab webView:runtime didFailProvisionalNavigation:current withError:error];
    XCTAssertTrue(tab.waitingForListRecovery);
    [tab stopLoading];
}

- (void)testRepeatedWatchLossKeepsThePlayerRecoveryLimit {
    BrowserListFixture *tab = [[BrowserListFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    [self loadHTML:@"<video></video>" inView:tab url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    for (int i = 0; i < 2; i++) {
        [tab webViewWebContentProcessDidTerminate:[tab valueForKey:@"runtimeWebView"]];
        [tab recoverYouTubePageIfNeeded];
    }
    XCTAssertEqual(tab.reloadCount, 1u);
    XCTAssertEqualObjects(self.recoveryError.domain, BrowserContentProcessErrorDomain);
}

- (void)testRecoveryBeforeFirstCommitRetriesOnlyYouTubeGET {
    BrowserStartupFixture *tab = [[BrowserStartupFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    id runtime = [tab valueForKey:@"runtimeWebView"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:@"https://www.youtube.com/feed/subscriptions"]];
    [request setValue:@"TVBroTest" forHTTPHeaderField:@"User-Agent"];
    request.HTTPMethod = @"POST";
    [tab setValue:request forKey:@"lastRequest"];
    [tab webView:runtime didStartProvisionalNavigation:nil];
    [tab webViewWebContentProcessDidTerminate:runtime];
    [tab recoverYouTubePageIfNeeded];
    XCTAssertNil(tab.retriedRequest);
    XCTAssertEqual(self.processLossCount, 0u);

    request.HTTPMethod = @"GET";
    [tab webView:runtime didStartProvisionalNavigation:nil];
    [tab webViewWebContentProcessDidTerminate:runtime];
    XCTAssertEqual(self.processLossCount, 1u);
    XCTAssertNil(tab.retriedRequest);
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqualObjects(tab.retriedRequest.URL, request.URL);
    XCTAssertEqualObjects([tab.retriedRequest valueForHTTPHeaderField:@"User-Agent"], @"TVBroTest");
}

- (void)testCompletedFormSubmissionIsNotRetriedAfterProcessLoss {
    BrowserListFixture *tab = [[BrowserListFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    [self loadHTML:@"<p>Results</p>" inView:tab url:@"https://www.youtube.com/results"];
    id runtime = [tab valueForKey:@"runtimeWebView"];
    NSMutableURLRequest *form = [NSMutableURLRequest requestWithURL:tab.pageURL];
    form.HTTPMethod = @"POST";
    form.HTTPBody = [@"query=sample" dataUsingEncoding:NSUTF8StringEncoding];
    [tab setValue:form forKey:@"lastRequest"];
    [tab webView:runtime didFinishNavigation:nil];
    XCTAssertNil([tab valueForKeyPath:@"lastRequest.HTTPBody"]);
    [tab webViewWebContentProcessDidTerminate:runtime];
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 0u);
}

- (void)testLossOnWatchPageDoesNotReloadThePreviousList {
    BrowserListFixture *tab = [[BrowserListFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    [self loadHTML:@"<p>Videos</p>" inView:tab url:@"https://www.youtube.com/"];
    id runtime = [tab valueForKey:@"runtimeWebView"];
    [tab webViewWebContentProcessDidTerminate:runtime];
    [tab recoverYouTubePageIfNeeded];
    [self loadHTML:@"<p>Videos</p>" inView:tab url:@"https://www.youtube.com/"];
    [tab stringByEvaluatingJavaScriptFromString:@"history.pushState({},'', '/watch?v=d1cjv4So_Ys')"];
    NSURL *watch = [NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    NSPredicate *committed = [NSPredicate predicateWithFormat:@"pageURL == %@", watch];
    [self expectationForPredicate:committed evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    [tab webViewWebContentProcessDidTerminate:runtime];
    XCTAssertNil(tab.pageURL);
    XCTAssertEqualObjects([tab valueForKeyPath:@"lastRequest.URL"], watch);
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 2u);
    XCTAssertNil(self.recoveryError);
}

- (void)testEmbeddedLossNotifiesOwnerWithoutReloadingTheTab {
    BrowserListFixture *embed = [[BrowserListFixture alloc] initForEmbeddedPlaybackWithUserAgent:@"TVBroTest"];
    embed.delegate = self;
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    [embed webViewWebContentProcessDidTerminate:[embed valueForKey:@"runtimeWebView"]];
    XCTAssertEqual(self.processLossCount, 1u);
    XCTAssertNil(embed.pageURL);
    [embed recoverYouTubePageIfNeeded];
    XCTAssertEqual(embed.reloadCount, 0u);
}

- (void)testOnlyAnEmptyForegroundDocumentTriggersRecovery {
    NSMutableArray<BrowserListFixture *> *tabs = [NSMutableArray array];
    for (NSString *body in @[@"<video></video>", @"<div role='dialog'>Sign in</div>", @"", @""]) {
        BrowserListFixture *tab = [[BrowserListFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
        tab.delegate = self;
        // Unlike the app, the offline runner hosts its fixtures offscreen.
        NSString *html = [@"<script>Object.defineProperty(document,'hidden',{value:false})</script><body>"
            stringByAppendingString:body];
        [self loadHTML:html inView:tab url:@"https://www.youtube.com/"];
        BOOL active = tabs.count != 2;
        [tab checkForEmptyYouTubePageWhileActive:^BOOL{ return active; }];
        [tabs addObject:tab];
    }
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"reloadCount == 1"]
              evaluatedWithObject:tabs.lastObject handler:nil];
    [self waitForExpectationsWithTimeout:20 handler:nil];
    XCTAssertEqualObjects([tabs valueForKey:@"reloadCount"], (@[@0, @0, @0, @1]));
}

- (void)testNavigatingAwayCancelsPendingListRecovery {
    BrowserListFixture *tab = [[BrowserListFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    tab.delegate = self;
    [self loadHTML:@"<p>Videos</p>" inView:tab url:@"https://www.youtube.com/"];
    [tab webViewWebContentProcessDidTerminate:[tab valueForKey:@"runtimeWebView"]];
    [self loadHTML:@"<p>New page</p>" inView:tab url:@"https://www.youtube.com/feed/subscriptions"];
    [tab recoverYouTubePageIfNeeded];
    XCTAssertEqual(tab.reloadCount, 0u);
}

- (void)testYouTubeTextSizeFollowsNewTitlesAndCommentsWithoutScalingMedia {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:
        @"<!doctype html><style>html{font-size:10px}h3,#video-title,h3 span{font:16px/22px sans-serif}"
         ".ytLockupMetadataViewModelTitle{max-height:44px}"
         "#content-text,#content-text span{font:14px/20px sans-serif}#thumbnail{width:24em}#movie_player{height:36rem}</style>"
         "<yt-attributed-string></yt-attributed-string>"
         "<ytd-browse page-subtype=home><ytd-rich-grid-renderer><div id=contents>"
         "<ytd-rich-item-renderer><div id=thumbnail></div><yt-lockup-view-model>"
         "<h3><a class=ytLockupMetadataViewModelTitle href='/watch?v=d1cjv4So_Ys'><span>First</span></a></h3>"
         "</yt-lockup-view-model></ytd-rich-item-renderer></div></ytd-rich-grid-renderer></ytd-browse>"
         "<div id=movie_player></div>"
         "<script>Object.defineProperty(document.querySelector('yt-attributed-string'),'style',{value:Symbol()});"
         "const metrics=()=>[...document.querySelectorAll('h3 span,#video-title,#content-text span')].map(el=>{"
            "const s=getComputedStyle(el);return s.fontSize+'/'+s.lineHeight"
         "}).join(',');"
         "const media=()=>[document.querySelector('#thumbnail').offsetWidth,document.querySelector('#movie_player').offsetHeight].join();"
         "const before=media()</script>" inView:page url:@"https://www.youtube.com/"];
    [page updateTextFontSize:150];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"metrics()"], @"24px/33px");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"getComputedStyle(document.querySelector('h3 a')).maxHeight"], @"66px");
    // YouTube appends cards and comments after the initial navigation finishes.
    [page stringByEvaluatingJavaScriptFromString:
        @"document.querySelector('#contents').insertAdjacentHTML('beforeend',"
         "'<ytd-rich-item-renderer><yt-formatted-string id=video-title>Later</yt-formatted-string></ytd-rich-item-renderer>');"
         "history.pushState({},'', '/watch?v=d1cjv4So_Ys');"
         "document.body.insertAdjacentHTML('beforeend','<ytd-comments><ytd-comment-view-model>"
         "<yt-attributed-string id=content-text><span>Reply</span></yt-attributed-string></ytd-comment-view-model></ytd-comments>')"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"metrics()"], @"24px/33px,24px/33px,21px/30px");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"media()===before"], @"1");
    [page updateTextFontSize:50];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"metrics()"], @"8px/11px,8px/11px,7px/10px");
    [page updateTextFontSize:100];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"metrics()"], @"16px/22px,16px/22px,14px/20px");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"getComputedStyle(document.querySelector('h3 a')).maxHeight"], @"44px");
}

- (void)testBilibiliTextSizeFollowsNewHomeFeedCards {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:
        @"<!doctype html><style>.bili-video-card{--title-font-size:15px;--title-line-height:22px;"
         "--subtitle-font-size:13px;--subtitle-line-height:17px}"
         ".bili-video-card__info--tit{font-size:var(--title-font-size);line-height:var(--title-line-height);"
         "height:calc(var(--title-line-height) * 2)}"
         ".bili-video-card__info--bottom{font-size:var(--subtitle-font-size);line-height:var(--subtitle-line-height)}"
         "nav{font-size:16px}.cover{width:312px;height:176px}</style><nav>Home</nav>"
         "<main class=bili-feed4-layout><div class=bili-feed-card><div class=bili-video-card>"
         "<div class=bili-video-card__wrap><div class=cover></div>"
         "<div class=bili-video-card__info><div class=bili-video-card__info--right>"
         "<h3 class=bili-video-card__info--tit><a>Title</a></h3>"
         "<div class=bili-video-card__info--bottom><a class=bili-video-card__info--owner>"
         "<span class=bili-video-card__info--author>Author</span><span class=bili-video-card__info--date>Date</span>"
         "</a></div></div></div></div></div></div></main>"
         "<script>const feed=document.querySelector('main'),card=feed.innerHTML;"
         "const layout=()=>[getComputedStyle(document.querySelector('nav')).fontSize,"
            "feed.querySelector('.cover').offsetWidth,feed.querySelector('.cover').offsetHeight].join(',');"
         "const metrics=()=>[...feed.children].map(row=>{"
            "const text=[...row.querySelectorAll('h3 a,span')].map(el=>{"
                "const s=getComputedStyle(el);return s.fontSize+'/'+s.lineHeight"
            "});return [...text,row.querySelector('h3').offsetHeight].join(',')"
         "}).join('|')</script>" inView:page url:@"https://www.bilibili.com/"];
    [page updateTextFontSize:150];
    NSString *large = @"22.5px/33px,19.5px/25.5px,19.5px/25.5px,66";
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"metrics()"], large);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"layout()"], @"24px,312,176");
    // Append the original markup without copying any inline sizes from the first card.
    [page stringByEvaluatingJavaScriptFromString:@"feed.insertAdjacentHTML('beforeend',card)"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"metrics()"],
                          ([@[large, large] componentsJoinedByString:@"|"]));
    [page updateTextFontSize:200];
    NSString *largest = @"30px/44px,26px/34px,26px/34px,88";
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"metrics()"],
                          ([@[largest, largest] componentsJoinedByString:@"|"]));
    [page updateTextFontSize:100];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"layout()"], @"16px,312,176");
    NSString *original = @"15px/22px,13px/17px,13px/17px,44";
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"metrics()"],
                          ([@[original, original] componentsJoinedByString:@"|"]));
}

- (void)testTextSizeSkipsCustomElementsWithShadowedStyle {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<!doctype html><custom-icon></custom-icon><p style='font-size:20px'>Text</p>"
                    "<script>Object.defineProperty(document.querySelector('custom-icon'),'style',{value:Symbol()})</script>"
             inView:page url:@"https://example.org/"];
    [page updateTextFontSize:150];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"getComputedStyle(document.querySelector('p')).fontSize"], @"30px");
    [page updateTextFontSize:100];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"document.querySelector('p').style.fontSize"], @"20px");
}

- (NSString *)videoGridFixture {
    return @"<!doctype html><style>"
        "#contents{display:flex;flex-wrap:wrap;width:1200px;--ytd-rich-grid-items-per-row:3}"
        "ytd-rich-item-renderer,.placeholder{width:calc(100% / var(--ytd-rich-grid-items-per-row) - 16px);height:100px;margin:0 8px}"
        "ytd-rich-item-renderer:nth-child(3n+1){margin-left:0}"
        "</style><ytd-browse><ytd-rich-grid-renderer><div id=contents></div></ytd-rich-grid-renderer></ytd-browse>"
        "<script>const grid=document.getElementById('contents');"
        "const card='<ytd-rich-item-renderer></ytd-rich-item-renderer>';"
        "grid.innerHTML=card.repeat(12);"
        "function columns(){return [...grid.children].filter(item=>item.offsetTop===grid.firstChild.offsetTop).length}"
        "</script>";
}

- (void)testYouTubeColumnPickerReflowsExistingAndNewCardsWithoutReloading {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:self.videoGridFixture inView:page url:@"https://www.youtube.com/@example/videos"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"columns()"], @"3");
    [page stringByEvaluatingJavaScriptFromString:@"const firstVideo=grid.firstChild"];
    for (NSInteger n = 2; n <= 6; n++) {
        BrowserSetYouTubeColumnCount(n);
        [page updateYouTubeColumns];
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"columns()"], @(n).stringValue);
    }
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"grid.insertAdjacentHTML('beforeend',card.repeat(6));"
         "grid.firstChild===firstVideo && grid.children[12].offsetLeft===firstVideo.offsetLeft && "
         "grid.children[12].offsetTop===grid.children[17].offsetTop"], @"1");
    BrowserSetYouTubeColumnCount(0);
    [page updateYouTubeColumns];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"columns()"], @"3");
    XCTAssertEqual(page.zoomPercent, 100);
}

- (void)testYouTubeColumnsFollowNavigationAndExcludePlayback {
    BrowserSetYouTubeColumnCount(4);
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:self.videoGridFixture inView:page url:@"https://www.youtube.com/"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"columns()"], @"4");
    for (NSString *path in @[@"/watch?v=d1cjv4So_Ys", @"/feed/subscriptions"]) {
        [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"history.pushState({},'', '%@')", path]];
        NSString *expected = [path hasPrefix:@"/watch"] ? @"3" : @"4";
        NSPredicate *updated = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            return [[page stringByEvaluatingJavaScriptFromString:@"columns()"] isEqualToString:expected];
        }];
        [self expectationForPredicate:updated evaluatedWithObject:page handler:nil];
        [self waitForExpectationsWithTimeout:3 handler:nil];
    }
    [self loadHTML:self.videoGridFixture inView:page url:@"https://www.youtube.com.example.org/"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"columns()"], @"3");
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:self.videoGridFixture inView:embed url:@"https://www.youtube.com/"];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:@"columns()"], @"3");
}

- (void)testYouTubeHomeFillsRowsAroundShelvesAsMoreVideosArrive {
    BrowserSetYouTubeColumnCount(3);
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:self.videoGridFixture inView:page url:@"https://www.youtube.com/"];
    [page stringByEvaluatingJavaScriptFromString:
        @"const browse=grid.closest('ytd-browse');browse.setAttribute('page-subtype','home');"
         "grid.style.setProperty('--ytd-rich-grid-items-per-row','4');"
         "const shelf='<ytd-rich-section-renderer style=\"width:100%;height:90px\"></ytd-rich-section-renderer>';"
         "grid.innerHTML=card.repeat(4)+shelf+card.repeat(4)+shelf;"
         "const section=grid.children[4];"
         "function rows(){"
           "const counts=new Map();"
           "for(const el of grid.querySelectorAll('ytd-rich-item-renderer')){"
             "counts.set(el.offsetTop,(counts.get(el.offsetTop)||0)+1);"
           "}"
           "return [...counts.values()].join(',');"
         "}"];
    // Only the tail can be incomplete while the next batch is pending.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"rows()"], @"3,3,2");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"grid.insertAdjacentHTML('beforeend',card.repeat(4));rows()"], @"3,3,3,3");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"grid.children[4]===section && section.offsetWidth===grid.offsetWidth && "
         "grid.children[6].offsetTop<section.offsetTop && grid.children[7].offsetTop>section.offsetTop"], @"1");
    // Date groups in Subscriptions must not exchange videos with each other.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"browse.setAttribute('page-subtype','subscriptions');rows()"], @"3,1,3,1,3,1");
    [page stringByEvaluatingJavaScriptFromString:@"browse.setAttribute('page-subtype','home')"];
    NSArray *layouts = @[@"2,2,2,2,2,2", @"3,3,3,3", @"4,4,4", @"5,5,2", @"6,6"];
    for (NSInteger count = 2; count <= 6; count++) {
        BrowserSetYouTubeColumnCount(count);
        [page updateYouTubeColumns];
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"rows()"], layouts[count - 2]);
    }
    BrowserSetYouTubeColumnCount(0);
    [page updateYouTubeColumns];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"rows()"], @"4,4,4");
}

- (void)testYouTubeLoadingRowsMatchVideoColumnsDuringScrolling {
    BrowserSetYouTubeColumnCount(3);
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:self.videoGridFixture inView:page url:@"https://www.youtube.com/"];
    // Home defaults to four columns. YouTube adds placeholders only when
    // the next batch is requested, after TV Bro has applied the preference.
    [page stringByEvaluatingJavaScriptFromString:
        @"grid.closest('ytd-browse').setAttribute('page-subtype','home');"
         "grid.style.setProperty('--ytd-rich-grid-items-per-row','4');"
         "const loading=document.createElement('div');"
         "loading.style.cssText='width:100%;display:flex;flex-wrap:wrap';"
         "grid.append(loading);"
         "function placeholders(kind){"
           "loading.id=kind?'':'ghost-cards';"
           "loading.innerHTML=('<div class=\"placeholder '+kind+'\"></div>').repeat(12);"
           "return [...loading.children].filter(el=>el.offsetTop===loading.firstChild.offsetTop).length"
         "}"];
    for (NSString *kind in @[@"", @"ytdGhostGridViewModelGhostCardLayout", @"ytdGhostGridRendererGhostCard",
                             @"ghost-card ytd-ghost-grid-renderer"]) {
        NSString *measure = [NSString stringWithFormat:@"placeholders('%@')", kind];
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:measure], @"3", @"%@", kind);
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
            @"loading.firstChild.offsetWidth===grid.firstChild.offsetWidth && "
             "loading.children[2].offsetLeft===grid.children[2].offsetLeft"], @"1");
    }
    for (NSInteger n = 2; n <= 6; n++) {
        BrowserSetYouTubeColumnCount(n);
        [page updateYouTubeColumns];
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"placeholders('ytdGhostGridViewModelGhostCardLayout')"],
                              @(n).stringValue);
    }
    BrowserSetYouTubeColumnCount(0);
    [page updateYouTubeColumns];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"columns()"], @"4");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"placeholders('ytdGhostGridRendererGhostCard')"], @"4");
}

- (void)testYouTubeScrollOnlyDefersNewListThumbnails {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    NSString *html = @"<meta http-equiv='Content-Security-Policy' content=\"img-src 'none'\">"
                      "<ytd-rich-item-renderer><img id='thumb' style='position:absolute;top:9000px'></ytd-rich-item-renderer>"
                      "<img id='other'>";
    NSString *assign = @"(()=>{const url='https://i.ytimg.com/vi/d1cjv4So_Ys/hq720.jpg';"
                         "window.dispatchEvent(new Event('scroll'));"
                         "document.getElementById('thumb').src=url;document.getElementById('other').src=url;"
                         "return [!!document.getElementById('thumb').src,!!document.getElementById('other').src].join(',')})()";
    [self loadHTML:html inView:tab url:@"https://www.youtube.com/results?search_query=demo"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:assign], @"false,true");
    // A recycled card's replacement URL must win over its queued thumbnail.
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"(()=>{const img=document.getElementById('thumb');img.src='/new.png';return img.src})()"],
        @"https://www.youtube.com/new.png");
    for (NSString *url in @[@"https://www.youtube.com/watch?v=d1cjv4So_Ys",
                            @"https://www.youtube.com.example.org/results"]) {
        [self loadHTML:html inView:tab url:url];
        XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:assign], @"true,true");
    }
}

- (void)testYouTubeScrollDefersLateOffscreenBatchUntilVisible {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadHTML:@"<meta http-equiv='Content-Security-Policy' content=\"img-src 'none'\">"
          "<style>img{width:100px;height:60px;position:absolute;top:9000px}</style><body>"
        inView:tab url:@"https://www.youtube.com/"];
    [tab stringByEvaluatingJavaScriptFromString:
        @"const setter=()=>Object.getOwnPropertyDescriptor(HTMLImageElement.prototype,'src').set;"
         "const original=setter(),url='https://i.ytimg.com/vi/d1cjv4So_Ys/hq720.jpg';"
         "window.dispatchEvent(new Event('scroll'));"
         "setTimeout(()=>{"
            "document.body.insertAdjacentHTML('beforeend','<ytd-rich-item-renderer><img></ytd-rich-item-renderer>'.repeat(24));"
            "for(const img of document.images)img.src=url;"
            "document.images[0].style.top='20px';"
         "},600)"];
    NSPredicate *loaded = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[tab stringByEvaluatingJavaScriptFromString:
            @"document.images.length===24 && document.images[0].src===url"] isEqual:@"1"];
    }];
    [self expectationForPredicate:loaded evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"[...document.images].slice(1).every(img=>!img.src)"], @"1");
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/watch?v=d1cjv4So_Ys');"
         "dispatchEvent(new Event('yt-navigate-finish'));setter()===original"], @"1");
}

- (void)testHomeMemoryWarningDefersNewCoversBeforeScrollingAndReleasesSetterOnNavigation {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<meta name=viewport content='width=device-width,initial-scale=1'>"
          "<meta http-equiv='Content-Security-Policy' content=\"img-src 'none'\">"
          "<style>img{width:120px;height:80px;position:absolute;top:10px}#far{top:9000px}</style>"
          "<ytd-rich-item-renderer><img><img id=far></ytd-rich-item-renderer>"
         inView:page url:@"https://www.youtube.com/"];
    [page stringByEvaluatingJavaScriptFromString:
        @"const setter=()=>Object.getOwnPropertyDescriptor(HTMLImageElement.prototype,'src').set;"
         "const original=setter(),[near,far]=document.images,url='https://i.ytimg.com/vi/d1cjv4So_Ys/hq720.jpg'"];
    [page handleMemoryWarning];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"near.src=url;far.src=url;setter()!==original && !far.src"], @"1");
    NSPredicate *loaded = [NSPredicate predicateWithBlock:^BOOL(NSString *name, NSDictionary *bindings) {
        NSString *script = [name stringByAppendingString:@".src===url"];
        return [[page stringByEvaluatingJavaScriptFromString:script] boolValue];
    }];
    [self expectationForPredicate:loaded evaluatedWithObject:@"near" handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"far.style.top='100px';!far.src && scrollY===0"], @"1");
    [self expectationForPredicate:loaded evaluatedWithObject:@"far" handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/watch?v=d1cjv4So_Ys');"
         "dispatchEvent(new Event('yt-navigate-finish'));setter()===original"], @"1");
}

- (void)testYouTubeHomeRestoresDistantVideoCardsWithoutMovingLaterRows {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<!doctype html><meta name=viewport content='width=device-width,initial-scale=1'>"
          "<style>body{margin:0}ytd-browse,ytd-rich-grid-renderer,ytd-rich-item-renderer,"
          "ytd-rich-section-renderer,yt-lockup-view-model,a{display:block}a{height:160.5px}"
          "#contents.narrow{width:600px}#contents.narrow a{height:178.25px}</style>"
          "<ytd-browse page-subtype=home><ytd-rich-grid-renderer><div id=contents>"
          "<ytd-rich-item-renderer><yt-lockup-view-model><a href='/watch?v=d1cjv4So_Ys'>Video</a>"
          "</yt-lockup-view-model></ytd-rich-item-renderer>"
          "<ytd-rich-section-renderer><a href='/feed/subscriptions'>Shelf</a></ytd-rich-section-renderer>"
          "</div></ytd-rich-grid-renderer></ytd-browse>" inView:page url:@"https://www.youtube.com/"];
    // The link alone determines the card height. A collapsed row would shift every later video.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const feed=document.getElementById('contents'),[first,shelf]=feed.children;"
         "feed.insertAdjacentHTML('beforeend',first.outerHTML.repeat(80));"
         "const added=feed.children[2],later=feed.children[45],topBefore=later.offsetTop;"
         "const rendered=card=>!!card.querySelector('a')?.getClientRects().length;"
         "const intact=h=>first.getBoundingClientRect().height===h && added.getBoundingClientRect().height===h && "
             "first.nextElementSibling===shelf && shelf.nextElementSibling===added && rendered(shelf);"
         "rendered(first) && rendered(added) && intact(160.5)"], @"1");
    NSPredicate *ready = [NSPredicate predicateWithBlock:^BOOL(NSString *script, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:script] isEqual:@"1"];
    }];
    [page stringByEvaluatingJavaScriptFromString:@"scrollTo(0,topBefore)"];
    [self expectationForPredicate:ready evaluatedWithObject:
        @"scrollY>6000 && !rendered(first) && !rendered(added) && rendered(later)" handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"intact(160.5) && later.offsetTop===topBefore"], @"1");
    // Changing the guide width must invalidate heights measured at the old card width.
    [page stringByEvaluatingJavaScriptFromString:@"feed.classList.add('narrow')"];
    [self expectationForPredicate:ready evaluatedWithObject:@"!rendered(first) && !rendered(added) && intact(178.25)" handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    [page stringByEvaluatingJavaScriptFromString:@"scrollTo(0,0)"];
    [self expectationForPredicate:ready evaluatedWithObject:
        @"!scrollY && rendered(first) && rendered(added) && !rendered(later) && rendered(feed.lastElementChild)" handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"intact(178.25) && first.querySelector('a').getAttribute('href')==='/watch?v=d1cjv4So_Ys'"], @"1");
}

- (void)testYouTubeHomeReleasesDistantCoversAndRestoresOnlyUnchangedCards {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<meta name=viewport content='width=device-width,initial-scale=1'>"
          "<meta http-equiv='Content-Security-Policy' content=\"img-src 'none'\">"
          "<style>img{width:320px;height:180px}section{position:absolute;top:8500px}</style>"
          "<ytd-browse page-subtype=home><section><ytd-rich-item-renderer><img><img><img></ytd-rich-item-renderer>"
          "<img><ytd-rich-item-renderer><yt-lockup-view-model><img></yt-lockup-view-model></ytd-rich-item-renderer>"
          "<img></section></ytd-browse>" inView:page url:@"https://www.youtube.com/"];
    // Simulate completed thumbnail requests without sending traffic to YouTube.
    [page stringByEvaluatingJavaScriptFromString:
        @"const [cover,reused,avatar,other,channel,account]=document.images, row=document.querySelector('section');"
         "const url='https://i.ytimg.com/vi/d1cjv4So_Ys/hq720.jpg';"
         "const icon='https://yt3.ggpht.com/example';"
         "for(const img of document.images){img.src=(img===account||img===channel)?icon:img===avatar?'/avatar.jpg':url;"
            "img.dispatchEvent(new Event('load'))}"];
    NSPredicate *test = [NSPredicate predicateWithBlock:^BOOL(NSString *script, NSDictionary *bindings) {
        return [[page stringByEvaluatingJavaScriptFromString:script] isEqual:@"1"];
    }];
    [self expectationForPredicate:test evaluatedWithObject:@"!cover.src && !reused.src && !channel.src" handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"avatar.src.endsWith('/avatar.jpg') && other.src===url && account.src===icon && row.offsetTop===8500"], @"1");
    // Changing the cover without moving its row must release the new image too.
    [page stringByEvaluatingJavaScriptFromString:
        @"const updated=url+'?v=2';cover.src=updated;cover.dispatchEvent(new Event('load'))"];
    [self expectationForPredicate:test evaluatedWithObject:@"!cover.src" handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    [page stringByEvaluatingJavaScriptFromString:@"reused.src='/new.jpg';row.style.top='20px'"];
    [self expectationForPredicate:test evaluatedWithObject:@"cover.src===updated && channel.src===icon" handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"reused.src.endsWith('/new.jpg') && cover.isConnected"], @"1");
}

- (void)testYouTubeScrollSkipsPassingCardsButLoadsSettledThumbnails {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    NSString *html = @"<meta http-equiv='Content-Security-Policy' content=\"img-src 'none'\">"
                      "<style>img{width:100px;height:60px;position:absolute;top:20px}</style>"
                      "<ytd-rich-item-renderer><img></ytd-rich-item-renderer>"
                      "<ytd-playlist-video-renderer><img style='left:150px'></ytd-playlist-video-renderer>";
    [self loadHTML:html inView:tab url:@"https://www.youtube.com/playlist?list=demo"];
    // Keep scrolling while one card passes through the viewport and one stays.
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"const [passing,staying]=document.images;"
         "const swipe=()=>window.dispatchEvent(new Event('scroll'));"
         "swipe();const timer=setInterval(swipe,60);"
         "const url='https://i.ytimg.com/vi/d1cjv4So_Ys/hq720.jpg';"
         "passing.src=url;staying.src=url;"
         "const observer=new IntersectionObserver(([entry])=>{"
             "if(!entry.isIntersecting)return;"
             "observer.disconnect();passing.style.top='9000px';"
         "});observer.observe(passing);"
         "!passing.src && !staying.src"], @"1");
    NSPredicate *loaded = [NSPredicate predicateWithBlock:^BOOL(NSString *image, NSDictionary *bindings) {
        return [[tab stringByEvaluatingJavaScriptFromString:[image stringByAppendingString:@".src===url"]] isEqual:@"1"];
    }];
    [self expectationForPredicate:loaded evaluatedWithObject:@"staying" handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"clearInterval(timer);passing.style.top='20px';passing.hasAttribute('src')"], @"0");
    [self expectationForPredicate:loaded evaluatedWithObject:@"passing" handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
}

- (void)testPageIconFallbackUsesPageOriginAndSkipsBlankTab {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    XCTAssertNil([self pageIconURLStringForView:tab]);
    [self loadHTML:@"<base href='https://cdn.example.org/assets/'>" inView:tab url:@"https://example.org:8443/news/story"];
    XCTAssertEqualObjects([self pageIconURLStringForView:tab], @"https://example.org:8443/favicon.ico");
}

- (void)loadPlayerFixture:(BrowserWebView *)view url:(NSString *)url {
    NSString *html = @"<!doctype html><ytd-ad-slot-renderer>Ad</ytd-ad-slot-renderer>"
        "<div id='movie_player'><video></video><button class='ytp-skip-ad-button' onclick='clicks++'>Skip</button></div>"
        "<script>let clicks=0;const player=document.querySelector('#movie_player'),btn=document.querySelector('button');"
        "function tick(){document.querySelector('video').dispatchEvent(new Event('timeupdate'));return clicks}</script>";
    [self loadHTML:html inView:view url:url];
}

- (void)testYouTubeWatchPlayerIsHiddenBeforeFirstPaintWithoutBlockingAds {
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"TVBlockAds"];
    BrowserWebView *tab = [self webViewForPlayback:NO];
    // Sample during parsing so a mask applied after navigation finishes cannot pass.
    NSString *html = @"<!doctype html><div id='movie_player' style='width:640px;height:360px'>Playback error</div>"
        "<script>function measure(){const p=document.getElementById('movie_player'),r=p.getBoundingClientRect();"
        "return [getComputedStyle(p).opacity,r.width,r.height].join(',')}"
        "window.firstMeasurement=measure()</script>";
    [self loadHTML:html inView:tab url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:@"window.firstMeasurement"], @"0,640,360");
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"const p=document.getElementById('movie_player');p.replaceWith(p.cloneNode(true));measure()"], @"0,640,360");
}

- (void)testYouTubeMeasuresTheWatchColumnInsteadOfTheTemporaryPlayer {
    BrowserWebView *page = [self webViewForPlayback:NO];
    NSString *html = @"<!doctype html><div id='masthead-container' style='position:fixed;top:0;height:56px'></div>"
        "<div id='player'><div id='player-wrap'><div id='player-api'>"
        "<div id='movie_player' style='width:720px;height:405px;margin:auto'></div></div></div></div>"
        "<ytd-miniplayer><div id='movie_player' style='width:320px;height:180px'></div></ytd-miniplayer>"
        "<ytd-video-preview><div id='movie_player' style='width:280px;height:160px'></div></ytd-video-preview>"
        "<ytd-watch-flexy video-id='YE7VzlLtp-4'><div id='player-container-inner' style='width:800px;height:450px'></div></ytd-watch-flexy>";
    [self loadHTML:html inView:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const id='d1cjv4So_Ys',box=()=>window[Symbol.for('com.hhq365.tvbro.watchFrame')](id),"
         "p=document.querySelector('#movie_player'),wrap=document.querySelector('#player-wrap');"
         "p.getPlayerResponse=()=>({videoDetails:{videoId:id,lengthSeconds:'180'},"
             "playerConfig:{playbackStartConfig:{startSeconds:41}}});"
         "const start=window[Symbol.for('com.hhq365.tvbro.watchPlayer')](id);"
         "[box()===null,getComputedStyle(wrap).opacity,start.seconds].join(',')"], @"true,0,41");
    // The column can be laid out before YouTube reparents the player into it.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const watch=document.createElement('ytd-watch-flexy'),slot=document.createElement('div');"
         "watch.setAttribute('video-id',id);slot.id='player-container-inner';"
         "slot.style.cssText='position:absolute;left:16px;top:68px;width:640px;height:360px';"
         "watch.append(slot);document.body.append(watch);"
         "const first=box();[...first.slice(0,4),first[5]].join(',')"], @"16,68,640,360,56");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"p.style.cssText='width:100%;height:100%';slot.append(p);"
         "const same=box().join()===first.join();slot.style.width='560px';"
         "[same,box()[2]].join(',')"], @"true,560");
}

- (void)testYouTubeMobileLayoutCanUseACenteredPlayer {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<div id='player-container-id' style='margin:auto;width:320px;height:180px'></div>"
            inView:page url:@"https://m.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const box=window[Symbol.for('com.hhq365.tvbro.watchFrame')]('d1cjv4So_Ys');"
         "box[0]>0&&box[2]===320&&box[3]===180"], @"1");
}

- (void)testYouTubeLogoReturnKeepsOldWatchAndMiniPlayerCovered {
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"TVBlockAds"];
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<ytd-watch-flexy video-id='d1cjv4So_Ys'><div id='player-container-inner'>"
        "<div id='movie_player' class='ad-showing' style='width:640px;height:360px'>"
        "<video></video><div class='video-ads'>Old frame</div></div></div></ytd-watch-flexy>"
        "<ytd-miniplayer></ytd-miniplayer><ytd-video-preview></ytd-video-preview>"
        inView:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    // The URL observer runs before yt-navigate-finish. The previous page still occupies its full box.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const cover=window[Symbol.for('com.hhq365.tvbro.watchCover')],p=document.querySelector('#movie_player'),"
         "slot=p.parentElement,mini=document.querySelector('ytd-miniplayer'),preview=document.querySelector('ytd-video-preview');"
         "cover(true);history.pushState({},'', '/');cover();"
         "[p.offsetWidth,getComputedStyle(p).opacity,getComputedStyle(slot).opacity,getComputedStyle(p).pointerEvents].join(',')"],
         @"640,0,0,none");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"mini.append(p);slot.append(p.cloneNode(true));preview.append(p.cloneNode(true));"
         "dispatchEvent(new Event('yt-navigate-finish'));"
         "[mini,slot.firstChild,preview.firstChild].map(el=>getComputedStyle(el).opacity).join(',')"], @"0,0,1");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/@channel/featured');cover();"
         "[mini,slot.firstChild].map(el=>getComputedStyle(el).opacity).join(',')"], @"1,1");
}

- (void)testStagedWatchPageGetsOneForegroundAttemptAfterTheCoverTimesOut {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadPlayerFixture:tab url:@"https://www.youtube.com/"];
    // Fire the document's timer before the tab is selected, then the new
    // foreground timer while no usable slot is available.
    NSString *states = [tab stringByEvaluatingJavaScriptFromString:
        @"const cover=window[Symbol.for('com.hhq365.tvbro.watchCover')],"
         "watch=window[Symbol.for('com.hhq365.tvbro.watchPlayer')],id='d1cjv4So_Ys';"
         "const schedule=window.setTimeout;let expire;"
         "window.setTimeout=(cb,ms)=>{if(ms===10000){expire=cb;return 0}return schedule(cb,ms)};"
         "history.pushState({},'','/watch?v='+id);cover();expire();"
         "const staged=cover('expired');watch(id);"
         "const foreground=getComputedStyle(player).opacity;expire();"
         "window.setTimeout=schedule;"
         "[staged,foreground,cover('expired'),watch(id),getComputedStyle(player).opacity].join(',')"];
    XCTAssertEqualObjects(states, @"false,0,true,page,1");
}

- (void)testYouTubeWatchMaskLeavesOtherPlayersVisible {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    NSString *state = @"const v=player.querySelector('video');v.dispatchEvent(new Event('play'));"
                       "[getComputedStyle(player).opacity,v.muted].join(',')";
    for (NSString *url in @[@"https://www.youtube.com.example.org/watch?v=d1cjv4So_Ys",
                            @"https://www.youtube.com/watch?v=short",
                            @"https://www.youtube.com/results?search_query=demo",
                            @"https://www.youtube.com/embed/d1cjv4So_Ys"]) {
        [self loadPlayerFixture:tab url:url];
        XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:state], @"1,false", @"%@", url);
    }
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadPlayerFixture:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:state], @"1,false");
}

- (void)testYouTubeWatchCoverMutesReplacementMediaAndRestoresPageAudio {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const original=player.querySelector('video');original.dispatchEvent(new Event('play'));"
         "[getComputedStyle(player).opacity,original.muted].join(',')"], @"0,true");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const replacement=document.createElement('video'),silent=document.createElement('video');"
         "silent.muted=true;player.replaceChildren(replacement,silent);"
         "replacement.dispatchEvent(new Event('playing'));silent.dispatchEvent(new Event('play'));"
         "const card=document.createElement('ytd-video-preview'),preview=document.createElement('video');"
         "card.append(preview);player.append(card);preview.dispatchEvent(new Event('play'));"
         "[replacement.muted,silent.muted,preview.muted].join(',')"], @"true,true,false");
    [page restoreYouTubePageForVideoID:@"d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"replacement.dispatchEvent(new Event('playing'));"
         "[getComputedStyle(player).opacity,replacement.muted,silent.muted].join(',')"], @"1,false,true");
}

- (void)testYouTubeWatchMutesBeforePlayAndBlocksImmediateUnmute {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    // Inspect a fresh element in the same task, before WebKit can dispatch
    // play or volumechange. YouTube also writes muted=false after takeover.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const v=document.createElement('video');player.replaceChildren(v);"
         "const started=v.play();started.catch(()=>{});const atPlay=v.muted;"
         "v.muted=false;const first=v.muted;"
         "window[Symbol.for('com.hhq365.tvbro.watchCover')](true);"
         "v.muted=false;[atPlay,first,v.muted].join()"], @"true,true,true");
    [page restoreYouTubePageForVideoID:@"d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const restored=v.muted;v.muted=true;v.muted=false;v.play().catch(()=>{});"
         "[restored,v.muted].join()"], @"false,false");
}

- (void)testYouTubeWatchMuteFollowsPagePreferenceAcrossNavigation {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:@"https://www.youtube.com/results?search_query=demo"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const v=player.querySelector('video');v.muted=false;const list=v.muted;"
         "history.pushState({},'', '/watch?v=d1cjv4So_Ys');v.muted=false;const first=v.muted;"
         "v.muted=true;window[Symbol.for('com.hhq365.tvbro.watchPlayer')]('d1cjv4So_Ys',true);"
         "const fallback=v.muted;history.pushState({},'', '/watch?v=YE7VzlLtp-4');"
         "v.muted=false;const second=v.muted;"
         "window[Symbol.for('com.hhq365.tvbro.watchPlayer')]('YE7VzlLtp-4',true);"
         "[list,first,fallback,second,v.muted].join()"], @"false,true,true,true,false");
}

- (void)testYouTubeEarlyWatchAudioGuardExcludesCardsAndUnrelatedMedia {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<div id='player'><div id='player-wrap'><audio></audio></div></div>"
                    "<ytd-video-preview><div id='movie_player'><video class='html5-main-video'></video></div></ytd-video-preview>"
                    "<audio></audio>" inView:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const early=document.createElement('video');early.className='html5-main-video';"
         "const all=[early,...document.querySelectorAll('video,audio')];"
         "all.map(v=>{v.muted=false;v.play().catch(()=>{});return v.muted}).join()"], @"true,true,false,false");
}

- (void)testYouTubeBackStopsEarlyPlayersBeforeRestoringSound {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<div id='player'><div id='player-wrap'><video></video></div></div>"
            inView:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const v=document.querySelector('video'),early=document.createElement('video'),paused=[];"
         "early.className='html5-main-video';"
         "for(const media of [v,early]){media.pause=()=>paused.push(media.muted);media.muted=false}"
         "history.pushState({},'', '/');dispatchEvent(new Event('yt-navigate-finish'));"
         "[...paused,v.muted,early.muted].join()"], @"true,true,false,false");
}

- (void)testYouTubeWatchMutesOnAdaptiveSourceAttachment {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTSkipUnless([[page stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // A replacement MediaSource can resume internally without another page play().
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const v=document.createElement('video');player.replaceChildren(v);"
         "const source=new MediaSource(),url=URL.createObjectURL(source);v.src=url;"
         "const muted=v.muted;v.removeAttribute('src');URL.revokeObjectURL(url);muted"], @"1");
}

- (void)testYouTubeCoverFollowsSameDocumentNavigation {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadPlayerFixture:tab url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    for (NSString *path in @[@"/results?search_query=demo", @"/watch?v=YE7VzlLtp-4"]) {
        NSString *navigate = [NSString stringWithFormat:@"history.pushState({},'', '%@')", path];
        [tab stringByEvaluatingJavaScriptFromString:navigate];
        NSString *opacity = [path hasPrefix:@"/watch"] ? @"0" : @"1";
        NSPredicate *updated = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            return [[tab stringByEvaluatingJavaScriptFromString:
                @"getComputedStyle(document.getElementById('movie_player')).opacity"] isEqualToString:opacity];
        }];
        [self expectationForPredicate:updated evaluatedWithObject:tab handler:nil];
        [self waitForExpectationsWithTimeout:3 handler:nil];
    }
}

- (void)testYouTubeBackStopsWatchMediaAndLatePlaybackWithoutStoppingPreviews {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadPlayerFixture:tab url:@"https://www.youtube.com/@channel/videos"];
    NSString *result = [tab stringByEvaluatingJavaScriptFromString:
        @"const video=player.querySelector('video');let pauses=0,commands=0;"
         "video.autoplay=true;video.pause=()=>pauses++;player.pauseVideo=()=>commands++;"
         "history.pushState({},'', '/watch?v=d1cjv4So_Ys');"
         "dispatchEvent(new Event('yt-navigate-finish'));video.dispatchEvent(new Event('play'));"
         "const coveredMute=video.muted;"
         "history.replaceState({},'', '/@channel/videos');dispatchEvent(new PopStateEvent('popstate'));"
         "[pauses,commands,video.autoplay,coveredMute,video.muted].join(',')"];
    XCTAssertEqualObjects(result, @"1,1,false,true,false");

    // The page can finish starting its player, or replace the video, after Back.
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"pauses=0;video.dispatchEvent(new Event('play'));"
         "const late=document.createElement('video');late.pause=()=>pauses++;"
         "player.replaceChildren(late);late.dispatchEvent(new Event('playing'));pauses"], @"2");
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"pauses=0;const card=document.createElement('ytd-video-preview');document.body.append(card);"
         "card.append(player);late.dispatchEvent(new Event('play'));document.body.append(player);"
         "history.pushState({},'', '/watch?v=YE7VzlLtp-4');dispatchEvent(new Event('yt-navigate-finish'));"
         "late.dispatchEvent(new Event('playing'));pauses"], @"0");
}

- (void)testYouTubeBackBeforeEmbedStartsStopsMiniPlayerOnlyAfterWatch {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadPlayerFixture:tab url:@"https://www.youtube.com/"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"let pauses=0;const video=player.querySelector('video');video.pause=()=>pauses++;"
         "video.dispatchEvent(new Event('play'));pauses"], @"0");
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/watch?v=d1cjv4So_Ys');dispatchEvent(new Event('yt-navigate-finish'));"
         "history.replaceState({},'', '/');dispatchEvent(new Event('yt-navigate-finish'));"
         "const mini=document.createElement('ytd-miniplayer');document.body.append(mini);mini.append(video);"
         "pauses=0;video.dispatchEvent(new Event('play'));pauses"], @"1");
    // A channel trailer on a later route can use the same player ID.
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/@other/featured');dispatchEvent(new Event('yt-navigate-finish'));"
         "const trailer=document.createElement('video');trailer.pause=()=>pauses++;player.append(trailer);"
         "pauses=0;trailer.dispatchEvent(new Event('play'));pauses"], @"0");
}

- (NSURLRequest *)resolvedYouTubeRequest:(BrowserWebView *)page {
    __block NSURLRequest *request = nil;
    XCTestExpectation *resolved = [self expectationWithDescription:@"Watch player decision"];
    [page resolveYouTubePlayerForPage:page.pageURL completion:^(NSURLRequest *result) {
        request = result;
        [resolved fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    return request;
}

- (BOOL)needsYouTubeEmbed:(BrowserWebView *)page {
    return [self resolvedYouTubeRequest:page] != nil;
}

- (BrowserWebView *)youTubePlaybackFixtureWithQuery:(NSString *)query {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:[@"https://www.youtube.com/watch?v=d1cjv4So_Ys" stringByAppendingString:query]];
    [page stringByEvaluatingJavaScriptFromString:
        @"Object.defineProperty(document,'hidden',{value:false});"
         "const v=player.querySelector('video');let state=-1,seeks=0,starts=0,seconds=137.5;"
         "Object.defineProperties(v,{currentSrc:{value:'blob:video'},readyState:{value:3,writable:true},"
         "paused:{get:()=>state!==1},currentTime:{get:()=>seconds,set:()=>seeks++}});"
         "player.getVideoData=()=>({video_id:new URL(location.href).searchParams.get('v')});"
         "player.getPlayerResponse=()=>({playabilityStatus:{status:'OK'}});"
         "player.getPlayerState=()=>state;player.seekTo=()=>seeks++;"
         "player.playVideo=()=>starts++;v.play=()=>{starts++;return Promise.resolve()};"
         // Stage changes between native polls, independent of wall-clock timing.
         "const key=Symbol.for('com.hhq365.tvbro.watchPlayer'),probe=window[key];let polls=0,nextChange;"
         "function afterFirstPoll(change){nextChange=change}"
         "window[key]=(...args)=>{polls++;const result=probe(...args),change=nextChange;"
         "nextChange=null;change?.();return result}"];
    return page;
}

- (BrowserWebView *)youTubeResumeFixtureWithQuery:(NSString *)query {
    BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:query];
    [page stringByEvaluatingJavaScriptFromString:
        @"const details={videoId:'d1cjv4So_Ys',lengthSeconds:'3229'};"
         "const config={startSeconds:580,startPosition:{streamTimeMillis:'580000'}};"
         "player.getPlayerResponse=()=>({playabilityStatus:{status:'OK'},videoDetails:details,"
         "playerConfig:{playbackStartConfig:config}})"];
    return page;
}

- (void)testYouTubeEmbedStaysSilentUntilUncoveredWithAPicture {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    NSString *html = @"<div id='movie_player'><video class='html5-main-video'></video></div>";
    NSString *url = @"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1";
    [self loadHTML:html inView:embed url:url];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),show=window[Symbol.for('com.hhq365.tvbro.embedVisible')];"
         "Object.defineProperties(v,{videoWidth:{value:0,writable:true},readyState:{value:3},seeking:{value:false,writable:true}});"
         "v.play().catch(()=>{});if(!v.muted)return 'before play';v.muted=false;if(!v.muted)return 'site unmute';"
         "v.pause();let plays=0;v.play=()=>plays++;show();if(!v.muted)return 'no picture';"
         "v.videoWidth=1920;v.seeking=true;v.dispatchEvent(new Event('timeupdate'));if(!v.muted)return 'seeking';"
         "v.seeking=false;v.dispatchEvent(new Event('seeked'));if(v.muted||plays)return 'release';"
         "v.muted=true;show();return v.muted?'ok':'lost mute'})()"], @"ok");
    [self loadHTML:html inView:embed url:url];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video');"
         "Object.defineProperties(v,{videoWidth:{value:1920},readyState:{value:3}});"
         "v.dispatchEvent(new Event('playing'));if(!v.muted)return 'cover';"
         "v.muted=true;window[Symbol.for('com.hhq365.tvbro.embedVisible')]();"
         "if(!v.muted)return 'explicit mute';v.muted=false;return v.muted?'stuck':'ok'})()"], @"ok");
}

- (void)testYouTubeAutoplayRepairsOnlyTheFirstConfirmedZeroClock {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    NSString *html = @"<div id='movie_player'><video class='html5-main-video'></video></div>"
        "<script>const p=document.getElementById('movie_player'),v=p.firstElementChild,seeks=[],id='d1cjv4So_Ys';"
        "const fire=()=>v.dispatchEvent(new Event('playing'));p.seekTo=t=>seeks.push(t);"
        "const data={video_id:id};p.getVideoData=()=>data;p.getPlayerState=()=>1;"
        "Object.defineProperties(v,{currentTime:{value:0,writable:true},duration:{value:580},"
            "videoWidth:{value:1920},readyState:{value:3},paused:{value:false},seeking:{value:false,writable:true}})</script>";
    NSString *url = @"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1&start=137";
    [self loadHTML:html inView:embed url:url];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{if(window[Symbol.for('com.hhq365.tvbro.suspendedTime')](v))return 'cued';"
         "p.className='ad-showing';fire();p.className='';data.video_id='YE7VzlLtp-4';fire();data.video_id=id;"
         "v.seeking=true;fire();v.seeking=false;if(seeks.length)return 'wrong video';"
         "fire();fire();if(seeks.join()!=='137')return 'repair '+seeks;"
         "window[Symbol.for('com.hhq365.tvbro.embedVisible')]();if(!v.muted)return 'heard zero';"
         "v.currentTime=137;fire();if(v.muted)return 'still muted';"
         "v.currentTime=0;fire();return seeks.join()})()"], @"137");
    [self loadHTML:html inView:embed url:url];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"const bar=document.createElement('div');bar.className='ytp-progress-bar';p.append(bar);"
         "bar.getBoundingClientRect=()=>({width:800,x:0});p.getDuration=()=>580;document.elementFromPoint=()=>bar;"
         "window[Symbol.for('com.hhq365.tvbro.playerControls')]('select',0,0);fire();seeks.join()"], @"0");
}

- (void)testYouTubeAutoplayKeepsStartAcrossAHiddenDecoderReplacement {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div id='movie_player'><video class='html5-main-video'></video></div>"
        inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1&start=137"];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const p=document.getElementById('movie_player'),v=p.firstElementChild,seeks=[],id='d1cjv4So_Ys';"
         "p.getVideoData=()=>({video_id:id});p.seekTo=t=>seeks.push(t);p.getPlayerState=()=>1;"
         "Object.defineProperties(v,{currentSrc:{value:'https://example.com/first',writable:true},"
             "currentTime:{value:137,writable:true},duration:{value:580},paused:{value:false},"
             "readyState:{value:3},videoWidth:{value:1920}});"
         "const fire=type=>v.dispatchEvent(new Event(type));fire('playing');"
         "if(seeks.length||!v.muted)return 'first play';"
         "fire('waiting');v.currentSrc='blob:replacement';v.currentTime=0;fire('loadstart');fire('playing');"
         "if(seeks.join()!=='137'||!v.muted)return 'replacement '+seeks;"
         "v.currentTime=137.2;fire('seeked');window[Symbol.for('com.hhq365.tvbro.embedVisible')]();"
         "if(v.muted)return 'release';v.currentTime=0;fire('playing');return seeks.join()})()"], @"137");
}

- (void)testYouTubeHiddenSourcesMayBothIgnoreTheRequestedStart {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div id='movie_player'><video class='html5-main-video'></video></div>"
        inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1&start=137"];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const p=document.getElementById('movie_player'),v=p.firstElementChild,seeks=[];"
         "p.getVideoData=()=>({video_id:'d1cjv4So_Ys'});p.seekTo=t=>seeks.push(t);"
         "Object.defineProperties(v,{currentSrc:{value:'https://example.org/video',writable:true},"
             "currentTime:{value:0,writable:true},duration:{value:580},paused:{value:false},"
             "readyState:{value:3},videoWidth:{value:1920}});"
         "const fire=type=>v.dispatchEvent(new Event(type));fire('playing');fire('playing');"
         "v.currentTime=137;fire('playing');v.currentSrc='blob:replacement';fire('loadstart');"
         "v.currentTime=1.2;fire('playing');fire('playing');"
         "if(!v.muted||seeks.join()!=='137,137')return 'replacement '+seeks;"
         "v.currentTime=137;fire('seeked');window[Symbol.for('com.hhq365.tvbro.embedVisible')]();"
         "v.currentTime=0;fire('playing');return v.muted?'stuck':seeks.join()})()"], @"137,137");
}

- (void)testYouTubeHiddenDecoderRetryPreservesStartWithoutForcingAPause {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div id='movie_player'><video class='html5-main-video'></video></div>"
        inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1&start=137"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const s=new MediaSource(),v=document.querySelector('video'),timer=window.setTimeout,replace=history.replaceState;"
         "s.video=v;s.playing=true;let fire;"
         "Object.defineProperties(document,{hidden:{value:false}});"
         "Object.defineProperties(v,{currentTime:{value:2.25},paused:{value:false}});"
         "try{window.setTimeout=f=>{fire=f;return 1};s.waitForData();"
             "history.replaceState=(state,title,url)=>{throw url};fire()"
         "}catch(url){return url.search}"
         "finally{window.setTimeout=timer;history.replaceState=replace}})()"], @"?playsinline=1&autoplay=1&start=137");
}

- (void)testYouTubeCardResumeReadsOnlyTheSelectedVideoAndExpiresOnCancel {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:
        @"<style>body{margin:0}a{display:block;width:200px;height:60px}</style>"
         "<ytd-video-renderer><a href='/watch?v=d1cjv4So_Ys' onclick='return false'>Selected</a>"
         "<ytd-thumbnail-overlay-resume-playback-renderer style='display:block;width:200px'>"
         "<div id='progress' style='width:30%;height:4px'></div></ytd-thumbnail-overlay-resume-playback-renderer>"
         "</ytd-video-renderer><ytd-video-renderer><a href='/watch?v=YE7VzlLtp-4'>Other</a></ytd-video-renderer>"
         "<script>const link=document.querySelector('a'),id='d1cjv4So_Ys',card=link.parentElement;"
         "const bar={percentDurationWatched:43},ep={videoId:id,startTimeSeconds:127};"
         "card.data={videoId:id,navigationEndpoint:{watchEndpoint:ep},"
            "thumbnailOverlays:[{thumbnailOverlayResumePlaybackRenderer:bar}]};</script>"
        inView:page url:@"https://www.youtube.com/results?search_query=sample"];
    BrowserWatchExitFixture *host = [BrowserWatchExitFixture new];
    [host select:10 on:page];
    XCTAssertEqualObjects([page valueForKey:@"requestedYouTubeCard"], (@{@"seconds": @127}));
    [page cancelYouTubePlaybackRequest];
    XCTAssertNil([page valueForKey:@"requestedYouTubeCard"]);
    [page stringByEvaluatingJavaScriptFromString:@"delete ep.startTimeSeconds"];
    [host select:10 on:page];
    XCTAssertEqualObjects([page valueForKey:@"requestedYouTubeCard"], (@{@"percent": @43}));
    for (NSString *setup in @[@"bar.percentDurationWatched=100", @"bar.percentDurationWatched=0",
                              @"bar.percentDurationWatched=24;ep.videoId='YE7VzlLtp-4'",
                              @"ep.videoId=id;link.href+='&t=0'", @"link.href='/watch?v=YE7VzlLtp-4'"]) {
        [page stringByEvaluatingJavaScriptFromString:setup];
        [host select:10 on:page];
        XCTAssertNil([page valueForKey:@"requestedYouTubeCard"], @"%@", setup);
    }
    [page stringByEvaluatingJavaScriptFromString:@"link.href='/watch?v='+id;delete card.data"];
    [host select:10 on:page];
    XCTAssertEqualObjects([page valueForKey:@"requestedYouTubeCard"], (@{@"percent": @30}));
}

- (void)testYouTubeCardWaitsForAnExactLateResumeEvenBeforeMetadata {
    for (NSString *setup in @[@"v.readyState=0", @"v.readyState=3"]) {
        BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
        [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
            @"%@;seconds=0;player.getPlayerResponse=()=>({playabilityStatus:{status:'OK'},videoDetails:details,"
             "playerConfig:polls<9?{}:{playbackStartConfig:config}})", setup]];
        [page requestYouTubePlaybackForURL:page.pageURL cardResume:@{@"video":@"d1cjv4So_Ys",@"percent":@30}];
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=580");
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[polls,seeks,starts].join()"], @"9,0,0");
        XCTAssertNil([page valueForKey:@"requestedYouTubeCard"]);
    }
}

- (void)testYouTubeCardEstimateBacksUpFiveSecondsAndPrefersAPlayerClock {
    for (NSNumber *clock in @[@0, @119]) {
        BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
        [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
            @"seconds=0;v.readyState=0;details.lengthSeconds='325';player.getCurrentTime=()=>%@;"
             "player.getPlayerResponse=()=>({playabilityStatus:{status:'OK'},videoDetails:details,playerConfig:{}})", clock]];
        [page requestYouTubePlaybackForURL:page.pageURL cardResume:@{@"video":@"d1cjv4So_Ys",@"percent":@40}];
        NSString *query = clock.intValue ? @"playsinline=1&autoplay=1&start=119" : @"playsinline=1&autoplay=1&start=125";
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, query);
        XCTAssertGreaterThan([page stringByEvaluatingJavaScriptFromString:@"polls"].intValue, 8);
    }
}

- (void)testYouTubeCardExactTimeNeedsMatchingContentAndRespectsExplicitZero {
    for (NSString *mode in @[@"partial", @"&t=0", @"&start=9", @"live", @"completed", @"other", @"ad", @"priority"]) {
        BrowserWebView *page = [self youTubeResumeFixtureWithQuery:[mode hasPrefix:@"&"] ? mode : @""];
        [page stringByEvaluatingJavaScriptFromString:@"seconds=0;v.readyState=0;config.startSeconds=0;delete config.startPosition"];
        if ([mode isEqual:@"live"]) [page stringByEvaluatingJavaScriptFromString:@"details.isLive=true"];
        if ([mode isEqual:@"completed"]) [page stringByEvaluatingJavaScriptFromString:@"Object.defineProperty(v,'ended',{value:true})"];
        if ([mode isEqual:@"ad"]) [page stringByEvaluatingJavaScriptFromString:@"player.classList.add('ad-showing')"];
        if ([mode isEqual:@"priority"]) [page stringByEvaluatingJavaScriptFromString:@"config.startSeconds=580"];
        NSString *video = [mode isEqual:@"other"] ? @"YE7VzlLtp-4" : @"d1cjv4So_Ys";
        [page requestYouTubePlaybackForURL:page.pageURL cardResume:@{@"video":video,@"seconds":@123}];
        NSString *offset = @{@"partial":@"&start=123", @"&start=9":@"&start=9", @"priority":@"&start=580"}[mode] ?: @"";
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query,
                              [@"playsinline=1&autoplay=1" stringByAppendingString:offset], @"%@", mode);
    }
}

- (void)testYouTubeCardMeasuresTheWatchedSegmentInsideTheMatchingHomeThumbnail {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:
        @"<ytd-rich-item-renderer><yt-lockup-view-model>"
        "<a href='/watch?v=d1cjv4So_Ys'>Title</a><a href='/watch?v=d1cjv4So_Ys'>Thumbnail"
        "<div class='ytThumbnailOverlayProgressBarHostWatchedProgressBar' style='width:300px'>"
        "<div class='ytThumbnailOverlayProgressBarHostWatchedProgressBarSegment' style='width:20%;height:4px'></div>"
        "</div></a></yt-lockup-view-model></ytd-rich-item-renderer>"
        "<script>const [title,thumb]=document.links,read=()=>window[Symbol.for('com.hhq365.tvbro.cardResume')](title)?.percent||0;</script>"
        inView:page url:@"https://www.youtube.com/"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"read()"], @"20");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"thumb.href='/watch?v=YE7VzlLtp-4';read()"], @"0");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"thumb.href=title.href;thumb.querySelector('div div').style.width='100%';read()"], @"0");
}

- (void)testYouTubeCardUsesMatchingDurationWhenTheHiddenDecoderFails {
    BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"seconds=92;details.lengthSeconds='325';player.getCurrentTime=()=>92;"
         "Object.defineProperty(v,'error',{value:{code:4}});"
         "player.getPlayerResponse=()=>({playabilityStatus:{status:'OK'},videoDetails:details,playerConfig:{}})"];
    [page requestYouTubePlaybackForURL:page.pageURL cardResume:@{@"video":@"d1cjv4So_Ys",@"percent":@40}];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=125");
}

- (void)testYouTubeSameTabResumeSurvivesPageAndDecoderRecoveryUntilANewSelection {
    BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@"&t=20"];
    page.youTubeResume = BrowserYouTubeResumeRecord(page.pageURL, 137);
    NSURLRequest *resume = [self resolvedYouTubeRequest:page];
    XCTAssertEqualObjects(resume.URL.query, @"playsinline=1&autoplay=0&start=137");
    NSURL *avc = [NSURL URLWithString:[resume.URL.absoluteString stringByAppendingString:@"#tvbro-avc"]];
    NSURLRequest *playing = BrowserYouTubePlayerRequest(page.pageURL, @"com.example.tvbro");
    XCTAssertEqualObjects(BrowserYouTubeRetryRequest(playing, avc).URL, avc);
    NSURL *unexpected = [NSURL URLWithString:[playing.URL.absoluteString stringByAppendingString:@"#tvbro-avc"]];
    XCTAssertNil(BrowserYouTubeRetryRequest(resume, unexpected));
    NSURLRequest *retry = BrowserYouTubePausedRequest(BrowserYouTubeRetryRequest(resume, avc), 162);
    XCTAssertEqualObjects(retry.URL.query, @"playsinline=1&autoplay=0&start=162");
    XCTAssertEqualObjects(retry.URL.fragment, @"tvbro-avc");
    XCTAssertEqualObjects([retry valueForHTTPHeaderField:@"Referer"], [resume valueForHTTPHeaderField:@"Referer"]);
    XCTAssertEqualObjects(BrowserYouTubePausedRequest(retry, 0).URL, retry.URL);
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertNil(page.youTubeResume);
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=20");
}

- (void)testYouTubeRestoredTabIgnoresStaleAccountClockAndDoesNotResumeLive {
    BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
    page.youTubeResume = BrowserYouTubeResumeRecord(page.pageURL, 137);
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=0&start=137");
    [page stringByEvaluatingJavaScriptFromString:@"details.isLive=true"];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=0");
    XCTAssertNil(page.youTubeResume);
}

- (void)testRestoredYouTubeEmbedRetriesAtThePlayingPositionOnlyAfterPlay {
    NSURL *watch = [NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    NSURLRequest *original = BrowserYouTubeEmbedRequest(watch, @"com.example.tvbro", NO, 0, NO);
    // This can be the first test to run, before the runner has a visible window.
    UIApplication *app = UIApplication.sharedApplication;
    NSPredicate *active = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        UIWindowScene *scene = (UIWindowScene *)app.connectedScenes.anyObject;
        return app.applicationState == UIApplicationStateActive && scene.keyWindow != nil;
    }];
    [self expectationForPredicate:active evaluatedWithObject:app handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    UIWindowScene *scene = (UIWindowScene *)app.connectedScenes.anyObject;
    for (NSString *mode in @[@"playing", @"quality", @"queued", @"first", @"paused", @"suspended", @"cued", @"cancelled"]) {
        BrowserStartupFixture *embed = [[BrowserStartupFixture alloc] initForEmbeddedPlaybackWithUserAgent:@"TVBroTest"];
        embed.delegate = self;
        embed.frame = CGRectMake(0, 0, 640, 360);
        [scene.keyWindow addSubview:embed];
        [self addTeardownBlock:^{ [embed removeFromSuperview]; }];
        [self loadHTML:@"<div id='movie_player'><video></video><video class='html5-main-video'></video></div>"
                inView:embed url:original.URL.absoluteString];
        XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
            @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
        XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:@"document.visibilityState"], @"visible");
        [embed setValue:original forKey:@"embedRequest"];
        embed.userStartedEmbed = ![mode isEqual:@"cued"];
        NSString *setup =
            @"const [other,v]=document.querySelectorAll('video');"
             "const invalid=new Uint8Array([0,0,0,4,109,111,111,102]);"
             "function track(video){const s=new MediaSource();video.src=URL.createObjectURL(s);s.duration=300;"
                 "return s.addSourceBuffer('video/mp4; codecs=avc1.640028')}"
             "let main=track(v);track(other).appendBuffer(invalid);"
             "Object.defineProperties(v,{currentTime:{value:137.8,writable:true},readyState:{value:4},paused:{value:false}});"
             "location.hash";
        XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:setup], @"");
        if ([mode isEqual:@"first"]) [embed stringByEvaluatingJavaScriptFromString:@"v.currentTime=0.25"];
        if (embed.userStartedEmbed) [embed stringByEvaluatingJavaScriptFromString:@"v.dispatchEvent(new Event('playing'))"];
        if ([mode isEqual:@"quality"]) [embed stringByEvaluatingJavaScriptFromString:
            @"document.getElementById('movie_player').getVideoData=()=>({video_id:'d1cjv4So_Ys'});main=track(v)"];
        if ([mode isEqual:@"queued"]) [embed stringByEvaluatingJavaScriptFromString:
            @"main.source.hold(137.8);v.pause();v.play()"];
        if ([mode isEqual:@"paused"]) [embed stringByEvaluatingJavaScriptFromString:@"v.pause()"];
        if ([mode isEqual:@"cancelled"]) embed.userStartedEmbed = NO;
        if ([mode isEqual:@"suspended"]) {
            [embed stringByEvaluatingJavaScriptFromString:@"window[Symbol.for('com.hhq365.tvbro.position')]('d1cjv4So_Ys',true,0)"];
            [embed setMediaPlaybackSuspended:YES];
            XCTAssertFalse(embed.userStartedEmbed);
        }
        [embed stringByEvaluatingJavaScriptFromString:@"main.appendBuffer(invalid)"];
        [self expectationForPredicate:[NSPredicate predicateWithFormat:@"retriedRequest != nil"] evaluatedWithObject:embed handler:nil];
        [self waitForExpectationsWithTimeout:3 handler:nil];
        BOOL playing = [@[@"playing", @"quality", @"queued"] containsObject:mode];
        NSString *query = playing ? @"playsinline=1&autoplay=1&start=137" : @"playsinline=1&autoplay=0&start=137";
        if ([mode isEqual:@"first"]) query = @"playsinline=1&autoplay=1";
        XCTAssertEqualObjects(embed.retriedRequest.URL.query, query, @"%@", mode);
        XCTAssertEqualObjects(embed.retriedRequest.URL.fragment, @"tvbro-standard");
        XCTAssertEqualObjects([embed.retriedRequest valueForHTTPHeaderField:@"Referer"], @"https://com.example.tvbro");
        [embed removeFromSuperview];
    }
}

- (void)testRestoredYouTubeEmbedWaitsForPlayIfTheDecoderIgnoredStart {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div id='movie_player'><video></video></div>" inView:embed
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys?autoplay=0&start=137"];
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const p=document.getElementById('movie_player'),v=p.firstElementChild,seeks=[];"
         "p.seekTo=t=>seeks.push(t);p.getDuration=()=>580;"
         "v.dispatchEvent(new Event('loadedmetadata'));if(seeks.length)return 'premature';"
         "v.dispatchEvent(new Event('playing'));v.dispatchEvent(new Event('playing'));return seeks.join()})()"];
    XCTAssertEqualObjects(result, @"137");
}

- (void)testYouTubeSuspensionOnlyRepairsAResetClockOnceOnPlay {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div id='movie_player'><video></video><video class='html5-main-video'></video></div>"
        inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?autoplay=1"];
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const p=document.getElementById('movie_player'),v=p.lastElementChild,id='d1cjv4So_Ys';"
         "const read=window[Symbol.for('com.hhq365.tvbro.position')],data={video_id:id},seeks=[];"
         "p.getVideoData=()=>data;p.getPlayerState=()=>2;p.seekTo=t=>seeks.push(t);"
         "const play=()=>v.dispatchEvent(new Event('playing'));"
         "Object.defineProperties(v,{currentTime:{value:137.9,writable:true},duration:{value:580},"
             "readyState:{value:3,writable:true},seeking:{value:false,writable:true},ended:{value:false,writable:true}});"
         "if(read(id,true,0)!==137||seeks.length)return 'suspend';"
         "play();if(seeks.length)return 'normal return';"
         "const saved=window[Symbol.for('com.hhq365.tvbro.suspendedTime')];"
         "read(id,true,137);v.currentTime=0;v.readyState=0;"
         "if(saved(v)!==137||saved(p.firstElementChild))return 'decoder';"
         "if(read(id,false,137)!=null)return 'lost position';"
         "v.readyState=3;p.className='ad-showing';play();p.className='';"
         "if(seeks.length)return 'ad';"
         "play();play();if(seeks.join()!=='137'||saved(v))return 'restart '+seeks;"
         "v.currentTime=32;if(read(id,true,137)!==32)return 'rewind';"
         "v.currentTime=19;play();if(seeks.length!==1)return 'overrode user seek';"
         "for(const [o,k,a] of [[v,'seeking',true],[data,'isLive',true],[data,'video_id','YE7VzlLtp-4'],"
             "[p,'className','ad-interrupting']]){"
             "const old=o[k];o[k]=a;if(read(id,false,137)!=null)return k;o[k]=old;"
         "}"
         "read(id,true,137);const slider=document.createElement('div');slider.className='ytp-progress-bar';"
         "p.append(slider);slider.getBoundingClientRect=()=>({width:800,x:0});p.getDuration=()=>580;"
         "document.elementFromPoint=()=>slider;window[Symbol.for('com.hhq365.tvbro.playerControls')]('select',0,0);"
         "v.currentTime=0;play();if(seeks.join()!=='137,0'||read(id,true,137)!==0)return 'explicit zero';"
         "v.currentTime=12;read(id,true,0);v.ended=true;return read(id,false,137)===0?'ok':'ended'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeSelectionUsesEmbedAtSitePositionWithoutStartingWatchPlayer {
    BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.absoluteString,
                          @"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1&start=137");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"dispatchEvent(new Event('yt-navigate-finish'));"
         "[getComputedStyle(player).opacity,starts,seeks,v.currentTime].join(',')"], @"0,0,0,137.5");
    // A second activation cannot repeat the user's play request.
    XCTAssertTrue([[self resolvedYouTubeRequest:page].URL.query containsString:@"autoplay=0"]);
}

- (void)testYouTubeExplicitStartOverridesSitePositionIncludingZero {
    NSDictionary *offsets = @{@"&t=1m": @"&start=60", @"&start=42": @"&start=42", @"&t=0": @""};
    for (NSString *query in offsets) {
        BrowserWebView *page = [self youTubeResumeFixtureWithQuery:query];
        [page requestYouTubePlaybackForURL:page.pageURL];
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query,
                              [@"playsinline=1&autoplay=1" stringByAppendingString:offsets[query]], @"%@", query);
    }
}

- (void)testYouTubeUsesMatchingResumeConfigBeforeContentIsPlayable {
    for (NSString *setup in @[
        @"v.readyState=0;seconds=0",
        @"Object.defineProperty(v,'error',{value:{code:4}})",
        @"player.classList.add('ad-showing')",
        @"seconds=0;config.startSeconds='580';delete config.startPosition",
        @"v.readyState=0;seconds=0;delete config.startSeconds"
    ]) {
        BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
        [page stringByEvaluatingJavaScriptFromString:setup];
        [page requestYouTubePlaybackForURL:page.pageURL];
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=580", @"%@", setup);
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[polls,starts,seeks].join(',')"], @"1,0,0", @"%@", setup);
    }
}

- (void)testYouTubeIgnoresMismatchedLiveEndedAndOutOfRangeResumeConfig {
    for (NSString *setup in @[
        @"details.videoId='YE7VzlLtp-4'",
        @"details.isLive=true",
        @"Object.defineProperty(v,'ended',{value:true})",
        @"details.lengthSeconds='579'"
    ]) {
        BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
        [page stringByEvaluatingJavaScriptFromString:[@"seconds=0;" stringByAppendingString:setup]];
        [page requestYouTubePlaybackForURL:page.pageURL];
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1", @"%@", setup);
    }
}

- (void)testYouTubeEmbedWaitsForMatchingVideoAndMetadataWithoutShowingWatchPlayer {
    for (NSString *setup in @[
        @"v.readyState=0;afterFirstPoll(()=>{v.readyState=3;seconds=59})",
        @"seconds=0;afterFirstPoll(()=>{seconds=59})",
        @"seconds=0.2;afterFirstPoll(()=>{seconds=59})",
        @"seconds=1.1;afterFirstPoll(()=>{seconds=59})",
        @"player.classList.add('ad-interrupting');afterFirstPoll(()=>{player.classList.remove('ad-interrupting');seconds=59})",
        @"v.className='html5-main-video';player.prepend(document.createElement('video'));seconds=59",
        (@"let id='YE7VzlLtp-4';player.getVideoData=()=>({video_id:id});"
          "afterFirstPoll(()=>{id='d1cjv4So_Ys';seconds=59})")
    ]) {
        BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
        [page stringByEvaluatingJavaScriptFromString:setup];
        [page requestYouTubePlaybackForURL:page.pageURL];
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=59", @"%@", setup);
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"getComputedStyle(player).opacity"], @"0");
    }
}

- (void)testYouTubeResumesAfterAnInitiallyZeroPositionAndASeek {
    BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"seconds=0;Object.defineProperty(v,'seeking',{value:false,writable:true});"
         "afterFirstPoll(()=>{v.seeking=true;afterFirstPoll(()=>{v.seeking=false;seconds=137.5;state=2})})"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=0&start=137");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[starts,seeks].join(',')"], @"0,0");
}

- (void)testYouTubeBoundsZeroPositionChecksAndHonorsExplicitZero {
    for (NSString *query in @[@"", @"&t=0", @"&start=0"]) {
        BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:query];
        [page stringByEvaluatingJavaScriptFromString:@"seconds=0"];
        [page requestYouTubePlaybackForURL:page.pageURL];
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1");
        NSInteger polls = [page stringByEvaluatingJavaScriptFromString:@"polls"].integerValue;
        if (query.length) {
            XCTAssertEqual(polls, 1);
        } else {
            XCTAssertGreaterThanOrEqual(polls, 5);
            XCTAssertLessThanOrEqual(polls, 16); // Initial poll plus 3 seconds at 200 ms.
        }
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[starts,seeks].join(',')"], @"0,0");
    }
}

- (void)testYouTubeStartsWithoutWaitingForHiddenVideoMetadata {
    for (NSString *query in @[@"", @"&t=0", @"&start=42"]) {
        BrowserWebView *page = [self youTubeResumeFixtureWithQuery:query];
        [page stringByEvaluatingJavaScriptFromString:
            @"v.readyState=0;seconds=0;player.getPlayerResponse=()=>({playabilityStatus:{status:'OK'},"
             "videoDetails:details,playerConfig:{}})"];
        [page requestYouTubePlaybackForURL:page.pageURL];
        NSString *expected = [query isEqual:@"&start=42"] ? @"playsinline=1&autoplay=1&start=42" : @"playsinline=1&autoplay=1";
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, expected);
        NSInteger polls = [page stringByEvaluatingJavaScriptFromString:@"polls"].integerValue;
        if (query.length) {
            XCTAssertEqual(polls, 1);
        } else {
            XCTAssertGreaterThan(polls, 1);
            XCTAssertLessThanOrEqual(polls, 5);
        }
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[starts,seeks].join(',')"], @"0,0");
    }
}

- (void)testYouTubeChecksForLateResumeBeforeSkippingHiddenVideoMetadata {
    BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"seconds=0;v.readyState=0;player.getPlayerResponse=()=>({playabilityStatus:{status:'OK'},"
         "videoDetails:details,playerConfig:polls<4?{}:{playbackStartConfig:config}})"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=580");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"polls"], @"4");
}

- (void)testYouTubeConfirmsZeroStartAfterAnAdAndWaitsForPendingSeeks {
    for (NSString *setup in @[
        @"player.classList.toggle('ad-showing',polls===1);if(polls<5)return null;",
        @"player.getCurrentTime=()=>59;",
        @"seconds=59;",
        @"v.readyState=3;"
    ]) {
        BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
        [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
            @"seconds=0;v.readyState=0;player.getPlayerResponse=()=>{%@"
             "return {playabilityStatus:{status:'OK'},videoDetails:details,"
             "playerConfig:polls<6?{playbackStartConfig:{startSeconds:0}}:{playbackStartConfig:config}}}", setup]];
        [page requestYouTubePlaybackForURL:page.pageURL];
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=580", @"%@", setup);
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"polls"], @"6");
    }
}

- (void)testYouTubeAdRetriesDoNotCountAsConfirmationOfTheContentStart {
    BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"seconds=0;v.readyState=0;player.getPlayerResponse=()=>{"
         "player.classList.toggle('ad-showing',polls<=6);"
         "return {playabilityStatus:{status:'OK'},videoDetails:details,"
         "playerConfig:polls<8?{}:{playbackStartConfig:config}}}"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=580");
}

- (void)testYouTubeAcceptsAnExplicitZeroInThePlayerResponseBeforeMetadata {
    BrowserWebView *page = [self youTubeResumeFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"seconds=0;v.readyState=0;config.startSeconds='0';delete config.startPosition"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1");
    NSInteger polls = [page stringByEvaluatingJavaScriptFromString:@"polls"].integerValue;
    XCTAssertGreaterThan(polls, 1);
    XCTAssertLessThanOrEqual(polls, 5);
}

- (void)testYouTubeResumesWhenPositionArrivesOnFifthPoll {
    BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"seconds=0;player.getPlayerResponse=()=>{if(polls===5)seconds=59;return {playabilityStatus:{status:'OK'}}}"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=59");
}

- (void)testYouTubeIgnoresStartupClockButKeepsExplicitOneSecondResume {
    BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"state=1;seconds=0.2;v.dispatchEvent(new Event('play'));afterFirstPoll(()=>{seconds=1.5})"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1");
    XCTAssertGreaterThan([page stringByEvaluatingJavaScriptFromString:@"polls"].integerValue, 1);

    BrowserWebView *resume = [self youTubeResumeFixtureWithQuery:@""];
    [resume stringByEvaluatingJavaScriptFromString:@"config.startSeconds=1;delete config.startPosition;seconds=0.2"];
    [resume requestYouTubePlaybackForURL:resume.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:resume].URL.query, @"playsinline=1&autoplay=1&start=1");
}

- (void)testYouTubeEmbedIgnoresPreviewAdLiveAndFailedMediaPositions {
    for (NSString *setup in @[
        @"const preview=document.createElement('ytd-video-preview');document.body.append(preview);preview.append(player)",
        @"player.classList.add('ad-showing')",
        @"player.getPlayerResponse=()=>({playabilityStatus:{status:'OK'},videoDetails:{isLive:true}})",
        @"Object.defineProperty(v,'ended',{value:true})",
        @"Object.defineProperty(v,'error',{value:{code:4}})",
        @"v.readyState=0;afterFirstPoll(()=>Object.defineProperty(v,'error',{value:{code:4}}))"
    ]) {
        BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
        [page stringByEvaluatingJavaScriptFromString:setup];
        [page requestYouTubePlaybackForURL:page.pageURL];
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1", @"%@", setup);
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[starts,seeks].join(',')"], @"0,0");
    }
}

- (void)testYouTubeSkipsRestoredPausedAndCancelledPlayback {
    for (NSString *scenario in @[@"restored", @"paused", @"cancelled"]) {
        BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
        if ([scenario isEqual:@"paused"]) [page stringByEvaluatingJavaScriptFromString:@"state=2"];
        if (![scenario isEqual:@"restored"]) [page requestYouTubePlaybackForURL:page.pageURL];
        if ([scenario isEqual:@"cancelled"]) [page cancelYouTubePlaybackRequest];
        XCTAssertTrue([[self resolvedYouTubeRequest:page].URL.query containsString:@"autoplay=0"], @"%@", scenario);
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"starts"], @"0", @"%@", scenario);
    }
}

- (void)testYouTubeSelectionDoesNotStartAnotherVideo {
    BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
    [page requestYouTubePlaybackForURL:page.pageURL];
    [page stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/watch?v=YE7VzlLtp-4');dispatchEvent(new Event('yt-navigate-finish'))"];
    NSPredicate *changed = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [BrowserYouTubeVideoID(page.pageURL, NULL) isEqual:@"YE7VzlLtp-4"];
    }];
    [self expectationForPredicate:changed evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    NSURL *url = [self resolvedYouTubeRequest:page].URL;
    XCTAssertEqualObjects(url.path, @"/embed/YE7VzlLtp-4");
    XCTAssertTrue([url.query containsString:@"autoplay=0"]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"starts"], @"0");
}

- (BrowserWebView *)protectedYouTubeFixture {
    BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"const streams={adaptiveFormats:[{drmFamilies:['WIDEVINE']}],hlsFormats:[{drmTrackType:'DRM_TRACK_TYPE_SD'}]};"
         "const response={videoDetails:{videoId:'d1cjv4So_Ys'},playabilityStatus:{status:'OK'},streamingData:streams};"
         "player.getPlayerResponse=()=>response"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    return page;
}

- (BrowserWebView *)returnFromProtectedMovieToList {
    BrowserWebView *page = [self protectedYouTubeFixture];
    [page stringByEvaluatingJavaScriptFromString:
        @"state=1;v.autoplay=true;player.pauseVideo=()=>{state=2};v.pause=()=>{state=2}"];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"function go(path){history.pushState({},'',path);dispatchEvent(new Event('yt-navigate-finish'))}"
         "go('/');[state,v.autoplay].join(',')"], @"2,false");
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"pageURL.path == '/'"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    return page;
}

- (void)testYouTubeProtectedReopeningWaitsForFormatsAndResumesTheParkedPlayerOnce {
    BrowserWebView *page = [self returnFromProtectedMovieToList];
    [page requestYouTubePlaybackForURL:[NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"]];
    [page stringByEvaluatingJavaScriptFromString:
        @"response.playerConfig={playbackStartConfig:{startSeconds:137}};response.videoDetails.lengthSeconds='6000';"
         "delete response.streamingData;afterFirstPoll(()=>{response.streamingData=streams});go('/watch?v=d1cjv4So_Ys')"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"pageURL.path == '/watch'"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const sample=window[Symbol.for('com.hhq365.tvbro.protectedStatus')];"
         "sample('d1cjv4So_Ys',true,-1);[starts,seeks,v.autoplay].join(',')"], @"1,0,true");
}

- (void)testYouTubeProtectedReopeningLeavesRestoresAndNewPausesAlone {
    for (NSString *setup in @[@"", @"v.dispatchEvent(new Event('play'));state=2",
                              @"player.classList.add('ad-showing')", @"state=1"]) {
        BrowserWebView *page = [self returnFromProtectedMovieToList];
        NSString *script = [@"go('/watch?v=d1cjv4So_Ys');" stringByAppendingString:setup];
        [page stringByEvaluatingJavaScriptFromString:script];
        [self expectationForPredicate:[NSPredicate predicateWithFormat:@"pageURL.path == '/watch'"] evaluatedWithObject:page handler:nil];
        [self waitForExpectationsWithTimeout:3 handler:nil];
        if (setup.length) [page requestYouTubePlaybackForURL:page.pageURL];
        XCTAssertFalse([self needsYouTubeEmbed:page]);
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"starts"], @"0", @"%@", setup);
    }
}

- (void)testYouTubeProtectedReopeningRetriesOnlyOneStalledMovieLoad {
    BrowserWebView *page = [self returnFromProtectedMovieToList];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"go('/watch?v=d1cjv4So_Ys&t=0');state=3;v.readyState=0;"
         "const protection=window[Symbol.for('com.hhq365.tvbro.protection')],attempts=[];"
         "player.loadVideoById=options=>attempts.push(options);"
         "const sample=i=>protection.check('d1cjv4So_Ys',player,true,i*1000,0);"
         "player.classList.add('ad-showing');for(let i=0;i<15;i++)sample(i);"
         "player.classList.remove('ad-showing');for(let i=15;i<21;i++)sample(i);"
         "attempts.length"], @"0");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"for(let i=21;i<27;i++)sample(i);"
         "[attempts.length,attempts[0]?.videoId,attempts[0]?.startSeconds,sample(27)].join(',')"],
        @"1,d1cjv4So_Ys,0,failed");
}

- (void)testYouTubeProtectedPlaybackRevealsPageAndReportsOnlyContentErrors {
    BrowserWebView *page = [self protectedYouTubeFixture];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"state=3;v.readyState=0;seconds=0;player.classList.add('ad-showing','ytp-error');"
         "v.dispatchEvent(new Event('play'));[getComputedStyle(player).opacity,v.muted].join(',')"], @"0,true");
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"[getComputedStyle(player).opacity,v.muted].join(',')"], @"1,false");
    NSPredicate *failed = [NSPredicate predicateWithFormat:@"protectedPlaybackFailures > 0"];
    [self expectationForPredicate:failed evaluatedWithObject:self handler:nil].inverted = YES;
    [self waitForExpectationsWithTimeout:1.2 handler:nil];
    [page stringByEvaluatingJavaScriptFromString:@"player.classList.remove('ad-showing')"];
    [self expectationForPredicate:failed evaluatedWithObject:self handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"protectedPlaybackFailures > 1"]
              evaluatedWithObject:self handler:nil].inverted = YES;
    [self waitForExpectationsWithTimeout:1.2 handler:nil];
    XCTAssertEqual(self.protectedPlaybackFailures, 1u);
    XCTAssertEqual(self.embedRestrictionCount, 0u);
}

- (void)testYouTubeProtectedPlaybackRequiresMatchingVideoAndNoClearTracks {
    BrowserWebView *page = [self protectedYouTubeFixture];
    [page stringByEvaluatingJavaScriptFromString:
        @"response.videoDetails.videoId='YE7VzlLtp-4';"
         "afterFirstPoll(()=>{response.videoDetails.videoId='d1cjv4So_Ys';"
             "response.streamingData={licenseInfos:[{drmFamily:'FAIRPLAY'}]}})"];
    XCTAssertTrue([self needsYouTubeEmbed:page]);
    for (NSString *group in @[@"formats", @"adaptiveFormats", @"hlsFormats"]) {
        [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
            @"response.streamingData={...streams,%@:[{mimeType:'video/mp4'}]}", group]];
        XCTAssertTrue([self needsYouTubeEmbed:page], @"%@", group);
    }
    [page stringByEvaluatingJavaScriptFromString:
        @"response.streamingData=streams;response.playabilityStatus.status='LOGIN_REQUIRED';player.classList.add('ytp-error')"];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqual(self.protectedPlaybackFailures, 0u);
}

- (void)testYouTubeProtectedPlaybackCheckEndsOnSameDocumentNavigation {
    BrowserWebView *page = [self protectedYouTubeFixture];
    [page stringByEvaluatingJavaScriptFromString:@"state=3;v.readyState=0;seconds=0"];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    [page stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/watch?v=YE7VzlLtp-4');dispatchEvent(new Event('yt-navigate-finish'));"
         "response.videoDetails.videoId='YE7VzlLtp-4';response.streamingData={formats:[{mimeType:'video/mp4'}]};"
         "player.classList.add('ytp-error')"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"pageURL.query == 'v=YE7VzlLtp-4'"]
              evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertTrue([self needsYouTubeEmbed:page]);
    XCTAssertEqual(self.protectedPlaybackFailures, 0u);
}

- (void)testYouTubeProtectedPlaybackDefersThePromptInAnInactiveTab {
    BrowserWebView *page = [self protectedYouTubeFixture];
    self.inactiveTab = YES;
    [page stringByEvaluatingJavaScriptFromString:@"player.classList.add('ytp-error')"];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    [page stringByEvaluatingJavaScriptFromString:@"document.readyState"];
    XCTAssertEqual(self.protectedPlaybackFailures, 0u);
    self.inactiveTab = NO;
    [page resumeProtectedYouTubeCheck];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"protectedPlaybackFailures == 1"]
              evaluatedWithObject:self handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testYouTubeProtectedStartupCountsOnlyTimeWaitingForTheFeature {
    BrowserWebView *page = [self protectedYouTubeFixture];
    NSString *result = [page stringByEvaluatingJavaScriptFromString:
        @"const protection=window[Symbol.for('com.hhq365.tvbro.protection')];"
         "let clock=0;const sample=()=>protection.check('d1cjv4So_Ys',player,true,clock+=1000);"
         "const wait=n=>Array.from({length:n},sample).every(value=>value==='wait');"
         "Object.defineProperty(v,'videoWidth',{value:0,writable:true});"
         "state=3;player.classList.add('ad-interrupting');"
         "const ad=wait(20);player.classList.remove('ad-interrupting');"
         "const start=wait(10);state=2;const paused=wait(20);state=3;"
         "const retry=wait(10);clock+=30000;const foreground=wait(12);"
         "[ad,start,paused,retry,foreground,sample()].join(',')"];
    XCTAssertEqualObjects(result, @"true,true,true,true,true,failed");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"protection.reset();state=1;v.videoWidth=1280;const first=sample();seconds++;"
         "[first,sample()].join(',')"], @"wait,playing");
}

- (void)testYouTubeProtectedFormatsCanArriveAfterManualPlayInTheEmbed {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadPlayerFixture:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?autoplay=0"];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"const id='d1cjv4So_Ys',position=window[Symbol.for('com.hhq365.tvbro.position')];"
         "const response={playabilityStatus:{status:'OK'},videoDetails:{videoId:id}};"
         "player.getPlayerResponse=()=>response;"
         "const before=position(id,false,0);"
         "response.streamingData={adaptiveFormats:[{drmFamilies:['FAIRPLAY']}]};"
         "[before,position(id,false,0),position(id,true,0),position('YE7VzlLtp-4',false,0)].join(',')"],
         @",protected,,");
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"player.querySelector('video').remove();player.classList.add('ytp-error');"
         "const missing=position(id,false,0);player.getPlayerState=()=>2;"
         "[missing,position(id,false,0)].join(',')"], @"protected,");
}

- (void)testYouTubeProtectedLateHandoffForwardsPlayOnlyOnce {
    BrowserWebView *page = [self protectedYouTubeFixture];
    [page stringByEvaluatingJavaScriptFromString:@"state=2"];
    for (int i=0; i<2; i++) {
        [page tryProtectedYouTubePlayback:@"d1cjv4So_Ys" requested:YES afterEmbed:YES];
    }
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"starts"], @"1");
    page = [self protectedYouTubeFixture];
    [page tryProtectedYouTubePlayback:@"d1cjv4So_Ys" requested:NO afterEmbed:YES];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"starts"], @"0");
}

- (void)testYouTubeRetainsLoginResponseBeforePromptIsCreated {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    [page stringByEvaluatingJavaScriptFromString:
        @"player.getPlayerResponse=()=>({playabilityStatus:{status:'LOGIN_REQUIRED'}})"];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"getComputedStyle(player).opacity"], @"1");
}

- (void)testYouTubeRetainsLoginPromptAndFallsBackOnUnsupportedMedia {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    [page stringByEvaluatingJavaScriptFromString:
        @"player.getPlayerResponse=()=>({playabilityStatus:{status:'LOGIN_REQUIRED'}});"
         "const prompt=document.createElement('yt-playability-error-supported-renderers');"
         "prompt.textContent='Sign in';document.body.append(prompt)"];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    [self loadPlayerFixture:page url:@"https://www.youtube.com/watch?v=YE7VzlLtp-4"];
    [page stringByEvaluatingJavaScriptFromString:
        @"Object.defineProperty(player.querySelector('video'),'error',{value:{code:4}})"];
    XCTAssertTrue([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"getComputedStyle(player).opacity"], @"0");
}

- (BOOL)embedReadyToReveal:(BrowserWebView *)embed {
    XCTestExpectation *checked = [self expectationWithDescription:@"Embed startup"];
    __block BOOL result = NO;
    [embed checkYouTubeEmbedWithCompletion:^(BOOL ready, BOOL restricted) {
        XCTAssertFalse(restricted);
        result = ready;
        [checked fulfill];
    }];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    return result;
}

- (void)testYouTubeStartupWaitsPastPosterButShowsPlayableVideoAndPrompts {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    NSString *html = @"<div id='movie_player'>Video title<video></video><div role='dialog' hidden>Menu</div></div>"
        "<script>const p=document.getElementById('movie_player'),v=p.querySelector('video');"
        "let state=3;p.getPlayerState=()=>state;"
        "Object.defineProperties(v,{currentTime:{value:137},readyState:{value:0,writable:true},"
            "seeking:{value:false,writable:true},videoWidth:{value:1920},paused:{value:false}})</script>";
    [self loadHTML:html inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?autoplay=1&start=137"];
    XCTAssertFalse([self embedReadyToReveal:embed]);
    [embed stringByEvaluatingJavaScriptFromString:@"v.readyState=4;state=1;v.seeking=true"];
    XCTAssertFalse([self embedReadyToReveal:embed]);
    [embed stringByEvaluatingJavaScriptFromString:@"v.seeking=false"];
    XCTAssertTrue([self embedReadyToReveal:embed]);
    for (NSString *setup in @[@"state=2", @"state=5", @"p.className='ad-showing'",
                              @"p.className='ytp-error'", @"p.className='';p.querySelector('[role=dialog]').hidden=false"]) {
        [embed stringByEvaluatingJavaScriptFromString:[@"v.readyState=0;state=3;" stringByAppendingString:setup]];
        XCTAssertTrue([self embedReadyToReveal:embed], @"%@", setup);
    }
    [self loadHTML:html inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?autoplay=0"];
    XCTAssertTrue([self embedReadyToReveal:embed]);
}

- (void)testResumedPictureCanOutrunYouTubeBufferingState {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:
        @"<div id='movie_player'><video class='html5-main-video'></video></div>"
         "<script>const p=document.querySelector('#movie_player'),v=p.querySelector('video');"
         "p.getPlayerState=()=>3;"
         "Object.defineProperties(v,{currentSrc:{value:'first',writable:true},currentTime:{value:0,writable:true},readyState:{value:3},"
            "videoWidth:{value:1920},paused:{value:false,writable:true},seeking:{value:false,writable:true}})</script>"
        inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?autoplay=1&start=137"];
    XCTAssertFalse([self embedReadyToReveal:embed]);
    // The resume target can appear on the clock before a single frame plays.
    [embed stringByEvaluatingJavaScriptFromString:@"v.currentTime=137"];
    XCTAssertFalse([self embedReadyToReveal:embed]);
    XCTAssertFalse([self embedReadyToReveal:embed]);
    [embed stringByEvaluatingJavaScriptFromString:@"v.seeking=true;v.currentTime=137.1"];
    XCTAssertFalse([self embedReadyToReveal:embed]);
    [embed stringByEvaluatingJavaScriptFromString:@"v.seeking=false;v.paused=true;v.currentTime=137.2"];
    XCTAssertFalse([self embedReadyToReveal:embed]);
    [embed stringByEvaluatingJavaScriptFromString:
        @"v.paused=false;const old=document.createElement('video');old.hidden=true;p.prepend(old)"];
    XCTAssertFalse([self embedReadyToReveal:embed]);
    [embed stringByEvaluatingJavaScriptFromString:@"v.currentSrc='replacement';v.currentTime=137.35"];
    XCTAssertFalse([self embedReadyToReveal:embed]);
    [embed stringByEvaluatingJavaScriptFromString:@"v.currentTime=137.5"];
    XCTAssertTrue([self embedReadyToReveal:embed]);
}

- (BOOL)embedIsRestricted:(BrowserWebView *)embed {
    XCTestExpectation *checked = [self expectationWithDescription:@"YouTube embed status"];
    __block BOOL result = NO;
    [embed checkYouTubeEmbedWithCompletion:^(BOOL ready, BOOL restricted) {
        XCTAssertNotEqual(ready, restricted); // Fixture always has visible content.
        result = restricted;
        [checked fulfill];
    }];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    return result;
}

- (void)testYouTubeEmbedRestrictionRequiresSameVideoAndWatchAction {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    NSString *html = @"<div class='ytp-error'>Localized message</div><script>"
        "const id='CMKUmFO0BhY',target={url:'https://www.youtube.com/watch?v='+id};"
        "const primaryButton={buttonViewModel:{onTap:{innertubeCommand:{urlEndpoint:target}}}};"
        "const model={primaryButton},state={status:'UNPLAYABLE',errorScreen:{playerInterstitialRenderer:"
        "{content:{interstitialViewModel:model}}}};"
        "window.ytcfg={get:key=>key==='PLAYER_VARS'?{video_id:id,embedded_player_response:"
        "JSON.stringify({previewPlayabilityStatus:state})}:null};</script>";
    [self loadHTML:html inView:embed url:@"https://www.youtube.com/embed/CMKUmFO0BhY?playsinline=1&autoplay=1"];
    XCTAssertTrue([self embedIsRestricted:embed]);
    for (NSString *status in @[@"OK", @"ERROR", @"LOGIN_REQUIRED"]) {
        [embed stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"state.status='%@'", status]];
        XCTAssertFalse([self embedIsRestricted:embed], @"%@", status);
    }
    [embed stringByEvaluatingJavaScriptFromString:@"state.status='UNPLAYABLE';target.url='/watch?v=YE7VzlLtp-4'"];
    XCTAssertFalse([self embedIsRestricted:embed]);
    [embed stringByEvaluatingJavaScriptFromString:@"target.url='https://example.org/watch?v='+id"];
    XCTAssertFalse([self embedIsRestricted:embed]);
    [embed stringByEvaluatingJavaScriptFromString:@"delete model.primaryButton"];
    XCTAssertFalse([self embedIsRestricted:embed]);
    [self loadHTML:html inView:embed url:@"https://www.youtube.com/embed/YE7VzlLtp-4"];
    XCTAssertFalse([self embedIsRestricted:embed]);
    [self loadHTML:html inView:embed url:@"https://example.org/embed/CMKUmFO0BhY"];
    XCTAssertFalse([self embedIsRestricted:embed]);
}

- (void)testYouTubeRestrictionRestoresOnceAndResetsForNextVideo {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:@"https://www.youtube.com/watch?v=CMKUmFO0BhY"];
    [page stringByEvaluatingJavaScriptFromString:
        @"const v=player.querySelector('video');Object.defineProperties(v,{currentTime:{value:137},error:{value:{code:4}}});"
         "const count=history.length;window[Symbol.for('com.hhq365.tvbro.watchCover')](true)"];
    [page restoreYouTubePageForVideoID:@"YE7VzlLtp-4"];
    XCTAssertEqual(self.embedRestrictionCount, 0u);
    XCTAssertTrue([self needsYouTubeEmbed:page]);
    [page restoreYouTubePageForVideoID:@"CMKUmFO0BhY"];
    [page restoreYouTubePageForVideoID:@"CMKUmFO0BhY"];
    XCTAssertEqual(self.embedRestrictionCount, 1u);
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"dispatchEvent(new Event('yt-navigate-finish'));"
         "[getComputedStyle(player).opacity,v.currentTime,v.isConnected,history.length===count].join(',')"], @"1,137,true,true");
    [page stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/watch?v=YE7VzlLtp-4');dispatchEvent(new Event('yt-navigate-finish'))"];
    NSPredicate *changed = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [BrowserYouTubeVideoID(page.pageURL, NULL) isEqual:@"YE7VzlLtp-4"];
    }];
    [self expectationForPredicate:changed evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    [page restoreYouTubePageForVideoID:@"CMKUmFO0BhY"];
    XCTAssertEqual(self.embedRestrictionCount, 1u);
    XCTAssertTrue([self needsYouTubeEmbed:page]);
}

- (void)testYouTubeBackCancelsPendingEmbedAndPreservesSiteProgressBar {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadPlayerFixture:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    __block BOOL lateDecision = NO;
    [page resolveYouTubePlayerForPage:page.pageURL completion:^(__unused NSURLRequest *request) {
        lateDecision = YES;
    }];
    [page stringByEvaluatingJavaScriptFromString:
        @"const card=document.createElement('ytd-rich-item-renderer');"
         "card.innerHTML='<a id=thumbnail href=/watch?v=d1cjv4So_Ys><ytd-thumbnail-overlay-resume-playback-renderer style=width:52%></ytd-thumbnail-overlay-resume-playback-renderer></a>';"
         "document.body.append(card);history.pushState({},'', '/');dispatchEvent(new PopStateEvent('popstate'))"];
    NSPredicate *returned = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return BrowserYouTubeIsListURL(page.pageURL);
    }];
    [self expectationForPredicate:returned evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertFalse(lateDecision);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const thumb=card.querySelector('a');[thumb.childElementCount,thumb.firstElementChild.style.width].join(',')"], @"1,52%");
}

- (BrowserWebView *)hoverFixture {
    BrowserWebView *tab = [[BrowserHoverFixture alloc] initWithUserAgent:@"TVBroTest" allowsInlineMediaPlayback:YES];
    tab.frame = CGRectMake(0, 0, 1280, 720);
    [tab layoutIfNeeded];
    tab.delegate = self;
    [self loadHTML:@"<ytd-rich-item-renderer><a href='/watch?v=d1cjv4So_Ys&amp;t=137'>"
          "<img style='width:300px;height:180px'></a></ytd-rich-item-renderer>"
          "<video></video>"
          "<script>Object.defineProperty(document,'hidden',{value:false});"
          "let enters=0;document.querySelector('ytd-rich-item-renderer').onmouseenter=()=>enters++;</script>"
         inView:tab url:@"https://www.youtube.com/"];
    return tab;
}

- (void)hoverInTab:(BrowserWebView *)tab overThumbnail:(BOOL)over {
    NSString *script = over
        ? @"[true,window[Symbol.for('com.hhq365.tvbro.preview')](document.querySelector('img'),20,20)||null]"
        : @"[false,window[Symbol.for('com.hhq365.tvbro.preview')](document.body,500,20)||null]";
    XCTestExpectation *hit = [self expectationWithDescription:@"Hover hit test"];
    [tab evaluateYouTubeHoverScript:script completion:^(BOOL interactive) {
        XCTAssertEqual(interactive, over);
        [hit fulfill];
    }];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (BrowserWebView *)waitForPreviewInTab:(BrowserWebView *)tab {
    [self hoverInTab:tab overThumbnail:YES];
    XCTAssertNil([tab valueForKey:@"youTubePreview"]);
    NSPredicate *started = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        BrowserWebView *preview = [tab valueForKey:@"youTubePreview"];
        return [preview.pageURL.path isEqual:@"/embed/d1cjv4So_Ys"] && !preview.isLoading;
    }];
    [self expectationForPredicate:started evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    BrowserWebView *preview = [tab valueForKey:@"youTubePreview"];
    XCTAssertEqual(preview.alpha, 0);
    return preview;
}

- (void)testPlaybackSharesRotatedCookiesAndSignOutWhilePreviewsStayIsolated {
    // A unique, offline host keeps this independent of any actual browsing data.
    NSString *url = [NSString stringWithFormat:@"https://%@.tvbro.test/", NSUUID.UUID.UUIDString];
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadHTML:@"<script>document.cookie='session=first; Path=/; Max-Age=60'</script>" inView:tab url:url];
    BrowserWebView *player = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:player url:url];
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:@"document.cookie"], @"session=first");
    [player stringByEvaluatingJavaScriptFromString:@"document.cookie='session=rotated; Path=/; Max-Age=60'"];

    BrowserWebView *list = [self hoverFixture];
    BrowserWebView *preview = [self waitForPreviewInTab:list];
    preview.delegate = self;
    [self loadHTML:@"<video></video>" inView:preview url:url];
    XCTAssertEqualObjects([preview stringByEvaluatingJavaScriptFromString:@"document.cookie"], @"");
    [preview stringByEvaluatingJavaScriptFromString:@"document.cookie='session=preview; Path=/; Max-Age=60'"];
    [list cancelYouTubePreview];

    [self loadHTML:@"<p>Account</p>" inView:tab url:url];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:@"document.cookie"], @"session=rotated");
    [tab stringByEvaluatingJavaScriptFromString:@"document.cookie='session=; Path=/; Max-Age=0'"];
    BrowserWebView *reopened = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:reopened url:url];
    XCTAssertEqualObjects([reopened stringByEvaluatingJavaScriptFromString:@"document.cookie"], @"");
}

- (void)waitForTitle:(NSString *)title inPage:(BrowserWebView *)page {
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"title == %@", title]
              evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testYouTubeTabFollowsVideoAndLateTitleWithoutReloading {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<title>(1) YouTube</title><div id=movie_player></div>"
        "<script>document.querySelector('#movie_player').getVideoData=()=>({video_id:'CMKUmFO0BhY',title:'First video'})</script>"
            inView:page url:@"https://www.youtube.com/"];
    // WebKit may publish the title just after its navigation-finished callback.
    [self waitForTitle:@"YouTube" inPage:page];
    [page stringByEvaluatingJavaScriptFromString:@"history.pushState({},'', '/watch?v=CMKUmFO0BhY')"];
    [self waitForTitle:@"First video" inPage:page];
    // The previous player's metadata must not label the next video.
    [page stringByEvaluatingJavaScriptFromString:@"history.pushState({},'', '/watch?v=YE7VzlLtp-4')"];
    [self waitForTitle:@"YouTube" inPage:page];
    [page stringByEvaluatingJavaScriptFromString:@"document.title='(2) Second video - YouTube'"];
    [self waitForTitle:@"Second video - YouTube" inPage:page];
    [page stringByEvaluatingJavaScriptFromString:@"document.title='（3） 新标题 - YouTube'"];
    [self waitForTitle:@"新标题 - YouTube" inPage:page];
}

// WebKit only delivers animation frames and resize observations to visible views.
- (BrowserWebView *)visibleWatchTab {
    BrowserWebView *page = [self webViewForPlayback:NO];
    UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"keyWindow != nil"] evaluatedWithObject:scene handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    [scene.keyWindow addSubview:page];
    [self addTeardownBlock:^{ [page removeFromSuperview]; }];
    return page;
}

- (void)testYouTubeQualityMenuFitsHighestAndAutoWithoutScrolling {
    BrowserWebView *page = [self visibleWatchTab];
    NSString *html = @"<!doctype html><meta name=viewport content='width=device-width,initial-scale=1'><style>"
        "body{margin:0}#movie_player{position:relative;width:920px;height:520px;overflow:hidden}"
        ".ytp-settings-menu{position:absolute;right:12px;bottom:62px;overflow:hidden}"
        ".ytp-panel{position:absolute;top:0;bottom:0;overflow:auto}"
        ".ytp-panel-header{height:57px}.ytp-panel-menu{display:table;padding:8px;width:100%;box-sizing:border-box}"
        ".ytp-menuitem{display:table-row;height:48px}.ytp-menuitem-label{display:table-cell}</style>"
        "<div id=movie_player><button class=ytp-settings-button>Settings</button>"
        "<div class=ytp-settings-menu style='width:251px;height:386px'>"
        "<div class=ytp-popup-content><div class='ytp-panel ytp-quality-menu' style='width:251px;height:386px'>"
        "<div class=ytp-panel-header>Quality</div><div class=ytp-panel-menu style='height:280px'></div>"
        "</div></div></div></div><script>"
        "const player=document.getElementById('movie_player'),panel=player.querySelector('.ytp-panel'),"
        "menu=player.querySelector('.ytp-settings-menu'),list=panel.querySelector('.ytp-panel-menu');"
        "const clicks=[],rows=['2160p60 4K','1440p','1080p','720p','480p','360p','240p','144p','Auto'].map(name=>{"
        " const row=document.createElement('div');row.className='ytp-menuitem';row.role='menuitemradio';"
        " row.setAttribute('aria-checked',name==='Auto');row.onclick=()=>clicks.push(name);"
        " row.innerHTML='<div class=ytp-menuitem-label>'+name+'</div>';list.append(row);return row});"
        "const rect=e=>e.getBoundingClientRect(),hit=e=>{const r=rect(e);"
        "return document.elementFromPoint(r.left+r.width/2,r.top+r.height/2)};"
        "function fits(){return rect(menu).top>=rect(player).top && panel.scrollTop===0 &&"
        " panel.scrollHeight<=panel.clientHeight+1 && rows.every(row=>row.contains(hit(row)) &&"
        " rect(row).top>=rect(menu).top && rect(row).bottom<=rect(menu).bottom+1)}"
        "</script>";
    [self loadHTML:html inView:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"window[Symbol.for('com.hhq365.tvbro.watchPlayer')]('d1cjv4So_Ys',true);"
         "panel.scrollTop=panel.scrollHeight;rows[0].contains(hit(rows[0]))"], @"0");
    [page stringByEvaluatingJavaScriptFromString:@"player.querySelector('button').click()"];
    for (NSString *size in @[@"920px", @"640px", @"920px"]) {
        [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
            @"player.style.width='%@';player.style.height='%@';true", size, [size isEqual:@"640px"] ? @"360px" : @"520px"]];
        [self expectationForPredicate:[NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            return [[page stringByEvaluatingJavaScriptFromString:@"fits()"] boolValue];
        }] evaluatedWithObject:page handler:nil];
        [self waitForExpectationsWithTimeout:4 handler:nil];
    }
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"[clicks.length,rows[8].getAttribute('aria-checked'),scrollY].join()"], @"0,true,0");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"hit(rows[0]).click();hit(rows[8]).click();clicks.join()"], @"2160p60 4K,Auto");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"document.dispatchEvent(new Event('yt-navigate-start'));menu.offsetHeight"], @"386");
}

- (void)testYouTubeSettingsCloseWithoutSendingInputToTheVideo {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    NSString *html = @"<!doctype html><style>"
        "#movie_player,ytw-scrim{position:fixed;inset:0}"
        "bottom-sheet-layout{position:fixed;inset:50% 25% 0}"
        "[role=menuitem]{display:block;height:50%}"
        "</style><div id=movie_player></div>"
        "<bottom-sheet-container role=dialog></bottom-sheet-container>"
        "<bottom-sheet-container role=dialog id=sheet>"
        "<ytw-scrim></ytw-scrim><bottom-sheet-layout><div role=menuitem><span>Quality</span></div></bottom-sheet-layout>"
        "<button class=close-button aria-label=Close></button></bottom-sheet-container>"
        "<script>const controls=window[Symbol.for('com.hhq365.tvbro.playerControls')];"
        "const panel=document.getElementById('sheet'),closeButton=panel.querySelector('button');"
        "let selections=0,moves=0;"
        "document.getElementById('movie_player').onmousemove=()=>moves++;"
        "panel.querySelector('[role=menuitem]').onclick=()=>selections++;"
        "panel.querySelector('ytw-scrim').onclick=closeButton.onclick=()=>panel.hidden=true;</script>";
    [self loadHTML:html inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"controls('hover',.1,.1);controls('select',.5,.9);controls('select',.5,.6);"
         "[moves,selections,panel.hidden].join(',')"], @"0,1,false");
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"[controls('settingsVisible'),controls('back'),panel.hidden,controls('settingsVisible'),"
         "moves,controls('back'),controls('select',.1,.1)].join(',')"],
        @"true,handled,true,false,0,,toggle");
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"panel.hidden=false;controls('select',.1,.1)==='handled' && panel.hidden"], @"1");
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:
        @"panel.hidden=false;const r=closeButton.getBoundingClientRect();"
         "r.width===48 && r.height===48 && r.right===innerWidth-24 && r.y===0 && "
         "getComputedStyle(closeButton,'::before').width==='22px' && "
         "controls('select',(r.x+r.width/2)/innerWidth,(r.y+r.height/2)/innerHeight)==='handled' && panel.hidden"], @"1");
}

- (BOOL)supportsHLSReplies:(BrowserWebView *)embed {
    id controller = [embed valueForKey:@"contentController"];
    return [NSClassFromString(@"WKContentWorld") respondsToSelector:NSSelectorFromString(@"pageWorld")] &&
        [controller respondsToSelector:NSSelectorFromString(@"addScriptMessageHandlerWithReply:contentWorld:name:")] &&
        [controller respondsToSelector:NSSelectorFromString(@"removeScriptMessageHandlerForName:contentWorld:")];
}

- (NSString *)runHLSCommands:(NSString *)commands inView:(BrowserWebView *)embed {
    NSString *script = [NSString stringWithFormat:
        @"window.hlsResult=null;(async()=>{"
         "const handler=window.webkit.messageHandlers.tvBroHLS;"
         "const send=(op,id,fields)=>handler.postMessage({op,id,...fields});"
         "const rejected=promise=>promise.then(()=>false,()=>true);"
         "const put=text=>send('put','current',{name:'video.m3u8',data:btoa(text)});"
         "%@})().then(result=>window.hlsResult=String(result),err=>window.hlsResult=String(err));true", commands];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:script], @"1");
    NSPredicate *finished = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[embed stringByEvaluatingJavaScriptFromString:@"window.hlsResult!==null"] isEqual:@"1"];
    }];
    [self expectationForPredicate:finished evaluatedWithObject:embed handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    return [embed stringByEvaluatingJavaScriptFromString:@"window.hlsResult"];
}

- (BrowserWebView *)adaptiveWatchFixture {
    BrowserWebView *page = [self youTubePlaybackFixtureWithQuery:@""];
    [page stringByEvaluatingJavaScriptFromString:
        @"const id='d1cjv4So_Ys',r={videoDetails:{videoId:id,lengthSeconds:'600'},"
         "playabilityStatus:{status:'OK'},streamingData:{adaptiveFormats:[{itag:137}]}};"
         "player.getPlayerResponse=()=>r;player.getAvailableQualityLevels=()=>['hd1080','hd720','auto'];"
         "player.pauseVideo=()=>state=2;player.playVideo=()=>{starts++;state=1};"
         "let target=null;player.seekTo=(time,allow)=>{seeks++;target=[time,allow]};"
         "Object.defineProperty(v,'duration',{value:600});"
         "let mediaState='ready';window[Symbol.for('com.hhq365.tvbro.watchMedia')]=expected=>expected===id?mediaState:null;"];
    return page;
}

- (BrowserWebView *)pageOnlyWatchFixture {
    BrowserWebView *page = [self adaptiveWatchFixture];
    [page stringByEvaluatingJavaScriptFromString:@"r.playabilityStatus.playableInEmbed=false"];
    return page;
}

- (void)testYouTubePrefersEmbedEvenWithAdaptiveWatchPlayback {
    BrowserWebView *page = [self adaptiveWatchFixture];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.absoluteString,
                          @"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1&start=137");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"[starts,seeks,getComputedStyle(player).opacity].join()"], @"0,0,0");

    [page stringByEvaluatingJavaScriptFromString:
        @"state=1;mediaState='attached';r.playabilityStatus.playableInEmbed=true;"
         "r.playerConfig={playbackStartConfig:{startSeconds:45}}"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=45");
    [page stringByEvaluatingJavaScriptFromString:
        @"window[Symbol.for('com.hhq365.tvbro.handoff')](id,'embed','take')"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[state,starts,seeks].join()"], @"2,0,0");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"window[Symbol.for('com.hhq365.tvbro.handoff')](id,'embed','release',102.5,false);"
         "[state,starts,seeks,target].join()"], @"2,0,1,102.5,true");

    BrowserWebView *restored = [self adaptiveWatchFixture];
    restored.youTubeResume = BrowserYouTubeResumeRecord(restored.pageURL, 83);
    XCTAssertEqualObjects([self resolvedYouTubeRequest:restored].URL.query, @"playsinline=1&autoplay=0&start=83");
    XCTAssertEqualObjects([restored stringByEvaluatingJavaScriptFromString:@"[starts,seeks].join()"], @"0,0");
}

- (void)testYouTubeDisallowedEmbedStaysOnPageAfterDecoderError {
    BrowserWebView *page = [self pageOnlyWatchFixture];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    [page stringByEvaluatingJavaScriptFromString:
        @"mediaState='failed';document.dispatchEvent(new CustomEvent('tvbro-watch-failed',{detail:{videoID:id,paused:false}}))"];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"getComputedStyle(player).opacity"], @"1");
    [page stringByEvaluatingJavaScriptFromString:
        @"mediaState='attached';seconds=42;v.dispatchEvent(new Event('playing'))"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"youTubeResume.seconds == 42"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testWatchPagePlaysOnceWithoutChoosingQualityAndResumesPaused {
    BrowserWebView *page = [self pageOnlyWatchFixture];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"[starts,seeks,getComputedStyle(player).opacity,v.muted].join()"], @"1,0,1,false");
    BrowserWebView *restored = [self pageOnlyWatchFixture];
    restored.youTubeResume = BrowserYouTubeResumeRecord(restored.pageURL, 83);
    XCTAssertFalse([self needsYouTubeEmbed:restored]);
    XCTAssertEqualObjects([restored stringByEvaluatingJavaScriptFromString:
        @"[starts,state,seeks,target].join()"], @"0,2,1,83,true");
}

- (void)testWatchPageRecordsOnlyContentAndFallbackUsesActualPosition {
    BrowserWebView *page = [self pageOnlyWatchFixture];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    [page stringByEvaluatingJavaScriptFromString:
        @"v.dispatchEvent(new Event('playing'));player.classList.add('ad-showing');"
         "seconds=8;v.dispatchEvent(new Event('pause'));player.classList.remove('ad-showing')"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"youTubeResume.seconds == 137"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    [page stringByEvaluatingJavaScriptFromString:
        @"function fail(){document.dispatchEvent(new CustomEvent('tvbro-watch-failed',{detail:{videoID:id,paused:false}}))}"
         "r.playabilityStatus.playableInEmbed=true;mediaState='failed';fail();fail()"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"watchFallback != nil"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=1&start=137");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"getComputedStyle(player).opacity"], @"0");
}

- (void)testWatchPageRejectsStaleAndNonWatchHLSRequests {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    XCTSkipUnless([self supportsHLSReplies:tab], @"WebKit does not support message replies");
    [self loadPlayerFixture:tab url:@"https://www.youtube.com/results?search_query=video"];
    NSString *open = @"return rejected(send('open','current',{videoID:'d1cjv4So_Ys'}));";
    XCTAssertEqualObjects([self runHLSCommands:open inView:tab], @"true");
    [tab stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/watch?v=d1cjv4So_Ys');dispatchEvent(new Event('yt-navigate-finish'))"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"pageURL.path == '/watch'"] evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects([self runHLSCommands:
        @"const videoID='d1cjv4So_Ys';if(!await rejected(send('open','current')))return 'missing';"
         "if(!await rejected(send('open','current',{videoID:'YE7VzlLtp-4'})))return 'different';"
         "const url=await send('open','current',{videoID});"
         "if(new URL(url).hostname!=='127.0.0.1')return 'not local';"
         "await send('close','current',{videoID});"
         "return rejected(handler.postMessage({videoID,op:'position',seconds:-1,paused:false}))" inView:tab], @"true");
    [tab stringByEvaluatingJavaScriptFromString:
        @"history.pushState({},'', '/watch?v=YE7VzlLtp-4');dispatchEvent(new Event('yt-navigate-finish'))"];
    XCTAssertEqualObjects([self runHLSCommands:open inView:tab], @"true");
}

- (BrowserWebView *)watchPageWithPendingExit:(BrowserWatchExitFixture *)embed {
    BrowserWebView *page = [self adaptiveWatchFixture];
    [page stringByEvaluatingJavaScriptFromString:
        @"const hand=window[Symbol.for('com.hhq365.tvbro.handoff')];"
         "hand(id,'test','take');hand(id,'test','cache',11,false);"
         "const nav=document.createElement('nav');document.body.append(nav);"
         "nav.style='position:fixed;top:0;left:0;z-index:10000;display:flex';"
         "nav.innerHTML='<a href=/><span>Home</span></a><a href=/@example>Channel</a><button>Like</button>'"
             "+'<button type=submit>Search</button><a target=_blank href=/@other>Open</a>';"
         "for(const el of nav.children)el.style='flex:none;box-sizing:border-box;width:100px;height:60px';"
         "const events=[];nav.addEventListener('click',e=>{e.preventDefault();"
           "events.push([e.target.textContent,target?.[0],seeks].join(':'));"
           "if(e.target.textContent!=='Like')document.dispatchEvent(new Event('yt-navigate-start'))});"];
    page.youTubePlayer = (id)embed;
    return page;
}

- (BrowserWebView *)watchPageWithLogo:(BrowserWatchExitFixture *)embed {
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [page stringByEvaluatingJavaScriptFromString:
        @"const mast=document.createElement('ytd-masthead');document.body.append(mast);mast.append(nav);"
         "const logo=nav.firstElementChild;logo.id='logo'"];
    page.delegate = embed;
    return page;
}

- (UIView *)showWatchFrameOnEmptyHome:(BrowserWebView *)page {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    embed.snapshot = [UIView new];
    page.youTubePlayer = (id)embed;
    page.delegate = self;
    self.loaded = [self expectationWithDescription:@"Home committed without feed"];
    [page loadYouTubeHome:[NSURL URLWithString:@"https://www.youtube.com/"]];
    XCTAssertNotNil(embed.pending);
    XCTAssertNil(embed.snapshot.superview);
    embed.pending();
    embed.pending = nil;
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqualObjects(page.pageURL.path, @"/");
    XCTAssertNil(page.youTubePlayer);
    XCTAssertEqual(embed.snapshot.superview, page);
    XCTAssertFalse(embed.snapshot.userInteractionEnabled);
    XCTAssertTrue(embed.snapshot.accessibilityElementsHidden);
    XCTAssertFalse(page.scrollHistory.showingListSnapshot);
    return embed.snapshot;
}

- (void)waitForYouTubePage:(BrowserWebView *)page path:(NSString *)path {
    NSURL *wanted = [NSURL URLWithString:[@"https://www.youtube.com" stringByAppendingString:path]];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"pageURL == %@", wanted] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:18 handler:nil];
}

- (void)waitForHistoryInPage:(BrowserWebView *)page back:(BOOL)back forward:(BOOL)forward {
    NSPredicate *matches = [NSPredicate predicateWithFormat:@"canStepBack == %@ AND canStepForward == %@", @(back), @(forward)];
    [self expectationForPredicate:matches evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testPageHistoryArrowsFollowSameURLAndDiscardForwardBranch {
    BrowserWebView *page = [[BrowserPageHistoryFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    page.delegate = self;
    self.loaded = [self expectationWithDescription:@"Initial tab"];
    [page loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]]];
    [self waitForExpectationsWithTimeout:10 handler:nil];
    [self loadHTML:@"<p>Same URL</p>" inView:page url:@"https://example.org/"];
    XCTSkipUnless([[page stringByEvaluatingJavaScriptFromString:@"typeof window.navigation"] isEqual:@"object"],
                  @"Navigation API unavailable");
    [page stringByEvaluatingJavaScriptFromString:@"history.replaceState(1,'','/');history.pushState(2,'','/')"];
    [self waitForHistoryInPage:page back:YES forward:NO];
    [page goBack];
    [self waitForHistoryInPage:page back:NO forward:YES];
    [page goForward];
    [self waitForHistoryInPage:page back:YES forward:NO];
    [page goBack];
    [self waitForHistoryInPage:page back:NO forward:YES];
    [page stringByEvaluatingJavaScriptFromString:@"history.pushState(3,'')"];
    [self waitForHistoryInPage:page back:YES forward:NO];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"String(history.state)"], @"3");
}

- (void)testWatchAutoNextReturnsToFinishedVideoBeforeHome {
    // Exercise both site routers. A normal push must not gain a duplicate entry.
    for (NSString *method in @[@"replaceState", @"pushState"]) {
        BrowserWebView *page = [self webViewForPlayback:NO];
        [self loadHTML:@"<div id='movie_player'><video></video></div>"
                inView:page url:@"https://www.youtube.com/"];
        [page stringByEvaluatingJavaScriptFromString:
            @"const a='d1cjv4So_Ys',b='YE7VzlLtp-4',p=document.getElementById('movie_player');"
             "const id=()=>new URL(location.href).searchParams.get('v'),seeks=[];let starts=0;"
             "const hand=window[Symbol.for('com.hhq365.tvbro.handoff')];"
             "p.getVideoData=()=>({video_id:id()});p.getPlayerState=()=>2;"
             "p.getPlayerResponse=()=>({playabilityStatus:{status:'OK'},videoDetails:{videoId:id(),lengthSeconds:'600'},"
                "playerConfig:{playbackStartConfig:{startSeconds:12}}});"
             "p.pauseVideo=()=>{};p.playVideo=()=>starts++;p.seekTo=t=>seeks.push(t);p.getDuration=()=>600;"
             "history.replaceState({page:'home'},'', '/');"
             "history.pushState({page:'first'},'', '/watch?v='+a+'&t=12');"
             "hand(a,'test','take');hand(a,'test','sync',600,true);"
             "history.replaceState({page:'first',track:42},'', '/watch?v='+a+'&t=12&tracking=42');"
             // Let WebKit's user gesture expire on the delayed path. Its toolbar can
             // skip A even though A is still in window.navigation.entries().
             "const next=method=>setTimeout(()=>history[method]({page:'next'},'', '/watch?v='+b),"
                 "method==='pushState'?13000:30)"];
        NSString *first = @"/watch?v=d1cjv4So_Ys&t=12&tracking=42", *second = @"/watch?v=YE7VzlLtp-4";
        [self waitForYouTubePage:page path:first];
        [page stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:@"next('%@')", method]];
        [self waitForYouTubePage:page path:second];
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[history.length,history.state.page,seeks,starts].join()"],
                              @"3,next,600,0", @"%@", method);
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=0&start=12");
        XCTAssertTrue(page.canGoBack);
        [page goBack];
        [self waitForYouTubePage:page path:first];
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[history.state.page,history.state.track,starts].join()"],
                              @"first,42,0");
        XCTAssertEqualObjects([self resolvedYouTubeRequest:page].URL.query, @"playsinline=1&autoplay=0&start=12");
        XCTAssertTrue(page.canGoForward);
        [page goBack];
        [self waitForYouTubePage:page path:@"/"];
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"history.state.page"], @"home");
        XCTAssertTrue(page.canGoForward);
        [page goForward];
        [self waitForYouTubePage:page path:first];
        XCTAssertTrue(page.canGoForward);
        [page goForward];
        [self waitForYouTubePage:page path:second];
    }
}

- (void)testWatchAutoNextPreservesOriginalPlayerHistory {
    BrowserWebView *page = [self pageOnlyWatchFixture];
    // loadHTMLString supplies a base URL but leaves about:blank in session history.
    [page stringByEvaluatingJavaScriptFromString:@"history.replaceState({page:'first'},'',location.href)"];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const count=history.length;state=0;v.dispatchEvent(new Event('ended'));"
         "history.replaceState({next:1},'', '/watch?v=YE7VzlLtp-4');String(history.length-count)"], @"1");
    [self waitForYouTubePage:page path:@"/watch?v=YE7VzlLtp-4"];
    [page goBack];
    [self waitForYouTubePage:page path:@"/watch?v=d1cjv4So_Ys"];
}

- (void)testWatchAutoNextLeavesOtherReplacementsAndReplayAlone {
    for (NSString *setup in @[
        @"hand(id,'test','sync',50,false);",
        @"hand(id,'test','sync',600,true);hand(id,'test','cache',3,false);",
        @"hand(id,'test','sync',600,true);hand(id,'test','release');",
        @"hand(id,'test','sync',600,true);hand(id,'other','take');",
        @"hand(id,'test','sync',600,true);history.replaceState({},'',location.href+'&t=30');",
        @"hand(id,'test','sync',600,true);to='/';",
        @"hand(id,'test','sync',600,true);to='/watch?v='+id+'&t=0';",
        @"hand(id,'test','sync',600,true);to='/watch?v='+id+'&v=YE7VzlLtp-4';"
    ]) {
        BrowserWebView *page = [self adaptiveWatchFixture];
        NSString *script = [NSString stringWithFormat:
            @"const before=history.length,hand=window[Symbol.for('com.hhq365.tvbro.handoff')];"
             "let to='/watch?v=YE7VzlLtp-4';hand(id,'test','take');%@"
             "history.replaceState({label:'new'},'',to);[history.length-before,history.state.label].join()", setup];
        XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:script], @"0,new", @"%@", setup);
    }
}

- (void)testWatchAutoNextKeepsFinishedPageOnLocationReplace {
    BrowserWebView *page = [self adaptiveWatchFixture];
    BrowserWatchExitFixture *stop = [BrowserWatchExitFixture new];
    page.delegate = stop;
    XCTSkipUnless([[page stringByEvaluatingJavaScriptFromString:@"typeof window.navigation"] isEqual:@"object"],
                  @"Navigation API unavailable");
    // WebKit marks JavaScript evaluated directly by the app as a user action.
    // Trigger the site's navigations later and cancel them before any request.
    [page stringByEvaluatingJavaScriptFromString:
        @"const hand=window[Symbol.for('com.hhq365.tvbro.handoff')],requests=[];"
         "history.replaceState({first:true},'',location.href);"
         "navigation.addEventListener('navigate',e=>{"
             "if(!e.defaultPrevented)requests.push(e.navigationType);e.preventDefault()});"
         "setTimeout(()=>{"
             "hand(id,'test','take');hand(id,'test','sync',40,false);"
             "location.replace('/watch?v=YE7VzlLtp-4');"
             "hand(id,'test','sync',600,true);location.replace('/watch?v=YE7VzlLtp-4');"
             "location.replace('/');document.title=requests.join()"
         "},1200)"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"title == 'replace,push,replace'"]
             evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
}

- (void)testWatchLogoRetainsOneFrameUntilHomeHasContent {
    BrowserWebView *page = [[BrowserHomeFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    page.frame = CGRectMake(0, 0, 1280, 720);
    [page layoutIfNeeded];
    UIView *frame = [self showWatchFrameOnEmptyHome:page];
    XCTAssertTrue(CGRectEqualToRect(frame.frame, page.bounds));
    [page stringByEvaluatingJavaScriptFromString:
        @"document.body.innerHTML='<ytd-browse page-subtype=home>Fresh feed</ytd-browse>'"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"superview == nil"] evaluatedWithObject:frame handler:nil];
    [self waitForExpectationsWithTimeout:1.5 handler:nil];
    XCTAssertEqual(frame.alpha, 1.0); // Remove the frame without fading it over Home.
    XCTAssertTrue([page.scrollHistory beginUserInteraction]);
}

- (void)testWatchLogoFrameReleasesOnInterruptionAndDoesNotForwardHiddenClicks {
    BrowserWebView *page = [[BrowserHomeFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    UIView *frame = [self showWatchFrameOnEmptyHome:page];
    XCTAssertFalse([page.scrollHistory beginUserInteraction]);
    XCTAssertNil(frame.superview);
    XCTAssertTrue([page.scrollHistory beginUserInteraction]);
    frame = [self showWatchFrameOnEmptyHome:page];
    [page stopLoading];
    XCTAssertNil(frame.superview);
    frame = [self showWatchFrameOnEmptyHome:page];
    [page pauseAllMediaPlayback];
    XCTAssertNil(frame.superview);
    frame = [self showWatchFrameOnEmptyHome:page];
    [page handleMemoryWarning];
    XCTAssertNil(frame.superview);
}

- (void)testWatchLogoFrameOnlyReleasesForTheCurrentNavigationFailure {
    BrowserHomeFixture *page = [[BrowserHomeFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    embed.snapshot = [UIView new];
    page.youTubePlayer = (id)embed;
    page.pendingNavigation = [NSObject new];
    [page loadYouTubeHome:[NSURL URLWithString:@"https://www.youtube.com/"]];
    XCTAssertNotNil(embed.pending);
    embed.pending();
    embed.pending = nil;
    [page webView:nil didStartProvisionalNavigation:page.pendingNavigation];
    NSError *cancel = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
    [page webView:nil didFailProvisionalNavigation:[NSObject new] withError:cancel];
    XCTAssertEqual(embed.snapshot.superview, page);
    [page webView:nil didFailProvisionalNavigation:page.pendingNavigation withError:cancel];
    XCTAssertNil(embed.snapshot.superview);
    XCTAssertTrue([page.scrollHistory beginUserInteraction]);
}

- (void)testWatchLogoFrameExpiresIfHomeStaysEmpty {
    BrowserWebView *page = [[BrowserHomeFixture alloc] initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    UIView *frame = [self showWatchFrameOnEmptyHome:page];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"superview == nil"] evaluatedWithObject:frame handler:nil];
    [self waitForExpectationsWithTimeout:3.5 handler:nil];
    XCTAssertTrue([page.scrollHistory beginUserInteraction]);
}

- (void)testWatchLogoRequestsOneFreshHomeAfterSync {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithLogo:embed];
    embed.snapshot = [UIView new];
    [embed select:10 on:page];
    XCTAssertNotNil(embed.pending);
    XCTAssertEqual(embed.loadCount, 0u);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[events.length,seeks].join()"], @"0,0");
    [embed reply:42.75 on:page];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"loadCount > 0"] evaluatedWithObject:embed handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqual(embed.loadCount, 1u);
    XCTAssertEqualObjects(embed.lastLoad.URL.absoluteString, @"https://www.youtube.com/");
    XCTAssertEqual(embed.lastLoad.cachePolicy, NSURLRequestReloadIgnoringLocalCacheData);
    XCTAssertNil(embed.snapshot.superview); // The fixture declined this navigation.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[events.length,seeks,target,starts].join()"],
                          @"0,1,42.75,true,0");
}

- (void)testWatchLogoOpensHomeWithoutAnEmbed {
    BrowserWatchExitFixture *host = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithLogo:host];
    page.youTubePlayer = nil;
    [page stringByEvaluatingJavaScriptFromString:@"hand(id,'test','release')"];
    [host select:10 on:page];
    XCTAssertNil(host.pending);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"loadCount > 0"] evaluatedWithObject:host handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects(host.lastLoad.URL.absoluteString, @"https://www.youtube.com/");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"events.length"], @"0");
}

- (void)testWatchLogoRespectsNewTabsAndSupersedingSelections {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithLogo:embed];
    [embed select:10 on:page];
    dispatch_block_t earlier = embed.pending;
    XCTAssertNotNil(earlier);
    [embed select:110 on:page];
    earlier();
    [embed reply:72 on:page];
    [page stringByEvaluatingJavaScriptFromString:@"logo.target='_blank'"];
    [embed select:10 on:page];
    [embed reply:73 on:page];
    XCTAssertEqualObjects(embed.openedURL.absoluteString, @"https://www.youtube.com/");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"events.join()"], @"Channel:72:1");
    XCTAssertEqual(embed.loadCount, 0u);
}

- (void)testWatchHistoryPreservesEveryPressDuringOnePositionRead {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [page stringByEvaluatingJavaScriptFromString:
        @"history.back=()=>events.push('back@'+target?.[0]);"
         "history.forward=()=>events.push('forward@'+target?.[0])"];
    [page goBack];
    dispatch_block_t pending = embed.pending;
    XCTAssertNotNil(pending);
    [page goForward];
    [page goBack];
    XCTAssertEqual(embed.pending, pending);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"events.length"], @"0");
    [embed reply:29.5 on:page];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[events,seeks,starts].join()"],
                          @"back@29.5,forward@29.5,back@29.5,1,0");
}

- (void)testWatchHistoryDiscardsPendingPressesWhenTabIsParked {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [page stringByEvaluatingJavaScriptFromString:@"history.back=history.forward=()=>events.push('step')"];
    [page goBack];
    [page goForward];
    XCTAssertNotNil(embed.pending);
    [page pauseAllMediaPlayback];
    embed.pending();
    embed.pending = nil;
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"events.length"], @"0");
}

- (void)testRemoteBackRetainsNativeNavigationOutsideAdjacentVideos {
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:@"<p>List</p>" inView:page url:@"https://www.youtube.com/"];
    [page stringByEvaluatingJavaScriptFromString:
        @"history.replaceState({},'', '/');history.pushState({},'', '/watch?v=d1cjv4So_Ys');"
         "let calls=0;history.back=()=>calls++"];
    [self waitForYouTubePage:page path:@"/watch?v=d1cjv4So_Ys"];
    [page goBackFromRemote];
    [self waitForYouTubePage:page path:@"/"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"calls"], @"0");
}

- (void)testWatchLinksWaitForFreshPositionAndClickOriginalTargetOnce {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    for (NSNumber *x in @[@10, @110, @310]) {
        [embed select:x.integerValue on:page];
        XCTAssertNotNil(embed.pending);
        // Move the controls before the reply. Repeating the hit test would miss.
        [page stringByEvaluatingJavaScriptFromString:@"nav.style.top='100px'"];
        [embed reply:x.integerValue + 0.25 on:page];
        [page stringByEvaluatingJavaScriptFromString:@"nav.style.top='0'"];
    }
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[events,starts].join()"],
                          @"Home:10.25:1,Channel:110.25:2,Search:310.25:3,0");
}

- (void)testWatchNonNavigationControlDoesNotSyncOrSeek {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [embed select:210 on:page];
    XCTAssertNil(embed.pending);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[events,seeks].join()"], @"Like::0,0");
}

- (void)testWatchNewSelectionSupersedesOldClickAndRejectsReusedLinks {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [embed select:10 on:page];
    dispatch_block_t first = embed.pending;
    XCTAssertNotNil(first);
    [embed select:110 on:page];
    first();
    [embed reply:42 on:page];
    [embed select:10 on:page];
    [page stringByEvaluatingJavaScriptFromString:@"nav.firstChild.href='/@other'"];
    [embed reply:48 on:page];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"events.join()"], @"Channel:42:1");
}

- (void)testWatchClickFallsBackToCachedTimeAndRejectsANewSession {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [embed select:10 on:page];
    XCTAssertNotNil(embed.pending);
    embed.pending();
    embed.pending = nil;
    [embed select:110 on:page];
    [page stringByEvaluatingJavaScriptFromString:@"hand(id,'new','take')"];
    embed.pending();
    embed.pending = nil;
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[events,seeks].join()"], @"Home:11:1,1");
}

- (void)testWatchExitAcceptsTrackingChangesButChecksVideoAndExplicitStart {
    BrowserWebView *page = [self adaptiveWatchFixture];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"const hand=window[Symbol.for('com.hhq365.tvbro.handoff')];hand(id,'one','take');"
         "function move(query){history.replaceState({},'', '/watch?v='+query);dispatchEvent(new Event('yt-navigate-finish'))}"
         "move(id+'&feature=share#comments');hand(id,'one','sync',42.5,false);"
         "move(id+'&t=10');hand(id,'one','sync',90,false);"
         "hand(id,'two','take');move('YE7VzlLtp-4');hand(id,'two','sync',99,false);"
         "[seeks,target,starts].join()"], @"1,42.5,true,0");
}

- (void)testWatchParkedTabCancelsItsDeferredClick {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [embed select:10 on:page];
    XCTAssertNotNil(embed.pending);
    [page pauseAllMediaPlayback];
    embed.pending();
    embed.pending = nil;
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"events.length"], @"0");
}

- (void)testWatchSiteNavigationWaitsForSyncAndSupersededPolicyIsCancelled {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    BrowserWindowActionFixture *action = [BrowserWindowActionFixture new];
    action.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://www.youtube.com/feed/subscriptions"]];
    NSMutableArray *decisions = [NSMutableArray new];
    void (^navigate)(void) = ^{
        [page webView:nil decidePolicyForNavigationAction:action preferences:nil decisionHandler:^(NSInteger policy, id prefs) {
            [decisions addObject:@(policy)];
        }];
    };
    navigate(); // Subframe
    XCTAssertEqualObjects(decisions, (@[@1]));
    XCTAssertNil(embed.pending);
    action.mainFrame = YES;
    navigate();
    dispatch_block_t earlier = embed.pending;
    XCTAssertNotNil(earlier);
    navigate();
    XCTAssertEqual(decisions.count, 1u);
    earlier();
    [embed reply:83.5 on:page];
    XCTAssertEqualObjects(decisions, (@[@1,@0,@1]));
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[seeks,target].join()"], @"1,83.5,true");
}

- (void)testWatchNewTabWaitsAndDoesNotAlsoDispatchThePageClick {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [embed select:410 on:page];
    XCTAssertNil(embed.openedURL);
    XCTAssertNotNil(embed.pending);
    [embed reply:58 on:page];
    XCTAssertEqualObjects(embed.openedURL.absoluteString, @"https://www.youtube.com/@other");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[events.length,seeks,target].join()"], @"0,1,58,true");
}

- (void)testWatchLinkPolicyDoesNotRequestASecondPosition {
    BrowserWatchExitFixture *embed = [BrowserWatchExitFixture new];
    BrowserWebView *page = [self watchPageWithPendingExit:embed];
    [embed select:110 on:page];
    [embed reply:77 on:page];
    BrowserWindowActionFixture *action = [BrowserWindowActionFixture new];
    action.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://www.youtube.com/@example"]];
    action.mainFrame = YES;
    __block NSInteger decision = -1;
    [page webView:nil decidePolicyForNavigationAction:action preferences:nil decisionHandler:^(NSInteger policy, id prefs) {
        decision = policy;
    }];
    XCTAssertNil(embed.pending);
    XCTAssertEqual(decision, 1);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[events,seeks].join()"], @"Channel:77:1,1");
}

- (void)testWatchHandoffPausesAndSeeksOnlyMatchingVideoOnExit {
    BrowserWebView *page = [self adaptiveWatchFixture];
    NSString *result = [page stringByEvaluatingJavaScriptFromString:
        @"(()=>{const hand=window[Symbol.for('com.hhq365.tvbro.handoff')];"
         "state=1;hand(id,'one','take');if(state!==2||seeks)return 'pause';"
         "hand(id,'one','cache',137.5,false);if(seeks)return 'cache';"
         "document.dispatchEvent(new Event('yt-navigate-start'));"
         "if(seeks!==1||target.join()!=='137.5,true'||starts)return 'exit';"
         "hand(id,'two','take');hand(id,'one','release',99,false);"
         "player.classList.add('ad-showing');hand(id,'two','release',78,false);"
         "player.classList.remove('ad-showing');hand(id,'three','take');"
         "r.videoDetails.videoId='YE7VzlLtp-4';hand(id,'three','release',90,false);"
         "if(seeks!==1)return 'stale write';r.videoDetails.videoId=id;"
         "hand(id,'four','take');hand(id,'four','sync',600,true);hand(id,'four','release',600,true);"
         "return seeks===2&&target.join()==='600,true'&&starts===0?'ok':'finish'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testWatchHandoffSamplesRealEndAndIgnoresAdsAndSeeking {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadPlayerFixture:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const p=player,v=p.querySelector('video'),id='d1cjv4So_Ys';"
         "p.getVideoData=()=>({video_id:id});"
         "Object.defineProperties(v,{duration:{value:600},readyState:{value:4},currentTime:{value:27.25},"
         "seeking:{value:false,writable:true},ended:{value:false,writable:true}});"
         "const read=()=>window[Symbol.for('com.hhq365.tvbro.position')](id,true,0,true);"
         "if(read()?.join()!=='27,27.25,false')return 'time';"
         "p.classList.add('ad-showing');if(read())return 'ad';p.classList.remove('ad-showing');"
         "v.seeking=true;if(read())return 'seek';v.seeking=false;"
         "const key=Symbol.for('com.hhq365.tvbro.pendingPosition');window[key]=()=>true;"
         "if(read())return 'pending';window[key]=()=>false;v.ended=true;"
         "return read()?.join()==='0,600,true'?'ok':'duration'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testWatchRestoreIgnoresPrerollAndQueuedPlayUntilUserPlay {
    BrowserWebView *page = [self pageOnlyWatchFixture];
    page.youTubeResume = BrowserYouTubeResumeRecord(page.pageURL, 83);
    [page stringByEvaluatingJavaScriptFromString:
        @"player.classList.add('ad-showing');player.seekTo=(t,allow)=>{target=[t,allow];seeks++;state=1}"];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"[seeks,starts].join()"], @"0,0");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"player.classList.remove('ad-showing');v.dispatchEvent(new Event('loadedmetadata'));"
         "state=1;v.dispatchEvent(new Event('play'));[state,seeks,target,starts].join()"], @"2,1,83,true,0");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"v.click();player.playVideo();v.dispatchEvent(new Event('playing'));[state,seeks,starts].join()"], @"1,1,1");
}

- (void)testWatchFinishClearsResumeAndReplaySavesANewPosition {
    BrowserWebView *page = [self pageOnlyWatchFixture];
    [page requestYouTubePlaybackForURL:page.pageURL];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    page.youTubeResume = BrowserYouTubeResumeRecord(page.pageURL, 137);
    [page stringByEvaluatingJavaScriptFromString:@"state=0;v.dispatchEvent(new Event('ended'))"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"youTubeResume == nil"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    [page stringByEvaluatingJavaScriptFromString:
        @"state=1;seconds=8.999999999;v.dispatchEvent(new Event('playing'))"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"youTubeResume.seconds == 9"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testWatchRetriesOnlyAnUnstartedUserPlayAndCancelsItOnSuspend {
    BrowserWebView *page = [self pageOnlyWatchFixture];
    XCTAssertFalse([self needsYouTubeEmbed:page]);
    NSString *result = [page stringByEvaluatingJavaScriptFromString:
        @"(()=>{const watch=window[Symbol.for('com.hhq365.tvbro.watchPage')];"
         "const schedule=window.setTimeout,cancel=window.clearTimeout;let retry;"
         "window.setTimeout=fn=>retry=fn;window.clearTimeout=fn=>{if(fn===retry)retry=null};"
         "try{state=-1;watch.userPlay();if(!retry||starts)return 'early';"
         "retry();if(starts!==1)return 'missing';"
         "state=-1;watch.userPlay();state=2;retry();if(starts!==1)return 'paused';"
         "state=-1;watch.userPlay();watch.suspend();if(retry)return 'background';"
         "watch.userPlay();watch.leave();return retry?'stale':'ok';"
         "}finally{window.setTimeout=schedule;window.clearTimeout=cancel}})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeHLSBridgeValidatesPlaylistsAndIsolatesSessions {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1"];
    NSString *result = [self runHLSCommands:
        @"const first=await send('open','old'),root=await send('open','current');"
         "if(first===root||new URL(root).hostname!=='127.0.0.1')return 'session URL';"
         "if(!await rejected(send('close','old')))return 'stale close';"
         "const header='#EXTM3U\\n#EXT-X-VERSION:7\\n#EXT-X-TARGETDURATION:2\\n';"
         "const local=header+'#EXT-X-MAP:URI=\"video.mp4\"\\n#EXTINF:2.000000,\\nv0.m4s\\n';"
         "if(!await put(local))return 'local playlist';"
         "for(const invalid of ['bad header\\nv0.m4s\\n',header+'../v0.m4s\\n',"
            "local.replace('v0.m4s','https://example.org/v0.m4s'),"
            "local.replace('video.mp4','https://example.org/video.mp4')])"
            "if(!await rejected(put(invalid)))return 'unsafe playlist';"
         "await send('close','current');"
         "return rejected(put(local));" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeHLSBridgeResetsAndRejectsNonEmbedPages {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    NSString *official = @"https://www.youtube.com/embed/d1cjv4So_Ys";
    NSString *open = @"await send('open','current');return true;";
    NSString *closed = @"return rejected(send('close','current'));";
    [self loadHTML:@"<video></video>" inView:embed url:official];
    XCTAssertEqualObjects([self runHLSCommands:open inView:embed], @"true");
    [embed webViewWebContentProcessDidTerminate:[embed valueForKey:@"runtimeWebView"]];
    XCTAssertEqualObjects([self runHLSCommands:closed inView:embed], @"true");
    XCTAssertEqualObjects([self runHLSCommands:open inView:embed], @"true");
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/YE7VzlLtp-4"];
    XCTAssertEqualObjects([self runHLSCommands:closed inView:embed], @"true");
    for (NSString *url in @[@"https://www.youtube.com.example.org/embed/d1cjv4So_Ys",
                            @"https://www.youtube.com/watch?v=d1cjv4So_Ys"]) {
        [self loadHTML:@"<video></video>" inView:embed url:url];
        XCTAssertEqualObjects([self runHLSCommands:@"return rejected(send('open','current'));" inView:embed], @"true", @"%@", url);
    }
}

- (void)testYouTubeHLSPublishesOnlyContiguousMediaAndKeepsTheSameURL {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // Exercise actual IPC and playlist publication, replacing just the decoder.
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),"
             "audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),bytes=new Uint8Array([0,0,0,8,109,111,111,102]);"
         "const part=(start,header=init)=>({start,duration:2,end:start+2,init:header,bytes});"
         "s.video=v;s.pending=10.25;s.duration=20;s.readyState='open';"
         "video.parts=[part(10),part(12),part(14),part(18)];"
         "audio.parts=[part(9),part(11),part(13),part(15),part(17),part(19)];"
         "let loads=0;s.loadWindow=w=>{++loads;s.useWindow(w)};s.render();"
         "const h=s.hls;if(!h)return 'no HLS';"
         "try{"
             "while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "const url=s.url;if(!url?.endsWith('/index.m3u8')||s.base!==10||s.until!==16)return 'gap';"
             "if(h.tracks.some(t=>t.ended))return 'finalized audio before video';"
             "video.parts.splice(3,0,part(16,init.slice()));"
             "await h.update();"
             "if(s.url!==url||loads!==1||s.until!==20)return 'reload';"
             "const [a,b]=h.tracks[0].entries.slice(2);"
             "if(a.map===b.map||!h.tracks.every(t=>t.ended))return 'map';"
             "video.remove(0,9);if(h.closed)return 'history';"
             "video.remove(16,20);clearTimeout(s.watchdog);clearTimeout(s.timer);"
             "return h.closed&&!s.hls&&s.pending===v.currentTime;"
         "}finally{h.close()}" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeHLSKeepsPlayingWhenAutoQualityReplacesAQueuedVideoFragment {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // Feed two video headers through the parser and the real HLS bridge. Only the decoder is stubbed.
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.4D401F'),audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const word=n=>[0,0,n>>8,n&255],z=word(0),id=word(1),tag=t=>Array.from(t,c=>c.charCodeAt(0));"
         "const box=(t,...parts)=>{const data=parts.flat();return [...word(data.length+8),...tag(t),...data]};"
         "const init=(height,duration=2)=>box('moov',box('trak',box('tkhd',z,z,z,id),box('mdia',"
             "box('mdhd',z,z,z,id),box('hdlr',z,z,tag('vide')),"
             "box('minf',box('stbl',box('stsd',z,id,box('avc1',word(height))))))),"
             "box('mvex',box('trex',z,id,id,word(duration),z)));"
         "const frame=t=>[...box('moof',box('traf',box('tfhd',z,id),box('tfdt',z,word(t)),box('trun',z,id))),...box('mdat',0)];"
         "video.parse(new Uint8Array([...init(480),...frame(0),...frame(2),...frame(4)]));"
         "audio.parts=[...video.parts,{...video.parts[2],start:6,end:8}];"
         "v.src=URL.createObjectURL(s);s.duration=60;"
         "let loads=0;s.loadWindow=w=>{loads++;s.useWindow(w);s.pending=null};s.render();"
         "const h=s.hls;if(!h)return 'no HLS';"
         "try{"
             "while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "const url=s.url,track=h.tracks[0],queued=track.entries[2];"
             "if(!url||!queued||s.until!==6)return 'initial playlist';"
             "video.parse(new Uint8Array([...init(720),...frame(4),...frame(6)]));"
             "if(s.hls!==h||h.closed||s.holding||s.url!==url)return 'restarted';"
             "await h.update();"
             "if(loads!==1||s.until!==8||track.entries.length!==4||track.entries[2]!==queued)return 'replaced published media';"
             "if(track.entries[3].map===queued.map||video.parts[2].init!==track.init)return 'lost upgrade';"
             "video.parse(new Uint8Array([...init(480,1),...frame(6)]));"
             "return h.closed&&!s.hls&&s.holding?'ok':'ignored timeline change';"
         "}finally{v.removeAttribute('src');h.close()}" inView:embed];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeHLSPrunesPlayedMediaBeforePublishingTheLastLargeFragment {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // Count the full fragment sizes in both caches, but only send tiny box headers through WebKit.
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),header=btoa('\\0\\0\\0\\x08moof');"
         "const part=(start,mb)=>({start,duration:2,end:start+2,init,bytes:{length:mb*1024*1024,toBase64:()=>header}});"
         "v.src=URL.createObjectURL(s);s.duration=18;"
         "video.parts=Array.from({length:7},(_,i)=>part(2*i,8.5));"
         "audio.parts=Array.from({length:9},(_,i)=>part(2*i,0.125));"
         "let loads=0;s.loadWindow=w=>{++loads;s.useWindow(w);s.pending=null};s.render();const h=s.hls;"
         "if(!h)return 'no HLS';"
         "const files=new Map();let peak=0;"
         "const storeFile=h.put.bind(h),post=h.post.bind(h);"
         "h.put=(name,bytes)=>{files.set(name,bytes.length);peak=Math.max(peak,[...files.values()].reduce((a,b)=>a+b,0));"
             "if(peak>72*1024*1024)throw new Error('store full');return storeFile(name,bytes)};"
         "h.post=async(op,fields)=>{const reply=await post(op,fields);"
             "if(op==='remove')for(const name of fields.names)files.delete(name);return reply};"
         "try{while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "const url=s.url;if(!url||s.until!==14)return 'initial load';"
             "s.base=2.25;video.parts.push(part(14,8.5));s.trimBuffers();await h.update();"
             "s.base=4.25;video.parts.push(part(16,8.5));s.trimBuffers();s.endOfStream();"
             // Rewind during publication. The native cache still contains the target.
             "const updating=h.update();s.base=1.75;await updating;"
             "if(peak>72*1024*1024||h.closed||s.noHLS)return 'storage overflow';"
             "if(!files.has('v0.m4s')||h.tracks.some(t=>t.ended))return 'evicted rewind target';"
             "s.base=4.25;await h.update();"
             "if(!files.has('v2.m4s')||!files.has('video0.mp4')||!files.has('v8.m4s'))return 'lost media';"
             "return h.from===4&&s.buffered.end(0)===18&&s.until===18&&s.url===url&&loads===1&&h.tracks.every(t=>t.ended);"
         "}finally{v.removeAttribute('src');h.close()}" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeHLSUsesTheFullContiguousRangeForLargeSegments {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),header=btoa('\\0\\0\\0\\x08moof');"
         "const part=(start,duration,mb)=>({start,duration,end:start+duration,init,bytes:{length:mb*1024*1024,toBase64:()=>header}});"
         "v.src=URL.createObjectURL(s);s.duration=30;"
         "video.parts=Array.from({length:6},(_,i)=>part(5*i,5,10));"
         "audio.parts=Array.from({length:3},(_,i)=>part(10*i,10,0.125));"
         "s.loadWindow=w=>{s.useWindow(w);s.pending=null};"
         "try{if(s.partAt(video,0).end!==10)return 'oversize MP4';"
             "s.render();const h=s.hls;if(!h)return 'truncated HLS';"
             "while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "if(s.until!==30||!h.tracks.every(t=>t.ended))return 'incomplete playlist';"
             "let writes=0;const storeFile=h.put.bind(h);h.put=(...args)=>{writes++;return storeFile(...args)};"
             "s.base=28;await h.update();return writes===0&&h.tracks[0].entries.length===6;"
         "}finally{v.removeAttribute('src')}" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeHLSWaitsForTheLastFragmentOnBothTracks {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),bytes=new Uint8Array([0,0,0,8,109,111,111,102]);"
         "const part=(start,duration)=>({start,duration,end:start+duration,init,bytes});"
         "v.src=URL.createObjectURL(s);s.duration=20.05;"
         "video.parts=[part(0,10),part(10,10),part(20,0.05)];audio.parts=video.parts.slice();"
         "let early;s.loadWindow=w=>{s.useWindow(w);early=s.hls.tracks.some(t=>t.ended)};"
         "try{s.render();const h=s.hls;if(!h)return 'no HLS';"
             "while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "return !early&&s.until===20.05&&h.tracks.every(t=>t.ended&&t.index===3);"
         "}finally{v.removeAttribute('src')}" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeHLSClockStartsWithVideoEvenWhenAudioStartsLater {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),"
             "audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),bytes=new Uint8Array([0,0,0,8,109,111,111,102]);"
         "const part=(start,duration)=>({start,duration,end:start+duration,init,bytes});"
         "v.src=URL.createObjectURL(s);s.pending=101.49;s.duration=704.19;s.readyState='open';"
         "video.parts=[0,1,2,3,4].map(i=>part(98.26667+i*6,6));"
         "audio.parts=[0,1].map(i=>part(99.8458+i*10,10));"
         "s.batchStart=performance.now()-300;"
         "s.loadWindow=w=>s.useWindow(w);s.render();"
         "if(s.hls||s.url)return 'premature seek';"
         "clearTimeout(s.timer);s.timer=0;audio.parts.push(part(119.8458,10));s.render();"
         "const h=s.hls;if(!h)return 'no HLS';"
         "try{while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "v.crossOrigin='use-credentials';h.configurePlayer(v);h.close();"
             "if(v.crossOrigin!=='use-credentials')return 'changed existing CORS mode';"
             "return s.base===98.26667&&s.from===99.8458&&Math.abs((v.currentTime-s.base)-3.22333)<0.00001;"
         "}finally{v.removeAttribute('src');h.close()}" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeHLSWaitsForVideoAfterQualitySwitchAndRetriesOneStall {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),"
             "audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),bytes=new Uint8Array([0,0,0,8,109,111,111,102]);"
         "const part=(start,end)=>({start,duration:end-start,end,init,bytes});"
         "v.src=URL.createObjectURL(s);s.pending=4.5;s.duration=634.62;"
         "video.parts=[part(4.03,9.7),part(9.7,14.2),part(14.2,20.13)];"
         "audio.parts=[part(0,9.98),part(9.98,19.96),part(19.96,29.94)];"
         "let firstEnd;s.loadWindow=w=>{firstEnd=w.until;s.useWindow(w)};s.batchStart=performance.now()-700;"
         "try{s.render();if(s.hls||s.url||!s.timer)return 'premature playback';"
             "clearTimeout(s.timer);s.timer=0;video.parts.push(part(20.13,24.36));"
             "s.pending=9.2;s.render();if(s.hls||!s.timer)return 'counted video before seek';"
             "clearTimeout(s.timer);s.timer=0;s.pending=4.5;video.parts.push(part(24.36,27.43));"
             // Count forced MP4 windows without feeding mock fragments to the muxer.
             "const render=s.render.bind(s);let mp4=0;s.render=forceMP4=>forceMP4?++mp4:render();"
             "for(let i=1;i<=2;i++){"
                 // Simulate a missed overlap with 300 ms left on the visible MP4.
                 "if(i===2){s.base=4.5;s.pending=null;s.url=URL.createObjectURL(new Blob());s.until=4.8;}"
                 "s.render();const h=s.hls;if(!h)return 'missing HLS attempt '+i;"
                 "if(i===2&&(!s.loading||!s.holding||s.pending!==4.5))return 'clock not held';"
                 "while(h.busy)await new Promise(r=>setTimeout(r,10));"
                 "if(!h.url||firstEnd!==27.43||s.until!==27.43)return 'incomplete HLS';"
                 "h.fail(true);"
                 "if(s.hls||s.pending!==4.5||mp4!==i)return 'wrong fallback';"
             "}"
             "return s.noHLS===true;"
         "}finally{v.removeAttribute('src')}" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeHLSAllowsTimeForPictureAfterSeekWithoutDisablingStallRecovery {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/aqz-KE-bpKQ"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),bytes=new Uint8Array([0,0,0,8,109,111,111,102]);"
         "video.parts=[0,2,4].map(start=>({start,end:start+2,duration:2,init,bytes}));audio.parts=video.parts.slice();"
         "v.src=URL.createObjectURL(s);s.duration=60;s.loadWindow=w=>{s.useWindow(w);s.pending=null};"
         "Object.defineProperties(v,{paused:{value:false},readyState:{value:2}});"
         "let tick,clock=0,stalls=0;const interval=window.setInterval;"
         "Object.defineProperty(performance,'now',{configurable:true,value:()=>clock});"
         "try{window.setInterval=fn=>{tick=fn;return 0};s.render();window.setInterval=interval;"
             "const h=s.hls;if(!h||!tick)return 'no monitor';"
             "while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "h.fail=stalled=>{if(stalled)stalls++};"
             "clock=1600;v.dispatchEvent(new Event('seeked'));clock=2000;tick();"
             "if(stalls)return 'counted the seek as a stall';"
             "clock=4000;tick();if(stalls!==1)return 'lost stall recovery';"
             "clock=6100;v.dispatchEvent(new Event('seeked'));tick();"
             "return stalls===2?'ok':'lost hard timeout';"
         "}finally{window.setInterval=interval;delete performance.now;v.removeAttribute('src')}" inView:embed];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeStandbyCanStartBeforeALongVideoFragment {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),"
             "audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),bytes=new Uint8Array([0,0,0,8,109,111,111,102]);"
         "const part=(start,end)=>({start,duration:end-start,end,init,bytes});"
         "v.src=URL.createObjectURL(s);s.duration=634.62;s.base=50;s.until=59.1;"
         "s.url=URL.createObjectURL(new Blob());s.canOverlap=()=>true;"
         "video.parts=[part(48.07,52.1),part(52.1,59.1),part(59.1,62.2),part(62.2,68.2),part(68.2,72.37)];"
         "audio.parts=[part(49.92,59.91),part(59.91,69.89),part(69.89,79.88)];"
         "let cue,stream;s.prepare=(next,time)=>{stream=next.stream;cue=time};"
         "try{s.render();if(s.warming||s.hls)return 'started too early';"
             "s.base=51.2;s.render();const h=s.warming;if(!h)return 'missed boundary';"
             "while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "return stream===h&&cue===52.1&&h.base===cue&&v.currentTime===51.2;"
         "}finally{stream?.close();v.removeAttribute('src')}" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeMP4PreparesEarlyAndKeepsStandbyWhenTheLastFragmentArrives {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/aqz-KE-bpKQ"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // Minimal boxes for the real muxer. Intercept decoder startup so its seek can stay pending.
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource();"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.64002A'),audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const box=(name,...items)=>{const data=items.flat();return [0,0,0,data.length+8,...Array.from(name,c=>c.charCodeAt(0)),...data]};"
         "const z=[0,0,0,0],one=[0,0,0,1];"
         "const init=Uint8Array.from([...box('ftyp'),...box('moov',box('mvhd',z,z,z,one,z,z),"
             "box('trak',box('tkhd',z,z,z,one,z,z),box('mdia',box('mdhd',z,z,z,one,z))),box('mvex',box('trex',z,one)))]);"
         "const bytes=Uint8Array.from([...box('moof',box('mfhd',z,one),box('traf',box('tfhd',z,one),box('tfdt',z,z))),...box('mdat',0)]);"
         "const part=(start,end)=>({start,end,duration:end-start,init,bytes});"
         "video.parts=[part(599,606),part(606,611.5),part(611.5,630)];audio.parts=[part(599.07483,634.62458)];"
         "v.src=URL.createObjectURL(s);s.duration=634.62458;s.noHLS=true;s.from=569;s.until=606;"
         "const url=s.url=URL.createObjectURL(new Blob());let loads=0,cue;"
         "s.canOverlap=()=>true;s.prepare=(next,t)=>{cue=t;s.next=next;next.player=document.createElement('video')};"
         "s.loadWindow=w=>{loads++;URL.revokeObjectURL(w.url)};"
         "const tick=t=>{s.base=t;v.dispatchEvent(new Event('timeupdate'))};"
         "try{tick(597);if(s.next||loads)return 'too early';"
             "tick(600.5);const first=s.next;"
             "if(!first||first.until!==630||cue<603||cue>=605)return 'no time to prepare';"
             "video.parts.push(part(630,634.56667));s.endOfStream();tick(605.807);"
             "if(s.next!==first||loads||s.url!==url||s.holding)return 'interrupted at download completion';"
             "s.next=null;s.useWindow(first);tick(624.5);"
             "if(!s.next||s.next.until!==634.56667||loads)return 'lost final window';"
             "s.seek(580);return !s.next&&s.pending===580?'ok':'ignored explicit seek';"
         "}finally{v.removeAttribute('src')}})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeShortInitialBatchPlaysDirectlyOnHLS {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [self runHLSCommands:
        @"const s=new MediaSource(),v=document.querySelector('video');"
         "const video=s.addSourceBuffer('video/mp4; codecs=avc1.640028'),"
             "audio=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const init=new Uint8Array([0,0,0,8,102,116,121,112]),bytes=new Uint8Array([0,0,0,8,109,111,111,102]);"
         "const part=(start,end)=>({start,duration:end-start,end,init,bytes});"
         "v.src=URL.createObjectURL(s);s.pending=0;s.duration=704.19;"
         "video.parts=[part(0,3.63),part(3.63,8.16),part(8.16,12.26),part(12.26,18.03)];"
         "audio.parts=[part(0,9.98),part(9.98,19.96)];"
         "let cors;const load=s.loadWindow.bind(s);s.loadWindow=w=>{"
             "load(w);cors=v.crossOrigin;v.removeAttribute('src');"
         "};s.render();const h=s.hls;"
         "try{if(!h)return 'no HLS';while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "if(cors!=='anonymous'||v.hasAttribute('crossorigin'))return 'CORS lifetime';"
             "return s.url?.endsWith('/index.m3u8')&&s.until===18.03;"
         "}finally{v.removeAttribute('src')}" inView:embed];
    XCTAssertEqualObjects(result, @"true");
}

- (void)testYouTubeDecoderEndOnlyFinishesAtTheActualVideoEnd {
    // Install the adapter after substituting the decoder clock and flags.
    // WebKit sets both flags before dispatching timeupdate, pause and ended.
    BrowserWebView *view = [self webViewForPlayback:NO];
    [self loadHTML:@"<video playsinline></video>" inView:view url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf([[view stringByEvaluatingJavaScriptFromString:
        @"!!(window.MediaSource||window.ManagedMediaSource||window.WebKitMediaSource)"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSURL *url = [[NSBundle bundleForClass:BrowserWebView.class] URLForResource:@"BrowserYouTubeMediaSource" withExtension:@"js"];
    NSString *adapter = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    XCTAssertNotNil(adapter);
    [view stringByEvaluatingJavaScriptFromString:
        @"let stopped=false,clock=0;Object.defineProperties(HTMLMediaElement.prototype,{"
         "ended:{configurable:true,get:()=>stopped},paused:{configurable:true,get:()=>stopped},"
         "currentTime:{configurable:true,get:()=>clock,set:t=>clock=t}});"];
    [view stringByEvaluatingJavaScriptFromString:adapter];
    NSString *result = [view stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),events=[];"
         "for(const name of ['pause','ended'])v.addEventListener(name,()=>events.push(name));"
         "const fire=name=>v.dispatchEvent(new Event(name));"
         "for(const mode of ['cached','extended','unknown','short','mp4','final','paused']){"
             "const s=new MediaSource();v.src=URL.createObjectURL(s);s.duration=mode==='unknown'?NaN:150;"
             "s.url=URL.createObjectURL(new Blob());s.base=120;s.until=['extended','short','paused'].includes(mode)?130:150;"
             "let retries=0;s.render=()=>{if(s.holding)retries++};s.schedule=()=>{};"
             "if(['cached','extended','unknown'].includes(mode))s.hls={tracks:[{ended:true},{ended:true}],"
                 "close(){},fail(){retries++;s.stopHLS(v.currentTime)}};"
             "clock=mode==='final'?29.96:10;stopped=false;events.length=0;fire('playing');"
             "stopped=true;fire('timeupdate');"
             "const final=mode==='final';if(v.ended!==final||v.paused!==final)return 'flags '+mode;"
             "fire('pause');if(mode==='paused')v.pause();fire('ended');"
             "if(final){if(events.join()!=='pause,ended'||retries)return 'lost end'}"
             "else if(events.length||retries!==1||v.currentTime!==130||v.paused!==(mode==='paused')||v.ended)"
                 "return 'interrupted '+mode+' '+[events,retries,v.currentTime,v.paused,v.ended];"
             "v.removeAttribute('src');"
         "}return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)checkYouTubePauseWithScript:(NSString *)script {
    BrowserWebView *view = [self webViewForPlayback:NO];
    [self loadHTML:@"<div id='movie_player'><video class='html5-main-video' playsinline></video></div>"
           inView:view url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf([[view stringByEvaluatingJavaScriptFromString:
        @"!!(window.MediaSource||window.ManagedMediaSource||window.WebKitMediaSource)"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSURL *url = [[NSBundle bundleForClass:BrowserWebView.class] URLForResource:@"BrowserYouTubeMediaSource" withExtension:@"js"];
    NSString *adapter = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    XCTAssertNotNil(adapter);
    // Observe the local clock at native play(), before the adapter adds its window offset.
    NSString *fixture = [NSString stringWithFormat:
        @"(()=>{const v=document.querySelector('video'),calls=[],fire=name=>v.dispatchEvent(new Event(name));"
         "v.parentNode.getVideoData=()=>({video_id:'d1cjv4So_Ys'});"
         "let clock=5.76,stopped=false,ready=4;"
         "Object.defineProperties(HTMLMediaElement.prototype,{"
             "src:{configurable:true,get:()=>'',set:()=>{clock=ready=0;stopped=true}},"
             "readyState:{configurable:true,get:()=>ready},paused:{configurable:true,get:()=>stopped},"
             "currentTime:{configurable:true,get:()=>clock,set:t=>{clock=t;calls.push('seek@'+t.toFixed(2))}},"
             "pause:{configurable:true,value(){stopped=true}},"
             "play:{configurable:true,value(){calls.push('play@'+clock.toFixed(2));stopped=false;return Promise.resolve()}}});"
         "%@\n"
         "const s=new MediaSource();v.src=URL.createObjectURL(s);s.duration=120;"
         "s.url=URL.createObjectURL(new Blob());s.from=0;s.until=120;fire('playing');"
         "try{%@ return 'ok'}finally{v.removeAttribute('src')}})()", adapter, script];
    XCTAssertEqualObjects([view stringByEvaluatingJavaScriptFromString:fixture], @"ok");
}

- (void)testYouTubeResumeOnlyRepairsAResetDecoderClockBeforePlay {
    [self checkYouTubePauseWithScript:
        @"for(const base of [30,0]){"
             "s.base=s.from=base;"
             "v.pause();fire('pause');v.play();fire('playing');"
             "if(calls.splice(0).join()!=='play@5.76')return 'unnecessary seek '+base;"
             "v.pause();fire('pause');clock=0;v.play();fire('seeked');fire('playing');"
             "if(calls.join()!=='seek@5.76,play@5.76')return 'reset '+base+' '+calls;"
             "calls.length=0;"
         "}"
         "v.pause();fire('pause');v.currentTime=0;fire('seeked');v.play();fire('playing');"
         "if(calls.join()!=='seek@0.00,play@0.00')return 'ignored rewind '+calls;"];
}

- (void)testYouTubeResumeRepairsHLSRewindAfterFirstPlayingEvent {
    [self checkYouTubePauseWithScript:
        @"let closed=0,waiting=0;"
         "s.hls={close(){closed++}};"
         "s.render=force=>{if(force)s.loadWindow({url:URL.createObjectURL(new Blob()),base:4,from:4,until:20})};"
         "v.addEventListener('waiting',()=>waiting++);"
         "v.pause();fire('pause');v.currentTime=v.currentTime;v.play();"
         "clock=5.77;fire('playing');"
         "if(closed||calls.join()!=='play@5.76')return 'premature recovery '+calls;"
         "clock=0;fire('waiting');fire('timeupdate');"
         "if(closed!==1||waiting||!stopped||v.paused||v.currentTime!==5.76)return 'lost pause point '+v.currentTime;"
         "ready=4;fire('loadedmetadata');fire('seeked');fire('playing');"
         "if(calls.join()!=='play@5.76,seek@1.76,play@1.76')return 'wrong window offset '+calls;"
         "clock=2.25;fire('timeupdate');"
         "if(v.currentTime!==6.25||v.paused)return 'no progress';"];
}

- (void)testYouTubeResumeWaitsForReplacementMetadataAndHonorsAnotherPause {
    [self checkYouTubePauseWithScript:
        @"for(const cancel of [false,true]){"
             "v.pause();fire('pause');"
             "const next=new MediaSource();v.src=URL.createObjectURL(next);next.duration=120;"
             "next.loadWindow({url:URL.createObjectURL(new Blob()),base:0,from:0,until:120});"
             "calls.length=0;v.play();if(calls.length)return 'before metadata '+calls;"
             "if(cancel)v.pause();"
             "ready=4;fire('loadedmetadata');fire('seeked');"
             "if(cancel){if(!stopped||calls.some(c=>c.startsWith('play')))return 'cancelled '+calls}"
             "else{if(calls.join()!=='seek@5.76,play@5.76')return 'resume '+calls;fire('playing')}"
         "}"];
}

- (void)testYouTubeWindowChangePreservesPlayIntentUntilMetadata {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource(),events=[];"
         "const emit=name=>v.dispatchEvent(new Event(name));"
         "v.src=URL.createObjectURL(s);s.duration=300;s.url=URL.createObjectURL(new Blob());"
         "for(const name of ['pause','abort','emptied','loadstart'])v.addEventListener(name,()=>events.push(name));"
         "s.hold(137);v.play();s.loadWindow({url:URL.createObjectURL(new Blob()),base:135,from:135,until:165});"
         "for(const name of ['pause','abort','emptied','loadstart'])emit(name);"
         "if(events.length||v.paused||v.ended||v.currentTime!==137)return 'reset '+events;"
         "v.pause();emit('pause');if(!v.paused||events.join()!=='pause')return 'pause ignored';"
         "emit('loadedmetadata');if(!v.paused||s.playPending||s.holding)return 'resumed despite pause';"
         "v.removeAttribute('src');return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeSeekingToStartFinishesOnceWhenFirstFrameArrives {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video muted playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const s=new MediaSource(),v=document.querySelector('video'),log=[];"
         "v.src=URL.createObjectURL(s);"
         "for(const name of ['seeking','seeked'])v.addEventListener(name,()=>log.push(name));"
         "s.seek(0);s.loadWindow({url:URL.createObjectURL(new Blob([])),base:0,from:0,until:18});"
         "v.dispatchEvent(new Event('loadedmetadata'));log.push('metadata');"
         "v.dispatchEvent(new Event('loadeddata'));v.dispatchEvent(new Event('loadeddata'));"
         "v.removeAttribute('src');return log.join(',')})()"];
    XCTAssertEqualObjects(result, @"seeking,metadata,seeked");
}

- (void)testYouTubeResumedSeekNeedsAdvancingVideoAndFinishesOnlyOnce {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<body></body>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys?start=137"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{for(const mode of ['missing','native','replaced','new seek','detached']){"
            "const s=new MediaSource(),v=document.createElement('video');document.body.append(v);"
            "v.src=URL.createObjectURL(s);"
            "const windowAt135=()=>({url:URL.createObjectURL(new Blob()),base:135,from:135,until:160});"
            "const fire=name=>v.dispatchEvent(new Event(name));"
            "const tick=time=>{v.currentTime=time;fire('timeupdate')};"
            "let count=0;v.addEventListener('seeked',()=>count++);"
            "Object.defineProperties(v,{currentTime:{value:135,writable:true},paused:{value:true,writable:true},"
                "seeking:{value:false,writable:true},readyState:{value:4,writable:true},videoWidth:{value:1920,writable:true}});"
            "s.seek(137);s.loadWindow(windowAt135());fire('loadedmetadata');fire('loadeddata');"
            "v.paused=false;tick(135);tick(136);"
            "v.seeking=true;tick(137);tick(137.1);v.seeking=false;"
            "v.readyState=1;tick(137.2);tick(137.3);v.readyState=4;"
            "v.videoWidth=0;tick(137.4);tick(137.5);v.videoWidth=1920;"
            "tick(137.6);tick(137.6);v.seeking=true;tick(137.7);v.seeking=false;tick(137.8);"
            "if(count)return 'premature '+mode;"
            "if(mode==='native')fire('seeked');"
            "if(mode==='replaced')s.useWindow(windowAt135());"
            "if(mode==='new seek')s.seek(138);"
            "if(mode==='detached')v.removeAttribute('src');"
            "tick(138);tick(138.2);tick(138.5);"
            "v.removeAttribute('src');v.remove();"
            "if(count!==(mode==='missing'||mode==='native'?1:0))return mode+' '+count;"
         "}return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeMissingPictureRequiresContinuousPlaybackInOneWindow {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div><video playsinline></video></div>" inView:embed
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys?start=137"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const s=new MediaSource(),v=document.querySelector('video');v.src=URL.createObjectURL(s);"
         "Object.defineProperty(document,'hidden',{value:false,writable:true});"
         "Object.defineProperties(v,{paused:{value:false,writable:true},seeking:{value:false,writable:true},"
             "readyState:{value:3},videoWidth:{value:0,writable:true}});"
         "s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
         "const windowAt135=()=>({url:URL.createObjectURL(new Blob()),base:135,from:135,until:200});"
         "s.useWindow(windowAt135());"
         "let time=2,now=0,failures=0;"
         "const sample=s.missingPicture.bind(s);s.missingPicture=()=>sample(time,now);"
         "s.hls={fail(){failures++;s.hls=null}};"
         "function tick(seconds=0.5){time+=seconds;now+=500;v.dispatchEvent(new Event('timeupdate'))}"
         "function run(){for(let i=0;i<6;++i)tick()}"
         "run();if(failures)return 'no video track';"
         "s.addSourceBuffer('video/mp4; codecs=avc1.640028');"
         "for(const [obj,key,val] of [[v,'paused',true],[v,'seeking',true],[v,'videoWidth',1920],"
            "[document,'hidden',true],[s,'pending',137],[v.parentElement,'className','ad-showing']]){"
             "const saved=obj[key];obj[key]=val;run();obj[key]=saved;tick();tick();"
             "if(failures)return key;"
         "}"
         "tick();v.dispatchEvent(new Event('pause'));tick();tick();"
         "tick(137);tick();tick();now+=4000;tick();tick();tick();"
         "s.useWindow(windowAt135());tick();tick();tick();tick();"
         "if(failures)return 'seek, time gap or stale window';"
         "tick();tick();v.removeAttribute('src');return failures===1?'ok':'missing recovery';})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubePreloadKeepsDistantFragmentsWithinBudget {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const s=new MediaSource(),b=s.addSourceBuffer('video/mp4; codecs=avc1.640028');"
         "const part=(start,end)=>({start,end,bytes:new Uint8Array(8)});"
         "s.pending=18;b.parts=[part(16,20),part(120,125)];s.trimBuffers();"
         "if(b.parts.length!==2)return 'pruned preload';"
         "b.parts=Array.from({length:400},(_,i)=>part(i/20,(i+1)/20));s.trimBuffers();"
         "if(b.parts.length!==256||!s.partAt(b,18))return 'count limit';"
         "const chunk=(start,end,mib,sync)=>({start,end,bytes:{length:mib*1024*1024},sync});"
         "b.parts=[chunk(0,3,12,true),chunk(3,5,7,false),chunk(5,10,12,true),chunk(10,15,12,true),"
            "chunk(15,20,12,true),chunk(20,25,11,true)];"
         "s.pending=3.75;s.trimBuffers();"
         "if(b.parts.length!==5||s.partAt(b,3.75,true)?.parts[0].start!==0)return 'lost keyframe';"
         "b.parts.push(chunk(20,25,11,true));s.pending=6;s.trimBuffers();"
         "return b.parts[0].start===5&&b.parts.length===4})()"];
    XCTAssertEqualObjects(result, @"1");
}


- (void)testYouTubeEmbedOpensSeparateEmptyVideoAndAudioBuffers {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    // YouTube checks codec support while parsing its first script.
    NSString *html = @"<!doctype html><video muted playsinline></video><script>"
        "const avc='video/mp4; codecs=\"avc1.640028\"',aac='audio/mp4; codecs=\"mp4a.40.2\"';"
        "const support=[avc,aac].map(type=>window.MediaSource?.isTypeSupported(type)).join(',');"
        "</script>";
    [self loadHTML:html inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:@"support"], @"true,true");
    [embed stringByEvaluatingJavaScriptFromString:
        @"const source=new MediaSource(),url=URL.createObjectURL(source);let result='pending';"
         "source.addEventListener('sourceopen',()=>{"
             "try{const video=source.addSourceBuffer(avc),audio=source.addSourceBuffer(aac);"
                 "result=[source.readyState,source.sourceBuffers.length,video.buffered.length,audio.buffered.length].join(',')"
             "}catch(error){result=String(error)}"
         "},{once:true});"
         "document.querySelector('video').src=url"];
    NSPredicate *opened = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[embed stringByEvaluatingJavaScriptFromString:@"result!=='pending'"] isEqual:@"1"];
    }];
    [self expectationForPredicate:opened evaluatedWithObject:embed handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:@"URL.revokeObjectURL(url);result"], @"open,2,0,0");
}

- (void)testYouTubeAV1CapabilityQueriesKeepAVCAndCheckEveryProfile {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // The official embed checks numeric constraints on H.264 first. Only
    // the normalized codec string should reach WebKit's file decoder.
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const proto=HTMLMediaElement.prototype,native=proto.canPlayType;"
         "const avc='video/mp4; codecs=\"avc1.4d401e\"',av1='video/mp4; codecs=av01.0.',"
            "aac='audio/mp4; codecs=\"mp4a.40.2\"',ok=t=>MediaSource.isTypeSupported(t);"
         "try{"
            "proto.canPlayType=t=>t===avc||t===aac||/^video\\/mp4; codecs=\"av01\\.0\\.\\d\\dM\\.08\"$/.test(t)"
                "||t.includes('vp09')?'probably':'maybe';"
            "if(!ok(av1+'05M.08')||ok('video/mp4; codecs=av99.0.05M.08'))return 'AV1 probe';"
            "for(const hint of ['width=640','height=360','framerate=30','bitrate=300000'])"
                "if(!ok(avc+'; '+hint))return hint;"
            "const uhd='; width=3840; height=2160; framerate=60; bitrate=14778824';"
            "const s=new MediaSource(),v=s.addSourceBuffer(av1+'01M.08');"
            "for(const level of ['00','01','04','08','09','12','13']){"
                "const type=av1+level+'M.08'+(level==='13'?uhd:'');"
                "if(!ok(type))return type;v.changeType(type);"
            "}"
            "if(v.codec!=='av01.0.13M.08'||!ok(avc)||!ok(aac))return 'track codec';"
            "if(ok(av1+'13M.10'+uhd)||!ok('video/mp4; codecs=vp09.00.51.08')||ok(aac+'; height=360'))return 'unsafe';"
            "for(const hint of ['height=99999','width=99999','framerate=9999','bitrate=2000000000',"
                "'height=0','width=-1','height=3.5','height=360; height=720','bitrate=NaN',"
                "'width=3840; height=3840','cryptoblockformat=subsample','codecs=av01.0.08M.08',''])"
                "if(ok(avc+'; '+hint))return 'accepted '+hint;"
            "proto.canPlayType=t=>t===avc||t.includes('av01.0.04M.08')?'probably':'maybe';"
            "if(!ok(avc)||ok(avc+'; height=360')||ok(av1+'09M.08'))return 'SD-only decoder';"
            "return 'ok';"
         "}finally{proto.canPlayType=native}})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubePrefersAV1OnlyForEquivalentPlayableTracks {
    BrowserWebView *view = [self webViewForPlayback:NO];
    [self loadHTML:@"<video></video>" inView:view url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf([[view stringByEvaluatingJavaScriptFromString:
        @"!!(window.MediaSource||window.ManagedMediaSource||window.WebKitMediaSource)"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSURL *url = [[NSBundle bundleForClass:BrowserWebView.class] URLForResource:@"BrowserYouTubeMediaSource" withExtension:@"js"];
    NSString *adapter = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    XCTAssertNotNil(adapter);
    // Simulate AV1 support before installing the adapter, including on AVC-only simulators.
    [view stringByEvaluatingJavaScriptFromString:
        @"HTMLMediaElement.prototype.canPlayType=t=>t.includes('M.10')?'maybe':'probably'"];
    [view stringByEvaluatingJavaScriptFromString:adapter];
    NSString *result = [view stringByEvaluatingJavaScriptFromString:
        @"(()=>{const avc={itag:298,mimeType:'video/mp4; codecs=avc1.4D4020',width:1280,height:720,"
            "fps:60,bitrate:3200000,quality:'hd720',qualityLabel:'720p60'},"
            "av1={...avc,itag:398,mimeType:'video/mp4; codecs=\"av01.0.09M.08\"',bitrate:1700000,"
                "colorInfo:{transferCharacteristics:'COLOR_TRANSFER_CHARACTERISTICS_BT709'}},"
            "only={...avc,itag:136,fps:30,qualityLabel:'720p'},audio={itag:140,mimeType:'audio/mp4; codecs=mp4a.40.2'},"
            "data={adaptiveFormats:[avc,only,av1,audio],formats:[avc],serverAbrStreamingUrl:'https://example.org/abr'},"
            "player={playabilityStatus:{status:'OK'},videoDetails:{videoId:'d1cjv4So_Ys'},streamingData:data},"
            "read=x=>JSON.parse(JSON.stringify(x)),ids=r=>r.streamingData.adaptiveFormats.map(f=>f.itag).join(',');"
         "const direct=read(player),prefetch=read({endpoint:{watchEndpoint:{unserializedPrefetchData:{playerResponse:player}}}});"
         "if(ids(direct)!=='136,398,140'||direct.streamingData.formats[0].itag!==298)return 'direct';"
         "if(ids(prefetch.endpoint.watchEndpoint.unserializedPrefetchData.playerResponse)!=='136,398,140')return 'prefetch';"
         "for(const change of [{mimeType:'video/mp4; codecs=av01.0.09M.10'},{fps:30},{height:1080},{bitrate:50000001},"
             "{qualityLabel:'720p60 Premium'},{colorInfo:{transferCharacteristics:'COLOR_TRANSFER_CHARACTERISTICS_SMPTE2084'}},"
             "{drmFamilies:['protected']},{itag:null}]){"
             "const r=read({...player,streamingData:{...data,adaptiveFormats:[{...av1,...change},avc]}});"
             "if(!ids(r).includes('298'))return JSON.stringify(change);"
         "}"
         "for(const r of [{...player,videoDetails:{videoId:'aaaaaaaaaaa'}},"
             "{...player,videoDetails:{...player.videoDetails,isLive:true}},"
             "{...player,streamingData:{...data,serverAbrStreamingUrl:null}},"
             "{...player,streamingData:{...data,licenseInfos:[{}]}}])"
             "if(ids(read(r))!==ids(player))return 'unrelated response';"
         "if(ids(JSON.parse(JSON.stringify(player),(k,v)=>v))!==ids(player))return 'reviver';"
         "try{JSON.parse('{');return 'invalid JSON'}catch(e){if(!(e instanceof SyntaxError))return 'wrong error'}"
         "HTMLMediaElement.prototype.canPlayType=()=>{throw new Error('probe')};"
         "if(ids(read(player))!==ids(player))return 'failed probe';"
         "return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
    // Simulate a startup timeout before YouTube has opened the video buffer.
    // Capture the retry URL without reloading the fixture.
    NSString *retry = [view stringByEvaluatingJavaScriptFromString:
        @"(()=>{const s=new MediaSource(),v=document.querySelector('video'),timer=window.setTimeout,replace=history.replaceState;"
         "s.video=v;s.pending=42;let fire;"
         "try{window.setTimeout=f=>{fire=f;return 1};s.waitForData();"
            "history.replaceState=(state,title,url)=>{throw url};fire()"
         "}catch(url){return url.hash+','+url.searchParams.get('start')}"
         "finally{window.setTimeout=timer;history.replaceState=replace}})()"];
    XCTAssertEqualObjects(retry, @"#tvbro-avc,42");
}

- (void)testYouTubeAVCRetryDoesNotReadvertiseAV1 {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys#tvbro-avc"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const proto=HTMLMediaElement.prototype,native=proto.canPlayType;"
         "try{proto.canPlayType=()=>'probably';"
            "const ok=t=>MediaSource.isTypeSupported('video/mp4; codecs='+t);"
            "return ok('avc1.64002A')&&!ok('av01.0.09M.08')&&!ok('vp09.00.51.08')&&"
                "!ok('avc1.4d401e; height=360')&&MediaSource.isTypeSupported('audio/mp4; codecs=mp4a.40.2');"
         "}finally{proto.canPlayType=native}})()"];
    XCTAssertEqualObjects(result, @"1");
}

- (void)testYouTubeCodecSelectionKeepsTheHighestPlayableResolution {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const proto=HTMLMediaElement.prototype,native=proto.canPlayType;"
         "try{proto.canPlayType=()=>'probably';"
           "const ok=t=>MediaSource.isTypeSupported(t),web='video/webm; codecs=vp9',av1='video/mp4; codecs=av01.0.09M.08';"
           "if(!ok(av1))return 'AV1 policy';"
           "if(!ok(web)||!ok('video/webm; codecs=\"vp09.00.51.08.01.01.01.01.00\"; width=3840; height=2160; framerate=60; bitrate=26529656'))return 'VP9';"
           "for(const bad of [web+'; height=99999',web+'; bitrate=50000001','audio/webm; codecs=opus',"
               "'video/webm; codecs=vp09.02.51.10.01.09.16.09.00','video/webm; codecs=vp8','video/webm; codecs=av01.0.09M.08'])"
               "if(ok(bad))return bad;"
           "const track=(itag,mimeType,height)=>({itag,mimeType,width:height*16/9,height,fps:60,bitrate:1300000}),"
               "h=track(299,'video/mp4; codecs=avc1.64002A',1080),p=track(303,web,1080),a=track(399,av1,1080),"
               "ids=(...items)=>JSON.parse(JSON.stringify({playabilityStatus:{status:'OK'},videoDetails:{videoId:'d1cjv4So_Ys'},"
                 "streamingData:{serverAbrStreamingUrl:'https://example.org/abr',adaptiveFormats:items}}))"
                 ".streamingData.adaptiveFormats.filter(t=>ok(t.mimeType)).map(t=>t.itag).join(',');"
           "if(ids(p,h,a)!=='399')return 'same resolution';"
           "if(ids(h,track(247,web,720),track(398,av1,720))!=='299')return 'AVC ceiling';"
           "const q=track(315,web,2160);"
           "if(ids(a,p,h,q)!=='303,315')return 'VP9 ceiling';"
           "if(ids(p,h)!=='303')return 'no AV1';"
           "if(ids({...q,qualityLabel:'2160p60 HDR'},h)!=='299')return 'generic VP9 HDR';"
           "ids(p,h,a);"
           "const s=new MediaSource(),replace=history.replaceState;"
           "s.video=document.querySelector('video');s.pending=46;s.addSourceBuffer(av1);"
           "try{history.replaceState=(state,title,url)=>{throw url};s.sourceBuffers[0].appendBuffer(new Uint8Array(32))}"
           "catch(url){return url.hash+','+url.searchParams.get('start')}"
           "finally{history.replaceState=replace}"
         "}finally{proto.canPlayType=native}})()"];
    XCTAssertEqualObjects(result, @"#tvbro-vp9,46");
}

- (void)testYouTubeVP9WebMRepackagesPartialClustersAndOnlyLoadsHLS {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    XCTSkipUnless([self supportsHLSReplies:embed], @"WebKit does not support message replies");
    [self loadHTML:@"<video playsinline></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // A locally encoded 32x18 black frame sequence, six VP9 frames at 30 fps.
    NSString *result = [self runHLSCommands:
        @"const raw=Uint8Array.from(atob('FlSua9euAQAAAAAAAE7XgQFzxYjp8K1oNwsWr5yBACK1nIN1bmSIgQCGhVZfVlA5g4EBI+ODhAH8oFXgkLCBILqBEpqBAlWwhFW5"
          "gQFV7oEA7AEAAAAAAAACAAAfQ7Z1QNvngQCjwIEAAICCSYNCAAHwARYGOCQcGEoAACBAAGSL///lXb23/SskhXr7zdPyoCRyEjNu"
          "PymkNJQgETBR424BA2r/MACjk4EAIQCGAECSnEhQAAADcAAAQ0Cjk4EAQwCGAECSnEBO4AADcAAAQ0CjwIEAZICCSYNCAAHwARYG"
          "OCQcGEoAACBAAGSL///lXb23/SskhXr7zdPyoCRyEjNuPymkNJQgETBR424BA2r/MACjk4EAhQCGAECSnDhNQAADcAAAQ0Cjk4EA"
          "pwCGAECSnEhQAAADcAAAQ0A='),c=>c.charCodeAt(0));"
         "const s=new MediaSource(),v=document.querySelector('video'),proto=HTMLMediaElement.prototype,native=proto.canPlayType;"
         "const replace=history.replaceState;"
         "try{proto.canPlayType=()=>'probably';"
             "const b=s.addSourceBuffer('video/webm; codecs=vp9'),a=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
             "for(let i=0;i<100;++i)b.parse(raw.subarray(i,i+1));"
             "b.abort();b.parse(raw.subarray(92));"
             "const p=b.parts[0],tag=x=>String.fromCharCode(...x.slice(4,8));"
             "if(b.parts.length!==1||p.start!==0||p.end!==0.2||!p.sync||tag(p.init)!=='ftyp'||tag(p.bytes)!=='moof')return 'fMP4';"
             "const next=raw.slice(92);next[8]=200;b.parse(next);"
             "if(b.parts.length!==2||b.parts[1].start!==0.2)return 'timestamp';"
             "b.parts[1].sync=false;if(s.partAt(b,0.25,true).parts[0]!==p)return 'missing keyframe';"
             "a.parts=[{start:0,end:0.4,duration:0.4,init:p.init,bytes:p.bytes}];"
             "s.video=v;s.duration=100;s.pending=0;s.batchStart=performance.now()-1500;"
             "s.loadWindow=w=>s.useWindow(w);s.render();const h=s.hls;if(!h)return 'no HLS';"
             "while(h.busy)await new Promise(r=>setTimeout(r,10));"
             "if(!s.url?.endsWith('/index.m3u8')||h.tracks[0].codec!=='vp09.00.31.08')return 'wrong decoder';"
             "const t=h.tracks[0],first=t.entries[0].map;"
             "b.parts.push({...p,start:0.4,end:0.6,codec:'vp09.00.41.08',init:p.init.slice()});"
             "a.parts.push({...a.parts[0],start:0.4,end:0.8});"
             "await h.update();"
             "if(h.closed||t.entries.length!==3||t.entries[2].map===first)return 'VP9 level switch';"
             "s.pending=72;history.replaceState=(state,title,url)=>{throw url};"
             "try{h.fail(true)}catch(url){return url.hash+','+url.searchParams.get('start')}"
             "return 'unexpected Blob retry';"
         "}finally{s.hls?.close();history.replaceState=replace;proto.canPlayType=native}" inView:embed];
    XCTAssertEqualObjects(result, @"#tvbro-avc,72");
}

- (void)testYouTubeEmbedChecksTheActualMP4ProfileBeforeOfferingIt {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf(![[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // Test both decoder configurations, regardless of the simulator's hardware.
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const native=HTMLMediaElement.prototype.canPlayType;"
        "const types=['vp09.00.51.08','av01.0.13M.08','hvc1.1.6.L153.B0','avc1.640033'].map(c=>'video/mp4; codecs=\"'+c+'\"');"
        "const ok=type=>MediaSource.isTypeSupported(type);"
        "try{"
            "HTMLMediaElement.prototype.canPlayType=()=>'';"
            "if(types.some(ok))return 'unsupported decoder';"
            "HTMLMediaElement.prototype.canPlayType=type=>types.includes(type)?'probably':'maybe';"
            "if(!types.every(ok)||ok('video/mp4; codecs=\"av01.0.13M.10\"'))return 'wrong profile';"
            "const source=new MediaSource(),video=source.addSourceBuffer(types[0]);"
            "video.changeType(types[1]);"
            "for(const bad of ['video/webm; codecs=vp8','video/mp4bad','audio/mp4; codecs=vp09',"
                "'video/mp4; codecs=\"unknown,mp4a.40.2\"','video/mp4; codecs=av01.0.13M.10']){"
                "if(ok(bad))return 'accepted '+bad;"
                "try{video.changeType(bad);return 'changed to '+bad}catch(e){if(e.name!=='NotSupportedError')return e.name}"
            "}"
            "return 'ok';"
        "}finally{HTMLMediaElement.prototype.canPlayType=native}})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeInitialPlaybackWindowUsesTheEmbedStartBeforeTheSiteSeeks {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video playsinline></video>" inView:embed
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys?start=72"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource();v.src=URL.createObjectURL(s);"
         "const a=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2'),b=s.addSourceBuffer('video/mp4; codecs=avc1.640028');"
         "const part=(start,end)=>({start,end,bytes:new Uint8Array(8)});"
         "a.parts=[part(62,72)];s.trimBuffers();if(s.pending!=null)return 'end of fragment';"
         "a.parts.push(part(72,82));b.parts=[part(70,77)];s.trimBuffers();"
         "const t=v.currentTime,ready=s.partAt(a,t)&&s.partAt(b,t);"
         "v.removeAttribute('src');return ready&&t===72})()"];
    XCTAssertEqualObjects(result, @"1");
}

- (void)testYouTubeNonzeroFirstFragmentsSurvivePruningBeforeMetadata {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div><video playsinline></video></div>" inView:embed
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys?start=372"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video');"
         "const part=(start,end)=>({start,end,bytes:new Uint8Array(8)});"
         "for(const first of ['audio','video']){"
             "const s=new MediaSource();v.src=URL.createObjectURL(s);"
             "const a=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2'),b=s.addSourceBuffer('video/mp4; codecs=avc1.640028');"
             "for(const track of first==='audio'?[a,b]:[b,a]){"
                 "track.parts=[track===a?part(369,379):part(371,376)];s.trimBuffers();"
             "}"
             "const r=v.buffered;if(v.currentTime!==372||r.length!==1||r.start(0)!==371||r.end(0)!==376)return 'lost start';"
             "v.removeAttribute('src');"
         "}"
         "const s=new MediaSource();v.src=URL.createObjectURL(s);"
         "const b=s.addSourceBuffer('video/mp4; codecs=avc1.640028');"
         "v.parentNode.className='ad-showing';b.parts=[part(370,380)];s.trimBuffers();"
         "if(s.pending!=null)return 'ad';v.parentNode.className='';"
         "b.parts=[part(0,8)];s.trimBuffers();if(s.pending!=null)return 'unrelated';"
         "v.currentTime=0;b.parts=[part(370,380)];s.trimBuffers();"
         "if(s.pending!==0)return 'seek';"
         "v.removeAttribute('src');return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeLargeFragmentsKeepTheCurrentTimeAndReportOnlyPlayableRanges {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf(![[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // Simulate a high bitrate without allocating real 4K frames.
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const source=new MediaSource();source.video={currentTime:6};"
        "const video=source.addSourceBuffer('video/mp4; codecs=avc1.640028'),audio=source.addSourceBuffer('audio/mp4; codecs=mp4a.40.2');"
        "const part=(start,end,mb)=>({start,end,bytes:{length:mb*1024*1024}});"
        "video.parts=[0,5,10,15,20].map(t=>part(t,t+5,24));"
        "audio.parts=[part(4,8,1),part(9,17,1)];source.trimBuffers();"
        "const r=source.buffered;"
        "return [video.parts.length,r.length,r.start(0),r.end(0),r.start(1),r.end(1)].join(',')})()"];
    XCTAssertEqualObjects(result, @"2,2,5,8,9,15");
}

- (void)testYouTubeCombinesFragmentsOnlyAcrossIdenticalMP4Headers {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf(![[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const source=new MediaSource(),video=source.addSourceBuffer('video/mp4; codecs=avc1.640028');"
        "for(const header of [[1,2,3],[1,2,3],[1,9,3],[1,9,3,4]]){"
            "video.setInit(new Uint8Array(header));"
            "const start=video.parts.length*2;"
            "video.parts.push({start,end:start+2,duration:2,init:video.init,bytes:new Uint8Array(1)})"
        "}"
        "return [0,2,4,6].map(t=>source.partAt(video,t).end).join(',')})()"];
    XCTAssertEqualObjects(result, @"4,4,6,8");
}

- (void)checkYouTubeAudioFragments:(NSString *)commands {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    // Minimal single-track MP4 for the parser only. The sample duration comes from trex.
    NSString *script = [NSString stringWithFormat:
        @"(()=>{const s=new MediaSource(),type='audio/mp4; codecs=mp4a.40.2';s.readyState='open';"
         "const a=s.addSourceBuffer(type),tag=t=>Array.from(t,c=>c.charCodeAt(0));"
         "const word=n=>[0,0,n>>8,n&255],z=word(0),id=word(1);"
         "const box=(t,...parts)=>{const data=parts.flat();return [...word(data.length+8),...tag(t),...data]};"
         "const mdia=box('mdia',box('mdhd',z,z,z,word(48000)),box('hdlr',z,z,tag('soun')),"
             "box('minf',box('stbl',box('stsd',z,id,box('mp4a')))));"
         "const init=box('moov',box('trak',box('tkhd',z,z,z,id),mdia),box('mvex',box('trex',z,id,id,word(1024),z)));"
         "const frame=t=>[...box('moof',box('traf',box('tfhd',z,id),box('tfdt',z,word(t)),box('trun',z,id))),"
             "...box('mdat',0)];"
         "%@})()", commands];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:script], @"ok");
}

- (void)testYouTubeAudioAbortKeepsInitializationButDropsPartialFragment {
    [self checkYouTubeAudioFragments:
        @"const next=new Uint8Array(frame(1024));"
         "a.appendBuffer(new Uint8Array([...init,...frame(0),...next.slice(0,5)]));"
         "a.appendWindowStart=4;a.appendWindowEnd=5;a.abort();"
         "if(a.updating||a.appendWindowStart!==0||a.appendWindowEnd!==Infinity)return 'window';"
         "a.appendBuffer(next);"
         "if(a.parts.length!==2||a.parts[1].init!==a.parts[0].init||a.parts[1].end!==2048/48000)return 'lost init';"
         "a.abort();a.changeType(type);a.abort();"
         "try{a.parse(next);return 'reused init after changeType'}catch{return 'ok'}"];
}

- (void)testYouTubeDuplicateFragmentKeepsHLSAndStandbyUntilMediaChanges {
    [self checkYouTubeAudioFragments:
        @"const segment=new Uint8Array([...init,...frame(0)]);a.parse(segment);"
         "let invalidated=0,cancelled=0;s.next={from:0,until:1};"
         "s.invalidateHLS=()=>invalidated++;s.cancelNext=()=>cancelled++;"
         "a.parse(segment.slice());"
         "if(invalidated||cancelled||a.parts.length!==1)return 'duplicate restarted playback';"
         "segment[segment.length-1]=1;a.parse(segment);"
         "if(invalidated!==1||cancelled!==1)return 'replacement kept stale playback';"
         "const bytes=a.parts[0].bytes;"
         "return a.parts.length===1&&bytes[bytes.length-1]===1?'ok':'stale media'"];
}

- (void)testYouTubeLateAppendAfterQualitySwitchDoesNotReloadPlayer {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource(),replacement=new MediaSource();"
         "v.src=URL.createObjectURL(s);s.readyState='open';"
         "const rejected=b=>{try{b.appendBuffer(new Uint8Array(1));return false}"
             "catch(e){return e.name==='InvalidStateError'&&!location.hash&&!b.updating}};"
         "const a=s.addSourceBuffer('audio/mp4; codecs=mp4a.40.2'),b=s.addSourceBuffer('video/mp4; codecs=avc1.640028');"
         "s.removeSourceBuffer(a);if(!rejected(a))return 'removed buffer';"
         "const url=URL.createObjectURL(replacement);v.src=url;"
         "if(!rejected(b)||v.src!==url)return 'detached source';"
         "v.removeAttribute('src');return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeBufferEditsCancelPreloadedPlayback {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video></video>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf(![[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    for (NSString *edit in @[@"video.abort()", @"video.remove(0,2)", @"video.changeType('video/mp4; codecs=avc1.4d401f')"]) {
        NSString *script = [NSString stringWithFormat:
            @"(()=>{const source=new MediaSource(),video=source.addSourceBuffer('video/mp4; codecs=avc1.640028');"
            "video.parts=[{start:0,end:2}];source.next={from:1,until:4};let cancelled=false;source.cancelNext=()=>{cancelled=true};"
            "video.remove(0,1);if(cancelled)return false;"
            "%@;return cancelled})()", edit];
        XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:script], @"1", @"%@", edit);
    }
}

- (void)testYouTubeWaitingKeepsOneFrameAcrossSlowDecoderRecovery {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video width='640' height='360'></video>" inView:embed
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource(),timers=new Map();"
         "const fire=name=>v.dispatchEvent(new Event(name)),still=()=>document.querySelector('canvas');"
         "const url=()=>URL.createObjectURL(new Blob());let draws=0,frame,waiting=0;"
         "v.src=URL.createObjectURL(s);s.duration=180;s.base=120;s.until=150;s.url=url();"
         "Object.defineProperties(v,{readyState:{value:2,writable:true},paused:{value:false},"
             "seeking:{value:false,writable:true},videoWidth:{value:1280},videoHeight:{value:720}});"
         "HTMLCanvasElement.prototype.getContext=()=>({drawImage:()=>draws++});"
         "v.requestVideoFrameCallback=cb=>{frame=cb;return 1};v.cancelVideoFrameCallback=()=>{};"
         "v.onwaiting=()=>waiting++;window.setTimeout=(fn,ms)=>{timers.set(fn,ms);return fn};"
         "window.clearTimeout=fn=>timers.delete(fn);"
         "fire('playing');fire('waiting');fire('stalled');"
         "const saved=still(),old=frame;"
         "if(!saved||draws!==1||waiting!==1||saved.style.pointerEvents!=='none')return 'waiting';"
         "v.readyState=1;s.hls={close(){},fail(){s.stopHLS(v.currentTime)}};s.seek(v.currentTime);fire('error');"
         "for(const [fn,ms] of timers)if(ms<=3500)fn();"
         "if(still()!==saved||draws!==1||s.hls||v.currentTime!==120)return 'lost during recovery';"
         "s.loadWindow({url:url(),base:115,from:115,until:155});fire('loadedmetadata');"
         "v.readyState=3;fire('playing');old(0,{mediaTime:6});"
         "if(still()!==saved)return 'stale callback';"
         "v.seeking=true;frame(0,{mediaTime:5});v.seeking=false;frame(0,{mediaTime:0});"
         "if(still()!==saved)return 'early callback';"
         "frame(0,{mediaTime:5});if(still())return 'new picture hidden';"
         "s.hls={close(){}};s.stopHLS(v.currentTime);if(!still()||draws!==2)return 'direct reset';"
         "v.removeAttribute('src');return still()?'left after detach':'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeBufferingCanResumeInPlaceWithoutCoveringSeeksOrAds {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div><video width='640' height='360'></video></div>" inView:embed
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource();let frame,draws=0;"
         "const fire=name=>v.dispatchEvent(new Event(name)),still=()=>document.querySelector('canvas');"
         "v.src=URL.createObjectURL(s);s.duration=180;s.base=110;s.until=120;s.url=URL.createObjectURL(new Blob());"
         "Object.defineProperties(v,{readyState:{value:4,writable:true},paused:{value:false,writable:true},"
             "videoWidth:{value:1280},videoHeight:{value:720}});"
         "HTMLCanvasElement.prototype.getContext=()=>({drawImage:()=>draws++});"
         "v.requestVideoFrameCallback=cb=>{frame=cb;return 1};v.cancelVideoFrameCallback=()=>{};"
         "fire('playing');fire('stalled');fire('waiting');"
         "v.readyState=3;fire('waiting');if(draws||still())return 'covered healthy playback';"
         "v.readyState=2;v.parentNode.className='ad-showing';fire('waiting');v.parentNode.className='';"
         "v.paused=true;fire('waiting');v.paused=false;if(draws||still())return 'ad or pause';"
         "fire('waiting');if(!still())return 'no protection';"
         "v.readyState=4;fire('playing');if(!still())return 'playing before picture';"
         "frame(0,{mediaTime:.1});if(still()||s.holding||s.loading)return 'did not resume';"
         "s.hls={from:110,close(){}};s.seek(80);fire('waiting');"
         "if(still()||draws!==1)return 'captured across seek';"
         "v.removeAttribute('src');return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeWaitingFrameOnlyFollowsTheSameVideoAcrossQualityChanges {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div id='movie_player'><video width='640' height='360'></video></div>" inView:embed
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource();let id='d1cjv4So_Ys';"
         "const still=()=>document.querySelector('canvas');v.parentNode.getVideoData=()=>({video_id:id});"
         "v.src=URL.createObjectURL(s);s.base=110;s.until=120;s.url=URL.createObjectURL(new Blob());"
         "Object.defineProperties(v,{readyState:{value:2},paused:{value:false},videoWidth:{value:640},videoHeight:{value:360}});"
         "HTMLCanvasElement.prototype.getContext=()=>({drawImage(){}});"
         "v.dispatchEvent(new Event('waiting'));const saved=still();"
         "v.src=URL.createObjectURL(new MediaSource());"
         "if(!saved||still()!==saved||v.currentTime!==110||s.clearStill)return 'lost waiting picture';"
         "id='YE7VzlLtp-4';v.src=URL.createObjectURL(new MediaSource());"
         "if(still()||saved.isConnected)return 'leaked picture';"
         "v.removeAttribute('src');return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeBufferingReleasesOnSustainedPlaybackIfFrameCallbackIsMissing {
    BrowserWebView *view = [self webViewForPlayback:NO];
    [self loadHTML:@"<video width='640' height='360'></video>" inView:view
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf([[view stringByEvaluatingJavaScriptFromString:
        @"!!(window.MediaSource||window.ManagedMediaSource||window.WebKitMediaSource)"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSURL *url = [[NSBundle bundleForClass:BrowserWebView.class] URLForResource:@"BrowserYouTubeMediaSource" withExtension:@"js"];
    NSString *adapter = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    XCTAssertNotNil(adapter);
    [view stringByEvaluatingJavaScriptFromString:
        @"let clock=4;Object.defineProperty(HTMLMediaElement.prototype,'currentTime',"
         "{configurable:true,get:()=>clock,set:t=>clock=t})"];
    [view stringByEvaluatingJavaScriptFromString:adapter];
    NSString *result = [view stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource();"
         "const fire=name=>v.dispatchEvent(new Event(name)),tick=t=>{clock=t;fire('timeupdate')};"
         "const still=()=>document.querySelector('canvas');"
         "v.src=URL.createObjectURL(s);s.duration=180;s.base=120;s.until=160;s.url=URL.createObjectURL(new Blob());"
         "Object.defineProperties(v,{readyState:{value:2,writable:true},paused:{value:false,writable:true},"
             "videoWidth:{value:1280,writable:true},videoHeight:{value:720}});"
         "HTMLCanvasElement.prototype.getContext=()=>({drawImage(){}});"
         "for(const callback of [()=>1,undefined]){"
             "v.requestVideoFrameCallback=callback;v.cancelVideoFrameCallback=()=>{};"
             "clock=4;v.readyState=2;fire('waiting');tick(4.4);tick(4.9);"
             "v.readyState=4;v.videoWidth=0;tick(5.2);tick(5.6);"
             "v.videoWidth=1280;v.paused=true;tick(6);v.paused=false;tick(6.5);tick(6.5);"
             "if(!still())return 'early release';"
             "tick(6.8);if(still())return 'stuck picture';"
         "}v.removeAttribute('src');return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeWindowReplacementKeepsLastFrameUntilPresentationOrDetach {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<video width='640' height='360'></video>" inView:embed
               url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipUnless([[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.holdLastFrame==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource();v.src=URL.createObjectURL(s);"
         "let presented,draws=0;const still=()=>document.querySelector('canvas');"
         "Object.defineProperties(v,{readyState:{value:4},videoWidth:{value:3840},videoHeight:{value:2160}});"
         "HTMLCanvasElement.prototype.getContext=()=>({drawImage:source=>{if(source===v)draws++}});"
         "v.requestVideoFrameCallback=cb=>{presented=cb;return 1};v.cancelVideoFrameCallback=()=>{};"
         "s.holdLastFrame();s.revealStill(5);v.dispatchEvent(new Event('playing'));"
         "if(!still()||still().width!==1920||still().height!==1080||draws!==1)return 'cleared before frame';"
         "const old=presented;presented(0,{mediaTime:5});if(still())return 'not cleared';"
         "s.holdLastFrame();s.revealStill(8);old(0,{mediaTime:5});if(!still())return 'stale callback';"
         "s.seek(10);if(still()||s.clearStill||s.revealStill)return 'stale frame after seek';"
         "s.holdLastFrame();if(!still())return 'no frame before detach';"
         "v.removeAttribute('src');if(still())return 'not detached';"
         "return 'ok'})()"];
    XCTAssertEqualObjects(result, @"ok");
}

- (void)testYouTubeStandbyKeepsOnePageVideoAndReleasesItOnDetach {
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:@"<div><video></video></div>" inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTSkipIf(![[embed stringByEvaluatingJavaScriptFromString:
        @"typeof window.MediaSource?.prototype.trimBuffers==='function'"] isEqual:@"1"], @"WebKit has native MediaSource");
    NSString *result = [embed stringByEvaluatingJavaScriptFromString:
        @"(()=>{const v=document.querySelector('video'),s=new MediaSource();"
        "v.src=URL.createObjectURL(s);s.createLayer();"
        "const aux=s.aux,layer=s.layer;let ticks=0;v.ontimeupdate=()=>ticks++;"
        "aux.dispatchEvent(new Event('timeupdate'));"
        "if(ticks || document.querySelectorAll('video').length!==1)return 'standby exposed';"
        "s.front=aux;s.base=15;v.muted=true;aux.dispatchEvent(new Event('timeupdate'));"
        "if(ticks!==1 || !aux.muted || v.currentTime!==15)return 'active controls';"
        "v.removeAttribute('src');"
        "return [v.muted,layer.isConnected,s.readyState,!!s.aux,!!s.timer].join(',')})()"];
    XCTAssertEqualObjects(result, @"true,false,closed,false,false");
}

- (void)testYouTubeMediaSourceLeavesTabsPreviewsAndOtherOriginsUnchanged {
    NSString *noHLSHandler = @"!window.webkit?.messageHandlers?.tvBroHLS";
    NSString *probe = @"[typeof window.MediaSource,"
        "window.MediaSource?.isTypeSupported('video/mp4; codecs=\"avc1.640028\"'),"
        "window.MediaSource?.isTypeSupported('audio/mp4; codecs=\"mp4a.40.2\"'),"
        "String(URL.createObjectURL)].join(',')";
    // Use the runtime's actual support as the baseline on each tvOS version.
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadHTML:@"<video></video>" inView:tab url:@"https://example.org/"];
    NSString *baseline = [tab stringByEvaluatingJavaScriptFromString:probe];
    XCTAssertTrue(baseline.length > 0);
    [self loadHTML:@"<video></video>" inView:tab url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:probe], baseline);
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:noHLSHandler], @"1");

    BrowserWebView *embed = [self webViewForPlayback:YES];
    for (NSString *url in @[@"https://www.youtube.com.example.org/embed/d1cjv4So_Ys",
                            @"https://www.youtube.com/watch?v=d1cjv4So_Ys"]) {
        [self loadHTML:@"<video></video>" inView:embed url:url];
        XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:probe], baseline, @"%@", url);
    }
    BrowserWebView *list = [self hoverFixture];
    BrowserWebView *preview = [self waitForPreviewInTab:list];
    XCTAssertEqualObjects([preview stringByEvaluatingJavaScriptFromString:probe], baseline);
    XCTAssertEqualObjects([preview stringByEvaluatingJavaScriptFromString:noHLSHandler], @"1");
    [list cancelYouTubePreview];
}

- (void)testYouTubeHoverWaitsForTheCursorAndSilencesOnlyThePreview {
    BrowserWebView *tab = [self hoverFixture];
    BrowserWebView *preview = [self waitForPreviewInTab:tab];
    NSString *persistent = @"runtimeWebView.configuration.websiteDataStore.persistent";
    XCTAssertEqualObjects([tab valueForKeyPath:persistent], @YES);
    XCTAssertEqualObjects([preview valueForKeyPath:persistent], @NO);
    XCTAssertEqualObjects([preview stringByEvaluatingJavaScriptFromString:
        @"const v=document.querySelector('video');['play','volumechange'].every(type=>{"
         "v.muted=false;v.dispatchEvent(new Event(type));return v.muted})"], @"1");
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"[enters,document.querySelector('video').muted,document.querySelector('a').href].join(',')"],
        @"0,false,https://www.youtube.com/watch?v=d1cjv4So_Ys&t=137");
    [self hoverInTab:tab overThumbnail:NO];
    XCTAssertNil([tab valueForKey:@"youTubePreview"]);
    XCTAssertNil(preview.superview);
}

// A detached wrapper can still leave its dynamically created WKWebView alive.
// Let pending WebKit callbacks finish without retaining the objects under test.
- (void)waitForWebKitObjectsToRelease:(NSHashTable *)objects {
    // Describing a weak table for XCTest can retain its members until the
    // test ends. Pass a label and drain each temporary array inside the poll.
    NSPredicate *released = [NSPredicate predicateWithBlock:^BOOL(id label, NSDictionary *bindings) {
        @autoreleasepool {
            return objects.allObjects.count == 0;
        }
    }];
    [self expectationForPredicate:released evaluatedWithObject:@"WebKit objects released" handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
}

- (void)testClosingTabAndPlayerReleasesTheirWebKitViews {
    NSHashTable *objects = [NSHashTable weakObjectsHashTable];
    @autoreleasepool {
        BrowserWebView *tab = [[BrowserWebView alloc] initWithFrame:CGRectZero];
        BrowserWebView *player = [[BrowserWebView alloc] initForEmbeddedPlaybackWithUserAgent:@"TVBroTest"];
        for (BrowserWebView *page in @[tab, player]) {
            [objects addObject:page];
            [objects addObject:[page valueForKey:@"runtimeWebView"]];
            [objects addObject:[page valueForKey:@"contentController"]];
        }
        XCTAssertEqual(objects.allObjects.count, 6u);
    }
    [self waitForWebKitObjectsToRelease:objects];
}

- (void)testYouTubeScrollImmediatelyReleasesThePreview {
    BrowserWebView *tab = [self hoverFixture];
    NSHashTable *objects = [NSHashTable weakObjectsHashTable];
    @autoreleasepool {
        BrowserWebView *preview = [self waitForPreviewInTab:tab];
        [objects addObject:preview];
        [objects addObject:[preview valueForKey:@"runtimeWebView"]];
        [objects addObject:[preview valueForKey:@"contentController"]];
        XCTAssertEqual(objects.allObjects.count, 3u);
        tab.scrollView.contentOffset = CGPointMake(0, 80);
        XCTAssertNil([tab valueForKey:@"youTubePreview"]);
        XCTAssertNil(preview.superview);
    }
    [self waitForWebKitObjectsToRelease:objects];
}

- (void)assertListStillActive:(BrowserWebView *)tab {
    XCTAssertNil([tab valueForKey:@"youTubePreview"]);
    XCTAssertEqual(((BrowserHoverFixture *)tab).reloadCount, 0u);
    XCTAssertEqual(self.processLossCount, 0u);
    XCTAssertNil(self.recoveryError);
    XCTAssertFalse(tab.waitingForListRecovery);
    XCTAssertFalse(tab.scrollHistory.showingListSnapshot);
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:@"window.listMarker"], @"unchanged");
}

- (void)testYouTubeHomeMemoryWarningClosesPreviewAndKeepsList {
    BrowserWebView *tab = [self hoverFixture];
    [tab stringByEvaluatingJavaScriptFromString:@"window.listMarker='unchanged'"];
    BrowserWebView *preview = [self waitForPreviewInTab:tab];
    [tab handleMemoryWarning];
    XCTAssertNil(preview.superview);
    // Links remain interactive while the extra video process is suppressed.
    [self hoverInTab:tab overThumbnail:YES];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.65]];
    [self assertListStillActive:tab];
    [tab setValue:@0 forKey:@"conserveGridUntil"];
    XCTAssertNotNil([self waitForPreviewInTab:tab]);
    [tab cancelYouTubePreview];
}

- (void)testYouTubePreviewFailureAndProcessLossOnlyRemoveThatPreview {
    BrowserWebView *tab = [self hoverFixture];
    [tab stringByEvaluatingJavaScriptFromString:@"window.listMarker='unchanged'"];
    BrowserWebView *previous = nil;
    for (NSString *failure in @[@"provisional", @"committed", @"process"]) {
        BrowserWebView *preview = [self waitForPreviewInTab:tab];
        if (previous) {
            [previous webViewWebContentProcessDidTerminate:[previous valueForKey:@"runtimeWebView"]];
            XCTAssertEqual([tab valueForKey:@"youTubePreview"], preview);
        }
        id runtime = [preview valueForKey:@"runtimeWebView"];
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil];
        if ([failure isEqual:@"provisional"]) [preview webView:runtime didFailProvisionalNavigation:nil withError:error];
        else if ([failure isEqual:@"committed"]) [preview webView:runtime didFailNavigation:nil withError:error];
        else [preview webViewWebContentProcessDidTerminate:runtime];
        XCTAssertNil(preview.superview);
        [self assertListStillActive:tab];
        // Small cursor movements should keep the hand but not restart the failed embed.
        [self hoverInTab:tab overThumbnail:YES];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
        [self assertListStillActive:tab];
        [self hoverInTab:tab overThumbnail:NO];
        previous = preview;
    }
}

- (void)testYouTubeUnresponsivePreviewTimesOutIndependentlyOfJavaScript {
    BrowserWebView *tab = [self hoverFixture];
    [tab stringByEvaluatingJavaScriptFromString:@"window.listMarker='unchanged'"];
    BrowserHoverFixture *preview = (id)[self waitForPreviewInTab:tab];
    preview.withholdPlaybackReply = YES;
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"lateReply != nil"] evaluatedWithObject:preview handler:nil];
    [self waitForExpectationsWithTimeout:2 handler:nil];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"youTubePreview == nil"] evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:14 handler:nil];
    XCTAssertNil(preview.superview);
    [self assertListStillActive:tab];
    preview.lateReply(@1);
    preview.lateReply = nil;
    XCTAssertEqual(preview.alpha, 0);
    [self assertListStillActive:tab];
}

- (void)simulatePreviewBeforeFirstFrame:(BrowserWebView *)preview {
    [preview stringByEvaluatingJavaScriptFromString:
        @"const v=document.querySelector('video');v.muted=true;"
         "Object.defineProperties(v,{videoWidth:{value:320},readyState:{value:4},paused:{value:false}});"
         "window.framesShown=0;v.getVideoPlaybackQuality=()=>({totalVideoFrames:framesShown+1,droppedVideoFrames:1});true"];
}

- (void)testYouTubePreviewNeedsAFrameAndDropsAStalledPreview {
    BrowserWebView *tab = [self hoverFixture];
    [tab stringByEvaluatingJavaScriptFromString:@"window.listMarker='unchanged'"];
    BrowserWebView *preview = [self waitForPreviewInTab:tab];
    [self simulatePreviewBeforeFirstFrame:preview];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.9]];
    XCTAssertEqual(preview.alpha, 0);
    [preview stringByEvaluatingJavaScriptFromString:@"framesShown=1"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"alpha == 1"] evaluatedWithObject:preview handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
    [self hoverInTab:tab overThumbnail:YES];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"youTubePreview == nil"] evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:8 handler:nil];
    XCTAssertNil(preview.superview);
    [self assertListStillActive:tab];
}

- (void)testYouTubePreviewRevealsOnlyPlayingVideoAndRestoresThumbnailOnEndOrError {
    BrowserWebView *tab = [self hoverFixture];
    for (NSString *property in @[@"ended", @"error"]) {
        BrowserWebView *preview = [self waitForPreviewInTab:tab];
        [self simulatePreviewBeforeFirstFrame:preview];
        [preview stringByEvaluatingJavaScriptFromString:@"framesShown=1"];
        [self expectationForPredicate:[NSPredicate predicateWithFormat:@"alpha == 1"] evaluatedWithObject:preview handler:nil];
        [self waitForExpectationsWithTimeout:3 handler:nil];
        [preview stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
            @"Object.defineProperty(v,'%@',{value:true});true", property]];
        [self expectationForPredicate:[NSPredicate predicateWithFormat:@"youTubePreview == nil"] evaluatedWithObject:tab handler:nil];
        [self waitForExpectationsWithTimeout:3 handler:nil];
        XCTAssertNil(preview.superview);
    }
}

- (void)testYouTubeHoverDiscardsCancelledOrRecycledCardsDuringDwell {
    BrowserWebView *tab = [self hoverFixture];
    for (NSString *action in @[@"cancel", @"recycle"]) {
        [self hoverInTab:tab overThumbnail:YES];
        if ([action isEqual:@"cancel"]) [tab cancelYouTubePreview];
        else [tab stringByEvaluatingJavaScriptFromString:@"document.querySelector('a').href='/watch?v=YE7VzlLtp-4'"];
        NSPredicate *visible = [NSPredicate predicateWithFormat:@"youTubePreview != nil"];
        [self expectationForPredicate:visible evaluatedWithObject:tab handler:nil].inverted = YES;
        [self waitForExpectationsWithTimeout:1 handler:nil];
        XCTAssertNil([tab valueForKey:@"youTubePreview"], @"%@", action);
    }
}

- (void)testBlockedRequestCountIsPerPageAndTab {
    BrowserWebView *first = [self webViewForPlayback:NO];
    BrowserWebView *second = [self webViewForPlayback:NO];
    NSString *url = @"https://www.youtube.com/watch";
    NSString *ad = @"<img src='/pagead/one.png'>";
    [self loadHTML:[ad stringByAppendingString:@"<img src='/pagead/two.png'><ytd-ad-slot-renderer>Ad</ytd-ad-slot-renderer>"]
            inView:first url:url];
    XCTAssertEqual(first.blockedAdCount, 2u);
    XCTAssertEqual(second.blockedAdCount, 0u);
    [self loadHTML:ad inView:second url:url];
    XCTAssertEqual(second.blockedAdCount, 1u);
    XCTAssertEqual(first.blockedAdCount, 2u);
    [self loadPlayerFixture:first url:url];
    XCTAssertEqual(first.blockedAdCount, 0u);
    XCTAssertEqual(second.blockedAdCount, 1u);
    [BrowserWebView setAdBlockingEnabled:NO forURL:[NSURL URLWithString:url]];
    [second updateContentFiltering];
    XCTAssertEqual(second.blockedAdCount, 0u);
}

- (void)testTabFilterCanBeDisabledAndIsScopedToYouTube {
    BrowserWebView *tab = [self webViewForPlayback:NO];
    NSString *hidden = @"Number(getComputedStyle(document.querySelector('ytd-ad-slot-renderer')).display === 'none')";
    [self loadPlayerFixture:tab url:@"https://www.youtube.com.example.org/watch"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:hidden], @"0");
    [self loadPlayerFixture:tab url:@"https://www.youtube.com/watch"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:hidden], @"1");
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"TVBlockAds"];
    [tab updateContentFiltering];
    [self loadPlayerFixture:tab url:@"https://www.youtube.com/watch"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:hidden], @"0");
}

- (void)testSiteOverrideMatchesOnlyTheHTTPHostAndCanReturnToDefault {
    NSURL *site = [NSURL URLWithString:@"https://Example.ORG.:8443/one"];
    [BrowserWebView setAdBlockingEnabled:NO forURL:site];
    XCTAssertFalse([BrowserWebView adBlockingEnabledForURL:[NSURL URLWithString:@"http://example.org/two"]]);
    XCTAssertTrue([BrowserWebView adBlockingEnabledForURL:[NSURL URLWithString:@"https://video.example.org/"]]);
    XCTAssertTrue([BrowserWebView adBlockingEnabledForURL:[NSURL URLWithString:@"https://example.org.test/"]]);
    XCTAssertTrue([BrowserWebView adBlockingEnabledForURL:[NSURL URLWithString:@"ftp://example.org/"]]);
    [BrowserWebView setAdBlockingEnabled:YES forURL:[NSURL URLWithString:@"ftp://example.org/"]];
    XCTAssertFalse([BrowserWebView adBlockingEnabledForURL:site]);
    [BrowserWebView setAdBlockingEnabled:YES forURL:site];
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"TVBlockAds"];
    XCTAssertFalse([BrowserWebView adBlockingEnabledForURL:site]);
    [BrowserWebView setAdBlockingEnabled:YES forURL:site];
    XCTAssertTrue([BrowserWebView adBlockingEnabledForURL:site]);
    XCTAssertFalse([BrowserWebView adBlockingEnabledForURL:nil]);
}

- (void)testYouTubeSiteOverrideAlsoDisablesPlayerSkip {
    [BrowserWebView setAdBlockingEnabled:NO forURL:[NSURL URLWithString:@"https://youtu.be/d1cjv4So_Ys"]];
    XCTAssertFalse([BrowserWebView adBlockingEnabledForURL:[NSURL URLWithString:@"https://m.youtube.com/"]]);
    XCTAssertFalse([BrowserWebView adBlockingEnabledForURL:[NSURL URLWithString:@"https://youtube.com/"]]);
    XCTAssertTrue([BrowserWebView adBlockingEnabledForURL:[NSURL URLWithString:@"https://www.youtube.com.example.org/"]]);
    BrowserWebView *player = [self webViewForPlayback:YES];
    [self loadPlayerFixture:player url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTAssertNotEqualObjects([player stringByEvaluatingJavaScriptFromString:
        @"getComputedStyle(document.querySelector('ytd-ad-slot-renderer')).display"], @"none");
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:@"player.classList.add('ad-showing');tick()"], @"0");
}

- (void)testTabSwitchesRulesOnCrossSiteNavigationWithGlobalFilteringOff {
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"TVBlockAds"];
    [BrowserWebView setAdBlockingEnabled:YES forURL:[NSURL URLWithString:@"https://www.youtube.com/"]];
    BrowserWebView *tab = [self webViewForPlayback:NO];
    [self loadPlayerFixture:tab url:@"https://example.org/"];
    XCTAssertFalse([[tab valueForKey:@"adRulesInstalled"] boolValue]);
    [self loadPlayerFixture:tab url:@"https://m.youtube.com/watch"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"getComputedStyle(document.querySelector('ytd-ad-slot-renderer')).display"], @"none");
    [self loadPlayerFixture:tab url:@"https://example.org/"];
    XCTAssertFalse([[tab valueForKey:@"adRulesInstalled"] boolValue]);
}

- (void)testWatchSkipFollowsSiteChangesInTheSameTab {
    NSString *url = @"https://www.youtube.com/watch?v=d1cjv4So_Ys";
    NSURL *site = [NSURL URLWithString:url];
    [BrowserWebView setAdBlockingEnabled:NO forURL:site];
    BrowserWebView *tab = [self visibleWatchTab];
    for (NSNumber *enabled in @[@NO, @YES, @NO]) {
        [BrowserWebView setAdBlockingEnabled:enabled.boolValue forURL:site];
        [tab updateContentFiltering];
        [self loadPlayerFixture:tab url:url];
        XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
            @"window[Symbol.for('com.hhq365.tvbro.watchPlayer')]('d1cjv4So_Ys',true);"
             "player.className='ad-showing';tick();const first=tick();player.className='';tick();"
             "player.className='ad-interrupting';tick();tick();"
             "[getComputedStyle(document.querySelector('ytd-ad-slot-renderer')).display==='none',first,clicks].join()"],
            enabled.boolValue ? @"true,1,2" : @"false,0,0");
    }
}

- (void)testWatchSkipBecomesAvailableWhileAdIsPaused {
    BrowserWebView *tab = [self visibleWatchTab];
    [self loadPlayerFixture:tab url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"window[Symbol.for('com.hhq365.tvbro.watchPlayer')]('d1cjv4So_Ys',true);"
         "let visits=0;const visit=document.createElement('button');visit.textContent='Visit site';"
         "visit.className='ytp-ad-button';visit.onclick=()=>visits++;btn.before(visit);"
         "btn.hidden=btn.disabled=true;player.className='ad-interrupting';tick()"], @"0");
    // No more media events arrive while paused. Only the button changes.
    [tab stringByEvaluatingJavaScriptFromString:@"btn.hidden=btn.disabled=false"];
    [self expectationForPredicate:[NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return [[tab stringByEvaluatingJavaScriptFromString:@"clicks===1"] boolValue];
    }] evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
        @"btn.classList.add('active');tick();tick();[clicks,visits].join()"], @"1,0");
}

- (void)testWatchCompanionAdsLeaveRecommendationsVisible {
    NSString *url = @"https://www.youtube.com/watch?v=d1cjv4So_Ys";
    BrowserWebView *tab = [self webViewForPlayback:NO];
    NSString *html = @"<!doctype html><div id=secondary><div id=player-ads>Ad</div>"
        "<ytd-action-companion-ad-renderer>Visit site</ytd-action-companion-ad-renderer>"
        "<div id=related><ytd-compact-video-renderer>Related</ytd-compact-video-renderer></div></div>";
    for (NSNumber *enabled in @[@YES, @NO]) {
        [BrowserWebView setAdBlockingEnabled:enabled.boolValue forURL:[NSURL URLWithString:url]];
        [tab updateContentFiltering];
        [self loadHTML:html inView:tab url:url];
        XCTAssertEqualObjects([tab stringByEvaluatingJavaScriptFromString:
            @"['#player-ads','ytd-action-companion-ad-renderer','ytd-compact-video-renderer']"
             ".map(s=>document.querySelector(s).getClientRects().length>0).join()"],
            enabled.boolValue ? @"false,false,true" : @"true,true,true");
    }
}


- (void)testYouTubePlayerAdSchedulesAreFilteredWithoutTouchingTheContent {
    NSString *html = @"<!doctype html><script>"
        "const content={videoDetails:{videoId:'d1cjv4So_Ys'},playabilityStatus:{status:'OK'},"
        " streamingData:{formats:[{itag:18}],adaptiveFormats:[{itag:137},{itag:140}]},"
        " playerConfig:{playbackStartConfig:{startSeconds:38}},"
        " playbackTracking:{videostatsWatchtimeUrl:{baseUrl:'/api/stats/watchtime'}}};"
        "const source={...content,playerAds:[{}],adSlots:[{}],adPlacements:[{kind:'START'},{kind:'MILLISECONDS'},{kind:'END'}]};"
        "const read=value=>JSON.parse(JSON.stringify(value));"
        "const clean=value=>JSON.stringify(value)===JSON.stringify(content);"
        "var ytInitialPlayerResponse={...source};"
        "</script>";
    BrowserWebView *page = [self webViewForPlayback:NO];
    [self loadHTML:html inView:page url:@"https://www.youtube.com/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"clean(ytInitialPlayerResponse)&&clean(read(source))&&clean(read({playerResponse:source}).playerResponse)"], @"1");
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:
        @"[{videoDetails:{...content.videoDetails,isLiveContent:true}},{playabilityStatus:{status:'LOGIN_REQUIRED'}},"
         "{streamingData:{licenseInfos:[{}]}},{streamingData:{adaptiveFormats:[{drmFamilies:['FAIRPLAY']}]}}]"
         ".every(change=>read({...source,...change}).adPlacements.length===3) &&"
         "JSON.parse(JSON.stringify(source),(k,v)=>v).adSlots.length===1"], @"1");

    [self loadHTML:html inView:page url:@"https://www.youtube.com/results?search_query=test"];
    NSString *prefetch = @"clean(read({endpoint:{watchEndpoint:{unserializedPrefetchData:{playerResponse:source}}}})"
        ".endpoint.watchEndpoint.unserializedPrefetchData.playerResponse)";
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:prefetch], @"1");
    // The current list can navigate to a watch page without loading a new document.
    [BrowserWebView setAdBlockingEnabled:NO forURL:[NSURL URLWithString:@"https://youtu.be/d1cjv4So_Ys"]];
    [page updateContentFiltering];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:prefetch], @"0");
    [BrowserWebView setAdBlockingEnabled:YES forURL:[NSURL URLWithString:@"https://www.youtube.com/"]];
    [page updateContentFiltering];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:prefetch], @"1");
    [self loadHTML:html inView:page url:@"https://www.youtube.com.example.org/watch?v=d1cjv4So_Ys"];
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"read(source).adPlacements.length"], @"3");
    BrowserWebView *embed = [self webViewForPlayback:YES];
    [self loadHTML:html inView:embed url:@"https://www.youtube.com/embed/d1cjv4So_Ys#tvbro-standard"];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:@"clean(read(source))"], @"1");
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"TVBlockAds"];
    [embed updateContentFiltering];
    XCTAssertEqualObjects([embed stringByEvaluatingJavaScriptFromString:@"read(source).playerAds.length"], @"1");
}

- (void)testPlayerOnlySkipsWhenButtonBecomesAvailable {
    BrowserWebView *player = [self webViewForPlayback:YES];
    [self loadPlayerFixture:player url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:
        @"getComputedStyle(document.querySelector('ytd-ad-slot-renderer')).display"], @"none");
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:@"tick()"], @"0");
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:
        @"player.classList.add('ad-showing');btn.disabled=true;tick()"], @"0");
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:@"btn.disabled=false;btn.hidden=true;tick()"], @"0");
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:@"btn.hidden=false;btn.style.opacity=0;tick()"], @"0");
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:@"btn.style.opacity=1;tick();tick()"], @"1");
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:
        @"player.classList.remove('ad-showing');tick();player.classList.add('ad-showing');tick()"], @"2");
    [self loadPlayerFixture:player url:@"https://www.youtube.com.example.org/embed/d1cjv4So_Ys"];
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:@"player.classList.add('ad-showing');tick()"], @"0");
}

- (void)testDisabledPlayerLeavesAdsAlone {
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"TVBlockAds"];
    BrowserWebView *player = [self webViewForPlayback:YES];
    [self loadPlayerFixture:player url:@"https://www.youtube.com/embed/d1cjv4So_Ys"];
    XCTAssertNotEqualObjects([player stringByEvaluatingJavaScriptFromString:
        @"getComputedStyle(document.querySelector('ytd-ad-slot-renderer')).display"], @"none");
    XCTAssertEqualObjects([player stringByEvaluatingJavaScriptFromString:@"player.classList.add('ad-showing');tick()"], @"0");
}

@end
