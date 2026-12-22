#import "BrowserTVMedia.h"
#import "BrowserNativeVideoPlayerViewController.h"
#import "BrowserWebView.h"

@implementation BrowserTVMedia

// Only internal command names and a numeric identifier enter the script. Keep
// identifiers in a per-page WeakMap so reordering/removing videos is safe.
- (NSString *)run:(NSString *)command videoID:(NSInteger)videoID inWebView:(BrowserWebView *)webView {
    NSString *script = [NSString stringWithFormat:
        @"(function(command,id){"
         "const videos=[];"
         "function collect(doc){"
           "if(!doc)return;"
           "for(const v of doc.querySelectorAll('video'))videos.push(v);"
           "for(const frame of doc.querySelectorAll('iframe,frame')){"
             "try{collect(frame.contentDocument);}catch(_){}"
           "}"
         "}"
         "collect(document);"
         "if(!videos.length)return '0';"
         "if(command==='has')return '1';"
         "const key=Symbol.for('com.hhq365.tvbro.video');"
         "const state=window[key]||(window[key]={ids:new WeakMap(),next:Date.now(),selected:0});"
         "function uid(v){"
           "if(!state.ids.has(v))state.ids.set(v,++state.next);"
           "return state.ids.get(v);"
         "}"
         "const playing=v=>!v.paused&&!v.ended;"
         "if(command==='list')return JSON.stringify(videos.map(v=>{"
           "const source=v.querySelector('source[src]');"
           "const url=v.currentSrc||v.src||(source&&source.src)||'';"
           "return {id:uid(v),playing:playing(v),"
             "title:(v.title||v.getAttribute('aria-label')||v.ownerDocument.title||'Video').slice(0,120),"
             "url:/^https?:[/][/]/i.test(url)?url:'',"
             "duration:v.duration===Infinity?'Live':Number.isFinite(v.duration)?"
                "Math.floor(v.duration/60)+':'+String(Math.floor(v.duration)%%60).padStart(2,'0'):''};"
         "}));"
         "let video=videos.find(v=>uid(v)===(id||state.selected));"
         "if(id&&!video)return '0';"
         "if(!video){"
           "let best=-1;"
           "for(const v of videos){"
             "const r=v.getBoundingClientRect();"
             "const area=Math.max(0,Math.min(r.right,innerWidth)-Math.max(r.left,0))*"
                        "Math.max(0,Math.min(r.bottom,innerHeight)-Math.max(r.top,0));"
             "const score=area+(playing(v)?innerWidth*innerHeight+1:0);"
             "if(score>best){video=v;best=score;}"
           "}"
         "}"
         "const doc=video.ownerDocument;"
         "const attempt=result=>{if(result&&result.catch)result.catch(()=>{});};"
         "try{"
           "switch(command){"
             "case 'select':"
               "state.selected=id;"
               "for(const v of videos)if(v!==video&&playing(v))v.pause();"
               "attempt(video.play());break;"
             "case 'toggle':if(playing(video))video.pause();else attempt(video.play());break;"
             "case 'back':case 'forward':{"
               "const ranges=video.seekable;"
               "const lo=ranges.length?ranges.start(0):0;"
               "const hi=ranges.length?ranges.end(ranges.length-1):video.duration;"
               "const target=video.currentTime+(command==='back'?-10:10);"
               "video.currentTime=Math.max(lo,Number.isFinite(hi)?Math.min(hi,target):target);break;"
             "}"
             "case 'mute':video.muted=!video.muted;break;"
             "case 'fullscreen':"
               "if(doc.fullscreenElement)attempt(doc.exitFullscreen());"
               "else if(doc.webkitFullscreenElement)doc.webkitExitFullscreen();"
               "else if(video.webkitDisplayingFullscreen)video.webkitExitFullscreen();"
               "else if(video.requestFullscreen)attempt(video.requestFullscreen());"
               "else if(video.webkitRequestFullscreen)video.webkitRequestFullscreen();"
               "else if(video.webkitEnterFullscreen)video.webkitEnterFullscreen();"
               "break;"
           "}"
         "}catch(_){if(command==='select')return '0';}"
         "return '1';"
        "})('%@',%ld)", command, (long)videoID];
    return [webView stringByEvaluatingJavaScriptFromString:script];
}

- (BOOL)hasVideoInWebView:(BrowserWebView *)webView {
    return [[self run:@"has" videoID:0 inWebView:webView] isEqualToString:@"1"];
}

- (BOOL)controlVideoInWebView:(BrowserWebView *)webView press:(UIPressType)press {
    NSString *command;
    switch (press) {
        case UIPressTypePlayPause:
        case UIPressTypeSelect: command = @"toggle"; break;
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
    BOOL direct = url.host.length && !url.user && !url.password &&
        [@[@"https", @"http"] containsObject:url.scheme.lowercaseString];
    UIAlertController *options = [UIAlertController alertControllerWithTitle:title
        message:direct ? url.host : @"This video is available on the page only."
        preferredStyle:UIAlertControllerStyleAlert];
    __weak UIViewController *presenter = host;
    NSInteger videoID = [video[@"id"] integerValue];
    [options addAction:[UIAlertAction actionWithTitle:@"Play on page" style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            if ([[self run:@"select" videoID:videoID inWebView:webView] isEqualToString:@"1"]) {
                if (self.onVideoMode) self.onVideoMode();
            } else {
                [self showVideosInWebView:webView from:presenter];
            }
        }]];
    if (direct) {
        [options addAction:[UIAlertAction actionWithTitle:@"Open in native player" style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                BrowserNativeVideoPlayerViewController *player =
                    [[BrowserNativeVideoPlayerViewController alloc] initWithURL:url title:title];
                [webView pauseAllMediaPlayback];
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
    NSString *result = [self run:@"list" videoID:0 inWebView:webView];
    NSData *data = [result dataUsingEncoding:NSUTF8StringEncoding];
    id videos = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    UIAlertController *picker = [UIAlertController alertControllerWithTitle:@"Page videos"
        message:nil preferredStyle:UIAlertControllerStyleAlert];
    __weak UIViewController *presenter = host;
    if ([videos isKindOfClass:NSArray.class]) {
        for (NSDictionary *video in videos) {
            if (![video isKindOfClass:NSDictionary.class] || ![video[@"id"] isKindOfClass:NSNumber.class] ||
                [video[@"id"] integerValue] <= 0) continue;
            NSString *name = [video[@"title"] isKindOfClass:NSString.class] ? video[@"title"] : @"Video";
            NSString *duration = [video[@"duration"] isKindOfClass:NSString.class] ? video[@"duration"] : @"";
            NSString *title = [NSString stringWithFormat:@"%lu. %@%@%@", (unsigned long)picker.actions.count + 1,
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
