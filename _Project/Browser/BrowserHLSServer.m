#import "BrowserHLSServer.h"
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/socket.h>
#import <unistd.h>

static const NSUInteger StoreLimit = 72 * 1024 * 1024;
static const NSUInteger HeaderLimit = 8192;

static BOOL BrowserHLSName(NSString *name) {
    return [name isKindOfClass:NSString.class] && name.length <= 85 &&
        [name rangeOfString:@"\\A[a-zA-Z0-9_-]{1,80}\\.(m3u8|m4s|mp4)\\z" options:NSRegularExpressionSearch].location != NSNotFound;
}

static BOOL BrowserHLSNonblocking(int fd) {
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

@class BrowserHLSConnection;
@interface BrowserHLSServer ()
- (NSData *)resourceForPath:(NSString *)path;
- (void)finished:(BrowserHLSConnection *)connection;
@end

@interface BrowserHLSConnection : NSObject
- (instancetype)initWithSocket:(int)fd server:(BrowserHLSServer *)server queue:(dispatch_queue_t)queue;
- (void)close;
@end

@implementation BrowserHLSServer {
    NSString *_prefix;
    NSMutableDictionary<NSString *, NSData *> *_files;
    NSUInteger _size;
    NSMutableSet<BrowserHLSConnection *> *_clients;
    dispatch_queue_t _queue;
    dispatch_source_t _listener;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    struct sockaddr_in address = {
        .sin_len = sizeof(address), .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)
    };
    socklen_t length = sizeof(address);
    if (!BrowserHLSNonblocking(fd) || bind(fd, (struct sockaddr *)&address, length) ||
        listen(fd, 12) || getsockname(fd, (struct sockaddr *)&address, &length)) {
        close(fd);
        return nil;
    }
    _prefix = [NSString stringWithFormat:@"/%@/", NSUUID.UUID.UUIDString];
    _baseURL = [NSString stringWithFormat:@"http://127.0.0.1:%u%@", ntohs(address.sin_port), _prefix];
    _files = [NSMutableDictionary dictionary];
    _clients = [NSMutableSet set];
    _queue = dispatch_queue_create("com.hhq365.tvbro.hls",
        dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM));
    _listener = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _queue);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_listener, ^{ [weakSelf acceptClient:fd]; });
    dispatch_source_set_cancel_handler(_listener, ^{ close(fd); });
    dispatch_resume(_listener);
    return self;
}

- (void)acceptClient:(int)listener {
    int fd = accept(listener, NULL, NULL);
    if (fd < 0) return;
    int yes = 1;
    @synchronized (self) {
        if (!_clients || _clients.count >= 12 || !BrowserHLSNonblocking(fd) ||
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes))) {
            close(fd);
            return;
        }
        [_clients addObject:[[BrowserHLSConnection alloc] initWithSocket:fd server:self queue:_queue]];
    }
}

- (void)finished:(BrowserHLSConnection *)connection {
    @synchronized (self) { [_clients removeObject:connection]; }
}

- (BOOL)putData:(NSData *)data forName:(NSString *)name {
    if (!BrowserHLSName(name) || ![data isKindOfClass:NSData.class] || !data.length || data.length > StoreLimit) return NO;
    NSData *snapshot = data.copy;
    @synchronized (self) {
        NSData *old = _files[name];
        NSUInteger size = _size - old.length + snapshot.length;
        if (!_files || size > StoreLimit || (!old && _files.count >= 768)) return NO;
        _size = size;
        _files[name] = snapshot;
        return YES;
    }
}

- (void)removeNames:(NSArray<NSString *> *)names {
    @synchronized (self) {
        for (NSString *name in names) {
            _size -= _files[name].length;
            [_files removeObjectForKey:name];
        }
    }
}

- (NSData *)resourceForPath:(NSString *)path {
    if (![path hasPrefix:_prefix]) return nil;
    NSString *key = [path substringFromIndex:_prefix.length];
    @synchronized (self) { return _files[key]; }
}

- (void)stop {
    @synchronized (self) {
        if (!_listener) return;
        dispatch_source_cancel(_listener);
        _listener = nil;
        _files = nil;
        NSSet *clients = _clients;
        _clients = nil;
        dispatch_async(_queue, ^{
            for (BrowserHLSConnection *client in clients) [client close];
        });
    }
}

- (void)dealloc {
    [self stop];
}
@end

// AVFoundation asks for the first bytes of an asset before requesting the rest.
// A single contiguous range can be served directly from the immutable snapshot.
static NSRange BrowserHLSRange(NSString *value, NSUInteger size) {
    if ([value rangeOfString:@"\\Abytes=[0-9]*-[0-9]*\\z"
                    options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location == NSNotFound) return NSMakeRange(0, 0);
    NSArray<NSString *> *bounds = [[value substringFromIndex:6] componentsSeparatedByString:@"-"];
    if (!bounds.firstObject.length) {
        NSUInteger count = MIN((NSUInteger)bounds.lastObject.longLongValue, size);
        return NSMakeRange(size - count, count);
    }
    NSUInteger start = (NSUInteger)bounds.firstObject.longLongValue;
    NSUInteger end = bounds.lastObject.length ? MIN((NSUInteger)bounds.lastObject.longLongValue, size - 1) : size - 1;
    return NSMakeRange(start, start <= end ? end - start + 1 : 0);
}

@implementation BrowserHLSConnection {
    __weak BrowserHLSServer *_server;
    dispatch_queue_t _queue;
    dispatch_source_t _io, _deadline;
    dispatch_group_t _socketUsers;
    int _fd;
    NSMutableData *_request;
    NSData *_header, *_body;
    NSRange _range;
    NSUInteger _written;
}

- (instancetype)initWithSocket:(int)fd server:(BrowserHLSServer *)server queue:(dispatch_queue_t)queue {
    if (!(self = [super init])) return nil;
    _fd = fd;
    _server = server;
    _queue = queue;
    _socketUsers = dispatch_group_create();
    _request = [NSMutableData data];
    _deadline = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(_deadline, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_deadline, ^{ [weakSelf close]; });
    dispatch_resume(_deadline);
    [self watchForWrite:NO];
    return self;
}

- (void)watchForWrite:(BOOL)writing {
    if (_io) dispatch_source_cancel(_io);
    _io = dispatch_source_create(writing ? DISPATCH_SOURCE_TYPE_WRITE : DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_fd, 0, _queue);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_io, ^{
        if (writing) [weakSelf writeResponse];
        else [weakSelf readRequest];
    });
    dispatch_group_t users = _socketUsers;
    dispatch_group_enter(users);
    dispatch_source_set_cancel_handler(_io, ^{ dispatch_group_leave(users); });
    dispatch_resume(_io);
}

- (void)close {
    if (!_io) return;
    dispatch_source_cancel(_deadline);
    dispatch_source_cancel(_io);
    _io = nil;
    // Both the old read source and the write source may still own the fd.
    int fd = _fd;
    dispatch_group_notify(_socketUsers, _queue, ^{ close(fd); });
    [_server finished:self];
}

- (void)readRequest {
    char bytes[4096];
    ssize_t n = recv(_fd, bytes, sizeof(bytes), 0);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
    if (n <= 0 || _request.length + (NSUInteger)n > HeaderLimit) {
        [self close];
        return;
    }
    [_request appendBytes:bytes length:(NSUInteger)n];
    NSString *text = [[NSString alloc] initWithData:_request encoding:NSISOLatin1StringEncoding];
    NSRange end = [text rangeOfString:@"\r\n\r\n"];
    if (end.location == NSNotFound) return;
    _request = nil;
    [self prepareResponse:[[text substringToIndex:end.location] componentsSeparatedByString:@"\r\n"]];
    [self watchForWrite:YES];
}

- (void)prepareResponse:(NSArray<NSString *> *)lines {
    NSArray<NSString *> *parts = [lines.firstObject componentsSeparatedByString:@" "];
    BOOL head = [parts.firstObject isEqualToString:@"HEAD"];
    NSString *path = parts.count == 3 ? parts[1] : @"";
    NSString *type = [path hasSuffix:@".m3u8"] ? @"application/vnd.apple.mpegurl" :
        ([path.lastPathComponent hasPrefix:@"a"] ? @"audio/mp4" : @"video/mp4");
    NSString *status = @"200 OK", *extra = @"", *range = nil;
    if (head || [parts.firstObject isEqualToString:@"GET"]) {
        _body = [_server resourceForPath:path];
        if (!_body) status = @"404 Not Found";
    } else {
        status = @"405 Method Not Allowed";
        extra = @"Allow: GET, HEAD\r\n";
    }
    for (NSString *line in lines) {
        if ([line.lowercaseString hasPrefix:@"range:"]) {
            range = range ? @"" : [[line substringFromIndex:6] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        }
    }
    _range = NSMakeRange(0, _body.length);
    if (_body && range) {
        _range = BrowserHLSRange(range, _body.length);
        if (_range.length) {
            status = @"206 Partial Content";
            extra = [NSString stringWithFormat:@"Content-Range: bytes %lu-%lu/%lu\r\n",
                     (unsigned long)_range.location, (unsigned long)(NSMaxRange(_range) - 1), (unsigned long)_body.length];
        } else {
            status = @"416 Range Not Satisfiable";
            extra = [NSString stringWithFormat:@"Content-Range: bytes */%lu\r\n", (unsigned long)_body.length];
        }
    }
    NSString *header = [NSString stringWithFormat:
        @"HTTP/1.1 %@\r\nConnection: close\r\nCache-Control: no-store\r\nAccept-Ranges: bytes\r\n"
        "Access-Control-Allow-Origin: https://www.youtube.com\r\nAccess-Control-Allow-Credentials: true\r\n"
        "Content-Type: %@\r\nContent-Length: %lu\r\n%@\r\n", status, type, (unsigned long)_range.length, extra];
    _header = [header dataUsingEncoding:NSASCIIStringEncoding];
    if (head) _range.length = 0;
}

- (void)writeResponse {
    while (_written < _header.length + _range.length) {
        BOOL header = _written < _header.length;
        const uint8_t *bytes = header ? _header.bytes : _body.bytes;
        NSUInteger offset = header ? _written : _range.location + _written - _header.length;
        NSUInteger limit = header ? _header.length : NSMaxRange(_range);
        ssize_t n = send(_fd, bytes + offset, limit - offset, 0);
        if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
        if (n <= 0) break;
        _written += (NSUInteger)n;
    }
    [self close];
}
@end
