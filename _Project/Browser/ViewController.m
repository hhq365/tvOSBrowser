//
//  ViewController.m
//  Browser
//
//  Created by Steven Troughton-Smith on 20/09/2015.
//  Improved by Jip van Akker on 14/10/2015 through 10/01/2019
//

#import "BrowserTVBar.h"
#import "BrowserTVHome.h"
#import "BrowserTVPanel.h"
#import "BrowserTVSearch.h"
#import "BrowserTVMedia.h"
#import "BrowserYouTubePlayer.h"
#import "BrowserYouTubePlayerView.h"
#import "BrowserDownloads.h"
#import "BrowserMenuCoordinator.h"
#import "BrowserDOMInteractionService.h"
#import "BrowserNavigationService.h"
#import "BrowserPageActionCoordinator.h"
#import "BrowserPreferencesStore.h"
#import "BrowserRemoteInputController.h"
#import "BrowserSessionStore.h"
#import "BrowserTabViewModel.h"
#import "BrowserTabCoordinator.h"
#import "BrowserTabOverviewController.h"
#import "BrowserVideoPlaybackCoordinator.h"
#import "BrowserViewModel.h"
#import "ViewController.h"
#import <objc/message.h>

static NSString * const kBrowserGlobalSelectPressNotification = @"BrowserGlobalSelectPressNotification";

static NSString *BrowserYouTubeLabel(NSString *english, NSString *chinese) {
    return [NSLocale.preferredLanguages.firstObject hasPrefix:@"zh"] ? chinese : english;
}

static NSString *BrowserYouTubeAppActionTitle(void) {
    return BrowserYouTubeLabel(@"Open in YouTube App", @"使用 YouTube App 打开");
}

@interface ViewController () <BrowserMenuCoordinatorHost, BrowserPageActionCoordinatorHost, BrowserRemoteInputControllerHost, BrowserTabCoordinatorHost, BrowserTabOverviewControllerHost, BrowserVideoPlaybackCoordinatorHost>

@property (nonatomic) BrowserDOMInteractionService *domInteractionService;
@property (nonatomic) BrowserMenuCoordinator *menuCoordinator;
@property (nonatomic) BrowserNavigationService *navigationService;
@property (nonatomic) BrowserPageActionCoordinator *pageActionCoordinator;
@property (nonatomic) BrowserPreferencesStore *preferencesStore;
@property (nonatomic) BrowserRemoteInputController *remoteInputController;
@property (nonatomic) BrowserSessionStore *sessionStore;
@property (nonatomic) BrowserTabCoordinator *tabCoordinator;
@property (nonatomic) BrowserTabOverviewController *tabOverviewController;
@property (nonatomic) BrowserVideoPlaybackCoordinator *videoPlaybackCoordinator;
@property (nonatomic) BrowserViewModel *viewModel;
@property (nonatomic) BrowserTVBar *tvBar;
@property (nonatomic) BrowserTVHome *homeView;
@property (nonatomic) BrowserTVMedia *media;
@property (nonatomic) UIImageView *preview;
@property (nonatomic) NSInteger previewIndex;
@property (nonatomic, weak) BrowserWebView *videoWebView;
@property (nonatomic) BOOL webPlayerControls;
@property (nonatomic, weak) UILabel *videoHint;
@property (nonatomic) BOOL didOpenInitialTab;
@property (nonatomic) BOOL scrollViewAllowBounces;
@property (nonatomic, getter=isTopBarFocusActive) BOOL topBarFocusActive;

@end

@implementation ViewController

#pragma mark - Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.definesPresentationContext = YES;
    self.scrollViewAllowBounces = YES;

    self.preferencesStore = [BrowserPreferencesStore new];
    [self.preferencesStore ensureUserAgentConsistency];

    self.viewModel = [BrowserViewModel new];
    self.viewModel.textFontSize = self.preferencesStore.textFontSize;
    self.viewModel.fullscreenVideoPlaybackEnabled = self.preferencesStore.fullscreenVideoPlaybackEnabled;

    self.domInteractionService = [BrowserDOMInteractionService new];
    self.navigationService = [[BrowserNavigationService alloc] initWithPreferencesStore:self.preferencesStore];
    self.sessionStore = [BrowserSessionStore new];
    self.menuCoordinator = [[BrowserMenuCoordinator alloc] initWithHost:self preferencesStore:self.preferencesStore];
    self.remoteInputController = [[BrowserRemoteInputController alloc] initWithHost:self rootView:self.view];
    [self.view addSubview:self.remoteInputController.cursorView];
    self.videoPlaybackCoordinator = [[BrowserVideoPlaybackCoordinator alloc] initWithHost:self
                                                                      domInteractionService:self.domInteractionService];
    self.tabCoordinator = [[BrowserTabCoordinator alloc] initWithHost:self
                                                             viewModel:self.viewModel
                                                      preferencesStore:self.preferencesStore
                                                     navigationService:self.navigationService
                                                          sessionStore:self.sessionStore
                                                    browserContainerView:self.browserContainerView
                                                              rootView:self.view
                                                            cursorView:self.remoteInputController.cursorView
                                               manualScrollPanRecognizer:self.remoteInputController.manualScrollPanRecognizer
                                                           webViewDelegate:self
                                                       scrollViewAllowBounces:self.scrollViewAllowBounces];
    self.tabOverviewController = [[BrowserTabOverviewController alloc] initWithHost:self
                                                                            viewModel:self.viewModel
                                                                             rootView:self.view
                                                                           cursorView:self.remoteInputController.cursorView];
    self.pageActionCoordinator = [[BrowserPageActionCoordinator alloc] initWithHost:self
                                                               domInteractionService:self.domInteractionService
                                                                   navigationService:self.navigationService
                                                            videoPlaybackCoordinator:self.videoPlaybackCoordinator];

    self.remoteInputController.cursorView.hidden = NO;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationDidEnterBackground:)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationWillTerminate:)
                                                 name:UIApplicationWillTerminateNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleGlobalSelectPressNotification:)
                                                 name:kBrowserGlobalSelectPressNotification
                                               object:nil];

    [self installTVControls];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationDidBecomeActive:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
    self.previewIndex = NSNotFound;
    [self.tabCoordinator restoreInitialStateOrCreateFirstTab];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [self.webview.scrollHistory releaseListCaches];
    [self.tabCoordinator releaseInactiveTabResources];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.tabCoordinator webViewDidAppear];
    [self browserTabCoordinatorRefreshControls];
    if (!self.didOpenInitialTab && !self.preferencesStore.dontShowDashboardOnLaunch) {
        [self activateTopBarFocusMode];
    }
    self.didOpenInitialTab = YES;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Notifications

- (void)handleApplicationDidBecomeActive:(NSNotification *)notification {
    [self recoverActiveYouTubePageIfNeeded];
    [self scheduleYouTubePlayerForActivePage];
}

- (void)handleApplicationWillResignActive:(NSNotification *)notification {
    (void)notification;
    [self.webview.scrollHistory dismissListSnapshot];
    [self.webview cancelYouTubePlaybackRequest];
    [self.remoteInputController cancelHover];
    [self.remoteInputController hideVideoCursor];
    [self.webview.youTubePlayer suspend];
    [self.remoteInputController cancelHeldPress];
    [self.tabCoordinator persistSession];
}

- (void)handleApplicationDidEnterBackground:(NSNotification *)notification {
    (void)notification;
    [self.tabCoordinator persistSession];
}

- (void)handleApplicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self.tabCoordinator persistSession];
}

- (void)handleGlobalSelectPressNotification:(NSNotification *)notification {
    UIPress *press = notification.object;
    if (press.window && press.window != self.view.window) return;
    [self.remoteInputController handleGlobalSelectPress:press];
}

#pragma mark - Helpers

- (BrowserWebView *)webview {
    return self.tabCoordinator.activeWebView;
}

- (CGPoint)browserDOMPointForCursor {
    return [self.domInteractionService DOMPointForCursorOrigin:self.remoteInputController.cursorView.frame.origin
                                                        inView:self.view
                                                       webView:self.webview];
}

- (void)loadHomePage {
    [self.tabCoordinator loadHomePage];
}

- (void)showAdvancedMenu {
    [self deactivateTopBarFocusMode];
    [self.menuCoordinator showAdvancedMenu];
}

#pragma mark - TV browser chrome

- (void)installTVControls {
    self.view.backgroundColor = [UIColor colorWithWhite:0.15 alpha:1];
    self.homeView = [[BrowserTVHome alloc] initWithFrame:self.browserContainerView.bounds];
    self.homeView.hidden = YES;
    [self.browserContainerView addSubview:self.homeView];
    self.preview = [[UIImageView alloc] initWithFrame:self.browserContainerView.bounds];
    self.preview.backgroundColor = self.view.backgroundColor;
    self.preview.hidden = YES;
    [self.browserContainerView addSubview:self.preview];
    self.tvBar = [[BrowserTVBar alloc] initWithFrame:CGRectZero];
    self.tvBar.hidden = YES;
    [self.view addSubview:self.tvBar];
    self.media = [BrowserTVMedia new];
    __weak typeof(self) weakSelf = self;
    self.homeView.onAction = ^(NSString *action, NSString *value) {
        [weakSelf performTVAction:action value:value tab:NSNotFound];
    };
    self.tvBar.onAction = ^(NSString *action, NSInteger index) {
        [weakSelf performTVAction:action value:nil tab:index];
    };
    self.tvBar.onPreview = ^(NSInteger index) {
        [weakSelf previewTab:index];
    };
    self.media.onVideoMode = ^{ [weakSelf enterVideoMode]; };
    self.media.onDownload = ^(NSURL *url) { [weakSelf showDownloads:url]; };
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    self.tvBar.frame = bounds;
    self.homeView.frame = self.browserContainerView.bounds;
    self.preview.frame = self.browserContainerView.bounds;
    self.webview.frame = self.browserContainerView.bounds;
}

- (void)previewTab:(NSInteger)index {
    self.previewIndex = index;
    BOOL valid = (NSUInteger)index < self.viewModel.tabs.count && index != self.viewModel.activeTabIndex;
    BrowserTabViewModel *tab = valid ? self.viewModel.tabs[index] : nil;
    if (valid && ![tab.URLString isEqualToString:@"about:blank"]) [self.tabCoordinator preparePreviewForTab:tab];
    self.preview.image = tab.snapshotImage;
    self.preview.hidden = !valid;
    if (!valid) return;
    if ([tab.URLString isEqualToString:@"about:blank"]) {
        [self.homeView refreshWithEngine:self.navigationService.searchEngine];
        BOOL wasHidden = self.homeView.hidden;
        self.homeView.hidden = NO;
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = 1;
        format.opaque = YES;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:self.homeView.bounds format:format];
        self.preview.image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [self.homeView.layer renderInContext:context.CGContext];
        }];
        self.homeView.hidden = wasHidden;
    }
    [self.browserContainerView bringSubviewToFront:self.preview];
}

- (void)browserTabCoordinatorRefreshControls {
    if (self.videoWebView && self.videoWebView != self.webview) [self exitVideoMode];
    NSString *address = self.webview.request.URL.absoluteString ?: self.viewModel.activeTab.URLString;
    BOOL home = [address isEqualToString:@"about:blank"];
    BOOL homeChanged = self.homeView.hidden == home;
    self.homeView.hidden = !home;
    if (home) {
        [self.homeView refreshWithEngine:self.navigationService.searchEngine];
        [self.browserContainerView bringSubviewToFront:self.homeView];
    }
    if (!self.preview.hidden) [self.browserContainerView bringSubviewToFront:self.preview];
    self.homeView.userInteractionEnabled = !self.topBarFocusActive;
    if (homeChanged && self.topBarFocusActive) {
        self.browserContainerView.transform = CGAffineTransformMakeTranslation(0, home ? 54 : self.tvBar.barHeight);
    }
    [self.tvBar updateWithTabs:self.viewModel.tabs activeIndex:self.viewModel.activeTabIndex
                      address:home ? @"" : address canBack:self.webview.canGoBack
                   canForward:self.webview.canGoForward loading:self.webview.isLoading || self.webview.waitingForListRecovery
                  zoomPercent:home ? 100 : self.webview.zoomPercent
                   adBlocking:[BrowserWebView adBlockingEnabledForURL:self.webview.request.URL]
               blockedAdCount:self.webview.blockedAdCount];
    [self.remoteInputController refreshInteractionState];
    if (homeChanged) [self setNeedsFocusUpdate];
    // A preview can finish loading before its tab becomes active.
    [self recoverActiveYouTubePageIfNeeded];
    [self scheduleYouTubePlayerForActivePage];
}

- (void)activateTopBarFocusMode {
    if (self.topBarFocusActive || self.presentedViewController || self.tabOverviewController.visible) return;
    [self exitVideoMode];
    self.topBarFocusActive = YES;
    [self.webview refreshPageTitle];
    // A page can replace its icon without a navigation.
    if (!self.webview.isLoading) [self refreshTabIcon:self.webview];
    [self browserTabCoordinatorRefreshControls];
    [self.tvBar prepareToOpen];
    [self.view bringSubviewToFront:self.tvBar];
    CGFloat height = self.homeView.hidden ? self.tvBar.barHeight : 54;
    if (self.tvBar.hidden) [self.tvBar setBarsVisible:NO];
    self.tvBar.hidden = NO;
    self.tvBar.userInteractionEnabled = YES;
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.23 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        self.browserContainerView.transform = CGAffineTransformMakeTranslation(0, height);
        [self.tvBar setBarsVisible:YES];
    } completion:^(__unused BOOL finished) {
        if (self.topBarFocusActive) [self setNeedsFocusUpdate];
    }];
    [self setNeedsFocusUpdate];
    [self updateFocusIfNeeded];
}

- (void)deactivateTopBarFocusMode {
    if (!self.topBarFocusActive) return;
    [self.tvBar endPreview];
    self.topBarFocusActive = NO;
    self.tvBar.userInteractionEnabled = NO;
    self.homeView.userInteractionEnabled = YES;
    [self.remoteInputController refreshInteractionState];
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        [self.tvBar setBarsVisible:NO];
        self.browserContainerView.transform = CGAffineTransformIdentity;
    } completion:^(__unused BOOL finished) {
        if (!self.topBarFocusActive) self.tvBar.hidden = YES;
    }];
    [self setNeedsFocusUpdate];
}

- (void)showSearch:(BOOL)find dictation:(BOOL)dictation {
    if (find) [self deactivateTopBarFocusMode];
    BrowserTVSearch *search = [[BrowserTVSearch alloc] initWithWebView:self.webview navigationService:self.navigationService findInPage:find];
    __weak typeof(self) weakSelf = self;
    search.onRequest = ^(NSURLRequest *request) {
        [weakSelf deactivateTopBarFocusMode];
        NSURL *watch = BrowserYouTubeWatchURL(request.URL);
        [weakSelf.webview loadRequest:[watch isEqual:request.URL] ? request : [NSURLRequest requestWithURL:watch]];
    };
    [self presentViewController:search animated:!dictation completion:^{
        if (dictation) [search beginDictationInput];
    }];
}

- (void)showPanel:(NSString *)section {
    BrowserTVPanel *panel = [[BrowserTVPanel alloc] initWithSection:section URL:self.webview.request.URL title:self.webview.title];
    __weak typeof(self) weakSelf = self;
    panel.onAction = ^(NSString *action, NSString *value) {
        if ([section isEqualToString:@"youtubeColumns"]) {
            if ([action isEqualToString:@"applyYouTubeColumns"]) {
                [weakSelf.tabCoordinator updateYouTubeColumns];
                [weakSelf.tvBar updateYouTubeColumnsForURL:weakSelf.webview.pageURL];
                [weakSelf deactivateTopBarFocusMode];
            }
            return;
        }
        [weakSelf.tabCoordinator updateContentFiltering];
        [weakSelf.tvBar prepareToOpen];
        [weakSelf browserTabCoordinatorRefreshControls];
        if (action.length) [weakSelf performTVAction:action value:value tab:NSNotFound];
    };
    [self presentViewController:panel animated:NO completion:nil];
}

- (void)showDownloads:(NSURL *)url {
    [self presentViewController:[[BrowserDownloads alloc] initWithURL:url] animated:YES completion:nil];
}

- (void)closeBrowser {
    // This single-window app cannot discard its only scene. Ask tvOS to
    // background it, so the normal session and cookie lifecycle still runs.
    UIApplication *app = UIApplication.sharedApplication;
    SEL suspend = NSSelectorFromString(@"suspend");
    if (![app respondsToSelector:suspend]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Close TV Bro"
            message:@"Hold Back or Menu on your remote to return to the Apple TV Home Screen."
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self.tabCoordinator persistSession];
    [self.webview pauseAllMediaPlayback];
    [self deactivateTopBarFocusMode];
    ((void (*)(id, SEL))objc_msgSend)(app, suspend);
}

- (void)performTVAction:(NSString *)action value:(NSString *)value tab:(NSInteger)index {
    if (self.presentedViewController) return;
    if ([action isEqualToString:@"closeApp"]) {
        [self closeBrowser];
    } else if ([action isEqualToString:@"fullscreen"]) {
        [self deactivateTopBarFocusMode];
        if (self.homeView.hidden && [self.media expandVideoInWebView:self.webview]) [self enterVideoMode];
    } else if ([action isEqualToString:@"zoomIn"] || [action isEqualToString:@"zoomOut"]) {
        self.webview.zoomPercent += [action isEqualToString:@"zoomIn"] ? 10 : -10;
        [self browserTabCoordinatorRefreshControls];
    } else if ([action isEqualToString:@"ads"]) {
        NSURL *url = self.webview.request.URL;
        if (!url.host.length || ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) {
            [self showPanel:@"settings"];
            return;
        }
        [BrowserWebView setAdBlockingEnabled:![BrowserWebView adBlockingEnabledForURL:url] forURL:url];
        [self.tabCoordinator updateContentFiltering];
        [self browserTabCoordinatorRefreshControls];
        [self.webview reload];
    } else if ([action isEqualToString:@"back"]) {
        if (self.webview.canGoBack) [self.webview goBack];
    } else if ([action isEqualToString:@"forward"]) {
        if (self.webview.canGoForward) [self.webview goForward];
    } else if ([action isEqualToString:@"reload"]) {
        if (self.webview.isLoading || self.webview.waitingForListRecovery) {
            [self.webview stopLoading];
            [self browserTabCoordinatorRefreshControls];
        } else {
            [self.webview reload];
        }
    } else if ([action isEqualToString:@"home"]) {
        [self deactivateTopBarFocusMode];
        [self loadHomePage];
    } else if ([action isEqualToString:@"setHome"]) {
        if (self.webview.request.URL.host.length) self.preferencesStore.homePageURLString = self.webview.request.URL.absoluteString;
    } else if ([action isEqualToString:@"tabs"]) {
        [self activateTopBarFocusMode];
        [self.tvBar focusTabs];
    } else if ([action isEqualToString:@"tabMenu"]) {
        [self showTabOptions:index];
    } else if ([action isEqualToString:@"newTab"]) {
        [self.tabCoordinator createNewTabLoadingHomePage:YES];
        if (self.topBarFocusActive) [self.tvBar focusTabs];
    } else if ([action isEqualToString:@"closeTab"]) {
        [self.tvBar endPreview];
        [self.tabCoordinator closeTabAtIndex:self.viewModel.activeTabIndex];
        [self.tvBar focusTabs];
    } else if ([action isEqualToString:@"closeOthers"]) {
        [self confirmCloseOtherTabs];
    } else if ([action isEqualToString:@"tab"]) {
        [self.tvBar endPreview];
        if (index != self.viewModel.activeTabIndex) [self.tabCoordinator switchToTabAtIndex:index];
        [self deactivateTopBarFocusMode];
    } else if ([action isEqualToString:@"open"] || [action isEqualToString:@"openNew"]) {
        NSURLRequest *request = [self.navigationService requestForURLString:value];
        if (!request.URL.host.length || ![@[@"https", @"http"] containsObject:request.URL.scheme.lowercaseString]) return;
        [self deactivateTopBarFocusMode];
        if ([action isEqualToString:@"openNew"]) [self.tabCoordinator createNewTabWithRequest:request];
        else [self.webview loadRequest:request];
    } else if ([@[@"address", @"voice", @"find"] containsObject:action]) {
        [self showSearch:[action isEqualToString:@"find"] dictation:[action isEqualToString:@"voice"]];
    } else if ([action isEqualToString:@"searchEngine"]) {
        [self chooseSearchEngine];
    } else if ([action isEqualToString:@"advanced"]) {
        [self showAdvancedMenu];
    } else if ([action isEqualToString:@"help"]) {
        [self showHintsAlert];
    } else if ([action isEqualToString:@"downloads"]) {
        [self showDownloads:nil];
    } else if ([action isEqualToString:@"videos"]) {
        [self deactivateTopBarFocusMode];
        [self.media showVideosInWebView:self.webview from:self];
    } else if ([action isEqualToString:@"videoMode"]) {
        if ([self.media hasVideoInWebView:self.webview]) [self enterVideoMode];
        else [self performTVAction:@"videos" value:nil tab:NSNotFound];
    } else if ([action isEqualToString:@"bookmark"] && !self.webview.request.URL.host.length) {
        [self showPanel:@"bookmarks"];
    } else {
        [self showPanel:action];
    }
}

- (void)showTabOptions:(NSInteger)index {
    if ((NSUInteger)index >= self.viewModel.tabs.count) return;
    BrowserTabViewModel *tab = self.viewModel.tabs[index];
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:tab.title message:[tab.URLString isEqual:@"about:blank"] ? nil : tab.URLString preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) host = self;
    void (^add)(NSString *, dispatch_block_t) = ^(NSString *title, dispatch_block_t block) {
        [menu addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            block();
            [host browserTabCoordinatorRefreshControls];
            [host.tvBar focusTabs];
        }]];
    };
    if (index > 0) add(@"Move left", ^{ [host.tabCoordinator moveTabAtIndex:index toIndex:index - 1]; });
    if (index + 1 < self.viewModel.tabs.count) add(@"Move right", ^{ [host.tabCoordinator moveTabAtIndex:index toIndex:index + 1]; });
    add(@"New tab to the right", ^{
        NSUInteger count = host.viewModel.tabs.count;
        [host.tabCoordinator createNewTabLoadingHomePage:YES];
        if (host.viewModel.tabs.count > count) [host.tabCoordinator moveTabAtIndex:count toIndex:index + 1];
    });
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:menu animated:YES completion:nil];
}

- (void)confirmCloseOtherTabs {
    BrowserTabViewModel *keep = self.viewModel.activeTab;
    if (!keep || self.viewModel.tabs.count < 2) return;
    // tvOS restores focus to the presenting control on either dismissal path.
    [self.tvBar focusTabs];
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:keep.title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) host = self;
    [menu addAction:[UIAlertAction actionWithTitle:@"Close other tabs" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        if (host.viewModel.activeTab != keep) return;
        for (NSInteger i = host.viewModel.tabs.count - 1; i >= 0; i--) {
            if (host.viewModel.tabs[i] != keep) [host.tabCoordinator closeTabAtIndex:i];
        }
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:menu animated:YES completion:nil];
}

- (void)updateTextFontSize {
    if (!self.webview.pageURL || !self.homeView.hidden) return;

    NSString *jsString = [[NSString alloc] initWithFormat:
                          @"(function(){"
                           "var value='%lu%%';"
                           "var multiplier=%lu/100;"
                           "if (document.documentElement && document.documentElement.style) {"
                               "document.documentElement.style.setProperty('-webkit-text-size-adjust', value, 'important');"
                               "document.documentElement.style.setProperty('text-size-adjust', value, 'important');"
                           "}"
                           "if (document.body && document.body.style) {"
                               "document.body.style.setProperty('-webkit-text-size-adjust', value, 'important');"
                               "document.body.style.setProperty('text-size-adjust', value, 'important');"
                           "}"
                           // At the default size, avoid measuring and rewriting
                           // every node in a newly loaded YouTube grid.
                           "if (!document.body || !window.getComputedStyle || "
                              "(multiplier===1 && !document.querySelector('[data-browser-original-font-size]'))) return;"
                           // Measure descendants before resizing their parents so inherited
                           // font sizes use the same baseline at every adjustment.
                           "var elements = document.querySelectorAll('body, body *');"
                           "var sizes = new Array(elements.length);"
                           "for (var i = 0; i < elements.length; i++) {"
                               "var element = elements[i];"
                               "if (!element || !element.tagName) { continue; }"
                               "var tagName = element.tagName.toLowerCase();"
                               "if (tagName === 'script' || tagName === 'style' || tagName === 'noscript') { continue; }"
                               "var originalSize = element.getAttribute('data-browser-original-font-size');"
                               "if (!originalSize) {"
                                   "var computedSize = window.getComputedStyle(element).fontSize || '';"
                                   "if (computedSize.indexOf('px') == -1) { continue; }"
                                   "var parsedSize = parseFloat(computedSize);"
                                   "if (!isFinite(parsedSize) || parsedSize <= 0) { continue; }"
                                   "originalSize = String(parsedSize);"
                                   "element.setAttribute('data-browser-original-font-size', originalSize);"
                               "}"
                               "var baseSize = parseFloat(originalSize);"
                               "if (!isFinite(baseSize) || baseSize <= 0) { continue; }"
                               "sizes[i] = baseSize * multiplier;"
                           "}"
                           "for (var i = 0; i < elements.length; i++) {"
                               "if (sizes[i]) elements[i].style.setProperty('font-size', sizes[i] + 'px', 'important');"
                           "}"
                           "return value;"
                          "})()",
                          (unsigned long)self.viewModel.textFontSize,
                          (unsigned long)self.viewModel.textFontSize];
    [self.webview evaluateJavaScript:jsString completion:^(__unused id result) {}];
}

- (void)chooseSearchEngine {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Search engine" message:nil preferredStyle:UIAlertControllerStyleAlert];
    for (NSString *name in self.navigationService.searchEngines) {
        [alert addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            self.navigationService.searchEngine = name;
            [self browserTabCoordinatorRefreshControls];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showHintsAlert {
    NSString *tips = @"Back shows or hides both toolbars. Hold Back for page history.\n"
                     "Use the clickpad to move the pointer. Hold Select for page or link actions.\n"
                     "Double-click Select to switch between scrolling and the pointer.\n"
                     "Press Down for tabs, then Down again for page controls. Hold Select on a tab for options.\n"
                     "The top × closes TV Bro and keeps your tabs. The bottom × closes the current tab. Hold it to close other tabs.\n"
                     "Use ADS ON/OFF to switch ad blocking for the current site.\n"
                     "In Video controls, press Up for full screen and Back to return to the page.";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Remote controls" message:tips preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Done" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)browserHandlePrimaryAction {
    [self.webview cancelYouTubePlaybackRequest];
    if (![self.webview.scrollHistory beginUserInteraction]) return;
    if (!self.remoteInputController.cursorModeEnabled || self.webview == nil) {
        return;
    }

    CGPoint point = [self.view convertPoint:self.remoteInputController.cursorView.frame.origin toView:self.webview];
    if (point.y < 0) {
        [self activateTopBarFocusMode];
        return;
    }

    if ([self.webview.youTubePlayer selectAtPoint:point]) {
        if (self.webview.youTubePlayer.isFullScreen) [self enterVideoMode];
        return;
    }
    CGPoint domPoint = [self browserDOMPointForCursor];
    if ([self.media handleVideoControlAtPoint:domPoint inWebView:self.webview usingDOMService:self.domInteractionService]) {
        return;
    }
    [self.pageActionCoordinator handlePageSelectionAtDOMPoint:domPoint webView:self.webview];
}

- (NSArray<id<UIFocusEnvironment>> *)preferredFocusEnvironments {
    if (self.topBarFocusActive && self.tvBar.preferredItem) return @[self.tvBar.preferredItem];
    if (!self.homeView.hidden && self.homeView.preferredItem) return @[self.homeView.preferredItem];
    return [super preferredFocusEnvironments];
}

#pragma mark - BrowserMenuCoordinatorHost

- (BrowserWebView *)browserWebView {
    return self.webview;
}

- (NSString *)browserPreviousURL {
    return self.tabCoordinator.previousURL;
}

- (void)setBrowserPreviousURL:(NSString *)browserPreviousURL {
    self.tabCoordinator.previousURL = browserPreviousURL ?: @"";
}

- (NSUInteger)browserTextFontSize {
    return self.viewModel.textFontSize;
}

- (void)setBrowserTextFontSize:(NSUInteger)browserTextFontSize {
    self.viewModel.textFontSize = browserTextFontSize;
    self.preferencesStore.textFontSize = self.viewModel.textFontSize;
}

- (BOOL)browserFullscreenVideoPlaybackEnabled {
    return self.viewModel.fullscreenVideoPlaybackEnabled;
}

- (void)setBrowserFullscreenVideoPlaybackEnabled:(BOOL)browserFullscreenVideoPlaybackEnabled {
    self.viewModel.fullscreenVideoPlaybackEnabled = browserFullscreenVideoPlaybackEnabled;
    self.preferencesStore.fullscreenVideoPlaybackEnabled = browserFullscreenVideoPlaybackEnabled;
}

- (void)browserPresentViewController:(UIViewController *)viewController {
    [self deactivateTopBarFocusMode];
    [self presentViewController:viewController animated:YES completion:nil];
}

- (void)browserLoadHomePage {
    [self loadHomePage];
}

- (void)browserShowHints {
    [self showHintsAlert];
}

- (void)browserShowTabOverview {
    [self.webview cancelYouTubePlaybackRequest];
    [self deactivateTopBarFocusMode];
    [self.tabCoordinator prepareTabOverviewThumbnails];
    [self.tabOverviewController show];
}

- (void)browserCreateNewTabLoadingHomePage:(BOOL)loadHomePage {
    [self.tabCoordinator createNewTabLoadingHomePage:loadHomePage];
}

- (void)browserUpdateTextFontSize {
    [self updateTextFontSize];
}

- (void)browserCaptureSnapshotForCurrentTab {
    [self.tabCoordinator captureSnapshotForCurrentTab];
}

- (void)browserRecreateActiveWebViewPreservingCurrentURL {
    [self.tabCoordinator recreateActiveWebViewPreservingCurrentURL];
}

- (void)browserBringCursorToFront {
    [self.view bringSubviewToFront:self.remoteInputController.cursorView];
}

- (void)browserPlayVideoUnderCursorIfAvailable {
    [self.videoPlaybackCoordinator playVideoUnderCursorIfAvailable];
}

#pragma mark - BrowserVideoPlaybackCoordinatorHost

- (BOOL)browserIsCursorModeEnabled {
    return self.remoteInputController.cursorModeEnabled;
}

- (CGPoint)browserDOMCursorPoint {
    return [self browserDOMPointForCursor];
}

- (UIViewController *)browserPresentedViewController {
    return self.presentedViewController;
}

- (NSString *)browserCurrentPageTitle {
    return self.webview.title;
}

#pragma mark - BrowserTabCoordinatorHost

- (void)browserTabCoordinatorUpdateTextFontSize {
    [self updateTextFontSize];
}

- (BOOL)browserTabCoordinatorIsCursorModeEnabled {
    return self.remoteInputController.cursorModeEnabled;
}

- (BOOL)browserTabCoordinatorIsTabOverviewVisible {
    return self.tabOverviewController.visible;
}

#pragma mark - BrowserTabOverviewControllerHost

- (BOOL)browserTabOverviewControllerCursorModeEnabled {
    return self.remoteInputController.cursorModeEnabled;
}

- (void)browserTabOverviewControllerSetCursorModeEnabled:(BOOL)enabled {
    [self.remoteInputController setCursorModeEnabled:enabled];
    if (!self.tabOverviewController.visible) [self recoverActiveYouTubePageIfNeeded];
}

- (void)browserTabOverviewControllerPresentViewController:(UIViewController *)viewController {
    [self presentViewController:viewController animated:YES completion:nil];
}

- (void)browserTabOverviewControllerCreateNewTabLoadingHomePage:(BOOL)loadHomePage {
    [self.tabCoordinator createNewTabLoadingHomePage:loadHomePage];
}

- (void)browserTabOverviewControllerSwitchToTabAtIndex:(NSInteger)tabIndex {
    [self.tabCoordinator switchToTabAtIndex:tabIndex];
}

#pragma mark - BrowserPageActionCoordinatorHost

- (void)browserPageActionCoordinatorPresentViewController:(UIViewController *)viewController {
    [self browserPresentViewController:viewController];
}

- (BOOL)browserPageActionCoordinatorCreateNewTabWithRequest:(NSURLRequest *)request {
    return [self.tabCoordinator createNewTabWithRequest:request];
}

- (void)scheduleYouTubePlayerForActivePage {
    BrowserWebView *page = self.webview;
    NSURL *url = page.pageURL;
    BOOL video = BrowserYouTubeVideoID(url, NULL) != nil;
    if (!video && !BrowserYouTubeIsListURL(url)) return;

    // A preview may have finished loading in a background tab. Only the current
    // committed watch page may create a player, never a redirect or preview.
    __weak typeof(self) weakSelf = self;
    __weak BrowserWebView *source = page;
    BOOL (^stillActive)(void) = ^BOOL{
        return source == weakSelf.webview && [source.pageURL isEqual:url] && [source.request.URL isEqual:url] &&
            weakSelf.viewIfLoaded.window && !weakSelf.tabOverviewController.visible &&
            UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    };
    [page checkForEmptyYouTubePageWhileActive:stillActive];
    if (!video) return;
    [page resumeProtectedYouTubeCheck];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!stillActive()) return;
        [BrowserYouTubePlayerView showOnPage:page whileActive:stillActive];
    });
}

- (void)webViewWillRestoreYouTubePlayer:(BrowserWebView *)page {
    if (self.videoWebView == page) [self exitVideoMode];
}

- (void)webViewDidEncounterYouTubeEmbedRestriction:(BrowserWebView *)page {
    [self offerYouTubeAppForPage:page title:
        BrowserYouTubeLabel(@"This video can’t play in an embedded player", @"此视频不支持嵌入播放")];
}

- (BOOL)webViewShowProtectedYouTubeFailure:(BrowserWebView *)page {
    if (self.presentedViewController) return NO;
    [self offerYouTubeAppForPage:page title:
        BrowserYouTubeLabel(@"This protected video couldn’t start in the browser", @"受保护的视频未能播放")];
    return YES;
}

- (void)offerYouTubeAppForPage:(BrowserWebView *)page title:(NSString *)title {
    NSURL *url = page.pageURL;
    if (page != self.webview || ![page.request.URL isEqual:url] || !self.viewIfLoaded.window ||
        self.presentedViewController || self.tabOverviewController.visible ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
        message:BrowserYouTubeLabel(@"Stay on the YouTube page or open the video in the YouTube app.",
                                    @"可以留在 YouTube 网页，或使用 YouTube App 打开此视频。")
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) host = self;
    [alert addAction:[UIAlertAction actionWithTitle:BrowserYouTubeAppActionTitle() style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            if (host.webview == page && [page.pageURL isEqual:url]) [host openYouTubeAppForURL:url];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:BrowserYouTubeLabel(@"Stay on webpage", @"留在网页")
                                            style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)openYouTubeAppForURL:(NSURL *)url {
    NSURL *link = BrowserYouTubeAppURL(url, YES);
    if (!link) return;
    BrowserWebView *page = self.webview;
    NSURL *source = page.pageURL;
    // Never send the user back through the browser when no app accepts the link.
    void (^finished)(BOOL) = ^(BOOL opened) {
        if (page != self.webview || ![page.pageURL isEqual:source]) return;
        if (opened) {
            [page pauseAllMediaPlayback];
            return;
        }
        if (!self.viewIfLoaded.window || self.presentedViewController) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:
            BrowserYouTubeLabel(@"Couldn’t open YouTube", @"无法打开 YouTube App")
            message:BrowserYouTubeLabel(@"Check that the YouTube app is installed on this Apple TV.",
                                        @"请确认这台 Apple TV 已安装 YouTube App。")
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:BrowserYouTubeLabel(@"OK", @"好")
                                                 style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    };
    UIApplication *app = UIApplication.sharedApplication;
    [app openURL:link options:@{UIApplicationOpenURLOptionUniversalLinksOnly: @YES} completionHandler:^(BOOL opened) {
        if (opened) finished(YES);
        else if (page == self.webview && [page.pageURL isEqual:source]) {
            [app openURL:BrowserYouTubeAppURL(url, NO) options:@{} completionHandler:finished];
        }
    }];
}

#pragma mark - BrowserRemoteInputControllerHost

- (UIScrollView *)browserRemoteInputControllerActiveScrollView {
    BrowserWebView *page = self.webview;
    if (page.waitingForListRecovery || page.scrollHistory.coveringGridRecovery) return nil;
    return page.scrollView;
}

- (CGFloat)browserRemoteInputControllerLimitScrollY:(CGFloat)target {
    return [self.webview.scrollHistory limitScrollY:target];
}

- (BOOL)browserRemoteInputControllerReachedEndAtY:(CGFloat)y {
    return [self.webview.scrollHistory reachedGridEndAtY:y];
}

- (void)browserRemoteInputControllerWillMove {
    // A new gesture takes over as soon as the replacement document commits.
    // Inertia never enters this path. Don't discard the row before commit.
    [self.webview.scrollHistory beginUserInteraction];
}

- (UIViewController *)browserRemoteInputControllerPresentedViewController {
    return self.presentedViewController;
}

- (BOOL)browserRemoteInputControllerTopBarFocusActive {
    return self.topBarFocusActive;
}

- (BOOL)browserRemoteInputControllerTabOverviewVisible {
    return self.tabOverviewController.visible;
}

- (BOOL)browserRemoteInputControllerHandleTabOverviewSelectionAtPoint:(CGPoint)point {
    return [self.tabOverviewController handleSelectionAtPoint:point];
}

- (void)browserRemoteInputControllerDismissTabOverview {
    [self.tabOverviewController dismiss];
}

- (void)browserRemoteInputControllerHandlePrimaryAction {
    [self browserHandlePrimaryAction];
}

- (void)browserRemoteInputControllerHandleMenuPress {
    if (!self.topBarFocusActive && self.homeView.hidden && [self.webview.youTubePlayer dismissSettingsIfVisible]) return;
    if (self.videoWebView) {
        [self exitVideoMode];
        [self.remoteInputController refreshInteractionState];
    } else if (self.topBarFocusActive) {
        [self deactivateTopBarFocusMode];
    } else if (!self.remoteInputController.cursorModeEnabled && self.homeView.hidden) {
        [self.remoteInputController setCursorModeEnabled:YES];
    } else {
        [self activateTopBarFocusMode];
    }
}

- (void)browserRemoteInputControllerHandleLongMenuPress {
    if (self.videoWebView) {
        [self browserRemoteInputControllerHandleMenuPress];
        return;
    }
    [self deactivateTopBarFocusMode];
    if (self.webview.canGoBack) [self.webview goBack];
    else [self activateTopBarFocusMode];
}

- (BOOL)browserRemoteInputControllerHomeActive {
    return !self.homeView.hidden;
}

- (BOOL)browserRemoteInputControllerVideoActive {
    return self.videoWebView != nil;
}

- (BOOL)browserRemoteInputControllerSupportsVideoCursor {
    BrowserWebView *page = self.videoWebView;
    return page && page == self.webview && (page.youTubePlayer ? page.youTubePlayer.isFullScreen : self.webPlayerControls) &&
        !self.topBarFocusActive && !self.presentedViewController && !self.tabOverviewController.visible;
}

- (void)browserRemoteInputControllerCheckVideoMenu:(void (^)(BOOL))completion {
    if (![self browserRemoteInputControllerSupportsVideoCursor]) {
        completion(NO);
        return;
    }
    [self.media checkPlayerMenuInWebView:self.videoWebView completion:completion];
}

- (void)browserRemoteInputControllerSelectVideoAtPoint:(CGPoint)point {
    BrowserWebView *page = self.videoWebView;
    BrowserYouTubePlayerView *player = page.youTubePlayer;
    if (player) {
        [player selectAtPoint:[self.view convertPoint:point toView:page]];
        if (player.isFullScreen) return;
    } else {
        CGPoint domPoint = [self.domInteractionService DOMPointForCursorOrigin:point inView:self.view webView:page];
        if ([self.media selectFullScreenPlayerAtPoint:domPoint inWebView:page usingDOMService:self.domInteractionService]) return;
    }
    if (self.videoWebView == page && page.youTubePlayer == player) {
        [self exitVideoMode];
        [self.remoteInputController refreshInteractionState];
    }
}

- (void)browserRemoteInputControllerHandleContextPress {
    if (![self.webview.scrollHistory beginUserInteraction]) return;
    NSDictionary *link = [self.domInteractionService linkInfoAtDOMPoint:self.browserDOMPointForCursor webView:self.webview];
    NSURL *url = [NSURL URLWithString:link[@"href"] ?: @""];
    BOOL isLink = url.host.length && [@[@"http", @"https"] containsObject:url.scheme.lowercaseString];
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:isLink ? url.host : @"Page actions"
                                                                 message:isLink ? url.absoluteString : self.webview.title
                                                          preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) host = self;
    void (^add)(NSString *, dispatch_block_t) = ^(NSString *title, dispatch_block_t block) {
        [menu addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            dispatch_async(dispatch_get_main_queue(), block);
        }]];
    };
    if (isLink) {
        add(@"Open link", ^{ [host performTVAction:@"open" value:url.absoluteString tab:NSNotFound]; });
        add(@"Open in new tab", ^{ [host performTVAction:@"openNew" value:url.absoluteString tab:NSNotFound]; });
    }
    NSURL *video = isLink ? url : self.webview.pageURL;
    if (BrowserYouTubeVideoID(video, NULL)) {
        add(BrowserYouTubeAppActionTitle(), ^{ [host openYouTubeAppForURL:video]; });
    }
    if (isLink) {
        add(@"Download link", ^{ [host showDownloads:url]; });
    }
    add(@"Scroll mode", ^{ [host.remoteInputController setCursorModeEnabled:NO]; });
    add(@"Page videos", ^{ [host.media showVideosInWebView:host.webview from:host]; });
    add(@"Find in page", ^{ [host showSearch:YES dictation:NO]; });
    add(@"Toolbar", ^{ [host activateTopBarFocusMode]; });
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:menu animated:YES completion:nil];
}

- (void)exitVideoMode {
    [self.remoteInputController hideVideoCursor];
    BrowserWebView *webView = self.videoWebView;
    self.videoWebView = nil;
    self.webPlayerControls = NO;
    [self.videoHint removeFromSuperview];
    if (webView) [self.media exitFullscreenInWebView:webView];
}

- (void)enterVideoMode {
    [self deactivateTopBarFocusMode];
    self.videoWebView = self.webview;
    // Query WebKit at mode changes, never for each remote touch.
    self.webPlayerControls = !self.videoWebView.youTubePlayer && [self.media usesPlayerControlsInWebView:self.videoWebView];
    [self.remoteInputController refreshInteractionState];
    if (self.videoWebView.youTubePlayer || self.webPlayerControls) return;
    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(140, CGRectGetHeight(self.view.bounds) - 165, CGRectGetWidth(self.view.bounds) - 280, 78)];
    hint.backgroundColor = [UIColor colorWithWhite:0.09 alpha:0.92];
    hint.textColor = UIColor.whiteColor;
    hint.textAlignment = NSTextAlignmentCenter;
    hint.font = [UIFont systemFontOfSize:28 weight:UIFontWeightMedium];
    hint.text = @"Select   Play / Pause      ← →   Skip 10s      ↑   Full screen      ↓   Mute      Back   Exit controls";
    hint.layer.cornerRadius = 18;
    hint.clipsToBounds = YES;
    self.videoHint = hint;
    [self.view addSubview:hint];
    [UIView animateWithDuration:0.4 delay:4 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        hint.alpha = 0;
    } completion:^(__unused BOOL finished) { [hint removeFromSuperview]; }];
}

- (void)browserRemoteInputControllerHandleVideoPress:(UIPressType)type {
    if (![self.media controlVideoInWebView:self.webview press:type]) {
        [self exitVideoMode];
        [self.remoteInputController refreshInteractionState];
    } else if (type == UIPressTypeUpArrow) {
        self.webPlayerControls = !self.videoWebView.youTubePlayer && [self.media usesPlayerControlsInWebView:self.videoWebView];
        if (![self browserRemoteInputControllerSupportsVideoCursor]) [self.remoteInputController hideVideoCursor];
    }
}

- (void)browserRemoteInputControllerHandlePlayPausePress {
    if (self.videoWebView) {
        [self browserRemoteInputControllerHandleVideoPress:UIPressTypePlayPause];
    } else if (![self.media controlVideoInWebView:self.webview press:UIPressTypePlayPause]) {
        [self browserRemoteInputControllerHandleMenuPress];
    }
}

- (void)browserRemoteInputControllerHandleAdvancedMenuPress {
    [self showAdvancedMenu];
}

- (void)browserRemoteInputControllerCancelHover {
    [self.webview cancelYouTubePreview];
}

- (void)browserRemoteInputControllerHoverAtPoint:(CGPoint)point completion:(void (^)(BOOL))completion {
    BrowserWebView *page = self.webview;
    CGPoint webPoint = [self.view convertPoint:point toView:page];
    if (!page.pageURL || page.scrollHistory.showingListSnapshot || !CGRectContainsPoint(page.bounds, webPoint)) {
        [page cancelYouTubePreview];
        completion(NO);
        return;
    }
    NSURL *url = page.pageURL;
    __weak typeof(self) weakSelf = self;
    __weak BrowserWebView *source = page;
    void (^finish)(BOOL) = ^(BOOL link) {
        completion(link && weakSelf.webview == source && [source.pageURL isEqual:url]);
    };
    if ([page.youTubePlayer hoverAtPoint:webPoint completion:finish]) return;
    if (self.videoWebView && !self.webPlayerControls) {
        completion(NO);
        return;
    }
    [self.domInteractionService hoverAtViewPoint:webPoint webView:page completion:finish];
}

- (void)browserRemoteInputControllerSetWebInteractionEnabled:(BOOL)enabled {
    self.webview.userInteractionEnabled = enabled;
}

- (void)browserRemoteInputControllerPersistSession {
    [self.tabCoordinator persistSession];
}

#pragma mark - BrowserWebViewDelegate

- (BOOL)webViewMayRecoverYouTubePage:(BrowserWebView *)webView {
    return webView == self.webview && self.viewIfLoaded.window && !self.tabOverviewController.visible &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}

- (void)recoverActiveYouTubePageIfNeeded {
    [self.webview recoverYouTubePageIfNeeded];
}

- (void)webViewDidSuspendYouTubePlayback:(BrowserWebView *)webView {
    // The final asynchronous sample can arrive after willResignActive saved the session.
    if ([self.tabCoordinator tabForWebView:webView]) [self.tabCoordinator persistSession];
}

- (void)webViewDidLoseContentProcess:(BrowserWebView *)webView {
    if (webView == self.videoWebView) [self exitVideoMode];
    [webView.youTubePlayer removeFromSuperview];
    if (webView != self.webview) return;
    // The held key or inertia that was scrolling the old document must
    // not cancel restoration as soon as the replacement page commits.
    [self.remoteInputController cancelHeldPress];
    [self.remoteInputController stopManualScrollInertia];
    [self.remoteInputController cancelHover];
    [self recoverActiveYouTubePageIfNeeded];
    if (webView.waitingForListRecovery) [self browserTabCoordinatorRefreshControls];
}

- (void)webView:(id)webView offerDownload:(NSURL *)url {
    if (webView == self.webview && !self.presentedViewController) {
        [self browserTabCoordinatorRefreshControls];
        [self showDownloads:url];
    }
}

- (BOOL)webView:(id)webView shouldCreateNewTabWithRequest:(NSURLRequest *)request navigationType:(NSInteger)navigationType {
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"TVBlockPopups"] && navigationType != 0) return NO;
    return [self.tabCoordinator createNewTabWithRequest:request];
}

- (BOOL)webView:(id)webView shouldStartLoadWithRequest:(NSURLRequest *)request navigationType:(NSInteger)navigationType {
    (void)navigationType;
    [self.tabCoordinator prepareTabForRequest:request webView:webView];
    return YES;
}

- (void)webViewDidStartLoad:(id)webView {
    if (webView == self.webview) {
        [self.remoteInputController cancelHover];
        if (self.webview.scrollHistory.coveringGridRecovery) {
            [self.remoteInputController cancelHeldPress];
            [self.remoteInputController stopManualScrollInertia];
        }
    }
    [[webView youTubePlayer] removeFromSuperview];
    [self.tabCoordinator webViewDidStartLoad:webView];
    if (webView == self.webview) {
        [self exitVideoMode];
        [self browserTabCoordinatorRefreshControls];
    }
}

- (void)webViewDidChangeBlockedAdCount:(BrowserWebView *)webView {
    if (webView == self.webview) [self.tvBar updateBlockedAdCount:webView.blockedAdCount];
}

- (void)refreshTabIcon:(BrowserWebView *)webView {
    NSURL *page = webView.pageURL;
    BrowserTabViewModel *tab = [self.tabCoordinator tabForWebView:webView];
    if (!tab || !page) return;
    __weak BrowserTabViewModel *weakTab = tab;
    __weak BrowserTVBar *bar = self.tvBar;
    dispatch_block_t changed = ^{
        if (weakTab) [bar updateIconForTab:weakTab];
    };
    // Clear the previous site's icon as soon as the new page commits.
    [tab updateIconForPage:page declaredURL:nil onChange:changed];
    if (webView.isLoading || !page.host.length) return;
    __weak BrowserWebView *source = webView;
    [webView resolvePageIconURL:^(NSURL *url) {
        if (url && [source.pageURL isEqual:page]) {
            [weakTab updateIconForPage:page declaredURL:url onChange:changed];
        }
    }];
}

- (void)webViewDidChangeTitle:(BrowserWebView *)webView {
    BrowserTabViewModel *tab = [self.tabCoordinator tabForWebView:webView];
    if (!tab || [webView.pageURL.absoluteString isEqual:@"about:blank"]) return;
    NSString *name = webView.title.length ? webView.title : @"New Tab";
    if ([tab.title isEqual:name]) return;
    // A title change must not rebuild the toolbar or restart playback.
    tab.title = name;
    [self.tvBar updateTitleForTab:tab];
    if (self.tabOverviewController.visible) {
        [self.tabOverviewController updateCardAtIndex:[self.viewModel.tabs indexOfObjectIdenticalTo:tab]];
    }
}

- (void)webViewDidChangePageURL:(BrowserWebView *)webView {
    if (webView == self.webview) {
        [self.remoteInputController cancelHover];
        [self.tvBar updateYouTubeColumnsForURL:webView.pageURL];
    }
    BrowserTabViewModel *tab = [self.tabCoordinator tabForWebView:webView];
    if (!tab) return;
    if (!webView.isLoading) tab.URLString = webView.pageURL.absoluteString;
    [self refreshTabIcon:webView];
    NSURLRequest *request = BrowserYouTubePlayerRequest(webView.pageURL, NSBundle.mainBundle.bundleIdentifier);
    if (!request && !webView.youTubePlayer && !BrowserYouTubeIsListURL(webView.pageURL)) return;
    if (!request || (webView.youTubePlayer && ![webView.youTubePlayer.navigationURL isEqual:request.URL])) {
        if (webView == self.videoWebView) [self exitVideoMode];
        [webView.youTubePlayer removeFromSuperview];
    }
    if (webView == self.webview) [self scheduleYouTubePlayerForActivePage];
}

- (void)webViewDidFinishLoad:(id)webView {
    [self.tabCoordinator webViewDidFinishLoad:webView];
    [self refreshTabIcon:webView];
    [self browserTabCoordinatorRefreshControls];
    if ((NSUInteger)self.previewIndex < self.viewModel.tabs.count &&
        self.viewModel.tabs[self.previewIndex] == [self.tabCoordinator tabForWebView:webView]) {
        [self previewTab:self.previewIndex];
    }
    if (self.tabOverviewController.visible) {
        BrowserTabViewModel *tab = [self.tabCoordinator tabForWebView:webView];
        NSInteger tabIndex = tab != nil ? [self.viewModel.tabs indexOfObject:tab] : NSNotFound;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.tabOverviewController.visible) {
                return;
            }
            if (tabIndex != NSNotFound) {
                [self.tabOverviewController updateCardAtIndex:tabIndex];
            } else {
                [self.tabOverviewController reload];
            }
        });
    }
}

- (void)webView:(id)webView didFailLoadWithError:(NSError *)error {
    BrowserTabViewModel *tab = [self.tabCoordinator tabForWebView:webView];
    if (tab == nil) {
        return;
    }

    NSURL *failingURL = error.userInfo[NSURLErrorFailingURLErrorKey];
    NSURLRequest *currentRequest = [webView request];
    NSString *currentRequestURLString = currentRequest.URL.absoluteString ?: @"";
    if (failingURL != nil &&
        currentRequestURLString.length > 0 &&
        ![failingURL.absoluteString isEqualToString:currentRequestURLString]) {
        return;
    }

    [self browserTabCoordinatorRefreshControls];
    if (tab != self.tabCoordinator.activeTab) {
        return;
    }
    if ([self.navigationService shouldIgnoreLoadError:error]) {
        return;
    }

    if (self.presentedViewController) return;
    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"Could Not Load Webpage"
                                                                             message:error.localizedDescription
                                                                      preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    if (tab.requestURL.length > 1 && ![error.domain isEqualToString:BrowserContentProcessErrorDomain]) {
        [alertController addAction:[UIAlertAction actionWithTitle:@"Search for This Address"
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            NSURLRequest *searchRequest = [weakSelf.navigationService searchRequestForFailedRequestURLString:tab.requestURL];
            if (searchRequest != nil) {
                [weakSelf.webview loadRequest:searchRequest];
            }
        }]];
    }
    if (self.webview.request != nil && self.webview.request.URL.absoluteString.length > 0) {
        [alertController addAction:[UIAlertAction actionWithTitle:@"Reload Page"
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            weakSelf.tabCoordinator.previousURL = @"";
            [weakSelf.webview reload];
        }]];
    } else {
        [alertController addAction:[UIAlertAction actionWithTitle:@"Enter a URL or Search"
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            [weakSelf showSearch:NO dictation:NO];
        }]];
    }
    [alertController addAction:[UIAlertAction actionWithTitle:nil style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alertController animated:YES completion:nil];
}

#pragma mark - Presses / Touches

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    [self.remoteInputController handlePressesBegan:presses withEvent:event];
    // We handle both Back and hold-Back on release. Passing the initial press
    // up the responder chain also lets tvOS dismiss the app on a web page.
    if (presses.anyObject.type == UIPressTypeMenu && !self.presentedViewController) return;
    [super pressesBegan:presses withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    [self.remoteInputController cancelHeldPress];
    [super pressesCancelled:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if ([self.remoteInputController handlePressesEnded:presses withEvent:event]) {
        return;
    }
    [super pressesEnded:presses withEvent:event];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if ([self.remoteInputController handleTouchesBegan:touches withEvent:event]) {
        return;
    }
    [super touchesBegan:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if ([self.remoteInputController handleTouchesMoved:touches withEvent:event]) {
        return;
    }
    [super touchesMoved:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)touches;
    (void)event;
    [self.remoteInputController handleTouchesEnded];
    [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)touches;
    (void)event;
    [self.remoteInputController handleTouchesEnded];
    [super touchesCancelled:touches withEvent:event];
}

@end
