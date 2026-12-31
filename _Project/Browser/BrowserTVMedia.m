#import "BrowserTVMedia.h"
#import "BrowserDOMInteractionService.h"
#import "BrowserNativeVideoPlayerViewController.h"
#import "BrowserWebView.h"
#import "BrowserYouTubePlayerView.h"

@implementation BrowserTVMedia

// The bundled function receives only internal command names and numeric IDs.
- (NSString *)mediaScript {
    static NSString *source;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"BrowserTVMedia" withExtension:@"js"];
        NSString *media = url ? [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil] : nil;
        if (media.length) {
            // Keep player adapters local to the evaluation, away from page globals.
            source = [NSString stringWithFormat:@"(() => { %@\n%@\nreturn tvBroMedia; })()",
                      BrowserDOMInteractionService.pagePlayerScript, media];
        }
    });
    return source;
}

- (NSString *)run:(NSString *)command videoID:(NSInteger)videoID inWebView:(BrowserWebView *)webView {
    NSString *source = self.mediaScript;
    if (!source.length) return nil;
    NSString *script = [NSString stringWithFormat:@"(%@)('%@',%ld)", source, command, (long)videoID];
    return [webView stringByEvaluatingJavaScriptFromString:script];
}

- (BOOL)hasVideoInWebView:(BrowserWebView *)webView {
    if (webView.youTubePlayer) return YES;
    return [[self run:@"has" videoID:0 inWebView:webView] isEqualToString:@"1"];
}

- (BOOL)usesPlayerControlsInWebView:(BrowserWebView *)webView {
    if (webView.youTubePlayer) return YES;
    return [[self run:@"playerControls" videoID:0 inWebView:webView] isEqualToString:@"1"];
}

- (BOOL)expandVideoInWebView:(BrowserWebView *)webView {
    if (webView.youTubePlayer) {
        webView.youTubePlayer.fullScreen = YES;
        return webView.youTubePlayer.isFullScreen;
    }
    return [[self run:@"expand" videoID:0 inWebView:webView] isEqualToString:@"1"];
}

- (BOOL)handleVideoControlAtPoint:(CGPoint)point inWebView:(BrowserWebView *)webView
                     usingDOMService:(BrowserDOMInteractionService *)dom {
    // Resolve the icon and its video in the same evaluation, including same-origin frames.
    NSString *source = self.mediaScript;
    if (!source.length) return NO;
    NSString *body = [NSString stringWithFormat:@"return (%@)('selectControl', 0, resolvedElement, x);", source];
    NSString *result = [dom evaluateResolvedElementJavaScriptAtPoint:point webView:webView body:body];
    if ([result isEqualToString:@"inline"]) return YES;
    if (![result isEqualToString:@"1"]) return NO;
    if (self.onVideoMode) self.onVideoMode();
    return YES;
}

- (void)checkPlayerMenuInWebView:(BrowserWebView *)webView completion:(void (^)(BOOL))completion {
    if (webView.youTubePlayer) {
        [webView.youTubePlayer checkSettingsVisible:completion];
        return;
    }
    // Keep the pointer available while the player has an open settings menu.
    [webView evaluateJavaScript:
        @"!!window[Symbol.for('com.hhq365.tvbro.video')]?.presentation?.player"
         "?.querySelector('.vjs-menu.vjs-lock-showing .vjs-menu-item,.ytp-settings-menu .ytp-menuitem')?.getClientRects().length"
        completion:^(id value) { completion([value isEqual:@YES]); }];
}

- (BOOL)selectFullScreenPlayerAtPoint:(CGPoint)point inWebView:(BrowserWebView *)webView
                       usingDOMService:(BrowserDOMInteractionService *)dom {
    // Hit-test and dispatch in one evaluation, without opening a link or
    // launching another player through normal page selection.
    NSString *body = [NSString stringWithFormat:
        @"const action=(%@)('playerClick',0,resolvedElement,x);"
         "if(action!=='click')return action;%@", self.mediaScript, BrowserDOMInteractionService.clickScript];
    NSString *result = [dom evaluateResolvedElementJavaScriptAtPoint:point webView:webView body:body];
    return ![result isEqualToString:@"exit"];
}

- (void)exitFullscreenInWebView:(BrowserWebView *)webView {
    if (webView.youTubePlayer) {
        webView.youTubePlayer.fullScreen = NO;
        return;
    }
    [self run:@"exit" videoID:0 inWebView:webView];
}

- (BOOL)controlVideoInWebView:(BrowserWebView *)webView press:(UIPressType)press {
    if (webView.youTubePlayer) return [webView.youTubePlayer control:press];
    NSString *command;
    switch (press) {
        case UIPressTypePlayPause:
        case UIPressTypeSelect:
            [webView cancelYouTubePlaybackRequest];
            command = @"toggle";
            break;
        case UIPressTypeLeftArrow: command = @"back"; break;
        case UIPressTypeRightArrow: command = @"forward"; break;
        case UIPressTypeUpArrow: command = @"fullscreen"; break;
        case UIPressTypeDownArrow: command = @"mute"; break;
        default: return NO;
    }
    return [[self run:command videoID:0 inWebView:webView] isEqualToString:@"1"];
}

- (void)showVideo:(NSDictionary *)video title:(NSString *)title
        inWebView:(BrowserWebView *)webView from:(UIViewController *)host {
    NSString *source = [video[@"url"] isKindOfClass:NSString.class] ? video[@"url"] : nil;
    NSURL *url = source.length ? [NSURL URLWithString:source] : nil;
    BOOL direct = url && [BrowserNativeVideoPlayerViewController canOpenPageVideoURL:url inWebView:webView];
    UIAlertController *options = [UIAlertController alertControllerWithTitle:title
        message:direct ? url.host : @"This video is available on the page only."
        preferredStyle:UIAlertControllerStyleAlert];
    __weak UIViewController *presenter = host;
    NSInteger videoID = [video[@"id"] integerValue];
    void (^addPageAction)(NSString *, NSString *) = ^(NSString *label, NSString *command) {
        [options addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                if ([[self run:command videoID:videoID inWebView:webView] isEqualToString:@"1"]) {
                    if (self.onVideoMode) self.onVideoMode();
                } else {
                    [self showVideosInWebView:webView from:presenter];
                }
            }]];
    };
    addPageAction(@"Play on page", @"select");
    addPageAction(@"Full screen on page", @"expand");
    if (direct) {
        NSURL *document = webView.pageURL;
        [options addAction:[UIAlertAction actionWithTitle:@"Open in native player" style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                if (![webView.pageURL isEqual:document] ||
                    ![BrowserNativeVideoPlayerViewController canOpenPageVideoURL:url inWebView:webView]) return;
                BrowserNativeVideoPlayerViewController *player =
                    [[BrowserNativeVideoPlayerViewController alloc] initWithURL:url title:title];
                [player takeOverVideoInWebView:webView];
                [presenter presentViewController:player animated:YES completion:nil];
            }]];
        if (self.onDownload) {
            [options addAction:[UIAlertAction actionWithTitle:@"Download" style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
                    if (self.onDownload) self.onDownload(url);
                }]];
        }
    }
    [options addAction:[UIAlertAction actionWithTitle:@"Back" style:UIAlertActionStyleCancel
        handler:^(__unused UIAlertAction *action) {
            [self showVideosInWebView:webView from:presenter];
        }]];
    [host presentViewController:options animated:YES completion:nil];
}

- (void)showVideosInWebView:(BrowserWebView *)webView from:(UIViewController *)host {
    NSString *result = webView.youTubePlayer ? nil : [self run:@"list" videoID:0 inWebView:webView];
    NSData *data = [result dataUsingEncoding:NSUTF8StringEncoding];
    id videos = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    UIAlertController *picker = [UIAlertController alertControllerWithTitle:@"Page videos"
        message:nil preferredStyle:UIAlertControllerStyleAlert];
    __weak UIViewController *presenter = host;
    if (webView.youTubePlayer) {
        [picker addAction:[UIAlertAction actionWithTitle:@"Full screen" style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                if ([self expandVideoInWebView:webView] && self.onVideoMode) self.onVideoMode();
            }]];
        [picker addAction:[UIAlertAction actionWithTitle:@"Reload YouTube player" style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                [webView afterPlayerExit:^{ [webView.youTubePlayer reloadPlayer]; }];
            }]];
    }
    NSUInteger number = 0;
    if ([videos isKindOfClass:NSArray.class]) {
        for (NSDictionary *video in videos) {
            if (![video isKindOfClass:NSDictionary.class] || ![video[@"id"] isKindOfClass:NSNumber.class] ||
                [video[@"id"] integerValue] <= 0) continue;
            NSString *name = [video[@"title"] isKindOfClass:NSString.class] ? video[@"title"] : @"Video";
            NSString *duration = [video[@"duration"] isKindOfClass:NSString.class] ? video[@"duration"] : @"";
            NSString *title = [NSString stringWithFormat:@"%lu. %@%@%@", (unsigned long)++number,
                [video[@"playing"] isEqual:@YES] ? @"▶ " : @"",
                duration.length ? [duration stringByAppendingString:@"  "] : @"", name];
            [picker addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
                    [self showVideo:video title:name inWebView:webView from:presenter];
                }]];
        }
    }
    if (!picker.actions.count) picker.message = @"No accessible videos found. Start a video on this page and try again.";
    [picker addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    [host presentViewController:picker animated:YES completion:nil];
}

@end
