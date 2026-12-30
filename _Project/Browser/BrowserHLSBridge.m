#import "BrowserHLSBridge.h"
#import "BrowserHLSServer.h"
#import "BrowserYouTubePlayer.h"

#import <objc/message.h>

static NSString * const BrowserHLSHandler = @"tvBroHLS";
static const NSUInteger BrowserHLSMaxFileBytes = 16 * 1024 * 1024;
static const NSUInteger BrowserHLSMaxPlaylistBytes = 128 * 1024;

// WebKit is loaded dynamically on tvOS. Read only the known object getters.
static id BrowserHLSObject(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL BrowserHLSMatches(id value, NSUInteger limit, NSString *pattern) {
    if (![value isKindOfClass:NSString.class]) return NO;
    NSString *string = value;
    return string.length && string.length <= limit &&
        [string rangeOfString:pattern options:NSRegularExpressionSearch].length == string.length;
}

static BOOL BrowserHLSAllowsMessage(id message, id watchView, NSString *videoID) {
    id frame = BrowserHLSObject(message, @"frameInfo");
    SEL mainFrame = NSSelectorFromString(@"isMainFrame");
    if (![frame respondsToSelector:mainFrame] || !((BOOL (*)(id, SEL))objc_msgSend)(frame, mainFrame)) return NO;

    id origin = BrowserHLSObject(frame, @"securityOrigin");
    SEL portSelector = NSSelectorFromString(@"port");
    if (![origin respondsToSelector:portSelector]) return NO;
    NSInteger port = ((NSInteger (*)(id, SEL))objc_msgSend)(origin, portSelector);
    if ((port != 0 && port != 443) || ![BrowserHLSObject(origin, @"protocol") isEqual:@"https"] ||
        ![BrowserHLSObject(origin, @"host") isEqual:@"www.youtube.com"]) return NO;

    NSURLRequest *request = BrowserHLSObject(frame, @"request");
    NSURL *url = request.URL;
    if (watchView) {
        // frame.request may still refer to the list that loaded the document.
        // Verify its HTTPS origin and the live main-frame URL separately.
        NSURL *current = BrowserHLSObject(watchView, @"URL");
        return [url.scheme isEqual:@"https"] && [url.host isEqual:@"www.youtube.com"] &&
            !url.user && !url.password && (!url.port || url.port.integerValue == 443) &&
            [current.host isEqual:@"www.youtube.com"] &&
            [[NSURLComponents componentsWithURL:current resolvingAgainstBaseURL:NO].percentEncodedPath isEqual:@"/watch"] &&
            [BrowserYouTubeVideoID(current, NULL) isEqual:videoID];
    }
    return [url.scheme isEqual:@"https"] && [url.host isEqual:@"www.youtube.com"] &&
        !url.user && !url.password && (!url.port || url.port.integerValue == 443) &&
        BrowserHLSMatches([NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].percentEncodedPath,
                          18, @"^/embed/[A-Za-z0-9_-]{11}");
}

static BOOL BrowserHLSFilename(id name) {
    return BrowserHLSMatches(name, 85, @"^[A-Za-z0-9_-]{1,80}\\.(?:m3u8|mp4|m4s)");
}

static BOOL BrowserHLSValidRequest(NSDictionary *body) {
    if (![body isKindOfClass:NSDictionary.class] || !BrowserHLSMatches(body[@"id"], 48, @"^[A-Za-z0-9]+")) return NO;
    NSString *op = body[@"op"];
    if ([op isEqual:@"open"] || [op isEqual:@"close"]) return body.count == 2;
    if ([op isEqual:@"put"]) {
        NSString *data = body[@"data"], *name = body[@"name"];
        if (body.count != 4 || !BrowserHLSFilename(name) || ![data isKindOfClass:NSString.class]) return NO;
        NSUInteger limit = [name hasSuffix:@".m3u8"] ? BrowserHLSMaxPlaylistBytes : BrowserHLSMaxFileBytes;
        return data.length && data.length <= (limit + 2) / 3 * 4;
    }
    if ([op isEqual:@"remove"]) {
        NSArray *names = body[@"names"];
        if (body.count != 3 || ![names isKindOfClass:NSArray.class] || names.count > 768) return NO;
        for (id name in names) if (!BrowserHLSFilename(name)) return NO;
        return YES;
    }
    return NO;
}

// A playlist is input to the system player. Accept only the subset generated
// by the adapter. All references must stay relative to the same session.
static BOOL BrowserHLSValidPlaylist(NSData *data) {
    if (data.length > BrowserHLSMaxPlaylistBytes) return NO;
    NSString *text = [[NSString alloc] initWithData:data encoding:NSASCIIStringEncoding];
    if (![text hasPrefix:@"#EXTM3U\n"]) return NO;
    static NSRegularExpression *allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSRegularExpression regularExpressionWithPattern:
            @"^(?:#EXTM3U|#EXTINF:[0-9]+(?:\\.[0-9]+)?,|[A-Za-z0-9_-]{1,80}\\.(?:m3u8|m4s)|"
             "#EXT-X-(?:INDEPENDENT-SEGMENTS|DISCONTINUITY|ENDLIST|PLAYLIST-TYPE:(?:VOD|EVENT)|"
             "(?:VERSION|TARGETDURATION|MEDIA-SEQUENCE|DISCONTINUITY-SEQUENCE):[0-9]+|"
             "START:TIME-OFFSET=-?[0-9]+(?:\\.[0-9]+)?(?:,PRECISE=(?:YES|NO))?|"
             "MAP:URI=\"[A-Za-z0-9_-]{1,80}\\.mp4\"|STREAM-INF:[A-Za-z0-9_,.=\"-]+|"
             "MEDIA:TYPE=AUDIO,(?:(?:GROUP-ID|NAME|CHANNELS)=\"[A-Za-z0-9_-]+\",|"
             "(?:DEFAULT|AUTOSELECT)=(?:YES|NO),)*URI=\"[A-Za-z0-9_-]{1,80}\\.m3u8\"))\\z"
            options:0 error:nil];
    });
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        if (line.length > 1024 || ![allowed firstMatchInString:line options:0 range:NSMakeRange(0, line.length)]) return NO;
    }
    return YES;
}

static BOOL BrowserHLSValidFile(NSString *name, NSData *data) {
    if (data.length < 8 || data.length > BrowserHLSMaxFileBytes) return NO;
    if ([name hasSuffix:@".m3u8"]) return BrowserHLSValidPlaylist(data);
    const uint8_t *box = (const uint8_t *)data.bytes + 4;
    if ([name hasSuffix:@".mp4"]) return !memcmp(box, "ftyp", 4) || !memcmp(box, "moov", 4);
    return !memcmp(box, "moof", 4) || !memcmp(box, "styp", 4);
}

@implementation BrowserHLSBridge {
    __weak id _controller;
    __weak id _watchView;
    void (^_watchEvent)(NSString *, NSString *, NSInteger, BOOL);
    id _world;
    NSUInteger _pendingCount;
    NSUInteger _pendingBytes;

    // Only the serial queue owns session state. A delayed close from an old
    // source cannot tear down the new server after a seek or quality switch.
    dispatch_queue_t _queue;
    BrowserHLSServer *_server;
    NSString *_session;
}

- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.hhq365.tvbro.hls.messages", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

+ (instancetype)installOnContentController:(id)controller {
    SEL add = NSSelectorFromString(@"addScriptMessageHandlerWithReply:contentWorld:name:");
    SEL remove = NSSelectorFromString(@"removeScriptMessageHandlerForName:contentWorld:");
    id world = BrowserHLSObject(NSClassFromString(@"WKContentWorld"), @"pageWorld");
    if (!world || ![controller respondsToSelector:add] || ![controller respondsToSelector:remove]) return nil;
    BrowserHLSBridge *bridge = [self new];
    bridge->_controller = controller;
    bridge->_world = world;
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(controller, add, bridge, world, BrowserHLSHandler);
    return bridge;
}

- (void)bindWatchView:(id)view onEvent:(void (^)(NSString *, NSString *, NSInteger, BOOL))handler {
    _watchView = view;
    _watchEvent = [handler copy];
}

- (void)closeSession {
    [_server stop];
    _server = nil;
    _session = nil;
}

- (void)reset {
    dispatch_async(_queue, ^{ [self closeSession]; });
}

- (void)invalidate {
    id controller = _controller;
    if (controller) {
        _controller = nil;
        SEL remove = NSSelectorFromString(@"removeScriptMessageHandlerForName:contentWorld:");
        ((void (*)(id, SEL, id, id))objc_msgSend)(controller, remove, BrowserHLSHandler, _world);
    }
    [self reset];
}

- (id)processRequest:(NSDictionary *)body {
    NSString *op = body[@"op"], *session = body[@"id"];
    if ([op isEqual:@"open"]) {
        [self closeSession];
        _server = [BrowserHLSServer new];
        if (_server) _session = session;
        return _server.baseURL;
    }
    if (![_session isEqual:session]) return nil;
    if ([op isEqual:@"close"]) {
        [self closeSession];
    } else if ([op isEqual:@"remove"]) {
        [_server removeNames:body[@"names"]];
    } else {
        NSString *name = body[@"name"];
        NSData *data = [[NSData alloc] initWithBase64EncodedString:body[@"data"] options:0];
        if (!BrowserHLSValidFile(name, data) || ![_server putData:data forName:name]) return nil;
    }
    return @YES;
}

- (void)userContentController:(id)controller didReceiveScriptMessage:(id)message
                 replyHandler:(void (^)(id, NSString *))reply {
    NSDictionary *body = BrowserHLSObject(message, @"body");
    NSString *videoID = _watchEvent && [body isKindOfClass:NSDictionary.class] ? body[@"videoID"] : nil;
    id view = _watchView;
    if (!_controller || controller != _controller || _pendingCount >= 32 ||
        (_watchEvent && (!view || !BrowserHLSMatches(videoID, 11, @"^[A-Za-z0-9_-]{11}"))) ||
        !BrowserHLSAllowsMessage(message, view, videoID)) {
        reply(nil, @"HLS unavailable");
        return;
    }
    if (_watchEvent) {
        NSString *op = body[@"op"];
        if ([op isEqual:@"position"] || [op isEqual:@"fallback"]) {
            NSNumber *time = body[@"seconds"], *paused = body[@"paused"];
            if (body.count != 4 || ![time isKindOfClass:NSNumber.class] || time == (id)kCFBooleanTrue ||
                time == (id)kCFBooleanFalse || time.integerValue < 0 || time.integerValue > INT32_MAX ||
                time.doubleValue != time.integerValue || (paused != (id)kCFBooleanTrue && paused != (id)kCFBooleanFalse)) {
                reply(nil, @"Invalid watch event");
                return;
            }
            _watchEvent(videoID, op, time.integerValue, paused.boolValue);
            reply(@YES, nil);
            return;
        }
        NSMutableDictionary *payload = body.mutableCopy;
        [payload removeObjectForKey:@"videoID"];
        body = payload;
    }
    if (!BrowserHLSValidRequest(body)) {
        reply(nil, @"Invalid HLS request");
        return;
    }
    NSUInteger bytes = [body[@"data"] length];
    if (_pendingBytes + bytes > 48 * 1024 * 1024) {
        reply(nil, @"HLS queue full");
        return;
    }
    _pendingBytes += bytes;
    _pendingCount++;
    dispatch_async(_queue, ^{
        @autoreleasepool {
            id result = [self processRequest:body];
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_pendingBytes -= bytes;
                self->_pendingCount--;
                reply(result, result ? nil : @"HLS request failed");
            });
        }
    });
}

@end
