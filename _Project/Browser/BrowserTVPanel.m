#import "BrowserTVPanel.h"
#import "BrowserNavigationService.h"
#import "BrowserPreferencesStore.h"
#import "BrowserTVBar.h"
#import "BrowserYouTubePlayer.h"

static NSString *const BookmarksKey = @"FAVORITES";
static NSString *const HistoryKey = @"HISTORY";
static NSString *const HiddenActionsKey = @"TVBarHiddenActions";
static NSString *const InitialFocusKey = @"TVBarInitialFocus";

static BOOL IsPageURL(NSURL *url) {
    return url.host.length && [@[@"http", @"https"] containsObject:url.scheme.lowercaseString];
}

static NSString *VideoColumnsLabel(NSInteger count) {
    return count == 0 ? @"Auto" : [NSString stringWithFormat:@"%ld columns", (long)count];
}

@interface BrowserPanelRow : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, copy) dispatch_block_t select;
@property (nonatomic, copy) dispatch_block_t options;
@end

@implementation BrowserPanelRow
@end

@interface BrowserTVPanel () <UITableViewDelegate, UITableViewDataSource>
@property (nonatomic, copy) NSString *section;
@property (nonatomic, copy) NSString *parentSection;
@property (nonatomic, copy) NSURL *pageURL;
@property (nonatomic, copy) NSString *pageTitle;
@property (nonatomic, copy) NSString *query;
@property (nonatomic, copy) NSArray *editingEntry;
@property (nonatomic, copy) NSString *bookmarkName;
@property (nonatomic, copy) NSString *bookmarkAddress;
@property (nonatomic) BrowserPreferencesStore *preferences;
@property (nonatomic) NSMutableArray<BrowserPanelRow *> *rows;
@property (nonatomic) UITableView *table;
@property (nonatomic) UILabel *heading;
@property (nonatomic) UILabel *hint;
@property (nonatomic) NSLayoutConstraint *height;
@property (nonatomic) NSInteger focusedRow;
@property (nonatomic) NSInteger parentRow;
@end

@implementation BrowserTVPanel

- (instancetype)initWithSection:(NSString *)section URL:(NSURL *)url title:(NSString *)title {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _section = [section copy];
        _pageURL = [url copy];
        _pageTitle = [title copy];
        _preferences = [BrowserPreferencesStore new];
        _rows = [NSMutableArray array];
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.36];
    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1];
    card.layer.cornerRadius = 22;
    card.layer.shadowRadius = 18;
    card.layer.shadowOpacity = 0.32;
    card.layer.shadowOffset = CGSizeMake(0, 8);
    [self.view addSubview:card];

    self.heading = [UILabel new];
    self.heading.font = [UIFont systemFontOfSize:36 weight:UIFontWeightSemibold];
    self.heading.accessibilityTraits = UIAccessibilityTraitHeader;
    self.heading.textColor = UIColor.whiteColor;
    self.hint = [UILabel new];
    self.hint.font = [UIFont systemFontOfSize:23 weight:UIFontWeightRegular];
    self.hint.textColor = [UIColor colorWithWhite:0.8 alpha:1];
    self.hint.adjustsFontSizeToFitWidth = YES;
    self.hint.minimumScaleFactor = 0.8;
    self.hint.textAlignment = NSTextAlignmentCenter;
    UIView *rule = [UIView new];
    rule.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];

    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.table.insetsContentViewsToSafeArea = NO;
    self.table.backgroundColor = UIColor.clearColor;
    self.table.estimatedRowHeight = 0;
    [self.table registerClass:UITableViewCell.class forCellReuseIdentifier:@"row"];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[self.heading, rule, self.table, self.hint]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    [card addSubview:stack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    BOOL leading = [self.section isEqualToString:@"menu"] || [self.section isEqualToString:@"site"];
    BOOL wide = [@[@"history", @"settings", @"start", @"layout"] containsObject:self.section];
    NSLayoutConstraint *position = leading ? [card.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor] :
        [card.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor];
    self.height = [self.table.heightAnchor constraintEqualToConstant:0];
    self.height.priority = UILayoutPriorityDefaultHigh - 1;
    [NSLayoutConstraint activateConstraints:@[
        position, [card.topAnchor constraintEqualToAnchor:safe.topAnchor constant:170],
        [card.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor],
        [card.widthAnchor constraintEqualToAnchor:safe.widthAnchor multiplier:wide ? 0.55 : 0.415],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:26],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-22],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:26],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-26],
        [rule.heightAnchor constraintEqualToConstant:1], self.height
    ]];

    // Consume Menu before UIKit dismisses the entire modal, even in a nested editor.
    UITapGestureRecognizer *back = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(goBack)];
    back.allowedPressTypes = @[@(UIPressTypeMenu)];
    back.allowedTouchTypes = @[];
    [self.view addGestureRecognizer:back];

    UITapGestureRecognizer *options = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showOptions)];
    options.allowedPressTypes = @[@(UIPressTypePlayPause), @(UIPressTypeRightArrow)];
    options.allowedTouchTypes = @[];
    [self.table addGestureRecognizer:options];
    if ([self.section isEqualToString:@"bookmark"]) {
        [self editEntry:[self bookmarkForAddress:self.pageURL.absoluteString] URL:self.pageURL title:self.pageTitle];
    } else {
        [self rebuild];
    }
}

- (NSArray<id<UIFocusEnvironment>> *)preferredFocusEnvironments {
    return @[self.table];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.rows.count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return self.rows[indexPath.row].subtitle.length ? 92 : 72;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"row" forIndexPath:indexPath];
    BrowserPanelRow *row = self.rows[indexPath.row];
    cell.focusStyle = UITableViewCellFocusStyleCustom;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.configurationUpdateHandler = ^(UITableViewCell *item, UICellConfigurationState *state) {
        UIListContentConfiguration *content = UIListContentConfiguration.subtitleCellConfiguration;
        content.text = row.title;
        content.secondaryText = row.subtitle;
        content.textProperties.font = [UIFont systemFontOfSize:29 weight:UIFontWeightMedium];
        content.textProperties.numberOfLines = 1;
        content.textProperties.color = UIColor.whiteColor;
        content.secondaryTextProperties.font = [UIFont systemFontOfSize:23 weight:UIFontWeightRegular];
        content.secondaryTextProperties.numberOfLines = 1;
        content.secondaryTextProperties.color = [UIColor colorWithWhite:0.81 alpha:1];
        content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(4, 20, 4, 20);
        content.image = [UIImage systemImageNamed:row.symbol];
        content.imageProperties.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:25];
        content.imageProperties.reservedLayoutSize = CGSizeMake(36, 36);
        content.imageProperties.tintColor = [row.symbol isEqualToString:@"trash"] ? UIColor.systemRedColor : UIColor.whiteColor;
        item.contentConfiguration = content;
        UIBackgroundConfiguration *background = UIBackgroundConfiguration.clearConfiguration;
        background.cornerRadius = 12;
        if (state.focused) {
            background.backgroundColor = [UIColor colorWithRed:0 green:0.24 blue:0.31 alpha:1];
            background.strokeColor = [UIColor colorWithRed:0.65 green:0.82 blue:1 alpha:1];
            background.strokeWidth = 3;
            background.strokeOutset = -2;
        }
        item.backgroundConfiguration = background;
    };
    return cell;
}

- (NSIndexPath *)indexPathForPreferredFocusedViewInTableView:(UITableView *)tableView {
    return [NSIndexPath indexPathForRow:self.focusedRow inSection:0];
}

- (void)tableView:(UITableView *)tableView didUpdateFocusInContext:(UITableViewFocusUpdateContext *)context
       withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    if (context.nextFocusedIndexPath) self.focusedRow = context.nextFocusedIndexPath.row;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    self.focusedRow = indexPath.row;
    self.rows[indexPath.row].select();
}

- (void)showOptions {
    if (self.presentedViewController || self.focusedRow >= self.rows.count) return;
    dispatch_block_t options = self.rows[self.focusedRow].options;
    if (options) options();
}

- (void)finish:(NSString *)action value:(NSString *)value {
    if (self.isBeingDismissed) return;
    void (^callback)(NSString *, NSString *) = self.onAction;
    [self dismissViewControllerAnimated:YES completion:^{
        if (callback) callback(action, value ?: @"");
    }];
}

- (void)goBack {
    if (self.parentSection) {
        self.section = self.parentSection;
        self.parentSection = nil;
        self.focusedRow = self.parentRow;
        [self rebuild];
    } else {
        [self finish:@"" value:nil];
    }
}

- (void)enterSection:(NSString *)section {
    if (![self.section isEqualToString:section]) {
        self.parentSection = self.section;
        self.parentRow = self.focusedRow;
        self.section = section;
    }
    self.focusedRow = 0;
    [self rebuild];
}

- (BrowserPanelRow *)row:(NSString *)title icon:(NSString *)symbol subtitle:(NSString *)detail select:(dispatch_block_t)select {
    BrowserPanelRow *row = [BrowserPanelRow new];
    row.title = title;
    row.symbol = symbol;
    row.subtitle = detail;
    row.select = select;
    [self.rows addObject:row];
    return row;
}

- (void)action:(NSString *)action title:(NSString *)title icon:(NSString *)symbol {
    __weak typeof(self) panel = self;
    [self row:title icon:symbol subtitle:nil select:^{ [panel finish:action value:nil]; }];
}

- (void)rebuild {
    [self.rows removeAllObjects];
    self.hint.text = @"Back to return";
    if ([self.section isEqualToString:@"bookmark"]) {
        [self buildEditor];
    } else if ([@[@"bookmarks", @"history", @"start"] containsObject:self.section]) {
        [self buildLibrary];
    } else if ([self.section isEqualToString:@"layout"]) {
        [self buildLayout];
    } else if ([self.section isEqualToString:@"settings"]) {
        [self buildSettings];
    } else if ([self.section isEqualToString:@"youtubeColumns"]) {
        [self buildYouTubeColumns];
    } else {
        [self buildMenu];
    }
    self.focusedRow = MIN(self.focusedRow, (NSInteger)self.rows.count - 1);
    [self.table reloadData];
    // The system spacing between tvOS rows varies with the runtime.
    self.height.constant = self.table.contentSize.height;
    [self.view layoutIfNeeded];
    [self.table scrollToRowAtIndexPath:[self indexPathForPreferredFocusedViewInTableView:self.table]
                     atScrollPosition:UITableViewScrollPositionNone animated:NO];
    [self.table setNeedsFocusUpdate];
}

#pragma mark - Menus

- (void)buildMenu {
    BOOL page = IsPageURL(self.pageURL);
    if ([self.section isEqualToString:@"site"]) {
        self.heading.text = self.pageURL.host ?: @"Site";
        if (page) {
            BOOL https = [self.pageURL.scheme.lowercaseString isEqualToString:@"https"];
            __weak typeof(self) panel = self;
            [self row:https ? @"HTTPS address" : @"HTTP address" icon:https ? @"lock" : @"lock.open"
             subtitle:self.pageURL.absoluteString select:^{ [panel finish:@"address" value:nil]; }];
            [self action:@"reload" title:@"Reload page" icon:@"arrow.clockwise"];
            [self action:@"bookmark" title:[self bookmarkLabel] icon:@"star"];
            [self action:@"setHome" title:@"Set as home page" icon:@"house"];
            [self action:@"find" title:@"Find in page" icon:@"magnifyingglass"];
        } else {
            [self action:@"address" title:@"Search or enter address" icon:@"magnifyingglass"];
        }
        [self action:@"settings" title:@"Browser settings" icon:@"gearshape"];
        return;
    }

    self.heading.text = [self.section isEqualToString:@"menu"] ? @"Menu" : @"More options";
    NSArray *hidden = [BrowserTVBar hiddenActions];
    if ([hidden containsObject:@"back"]) [self action:@"back" title:@"Back" icon:@"arrow.left"];
    if ([hidden containsObject:@"forward"]) [self action:@"forward" title:@"Forward" icon:@"arrow.right"];
    if ([hidden containsObject:@"home"]) [self action:@"home" title:@"Home" icon:@"house"];
    if (page && [hidden containsObject:@"site"]) [self action:@"site" title:@"Site settings" icon:@"slider.horizontal.3"];
    if (page && [hidden containsObject:@"reload"]) [self action:@"reload" title:@"Reload" icon:@"arrow.clockwise"];
    [self action:@"newTab" title:@"New tab" icon:@"plus"];
    [self action:@"tabs" title:@"All tabs" icon:@"square.on.square"];
    [self action:@"start" title:@"Shortcuts" icon:@"square.grid.2x2"];
    [self action:@"bookmarks" title:@"Bookmarks" icon:@"book"];
    [self action:@"history" title:@"History" icon:@"clock"];
    [self action:@"downloads" title:@"Downloads" icon:@"arrow.down.circle"];
    if (page) {
        [self action:@"find" title:@"Find in page" icon:@"magnifyingglass"];
        [self action:@"videos" title:@"Page videos" icon:@"play.rectangle"];
        [self action:@"videoMode" title:@"Video controls" icon:@"playpause"];
        [self action:@"bookmark" title:[self bookmarkLabel] icon:@"star"];
    }
    [self action:@"fullscreen" title:@"Full screen" icon:@"arrow.up.left.and.arrow.down.right"];
    [self action:@"settings" title:@"Settings" icon:@"gearshape"];
    [self action:@"help" title:@"Remote controls" icon:@"questionmark.circle"];
}

- (void)buildYouTubeColumns {
    self.heading.text = @"YouTube video columns";
    NSInteger current = BrowserYouTubeColumnCount();
    __weak typeof(self) panel = self;
    for (NSNumber *option in @[@0, @2, @3, @4, @5, @6]) {
        NSInteger count = option.integerValue;
        BOOL selected = count == current;
        if (selected) self.focusedRow = self.rows.count;
        [self row:VideoColumnsLabel(count) icon:selected ? @"checkmark.circle.fill" : @"circle" subtitle:nil select:^{
            BrowserSetYouTubeColumnCount(count);
            [panel finish:@"applyYouTubeColumns" value:nil];
        }];
    }
}

- (void)toggle:(NSString *)key title:(NSString *)title subtitle:(NSString *)subtitle {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL enabled = [defaults boolForKey:key];
    __weak typeof(self) panel = self;
    [self row:title icon:enabled ? @"checkmark.square.fill" : @"square" subtitle:subtitle select:^{
        [defaults setBool:!enabled forKey:key];
        [panel rebuild];
    }];
}

- (void)buildSettings {
    self.heading.text = @"Settings";
    __weak typeof(self) panel = self;
    BrowserNavigationService *navigation = [[BrowserNavigationService alloc] initWithPreferencesStore:self.preferences];
    [self row:@"Search engine" icon:@"magnifyingglass" subtitle:navigation.searchEngine select:^{
        [panel finish:@"searchEngine" value:nil];
    }];
    [self row:@"Customize toolbar" icon:@"slider.horizontal.3" subtitle:nil select:^{
        [panel enterSection:@"layout"];
    }];
    BOOL show = !self.preferences.dontShowDashboardOnLaunch;
    [self row:@"Show toolbar on launch" icon:show ? @"checkmark.square.fill" : @"square" subtitle:nil select:^{
        panel.preferences.dontShowDashboardOnLaunch = show;
        [panel rebuild];
    }];
    [self toggle:@"TVBlockAds" title:@"Block ads" subtitle:@"Default for sites without a custom ad setting"];
    [self toggle:@"TVBlockPopups" title:@"Block pop-ups" subtitle:nil];
    if (IsPageURL(self.pageURL)) [self action:@"setHome" title:@"Set this page as home" icon:@"house"];
    NSString *home = self.preferences.homePageURLString;
    if (home.length) {
        [self row:@"Reset home page" icon:@"arrow.counterclockwise" subtitle:@"Return to TV Bro home" select:^{
            panel.preferences.homePageURLString = @"";
            [panel rebuild];
        }];
    }
    BOOL customHome = home.length && ![home isEqualToString:@"about:blank"];
    [self row:@"Open home page" icon:@"house.fill" subtitle:customHome ? home : @"TV Bro home" select:^{
        [panel finish:@"home" value:nil];
    }];
    [self row:@"Advanced settings" icon:@"gearshape.2" subtitle:@"User agent, text size, video, cookies and cache" select:^{
        [panel finish:@"advanced" value:nil];
    }];
    [self action:@"help" title:@"Remote controls" icon:@"questionmark.circle"];
}

- (void)buildLayout {
    self.heading.text = @"Customize toolbar";
    self.hint.text = @"Select to show or hide   ·   Press → to move within the row";
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSArray *hidden = [BrowserTVBar hiddenActions];
    NSArray *focuses = @[@"address", @"back", @"last"];
    NSArray *names = @[@"Address bar", @"Back button", @"Last focused button"];
    NSUInteger index = [focuses indexOfObject:[defaults stringForKey:InitialFocusKey] ?: @"address"];
    if (index == NSNotFound) index = 0;
    __weak typeof(self) panel = self;
    [self row:@"Initial focus" icon:@"scope" subtitle:names[index] select:^{
        NSString *next = focuses[(index + 1) % focuses.count];
        if ([next isEqualToString:@"back"] && [hidden containsObject:next]) next = @"last";
        [defaults setObject:next forKey:InitialFocusKey];
        [panel rebuild];
    }];
    NSDictionary *labels = @{@"back":@"Back", @"forward":@"Forward", @"reload":@"Reload",
                             @"home":@"Home", @"site":@"Site settings", @"bookmark":@"Bookmark this page",
                             @"videos":@"Page videos", @"bookmarks":@"Bookmarks", @"downloads":@"Downloads",
                             @"history":@"History", @"find":@"Find in page", @"settings":@"Settings"};
    NSArray *order = [BrowserTVBar actionOrder];
    for (NSString *key in order) {
        BOOL visible = ![hidden containsObject:key];
        BrowserPanelRow *row = [self row:labels[key] icon:visible ? @"checkmark.square.fill" : @"square" subtitle:nil select:^{
            NSMutableArray *updated = [hidden mutableCopy];
            if (visible) {
                [updated addObject:key];
                if ([key isEqualToString:@"back"] && [focuses[index] isEqualToString:key]) {
                    [defaults removeObjectForKey:InitialFocusKey];
                }
            } else {
                [updated removeObject:key];
            }
            [defaults setObject:updated forKey:HiddenActionsKey];
            [panel rebuild];
        }];
        row.options = ^{
            [panel moveButton:key title:labels[key] order:order];
        };
    }
    [self row:@"Restore defaults" icon:@"arrow.counterclockwise" subtitle:nil select:^{
        [BrowserTVBar saveActionOrder:nil];
        [defaults removeObjectForKey:HiddenActionsKey];
        [defaults removeObjectForKey:InitialFocusKey];
        [panel rebuild];
    }];
}

- (void)moveButton:(NSString *)key title:(NSString *)title order:(NSArray *)order {
    NSInteger position = [order indexOfObject:key];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    for (NSInteger offset = -1; offset <= 1; offset += 2) {
        NSInteger destination = position + offset;
        if ((NSUInteger)destination >= order.count) continue;
        if ((position < BrowserTVBar.topActionCount) != (destination < BrowserTVBar.topActionCount)) continue;
        NSString *label = offset < 0 ? @"Move left" : @"Move right";
        [alert addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            NSMutableArray *changed = order.mutableCopy;
            [changed exchangeObjectAtIndex:position withObjectAtIndex:destination];
            [BrowserTVBar saveActionOrder:changed];
            self.focusedRow = destination + 1;
            [self rebuild];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Library

- (NSArray<NSArray *> *)entries:(NSString *)key {
    NSMutableArray *entries = [NSMutableArray array];
    for (NSArray *entry in [NSUserDefaults.standardUserDefaults arrayForKey:key]) {
        if (![entry isKindOfClass:NSArray.class] || entry.count < 2 ||
            ![entry[0] isKindOfClass:NSString.class] || ![entry[1] isKindOfClass:NSString.class]) continue;
        if (IsPageURL([NSURL URLWithString:entry[0]])) [entries addObject:entry];
    }
    return entries;
}

- (NSArray *)bookmarkForAddress:(NSString *)address {
    for (NSArray *entry in [self entries:BookmarksKey]) {
        if ([entry[0] isEqualToString:address]) return entry;
    }
    return nil;
}

- (NSString *)bookmarkLabel {
    return [self bookmarkForAddress:self.pageURL.absoluteString] ? @"Edit bookmark" : @"Bookmark this page";
}

- (void)buildLibrary {
    BOOL shortcuts = [self.section isEqualToString:@"start"];
    BOOL history = [self.section isEqualToString:@"history"];
    self.heading.text = shortcuts ? @"Shortcuts" : history ? @"History" : @"Bookmarks";
    self.hint.text = @"Select to open   ·   Play/Pause or → for options";
    __weak typeof(self) panel = self;
    if (shortcuts) {
        [self action:@"address" title:@"Search or enter address" icon:@"magnifyingglass"];
    } else if (!history) {
        NSString *label = IsPageURL(self.pageURL) ? [self bookmarkLabel] : @"Add bookmark";
        [self row:label icon:@"star" subtitle:self.pageURL.host select:^{
            [panel editEntry:[panel bookmarkForAddress:panel.pageURL.absoluteString] URL:panel.pageURL title:panel.pageTitle];
        }];
    }
    if (!shortcuts) {
        if (self.query.length) {
            [self row:@"Clear search" icon:@"xmark.circle" subtitle:self.query select:^{
                panel.query = nil;
                [panel rebuild];
            }];
        } else {
            NSString *title = history ? @"Search history" : @"Search bookmarks";
            [self row:title icon:@"magnifyingglass" subtitle:nil select:^{
                [panel prompt:title text:@"" address:NO completion:^(NSString *query) {
                    panel.query = query;
                    [panel rebuild];
                }];
            }];
        }
    }
    if (history && !self.query.length && [self entries:HistoryKey].count) {
        [self row:@"Clear history" icon:@"trash" subtitle:nil select:^{
            [panel confirm:@"Clear all browsing history?" action:@"Clear history" completion:^{
                [NSUserDefaults.standardUserDefaults removeObjectForKey:HistoryKey];
                panel.focusedRow = 0;
                [panel rebuild];
            }];
        }];
    }
    NSArray *keys = shortcuts ? @[BookmarksKey, HistoryKey] : @[history ? HistoryKey : BookmarksKey];
    NSMutableSet *seen = [NSMutableSet set];
    NSUInteger count = 0;
    for (NSString *key in keys) {
        for (NSArray *entry in [self entries:key]) {
            NSString *address = entry[0], *title = entry[1];
            NSString *host = [NSURL URLWithString:address].host;
            if (self.query.length && ![address localizedCaseInsensitiveContainsString:self.query] &&
                ![title localizedCaseInsensitiveContainsString:self.query]) continue;
            if (shortcuts && ([seen containsObject:host] || seen.count >= 12)) continue;
            [seen addObject:host];
            BOOL saved = [key isEqualToString:BookmarksKey];
            BrowserPanelRow *row = [self row:title.length ? title : host icon:saved ? @"star.fill" : @"clock"
                                     subtitle:shortcuts ? host : address select:^{ [panel finish:@"open" value:address]; }];
            row.options = ^{ [panel showEntryOptions:entry key:key]; };
            count++;
        }
    }
    if (count == 0) {
        self.hint.text = self.query.length ? @"No matching pages" : shortcuts ? @"Bookmarks and recent sites appear here" :
            history ? @"No history yet" : @"No bookmarks yet";
    }
    if (shortcuts) {
        [self action:@"bookmarks" title:@"All bookmarks" icon:@"book"];
        [self action:@"history" title:@"History" icon:@"clock"];
    }
}

- (void)showEntryOptions:(NSArray *)entry key:(NSString *)key {
    NSString *address = entry[0], *title = entry[1];
    BOOL saved = [key isEqualToString:BookmarksKey];
    NSArray *bookmark = saved ? entry : [self bookmarkForAddress:address];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:address preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) panel = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Open in new tab" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [panel finish:@"openNew" value:address];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:bookmark ? @"Edit bookmark" : @"Add bookmark"
                                             style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [panel editEntry:bookmark URL:[NSURL URLWithString:address] title:title];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:saved ? @"Delete bookmark" : @"Remove from history"
                                             style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [panel removeEntry:entry key:key];
        [panel rebuild];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)removeEntry:(NSArray *)entry key:(NSString *)key {
    NSMutableArray *stored = [[NSUserDefaults.standardUserDefaults arrayForKey:key] mutableCopy];
    NSUInteger index = [stored indexOfObject:entry];
    if (stored && index != NSNotFound) {
        [stored removeObjectAtIndex:index];
        [NSUserDefaults.standardUserDefaults setObject:stored forKey:key];
    }
}

- (void)editEntry:(NSArray *)entry URL:(NSURL *)url title:(NSString *)title {
    self.editingEntry = entry;
    self.bookmarkName = entry ? entry[1] : IsPageURL(url) ? title : @"";
    self.bookmarkAddress = entry ? entry[0] : IsPageURL(url) ? url.absoluteString : @"";
    [self enterSection:@"bookmark"];
}

- (void)buildEditor {
    self.heading.text = self.editingEntry ? @"Edit bookmark" : @"Add bookmark";
    __weak typeof(self) panel = self;
    [self row:@"Name" icon:@"pencil" subtitle:self.bookmarkName.length ? self.bookmarkName : @"Use site name" select:^{
        [panel prompt:@"Bookmark name" text:panel.bookmarkName address:NO completion:^(NSString *name) {
            panel.bookmarkName = name;
            [panel rebuild];
        }];
    }];
    [self row:@"Address" icon:@"link" subtitle:self.bookmarkAddress.length ? self.bookmarkAddress : @"Enter a website address" select:^{
        [panel prompt:@"Bookmark address" text:panel.bookmarkAddress address:YES completion:^(NSString *address) {
            panel.bookmarkAddress = address;
            [panel rebuild];
        }];
    }];
    [self row:@"Save" icon:@"checkmark" subtitle:nil select:^{ [panel saveBookmark]; }];
    if (self.editingEntry) {
        [self row:@"Delete bookmark" icon:@"trash" subtitle:nil select:^{
            [panel confirm:@"Delete this bookmark?" action:@"Delete" completion:^{
                [panel removeEntry:panel.editingEntry key:BookmarksKey];
                [panel goBack];
            }];
        }];
    }
}

- (void)saveBookmark {
    NSURL *url = [NSURL URLWithString:self.bookmarkAddress ?: @""];
    if (!url.scheme && self.bookmarkAddress.length) {
        url = [NSURL URLWithString:[@"https://" stringByAppendingString:self.bookmarkAddress]];
    }
    if (!IsPageURL(url)) {
        self.hint.text = @"Enter a valid HTTP or HTTPS address";
        return;
    }
    NSMutableArray *bookmarks = [[NSUserDefaults.standardUserDefaults arrayForKey:BookmarksKey] mutableCopy] ?: [NSMutableArray array];
    NSArray *replacement = @[url.absoluteString, self.bookmarkName.length ? self.bookmarkName : url.host];
    NSArray *existing = [self bookmarkForAddress:url.absoluteString];
    if (existing && ![existing isEqual:self.editingEntry]) {
        self.hint.text = @"This address is already bookmarked";
        return;
    }
    NSUInteger index = self.editingEntry ? [bookmarks indexOfObject:self.editingEntry] : NSNotFound;
    if (index == NSNotFound) [bookmarks addObject:replacement];
    else bookmarks[index] = replacement;
    [NSUserDefaults.standardUserDefaults setObject:bookmarks forKey:BookmarksKey];
    [self goBack];
}

- (void)prompt:(NSString *)title text:(NSString *)text address:(BOOL)address completion:(void (^)(NSString *))completion {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = text;
        field.placeholder = title;
        field.keyboardType = address ? UIKeyboardTypeURL : UIKeyboardTypeDefault;
    }];
    UITextField *field = alert.textFields.firstObject;
    [alert addAction:[UIAlertAction actionWithTitle:@"Done" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        completion([field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirm:(NSString *)message action:(NSString *)title completion:(dispatch_block_t)completion {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:message message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        completion();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
