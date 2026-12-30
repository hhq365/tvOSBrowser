#import "BrowserTabCoordinator.h"

#import "BrowserNavigationService.h"
#import "BrowserPreferencesStore.h"
#import "BrowserSessionStore.h"
#import "BrowserTabViewModel.h"
#import "BrowserViewModel.h"
#import "BrowserWebView.h"
#import "BrowserYouTubePlayer.h"

static CGFloat const kThumbnailStagingOffset = 4096.0;

@interface BrowserTabCoordinator ()

@property (nonatomic, weak) id<BrowserTabCoordinatorHost> host;
@property (nonatomic) BrowserViewModel *viewModel;
@property (nonatomic) BrowserPreferencesStore *preferencesStore;
@property (nonatomic) BrowserNavigationService *navigationService;
@property (nonatomic) BrowserSessionStore *sessionStore;
@property (nonatomic, weak) UIView *browserContainerView;
@property (nonatomic, weak) UIView *rootView;
@property (nonatomic, weak) UIImageView *cursorView;
@property (nonatomic, weak) UIPanGestureRecognizer *manualScrollPanRecognizer;
@property (nonatomic, weak) id webViewDelegate;
@property (nonatomic) BOOL scrollViewAllowBounces;
@property (nonatomic) NSMutableDictionary<NSString *, BrowserWebView *> *webViewsByTabIdentifier;
@property (nonatomic) NSMapTable<BrowserWebView *, NSObject *> *gridChecks;
@property (nonatomic) UIView *thumbnailStagingView;
@property (nonatomic, readwrite, nullable) BrowserWebView *activeWebView;

@end

@implementation BrowserTabCoordinator

- (instancetype)initWithHost:(id<BrowserTabCoordinatorHost>)host
                   viewModel:(BrowserViewModel *)viewModel
            preferencesStore:(BrowserPreferencesStore *)preferencesStore
           navigationService:(BrowserNavigationService *)navigationService
                sessionStore:(BrowserSessionStore *)sessionStore
          browserContainerView:(UIView *)browserContainerView
                    rootView:(UIView *)rootView
                  cursorView:(UIImageView *)cursorView
     manualScrollPanRecognizer:(UIPanGestureRecognizer *)manualScrollPanRecognizer
             webViewDelegate:(id)webViewDelegate
         scrollViewAllowBounces:(BOOL)scrollViewAllowBounces {
    self = [super init];
    if (self) {
        _host = host;
        _viewModel = viewModel;
        _preferencesStore = preferencesStore;
        _navigationService = navigationService;
        _sessionStore = sessionStore;
        _browserContainerView = browserContainerView;
        _rootView = rootView;
        _cursorView = cursorView;
        _manualScrollPanRecognizer = manualScrollPanRecognizer;
        _webViewDelegate = webViewDelegate;
        _scrollViewAllowBounces = scrollViewAllowBounces;
        _webViewsByTabIdentifier = [NSMutableDictionary dictionary];
        _gridChecks = [NSMapTable weakToStrongObjectsMapTable];
        [_preferencesStore ensureUserAgentConsistency];
        [self ensureThumbnailStagingView];
    }
    return self;
}

- (BrowserTabViewModel *)activeTab {
    return [self.viewModel activeTab];
}

- (NSString *)requestURL {
    return self.activeTab.requestURL;
}

- (void)setRequestURL:(NSString *)requestURL {
    self.activeTab.requestURL = requestURL ?: @"";
}

- (NSString *)previousURL {
    return self.activeTab.previousURL;
}

- (void)setPreviousURL:(NSString *)previousURL {
    self.activeTab.previousURL = previousURL ?: @"";
}

- (CGSize)thumbnailViewportSize {
    CGFloat width = CGRectGetWidth(self.rootView.bounds);
    CGFloat height = CGRectGetHeight(self.rootView.bounds);
    return CGSizeMake(MAX(width, 1.0), MAX(height, 1.0));
}

- (void)ensureThumbnailStagingView {
    if (self.thumbnailStagingView != nil || self.rootView == nil) {
        return;
    }

    CGSize viewportSize = [self thumbnailViewportSize];
    UIView *stagingView = [[UIView alloc] initWithFrame:CGRectMake(kThumbnailStagingOffset,
                                                                   0.0,
                                                                   viewportSize.width,
                                                                   viewportSize.height)];
    stagingView.backgroundColor = UIColor.clearColor;
    stagingView.userInteractionEnabled = NO;
    stagingView.clipsToBounds = YES;
    [self.rootView addSubview:stagingView];
    self.thumbnailStagingView = stagingView;
}

- (void)updateThumbnailStagingViewFrame {
    [self ensureThumbnailStagingView];
    if (self.thumbnailStagingView == nil) {
        return;
    }

    CGSize viewportSize = [self thumbnailViewportSize];
    self.thumbnailStagingView.frame = CGRectMake(kThumbnailStagingOffset,
                                                 0.0,
                                                 viewportSize.width,
                                                 viewportSize.height);
}

- (void)prepareWebViewLayoutForSnapshot:(BrowserWebView *)webView {
    if (webView == nil) {
        return;
    }

    if (webView.superview == self.thumbnailStagingView) {
        webView.frame = self.thumbnailStagingView.bounds;
    }
    [webView setNeedsLayout];
    [webView layoutIfNeeded];

    UIScrollView *scrollView = webView.scrollView;
    [scrollView setNeedsLayout];
    [scrollView layoutIfNeeded];
    [self.rootView setNeedsLayout];
    [self.rootView layoutIfNeeded];
}

- (void)parkWebViewForThumbnailing:(BrowserWebView *)webView {
    if (webView == nil) {
        return;
    }

    webView.scrollHistory.cursorView = nil;
    if (webView.superview == self.browserContainerView) [webView pauseAllMediaPlayback];
    [self updateThumbnailStagingViewFrame];
    webView.userInteractionEnabled = NO;
    UIScrollView *scrollView = webView.scrollView;
    scrollView.scrollEnabled = NO;
    scrollView.bounces = self.scrollViewAllowBounces;
    if (webView.superview != self.thumbnailStagingView) {
        [webView removeFromSuperview];
        [self.thumbnailStagingView addSubview:webView];
    }
    webView.frame = self.thumbnailStagingView.bounds;
}

- (BOOL)isWebViewStaged:(BrowserWebView *)webView {
    return webView != nil && webView.superview == self.thumbnailStagingView;
}

- (BrowserWebView *)createConfiguredWebViewForTab:(BrowserTabViewModel *)tab {
    BrowserWebView *webView = [[BrowserWebView alloc] initWithUserAgent:self.preferencesStore.userAgent
                                            allowsInlineMediaPlayback:YES];
    webView.youTubeResume = tab.youTubeResume;
    webView.translatesAutoresizingMaskIntoConstraints = NO;
    webView.clipsToBounds = NO;
    webView.delegate = self.webViewDelegate;
    webView.layoutMargins = UIEdgeInsetsZero;
    webView.opaque = NO;
    webView.backgroundColor = UIColor.blackColor;

    UIScrollView *scrollView = webView.scrollView;
    scrollView.layoutMargins = UIEdgeInsetsZero;
    scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    scrollView.contentOffset = CGPointZero;
    scrollView.contentInset = UIEdgeInsetsZero;
    scrollView.clipsToBounds = NO;
    scrollView.backgroundColor = UIColor.blackColor;
    scrollView.bounces = self.scrollViewAllowBounces;
    [scrollView.panGestureRecognizer addTarget:self action:@selector(handleWebViewPanGesture:)];
    scrollView.scrollEnabled = NO;

    BOOL shouldScalePagesToFit = self.preferencesStore.scalePagesToFit;
    webView.scalesPageToFit = shouldScalePagesToFit;
    webView.contentMode = shouldScalePagesToFit ? UIViewContentModeScaleAspectFit : UIViewContentModeScaleToFill;
    webView.userInteractionEnabled = NO;
    return webView;
}

- (void)refreshActiveTabUI {
    [self.host browserTabCoordinatorRefreshControls];
    if (self.activeWebView.request != nil) {
        [self.host browserTabCoordinatorUpdateTextFontSize];
    }
}

- (BOOL)restoreBrowserSession {
    return [self.sessionStore restoreSessionIntoViewModel:self.viewModel];
}

- (void)restoreInitialStateOrCreateFirstTab {
    if (![self restoreBrowserSession]) {
        [self createNewTabLoadingHomePage:NO];
        return;
    }
    [self initWebView];
}

- (void)webViewDidAppear {
    NSURLRequest *savedReopenRequest = [self.sessionStore consumeSavedURLToReopenRequestWithNavigationService:self.navigationService];
    if (savedReopenRequest != nil) {
        [self.activeWebView loadRequest:savedReopenRequest];
    } else if (self.activeWebView.request == nil) {
        [self loadStoredContentForTab:self.activeTab webView:self.activeWebView fallbackToHomePage:YES];
    }
}

- (void)loadHomePage {
    NSURLRequest *homePageRequest = [self.navigationService homePageRequest];
    if (homePageRequest != nil) {
        [self.activeWebView loadRequest:homePageRequest];
    }
}

- (void)initWebView {

    BrowserTabViewModel *tab = [self.viewModel ensureActiveTab];
    if (tab == nil) {
        return;
    }

    BrowserWebView *webView = self.webViewsByTabIdentifier[tab.identifier];
    if (webView == nil) {
        webView = [self createConfiguredWebViewForTab:tab];
        self.webViewsByTabIdentifier[tab.identifier] = webView;
    }
    self.activeWebView = webView;
    [self attachActiveWebView];
}

- (void)attachActiveWebView {
    BrowserTabViewModel *tab = self.activeTab;
    if (tab == nil) {
        return;
    }

    BrowserWebView *activeWebView = self.webViewsByTabIdentifier[tab.identifier];
    if (activeWebView == nil) {
        return;
    }

    [self updateThumbnailStagingViewFrame];
    for (BrowserTabViewModel *candidate in self.viewModel.tabs) {
        BrowserWebView *candidateWebView = self.webViewsByTabIdentifier[candidate.identifier];
        if (candidateWebView == nil || candidateWebView == activeWebView) {
            continue;
        }
        [self parkWebViewForThumbnailing:candidateWebView];
    }

    self.activeWebView = activeWebView;
    [self.gridChecks removeObjectForKey:activeWebView];
    self.activeWebView.scrollHistory.cursorView = self.cursorView;
    [self.activeWebView removeFromSuperview];
    [self.browserContainerView addSubview:self.activeWebView];
    self.activeWebView.frame = self.browserContainerView.bounds;

    UIScrollView *scrollView = self.activeWebView.scrollView;
    [scrollView setNeedsLayout];
    [scrollView layoutIfNeeded];
    [self.rootView setNeedsLayout];
    [self.rootView layoutIfNeeded];
    scrollView.bounces = self.scrollViewAllowBounces;

    BOOL shouldAllowWebInteraction = ![self.host browserTabCoordinatorIsCursorModeEnabled] &&
        ![self.host browserTabCoordinatorIsTabOverviewVisible];
    scrollView.scrollEnabled = shouldAllowWebInteraction;
    self.activeWebView.userInteractionEnabled = shouldAllowWebInteraction;
    self.manualScrollPanRecognizer.enabled = shouldAllowWebInteraction;

    [self trimInactiveYouTubeGridsKeepingRecent:YES];
    [self refreshActiveTabUI];
}

- (void)updateStoredScrollOffsetForTab:(BrowserTabViewModel *)tab {
    // A newly recreated web view starts at zero until its document has loaded.
    if (tab == nil || tab.needsScrollRestore) {
        return;
    }

    BrowserWebView *webView = self.webViewsByTabIdentifier[tab.identifier];
    if (webView == nil || webView.scrollHistory.coveringGridRecovery) {
        return;
    }

    tab.savedScrollOffset = webView.scrollHistory.sessionOffset;
    tab.hasSavedScrollOffset = YES;
}

- (void)updateContentFiltering {
    for (BrowserWebView *webView in self.webViewsByTabIdentifier.allValues) [webView updateContentFiltering];
}

- (void)updateYouTubeColumns {
    for (BrowserWebView *webView in self.webViewsByTabIdentifier.allValues) {
        [webView updateYouTubeColumns];
    }
}

- (void)persistSession {
    for (BrowserTabViewModel *tab in self.viewModel.tabs) {
        BrowserWebView *webView = self.webViewsByTabIdentifier[tab.identifier];
        if (webView) tab.youTubeResume = webView.youTubeResume;
        [self updateStoredScrollOffsetForTab:tab];
    }
    [self.sessionStore saveSessionForViewModel:self.viewModel];
}

- (void)discardWebView:(BrowserWebView *)webView forTab:(BrowserTabViewModel *)tab {
    NSString *url = webView.request.URL.absoluteString;
    if (url.length) tab.URLString = url;
    tab.youTubeResume = webView.youTubeResume;
    [self updateStoredScrollOffsetForTab:tab];
    tab.needsScrollRestore = tab.hasSavedScrollOffset;
    [self.gridChecks removeObjectForKey:webView];
    webView.delegate = nil;
    [webView stopLoading];
    [webView removeFromSuperview];
    [self.webViewsByTabIdentifier removeObjectForKey:tab.identifier];
}

- (void)releaseInactiveTabResources {
    // Retain the session records and the foreground page. Inactive pages are
    // already paused and can be rebuilt through the normal tab restore path.
    for (BrowserTabViewModel *tab in self.viewModel.tabs) {
        tab.snapshotImage = nil;
        BrowserWebView *webView = self.webViewsByTabIdentifier[tab.identifier];
        if (!webView || webView == self.activeWebView) continue;

        [self discardWebView:webView forTab:tab];
    }
    [self persistSession];
}

- (BOOL)canDiscardGrid:(BrowserWebView *)page {
    // Session restoration can rebuild a single committed GET and its offset,
    // but cannot reproduce navigation history, custom zoom or player state.
    return page != self.activeWebView && [self isWebViewStaged:page] &&
        !page.isLoading && page.canReloadYouTubeGrid && [page.pageURL isEqual:page.request.URL] &&
        !page.canGoBack && !page.canGoForward && !page.youTubePlayer && page.zoomPercent == 100 &&
        !page.waitingForListRecovery && !page.scrollHistory.showingListSnapshot;
}

- (void)trimInactiveYouTubeGrids {
    [self trimInactiveYouTubeGridsKeepingRecent:NO];
}

- (void)shrinkSnapshotForTab:(BrowserTabViewModel *)tab {
    // Keep the tab recognizable without retaining a full-screen bitmap
    // for every discarded grid or loading a new document just to preview it.
    UIImage *image = tab.snapshotImage;
    if (image.size.width <= 640 || image.size.height <= 0) return;
    CGSize size = CGSizeMake(640, MAX(1, round(640 * image.size.height / image.size.width)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    tab.snapshotImage = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:(CGRect){CGPointZero, size}];
    }];
}

- (void)trimInactiveYouTubeGridsKeepingRecent:(BOOL)keepRecent {
    // Parking appends the outgoing tab to the staging view. Reordering tabs
    // in the toolbar does not change this order. Don't wake discarded pages.
    for (BrowserWebView *page in self.thumbnailStagingView.subviews.reverseObjectEnumerator) {
        if (![self canDiscardGrid:page]) continue;
        if (keepRecent) {
            keepRecent = NO;
            continue;
        }
        if ([self.gridChecks objectForKey:page]) continue;
        NSObject *check = [NSObject new];
        [self.gridChecks setObject:check forKey:page];
        NSURL *url = page.pageURL;
        __weak BrowserWebView *source = page;
        __weak typeof(self) weakSelf = self;
        // Keep drafts, playback, dialogs and in-page filters. Only a boolean
        // leaves the document. A failed or delayed check never blocks a switch.
        [page evaluateJavaScript:
            @"(()=>{if(document.readyState!=='complete'||!document.querySelector('ytd-browse:not([hidden]) ytd-rich-grid-renderer'))return false;"
             "for(const d of document.querySelectorAll('dialog[open],[role=dialog]'))if(d.getClientRects().length)return false;"
             "for(const v of document.querySelectorAll('video,audio'))if(!v.ended&&(!v.paused||v.currentTime>0))return false;"
             "for(const el of document.querySelectorAll('input:not([type=hidden],[type=submit],[type=button]),textarea,select,[contenteditable]')){"
                "if(el.isContentEditable&&el.textContent.trim())return false;"
                "if(el.matches('select')&&el.selectedIndex>0)return false;"
                "if(el.matches('input,textarea')&&(['checkbox','radio'].includes(el.type)?el.checked!==el.defaultChecked:el.value))return false;"
             "}"
             "const chips=document.querySelectorAll('ytd-feed-filter-chip-bar-renderer yt-chip-cloud-chip-renderer');"
             "return ![...chips].slice(1).some(c=>c.hasAttribute('selected')||c.querySelector('[aria-selected=true]'))})()"
            completion:^(id safe) {
                BrowserTabCoordinator *owner = weakSelf;
                BrowserWebView *view = source;
                if (!view || [owner.gridChecks objectForKey:view] != check) return;
                [owner.gridChecks removeObjectForKey:view];
                if (![safe isEqual:@YES] || ![url isEqual:view.pageURL] || ![owner canDiscardGrid:view]) return;
                BrowserTabViewModel *tab = [owner tabForWebView:view];
                if (!tab) return;
                [owner discardWebView:view forTab:tab];
                [owner shrinkSnapshotForTab:tab];
                [owner.sessionStore saveSessionForViewModel:owner.viewModel];
            }];
    }
}

- (void)loadStoredContentForTab:(BrowserTabViewModel *)tab
                        webView:(BrowserWebView *)webView
             fallbackToHomePage:(BOOL)fallbackToHomePage {
    if (webView == nil) {
        return;
    }

    NSString *URLString = tab.URLString.length > 0 ? tab.URLString : tab.requestURL;
    if (URLString.length == 0) {
        if (fallbackToHomePage) {
            NSURLRequest *homePageRequest = [self.navigationService homePageRequest];
            if (homePageRequest != nil) {
                [webView loadRequest:homePageRequest];
            }
        }
        return;
    }

    NSURLRequest *request = [self.navigationService requestForURLString:URLString];
    if (request != nil) {
        [webView loadRequest:request];
    } else if (fallbackToHomePage) {
        NSURLRequest *homePageRequest = [self.navigationService homePageRequest];
        if (homePageRequest != nil) {
            [webView loadRequest:homePageRequest];
        }
    }
}

- (void)captureSnapshotForTab:(BrowserTabViewModel *)tab {
    if (tab == nil) {
        return;
    }

    // The recovery frame is already a snapshot.
    BrowserWebView *webView = self.webViewsByTabIdentifier[tab.identifier];
    if (webView.scrollHistory.coveringGridRecovery) return;
    if (!tab.needsScrollRestore) {
        [self updateStoredScrollOffsetForTab:tab];
    }

    if (webView == nil || CGRectIsEmpty(webView.bounds)) {
        return;
    }

    [self prepareWebViewLayoutForSnapshot:webView];
    // Keep previews at most 1080p even on a 4K display.
    UIGraphicsBeginImageContextWithOptions(webView.bounds.size, YES, 1.0);
    [webView drawViewHierarchyInRect:webView.bounds afterScreenUpdates:NO];
    UIImage *snapshotImage = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();

    if (snapshotImage != nil) {
        tab.snapshotImage = snapshotImage;
    }
}

- (void)captureSnapshotForCurrentTab {
    [self captureSnapshotForTab:self.activeTab];
}

- (void)preparePreviewForTab:(BrowserTabViewModel *)tab {
    if (tab == self.activeTab || tab.snapshotImage) return;
    BrowserWebView *webView = self.webViewsByTabIdentifier[tab.identifier];
    if (!webView) {
        // A memory warning may also have removed the cached thumbnail.
        // Moving focus over the tab must not restart a long grid restoration.
        if (tab.needsScrollRestore && BrowserYouTubeIsGridURL([NSURL URLWithString:tab.URLString])) return;
        webView = [self createConfiguredWebViewForTab:tab];
        self.webViewsByTabIdentifier[tab.identifier] = webView;
    }
    [self parkWebViewForThumbnailing:webView];
    if (webView.request == nil) {
        [self loadStoredContentForTab:tab webView:webView fallbackToHomePage:NO];
    } else if (!webView.isLoading) {
        [self captureSnapshotForTab:tab];
    }
}

- (void)prepareTabOverviewThumbnails {
    [self captureSnapshotForCurrentTab];
    for (BrowserTabViewModel *tab in self.viewModel.tabs) {
        // Don't reload every discarded page just to open the overview.
        if (self.webViewsByTabIdentifier[tab.identifier]) [self preparePreviewForTab:tab];
    }
}

- (void)createNewTabLoadingHomePage:(BOOL)loadHomePage {
    [self captureSnapshotForCurrentTab];
    [self.viewModel addTab];
    [self initWebView];
    [self.rootView bringSubviewToFront:self.cursorView];

    if (loadHomePage) {
        [self loadHomePage];
    }
    [self persistSession];
}

- (BOOL)createNewTabWithRequest:(NSURLRequest *)request {
    if (request == nil || request.URL == nil) {
        return NO;
    }

    [self captureSnapshotForTab:self.activeTab];
    [self.viewModel addTab];
    [self initWebView];
    [self.rootView bringSubviewToFront:self.cursorView];
    [self.activeWebView loadRequest:request];
    [self persistSession];
    return YES;
}

- (void)switchToTabAtIndex:(NSInteger)tabIndex {
    if (tabIndex < 0 || tabIndex >= self.viewModel.tabs.count) {
        return;
    }

    BrowserTabViewModel *currentTab = self.activeTab;
    [self captureSnapshotForTab:currentTab];

    [self.viewModel switchToTabAtIndex:tabIndex];
    [self initWebView];
    [self.rootView bringSubviewToFront:self.cursorView];
    if (self.activeWebView.request == nil) {
        [self loadStoredContentForTab:self.activeTab webView:self.activeWebView fallbackToHomePage:YES];
    }
    [self persistSession];
}

- (void)moveTabAtIndex:(NSInteger)from toIndex:(NSInteger)to {
    NSMutableArray *tabs = self.viewModel.tabs;
    if (from == to || (NSUInteger)from >= tabs.count || (NSUInteger)to >= tabs.count) return;
    BrowserTabViewModel *active = self.activeTab;
    BrowserTabViewModel *moved = tabs[from];
    [tabs removeObjectAtIndex:from];
    [tabs insertObject:moved atIndex:to];
    self.viewModel.activeTabIndex = [tabs indexOfObjectIdenticalTo:active];
    [self.host browserTabCoordinatorRefreshControls];
    [self persistSession];
}

- (void)closeTabAtIndex:(NSInteger)tabIndex {
    if (tabIndex < 0 || tabIndex >= self.viewModel.tabs.count) {
        return;
    }

    BOOL closingActiveTab = tabIndex == self.viewModel.activeTabIndex;
    BrowserTabViewModel *tab = self.viewModel.tabs[tabIndex];
    [self.webViewsByTabIdentifier[tab.identifier] pauseAllMediaPlayback];
    [self.webViewsByTabIdentifier[tab.identifier] removeFromSuperview];
    [self.webViewsByTabIdentifier removeObjectForKey:tab.identifier];
    [self.viewModel removeTabAtIndex:tabIndex];

    if (self.viewModel.tabs.count == 0) {
        [self createNewTabLoadingHomePage:YES];
        return;
    }

    if (closingActiveTab) {
        [self initWebView];
        if (self.activeWebView.request == nil) {
            [self loadStoredContentForTab:self.activeTab webView:self.activeWebView fallbackToHomePage:YES];
        }
    }

    [self refreshActiveTabUI];
    [self persistSession];
}

- (void)recreateActiveWebViewPreservingCurrentURL {
    BrowserTabViewModel *tab = self.activeTab;
    if (tab == nil) {
        return;
    }

    NSURL *url = self.activeWebView.request.URL;
    NSString *currentURL = url.absoluteString;
    NSDictionary *resume = self.activeWebView.youTubeResume;
    tab.youTubeResume = BrowserYouTubeResumeSeconds(resume, url) > 0 ? resume : nil;
    [self.webViewsByTabIdentifier[tab.identifier] pauseAllMediaPlayback];
    [self.webViewsByTabIdentifier[tab.identifier] removeFromSuperview];
    [self.webViewsByTabIdentifier removeObjectForKey:tab.identifier];
    tab.requestURL = currentURL ?: @"";
    tab.previousURL = @"";
    tab.URLString = currentURL ?: @"";
    [self initWebView];

    if (currentURL.length > 0) {
        NSURLRequest *request = [self.navigationService requestForURLString:currentURL];
        if (request != nil) {
            [self.activeWebView loadRequest:request];
        }
    } else {
        [self loadHomePage];
    }
    [self persistSession];
}

- (void)handleWebViewPanGesture:(UIPanGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer.state != UIGestureRecognizerStateEnded &&
        gestureRecognizer.state != UIGestureRecognizerStateCancelled &&
        gestureRecognizer.state != UIGestureRecognizerStateFailed) {
        return;
    }

    UIView *gestureView = gestureRecognizer.view;
    if (![gestureView isKindOfClass:[UIScrollView class]]) {
        return;
    }

    UIScrollView *scrollView = (UIScrollView *)gestureView;
    if (scrollView != self.activeWebView.scrollView) {
        return;
    }

    [self persistSession];
}

- (BOOL)isPrimaryDocumentRequest:(NSURLRequest *)request {
    NSURL *requestURL = request.URL;
    NSURL *mainDocumentURL = request.mainDocumentURL;
    if (requestURL == nil) {
        return NO;
    }
    if (mainDocumentURL == nil) {
        return YES;
    }
    return [requestURL isEqual:mainDocumentURL];
}

- (BrowserTabViewModel *)tabForWebView:(id)webView {
    for (BrowserTabViewModel *tab in self.viewModel.tabs) {
        if (self.webViewsByTabIdentifier[tab.identifier] == webView) {
            return tab;
        }
    }
    return nil;
}

- (void)prepareTabForRequest:(NSURLRequest *)request webView:(id)webView {
    BrowserTabViewModel *tab = [self tabForWebView:webView];
    if (tab == nil || ![self isPrimaryDocumentRequest:request]) {
        return;
    }
    NSString *requestURL = request.URL.absoluteString ?: @"";
    if (tab.URLString.length > 0 && ![tab.URLString isEqualToString:requestURL]) {
        tab.savedScrollOffset = CGPointZero;
        tab.hasSavedScrollOffset = NO;
        tab.needsScrollRestore = NO;
    }
    tab.requestURL = requestURL;
}

- (void)webViewDidStartLoad:(id)webView {
    BrowserTabViewModel *tab = [self tabForWebView:webView];
    if (tab == nil) {
        return;
    }

    [self.gridChecks removeObjectForKey:webView];
    tab.previousURL = tab.requestURL;
}

- (void)webViewDidFinishLoad:(id)webView {
    BrowserTabViewModel *tab = [self tabForWebView:webView];
    if (tab == nil) {
        return;
    }

    NSString *theTitle = [webView title];
    NSURLRequest *request = [webView request];
    NSString *currentURL = request.URL.absoluteString ?: @"";
    [self.navigationService updateTab:tab withPageTitle:theTitle currentURLString:currentURL];

    if (tab == self.activeTab) {
        [self refreshActiveTabUI];
    } else if ([self isWebViewStaged:webView]) {
        [webView pauseAllMediaPlayback];
    }
    if (tab.needsScrollRestore && tab.hasSavedScrollOffset) {
        [[webView scrollHistory] restoreTabOffset:tab.savedScrollOffset];
        tab.needsScrollRestore = NO;
    }
    [self captureSnapshotForTab:tab];
    if (tab != self.activeTab && [webView canReloadYouTubeGrid]) [self trimInactiveYouTubeGridsKeepingRecent:YES];
    [self persistSession];
}

@end
