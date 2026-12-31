#import <XCTest/XCTest.h>
#import "Browser/BrowserTabCoordinator.h"
#import "Browser/BrowserTabViewModel.h"
#import "Browser/BrowserViewModel.h"
#import "Browser/BrowserWebView.h"
#import "Browser/BrowserYouTubePlayer.h"

@interface BrowserYouTubePlayerTests : XCTestCase
@end

@implementation BrowserYouTubePlayerTests

- (void)testTabTitleOnlyRemovesYouTubeNotificationCounts {
    NSURL *youtube = [NSURL URLWithString:@"https://www.youtube.com/"];
    XCTAssertEqualObjects(BrowserTabPageTitle(@"(99+) YouTube", youtube), @"YouTube");
    XCTAssertEqualObjects(BrowserTabPageTitle(@"（2）YouTube", youtube), @"YouTube");
    XCTAssertEqualObjects(BrowserTabPageTitle(@"(2026) Concert - YouTube", youtube), @"(2026) Concert - YouTube");
    XCTAssertEqualObjects(BrowserTabPageTitle(@"(1) YouTube", [NSURL URLWithString:@"https://notyoutube.com/"]), @"(1) YouTube");
}

- (void)testYouTubeListRecoveryExcludesPlayersAndUntrustedOrigins {
    for (NSString *url in @[@"https://www.youtube.com/", @"https://youtube.com/results?search_query=demo",
                            @"https://m.youtube.com/feed/subscriptions", @"https://www.youtube.com/@example/videos",
                            @"https://www.youtube.com/playlist?list=example"]) {
        XCTAssertTrue(BrowserYouTubeIsListURL([NSURL URLWithString:url]), @"%@", url);
    }
    for (NSString *url in @[@"https://www.youtube.com/watch?v=d1cjv4So_Ys", @"https://www.youtube.com/embed/d1cjv4So_Ys",
                            @"https://www.youtube.com/shorts/d1cjv4So_Ys", @"https://www.youtube.com.example.org/results",
                            @"https://www.youtube.com:8443/results", @"http://www.youtube.com/results"]) {
        XCTAssertFalse(BrowserYouTubeIsListURL([NSURL URLWithString:url]), @"%@", url);
    }
}

- (void)testYouTubeWatchURLKeepsPageContext {
    NSURL *watch = [NSURL URLWithString:@"https://www.youtube.com/watch?list=example&v=d1cjv4So_Ys&index=3#comments"];
    XCTAssertEqualObjects(BrowserYouTubeWatchURL(watch), watch);
    for (NSString *base in @[@"https://www.youtube.com/shorts/", @"https://youtube.com/live/", @"https://youtu.be/"]) {
        NSURL *link = [NSURL URLWithString:[base stringByAppendingString:@"d1cjv4So_Ys?t=1m2s&list=example"]];
        XCTAssertEqualObjects(BrowserYouTubeWatchURL(link).absoluteString,
                              @"https://www.youtube.com/watch?v=d1cjv4So_Ys&t=1m2s&list=example", @"%@", link);
    }
}

- (void)testYouTubeResumeSurvivesTabSessionWithoutRewritingTheAddress {
    NSURL *watch = [NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys&list=example&t=1m#comments"];
    BrowserTabViewModel *tab = [BrowserTabViewModel new];
    tab.URLString = watch.absoluteString;
    tab.requestURL = @"https://www.youtube.com/feed/subscriptions";
    tab.youTubeResume = BrowserYouTubeResumeRecord(watch, 580);
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:tab.sessionRepresentation
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    XCTAssertNotNil(data);
    NSDictionary *saved = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
    BrowserTabViewModel *restored = [[BrowserTabViewModel alloc] initWithSessionRepresentation:saved];
    XCTAssertEqualObjects(restored.URLString, watch.absoluteString);
    XCTAssertEqualObjects(restored.requestURL, @"https://www.youtube.com/feed/subscriptions");
    XCTAssertEqual(BrowserYouTubeResumeSeconds(restored.youTubeResume, watch), 580);
    XCTAssertEqualObjects(restored.sessionRepresentation, saved);
}

- (void)testTabResumeRejectsAnotherVideoOrExplicitLinkStartOnSaveAndRestore {
    NSString *watch = @"https://www.youtube.com/watch?v=d1cjv4So_Ys";
    BrowserTabViewModel *tab = [BrowserTabViewModel new];
    tab.requestURL = watch;
    tab.youTubeResume = BrowserYouTubeResumeRecord([NSURL URLWithString:watch], 137);
    // Until a page commits the session falls back to its requested URL.
    NSMutableDictionary *saved = tab.sessionRepresentation.mutableCopy;
    BrowserTabViewModel *restored = [[BrowserTabViewModel alloc] initWithSessionRepresentation:saved];
    XCTAssertEqual(BrowserYouTubeResumeSeconds(restored.youTubeResume, [NSURL URLWithString:watch]), 137);
    for (NSString *changed in @[[watch stringByAppendingString:@"&t=0"], [watch stringByAppendingString:@"&start=45"],
                                @"https://www.youtube.com/watch?v=YE7VzlLtp-4", @"https://www.youtube.com/",
                                @"https://www.youtube.com.example.org/watch?v=d1cjv4So_Ys"]) {
        tab.URLString = changed;
        XCTAssertNil(tab.sessionRepresentation[@"youTubeResume"], @"%@", changed);
        saved[@"URLString"] = changed;
        restored = [[BrowserTabViewModel alloc] initWithSessionRepresentation:saved];
        XCTAssertNil(restored.youTubeResume, @"%@", changed);
        XCTAssertEqualObjects(restored.URLString, changed);
    }
}

- (void)testTabSessionDiscardsMalformedYouTubeResumeData {
    NSString *watch = @"https://www.youtube.com/watch?v=d1cjv4So_Ys";
    NSMutableDictionary *saved = [@{@"URLString": watch} mutableCopy];
    for (id record in @[@"137", @{}, @{@"video": @"d1cjv4So_Ys", @"linkStart": @(-1), @"seconds": @"137"},
                         @{@"video": @"d1cjv4So_Ys", @"linkStart": @(-1), @"seconds": @(-1)},
                         @{@"video": @"d1cjv4So_Ys", @"linkStart": @(-1), @"seconds": @137, @"autoplay": @YES}]) {
        saved[@"youTubeResume"] = record;
        BrowserTabViewModel *tab = [[BrowserTabViewModel alloc] initWithSessionRepresentation:saved];
        XCTAssertNil(tab.youTubeResume, @"%@", record);
        XCTAssertNil(tab.sessionRepresentation[@"youTubeResume"]);
        XCTAssertEqualObjects(tab.URLString, watch);
    }
}

- (void)testVideoColumnShortcutOnlyAppearsForYouTubeGridPages {
    for (NSString *path in @[@"/", @"/feed/subscriptions", @"/@example/videos", @"/channel/123/videos", @"/@example/streams"]) {
        XCTAssertTrue(BrowserYouTubeIsGridURL([NSURL URLWithString:[@"https://www.youtube.com" stringByAppendingString:path]]));
    }
    for (NSString *url in @[@"https://youtube.com/watch?v=d1cjv4So_Ys", @"https://youtube.com/playlist?list=x",
                            @"https://youtube.com/results?search_query=demo", @"https://youtube.com/@example/shorts",
                            @"https://youtube.com/feed/history", @"https://youtube.com/@example/posts",
                            @"https://m.youtube.com/", @"https://www.youtube.com.example.org/",
                            @"https://youtube.com:8443/", @"about:blank"]) {
        XCTAssertFalse(BrowserYouTubeIsGridURL([NSURL URLWithString:url]), @"%@", url);
    }
}

- (void)testYouTubePlayerFrameScalesDocumentCoordinates {
    NSArray *box = @[@16, @320, @1280, @720, @1920];
    CGRect frame = BrowserYouTubePlayerFrame(box, 960);
    XCTAssertTrue(CGRectEqualToRect(frame, CGRectMake(8, 160, 640, 360)));
    XCTAssertTrue(CGRectEqualToRect(BrowserYouTubePlayerFrame(box, 0), CGRectZero));
    for (NSArray *invalid in @[@[], @[@0, @0, @0, @720, @1920], @[@0, @0, @1280, @720, @0],
                               @[@0, @(NAN), @1280, @720, @1920]]) {
        XCTAssertTrue(CGRectEqualToRect(BrowserYouTubePlayerFrame(invalid, 960), CGRectZero), @"%@", invalid);
    }
}

- (void)testYouTubePlayerRequestIdentifiesAppAndDropsUnrelatedParameters {
    for (NSString *link in @[
        @"https://www.youtube.com/watch?list=example&v=d1cjv4So_Ys&index=3#comments",
        @"https://youtube.com:443/watch?v=d1cjv4So_Ys",
        @"https://m.youtube.com/watch?v=d1cjv4So_Ys",
        @"https://www.youtube.com/shorts/d1cjv4So_Ys?feature=share",
        @"https://youtube.com/live/d1cjv4So_Ys",
        @"https://youtu.be/d1cjv4So_Ys?si=example",
    ]) {
        NSURLRequest *request = BrowserYouTubePlayerRequest([NSURL URLWithString:link], @"com.Example.TVBro");
        XCTAssertEqualObjects(request.URL.absoluteString,
                              @"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1", @"%@", link);
        XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Referer"], @"https://com.example.tvbro");
    }
}

- (void)testYouTubeCodecRetryPreservesAppRefererAndOnlyChangesTimeAndMode {
    NSURL *link = [NSURL URLWithString:@"https://youtu.be/d1cjv4So_Ys?t=12"];
    NSURLRequest *original = BrowserYouTubePlayerRequest(link, @"com.example.tvbro");
    NSString *base = @"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1";
    NSURL *avc = [NSURL URLWithString:[base stringByAppendingString:@"&start=137#tvbro-avc"]];
    NSURL *standard = [NSURL URLWithString:[base stringByAppendingString:@"&start=138#tvbro-standard"]];
    NSURL *vp9 = [NSURL URLWithString:[base stringByAppendingString:@"&start=136#tvbro-vp9"]];
    NSURLRequest *withoutAV1 = BrowserYouTubeRetryRequest(original, vp9);
    XCTAssertEqualObjects(withoutAV1.URL, vp9);
    XCTAssertEqualObjects(BrowserYouTubeRetryRequest(withoutAV1, avc).URL, avc);
    XCTAssertNil(BrowserYouTubeRetryRequest(withoutAV1, vp9));
    NSURLRequest *first = BrowserYouTubeRetryRequest(original, avc);
    XCTAssertNil(BrowserYouTubeRetryRequest(first, vp9));
    XCTAssertEqualObjects(first.URL, avc);
    XCTAssertEqualObjects([first valueForHTTPHeaderField:@"Referer"], @"https://com.example.tvbro");
    NSURLRequest *second = BrowserYouTubeRetryRequest(first, standard);
    XCTAssertEqualObjects(second.URL, standard);
    XCTAssertEqualObjects([second valueForHTTPHeaderField:@"Referer"], @"https://com.example.tvbro");
    XCTAssertNil(BrowserYouTubeRetryRequest(first, avc));
    XCTAssertNil(BrowserYouTubeRetryRequest(second, avc));
    XCTAssertNil(BrowserYouTubeRetryRequest(original, original.URL));
    NSURL *beginning = [NSURL URLWithString:[base stringByAppendingString:@"#tvbro-avc"]];
    XCTAssertEqualObjects(BrowserYouTubeRetryRequest(original, beginning).URL, beginning);
    for (NSString *suffix in @[@"&start=10&start=20#tvbro-avc", @"&start=-1#tvbro-avc", @"&other=1#tvbro-avc",
                                @"#unknown"]) {
        XCTAssertNil(BrowserYouTubeRetryRequest(original, [NSURL URLWithString:[base stringByAppendingString:suffix]]));
    }
    for (NSString *part in @[@"www.youtube.com", @"d1cjv4So_Ys"]) {
        NSString *changed = [avc.absoluteString stringByReplacingOccurrencesOfString:part withString:@"example.org"];
        XCTAssertNil(BrowserYouTubeRetryRequest(original, [NSURL URLWithString:changed]));
    }
    NSURLRequest *preview = BrowserYouTubePreviewRequest(link, @"com.example.tvbro");
    NSURL *retryPreview = [NSURL URLWithString:[preview.URL.absoluteString stringByAppendingString:@"#tvbro-avc"]];
    XCTAssertNil(BrowserYouTubeRetryRequest(preview, retryPreview));
}

- (void)testYouTubeDirectStandardRetryKeepsManualPlaybackAndResumeTime {
    // A failed H.264 decoder goes straight to standard playback.
    NSURL *link = [NSURL URLWithString:@"https://youtu.be/d1cjv4So_Ys"];
    NSURLRequest *manual = BrowserYouTubeEmbedRequest(link, @"com.example.tvbro", NO, 137, NO);
    NSURL *target = [NSURL URLWithString:
        @"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=0&start=139#tvbro-standard"];
    NSURLRequest *retry = BrowserYouTubeRetryRequest(manual, target);
    XCTAssertEqualObjects(retry.URL, target);
    XCTAssertEqualObjects([retry valueForHTTPHeaderField:@"Referer"], @"https://com.example.tvbro");
    XCTAssertNil(BrowserYouTubeRetryRequest(retry, target));
    NSURL *autoplay = [NSURL URLWithString:[target.absoluteString stringByReplacingOccurrencesOfString:
        @"autoplay=0" withString:@"autoplay=1"]];
    XCTAssertNil(BrowserYouTubeRetryRequest(manual, autoplay));
}

- (void)testYouTubePreviewIsMutedAndIgnoresWatchParameters {
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/watch?v=d1cjv4So_Ys&t=1m&start=42&list=example&mute=0&controls=1"];
    NSURLRequest *preview = BrowserYouTubePreviewRequest(url, @"com.Example.TVBro");
    XCTAssertEqualObjects(preview.URL.absoluteString,
                          @"https://www.youtube.com/embed/d1cjv4So_Ys?playsinline=1&autoplay=1&mute=1&controls=0");
    XCTAssertEqualObjects([preview valueForHTTPHeaderField:@"Referer"], @"https://com.example.tvbro");
    XCTAssertNil(BrowserYouTubePreviewRequest(url, nil));
}

- (void)testYouTubePlayerStartTime {
    NSString *base = @"https://youtu.be/YE7VzlLtp-4?";
    NSString *player = @"https://www.youtube.com/embed/YE7VzlLtp-4?playsinline=1&autoplay=1";
    NSDictionary *offsets = @{@"t=91": @"&start=91", @"start=32": @"&start=32", @"t=1h2m3s": @"&start=3723",
                              @"t=2m": @"&start=120", @"t=-2": @"", @"t=9oops": @"", @"t=0": @""};
    for (NSString *query in offsets) {
        NSURL *link = [NSURL URLWithString:[base stringByAppendingString:query]];
        NSURLRequest *request = BrowserYouTubePlayerRequest(link, @"com.example.tvbro");
        XCTAssertEqualObjects(request.URL.absoluteString, [player stringByAppendingString:offsets[query]], @"%@", query);
    }
}

- (void)testYouTubeAppOnlyReceivesTheVideoAndExplicitStart {
    NSURL *url = [NSURL URLWithString:@"https://m.youtube.com/watch?v=CMKUmFO0BhY&list=example&si=ignored&t=1m2s#other"];
    XCTAssertEqualObjects(BrowserYouTubeAppURL(url, YES).absoluteString,
                          @"https://www.youtube.com/watch?v=CMKUmFO0BhY&t=62");
    XCTAssertEqualObjects(BrowserYouTubeAppURL(url, NO).absoluteString,
                          @"youtube://www.youtube.com/watch?v=CMKUmFO0BhY&t=62");
    XCTAssertEqualObjects(BrowserYouTubeAppURL([NSURL URLWithString:@"https://youtu.be/CMKUmFO0BhY"], NO).absoluteString,
                          @"youtube://www.youtube.com/watch?v=CMKUmFO0BhY");
}

- (void)testYouTubePlayerRejectsAmbiguousOrNonVideoURLs {
    for (NSString *link in @[
        @"http://www.youtube.com/watch?v=d1cjv4So_Ys",
        @"https://youtube.com.example.org/watch?v=d1cjv4So_Ys",
        @"https://user@youtube.com/watch?v=d1cjv4So_Ys",
        @"https://youtube.com:444/watch?v=d1cjv4So_Ys",
        @"https://www.youtube.com/embed/d1cjv4So_Ys",
        @"https://www.youtube.com/results?search_query=blender",
        @"https://www.youtube.com/watch?v=d1cjv4So_Ys&v=YE7VzlLtp-4",
        @"https://www.youtube.com/watch?v=&v=d1cjv4So_Ys",
        @"https://www.youtube.com/watch?v=d1cjv4So%2FYs",
        @"https://www.youtube.com/shorts/d1cjv4So_Ys/extra",
        @"https://youtu.be/d1cjv4So_Ys?v=YE7VzlLtp-4",
        @"https://youtu.be/short",
    ]) {
        NSURL *url = [NSURL URLWithString:link];
        XCTAssertNil(BrowserYouTubeAppURL(url, YES), @"%@", link);
        XCTAssertNil(BrowserYouTubeAppURL(url, NO), @"%@", link);
        XCTAssertNil(BrowserYouTubePlayerRequest(url, @"com.example.tvbro"), @"%@", link);
        XCTAssertNil(BrowserYouTubePreviewRequest(url, @"com.example.tvbro"), @"%@", link);
        XCTAssertEqualObjects(BrowserYouTubeWatchURL(url), url, @"%@", link);
    }
    XCTAssertNil(BrowserYouTubePlayerRequest([NSURL URLWithString:@"https://youtu.be/d1cjv4So_Ys"], nil));
}

@end

@protocol BrowserOfflineTabLoader
- (id)loadHTMLString:(NSString *)html baseURL:(NSURL *)url;
@end

// Exercise the real tab coordinator and WebKit, without reading preferences,
// writing a session or issuing a network request for a restored tab.
@interface BrowserGridTabTests : XCTestCase <BrowserTabCoordinatorHost, BrowserWebViewDelegate>
@property (nonatomic) UIView *root;
@property (nonatomic) XCTestExpectation *loaded;
@property (nonatomic) NSString *requestedURL;
@property (nonatomic, weak) BrowserTabCoordinator *owner;
@end

@implementation BrowserGridTabTests

- (void)browserTabCoordinatorRefreshControls {}
- (void)browserTabCoordinatorUpdateTextFontSize {}
- (BOOL)browserTabCoordinatorIsCursorModeEnabled { return NO; }
- (BOOL)browserTabCoordinatorIsTabOverviewVisible { return NO; }
- (void)ensureUserAgentConsistency {}
- (NSString *)userAgent { return nil; }
- (BOOL)scalePagesToFit { return NO; }
- (void)saveSessionForViewModel:(BrowserViewModel *)model {}
- (void)updateTab:(BrowserTabViewModel *)tab withPageTitle:(NSString *)title currentURLString:(NSString *)url {
    tab.URLString = url;
}
- (NSURLRequest *)requestForURLString:(NSString *)url {
    self.requestedURL = url;
    return nil;
}
- (NSURLRequest *)homePageRequest { return nil; }

- (void)webViewDidFinishLoad:(BrowserWebView *)page {
    [self.owner webViewDidFinishLoad:page];
    [self.loaded fulfill];
}

- (BrowserTabCoordinator *)coordinatorForModel:(BrowserViewModel *)model {
    self.continueAfterFailure = NO;
    self.root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1280, 720)];
    UIView *container = [[UIView alloc] initWithFrame:self.root.bounds];
    [self.root addSubview:container];
    BrowserTabCoordinator *owner = [[BrowserTabCoordinator alloc] initWithHost:self viewModel:model
        preferencesStore:(id)self navigationService:(id)self sessionStore:(id)self
        browserContainerView:container rootView:self.root cursorView:[UIImageView new]
        manualScrollPanRecognizer:[UIPanGestureRecognizer new] webViewDelegate:self scrollViewAllowBounces:NO];
    self.owner = owner;
    return owner;
}

- (BrowserWebView *)loadGridInActiveTab {
    BrowserWebView *page = self.owner.activeWebView;
    self.loaded = [self expectationWithDescription:@"Offline grid loaded"];
    id<BrowserOfflineTabLoader> runtime = [page valueForKey:@"runtimeWebView"];
    [runtime loadHTMLString:@"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<style>body{margin:0;height:5000px}</style><input type=search>"
         "<ytd-browse page-subtype=home><ytd-rich-grid-renderer><div id=contents></div></ytd-rich-grid-renderer></ytd-browse>"
         baseURL:[NSURL URLWithString:@"https://www.youtube.com/"]];
    [self waitForExpectationsWithTimeout:8 handler:nil];
    [self expectationForPredicate:[NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *bindings) {
        return page.scrollView.contentSize.height >= 4900;
    }] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertTrue(page.canReloadYouTubeGrid);
    return page;
}

- (void)testOnlyRecentIdleGridStaysLoadedAndDiscardedTabRestoresOnSelection {
    BrowserViewModel *model = [BrowserViewModel new];
    BrowserTabCoordinator *owner = [self coordinatorForModel:model];
    [owner createNewTabLoadingHomePage:NO];
    BrowserWebView *oldest = [self loadGridInActiveTab];
    BrowserTabViewModel *first = owner.activeTab;
    oldest.scrollView.contentOffset = CGPointMake(0, 840);
    [owner createNewTabLoadingHomePage:NO];
    BrowserWebView *recent = [self loadGridInActiveTab];
    [owner createNewTabLoadingHomePage:NO];
    BrowserWebView *active = owner.activeWebView;
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"superview == nil"] evaluatedWithObject:oldest handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertNil([owner tabForWebView:oldest]);
    XCTAssertEqual([owner tabForWebView:recent], model.tabs[1]);
    XCTAssertEqual(owner.activeWebView, active);
    XCTAssertEqual(model.tabs.count, 3u);
    XCTAssertEqualObjects(first.URLString, @"https://www.youtube.com/");
    XCTAssertTrue(first.needsScrollRestore);
    XCTAssertEqualWithAccuracy(first.savedScrollOffset.y, 840, 1);
    XCTAssertEqual(first.snapshotImage.size.width, 640);
    first.snapshotImage = nil;
    [owner prepareTabOverviewThumbnails];
    [owner preparePreviewForTab:first];
    XCTAssertNil(self.requestedURL);
    [owner switchToTabAtIndex:0];
    XCTAssertEqualObjects(self.requestedURL, first.URLString);
    BrowserWebView *replacement = [self loadGridInActiveTab];
    XCTAssertNotEqual(oldest, replacement);
    [self expectationForPredicate:[NSPredicate predicateWithBlock:^BOOL(id obj, NSDictionary *bindings) {
        return fabs(replacement.scrollView.contentOffset.y - 840) <= 1;
    }] evaluatedWithObject:replacement handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertFalse(first.needsScrollRestore);
}

- (void)testPressureTrimProtectsDraftsAndIgnoresAReplyAfterSwitchingBack {
    BrowserViewModel *model = [BrowserViewModel new];
    BrowserTabCoordinator *owner = [self coordinatorForModel:model];
    [owner createNewTabLoadingHomePage:NO];
    BrowserWebView *page = [self loadGridInActiveTab];
    BrowserTabViewModel *first = owner.activeTab;
    [page stringByEvaluatingJavaScriptFromString:@"document.querySelector('input').value='draft'"];
    [owner createNewTabLoadingHomePage:NO];
    [owner trimInactiveYouTubeGrids];
    // Read in the same document after WebKit has processed the safety check.
    XCTAssertEqualObjects([page stringByEvaluatingJavaScriptFromString:@"document.querySelector('input').value"], @"draft");
    XCTAssertEqual([owner tabForWebView:page], first);
    [page stringByEvaluatingJavaScriptFromString:@"document.querySelector('input').value=''"];
    [owner trimInactiveYouTubeGrids];
    [owner switchToTabAtIndex:0];
    [page stringByEvaluatingJavaScriptFromString:@"document.title"];
    XCTAssertEqual(owner.activeWebView, page);
    XCTAssertEqual([owner tabForWebView:page], first);
    [owner switchToTabAtIndex:1];
    [owner trimInactiveYouTubeGrids];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"superview == nil"] evaluatedWithObject:page handler:nil];
    [self waitForExpectationsWithTimeout:4 handler:nil];
    XCTAssertEqual(model.tabs.count, 2u);
    XCTAssertTrue(first.needsScrollRestore);
}

@end

@interface BrowserRemoteTests : XCTestCase
@end

@implementation BrowserRemoteTests

- (void)press:(XCUIRemoteButton)button {
    [XCUIRemote.sharedRemote pressButton:button];
    [NSThread sleepForTimeInterval:0.35];
}

- (void)capture:(NSString *)name {
    XCUIScreenshot *shot = XCUIScreen.mainScreen.screenshot;
    XCTAttachment *attachment = [XCTAttachment attachmentWithScreenshot:shot];
    attachment.name = name;
    attachment.lifetime = XCTAttachmentLifetimeKeepAlways;
    [self addAttachment:attachment];
}

- (void)testToolbarAddressTabsAndSettings {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    app.launchArguments = @[@"-BrowserSession", @"{tabs=({URLString=\"about:blank\";});activeTabIndex=0;}",
                            @"-TVBarOrder", @"()", @"-TVBarInitialFocus", @"address", @"-TVBarHiddenActions", @"(find)",
                            @"-HISTORY", @"()", @"-FAVORITES", @"()",
                            @"-DontShowDashboardOnLaunch", @"NO", @"-homepage", @"about:blank"];
    [app launch];
    XCUIElement *address = app.buttons[@"TVBar.address"];
    XCTAssertTrue([address waitForExistenceWithTimeout:5]);
    XCUIElementQuery *tabs = [app.buttons matchingIdentifier:@"TVBar.tab"];
    XCTAssertEqual(tabs.count, 1u);
    XCTAssertTrue(address.hasFocus);
    [self capture:@"toolbar"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertFalse(address.exists);
    [self capture:@"home"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(address.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCUIElement *field = app.textFields[@"Search or enter address"];
    XCTAssertTrue(field.hasFocus);
    [self capture:@"address"];
    [self press:XCUIRemoteButtonSelect];
    [self capture:@"keyboard"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(field.hasFocus);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(address.hasFocus);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(tabs.firstMatch.hasFocus);
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.newTab"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqual(tabs.count, 2u);
    XCTAssertTrue([tabs elementBoundByIndex:1].hasFocus);
    [self capture:@"tabs"];
    XCTAssertEqual([app.buttons matchingIdentifier:@"TVBar.closeTab"].count, 1u);
    [self press:XCUIRemoteButtonLeft];
    XCTAssertTrue(tabs.firstMatch.hasFocus);
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue([tabs elementBoundByIndex:1].hasFocus);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(address.hasFocus);
    for (int i = 0; i < 3; i++) [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.more"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue(app.cells.firstMatch.hasFocus);
    [self capture:@"more"];
    for (int i = 0; i < 7; i++) [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.staticTexts[@"Customize toolbar"] waitForExistenceWithTimeout:3]);
    [self capture:@"settings"];
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.staticTexts[@"Initial focus"] waitForExistenceWithTimeout:3]);
    [self capture:@"customize"];
    [self press:XCUIRemoteButtonMenu];
    [self capture:@"afterCustomize"];
    XCTAssertTrue([app.staticTexts[@"Search engine"] waitForExistenceWithTimeout:3]);
    XCTAssertTrue([app.cells elementBoundByIndex:1].hasFocus);
}

// A cell can have focus while looking almost identical to its neighbours.
// Compare the rendered row before and after the remote moves, in either theme.
- (CGFloat)rowBrightness:(XCUIElement *)row {
    UIImage *image = row.screenshot.image;
    uint8_t gray = 0;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(&gray, 1, 1, 8, 1, space, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(space);
    XCTAssertNotEqual(context, NULL);
    if (!context) return 0;
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, 1, 1), image.CGImage);
    CGContextRelease(context);
    return gray / 255.0;
}

- (void)openAdvancedSettings:(XCUIApplication *)app {
    XCTAssertTrue([app.buttons[@"TVBar.address"] waitForExistenceWithTimeout:5]);
    for (int i = 0; i < 3; i++) [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.more"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    for (int i = 0; i < 7; i++) [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.staticTexts[@"Search engine"] waitForExistenceWithTimeout:3]);

    XCUIElement *advanced = [app.cells containingType:XCUIElementTypeStaticText identifier:@"Advanced settings"].firstMatch;
    for (int i = 0; i < 8 && !(advanced.exists && advanced.hasFocus); i++) [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(advanced.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.staticTexts[@"Go To Home Page"] waitForExistenceWithTimeout:3]);
    XCTAssertTrue(app.cells.firstMatch.hasFocus);
}

- (void)testAdvancedSettingsFocusMovesAndScrolls {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [self launchWithHTML:@"<body style='background:white'></body>"];
    [self openAdvancedSettings:app];
    CGFloat focused = [self rowBrightness:app.cells.firstMatch];
    [self capture:@"advancedFirst"];
    [self press:XCUIRemoteButtonDown];
    XCTAssertFalse(app.cells.firstMatch.hasFocus);
    XCTAssertTrue([app.cells elementBoundByIndex:1].hasFocus);
    XCTAssertGreaterThan(fabs(focused - [self rowBrightness:app.cells.firstMatch]), 0.30);
    [self capture:@"advancedSecond"];
    for (int i = 0; i < 13; i++) [self press:XCUIRemoteButtonDown];
    XCTAssertTrue([app.cells containingType:XCUIElementTypeStaticText identifier:@"Clear Cache"].firstMatch.hasFocus);
    [self capture:@"advancedMaintenance"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertFalse(app.staticTexts[@"Clear Cache"].exists);
}

- (void)checkAdvancedToggle:(NSString *)title inApp:(XCUIApplication *)app {
    XCUIElement *row = [app.cells containingType:XCUIElementTypeStaticText identifier:title].firstMatch;
    XCTAssertTrue(row.hasFocus);
    NSString *initial = row.value;
    XCTAssertTrue([initial isEqual:@"On"] || [initial isEqual:@"Off"]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue(row.hasFocus);
    XCTAssertEqualObjects(row.value, [initial isEqual:@"On"] ? @"Off" : @"On");
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue(row.hasFocus);
    XCTAssertEqualObjects(row.value, initial);
}

- (void)testAdvancedSettingsRepeatedAdjustmentsKeepFocus {
    self.continueAfterFailure = NO;
    // Record the actual size of text that inherits its font from a parent.
    XCUIApplication *app = [self launchWithHTML:
        @"<body style='margin:64px;font-family:system-ui'>"
         "<p style='font-size:40px'><span>Text size preview</span></p><button>Sizes</button>"
         "<script>const sample=document.querySelector('span'),sizes=[];"
         "new MutationObserver(()=>{"
             "sizes.push(getComputedStyle(sample).fontSize);"
             "document.querySelector('button').textContent=sizes.slice(-6).join(' ');"
         "}).observe(sample,{attributes:true,attributeFilter:['style']})</script>"];
    [self openAdvancedSettings:app];
    for (int i = 0; i < 6; i++) [self press:XCUIRemoteButtonDown];
    [self checkAdvancedToggle:@"Scale Pages to Fit" inApp:app];

    XCUIElement *increase = [app.cells containingType:XCUIElementTypeStaticText identifier:@"Increase Font Size"].firstMatch;
    XCUIElement *decrease = [app.cells containingType:XCUIElementTypeStaticText identifier:@"Decrease Font Size"].firstMatch;
    XCUIElement *reset = [app.cells containingType:XCUIElementTypeStaticText identifier:@"Reset Font Size"].firstMatch;
    // Begin at the default size even when a previous run left a different value.
    for (int i = 0; i < 3; i++) [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(reset.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue(reset.hasFocus);
    XCTAssertEqualObjects(reset.value, @"100%");
    [self press:XCUIRemoteButtonUp];
    [self press:XCUIRemoteButtonUp];
    XCTAssertTrue(increase.hasFocus);
    for (NSString *value in @[@"105%", @"110%", @"115%"]) {
        [self press:XCUIRemoteButtonSelect];
        XCTAssertTrue(increase.hasFocus);
        XCTAssertEqualObjects(increase.value, value);
    }
    [self capture:@"advancedFont"];
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(decrease.hasFocus);
    XCTAssertEqualObjects(decrease.value, @"115%");
    for (NSString *value in @[@"110%", @"105%"]) {
        [self press:XCUIRemoteButtonSelect];
        XCTAssertTrue(decrease.hasFocus);
        XCTAssertEqualObjects(decrease.value, value);
    }
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue(reset.hasFocus);
    XCTAssertEqualObjects(reset.value, @"100%");
    XCTAssertEqualObjects(increase.value, @"100%");
    [self press:XCUIRemoteButtonDown];
    [self checkAdvancedToggle:@"Full Screen Player" inApp:app];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertFalse(reset.exists);
    XCTAssertTrue([app.buttons[@"42px 44px 46px 44px 42px 40px"] waitForExistenceWithTimeout:3]);
}

- (XCUIApplication *)launchWithHTML:(NSString *)html {
    return [self launchWithHTML:html extraArguments:@[]];
}

- (XCUIApplication *)launchWithHTML:(NSString *)html extraArguments:(NSArray<NSString *> *)arguments {
    NSString *base64 = [[html dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    NSString *session = [NSString stringWithFormat:@"{tabs=({URLString=\"data:text/html;base64,%@\";});activeTabIndex=0;}", base64];
    XCUIApplication *app = [XCUIApplication new];
    app.launchArguments = @[@"-BrowserSession", session, @"-TVBarOrder", @"()", @"-TVBarInitialFocus", @"address",
                            @"-TVBarHiddenActions", @"(find)",
                            @"-DontShowDashboardOnLaunch", @"NO", @"-homepage", @"about:blank"];
    app.launchArguments = [app.launchArguments arrayByAddingObjectsFromArray:arguments];
    [app launch];
    return app;
}

- (void)testHoldingDownScrollsIntoLazyLoadedResults {
    self.continueAfterFailure = NO;
    // The second batch only exists after a scroll. Report success when the
    // viewport actually crosses the original end of the list.
    XCUIApplication *app = [self launchWithHTML:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<style>body{margin:0}article{height:20vh}button{position:fixed;top:25%}</style>"
         "<button>First batch</button><main></main>"
         "<script>const row='<article>Video</article>',next=document.createElement('section');"
         "document.querySelector('main').innerHTML=row.repeat(7);let loading=false;"
         "addEventListener('scroll',function loadMore(){"
             "if(!loading && scrollY+innerHeight>=document.documentElement.scrollHeight-2){"
                 "loading=true;setTimeout(()=>{next.innerHTML=row.repeat(14);document.body.append(next)},400);"
             "}"
             "if(!next.isConnected)return;"
             "if(next.getBoundingClientRect().top>=innerHeight)return;"
             "document.querySelector('button').textContent='Second batch visible';"
             "removeEventListener('scroll',loadMore);"
         "})</script>"];
    XCTAssertTrue([app.buttons[@"First batch"] waitForExistenceWithTimeout:8]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertFalse(app.buttons[@"TVBar.address"].exists);
    [XCUIRemote.sharedRemote pressButton:XCUIRemoteButtonDown forDuration:3.5];
    XCTAssertTrue([app.buttons[@"Second batch visible"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"TVBar.address"] waitForExistenceWithTimeout:3]);
}

- (void)testTabDisplaysUpdatedDocumentTitleWithoutLosingFocus {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [self launchWithHTML:
        @"<title>Initial title</title><button style='position:fixed;inset:0' "
         "onclick=\"setTimeout(()=>document.title='(2) Inbox',2000)\">Rename</button>"];
    XCUIElement *tab = app.buttons[@"TVBar.tab"];
    XCTAssertTrue([app.buttons[@"Rename"] waitForExistenceWithTimeout:8]);
    XCTAssertEqualObjects(tab.label, @"Initial title");
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(tab.hasFocus);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"label == '(2) Inbox'"]
              evaluatedWithObject:tab handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertTrue(tab.hasFocus);
    XCTAssertEqualObjects(app.buttons[@"TVBar.closeTab"].value, @"(2) Inbox");
}

- (void)testLongPressOffersYouTubeAppForVideoLinkWithoutNavigating {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [self launchWithHTML:
        @"<title>Video list</title><a style='position:fixed;inset:0' "
         "href='https://www.youtube.com/watch?v=CMKUmFO0BhY'><button>Video card</button></a>"];
    XCTAssertTrue([app.buttons[@"Video card"] waitForExistenceWithTimeout:8]);
    [self press:XCUIRemoteButtonMenu];
    [XCUIRemote.sharedRemote pressButton:XCUIRemoteButtonSelect forDuration:0.85];
    XCUIElement *openApp = [app.buttons matchingPredicate:
        [NSPredicate predicateWithFormat:@"label CONTAINS 'YouTube App'"]].firstMatch;
    XCTAssertTrue([openApp waitForExistenceWithTimeout:4]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"Video card"] waitForExistenceWithTimeout:4]);
    XCTAssertFalse(openApp.exists);
}

- (void)checkHistoryArrows:(XCUIApplication *)app back:(BOOL)back forward:(BOOL)forward {
    XCUIElement *previous = app.buttons[@"TVBar.back"];
    XCUIElement *next = app.buttons[@"TVBar.forward"];
    XCTAssertTrue(previous.exists && next.exists);
    XCTAssertEqualObjects(previous.value ?: @"", back ? @"" : @"Unavailable");
    XCTAssertEqualObjects(next.value ?: @"", forward ? @"" : @"Unavailable");
}

- (void)testToolbarStepsThroughPageHistoryWithoutClosingTheBar {
    self.continueAfterFailure = NO;
    // All three entries share a URL. Keep the bar open so a stale WebKit
    // canGoForward hint cannot suppress a valid press after the first Back.
    XCUIApplication *app = [self launchWithHTML:
        @"<!doctype html><button id=report></button><script>"
         "history.replaceState(1,'');history.pushState(2,'');history.pushState(3,'');"
         "const reportEl=document.getElementById('report');let presses='';"
         "const show=()=>reportEl.textContent='Step '+history.state+' '+(presses||'ready');"
         "for(const name of ['back','forward']){"
             "const step=history[name].bind(history);"
             "history[name]=()=>{presses+=name[0];show();step()}"
         "}"
         "addEventListener('popstate',show);show()</script>"];
    XCTAssertTrue([app.buttons[@"Step 3 ready"] waitForExistenceWithTimeout:8]);
    [self checkHistoryArrows:app back:YES forward:NO];
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(app.buttons[@"TVBar.back"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Step 2 b"] waitForExistenceWithTimeout:3]);
    [self checkHistoryArrows:app back:YES forward:YES];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Step 1 bb"] waitForExistenceWithTimeout:3]);
    XCTAssertTrue(app.buttons[@"TVBar.back"].hasFocus);
    [self checkHistoryArrows:app back:NO forward:YES];
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.forward"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Step 2 bbf"] waitForExistenceWithTimeout:3]);
    [self checkHistoryArrows:app back:YES forward:YES];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Step 3 bbff"] waitForExistenceWithTimeout:3]);
    XCTAssertTrue(app.buttons[@"TVBar.forward"].hasFocus);
    [self checkHistoryArrows:app back:YES forward:NO];
    // At the end the page still receives exactly one call, with no traversal.
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Step 3 bbfff"] waitForExistenceWithTimeout:3]);
    [self checkHistoryArrows:app back:YES forward:NO];
}

- (void)testBackRestoresScrolledListAfterDelayedLayout {
    self.continueAfterFailure = NO;
    // A list that opts out of WebKit restoration and always rebuilds
    // its lower rows asynchronously, including on a cached return.
    XCUIApplication *app = [self launchWithHTML:
        @"<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<style>body{margin:0}button{position:fixed;inset:0}</style>"
         "<button onclick=\"location.href='about:blank'\">List top</button>"
         "<script>history.scrollRestoration='manual';"
         "const button=document.querySelector('button');"
         "function update(){button.textContent=Math.abs(scrollY-innerHeight)<2?'Last row':'List top'}"
         "addEventListener('scroll',update);"
         "addEventListener('pageshow',()=>{"
             "document.body.style.height='100vh';scrollTo(0,0);update();"
             "setTimeout(()=>{document.body.style.height='200vh';update()},400);"
         "})</script>"];
    XCTAssertTrue([app.buttons[@"List top"] waitForExistenceWithTimeout:8]);
    [self press:XCUIRemoteButtonMenu];
    [XCUIRemote.sharedRemote pressButton:XCUIRemoteButtonDown forDuration:3.5];
    XCTAssertTrue([app.buttons[@"Last row"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Search or enter address"] waitForExistenceWithTimeout:5]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(app.buttons[@"TVBar.back"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Last row"] waitForExistenceWithTimeout:5]);
    [self checkHistoryArrows:app back:NO forward:YES];
}

- (void)testMicrophoneOpensKeyboard {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    app.launchArguments = @[@"-BrowserSession", @"{tabs=({URLString=\"about:blank\";});activeTabIndex=0;}",
                            @"-TVBarOrder", @"()", @"-TVBarInitialFocus", @"address",
                            @"-TVBarHiddenActions", @"(find)", @"-DontShowDashboardOnLaunch", @"NO"];
    [app launch];
    XCUIElement *voice = app.buttons[@"TVBar.voice"];
    XCTAssertTrue([voice waitForExistenceWithTimeout:6]);
    for (int i = 0; i < 6; i++) [self press:XCUIRemoteButtonLeft];
    XCTAssertTrue(voice.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.keyboards.firstMatch waitForExistenceWithTimeout:4], @"%@", app.debugDescription);
    [self capture:@"dictation"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(app.textFields[@"Search or enter address"].hasFocus);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(voice.hasFocus);
}

- (void)testTopCloseLeavesAppAndKeepsTabs {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    NSString *session = @"{tabs=({URLString=\"about:blank\";title=First;},{URLString=\"about:blank\";});activeTabIndex=1;}";
    app.launchArguments = @[@"-BrowserSession", session, @"-TVBarOrder", @"()", @"-TVBarInitialFocus", @"address",
                            @"-TVBarHiddenActions", @"(find)", @"-DontShowDashboardOnLaunch", @"NO"];
    [app launch];
    XCUIElement *closeApp = app.buttons[@"TVBar.closeApp"];
    XCTAssertTrue([closeApp waitForExistenceWithTimeout:6]);
    for (int i = 0; i < 7; i++) [self press:XCUIRemoteButtonLeft];
    XCTAssertTrue(closeApp.hasFocus);
    XCTAssertEqualObjects(closeApp.label, @"Close app");
    [self press:XCUIRemoteButtonSelect];
    NSPredicate *background = [NSPredicate predicateWithBlock:^BOOL(XCUIApplication *browser, NSDictionary *bindings) {
        return browser.state == XCUIApplicationStateRunningBackground ||
               browser.state == XCUIApplicationStateRunningBackgroundSuspended;
    }];
    [self expectationForPredicate:background evaluatedWithObject:app handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    [app activate];
    // tvOS reports foreground before the Home Screen hands the remote back.
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"hasFocus == YES"]
              evaluatedWithObject:app.buttons[@"Search or enter address"] handler:nil];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"TVBar.address"] waitForExistenceWithTimeout:3]);
    XCUIElementQuery *tabs = [app.buttons matchingIdentifier:@"TVBar.tab"];
    XCTAssertEqual(tabs.count, 2u);
    XCTAssertEqualObjects(tabs.firstMatch.label, @"First");
    XCTAssertTrue([tabs elementBoundByIndex:1].selected);
}

- (void)testRestoredTabKeepsOffsetAfterDelayedLayout {
    self.continueAfterFailure = NO;
    NSString *html = @"<!doctype html><button style='position:fixed;top:30%'>Loading</button>"
                      "<script>onscroll=()=>{if(scrollY>0)document.querySelector('button').textContent='Restored'};"
                      "setTimeout(()=>document.body.style.height='400vh',500)</script>";
    NSString *base64 = [[html dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    // Preserve numeric scroll offsets when passing the session through launch arguments.
    NSMutableArray *tabs = [NSMutableArray array];
    for (int i = 0; i < 9; i++) [tabs addObject:@{@"URLString": @"about:blank"}];
    [tabs addObject:@{@"URLString": [@"data:text/html;base64," stringByAppendingString:base64],
                      @"scrollOffsetX": @0, @"scrollOffsetY": @765}];
    NSData *plist = [NSPropertyListSerialization dataWithPropertyList:@{@"tabs": tabs, @"activeTabIndex": @9}
                                                                format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    NSString *session = [[NSString alloc] initWithData:plist encoding:NSUTF8StringEncoding];
    session = [[session componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@""];
    XCUIApplication *app = [XCUIApplication new];
    app.launchArguments = @[@"-BrowserSession", session, @"-TVBarInitialFocus", @"address",
                            @"-DontShowDashboardOnLaunch", @"NO"];
    [app launch];
    XCTAssertTrue([app.buttons[@"Restored"] waitForExistenceWithTimeout:8]);
    XCUIElement *last = [[app.buttons matchingIdentifier:@"TVBar.tab"] elementBoundByIndex:9];
    XCTAssertTrue(last.selected);
    XCTAssertTrue(CGRectContainsRect(app.frame, last.frame));
}

- (void)testTabsGrowAndScrollPastFive {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    NSString *session = @"{tabs=({URLString=\"about:blank\";title=First;},{URLString=\"about:blank\";},"
                         "{URLString=\"about:blank\";},{URLString=\"about:blank\";},{URLString=\"about:blank\";});activeTabIndex=4;}";
    app.launchArguments = @[@"-BrowserSession", session, @"-TVBarInitialFocus", @"address",
                            @"-DontShowDashboardOnLaunch", @"NO", @"-homepage", @"about:blank"];
    [app launch];
    XCUIElement *plus = app.buttons[@"TVBar.newTab"];
    XCTAssertTrue([plus waitForExistenceWithTimeout:6]);
    XCUIElementQuery *tabs = [app.buttons matchingIdentifier:@"TVBar.tab"];
    XCTAssertEqual(tabs.count, 5u);
    [self press:XCUIRemoteButtonDown];
    for (int i = 0; i < 5 && !plus.hasFocus; i++) [self press:XCUIRemoteButtonRight];
    for (NSUInteger count = 6; count <= 10; count++) {
        XCTAssertTrue(plus.hasFocus);
        [self press:XCUIRemoteButtonSelect];
        XCTAssertEqual(tabs.count, count);
        XCUIElement *last = [tabs elementBoundByIndex:count - 1];
        XCTAssertTrue(last.hasFocus && last.selected);
        XCTAssertGreaterThan(CGRectGetWidth(last.frame), 200);
        if (count < 10) [self press:XCUIRemoteButtonRight];
    }
    [XCUIRemote.sharedRemote pressButton:XCUIRemoteButtonSelect forDuration:0.85];
    XCTAssertTrue([app.sheets.buttons[@"New tab to the right"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    for (int i = 0; i < 9; i++) [self press:XCUIRemoteButtonLeft];
    XCTAssertTrue(tabs.firstMatch.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(tabs.firstMatch.selected);
    XCTAssertEqual(tabs.count, 10u);
}

- (void)testBottomCloseTargetsCurrentTabAndRestoresHomeAfterLastTab {
    // The first tab has a previous entry, the new blank tab has none.
    self.continueAfterFailure = NO;
    XCUIApplication *app = [self launchWithHTML:@"<title>First page</title><script>history.pushState(1,'')</script><button>First page loaded</button>"];
    XCTAssertTrue([app.buttons[@"First page loaded"] waitForExistenceWithTimeout:8]);
    [self checkHistoryArrows:app back:YES forward:NO];
    XCUIElementQuery *tabs = [app.buttons matchingIdentifier:@"TVBar.tab"];
    XCUIElement *close = app.buttons[@"TVBar.closeTab"];
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonRight];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqual(tabs.count, 2u);
    [self press:XCUIRemoteButtonLeft];
    XCTAssertTrue(tabs.firstMatch.hasFocus);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(app.buttons[@"TVBar.back"].hasFocus);
    [self press:XCUIRemoteButtonLeft];
    XCTAssertTrue(close.hasFocus);
    XCTAssertEqualObjects(close.value, [tabs elementBoundByIndex:1].label);
    [self checkHistoryArrows:app back:NO forward:NO];
    XCTAssertGreaterThan(CGRectGetMinY(close.frame), CGRectGetMaxY(tabs.firstMatch.frame));
    [self capture:@"closeTab"];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqual(tabs.count, 1u);
    XCTAssertTrue(tabs.firstMatch.hasFocus);
    XCTAssertTrue(app.buttons[@"First page loaded"].exists);
    [self checkHistoryArrows:app back:YES forward:NO];
    XCTAssertEqualObjects(close.value, tabs.firstMatch.label);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(close.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqual(tabs.count, 1u);
    XCTAssertTrue(tabs.firstMatch.hasFocus);
    XCTAssertFalse(app.buttons[@"First page loaded"].exists);
    XCTAssertEqualObjects(app.buttons[@"TVBar.address"].value, @"");
}

- (void)testHoldingBottomCloseConfirmsBeforeClosingOtherTabs {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    NSString *session = @"{tabs=({URLString=\"about:blank\";title=Left;},{URLString=\"about:blank\";},"
                         "{URLString=\"about:blank\";title=Right;});activeTabIndex=1;}";
    app.launchArguments = @[@"-BrowserSession", session,
                            @"-TVBarOrder", @"()", @"-TVBarInitialFocus", @"back",
                            @"-TVBarHiddenActions", @"(find)", @"-DontShowDashboardOnLaunch", @"NO"];
    [app launch];
    XCUIElementQuery *tabs = [app.buttons matchingIdentifier:@"TVBar.tab"];
    XCTAssertTrue([app.buttons[@"TVBar.back"] waitForExistenceWithTimeout:6]);
    XCTAssertEqual(tabs.count, 3u);
    NSString *currentTitle = [tabs elementBoundByIndex:1].label;
    [self press:XCUIRemoteButtonLeft];
    XCUIElement *close = app.buttons[@"TVBar.closeTab"];
    XCTAssertTrue(close.hasFocus);
    XCUIElement *confirm = [app.sheets.buttons matchingIdentifier:@"Close other tabs"].firstMatch;
    [XCUIRemote.sharedRemote pressButton:XCUIRemoteButtonSelect forDuration:0.85];
    XCTAssertTrue([confirm waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertEqual(tabs.count, 3u);
    XCTAssertTrue([tabs elementBoundByIndex:1].hasFocus);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(close.hasFocus);
    [XCUIRemote.sharedRemote pressButton:XCUIRemoteButtonSelect forDuration:0.85];
    XCTAssertTrue([confirm waitForExistenceWithTimeout:3]);
    // tvOS focuses Cancel to the left of the destructive action.
    [self press:XCUIRemoteButtonRight];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqual(tabs.count, 1u);
    XCTAssertEqualObjects(tabs.firstMatch.label, currentTitle);
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"hasFocus == YES"]
              evaluatedWithObject:tabs.firstMatch handler:nil];
    [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testAdBadgeCountsBlockedRequestsAndHidesOnNewTab {
    self.continueAfterFailure = NO;
    NSMutableString *html = [NSMutableString stringWithString:@"<title>Ad filter</title>"];
    for (int i = 0; i < 10; i++) {
        [html appendFormat:@"<img src='https://www.youtube.com/pagead/tvbro-test-%d.png'>", i];
    }
    XCUIApplication *app = [self launchWithHTML:html];
    XCUIElement *ads = app.buttons[@"TVBar.ads"];
    [self expectationForPredicate:[NSPredicate predicateWithFormat:@"value == %@", @"On, 10 blocked requests"]
              evaluatedWithObject:ads handler:nil];
    [self waitForExpectationsWithTimeout:8 handler:nil];
    [self capture:@"adCount"];
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.newTab"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqualObjects(ads.value, @"On");
}

- (void)testQuickBarNavigationZoomAndFullScreen {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [self launchWithHTML:
        @"<title>Page controls</title><button>Video page</button><video playsinline width='480' height='270'></video>"];
    XCTAssertTrue([app.buttons[@"Video page"] waitForExistenceWithTimeout:8]);
    XCTAssertFalse(app.buttons[@"TVBar.youtubeColumns"].exists);
    XCTAssertTrue(app.buttons[@"TVBar.address"].hasFocus);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(app.buttons[@"TVBar.tab"].hasFocus);
    [self press:XCUIRemoteButtonDown];
    [self capture:@"quickBar"];
    [self checkHistoryArrows:app back:NO forward:NO];
    XCTAssertTrue(app.buttons[@"TVBar.back"].hasFocus);
    for (int i = 0; i < 3; i++) [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.zoomIn"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqualObjects(app.staticTexts[@"TVBar.zoomPercent"].label, @"110%");
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.zoomOut"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqualObjects(app.staticTexts[@"TVBar.zoomPercent"].label, @"100%");
    [self press:XCUIRemoteButtonUp];
    XCTAssertTrue(app.buttons[@"TVBar.tab"].hasFocus);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(app.buttons[@"TVBar.zoomOut"].hasFocus);
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.ads"].hasFocus);
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.fullscreen"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertFalse(app.buttons[@"TVBar.address"].exists);
    XCTAssertFalse(app.buttons[@"TVBar.fullscreen"].exists);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertFalse(app.buttons[@"TVBar.address"].exists);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"TVBar.address"] waitForExistenceWithTimeout:3]);
}

// A page-sized target detects a second Select leaking through the tab button.
// Keep the fixture offline so this test also exercises a fresh simulator.
- (void)testTabSelectionDoesNotClickThrough {
    self.continueAfterFailure = NO;
    NSString *html = @"<title>Pointer test</title><button style='position:fixed;inset:0' "
                      "onclick='this.innerText=\"Activated\"'>Ready</button>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCUIElement *tab = app.buttons[@"TVBar.tab"];
    XCTAssertTrue([tab waitForExistenceWithTimeout:5]);
    XCTAssertTrue([app.buttons[@"Ready"] waitForExistenceWithTimeout:5]);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(tab.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertFalse(tab.exists);
    XCTAssertFalse([app.buttons[@"Activated"] waitForExistenceWithTimeout:1]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Activated"] waitForExistenceWithTimeout:3]);
}

- (void)testFullScreenOnPageUsesChosenVideo {
    self.continueAfterFailure = NO;
    NSString *html = @"<!doctype html><title>Choose a video</title>"
                      "<style>.player{position:relative;width:320px;height:180px}"
                      ".player video{width:100%;height:100%}button{position:absolute;inset:12px auto auto 12px}</style>"
                      "<video title='First' playsinline width='480' height='270'></video>"
                      "<div class='player'><video title='Second' playsinline></video><button>Small</button></div>"
                      "<script>const video=document.querySelector('.player video');"
                      "new ResizeObserver(()=>{document.querySelector('button').textContent="
                      "video.clientWidth===innerWidth && video.clientHeight===innerHeight?'Second expanded':'Small';"
                      "}).observe(video);</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Small"] waitForExistenceWithTimeout:15]);
    [self press:XCUIRemoteButtonRight];
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.videos"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCUIElement *second = [app.alerts.buttons matchingIdentifier:@"2. Second"].firstMatch;
    XCTAssertTrue([second waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonSelect];
    XCUIElement *expand = [app.alerts.buttons matchingIdentifier:@"Full screen on page"].firstMatch;
    XCTAssertTrue([expand waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Second expanded"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"Small"] waitForExistenceWithTimeout:3]);
}

- (void)testYouTubeWebFullScreenKeepsThePagePlayer {
    self.continueAfterFailure = NO;
    NSString *html = @"<!doctype html><title>Page player</title>"
        "<style>#movie_player{position:fixed;left:calc(50% - 160px);top:calc(50% - 90px);width:320px;height:180px}"
        "video,button{position:absolute;inset:0;width:100%;height:100%}</style>"
        "<div id='movie_player' class='html5-video-player'><video playsinline></video>"
        "<button class='ytp-fullscreen-button' aria-disabled='true'>Inline</button></div>"
        "<script>const v=document.querySelector('video'),b=document.querySelector('button');"
        "let barWidth=0;window.addEventListener('resize',()=>{barWidth=v.clientWidth});"
        "v.parentElement.onmousemove=()=>{if(barWidth===innerWidth)b.textContent='Controls visible'};"
        "new ResizeObserver(()=>{b.textContent=v.clientWidth===innerWidth && v.clientHeight===innerHeight"
        "?'Page player expanded':'Inline'}).observe(v)</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Inline"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Page player expanded"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Controls visible"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"Inline"] waitForExistenceWithTimeout:3]);
}

- (void)testYouTubeWebProgressBarSeeksTheOriginalPlayerOnlyOnce {
    NSString *html = @"<!doctype html><div id='movie_player' class='html5-video-player'>"
        "<video playsinline></video><button>Before seek</button>"
        "<div class='ytp-progress-bar' style='position:fixed;inset:35% 0'><span style='display:block;height:100%'></span></div>"
        "</div><script>const p=document.querySelector('#movie_player'),b=p.querySelector('button');"
        "let seeks=0;p.getDuration=()=>200;"
        "p.seekTo=(t,allow)=>{b.textContent=++seeks===1&&allow&&Math.abs(t-100)<10?'Seek received':'Wrong seek'};"
        "p.querySelector('.ytp-progress-bar').onclick=()=>b.textContent='Duplicate click'</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Before seek"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Seek received"] waitForExistenceWithTimeout:3]);
}

- (void)testDPlayerUsesWebFullScreenAndPlayerControls {
    self.continueAfterFailure = NO;
    // Position the bottom-right control under the initial pointer. Only the
    // player's web API should change the layout, even after a second Select.
    NSString *html = @"<!doctype html><title>DPlayer web API</title>"
                      "<style>.dplayer{position:fixed;right:calc(50% - 16px);bottom:calc(50% - 16px);width:320px;height:180px}"
                      ".dplayer-fulled{inset:0;width:100%;height:100%}video{width:100%;height:100%}"
                      "button{position:absolute;right:0;bottom:0;width:180px;height:80px}</style>"
                      "<div class='dplayer'><video playsinline class='dplayer-video-current'></video>"
                      "<div class='dplayer-controller'><div class='dplayer-full'>"
                      "<button class='dplayer-icon dplayer-full-icon'>Ready</button></div></div></div>"
                      "<script>const container=document.querySelector('.dplayer'),video=container.querySelector('video');"
                      "const button=container.querySelector('button'),calls=[];"
                      "function record(name){calls.push(name);button.textContent=calls.join(' ')}"
                      "function setFull(mode,on){"
                      " if(mode!=='web')return record('Wrong mode');"
                      " container.classList.toggle('dplayer-fulled',on);"
                      " document.body.classList.toggle('dplayer-web-fullscreen-fix',on);"
                      " if(video.clientWidth!==(on?innerWidth:320)||video.clientHeight!==(on?innerHeight:180))return record('Wrong size');"
                      " record(on?'Web':'Cancel')}"
                      "window.a_dp={container,video,toggle(){record('Toggle')},fullScreen:{"
                      " request(mode){setFull(mode,true)},cancel(mode){setFull(mode,false)},"
                      " isFullScreen(mode){return mode==='web'&&container.classList.contains('dplayer-fulled')}}};"
                      "button.onclick=()=>record('Browser');"
                      "const styles=new MutationObserver(()=>{"
                      " if(container.style.position==='fixed'||video.style.position==='fixed') record('Inline CSS')});"
                      "for(const el of [container,video]){"
                      " el.requestFullscreen=el.webkitRequestFullscreen=el.webkitEnterFullscreen=button.onclick;"
                      " styles.observe(el,{attributes:true,attributeFilter:['style']})}</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Ready"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Web"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Web Toggle"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"Web Toggle Cancel"] waitForExistenceWithTimeout:3]);
    XCTAssertFalse(app.buttons[@"TVBar.address"].exists);
}

- (void)testDPlayerFullScreenButtonUsesItsOwnVideo {
    self.continueAfterFailure = NO;
    // The larger video would win automatic selection. Put a DPlayer control
    // under the initial pointer and report the smaller video's actual size.
    NSString *html = @"<!doctype html><title>DPlayer controls</title>"
                      "<style>.dplayer{position:fixed;left:calc(50% - 160px);top:calc(50% - 90px);width:320px;height:180px}"
                      ".dplayer video,button,span,svg{display:block;width:100%;height:100%}"
                      ".dplayer:not(.dplayer-show-controller) .dplayer-setting-icon{display:none}"
                      "button{position:absolute;inset:0;padding:0}</style>"
                      "<video playsinline width='640' height='360'></video>"
                      "<div class='dplayer'><video playsinline class='dplayer-video-current'></video>"
                      "<div class='dplayer-controller'><div class='dplayer-full'>"
                      "<button class='dplayer-icon dplayer-full-icon'><span class='dplayer-icon-content'><svg></svg></span></button>"
                      "</div><button class='dplayer-setting-icon' onclick='this.remove();report()'>Settings control</button></div></div>"
                      "<script>const video=document.querySelector('.dplayer-video-current'),btn=document.querySelector('.dplayer-full-icon');"
                      "let leaked=false;"
                      "function report(){const r=video.getBoundingClientRect();"
                      " const full=r.width===innerWidth && r.height===innerHeight;"
                      " const inline=r.width===320 && r.height===180;"
                      " const ready=document.querySelector('.dplayer-setting-icon');"
                      " btn.setAttribute('aria-label',leaked?'Site clicked':ready?'DPlayer ready':full?'DPlayer expanded':inline?'DPlayer inline':'Unexpected size')}"
                      "btn.onclick=()=>{leaked=true;report()};new ResizeObserver(report).observe(video);report();</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCUIElement *settings = app.buttons[@"Settings control"];
    XCTAssertTrue([app.buttons[@"DPlayer ready"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue([settings waitForExistenceWithTimeout:2]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"DPlayer inline"] waitForExistenceWithTimeout:3]);
    for (int attempt = 0; attempt < 2; attempt++) {
        [self press:XCUIRemoteButtonSelect];
        XCTAssertTrue([app.buttons[@"DPlayer expanded"] waitForExistenceWithTimeout:3]);
        [self press:XCUIRemoteButtonMenu];
        XCTAssertTrue([app.buttons[@"DPlayer inline"] waitForExistenceWithTimeout:3]);
        XCTAssertFalse(app.buttons[@"TVBar.address"].exists);
    }
}

- (void)testRemoteClickPreservesHitChildAndPosition {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [self launchWithHTML:
        @"<!doctype html><button>Ready</button><div role='button' tabindex='0'>"
         "<canvas style='position:fixed;inset:20%;width:60%;height:60%'></canvas></div>"
         "<script>const canvas=document.querySelector('canvas'),events=[];"
         "for (const type of ['pointerdown','mousedown','pointerup','mouseup','click']) {"
            "canvas.addEventListener(type,e=>{"
                "const r=canvas.getBoundingClientRect();"
                "if (Math.abs(e.clientX-innerWidth/2)<innerWidth/10 && Math.abs(e.clientY-innerHeight/2)<innerHeight/10 && "
                    "Math.abs(e.offsetX-e.clientX+r.left)<2 && Math.abs(e.offsetY-e.clientY+r.top)<2)"
                    "events.push(type+e.buttons);"
            "});"
         "}"
         "canvas.parentElement.onclick=()=>document.querySelector('button').textContent=events.join(' ');</script>"];
    XCTAssertTrue([app.buttons[@"Ready"] waitForExistenceWithTimeout:8]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"pointerdown1 mousedown1 pointerup0 mouseup0 click0"] waitForExistenceWithTimeout:3]);
}

- (void)testRemoteClickInScaledFrame {
    self.continueAfterFailure = NO;
    NSString *html =
        @"<!doctype html><button>Ready</button>"
         "<script>let clicks=0;onmessage=e=>{document.querySelector('button').textContent=e.data+' '+(++clicks)}</script>"
         "<iframe style='position:fixed;left:25%;top:25%;width:100%;height:100%;border:8px solid;"
         "transform:scale(.5);transform-origin:0 0' srcdoc=\"<!doctype html>"
         "<button style='position:fixed;inset:0'>Inside</button>"
         "<script>onclick=e=>parent.postMessage(e.view===window &amp;&amp; e.target.tagName==='BUTTON' &amp;&amp; "
         "Math.abs(e.clientX-innerWidth/2)&lt;innerWidth/6 &amp;&amp; Math.abs(e.clientY-innerHeight/2)&lt;innerHeight/6"
         "?'Hit':'Miss','*')</script>\"></iframe>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Ready"] waitForExistenceWithTimeout:8]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Hit 1"] waitForExistenceWithTimeout:3]);
}

- (void)testRemoteClickActivatesLabelOnceAndRespectsDisabledButton {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [self launchWithHTML:
        @"<!doctype html><button id='report'>Ready</button>"
         "<input type='checkbox' id='agree'>"
         "<label for='agree'><span style='position:fixed;inset:20%'></span></label>"
         "<button disabled hidden style='position:fixed;inset:20%'><span style='position:fixed;inset:20%'></span></button>"
         "<script>const report=document.querySelector('#report'),disabled=document.querySelector(':disabled');"
         "document.querySelector('input').onchange=e=>{report.textContent=e.target.checked?'Checked':'Unchecked';disabled.hidden=false};"
         "disabled.onclick=()=>report.textContent='Disabled activated';</script>"];
    XCTAssertTrue([app.buttons[@"Ready"] waitForExistenceWithTimeout:8]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Checked"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue(app.buttons[@"Checked"].exists);
}

- (void)testLoginOverlayReceivesRemoteClickOverVideo {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [self launchWithHTML:
        @"<!doctype html><video playsinline style='position:fixed;inset:0;width:100%;height:100%'></video>"
         "<div class='bili-mini-mask' style='position:fixed;inset:0'><button>Ready</button></div>"
         "<div style='position:fixed;inset:20%' onclick=\"document.querySelector('button').textContent='Overlay clicked'\"></div>"
         extraArguments:@[@"-EnableFullscreenVideoPlayback", @"YES"]];
    XCTAssertTrue([app.buttons[@"Ready"] waitForExistenceWithTimeout:8]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Overlay clicked"] waitForExistenceWithTimeout:3]);
}

- (void)testVideoJSProgressPaddingSendsPointerToSeekBar {
    // The initial pointer falls inside the padding, below the thin seek bar.
    NSString *html = @"<!doctype html><div class='video-js'>"
                      "<div class='vjs-progress-control' style='position:fixed;inset:35% 0'>"
                      "<div class='vjs-progress-holder' role='slider' tabindex='0' style='height:4px'></div></div></div>"
                      "<button>Before seek</button>"
                      "<script>document.querySelector('.vjs-progress-holder').onmousedown=e=>{"
                      " if(Math.abs(e.clientX-innerWidth/2)<innerWidth/10)document.querySelector('button').textContent='Seek received'"
                      "}</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Before seek"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Seek received"] waitForExistenceWithTimeout:3]);
}

- (void)testVideoJSUsesFullWindowAndPlayerControls {
    self.continueAfterFailure = NO;
    // Put the icon span under the initial pointer. The offline player's clock
    // only changes through its API, so no network or decoder timing is involved.
    NSString *html = @"<!doctype html><title>Video.js controls</title>"
                      "<style>.video-js{position:fixed;right:calc(50% - 16px);bottom:calc(50% - 16px);width:320px;height:180px}"
                      ".vjs-fullscreen{inset:0;width:100%;height:100%}video,span{display:block;width:100%;height:100%}"
                      "button{position:absolute;right:0;bottom:0;width:200px;height:90px;padding:0}</style>"
                      "<div id='movie' class='video-js'><video playsinline class='vjs-tech'></video>"
                      "<div class='vjs-control-bar'><button class='vjs-fullscreen-control vjs-control vjs-button'>"
                      "<span class='vjs-icon-placeholder'></span></button></div></div>"
                      "<script>const root=document.getElementById('movie'),video=root.querySelector('video'),icon=root.querySelector('span');"
                      "let full=false,active=false,paused=true,muted=false,time=12,leaked=false;"
                      "const listeners=new Map();"
                      "Object.defineProperties(video,{currentTime:{get:()=>time},paused:{get:()=>paused},muted:{get:()=>muted}});"
                      "function report(){"
                      " const locked=document.body.classList.contains('vjs-full-window'),overflow=document.documentElement.style.overflow;"
                      " const mode=player.isFullWindow&&locked&&overflow==='hidden'&&full&&active&&video.clientWidth===innerWidth&&video.clientHeight===innerHeight?'Window':"
                      " !player.isFullWindow&&!locked&&!overflow&&!full&&video.clientWidth===320&&video.clientHeight===180?'Inline':'Incomplete';"
                      " icon.textContent=leaked?'Browser fullscreen':[mode,time,paused?'paused':'playing',muted?'muted':'audible'].join(' ')}"
                      "const player=root.player={el:()=>root,isDisposed:()=>false,isFullWindow:false,"
                      " on(name,fn){listeners.set(name,fn)},off(name,fn){if(listeners.get(name)===fn)listeners.delete(name)},"
                      " enterFullWindow(){this.isFullWindow=true;document.documentElement.style.overflow='hidden';document.body.classList.add('vjs-full-window');report()},"
                      " exitFullWindow(){if(!this.isFullWindow)leaked=true;this.isFullWindow=false;delete root.player;"
                      " document.body.classList.remove('vjs-full-window');listeners.get('exitFullWindow')?.();setTimeout(report,0)},"
                      " isFullscreen(on){if(on!==undefined){full=on;this.trigger('fullscreenchange')}return full},"
                      " trigger(event){if(event==='fullscreenchange')root.classList.toggle('vjs-fullscreen',full);report()},"
                      " userActive(on){if(on!==undefined){active=on;report()}return active},reportUserActivity(){},"
                      " paused:()=>paused,play(){paused=false;report();return Promise.resolve()},pause(){paused=true;this.exitFullWindow()},"
                      " currentTime(t){if(t!==undefined){time=t;report()}return time},"
                      " muted(on){if(on!==undefined){muted=on;report()}return muted}};"
                      "window.videojs={getPlayer:id=>id===root.id?player:null};"
                      "const reject=()=>{leaked=true;report()};icon.parentElement.onclick=player.requestFullscreen=reject;"
                      "for(const el of [root,video])el.requestFullscreen=el.webkitRequestFullscreen=el.webkitEnterFullscreen=reject;"
                      "report()</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Inline 12 paused audible"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Window 12 paused audible"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonSelect];
    [self press:XCUIRemoteButtonRight];
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue([app.buttons[@"Window 22 playing muted"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"Inline 22 playing muted"] waitForExistenceWithTimeout:3]);
    XCTAssertFalse(app.buttons[@"TVBar.address"].exists);
    // The site now exposes the player only via getPlayer(). It exits on pause
    // without removing the video or restoring overflow. Up must re-enter.
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Window 22 playing muted"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Inline 22 paused muted"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonUp];
    XCTAssertTrue([app.buttons[@"Window 22 paused muted"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"Inline 22 paused muted"] waitForExistenceWithTimeout:3]);
}

- (void)testVideoJS10ShadowControlsUseTheirOwnSlottedMedia {
    self.continueAfterFailure = NO;
    // The default v10 HTML skin contains a media-container in its shadow
    // tree. The video and its remote-friendly media methods live outside it.
    NSString *html = @"<!doctype html><style>video{width:50vw;height:35vh}"
                      "video-skin{display:block;position:fixed;right:calc(50% - 16px);bottom:calc(50% - 16px);"
                      "width:320px;height:180px}native-hls-video{display:contents}</style>"
                      "<video playsinline></video><video-player><video-skin><native-hls-video></native-hls-video>"
                      "</video-skin></video-player><script>"
                      "const player=document.querySelector('video-player'),skin=player.firstElementChild,media=skin.firstElementChild;"
                      "const shadow=skin.attachShadow({mode:'open'});"
                      "shadow.innerHTML='<media-container class=\"media-skin media-container video-skin\" data-preset=\"video\">"
                      "<slot></slot><media-fullscreen-button role=\"button\" style=\"position:absolute;bottom:0;right:0;width:205px;height:90px\">"
                      "<span style=\"display:block;width:100%;height:100%\"></span></media-fullscreen-button></media-container>';"
                      "const icon=shadow.querySelector('span');let shown=false,leak=false;"
                      "Object.assign(media,{paused:true,currentTime:7,duration:60,seekable:{length:0},muted:false,"
                      "play(){this.paused=false;return Promise.resolve()},pause(){this.paused=true}});"
                      "player.store={target:{media,container:shadow.firstChild},toggleControls(on){shown=on}};"
                      "icon.onclick=()=>leak=true;"
                      "function report(){const full=skin.clientWidth===innerWidth&&skin.clientHeight===innerHeight&&shown;"
                      " const restored=skin.clientWidth===320&&skin.clientHeight===180&&!document.documentElement.style.overflow;"
                      " const text=leak?'Leaked':[full?'Full':restored?'Small':'Other',media.currentTime,"
                      " media.paused?'paused':'playing',media.muted?'muted':'audible'].join(' ');"
                      " if(icon.textContent!==text)icon.textContent=text}"
                      "setInterval(report,80);report()</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Small 7 paused audible"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Full 7 paused audible"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonSelect];
    [self press:XCUIRemoteButtonRight];
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue([app.buttons[@"Full 17 playing muted"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"Small 17 playing muted"] waitForExistenceWithTimeout:3]);
}

- (void)testVideoJS10SeekDoesNotTogglePlaybackOrEnterVideoMode {
    self.continueAfterFailure = NO;
    NSString *html = @"<!doctype html><div class='media-skin media-container video-skin' data-preset='video'>"
                      "<video playsinline></video><div class='media-time-slider' style='position:fixed;inset:40% 10%'>"
                      "<div class='media-time-slider-chapters' style='height:100%'></div></div></div>"
                      "<button>Before seek</button><script>"
                      "const label=document.querySelector('button'),v=document.querySelector('video');"
                      "Object.defineProperties(v,{duration:{value:120},currentTime:{set(t){"
                      " if(Math.abs(t-60)<5)label.textContent='Halfway'}}});"
                      "document.querySelector('.media-skin').onclick=()=>label.textContent='Unwanted click';</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Before seek"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Halfway"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"TVBar.address"] waitForExistenceWithTimeout:3]);
}

- (void)testVideoJS10NativeHLSReleasesOnlyThePreviousEpisode {
    self.continueAfterFailure = NO;
    // Keep the test offline. The host releases each source synchronously
    // before WebKit starts loading, with a stale currentSrc like tvOS.
    NSString *html = @"<!doctype html><video-player><media-container><hls-video></hls-video>"
                      "<media-play-button role='button' style='position:fixed;inset:30%'>Play episode</media-play-button>"
                      "</media-container></video-player><script>"
                      "for(const k of ['MediaSource','ManagedMediaSource','WebKitMediaSource'])"
                      " Object.defineProperty(window,k,{value:undefined});"
                      "const p=document.querySelector('video-player'),h=p.querySelector('hls-video'),btn=p.querySelector('media-play-button');"
                      "const v=document.createElement('video');v.preload='none';h.attachShadow({mode:'open'}).appendChild(v);"
                      "p.store={target:{media:h,container:p.firstElementChild},toggleControls(){}};"
                      "let episode=7,previous='';const url=()=>'https://media.invalid/'+episode+'.m3u8';"
                      "Object.defineProperty(v,'currentSrc',{get:()=>previous});"
                      "function update(){h.source={src:url()};h.dispatchEvent(new Event('sourcechange'))}"
                      "h.paused=true;h.pause=()=>{};update();"
                      "h.play=async()=>{update();const kept=v.getAttribute('src')===url();previous=url();episode++;update();"
                      " btn.textContent=kept&&!v.hasAttribute('src')?'Released '+(episode-1):'Stale source'};"
                      "btn.onclick=()=>btn.textContent='Extra toggle';</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Play episode"] waitForExistenceWithTimeout:10]);
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Released 7"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Released 8"] waitForExistenceWithTimeout:3]);
}

- (void)testVideoFullScreenAndNativeFallback {
    self.continueAfterFailure = NO;
    // Report the actual video rectangle through WebKit accessibility. Simulate
    // an unavailable native player so this exercises the in-page fallback too.
    NSString *html = @"<!doctype html><title>Offline video</title>"
                      "<style>body{background:#eee}.player{position:relative;width:320px;height:180px}"
                      "video{width:100%;height:100%;background:#085765}"
                      "button{position:absolute;top:16px;left:16px;z-index:2147483647}</style>"
                      "<div class='player'><video playsinline></video><button></button></div>"
                      "<script>const video=document.querySelector('video'), label=document.querySelector('button');"
                      "let denied=false;"
                      "function report(){"
                      " const r=video.getBoundingClientRect();"
                      " const full=Math.abs(r.width-innerWidth)<2 && Math.abs(r.height-innerHeight)<2;"
                      " const inline=r.width===320 && r.height===180;"
                      " label.textContent=(full?'Expanded':inline?'Inline':'Other')+(denied?' after rejection':'');"
                      "}"
                      "video.requestFullscreen=()=>{denied=true;report();return Promise.reject(new Error('Unavailable'))};"
                      "video.webkitRequestFullscreen=video.webkitEnterFullscreen=()=>{denied=true;report();throw Error('Unavailable')};"
                      "new ResizeObserver(report).observe(video);report();</script>";
    XCUIApplication *app = [self launchWithHTML:html];
    XCTAssertTrue([app.buttons[@"Inline"] waitForExistenceWithTimeout:15]);
    XCTAssertTrue(app.buttons[@"TVBar.address"].hasFocus);
    for (int i = 0; i < 3; i++) [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.more"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCUIElement *full = [app.cells containingType:XCUIElementTypeStaticText identifier:@"Full screen"].firstMatch;
    for (int i = 0; i < 12 && !(full.exists && full.hasFocus); i++) [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(full.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Expanded"] waitForExistenceWithTimeout:4]);
    XCTAssertFalse(app.buttons[@"TVBar.address"].exists);
    [self capture:@"videoExpanded"];

    [self press:XCUIRemoteButtonUp];
    XCTAssertTrue([app.buttons[@"Inline"] waitForExistenceWithTimeout:3]);
    [self press:XCUIRemoteButtonUp];
    XCTAssertTrue([app.buttons[@"Expanded after rejection"] waitForExistenceWithTimeout:4]);
    [self capture:@"videoFallback"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertEqual(app.state, XCUIApplicationStateRunningForeground);
    XCTAssertTrue([app.buttons[@"Inline after rejection"] waitForExistenceWithTimeout:3]);
    XCTAssertFalse(app.buttons[@"TVBar.address"].exists);
    [self capture:@"videoRestored"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue([app.buttons[@"TVBar.address"] waitForExistenceWithTimeout:3]);
}

@end
