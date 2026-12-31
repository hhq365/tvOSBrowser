#import "BrowserTVBar.h"
#import "BrowserTabViewModel.h"
#import "BrowserYouTubePlayer.h"

static UIColor *BarColor(uint32_t rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0
                           green:((rgb >> 8) & 255) / 255.0
                            blue:(rgb & 255) / 255.0 alpha:1];
}

// Draw both states at the screen's native scale and tint them with the button.
static UIImage *AdBlockIcon(BOOL enabled) {
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(64, 62)];
    UIImage *image = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        NSMutableParagraphStyle *center = [NSMutableParagraphStyle new];
        center.alignment = NSTextAlignmentCenter;
        [@"ads" drawInRect:CGRectMake(0, -4, 64, 44) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:37 weight:UIFontWeightRegular],
            NSParagraphStyleAttributeName: center
        }];
        UIBezierPath *slash = [UIBezierPath bezierPath];
        [slash moveToPoint:CGPointMake(2, 37)];
        [slash addLineToPoint:CGPointMake(61, 1.5)];
        slash.lineWidth = 3;
        [slash stroke];
        [(enabled ? @"ON" : @"OFF") drawInRect:CGRectMake(0, 38, 64, 24) withAttributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:20 weight:UIFontWeightHeavy],
            NSParagraphStyleAttributeName: center
        }];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// Keep dimmed actions in the focus order so navigation distances stay stable.
@interface BrowserTVButton : UIButton
@property (nonatomic, copy) NSString *action;
@property (nonatomic, copy) NSString *tabID;
@property (nonatomic) NSInteger tabIndex;
@property (nonatomic) BOOL unavailable;
@property (nonatomic) BOOL dimmedHistoryArrow;
@property (nonatomic) BOOL currentTab;
@property (nonatomic) BOOL shortcut;
@property (nonatomic) BOOL blockingAds;
@property (nonatomic) UIView *divider;
- (void)applyAppearance;
@end

@implementation BrowserTVButton

- (BOOL)canBecomeFocused {
    return !self.hidden && self.enabled;
}

- (NSString *)shortcutHintText {
    if ([self.action isEqualToString:@"youtubeColumns"]) {
        return [NSString stringWithFormat:@"Video columns · %@", self.accessibilityValue];
    }
    return self.accessibilityLabel;
}

- (void)applyAppearance {
    BOOL focused = self.isFocused;
    CGFloat opacity = self.unavailable ? (self.shortcut ? 0.38 : 0.4) : 1;
    if (self.dimmedHistoryArrow) opacity = 0.4;
    if (self.shortcut) {
        self.transform = focused ? CGAffineTransformMakeScale(1.10, 1.10) : CGAffineTransformIdentity;
        self.backgroundColor = focused ? BarColor(0xF2F8FF) : UIColor.clearColor;
        self.layer.zPosition = focused ? 1 : 0;
        UIColor *color = focused ? BarColor(0x102332) : BarColor(0xF4F7FA);
        if ([self.action isEqualToString:@"ads"]) {
            color = self.blockingAds ? BarColor(focused ? 0x067947 : 0x59E6A0) :
                                    BarColor(focused ? 0x4D5967 : 0xACB3BB);
        }
        self.tintColor = [color colorWithAlphaComponent:opacity];
        return;
    }
    self.backgroundColor = focused ? BarColor(0x003E4F) :
        (self.currentTab || !self.tabID ? BarColor(0x1B1B1B) : BarColor(0x272727));
    self.layer.borderColor = BarColor(focused ? 0xA5D0FF : 0x5A5A5A).CGColor;
    self.layer.borderWidth = focused ? 4 : (self.tabID ? 1 : 0);
    self.tintColor = [BarColor(self.currentTab || focused ? 0xA5D0FF : 0xF8F9FA)
                      colorWithAlphaComponent:opacity];
    self.divider.alpha = focused ? 0 : 1;
}

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context
       withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    [super didUpdateFocusInContext:context withAnimationCoordinator:coordinator];
    [coordinator addCoordinatedAnimations:^{ [self applyAppearance]; } completion:nil];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = CGRectGetHeight(self.bounds);
    self.divider.frame = CGRectMake(0, height * 0.23, 1, height * 0.54);
    CGFloat width = CGRectGetWidth(self.bounds);
    if ([self.action isEqualToString:@"tab"]) {
        self.imageView.frame = CGRectMake(18, (height - 32) / 2, 32, 32);
        self.titleLabel.frame = CGRectMake(64, 0, MAX(0, width - 78), height);
    } else if ([self.action isEqualToString:@"address"]) {
        self.titleLabel.frame = CGRectMake(22, 0, MAX(0, width - 87), height);
    }
}

@end

@interface BrowserTVBar ()
@property (nonatomic) UIView *topBar;
@property (nonatomic) UIScrollView *tabStrip;
@property (nonatomic) BOOL revealActiveTab;
@property (nonatomic) UIView *quickBar;
@property (nonatomic) UILabel *zoomLabel;
@property (nonatomic) UILabel *adBadge;
@property (nonatomic) UIImage *adsOnIcon;
@property (nonatomic) UIImage *adsOffIcon;
@property (nonatomic) UILabel *shortcutHint;
@property (nonatomic) NSArray<NSString *> *shortcuts;
@property (nonatomic) UIFocusGuide *toShortcuts;
@property (nonatomic) UIFocusGuide *toTabs;
@property (nonatomic, weak) BrowserTVButton *lastShortcut;
@property (nonatomic) NSDictionary<NSString *, BrowserTVButton *> *buttons;
@property (nonatomic) NSArray<NSArray<NSString *> *> *groups;
@property (nonatomic) NSArray<BrowserTabViewModel *> *tabs;
@property (nonatomic) NSArray<BrowserTVButton *> *tabButtons;
@property (nonatomic) UIImage *fallbackIcon;
@property (nonatomic) UIActivityIndicatorView *spinner;
@property (nonatomic) UIFocusGuide *stripGuide;
@property (nonatomic) NSLayoutConstraint *stripGuideStart;
@property (nonatomic) NSInteger activeIndex;
@property (nonatomic, copy) NSString *address;
@property (nonatomic, weak) BrowserTVButton *lastFocused;
@property (nonatomic, weak) BrowserTVButton *focusTarget;
@property (nonatomic) BrowserTVButton *previewTarget;
@property (nonatomic) BOOL previewVisible;
@end

@implementation BrowserTVBar

+ (NSArray<NSString *> *)hiddenActions {
    return [NSUserDefaults.standardUserDefaults stringArrayForKey:@"TVBarHiddenActions"] ?:
        @[@"find"];
}

+ (NSArray<NSString *> *)topActions {
    return @[@"history", @"bookmarks", @"downloads", @"settings", @"site", @"bookmark", @"videos", @"find"];
}

+ (NSUInteger)topActionCount {
    return self.topActions.count;
}

+ (NSArray<NSString *> *)actionOrder {
    NSArray *bottom = @[@"back", @"forward", @"reload", @"home"];
    NSArray *standard = [self.topActions arrayByAddingObjectsFromArray:bottom];
    NSArray *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"TVBarOrder"];
    if (saved.count != standard.count || ![[NSSet setWithArray:saved] isEqualToSet:[NSSet setWithArray:standard]]) return standard;
    // Keep the user's relative order when migrating a single toolbar to two rows.
    NSPredicate *isBottom = [NSPredicate predicateWithFormat:@"SELF IN %@", bottom];
    return [[saved filteredArrayUsingPredicate:[NSCompoundPredicate notPredicateWithSubpredicate:isBottom]]
            arrayByAddingObjectsFromArray:[saved filteredArrayUsingPredicate:isBottom]];
}

+ (void)saveActionOrder:(NSArray<NSString *> *)order {
    [NSUserDefaults.standardUserDefaults setObject:order forKey:@"TVBarOrder"];
}

- (CGFloat)barHeight {
    return 210;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _topBar = [UIView new];
    _topBar.backgroundColor = [BarColor(0x24272B) colorWithAlphaComponent:0.98];
    _topBar.layer.shadowOpacity = 0.24;
    _topBar.layer.shadowRadius = 12;
    _topBar.layer.shadowOffset = CGSizeMake(0, 6);
    [self addSubview:_topBar];
    _tabStrip = [UIScrollView new];
    _tabStrip.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _tabStrip.showsHorizontalScrollIndicator = NO;
    _tabStrip.bounces = NO;
    [_topBar addSubview:_tabStrip];
    _quickBar = [UIView new];
    _quickBar.layer.cornerRadius = 30;
    _quickBar.layer.cornerCurve = kCACornerCurveContinuous;
    _quickBar.backgroundColor = [BarColor(0x121921) colorWithAlphaComponent:0.94];
    _quickBar.layer.borderWidth = 1;
    _quickBar.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.21].CGColor;
    _quickBar.layer.shadowOpacity = 0.36;
    _quickBar.layer.shadowRadius = 22;
    _quickBar.layer.shadowOffset = CGSizeMake(0, 8);
    [self addSubview:_quickBar];
    _zoomLabel = [UILabel new];
    _zoomLabel.textAlignment = NSTextAlignmentCenter;
    _zoomLabel.textColor = BarColor(0xD5E2EF);
    _zoomLabel.font = [UIFont monospacedDigitSystemFontOfSize:27 weight:UIFontWeightSemibold];
    _zoomLabel.accessibilityIdentifier = @"TVBar.zoomPercent";
    [_quickBar addSubview:_zoomLabel];
    _adBadge = [UILabel new];
    _adBadge.hidden = YES;
    _adBadge.isAccessibilityElement = NO;
    _adBadge.textAlignment = NSTextAlignmentCenter;
    _adBadge.font = [UIFont monospacedDigitSystemFontOfSize:22 weight:UIFontWeightSemibold];
    _adBadge.adjustsFontSizeToFitWidth = YES;
    _adBadge.backgroundColor = BarColor(0xE4EAF0);
    _adBadge.textColor = BarColor(0x16212C);
    _adBadge.layer.borderColor = BarColor(0x657281).CGColor;
    _adBadge.layer.borderWidth = 1.5;
    _adBadge.layer.cornerRadius = 17;
    _adBadge.layer.zPosition = 2;
    _adBadge.clipsToBounds = YES;
    [_quickBar addSubview:_adBadge];
    _shortcutHint = [UILabel new];
    _shortcutHint.backgroundColor = [BarColor(0x121921) colorWithAlphaComponent:0.92];
    _shortcutHint.textColor = UIColor.whiteColor;
    _shortcutHint.font = [UIFont systemFontOfSize:25 weight:UIFontWeightMedium];
    _shortcutHint.textAlignment = NSTextAlignmentCenter;
    _shortcutHint.layer.cornerRadius = 15;
    _shortcutHint.clipsToBounds = YES;
    _shortcutHint.hidden = YES;
    [_quickBar addSubview:_shortcutHint];
    _activeIndex = NSNotFound;
    NSDictionary *items = @{
        @"closeApp": @[@"xmark", @"Close app"], @"voice": @[@"mic.fill", @"Dictate a search"],
        @"closeTab": @[@"xmark", @"Close current tab"], @"back": @[@"arrow.left", @"Back"],
        @"zoomIn": @[@"plus.magnifyingglass", @"Zoom in"], @"zoomOut": @[@"minus.magnifyingglass", @"Zoom out"],
        @"youtubeColumns": @[@"square.grid.3x2", @"YouTube video columns"],
        @"ads": @[@"", @"Block ads"],
        @"fullscreen": @[@"arrow.up.left.and.arrow.down.right", @"Full screen"],
        @"forward": @[@"arrow.right", @"Forward"], @"reload": @[@"arrow.clockwise", @"Reload"],
        @"home": @[@"house", @"Home"], @"site": @[@"slider.horizontal.3", @"Site settings"],
        @"address": @[@"", @"Search or enter address"], @"bookmark": @[@"star", @"Bookmark this page"],
        @"videos": @[@"play.rectangle", @"Page videos"], @"bookmarks": @[@"book", @"Bookmarks"],
        @"downloads": @[@"arrow.down.circle", @"Downloads"], @"history": @[@"clock", @"History"],
        @"find": @[@"magnifyingglass", @"Find in page"], @"settings": @[@"gearshape", @"Settings"],
        @"more": @[@"ellipsis", @"More options"], @"newTab": @[@"plus", @"New tab"]
    };
    NSMutableDictionary *buttons = [NSMutableDictionary dictionary];
    for (NSString *key in items) {
        buttons[key] = [self buttonForAction:key icon:items[key][0] label:items[key][1]];
    }
    _buttons = buttons;
    _buttons[@"youtubeColumns"].hidden = YES;
    UILongPressGestureRecognizer *holdClose = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(closeOptions:)];
    holdClose.allowedPressTypes = @[@(UIPressTypeSelect)];
    [_buttons[@"closeTab"] addGestureRecognizer:holdClose];
    _adsOffIcon = AdBlockIcon(NO);
    _adsOnIcon = AdBlockIcon(YES);
    BrowserTVButton *address = _buttons[@"address"];
    address.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    address.titleLabel.font = [UIFont systemFontOfSize:32 weight:UIFontWeightRegular];
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.color = BarColor(0xA5D0FF);
    [address addSubview:_spinner];

    // Down from a button beyond the last tab should still enter the tab strip.
    _stripGuide = [UIFocusGuide new];
    [_topBar addLayoutGuide:_stripGuide];
    _stripGuideStart = [_stripGuide.leadingAnchor constraintEqualToAnchor:_topBar.leadingAnchor];
    // Two guides bridge the empty page even if a tab and the dock don't overlap.
    _toShortcuts = [UIFocusGuide new];
    _toTabs = [UIFocusGuide new];
    [self addLayoutGuide:_toShortcuts];
    [self addLayoutGuide:_toTabs];
    [NSLayoutConstraint activateConstraints:@[
        _stripGuideStart,
        [_stripGuide.trailingAnchor constraintEqualToAnchor:_topBar.trailingAnchor],
        [_stripGuide.topAnchor constraintEqualToAnchor:_topBar.topAnchor constant:132],
        [_stripGuide.heightAnchor constraintEqualToConstant:78],
        [_toShortcuts.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_toShortcuts.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_toShortcuts.topAnchor constraintEqualToAnchor:_topBar.bottomAnchor constant:8],
        [_toShortcuts.heightAnchor constraintEqualToConstant:40],
        [_toTabs.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_toTabs.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_toTabs.bottomAnchor constraintEqualToAnchor:_quickBar.topAnchor constant:-8],
        [_toTabs.heightAnchor constraintEqualToConstant:40]
    ]];
    [self prepareToOpen];
    return self;
}

- (BrowserTVButton *)buttonForAction:(NSString *)action icon:(NSString *)icon label:(NSString *)label {
    BrowserTVButton *button = [BrowserTVButton buttonWithType:UIButtonTypeCustom];
    button.action = action;
    button.tabIndex = NSNotFound;
    button.accessibilityLabel = label;
    button.accessibilityIdentifier = [@"TVBar." stringByAppendingString:action];
    button.layer.cornerRadius = 12;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.divider = [UIView new];
    button.divider.backgroundColor = BarColor(0x4E4E4E);
    button.divider.userInteractionEnabled = NO;
    button.divider.hidden = YES;
    [button addSubview:button.divider];
    if (icon.length) {
        UIImageSymbolConfiguration *style = [UIImageSymbolConfiguration configurationWithPointSize:34
                                                                                           weight:UIImageSymbolWeightMedium];
        [button setImage:[UIImage systemImageNamed:icon withConfiguration:style] forState:UIControlStateNormal];
    }
    [button addTarget:self action:@selector(activate:) forControlEvents:UIControlEventPrimaryActionTriggered];
    [button applyAppearance];
    UIView *row = [action isEqual:@"tab"] || [action isEqual:@"newTab"] ? self.tabStrip : self.topBar;
    [row addSubview:button];
    return button;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width <= 0) return;
    self.topBar.bounds = CGRectMake(0, 0, width, self.barHeight);
    self.topBar.center = CGPointMake(width/2, self.barHeight/2);
    [self layoutShortcuts];
    CGFloat inset = width * 0.03, gutter = 22;
    CGFloat available = width - 2 * inset;
    NSMutableArray *groups = [NSMutableArray array];
    NSInteger icons = 0;
    for (NSArray *keys in self.groups) {
        NSMutableArray *group = [NSMutableArray array];
        for (NSString *key in keys) {
            if (!self.buttons[key].hidden) [group addObject:self.buttons[key]];
        }
        if (group.count) [groups addObject:group];
        icons += group.count;
    }
    icons--; // The address fills the remaining width.
    CGFloat controlsWidth = available - (groups.count - 1) * gutter;
    CGFloat segment = MIN(100, floor(controlsWidth * 0.73 / icons));
    CGFloat x = inset;
    for (NSArray *group in groups) {
        for (BrowserTVButton *button in group) {
            CGFloat w = button == self.buttons[@"address"] ? controlsWidth - icons * segment : segment;
            button.frame = CGRectMake(x, 24, w, 84);
            BOOL first = button == group.firstObject;
            button.layer.maskedCorners = (first ? kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner : 0) |
                (button == group.lastObject ? kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner : 0);
            button.divider.hidden = first;
            x += w;
        }
        x += gutter;
    }
    self.spinner.center = CGPointMake(CGRectGetWidth(self.buttons[@"address"].bounds) - 34, 42);

    // Keep titles readable. tvOS scrolls the focused tab and the + button into view.
    self.tabStrip.frame = CGRectMake(inset, 132, available, 78);
    CGFloat tabWidth = MAX(230, MIN(400, floor((available - 80) / MAX(1, self.tabs.count)) - 10));
    x = 0;
    for (BrowserTVButton *button in self.tabButtons) {
        button.frame = CGRectMake(x, 0, tabWidth, 78);
        x += tabWidth + 10;
    }
    self.buttons[@"newTab"].frame = CGRectMake(x, 0, 80, 78);
    self.tabStrip.contentSize = CGSizeMake(x + 80, 78);
    // Opening the toolbar can focus the address while the active tab is offscreen.
    if (self.revealActiveTab) {
        self.revealActiveTab = NO;
        CGRect visible = self.activeTabButton.frame;
        if (self.activeTabButton == self.tabButtons.lastObject) {
            visible = CGRectUnion(visible, self.buttons[@"newTab"].frame);
        }
        [self.tabStrip scrollRectToVisible:visible animated:NO];
    }
    CGFloat end = inset + MIN(available, x + 80);
    if (self.stripGuideStart.constant != end) self.stripGuideStart.constant = end;
}

- (void)layoutShortcuts {
    CGFloat x = 14, height = 80;
    for (NSString *key in self.shortcuts) {
        BrowserTVButton *button = self.buttons[key];
        if (button.hidden) continue;
        CGFloat w = 90;
        button.bounds = CGRectMake(0, 0, w, height);
        button.center = CGPointMake(x + w/2, 14 + height/2);
        if ([key isEqualToString:@"ads"] && !self.adBadge.hidden) {
            CGFloat width = MIN(w, MAX(34, ceil(self.adBadge.intrinsicContentSize.width) + 14));
            self.adBadge.frame = CGRectMake(x + w + 12 - width, -9, width, 34);
        }
        x += w + 10;
        if ([key isEqualToString:@"zoomIn"]) {
            self.zoomLabel.frame = CGRectMake(x, 14, 88, height);
            x += 98;
        }
    }
    CGFloat trayWidth = x + 4;
    self.quickBar.bounds = CGRectMake(0, 0, trayWidth, height + 28);
    self.quickBar.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetHeight(self.bounds) -
        MAX(42, self.safeAreaInsets.bottom) - (height + 28)/2);
    CGFloat hintWidth = MIN(trayWidth, ceil(self.shortcutHint.intrinsicContentSize.width) + 44);
    self.shortcutHint.frame = CGRectMake((trayWidth - hintWidth)/2, -66, hintWidth, 52);
}

- (void)setBarsVisible:(BOOL)visible {
    self.topBar.transform = visible ? CGAffineTransformIdentity : CGAffineTransformMakeTranslation(0, -self.barHeight);
    self.quickBar.transform = visible ? CGAffineTransformIdentity : CGAffineTransformMakeTranslation(0, 250);
}

- (void)prepareToOpen {
    self.revealActiveTab = YES;
    NSArray *order = [BrowserTVBar actionOrder];
    self.groups = @[@[@"closeApp"], [@[@"voice"] arrayByAddingObjectsFromArray:[order subarrayWithRange:NSMakeRange(0, 4)]],
                    @[order[4], @"address", order[5]],
                    [[order subarrayWithRange:NSMakeRange(6, BrowserTVBar.topActionCount - 6)] arrayByAddingObject:@"more"]];
    NSArray *nav = [order subarrayWithRange:NSMakeRange(BrowserTVBar.topActionCount, 3)];
    self.shortcuts = [[@[@"closeTab"] arrayByAddingObjectsFromArray:nav]
                      arrayByAddingObjectsFromArray:@[@"zoomIn", @"zoomOut", @"youtubeColumns", @"ads", @"fullscreen", order.lastObject]];
    NSArray *hidden = [BrowserTVBar hiddenActions];
    for (NSString *key in self.buttons) {
        BrowserTVButton *button = self.buttons[key];
        if (![key isEqualToString:@"youtubeColumns"]) button.hidden = [hidden containsObject:key] && [order containsObject:key];
        if ([self.shortcuts containsObject:key] && !button.shortcut) {
            button.shortcut = YES;
            button.layer.cornerRadius = 19;
            [self.quickBar addSubview:button];
            [button applyAppearance];
        }
    }
    [self updateShortcutGuide];
    NSString *initial = [NSUserDefaults.standardUserDefaults stringForKey:@"TVBarInitialFocus"];
    self.focusTarget = [initial isEqualToString:@"last"] ? self.lastFocused :
        self.buttons[[initial isEqualToString:@"back"] ? @"back" : @"address"];
    [self setNeedsLayout];
}

- (void)updateShortcutGuide {
    BrowserTVButton *target = self.lastShortcut;
    if (!target || target.hidden) target = self.buttons[@"back"];
    self.toShortcuts.preferredFocusEnvironments = @[target.hidden ? self.buttons[@"zoomIn"] : target];
}

- (void)updateYouTubeColumnsForURL:(NSURL *)url {
    BrowserTVButton *button = self.buttons[@"youtubeColumns"];
    BOOL hidden = !BrowserYouTubeIsGridURL(url);
    if (button.hidden != hidden) {
        button.hidden = hidden;
        if (hidden && self.focusTarget == button) {
            self.focusTarget = self.buttons[@"zoomOut"];
            self.lastShortcut = self.focusTarget;
            [self setNeedsFocusUpdate];
        }
        [self updateShortcutGuide];
        [self setNeedsLayout];
    }
    if (!hidden) {
        NSInteger count = BrowserYouTubeColumnCount();
        button.accessibilityValue = count ? @(count).stringValue : @"Auto";
    }
}

- (UIView *)preferredItem {
    return self.focusTarget && !self.focusTarget.hidden ? self.focusTarget : self.buttons[@"address"];
}

- (NSArray<id<UIFocusEnvironment>> *)preferredFocusEnvironments {
    return @[self.preferredItem];
}

- (BrowserTVButton *)activeTabButton {
    return (NSUInteger)self.activeIndex < self.tabButtons.count ?
        self.tabButtons[self.activeIndex] : self.buttons[@"newTab"];
}

- (void)focusTabs {
    self.focusTarget = self.activeTabButton;
    [self setNeedsFocusUpdate];
    [self updateFocusIfNeeded];
}

- (BrowserTVButton *)createTab {
    BrowserTVButton *button = [self buttonForAction:@"tab" icon:nil label:nil];
    button.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    button.imageView.contentMode = UIViewContentModeScaleAspectFit;
    button.titleLabel.font = [UIFont systemFontOfSize:28 weight:UIFontWeightMedium];
    button.accessibilityHint = @"Hold Select for tab options. Press Down for page controls.";
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(tabOptions:)];
    hold.allowedPressTypes = @[@(UIPressTypeSelect)];
    [button addGestureRecognizer:hold];
    return button;
}

- (void)updateIconForTab:(BrowserTabViewModel *)tab {
    NSUInteger index = [self.tabs indexOfObjectIdenticalTo:tab];
    if (index >= self.tabButtons.count) return;
    UIImage *icon = [tab.URLString isEqual:@"about:blank"] ? [UIImage imageNamed:@"TVBroHome"] : tab.siteIcon;
    if (!self.fallbackIcon) self.fallbackIcon = [UIImage systemImageNamed:@"globe"];
    [self.tabButtons[index] setImage:icon ?: self.fallbackIcon forState:UIControlStateNormal];
}

- (void)updateTitleForTab:(BrowserTabViewModel *)tab {
    NSUInteger index = [self.tabs indexOfObjectIdenticalTo:tab];
    if (index >= self.tabButtons.count) return;
    NSString *name = tab.title.length ? tab.title : @"New tab";
    BrowserTVButton *button = self.tabButtons[index];
    [button setTitle:name forState:UIControlStateNormal];
    button.accessibilityLabel = name;
    if (button.currentTab) self.buttons[@"closeTab"].accessibilityValue = name;
}

- (void)updateWithTabs:(NSArray<BrowserTabViewModel *> *)tabs
           activeIndex:(NSInteger)index
               address:(NSString *)address
               loading:(BOOL)loading
           zoomPercent:(NSInteger)zoom
            adBlocking:(BOOL)adBlocking
        blockedAdCount:(NSUInteger)count {
    // Reuse by model identity so loading a title or reordering a tab never steals focus.
    if (self.activeIndex != index || ![self.tabs isEqualToArray:tabs]) {
        [self endPreview];
        self.revealActiveTab = YES;
    }
    NSMutableArray *titles = [NSMutableArray array];
    for (NSUInteger i = 0; i < tabs.count; i++) {
        BrowserTabViewModel *tab = tabs[i];
        NSUInteger old = [self.tabs indexOfObjectIdenticalTo:tab];
        BrowserTVButton *title = old < self.tabButtons.count ? self.tabButtons[old] : [self createTab];
        [title setTitleColor:BarColor(i == index ? 0xA5D0FF : 0xF8F9FA) forState:UIControlStateNormal];
        title.accessibilityTraits = UIAccessibilityTraitButton | (i == index ? UIAccessibilityTraitSelected : 0);
        title.tabIndex = i;
        title.tabID = tab.identifier;
        title.currentTab = i == index;
        [title applyAppearance];
        [titles addObject:title];
    }
    BrowserTVButton *previousTarget = self.focusTarget;
    for (BrowserTVButton *button in self.tabButtons) {
        if (![titles containsObject:button]) [button removeFromSuperview];
    }
    self.tabs = tabs.copy;
    self.activeIndex = index;
    self.tabButtons = titles;
    self.buttons[@"closeTab"].accessibilityValue = nil;
    for (BrowserTabViewModel *tab in tabs) {
        [self updateTitleForTab:tab];
        [self updateIconForTab:tab];
    }
    self.buttons[@"closeTab"].accessibilityHint = tabs.count > 1 ? @"Hold Select to close other tabs." : nil;
    self.stripGuide.preferredFocusEnvironments = @[self.activeTabButton];
    self.toTabs.preferredFocusEnvironments = @[self.activeTabButton];
    if (previousTarget && !previousTarget.superview) {
        self.focusTarget = self.activeTabButton;
        self.lastFocused = self.focusTarget;
        [self setNeedsFocusUpdate];
    }

    self.address = address;
    [self updateAddress];
    self.buttons[@"zoomIn"].unavailable = !address.length || zoom >= 200;
    self.buttons[@"zoomOut"].unavailable = !address.length || zoom <= 50;
    self.buttons[@"fullscreen"].unavailable = !address.length;
    self.zoomLabel.text = [NSString stringWithFormat:@"%ld%%", (long)zoom];
    self.zoomLabel.alpha = address.length ? 1 : 0.5;
    BrowserTVButton *ads = self.buttons[@"ads"];
    ads.blockingAds = adBlocking;
    // Focused buttons resolve a different compound state on tvOS.
    [ads setImage:adBlocking ? self.adsOnIcon : self.adsOffIcon forState:UIControlStateNormal];
    NSURL *url = [NSURL URLWithString:address];
    [self updateYouTubeColumnsForURL:url];
    NSString *host = url.host;
    ads.accessibilityLabel = host.length ? [@"Block ads on " stringByAppendingString:host] : @"Ad blocking settings";
    [self updateBlockedAdCount:count];
    BOOL saved = NO;
    for (NSArray *entry in [NSUserDefaults.standardUserDefaults arrayForKey:@"FAVORITES"]) {
        if ([entry isKindOfClass:NSArray.class] && [entry.firstObject isEqual:address]) {
            saved = YES;
            break;
        }
    }
    BrowserTVButton *star = self.buttons[@"bookmark"];
    star.accessibilityLabel = !address.length ? @"Bookmarks" : (saved ? @"Edit bookmark" : @"Bookmark this page");
    [star setImage:[UIImage systemImageNamed:saved ? @"star.fill" : @"star"
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:34 weight:UIImageSymbolWeightMedium]]
          forState:UIControlStateNormal];
    BrowserTVButton *reload = self.buttons[@"reload"];
    reload.accessibilityLabel = loading ? @"Stop loading" : @"Reload";
    [reload setImage:[UIImage systemImageNamed:loading ? @"xmark" : @"arrow.clockwise"
                             withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:34 weight:UIImageSymbolWeightMedium]]
            forState:UIControlStateNormal];
    if (loading) [self.spinner startAnimating];
    else [self.spinner stopAnimating];
    for (NSString *key in self.shortcuts) [self.buttons[key] applyAppearance];
    if (self.lastShortcut.focused) self.shortcutHint.text = self.lastShortcut.shortcutHintText;
    [self setNeedsLayout];
}

// Keep the same focus path and dispatch every press to history, even if
// WebKit has not reported a script-created entry yet.
- (void)updateHistoryWithBack:(BOOL)back forward:(BOOL)forward {
    for (NSString *action in @[@"back", @"forward"]) {
        BrowserTVButton *button = self.buttons[action];
        BOOL dimmed = [action isEqual:@"back"] ? !back : !forward;
        if (button.dimmedHistoryArrow == dimmed) continue;
        button.dimmedHistoryArrow = dimmed;
        button.accessibilityValue = dimmed ? @"Unavailable" : nil;
        [button applyAppearance];
    }
}

- (void)updateBlockedAdCount:(NSUInteger)count {
    BrowserTVButton *ads = self.buttons[@"ads"];
    self.adBadge.hidden = !ads.blockingAds || !count || !self.address.length;
    if (self.adBadge.hidden) {
        ads.accessibilityValue = ads.blockingAds ? @"On" : @"Off";
        return;
    }
    self.adBadge.text = @(count).stringValue;
    ads.accessibilityValue = count == 1 ? @"On, 1 blocked request" :
        [NSString stringWithFormat:@"On, %lu blocked requests", (unsigned long)count];
    [self setNeedsLayout];
}

- (void)updateAddress {
    NSString *value = self.address;
    if (self.previewTarget && (NSUInteger)self.previewTarget.tabIndex < self.tabs.count) {
        BrowserTabViewModel *tab = self.tabs[self.previewTarget.tabIndex];
        value = tab.URLString.length ? tab.URLString : tab.requestURL;
    }
    if ([value isEqual:@"about:blank"]) value = @"";
    BrowserTVButton *button = self.buttons[@"address"];
    [button setTitle:value.length ? value : @"Search or enter address" forState:UIControlStateNormal];
    [button setTitleColor:BarColor(value.length ? 0xF8F9FA : 0xBBBBBB) forState:UIControlStateNormal];
    button.accessibilityValue = value;
}

- (void)activate:(BrowserTVButton *)button {
    if (!self.onAction || button.unavailable) return;
    self.onAction(button.action, button.tabIndex);
}

- (void)tabOptions:(UIGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    BrowserTVButton *tab = (BrowserTVButton *)gesture.view;
    if (tab.isFocused && self.onAction) self.onAction(@"tabMenu", tab.tabIndex);
}

- (void)closeOptions:(UIGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan && gesture.view.focused && self.tabs.count > 1 && self.onAction) {
        self.onAction(@"closeOthers", NSNotFound);
    }
}

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context
       withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    [super didUpdateFocusInContext:context withAnimationCoordinator:coordinator];
    UIView *next = context.nextFocusedView;
    self.shortcutHint.hidden = YES;
    if (![next isKindOfClass:BrowserTVButton.class] || ![next isDescendantOfView:self]) {
        [self endPreview];
        return;
    }
    BrowserTVButton *item = (BrowserTVButton *)next;
    self.lastFocused = item;
    self.focusTarget = item;
    if (item.shortcut) {
        self.lastShortcut = item;
        self.shortcutHint.text = item.shortcutHintText;
        self.shortcutHint.hidden = [item.action isEqualToString:@"ads"];
        [self updateShortcutGuide];
        [self setNeedsLayout];
    }
    if (!item.tabID || item.tabIndex == self.activeIndex) {
        [self endPreview];
        return;
    }
    BrowserTVButton *tab = self.tabButtons[item.tabIndex];
    if (tab == self.previewTarget) return;
    self.previewTarget = tab;
    [self updateAddress];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showPreview) object:nil];
    [self performSelector:@selector(showPreview) withObject:nil afterDelay:0.2];
}

- (void)showPreview {
    if (self.previewTarget && self.onPreview) {
        self.previewVisible = YES;
        self.onPreview(self.previewTarget.tabIndex);
    }
}

- (void)endPreview {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showPreview) object:nil];
    self.previewTarget = nil;
    [self updateAddress];
    BOOL notify = self.previewVisible;
    self.previewVisible = NO;
    if (notify && self.onPreview) self.onPreview(NSNotFound);
}

- (NSArray<UIKeyCommand *> *)keyCommands {
    NSMutableArray *commands = [NSMutableArray array];
    for (NSString *key in @[@"l", @"t", @"w", @"r", @"f", @"d", @"[", @"]"]) {
        [commands addObject:[UIKeyCommand keyCommandWithInput:key modifierFlags:UIKeyModifierCommand
                                                       action:@selector(shortcut:)]];
    }
    return commands;
}

- (void)shortcut:(UIKeyCommand *)command {
    NSDictionary *actions = @{@"l": @"address", @"t": @"newTab", @"w": @"closeTab", @"r": @"reload",
                              @"f": @"find", @"d": @"bookmark", @"[": @"back", @"]": @"forward"};
    NSString *action = actions[command.input];
    if (self.onAction && !self.buttons[action].unavailable) {
        self.onAction(action, NSNotFound);
    }
}

@end
