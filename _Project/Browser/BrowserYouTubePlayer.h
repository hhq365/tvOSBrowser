#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

static BOOL const kBrowserYouTubeNativeExtractionEnabled = NO;

// YouTube prefixes its document title with the signed-in notification count.
// Apply the same rule to live and restored tabs, leaving other sites untouched.
static inline NSString * _Nonnull BrowserTabPageTitle(NSString * _Nullable title, NSURL * _Nullable url) {
    NSString *name = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    NSString *host = url.host.lowercaseString;
    if (([host isEqual:@"youtube.com"] || [host hasSuffix:@".youtube.com"]) &&
        ([name hasPrefix:@"("] || [name hasPrefix:@"（"])) {
        NSRange count = [name rangeOfString:@"^(?:[(][0-9]{1,3}[+]?[)]|（[0-9]{1,3}[+]?）)\\s*"
                                   options:NSRegularExpressionSearch];
        if (count.location == 0) name = [name substringFromIndex:count.length];
    }
    return name;
}

// The thumbnail and the title should point at the same row on return.
#define BROWSER_YOUTUBE_CARD_SELECTOR "ytd-rich-item-renderer,ytd-video-renderer,ytd-playlist-video-renderer,ytm-video-with-context-renderer"

static inline BOOL BrowserYouTubeIsListURL(NSURL * _Nullable url) {
    if (![url.scheme.lowercaseString isEqualToString:@"https"] || url.user || url.password ||
        (url.port && url.port.integerValue != 443) ||
        ![@[@"www.youtube.com", @"youtube.com", @"m.youtube.com"] containsObject:url.host.lowercaseString]) return NO;

    NSString *path = url.path;
    return !path.length || [@[@"/", @"/results", @"/playlist", @"/feed"] containsObject:path] ||
        [path hasPrefix:@"/feed/"] || [path hasPrefix:@"/@"] || [path hasPrefix:@"/channel/"] ||
        [path hasPrefix:@"/c/"] || [path hasPrefix:@"/user/"];
}

static inline BOOL BrowserYouTubeIsHomeURL(NSURL * _Nullable url) {
    return (!url.path.length || [url.path isEqual:@"/"]) && BrowserYouTubeIsListURL(url);
}

// Desktop rich grids only. Search results, history, playlists, mobile and
// Shorts use different layouts that the column setting cannot change.
static inline BOOL BrowserYouTubeIsGridURL(NSURL * _Nullable url) {
    if (!BrowserYouTubeIsListURL(url) || [url.host.lowercaseString isEqualToString:@"m.youtube.com"]) return NO;
    NSString *path = url.path;
    if (!path.length || [path isEqualToString:@"/"] || [path isEqualToString:@"/feed/subscriptions"]) return YES;
    if (![path hasPrefix:@"/@"] && ![path hasPrefix:@"/channel/"] &&
        ![path hasPrefix:@"/c/"] && ![path hasPrefix:@"/user/"]) return NO;
    return [@[@"videos", @"streams"] containsObject:path.lastPathComponent];
}

static NSString * _Nonnull const BrowserYouTubeColumnsKey = @"TVYouTubeVideoColumns";

static inline NSInteger BrowserYouTubeColumnCount(void) {
    NSInteger count = [NSUserDefaults.standardUserDefaults integerForKey:BrowserYouTubeColumnsKey];
    return count >= 2 && count <= 6 ? count : 0; // Auto
}

static inline void BrowserSetYouTubeColumnCount(NSInteger count) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (count >= 2 && count <= 6) [defaults setInteger:count forKey:BrowserYouTubeColumnsKey];
    else [defaults removeObjectForKey:BrowserYouTubeColumnsKey];
}

// YouTube shares offsets as seconds or a duration such as 1h2m30s.
static inline NSInteger BrowserYouTubeStartSeconds(NSString * _Nullable value) {
    if (!value.length || value.length > 12) return 0;
    NSRegularExpression *duration = [NSRegularExpression
        regularExpressionWithPattern:@"\\A(?:([0-9]+)h)?(?:([0-9]+)m)?(?:([0-9]+)s?)?\\z"
        options:0 error:NULL];
    NSTextCheckingResult *match = [duration firstMatchInString:value options:0 range:NSMakeRange(0, value.length)];
    if (!match) return 0;
    NSInteger seconds = 0;
    for (NSUInteger i = 1; i <= 3; i++) {
        NSRange digits = [match rangeAtIndex:i];
        seconds *= 60;
        if (digits.location != NSNotFound) seconds += [value substringWithRange:digits].integerValue;
    }
    return seconds;
}

static inline NSString * _Nullable BrowserYouTubeParseVideo(NSURL * _Nullable url, NSInteger defaultStart,
                                                            NSInteger * _Nullable startSeconds) {
    if (![url.scheme.lowercaseString isEqualToString:@"https"] || url.user || url.password ||
        (url.port && url.port.integerValue != 443)) return nil;

    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSString *host = parts.host.lowercaseString;
    NSArray<NSString *> *path = [parts.path componentsSeparatedByString:@"/"];
    NSString *videoID = nil;
    if ([host isEqualToString:@"youtu.be"] && path.count == 2) {
        videoID = path.lastObject;
    } else if ([@[@"www.youtube.com", @"youtube.com", @"m.youtube.com"] containsObject:host]) {
        if (path.count == 3 && [@[@"shorts", @"live"] containsObject:path[1]]) {
            videoID = path.lastObject;
        } else if (![parts.path isEqualToString:@"/watch"]) {
            return nil;
        }
    } else {
        return nil;
    }

    // A link's t or start (including zero) overrides a position supplied by YouTube.
    NSInteger start = defaultStart;
    for (NSURLQueryItem *item in parts.queryItems) {
        if ([item.name isEqualToString:@"v"]) {
            if (videoID || !item.value.length) return nil;
            videoID = item.value;
        } else if (startSeconds && ([item.name isEqualToString:@"t"] || [item.name isEqualToString:@"start"])) {
            start = BrowserYouTubeStartSeconds(item.value);
        }
    }
    if (videoID.length != 11 ||
        [videoID rangeOfString:@"[^a-zA-Z0-9_-]" options:NSRegularExpressionSearch].location != NSNotFound) return nil;
    if (startSeconds) *startSeconds = start;
    return videoID;
}

static inline NSString * _Nullable BrowserYouTubeVideoID(NSURL * _Nullable url, NSInteger * _Nullable startSeconds) {
    return BrowserYouTubeParseVideo(url, 0, startSeconds);
}

// Only the current watch page in this tab owns a position. Keep an explicit
// link start (including zero) distinct from a new, untimed visit.
static inline NSDictionary * _Nullable BrowserYouTubeResumeRecord(NSURL * _Nullable url, NSInteger seconds) {
    if (seconds <= 0 || seconds > INT32_MAX || ![url.path isEqual:@"/watch"]) return nil;
    NSInteger start = -1;
    NSString *video = BrowserYouTubeParseVideo(url, -1, &start);
    return video ? @{@"video": video, @"linkStart": @(start), @"seconds": @(seconds)} : nil;
}

static inline NSInteger BrowserYouTubeResumeSeconds(NSDictionary * _Nullable record, NSURL * _Nullable url) {
    if (![record isKindOfClass:NSDictionary.class] || ![record[@"seconds"] isKindOfClass:NSNumber.class]) return 0;
    NSInteger seconds = [record[@"seconds"] integerValue];
    return [record isEqual:BrowserYouTubeResumeRecord(url, seconds)] ? seconds : 0;
}

// Keep the app Referer and any codec fallback marker when playback changes.
static inline NSURLRequest * _Nonnull BrowserYouTubeRequestAtPosition(NSURLRequest * _Nonnull request,
                                                                      NSInteger seconds, BOOL autoplay) {
    NSURLComponents *parts = [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO];
    NSMutableArray *items = [NSMutableArray array];
    for (NSURLQueryItem *item in parts.queryItems) {
        if ([item.name isEqual:@"start"] && seconds > 0) continue;
        [items addObject:[item.name isEqual:@"autoplay"] ?
            [NSURLQueryItem queryItemWithName:@"autoplay" value:autoplay ? @"1" : @"0"] : item];
    }
    if (seconds > 0) [items addObject:[NSURLQueryItem queryItemWithName:@"start" value:@(seconds).stringValue]];
    parts.queryItems = items;
    NSMutableURLRequest *updated = request.mutableCopy;
    updated.URL = parts.URL;
    return updated;
}

static inline NSURLRequest * _Nonnull BrowserYouTubePausedRequest(NSURLRequest * _Nonnull request, NSInteger seconds) {
    return BrowserYouTubeRequestAtPosition(request, seconds, NO);
}

static inline NSURLRequest * _Nullable BrowserYouTubeEmbedRequest(NSURL * _Nullable url,
                                                                 NSString * _Nullable bundleID, BOOL preview,
                                                                 NSInteger resumeSeconds, BOOL autoplay) {
    NSInteger start = 0;
    NSString *videoID = BrowserYouTubeParseVideo(url, resumeSeconds, preview ? NULL : &start);
    if (!videoID || !bundleID.length) return nil;
    NSString *player = [NSString stringWithFormat:@"https://www.youtube.com/embed/%@?playsinline=1&autoplay=%d",
                        videoID, autoplay ? 1 : 0];
    if (preview) player = [player stringByAppendingString:@"&mute=1&controls=0"];
    else if (start > 0) player = [player stringByAppendingFormat:@"&start=%ld", (long)start];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:player]];
    [request setValue:[@"https://" stringByAppendingString:bundleID.lowercaseString] forHTTPHeaderField:@"Referer"];
    return request;
}

static inline NSURLRequest * _Nullable BrowserYouTubePlayerRequest(NSURL * _Nullable url,
                                                                  NSString * _Nullable bundleID) {
    return BrowserYouTubeEmbedRequest(url, bundleID, NO, 0, YES);
}

static inline NSURLRequest * _Nullable BrowserYouTubePreviewRequest(NSURL * _Nullable url,
                                                                   NSString * _Nullable bundleID) {
    return BrowserYouTubeEmbedRequest(url, bundleID, YES, 0, YES);
}

// WebKit replaces the app Referer with the embed's own URL on location.reload().
// Reissue only the same foreground embed, allowing a new playback time and
// the adapter's one-shot fallback marker. A suspended player may turn off
// autoplay, never enable it. Never copy headers to a new target.
static inline NSURLRequest * _Nullable BrowserYouTubeRetryRequest(NSURLRequest * _Nullable original,
                                                                 NSURL * _Nullable target) {
    // Each retry may disable another decoder, never re-enable one that failed.
    NSArray *modes = @[@"", @"tvbro-vp9", @"tvbro-avc", @"tvbro-standard"];
    NSUInteger next = [modes indexOfObject:target.fragment ?: @""];
    if (next == NSNotFound || next <= [modes indexOfObject:original.URL.fragment ?: @""] ||
        ![original.HTTPMethod isEqual:@"GET"] || ![original valueForHTTPHeaderField:@"Referer"].length ||
        ![original.URL.scheme isEqual:@"https"] || ![original.URL.host isEqual:@"www.youtube.com"] ||
        ![original.URL.path hasPrefix:@"/embed/"])
        return nil;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:original.URL resolvingAgainstBaseURL:NO];
    NSURLComponents *retry = [NSURLComponents componentsWithURL:target resolvingAgainstBaseURL:NO];
    NSMutableArray *items = [NSMutableArray array];
    for (NSURLQueryItem *item in parts.queryItems) {
        if ([item.name isEqual:@"controls"] && [item.value isEqual:@"0"]) return nil;
        if ([item.name isEqual:@"autoplay"] && [item.value isEqual:@"1"] &&
            [retry.queryItems containsObject:[NSURLQueryItem queryItemWithName:@"autoplay" value:@"0"]]) {
            [items addObject:[NSURLQueryItem queryItemWithName:@"autoplay" value:@"0"]];
            continue;
        }
        if (![item.name isEqual:@"start"]) [items addObject:item];
    }
    NSURLQueryItem *start = retry.queryItems.lastObject;
    if ([start.name isEqual:@"start"]) {
        NSInteger seconds = BrowserYouTubeStartSeconds(start.value);
        if (seconds <= 0) return nil;
        [items addObject:[NSURLQueryItem queryItemWithName:@"start" value:@(seconds).stringValue]];
    }
    parts.queryItems = items;
    parts.fragment = target.fragment;
    if (![parts.URL isEqual:target]) return nil;
    NSMutableURLRequest *request = original.mutableCopy;
    request.URL = target;
    return request;
}

// Only hand the video and an explicit start time to another app. Never open
// an arbitrary URL supplied by an embedded player or forward tracking data.
static inline NSURL * _Nullable BrowserYouTubeAppURL(NSURL * _Nullable url, BOOL universalLink) {
    NSInteger start = 0;
    NSString *videoID = BrowserYouTubeVideoID(url, &start);
    if (!videoID) return nil;
    NSString *link = [NSString stringWithFormat:@"%@://www.youtube.com/watch?v=%@",
                      universalLink ? @"https" : @"youtube", videoID];
    if (start) link = [link stringByAppendingFormat:@"&t=%ld", (long)start];
    return [NSURL URLWithString:link];
}

// Keep the normal watch page (including its playlist and timestamp) in history.
static inline NSURL * _Nonnull BrowserYouTubeWatchURL(NSURL * _Nonnull url) {
    if ([url.path isEqualToString:@"/watch"]) return url;
    NSString *videoID = BrowserYouTubeVideoID(url, NULL);
    if (!videoID) return url;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    parts.host = @"www.youtube.com";
    parts.path = @"/watch";
    NSURLQueryItem *video = [NSURLQueryItem queryItemWithName:@"v" value:videoID];
    parts.queryItems = [@[video] arrayByAddingObjectsFromArray:parts.queryItems ?: @[]];
    return parts.URL ?: url;
}

// Convert document coordinates once. Scrolling then only needs the native offset.
static inline CGRect BrowserYouTubePlayerFrame(NSArray<NSNumber *> * _Nullable metrics, CGFloat viewWidth) {
    if (![metrics isKindOfClass:NSArray.class] || metrics.count < 5 || !isfinite(viewWidth) || viewWidth <= 0) return CGRectZero;
    for (NSUInteger i = 0; i < 5; i++) {
        if (![metrics[i] isKindOfClass:NSNumber.class] || !isfinite(metrics[i].doubleValue)) return CGRectZero;
    }
    if (metrics[2].doubleValue <= 0 || metrics[3].doubleValue <= 0 || metrics[4].doubleValue <= 0) return CGRectZero;
    CGFloat scale = viewWidth / metrics[4].doubleValue;
    return CGRectMake(metrics[0].doubleValue * scale, metrics[1].doubleValue * scale,
                      metrics[2].doubleValue * scale, metrics[3].doubleValue * scale);
}
