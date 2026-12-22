#import "BrowserTVBar.h"
#import "BrowserTabViewModel.h"

static UIColor *BarColor(uint32_t rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0
                           green:((rgb >> 8) & 255) / 255.0
                            blue:(rgb & 255) / 255.0 alpha:1];
}

// Keep dimmed actions in the focus order so navigation distances stay stable.
@interface BrowserTVButton : UIButton
@property (nonatomic, copy) NSString *action;
@property (nonatomic, copy) NSString *tabID;
@property (nonatomic) NSInteger tabIndex;
@property (nonatomic) BOOL unavailable;
@property (nonatomic) BOOL currentTab;
@property (nonatomic) UIView *divider;
- (void)applyAppearance;
@end

@implementation BrowserTVButton

- (BOOL)canBecomeFocused {
    return !self.hidden && self.enabled;
}

- (void)applyAppearance {
    BOOL focused = self.isFocused;
    self.backgroundColor = focused ? BarColor(0x003E4F) :
        (self.currentTab || !self.tabID ? BarColor(0x1B1B1B) : BarColor(0x272727));
    self.layer.borderColor = BarColor(focused ? 0xA5D0FF : 0x5A5A5A).CGColor;
    self.layer.borderWidth = focused ? 4 : (self.tabID ? 1 : 0);
    self.tintColor = [BarColor(self.currentTab || focused ? 0xA5D0FF : 0xF8F9FA)
                      colorWithAlphaComponent:self.unavailable ? 0.4 : 1];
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
@property (nonatomic) NSDictionary<NSString *, BrowserTVButton *> *buttons;
@property (nonatomic) NSArray<NSArray<NSString *> *> *groups;
@property (nonatomic) NSArray<BrowserTabViewModel *> *tabs;
@property (nonatomic) NSArray<BrowserTVButton *> *tabButtons;
@property (nonatomic) NSArray<BrowserTVButton *> *closeButtons;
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
        @[@"history", @"find", @"settings"];
}

+ (NSArray<NSString *> *)actionOrder {
    NSArray *standard = @[@"back", @"forward", @"reload", @"home", @"site", @"bookmark",
                          @"videos", @"bookmarks", @"downloads", @"history", @"find", @"settings"];
    NSArray *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"TVBarOrder"];
    if (saved.count != standard.count || ![[NSSet setWithArray:saved] isEqualToSet:[NSSet setWithArray:standard]]) return standard;
    return saved;
}

+ (void)saveActionOrder:(NSArray<NSString *> *)order {
    [NSUserDefaults.standardUserDefaults setObject:order forKey:@"TVBarOrder"];
}

- (CGFloat)barHeight {
    return 210;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = BarColor(0x272727);
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.layer.shadowOpacity = 0.24;
    self.layer.shadowRadius = 12;
    self.layer.shadowOffset = CGSizeMake(0, 6);
    _activeIndex = NSNotFound;
    NSDictionary *items = @{
        @"menu": @[@"xmark", @"Close bar"], @"back": @[@"arrow.left", @"Back"],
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
    BrowserTVButton *address = _buttons[@"address"];
    address.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    address.titleLabel.font = [UIFont systemFontOfSize:32 weight:UIFontWeightRegular];
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.color = BarColor(0xA5D0FF);
    [address addSubview:_spinner];

    // Down from a button beyond the last tab should still enter the tab strip.
    _stripGuide = [UIFocusGuide new];
    [self addLayoutGuide:_stripGuide];
    _stripGuideStart = [_stripGuide.leadingAnchor constraintEqualToAnchor:self.leadingAnchor];
    [NSLayoutConstraint activateConstraints:@[
        _stripGuideStart,
        [_stripGuide.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_stripGuide.topAnchor constraintEqualToAnchor:self.topAnchor constant:132],
        [_stripGuide.heightAnchor constraintEqualToConstant:78]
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
        BOOL tab = [action isEqualToString:@"tab"] || [action isEqualToString:@"closeTab"];
        UIImageSymbolConfiguration *style = [UIImageSymbolConfiguration configurationWithPointSize:tab ? 26 : 34
                                                                                           weight:UIImageSymbolWeightMedium];
        [button setImage:[UIImage systemImageNamed:icon withConfiguration:style] forState:UIControlStateNormal];
    }
    [button addTarget:self action:@selector(activate:) forControlEvents:UIControlEventPrimaryActionTriggered];
    [button applyAppearance];
    [self addSubview:button];
    return button;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width <= 0) return;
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

    CGFloat tabWidth = MIN(400, floor((available - 80) / MAX(1, self.tabs.count)) - 10);
    x = inset;
    for (NSUInteger i = 0; i < self.tabs.count; i++) {
        self.tabButtons[i].frame = CGRectMake(x, 132, tabWidth - 60, 78);
        self.closeButtons[i].frame = CGRectMake(x + tabWidth - 60, 132, 60, 78);
        x += tabWidth + 10;
    }
    self.buttons[@"newTab"].frame = CGRectMake(x, 132, 80, 78);
    if (self.stripGuideStart.constant != x + 80) self.stripGuideStart.constant = x + 80;
}

- (void)prepareToOpen {
    NSArray *order = [BrowserTVBar actionOrder];
    self.groups = @[@[@"menu"], [order subarrayWithRange:NSMakeRange(0, 4)],
                    @[order[4], @"address", order[5]],
                    [[order subarrayWithRange:NSMakeRange(6, order.count - 6)] arrayByAddingObject:@"more"]];
    NSArray *hidden = [BrowserTVBar hiddenActions];
    for (NSString *key in self.buttons) {
        self.buttons[key].hidden = [hidden containsObject:key] &&
            ![@[@"menu", @"address", @"more", @"newTab"] containsObject:key];
    }
    NSString *initial = [NSUserDefaults.standardUserDefaults stringForKey:@"TVBarInitialFocus"];
    self.focusTarget = [initial isEqualToString:@"last"] ? self.lastFocused :
        self.buttons[[initial isEqualToString:@"back"] ? @"back" : @"address"];
    [self setNeedsLayout];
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
    BrowserTVButton *button = [self buttonForAction:@"tab" icon:@"globe" label:nil];
    button.layer.maskedCorners = kCALayerMinXMinYCorner;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    button.imageView.contentMode = UIViewContentModeScaleAspectFit;
    button.titleLabel.font = [UIFont systemFontOfSize:28 weight:UIFontWeightMedium];
    button.accessibilityHint = @"Hold Select or press Down for tab options.";
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(tabOptions:)];
    hold.allowedPressTypes = @[@(UIPressTypeSelect)];
    [button addGestureRecognizer:hold];
    UITapGestureRecognizer *down = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tabOptions:)];
    down.allowedPressTypes = @[@(UIPressTypeDownArrow)];
    [button addGestureRecognizer:down];
    return button;
}

- (void)updateWithTabs:(NSArray<BrowserTabViewModel *> *)tabs
           activeIndex:(NSInteger)index
               address:(NSString *)address
               canBack:(BOOL)back
            canForward:(BOOL)forward
               loading:(BOOL)loading {
    // Reuse by model identity so loading a title or reordering a tab never steals focus.
    if (self.activeIndex != index || ![self.tabs isEqualToArray:tabs]) [self endPreview];
    NSMutableArray *titles = [NSMutableArray array];
    NSMutableArray *closes = [NSMutableArray array];
    for (NSUInteger i = 0; i < tabs.count; i++) {
        BrowserTabViewModel *tab = tabs[i];
        NSUInteger old = [self.tabs indexOfObjectIdenticalTo:tab];
        BOOL existing = old < self.tabButtons.count;
        BrowserTVButton *title = existing ? self.tabButtons[old] : [self createTab];
        BrowserTVButton *close = existing ? self.closeButtons[old] :
            [self buttonForAction:@"closeTab" icon:@"xmark" label:nil];
        close.layer.maskedCorners = kCALayerMaxXMinYCorner;
        NSString *name = tab.title.length ? tab.title : @"New tab";
        [title setTitle:name forState:UIControlStateNormal];
        title.accessibilityLabel = name;
        title.accessibilityTraits = UIAccessibilityTraitButton | (i == index ? UIAccessibilityTraitSelected : 0);
        close.accessibilityLabel = [@"Close " stringByAppendingString:name];
        for (BrowserTVButton *button in @[title, close]) {
            button.tabIndex = i;
            button.tabID = tab.identifier;
            button.currentTab = i == index;
            [button applyAppearance];
        }
        [titles addObject:title];
        [closes addObject:close];
    }
    BrowserTVButton *previousTarget = self.focusTarget;
    for (NSUInteger i = 0; i < self.tabButtons.count; i++) {
        if (![titles containsObject:self.tabButtons[i]]) {
            [self.tabButtons[i] removeFromSuperview];
            [self.closeButtons[i] removeFromSuperview];
        }
    }
    self.tabs = tabs.copy;
    self.activeIndex = index;
    self.tabButtons = titles;
    self.closeButtons = closes;
    self.stripGuide.preferredFocusEnvironments = @[self.activeTabButton];
    if (previousTarget && !previousTarget.superview) {
        self.focusTarget = self.activeTabButton;
        self.lastFocused = self.focusTarget;
        [self setNeedsFocusUpdate];
    }

    self.address = address;
    [self updateAddress];
    self.buttons[@"back"].unavailable = !back;
    self.buttons[@"forward"].unavailable = !forward;
    [self.buttons[@"back"] applyAppearance];
    [self.buttons[@"forward"] applyAppearance];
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
    if (gesture.state != ([gesture isKindOfClass:UILongPressGestureRecognizer.class] ?
                          UIGestureRecognizerStateBegan : UIGestureRecognizerStateEnded)) return;
    BrowserTVButton *tab = (BrowserTVButton *)gesture.view;
    if (tab.isFocused && self.onAction) self.onAction(@"tabMenu", tab.tabIndex);
}

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context
       withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    [super didUpdateFocusInContext:context withAnimationCoordinator:coordinator];
    UIView *next = context.nextFocusedView;
    if (![next isKindOfClass:BrowserTVButton.class] || next.superview != self) {
        [self endPreview];
        return;
    }
    BrowserTVButton *item = (BrowserTVButton *)next;
    self.lastFocused = item;
    self.focusTarget = item;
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
    NSInteger index = self.lastFocused.tabID ? self.lastFocused.tabIndex : self.activeIndex;
    if (self.onAction && !self.buttons[action].unavailable) {
        self.onAction(action, [action isEqualToString:@"closeTab"] ? index : NSNotFound);
    }
}

@end
