#import "BrowserPageActionCoordinator.h"

#import "BrowserDOMInteractionService.h"
#import "BrowserNavigationService.h"
#import "BrowserVideoPlaybackCoordinator.h"
#import "BrowserWebView.h"
#import "BrowserYouTubePlayer.h"

static UIColor *BrowserPageActionTextColor(void) {
    if (@available(tvOS 13, *)) {
        return UIColor.labelColor;
    } else {
        return UIColor.blackColor;
    }
}

@interface BrowserPageActionCoordinator ()

@property (nonatomic, weak) id<BrowserPageActionCoordinatorHost> host;
@property (nonatomic) BrowserDOMInteractionService *domInteractionService;
@property (nonatomic) BrowserNavigationService *navigationService;
@property (nonatomic) BrowserVideoPlaybackCoordinator *videoPlaybackCoordinator;

@end

@implementation BrowserPageActionCoordinator

- (instancetype)initWithHost:(id<BrowserPageActionCoordinatorHost>)host
       domInteractionService:(BrowserDOMInteractionService *)domInteractionService
           navigationService:(BrowserNavigationService *)navigationService
    videoPlaybackCoordinator:(BrowserVideoPlaybackCoordinator *)videoPlaybackCoordinator {
    self = [super init];
    if (self) {
        _host = host;
        _domInteractionService = domInteractionService;
        _navigationService = navigationService;
        _videoPlaybackCoordinator = videoPlaybackCoordinator;
    }
    return self;
}

- (BOOL)handleTargetBlankLink:(NSDictionary *)linkInfo {
    NSString *href = [linkInfo[@"href"] isKindOfClass:[NSString class]] ? linkInfo[@"href"] : @"";
    NSString *target = [linkInfo[@"target"] isKindOfClass:[NSString class]] ? linkInfo[@"target"] : @"";

    if (href.length == 0 || ![target isEqualToString:@"_blank"]) {
        return NO;
    }

    NSURLRequest *request = [self.navigationService requestForURLString:href];
    if (request == nil) {
        return NO;
    }

    return [self.host browserPageActionCoordinatorCreateNewTabWithRequest:request];
}

- (NSString *)commitEditableValueJavaScriptForText:(NSString *)text submitForm:(BOOL)submitForm {
    NSString *escapedText = [self.domInteractionService javaScriptEscapedString:text];
    NSString *submitSnippet = submitForm
        ? @"if (target.form) {"
           "if (typeof target.form.requestSubmit === 'function') { target.form.requestSubmit(); }"
           "else { target.form.submit(); }"
           "}"
        : @"";
    return [NSString stringWithFormat:
            @"var target = browserEditableTarget();"
             "if (!target) { return 'false'; }"
             "try { if (typeof target.focus === 'function') { target.focus(); } } catch (error) {}"
             "var value = '%@';"
             "if (typeof target.value !== 'undefined') {"
                 "var proto = Object.getPrototypeOf(target);"
                 "var descriptor = null;"
                 "while (proto && !descriptor) {"
                     "descriptor = Object.getOwnPropertyDescriptor(proto, 'value');"
                     "proto = Object.getPrototypeOf(proto);"
                 "}"
                 "if (descriptor && typeof descriptor.set === 'function') {"
                     "descriptor.set.call(target, value);"
                 "} else {"
                     "target.value = value;"
                 "}"
             "} else {"
                 "target.textContent = value;"
             "}"
             "if (target.dispatchEvent) {"
                 "var inputEvent;"
                 "try {"
                     "inputEvent = new InputEvent('input', {"
                         "bubbles: true,"
                         "composed: true,"
                         "data: value || null,"
                         "inputType: value ? 'insertText' : 'deleteContentBackward'"
                     "});"
                 "} catch (error) {"
                     "inputEvent = new Event('input', { bubbles: true, composed: true });"
                 "}"
                 "target.dispatchEvent(inputEvent);"
                 "target.dispatchEvent(new Event('change', { bubbles: true, composed: true }));"
             "}"
             "%@"
             "return 'true';",
            escapedText,
            submitSnippet];
}

- (void)presentEditableFieldPromptForFieldType:(NSString *)fieldType
                                         point:(CGPoint)point
                                       webView:(BrowserWebView *)webView {
    NSString *fieldTitle = [self.domInteractionService evaluateEditableElementJavaScriptAtPoint:point
                                                                                         webView:webView
                                                                                            body:@"var target = browserEditableTarget();"
                                                                                                 "if (!target) { return ''; }"
                                                                                                 "return target.title || target.getAttribute('aria-label') || target.name || target.placeholder || '';"];
    if ([fieldTitle isEqualToString:@""]) {
        fieldTitle = fieldType;
    }
    NSString *placeholder = [self.domInteractionService evaluateEditableElementJavaScriptAtPoint:point
                                                                                          webView:webView
                                                                                             body:@"var target = browserEditableTarget();"
                                                                                                  "if (!target) { return ''; }"
                                                                                                  "return target.placeholder || target.getAttribute('aria-label') || '';"];
    if ([placeholder isEqualToString:@""]) {
        placeholder = [fieldTitle isEqualToString:fieldType] ? @"Text Input" : [NSString stringWithFormat:@"%@ Input", fieldTitle];
    }
    NSString *testedFormResponse = [self.domInteractionService evaluateEditableElementJavaScriptAtPoint:point
                                                                                                 webView:webView
                                                                                                    body:@"var target = browserEditableTarget();"
                                                                                                         "return (target && target.form && target.form.hasAttribute('onsubmit')) ? 'true' : 'false';"];
    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:@"Input Text"
                                                                             message:[fieldTitle capitalizedString]
                                                                      preferredStyle:UIAlertControllerStyleAlert];

    __weak typeof(self) weakSelf = self;
    [alertController addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        if ([fieldType isEqualToString:@"url"]) {
            textField.keyboardType = UIKeyboardTypeURL;
        } else if ([fieldType isEqualToString:@"email"]) {
            textField.keyboardType = UIKeyboardTypeEmailAddress;
        } else if ([fieldType isEqualToString:@"tel"] ||
                   [fieldType isEqualToString:@"number"] ||
                   [fieldType isEqualToString:@"date"] ||
                   [fieldType isEqualToString:@"datetime"] ||
                   [fieldType isEqualToString:@"datetime-local"]) {
            textField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        } else {
            textField.keyboardType = UIKeyboardTypeDefault;
        }
        textField.placeholder = [placeholder capitalizedString];
        if ([fieldType isEqualToString:@"password"]) {
            textField.secureTextEntry = YES;
        }
        textField.text = [weakSelf.domInteractionService evaluateEditableElementJavaScriptAtPoint:point
                                                                                           webView:webView
                                                                                              body:@"var target = browserEditableTarget();"
                                                                                                   "if (!target) { return ''; }"
                                                                                                   "if (typeof target.value !== 'undefined') { return target.value; }"
                                                                                                   "return target.textContent || '';"];
        textField.textColor = BrowserPageActionTextColor();
        [textField setReturnKeyType:UIReturnKeyDone];
    }];

    UIAlertAction *submitAction = [UIAlertAction actionWithTitle:@"Submit"
                                                           style:UIAlertActionStyleDefault
                                                         handler:^(__unused UIAlertAction *action) {
        UITextField *inputTextField = alertController.textFields.firstObject;
        NSString *script = [weakSelf commitEditableValueJavaScriptForText:inputTextField.text submitForm:YES];
        [webView afterPlayerExit:^{
            [weakSelf.domInteractionService evaluateEditableElementJavaScriptAtPoint:point webView:webView body:script];
        }];
    }];
    UIAlertAction *doneAction = [UIAlertAction actionWithTitle:@"Done"
                                                         style:UIAlertActionStyleDefault
                                                       handler:^(__unused UIAlertAction *action) {
        UITextField *inputTextField = alertController.textFields.firstObject;
        NSString *script = [weakSelf commitEditableValueJavaScriptForText:inputTextField.text submitForm:NO];
        [weakSelf.domInteractionService evaluateEditableElementJavaScriptAtPoint:point
                                                                         webView:webView
                                                                            body:script];
    }];
    [alertController addAction:doneAction];
    if ([testedFormResponse isEqualToString:@"true"]) {
        [alertController addAction:submitAction];
    }
    [alertController addAction:[UIAlertAction actionWithTitle:nil style:UIAlertActionStyleCancel handler:nil]];
    [self.host browserPageActionCoordinatorPresentViewController:alertController];

    UITextField *inputTextField = alertController.textFields.firstObject;
    if ([[inputTextField.text stringByReplacingOccurrencesOfString:@" " withString:@""] isEqualToString:@""]) {
        [inputTextField becomeFirstResponder];
    }
}

- (BOOL)handlePageSelectionAtDOMPoint:(CGPoint)point webView:(BrowserWebView *)webView {
    [webView cancelYouTubePreview];
    NSDictionary *link = [self.domInteractionService linkInfoAtDOMPoint:point webView:webView];
    // An opaque frame has no accessible target. Don't click through to a video below it.
    if ([link[@"frame"] boolValue]) return YES;
    // Select opens the profile menu even when no hover preceded it. Context
    // presses still use the avatar's original space link.
    if ([link[@"bilibiliAvatar"] boolValue]) {
        [webView cancelBilibiliSelection];
        [self.domInteractionService evaluateResolvedElementJavaScriptAtPoint:point webView:webView
            body:@"const bili=window[Symbol.for('com.hhq365.tvbro.bilibili')];"
                  "return bili?.isAccountTrigger?.(resolvedElement) && bili(resolvedElement,x,y,true);"];
        return YES;
    }
    NSString *href = [link[@"href"] isKindOfClass:NSString.class] ? link[@"href"] : nil;
    NSURL *url = href.length ? [NSURL URLWithString:href] : nil;
    [webView.scrollHistory recordSelection:url cardTop:link[@"cardTop"]];
    // Operating the player or dismissing login isn't a script-opened video card.
    if ([link[@"bilibiliControl"] boolValue]) [webView cancelBilibiliSelection];
    else if ([webView handleBilibiliSelection:url]) return YES;
    // YouTube's in-page Home navigation can paint the retained list before
    // replacing it. Load a fresh document once, after the usual position sync.
    if ([link[@"youTubeHomeLogo"] boolValue] && [webView.pageURL.path isEqual:@"/watch"] &&
        BrowserYouTubeVideoID(webView.pageURL, NULL) && BrowserYouTubeIsListURL(url) && [url.path isEqual:@"/"]) {
        NSMutableURLRequest *home = [NSMutableURLRequest requestWithURL:url];
        home.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        [webView loadRequest:home];
        return YES;
    }
    if (BrowserYouTubeVideoID(url, NULL)) {
        [webView requestYouTubePlaybackForURL:BrowserYouTubeWatchURL(url)];
        // Let YouTube handle the actual link activation, including its player
        // session, on History and search results as well as the Home grid.
        if (BrowserYouTubeIsListURL(webView.pageURL) && [url.path isEqualToString:@"/watch"]) {
            NSString *body = [NSString stringWithFormat:
                @"const a=resolvedElement?.closest('a[href]');"
                 "if(!a || a.ownerDocument!==document || a.origin!==location.origin || "
                    "a.href!=='%@' || (a.target && a.target!=='_self') || "
                    "!a.closest('" BROWSER_YOUTUBE_CARD_SELECTOR ",yt-lockup-view-model'))return false;"
                 "a.click();return true;", [self.domInteractionService javaScriptEscapedString:href]];
            NSString *clicked = [self.domInteractionService evaluateResolvedElementJavaScriptAtPoint:point
                                                                                            webView:webView
                                                                                               body:body];
            if (clicked.boolValue) return YES;
        }
        // A reflow may have moved the link. Keep the originally selected URL.
        [webView loadRequest:[NSURLRequest requestWithURL:BrowserYouTubeWatchURL(url)]];
        return YES;
    }

    if ([self.videoPlaybackCoordinator handleSelectPressForVideoAtCursor]) {
        return YES;
    }
    if (!webView.youTubePlayer && [self handleTargetBlankLink:link]) return YES;

    NSString *fieldType = [self.domInteractionService evaluateResolvedElementJavaScriptAtPoint:point
                                                                                        webView:webView
                                                                                           body:@"function browserEditableTargetAtPoint() {"
                                                                                                "var candidate = editableElement;"
                                                                                                "if (!candidate && resolvedElement && resolvedElement.matches) {"
                                                                                                    "if (resolvedElement.matches(editableSelector) || resolvedElement.matches('textarea, select')) {"
                                                                                                        "candidate = resolvedElement;"
                                                                                                    "}"
                                                                                                "}"
                                                                                                "if (!candidate) { return null; }"
                                                                                                "window.__browserLastEditableElement = candidate;"
                                                                                                "return candidate;"
                                                                                                "}"
                                                                                                "var target = browserEditableTargetAtPoint();"
                                                                                                "if (!target) { return ''; }"
                                                                                                "var tagName = target.tagName ? target.tagName.toLowerCase() : '';"
                                                                                                "var type = (target.type || '').toLowerCase();"
                                                                                                "if (tagName === 'textarea' || target.isContentEditable) { return 'text'; }"
                                                                                                "if (tagName === 'input' && !type) { return 'text'; }"
                                                                                                "return type;"];
    NSString *click = BrowserDOMInteractionService.clickScript;
    if (webView.youTubePlayer) {
        // YouTube handles other links such as channel names in the current
        // document. Keep the actual hit target and let the site handle it once.
        NSString *prepare = [NSString stringWithFormat:
            @"const activate=()=>{%@};"
             "const ticket=window[Symbol.for('com.hhq365.tvbro.watchClick')]?.defer(resolvedElement,activate);"
             "if(ticket)return ticket;activate();return 0;", click];
        NSInteger ticket = [[self.domInteractionService evaluateResolvedElementJavaScriptAtPoint:point
            webView:webView body:prepare] integerValue];
        if (ticket > 0) {
            [webView afterPlayerExit:^{
                BOOL opened = [self handleTargetBlankLink:link];
                NSString *resume = [NSString stringWithFormat:
                    @"window[Symbol.for('com.hhq365.tvbro.watchClick')]?.activate(%ld,%@)",
                    (long)ticket, opened ? @"false" : @"true"];
                [webView evaluateJavaScript:resume completion:^(__unused id result) {}];
            }];
            return YES;
        }
    } else {
        [self.domInteractionService evaluateResolvedElementJavaScriptAtPoint:point webView:webView body:click];
    }
    fieldType = fieldType.lowercaseString;
    if ([fieldType isEqualToString:@"date"] ||
        [fieldType isEqualToString:@"datetime"] ||
        [fieldType isEqualToString:@"datetime-local"] ||
        [fieldType isEqualToString:@"email"] ||
        [fieldType isEqualToString:@"month"] ||
        [fieldType isEqualToString:@"number"] ||
        [fieldType isEqualToString:@"password"] ||
        [fieldType isEqualToString:@"search"] ||
        [fieldType isEqualToString:@"tel"] ||
        [fieldType isEqualToString:@"text"] ||
        [fieldType isEqualToString:@"time"] ||
        [fieldType isEqualToString:@"url"] ||
        [fieldType isEqualToString:@"week"]) {
        [self presentEditableFieldPromptForFieldType:fieldType point:point webView:webView];
    }
    return YES;
}

@end
