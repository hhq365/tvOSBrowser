#import "BrowserTVSearch.h"
#import "BrowserNavigationService.h"
#import "BrowserWebView.h"

@interface BrowserTVSearch () <UITextFieldDelegate>
@property (nonatomic, weak) BrowserWebView *webView;
@property (nonatomic) BrowserNavigationService *service;
@property (nonatomic) BOOL findInPage;
@property (nonatomic) UITextField *field;
@property (nonatomic) UILabel *status;
@property (nonatomic) UIStackView *suggestions;
@property (nonatomic, copy) NSString *findKey;
@end

@implementation BrowserTVSearch

- (instancetype)initWithWebView:(BrowserWebView *)webView
              navigationService:(BrowserNavigationService *)service
                     findInPage:(BOOL)find {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _webView = webView;
        _service = service;
        _findInPage = find;
        _findKey = NSUUID.UUID.UUIDString;
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
        self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    }
    return self;
}

- (UIButton *)button:(NSString *)title action:(dispatch_block_t)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:29 weight:UIFontWeightMedium];
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [button setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *sender) {
        action();
    }] forControlEvents:UIControlEventPrimaryActionTriggered];
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = self.findInPage ? UIColor.clearColor : [UIColor colorWithWhite:0 alpha:0.44];

    self.field = [UITextField new];
    self.field.placeholder = self.findInPage ? @"Find in page" : @"Search or enter address";
    self.field.accessibilityLabel = self.field.placeholder;
    self.field.font = [UIFont systemFontOfSize:32 weight:UIFontWeightRegular];
    self.field.autocorrectionType = UITextAutocorrectionTypeNo;
    self.field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.field.smartQuotesType = UITextSmartQuotesTypeNo;
    self.field.smartDashesType = UITextSmartDashesTypeNo;
    self.field.returnKeyType = self.findInPage ? UIReturnKeySearch : UIReturnKeyGo;
    self.field.delegate = self;
    [self.field setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [self.field addTarget:self action:@selector(inputChanged) forControlEvents:UIControlEventEditingChanged];

    self.status = [UILabel new];
    self.status.font = [UIFont systemFontOfSize:26 weight:UIFontWeightMedium];
    self.status.textColor = [UIColor colorWithRed:0.67 green:0.82 blue:1 alpha:1];

    UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[self.field]];
    actions.spacing = 22;
    [actions.heightAnchor constraintEqualToConstant:76].active = YES;
    __weak typeof(self) weakSelf = self;
    if (self.findInPage) {
        self.status.text = @"Find in page";
        [self.status setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
        [actions addArrangedSubview:self.status];
        [actions addArrangedSubview:[self button:@"Previous" action:^{ [weakSelf findStep:-1]; }]];
        [actions addArrangedSubview:[self button:@"Next" action:^{ [weakSelf findStep:1]; }]];
    } else {
        [actions addArrangedSubview:[self button:@"Go" action:^{ [weakSelf submit]; }]];
        [actions addArrangedSubview:[self button:@"Search" action:^{
            [weakSelf openRequest:[weakSelf.service searchRequestForQuery:weakSelf.input]];
        }]];
        [actions addArrangedSubview:[self button:@"Open URL" action:^{
            [weakSelf openRequest:[weakSelf addressRequest:weakSelf.input automatic:NO]];
        }]];
    }
    [actions addArrangedSubview:[self button:@"Close" action:^{ [weakSelf close]; }]];

    UIStackView *panel = [[UIStackView alloc] initWithArrangedSubviews:@[actions]];
    panel.axis = UILayoutConstraintAxisVertical;
    panel.spacing = 20;
    panel.backgroundColor = [UIColor colorWithRed:0.055 green:0.08 blue:0.125 alpha:0.985];
    panel.layoutMarginsRelativeArrangement = YES;
    panel.insetsLayoutMarginsFromSafeArea = NO;
    panel.layoutMargins = UIEdgeInsetsMake(58, 96, 28, 96);
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:panel];
    [NSLayoutConstraint activateConstraints:@[
        [panel.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [panel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [panel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];

    if (!self.findInPage) {
        self.suggestions = [UIStackView new];
        self.suggestions.axis = UILayoutConstraintAxisVertical;
        self.suggestions.spacing = 18;
        [panel addArrangedSubview:self.status];
        [panel addArrangedSubview:self.suggestions];
        [self inputChanged];
    }
}

- (void)beginDictationInput {
    // tvOS owns the microphone. Open the keyboard once and let the remote
    // start dictation so Back can still dismiss the keyboard normally.
    self.field.placeholder = @"Hold the Siri button to dictate, or type";
    self.status.text = self.field.placeholder;
    [self.field becomeFirstResponder];
}

- (NSArray<id<UIFocusEnvironment>> *)preferredFocusEnvironments {
    return self.field ? @[self.field] : [super preferredFocusEnvironments];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (presses.anyObject.type == UIPressTypeMenu && !self.field.isEditing) {
        [self close];
        return;
    }
    [super pressesEnded:presses withEvent:event];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)input {
    return [self.field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    [self submit];
    return YES;
}

- (void)submit {
    if (self.findInPage) {
        [self findStep:0];
        return;
    }
    NSString *input = self.input;
    [self openRequest:[self addressRequest:input automatic:YES] ?: [self.service searchRequestForQuery:input]];
}

- (NSURLRequest *)addressRequest:(NSString *)input automatic:(BOOL)automatic {
    if (!input.length || [input rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) {
        return nil;
    }
    BOOL hasScheme = [input containsString:@"://"];
    NSString *address = hasScheme ? input : [@"https://" stringByAppendingString:input];
    NSURL *url = [NSURL URLWithString:address];
    if (!url.host.length || ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) return nil;
    if (automatic && !hasScheme && ![url.host containsString:@"."] && ![url.host containsString:@":"] &&
        ![url.host.lowercaseString isEqualToString:@"localhost"] && !url.port) {
        return nil;
    }
    return [self.service requestForURLString:url.absoluteString];
}

- (void)openRequest:(NSURLRequest *)request {
    if (!request) {
        self.status.text = @"Enter a search term or a valid web address.";
        return;
    }
    void (^onRequest)(NSURLRequest *) = self.onRequest;
    [self dismissViewControllerAnimated:YES completion:^{
        if (onRequest) onRequest(request);
    }];
}

- (void)inputChanged {
    if (self.findInPage) return;
    for (UIView *row in self.suggestions.arrangedSubviews) [row removeFromSuperview];
    self.status.text = [NSString stringWithFormat:@"Go detects addresses or searches with %@", self.service.searchEngine];
    NSString *query = self.input;
    NSMutableSet *seen = [NSMutableSet set];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSArray *current = @[@[self.webView.request.URL.absoluteString ?: @"", @"Current page"]];
    for (NSArray *source in @[current, [defaults arrayForKey:@"FAVORITES"] ?: @[], [defaults arrayForKey:@"HISTORY"] ?: @[]]) {
        for (NSArray *entry in source) {
            if (![entry isKindOfClass:NSArray.class] || entry.count < 2 || ![entry[0] isKindOfClass:NSString.class]) continue;
            NSString *address = entry[0];
            NSString *title = [entry[1] isKindOfClass:NSString.class] ? entry[1] : @"";
            if ([seen containsObject:address]) continue;
            if (query.length && ![address localizedCaseInsensitiveContainsString:query] && ![title localizedCaseInsensitiveContainsString:query]) continue;
            NSURLRequest *request = [self addressRequest:address automatic:NO];
            if (!request) continue;
            [self addSuggestion:request title:title];
            [seen addObject:address];
            if (seen.count == 5) return;
        }
    }
}

- (void)addSuggestion:(NSURLRequest *)request title:(NSString *)title {
    NSString *address = request.URL.absoluteString;
    NSString *label = title.length ? [NSString stringWithFormat:@"%@   ·   %@", title, address] : address;
    __weak typeof(self) weakSelf = self;
    UIButton *open = [self button:label action:^{ [weakSelf openRequest:request]; }];
    open.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [open setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [open setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIButton *edit = [self button:@"Edit" action:^{
        weakSelf.field.text = address;
        [weakSelf inputChanged];
        [weakSelf.field becomeFirstResponder];
    }];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[open, edit]];
    row.spacing = 22;
    [row.heightAnchor constraintEqualToConstant:72].active = YES;
    [self.suggestions addArrangedSubview:row];
}

// Use a DOM selection so pages retain their original text nodes and event handlers.
// Text is passed as JSON data, never interpolated into an executable expression.
- (void)findStep:(NSInteger)step {
    NSString *query = self.input;
    if (!query.length) {
        [self clearFind];
        self.status.text = @"Find in page";
        return;
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[self.findKey, query, @(step)] options:0 error:nil];
    NSString *args = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *script = [NSString stringWithFormat:
        @"(([key,query,step])=>{"
        "const sel=getSelection();"
        "let state=window[key];"
        "if(!state || state.query!==query || !step || !state.hits[state.i]?.startContainer.isConnected){"
            "if(state && sel.rangeCount && sel.getRangeAt(0)===state.range)sel.removeAllRanges();"
            "const hits=[], walker=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);"
            "const pattern=new RegExp(query.replace(/[.*+?^{}$()|[\\]\\\\]/g,'\\\\$&'),'gi');"
            "for(let node; (node=walker.nextNode());){"
                "if(!node.parentElement || node.parentElement.closest('script,style,noscript,textarea,select,[hidden]'))continue;"
                "for(const match of node.data.matchAll(pattern)){"
                    "const r=document.createRange();"
                    "r.setStart(node,match.index);r.setEnd(node,match.index+match[0].length);"
                    "if(r.getClientRects().length && getComputedStyle(node.parentElement).visibility==='visible')hits.push(r);"
                "}"
            "}"
            "state=window[key]={query,hits,i:step<0?hits.length-1:0};"
        "}else{"
            "state.i=(state.i+step+state.hits.length)%%state.hits.length;"
        "}"
        "if(!state.hits.length)return 'No matches';"
        "const r=state.range=state.hits[state.i];"
        "sel.removeAllRanges();sel.addRange(r);"
        "r.startContainer.parentElement.scrollIntoView({block:'center',inline:'nearest'});"
        "const rect=r.getBoundingClientRect();"
        "window.scrollBy(0,rect.top-innerHeight/2);"
        "return (state.i+1)+' / '+state.hits.length;"
        "})(%@)", args];
    self.status.text = [self.webView stringByEvaluatingJavaScriptFromString:script] ?: @"Unavailable";
}

- (void)clearFind {
    NSString *script = [NSString stringWithFormat:
        @"(()=>{const key='%@', state=window[key], sel=getSelection();"
        "if(state && sel.rangeCount && sel.getRangeAt(0)===state.range)sel.removeAllRanges();"
        "delete window[key];})()", self.findKey];
    [self.webView stringByEvaluatingJavaScriptFromString:script];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (self.findInPage && self.isBeingDismissed) [self clearFind];
}

@end
