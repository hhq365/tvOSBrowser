#import "BrowserTVHome.h"

@interface BrowserHomeTile : UIButton
@end

@implementation BrowserHomeTile
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = CGRectGetHeight(self.bounds);
    self.imageView.frame = CGRectMake(28, (h - 38) / 2, 38, 38);
    self.imageView.contentMode = UIViewContentModeScaleAspectFit;
    self.titleLabel.frame = CGRectMake(86, 0, CGRectGetWidth(self.bounds) - 110, h);
}

- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    [super didUpdateFocusInContext:context withAnimationCoordinator:coordinator];
    [coordinator addCoordinatedAnimations:^{
        self.transform = self.focused ? CGAffineTransformMakeScale(1.035, 1.035) : CGAffineTransformIdentity;
        self.backgroundColor = self.focused ? [UIColor colorWithRed:0.14 green:0.43 blue:0.78 alpha:1] :
                                              [UIColor colorWithRed:0.105 green:0.135 blue:0.17 alpha:1];
        self.layer.borderWidth = self.focused ? 3 : 0;
    } completion:nil];
}
@end

@interface BrowserTVHome ()
@property (nonatomic) UIView *grid;
@property (nonatomic, readwrite) UIView *preferredItem;
@property (nonatomic) NSArray *lastContent;
@end

@implementation BrowserTVHome

- (UIButton *)tile:(NSString *)title symbol:(NSString *)symbol frame:(CGRect)frame action:(NSString *)action value:(NSString *)value {
    UIButton *tile = [BrowserHomeTile buttonWithType:UIButtonTypeCustom];
    tile.frame = frame;
    tile.layer.cornerRadius = 16;
    tile.layer.borderColor = [UIColor colorWithRed:0.66 green:0.86 blue:1 alpha:1].CGColor;
    tile.backgroundColor = [UIColor colorWithRed:0.105 green:0.135 blue:0.17 alpha:1];
    tile.tintColor = UIColor.whiteColor;
    tile.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    tile.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    tile.titleLabel.font = [UIFont systemFontOfSize:30 weight:UIFontWeightMedium];
    [tile setImage:[UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:29]] forState:UIControlStateNormal];
    [tile setTitle:title forState:UIControlStateNormal];
    tile.accessibilityLabel = title;
    __weak typeof(self) weakSelf = self;
    [tile addAction:[UIAction actionWithHandler:^(__unused UIAction *sender) {
        if (weakSelf.onAction) weakSelf.onAction(action, value);
    }] forControlEvents:UIControlEventPrimaryActionTriggered];
    [self.grid addSubview:tile];
    return tile;
}

- (void)refreshWithEngine:(NSString *)engine {
    NSMutableOrderedSet *hosts = [NSMutableOrderedSet orderedSet];
    NSMutableArray *sites = [NSMutableArray array];
    for (NSString *key in @[@"FAVORITES", @"HISTORY"]) {
        for (NSArray *item in [NSUserDefaults.standardUserDefaults arrayForKey:key]) {
            if (![item isKindOfClass:NSArray.class] || item.count < 2 || ![item[0] isKindOfClass:NSString.class]) continue;
            NSURL *url = [NSURL URLWithString:item[0]];
            if (!url.host.length || ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString] || [hosts containsObject:url.host]) continue;
            [hosts addObject:url.host];
            BOOL bookmark = [key isEqualToString:@"FAVORITES"];
            NSString *title = bookmark && [item[1] isKindOfClass:NSString.class] && [item[1] length] ? item[1] : url.host;
            [sites addObject:@[title, bookmark ? @"bookmark.fill" : @"clock", @"open", item[0]]];
            if (sites.count == 6) break;
        }
        if (sites.count == 6) break;
    }
    if ([self.lastContent isEqual:@[engine,sites]]) return;
    self.lastContent = @[engine, sites.copy];
    [self.grid removeFromSuperview];
    self.backgroundColor = [UIColor colorWithRed:0.17 green:0.207 blue:0.235 alpha:1];
    self.grid = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1260, 560)];
    self.grid.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds) - 65);
    self.grid.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                               UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [self addSubview:self.grid];
    UIImageView *logo = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"TVBroHome"]];
    logo.center = CGPointMake(630, 55);
    [self.grid addSubview:logo];
    self.preferredItem = [self tile:@"Search or enter address" symbol:@"magnifyingglass"
                             frame:CGRectMake(0, 166, 890, 90) action:@"address" value:@""];
    [self tile:engine symbol:@"chevron.down" frame:CGRectMake(920, 166, 340, 90) action:@"searchEngine" value:@""];
    NSArray *shortcuts = @[@[@"Bookmarks", @"bookmark", @"bookmarks", @""], @[@"History", @"clock", @"history", @""],
                           @[@"New tab", @"plus", @"newTab", @""], @[@"Downloads", @"arrow.down.circle", @"downloads", @""],
                           @[@"Settings", @"gearshape", @"settings", @""], @[@"Remote guide", @"gamecontroller", @"help", @""]];
    for (NSUInteger i = 0; i < 6; i++) {
        NSArray *item = i < sites.count ? sites[i] : shortcuts[i - sites.count];
        [self tile:item[0] symbol:item[1] frame:CGRectMake(i % 3 * 430, 301 + i / 3 * 135, 400, 108)
            action:item[2] value:item[3]];
    }
}
@end
