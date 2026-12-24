#import "BrowserTabViewModel.h"
#import "BrowserTabIconLoader.h"
#import "BrowserYouTubePlayer.h"

static NSURL *DefaultIconURL(NSURL *page) {
    if (!page.host.length || page.user || page.password ||
        ![@[@"https", @"http"] containsObject:page.scheme.lowercaseString]) return nil;
    return [NSURL URLWithString:@"/favicon.ico" relativeToURL:page].absoluteURL;
}

@interface BrowserTabViewModel ()
@property (nonatomic, readwrite) UIImage *siteIcon;
@property (nonatomic) NSData *iconPNG;
@property (nonatomic) NSURL *defaultIconURL;
@property (nonatomic) NSURL *requestedIconURL;
@property (nonatomic) BrowserTabIconLoader *iconLoader;
@end

@implementation BrowserTabViewModel

- (void)dealloc {
    [_iconLoader cancel];
}

- (void)updateIconForPage:(NSURL *)pageURL declaredURL:(NSURL *)iconURL onChange:(dispatch_block_t)onChange {
    NSURL *fallback = DefaultIconURL(pageURL);
    if (![fallback isEqual:self.defaultIconURL]) {
        [self.iconLoader cancel];
        self.iconLoader = nil;
        self.defaultIconURL = fallback;
        self.requestedIconURL = nil;
        self.iconPNG = nil;
        if (self.siteIcon) {
            self.siteIcon = nil;
            onChange();
        }
    }
    if (!fallback || !iconURL || [self.requestedIconURL isEqual:iconURL]) return;
    [self.iconLoader cancel];
    self.requestedIconURL = iconURL;
    self.iconLoader = [BrowserTabIconLoader new];
    __weak typeof(self) weakSelf = self;
    __weak BrowserTabIconLoader *loader = self.iconLoader;
    [self.iconLoader loadURL:iconURL fallbackURL:fallback completion:^(UIImage *image) {
        BrowserTabViewModel *tab = weakSelf;
        if (!tab || !tab.iconLoader || tab.iconLoader != loader) return;
        tab.iconLoader = nil;
        if (!image) {
            tab.requestedIconURL = nil; // Allow a retry when the toolbar is reopened.
            return;
        }
        tab.siteIcon = image;
        tab.iconPNG = UIImagePNGRepresentation(image);
        onChange();
    }];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _identifier = [[[NSUUID UUID] UUIDString] copy];
        _requestURL = @"";
        _previousURL = @"";
        _title = @"New Tab";
        _URLString = @"";
        _savedScrollOffset = CGPointZero;
        _hasSavedScrollOffset = NO;
        _needsScrollRestore = NO;
    }
    return self;
}

- (NSDictionary *)validatedYouTubeResume:(NSDictionary *)record {
    if (![record isKindOfClass:NSDictionary.class]) return nil;
    NSURL *url = [NSURL URLWithString:self.URLString.length ? self.URLString : self.requestURL];
    return BrowserYouTubeResumeSeconds(record, url) > 0 ? record : nil;
}

- (instancetype)initWithSessionRepresentation:(NSDictionary *)sessionRepresentation {
    self = [self init];
    if (self == nil) {
        return nil;
    }
    
    NSString *requestURL = [sessionRepresentation[@"requestURL"] isKindOfClass:[NSString class]] ? sessionRepresentation[@"requestURL"] : @"";
    NSString *previousURL = [sessionRepresentation[@"previousURL"] isKindOfClass:[NSString class]] ? sessionRepresentation[@"previousURL"] : @"";
    NSString *title = [sessionRepresentation[@"title"] isKindOfClass:[NSString class]] ? sessionRepresentation[@"title"] : @"New Tab";
    NSString *URLString = [sessionRepresentation[@"URLString"] isKindOfClass:[NSString class]] ? sessionRepresentation[@"URLString"] : @"";
    NSNumber *scrollOffsetX = [sessionRepresentation[@"scrollOffsetX"] isKindOfClass:[NSNumber class]] ? sessionRepresentation[@"scrollOffsetX"] : nil;
    NSNumber *scrollOffsetY = [sessionRepresentation[@"scrollOffsetY"] isKindOfClass:[NSNumber class]] ? sessionRepresentation[@"scrollOffsetY"] : nil;
    
    self.requestURL = requestURL;
    self.previousURL = previousURL;
    title = BrowserTabPageTitle(title, [NSURL URLWithString:URLString]);
    self.title = title.length > 0 ? title : @"New Tab";
    self.URLString = URLString;
    self.youTubeResume = [self validatedYouTubeResume:sessionRepresentation[@"youTubeResume"]];
    self.defaultIconURL = DefaultIconURL([NSURL URLWithString:URLString]);
    NSData *png = sessionRepresentation[@"siteIcon"];
    if (self.defaultIconURL && [png isKindOfClass:NSData.class] && png.length <= 32768) {
        self.siteIcon = [[UIImage imageWithData:png scale:2] imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        if (self.siteIcon) self.iconPNG = png;
    }
    if (scrollOffsetX != nil && scrollOffsetY != nil) {
        self.savedScrollOffset = CGPointMake(scrollOffsetX.doubleValue, scrollOffsetY.doubleValue);
        self.hasSavedScrollOffset = YES;
        self.needsScrollRestore = YES;
    }
    
    return self;
}

- (NSDictionary *)sessionRepresentation {
    NSMutableDictionary *representation = [NSMutableDictionary dictionary];
    representation[@"requestURL"] = self.requestURL ?: @"";
    representation[@"previousURL"] = self.previousURL ?: @"";
    representation[@"title"] = self.title ?: @"New Tab";
    representation[@"URLString"] = self.URLString ?: @"";
    NSDictionary *resume = [self validatedYouTubeResume:self.youTubeResume];
    if (resume) representation[@"youTubeResume"] = resume;
    if (self.iconPNG && [self.defaultIconURL isEqual:DefaultIconURL([NSURL URLWithString:self.URLString])]) {
        representation[@"siteIcon"] = self.iconPNG;
    }
    if (self.hasSavedScrollOffset) {
        representation[@"scrollOffsetX"] = @(self.savedScrollOffset.x);
        representation[@"scrollOffsetY"] = @(self.savedScrollOffset.y);
    }
    return representation;
}

@end
