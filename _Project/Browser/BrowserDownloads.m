#import "BrowserDownloads.h"
#import <AVKit/AVKit.h>

static BOOL DownloadURLIsValid(NSURL *url) {
    return url.host.length && !url.user && !url.password && [@[@"https", @"http"] containsObject:url.scheme.lowercaseString];
}

static NSString *DownloadFilename(NSString *name) {
    NSMutableCharacterSet *characters = [NSCharacterSet.alphanumericCharacterSet mutableCopy];
    [characters addCharactersInString:@" .-_"];
    NSString *safe = [[name.lastPathComponent componentsSeparatedByCharactersInSet:characters.invertedSet] componentsJoinedByString:@"_"];
    if (!safe.length || [safe hasPrefix:@"."] || [safe lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 180) return @"Download";
    return safe;
}

@interface TVDownload : NSObject
@property (nonatomic) NSURL *source;
@property (nonatomic) NSURLSessionDownloadTask *task;
@property (nonatomic) NSURL *file;
@property (nonatomic, copy) NSString *status;
@end

@implementation TVDownload
- (NSString *)name {
    return self.file ? [self.file.lastPathComponent substringFromIndex:37] : DownloadFilename(self.source.lastPathComponent);
}
- (void)completed:(NSURL *)file {
    self.file = file;
    NSNumber *size = nil;
    [file getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    self.status = [@"Saved   ·   " stringByAppendingString:[NSByteCountFormatter stringFromByteCount:size.longLongValue countStyle:NSByteCountFormatterCountStyleFile]];
}
@end

// Keep foreground transfers alive when the user returns to browsing.
@interface TVDownloadStore : NSObject <NSURLSessionDownloadDelegate>
@property (nonatomic) NSMutableArray<TVDownload *> *items;
@property (nonatomic) NSURLSession *session;
@property (nonatomic) NSURL *folder;
@property (nonatomic, copy) dispatch_block_t refresh;
@property (nonatomic) CFTimeInterval lastRefresh;
@end

@implementation TVDownloadStore

+ (instancetype)shared {
    static TVDownloadStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [TVDownloadStore new]; });
    return store;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _items = [NSMutableArray array];
        NSFileManager *manager = NSFileManager.defaultManager;
        NSURL *cache = [manager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        _folder = [cache URLByAppendingPathComponent:@"BrowserDownloads" isDirectory:YES];
        for (NSURL *url in [manager contentsOfDirectoryAtURL:_folder includingPropertiesForKeys:@[NSURLIsRegularFileKey]
                                                    options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
            NSNumber *regular = nil;
            [url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
            if (!regular.boolValue || url.lastPathComponent.length <= 37) continue;
            TVDownload *item = [TVDownload new];
            [item completed:url];
            [_items addObject:item];
        }
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.HTTPShouldSetCookies = NO;
        config.URLCredentialStorage = nil;
        _session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
    }
    return self;
}

- (void)start:(TVDownload *)item {
    if (item.task || !DownloadURLIsValid(item.source)) return;
    if (![self.items containsObject:item]) [self.items insertObject:item atIndex:0];
    item.task = [self.session downloadTaskWithURL:item.source];
    item.status = @"Starting…";
    [item.task resume];
    if (self.refresh) self.refresh();
}

- (TVDownload *)itemForTask:(NSURLSessionTask *)task {
    for (TVDownload *item in self.items) if (item.task == task) return item;
    return nil;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
        willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
        completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(DownloadURLIsValid(request.URL) ? request : nil);
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
      didWriteData:(int64_t)written totalBytesWritten:(int64_t)total totalBytesExpectedToWrite:(int64_t)expected {
    TVDownload *item = [self itemForTask:task];
    NSString *size = [NSByteCountFormatter stringFromByteCount:total countStyle:NSByteCountFormatterCountStyleFile];
    item.status = expected > 0 ? [NSString stringWithFormat:@"%.0f%%   ·   %@", total * 100.0 / expected, size] :
                                 [NSString stringWithFormat:@"Downloading   ·   %@", size];
    if (self.refresh && CACurrentMediaTime() - self.lastRefresh > 0.25) {
        self.lastRefresh = CACurrentMediaTime();
        self.refresh();
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
        didFinishDownloadingToURL:(NSURL *)location {
    TVDownload *item = [self itemForTask:task];
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
    if (!item) return;
    if (response.statusCode < 200 || response.statusCode >= 300) {
        item.status = [NSString stringWithFormat:@"HTTP %ld", (long)response.statusCode];
        return;
    }
    // A generated prefix keeps duplicate and untrusted server names independent.
    NSString *name = DownloadFilename(response.suggestedFilename ?: item.source.lastPathComponent);
    NSURL *file = [self.folder URLByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", NSUUID.UUID.UUIDString, name]];
    NSError *error = nil;
    NSFileManager *manager = NSFileManager.defaultManager;
    if ([manager createDirectoryAtURL:self.folder withIntermediateDirectories:YES attributes:nil error:&error] &&
        [manager moveItemAtURL:location toURL:file error:&error]) {
        [item completed:file];
    } else {
        item.status = error.localizedDescription;
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    TVDownload *item = [self itemForTask:task];
    if (error && !item.file) item.status = error.code == NSURLErrorCancelled ? @"Cancelled" : error.localizedDescription;
    item.task = nil;
    if (self.refresh) self.refresh();
}

@end

@interface BrowserDownloads () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic) NSURL *pendingURL;
@property (nonatomic) TVDownloadStore *store;
@property (nonatomic) UITableView *table;
@end

@implementation BrowserDownloads

- (instancetype)initWithURL:(NSURL *)url {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _pendingURL = url;
        _store = TVDownloadStore.shared;
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.36];
    UILabel *title = [UILabel new];
    title.text = @"Downloads";
    title.font = [UIFont systemFontOfSize:36 weight:UIFontWeightSemibold];
    UILabel *hint = [UILabel new];
    hint.text = @"Hold Select on a link to download it. tvOS can remove cached files when storage is low.";
    hint.font = [UIFont systemFontOfSize:24];
    hint.textColor = UIColor.lightGrayColor;
    hint.numberOfLines = 0;
    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.table.backgroundColor = UIColor.clearColor;
    self.table.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.rowHeight = 100;
    self.table.remembersLastFocusedIndexPath = YES;
    [self.table registerClass:UITableViewCell.class forCellReuseIdentifier:@"download"];
    UIStackView *panel = [[UIStackView alloc] initWithArrangedSubviews:@[title, self.table, hint]];
    panel.axis = UILayoutConstraintAxisVertical;
    panel.spacing = 20;
    panel.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1];
    panel.layer.cornerRadius = 22;
    panel.layoutMarginsRelativeArrangement = YES;
    panel.layoutMargins = UIEdgeInsetsMake(26, 32, 26, 32);
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:panel];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [panel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:170],
        [panel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [panel.widthAnchor constraintEqualToAnchor:safe.widthAnchor multiplier:0.54],
        [panel.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor]
    ]];
    __weak typeof(self) weakSelf = self;
    self.store.refresh = ^{
        BrowserDownloads *controller = weakSelf;
        if (!controller) return;
        if ([controller.table numberOfRowsInSection:0] != (NSInteger)controller.store.items.count + 1) {
            [controller.table reloadData];
        } else {
            for (UITableViewCell *cell in controller.table.visibleCells) [cell setNeedsUpdateConfiguration];
        }
    };
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.pendingURL) {
        NSURL *url = self.pendingURL;
        self.pendingURL = nil;
        [self promptForURL:url];
    }
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (presses.anyObject.type == UIPressTypeMenu) {
        [self dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    [super pressesEnded:presses withEvent:event];
}

- (void)promptForURL:(NSURL *)url {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Download file?"
        message:@"Enter a direct HTTP or HTTPS address. Downloads run while the browser is open."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.placeholder = @"https://";
        field.text = url.absoluteString;
    }];
    UITextField *field = alert.textFields.firstObject;
    [alert addAction:[UIAlertAction actionWithTitle:@"Download" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *input = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSURL *source = [NSURL URLWithString:input];
        if (!DownloadURLIsValid(source)) {
            UIAlertController *invalid = [UIAlertController alertControllerWithTitle:@"Invalid download address"
                message:@"Use an HTTP or HTTPS address without a username or password." preferredStyle:UIAlertControllerStyleAlert];
            [invalid addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:invalid animated:YES completion:nil];
            return;
        }
        TVDownload *item = [TVDownload new];
        item.source = source;
        [self.store start:item];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.store.items.count + 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"download" forIndexPath:indexPath];
    TVDownload *item = indexPath.row ? self.store.items[indexPath.row - 1] : nil;
    cell.configurationUpdateHandler = ^(UITableViewCell *row, UICellConfigurationState *state) {
        UIListContentConfiguration *content = UIListContentConfiguration.subtitleCellConfiguration;
        content.text = item ? item.name : @"Enter download address";
        content.textProperties.font = [UIFont systemFontOfSize:30 weight:UIFontWeightMedium];
        content.textProperties.numberOfLines = 1;
        content.secondaryText = item ? item.status : @"Direct link";
        content.secondaryTextProperties.font = [UIFont systemFontOfSize:24];
        content.secondaryTextProperties.numberOfLines = 1;
        content.image = [UIImage systemImageNamed:!item ? @"plus" : item.task ? @"arrow.down.circle" : item.file ? @"checkmark.circle" : @"exclamationmark.circle"];
        row.contentConfiguration = [content updatedConfigurationForState:state];
    };
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    if (!indexPath.row) {
        [self promptForURL:nil];
        return;
    }
    TVDownload *item = self.store.items[indexPath.row - 1];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:item.name message:item.status preferredStyle:UIAlertControllerStyleAlert];
    if (item.task) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Cancel download" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            [item.task cancel];
        }]];
    } else {
        if (!item.file) {
            [alert addAction:[UIAlertAction actionWithTitle:@"Retry" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                [self.store start:item];
            }]];
        } else if ([@[@"mp4", @"mov", @"m4v", @"mp3", @"m4a", @"wav"] containsObject:item.file.pathExtension.lowercaseString]) {
            [alert addAction:[UIAlertAction actionWithTitle:@"Play" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                AVPlayerViewController *player = [AVPlayerViewController new];
                player.player = [AVPlayer playerWithURL:item.file];
                [self presentViewController:player animated:YES completion:^{ [player.player play]; }];
            }]];
        }
        [alert addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            NSError *error = nil;
            if (item.file && ![NSFileManager.defaultManager removeItemAtURL:item.file error:&error] && error.code != NSFileNoSuchFileError) {
                item.status = error.localizedDescription;
            } else {
                [self.store.items removeObject:item];
            }
            [self.table reloadData];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
