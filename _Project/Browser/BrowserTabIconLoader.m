#import "BrowserTabIconLoader.h"
#import <ImageIO/ImageIO.h>

static const NSUInteger IconByteLimit = 512 * 1024;

static BOOL IsWebIconURL(NSURL *url) {
    return url.host.length && !url.user && !url.password &&
        [@[@"https", @"http"] containsObject:url.scheme.lowercaseString];
}

static NSData *InlineIconData(NSURL *url) {
    NSString *value = url.absoluteString;
    if (value.length > 2 * IconByteLimit || ![value.lowercaseString hasPrefix:@"data:image/"]) return nil;
    NSRange marker = [value rangeOfString:@";base64," options:NSCaseInsensitiveSearch];
    if (marker.location == NSNotFound) return nil;
    NSString *payload = [value substringFromIndex:NSMaxRange(marker)].stringByRemovingPercentEncoding;
    return payload.length ? [[NSData alloc] initWithBase64EncodedString:payload options:0] : nil;
}

static UIImage *IconThumbnail(NSData *data) {
    if (!data.length || data.length > IconByteLimit) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    // ICO files can contain several sizes. Prefer the first frame large enough for 2x.
    size_t frame = 0;
    NSUInteger bestWidth = 0;
    for (size_t i = 0, count = MIN(CGImageSourceGetCount(source), 16); i < count && bestWidth < 64; i++) {
        NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, i, NULL));
        NSUInteger width = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
        if (width > bestWidth) { frame = i; bestWidth = width; }
    }
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                              (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @64,
                              (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES};
    CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, frame, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumbnail) return nil;
    UIImage *image = [UIImage imageWithCGImage:thumbnail scale:2 orientation:UIImageOrientationUp];
    CGImageRelease(thumbnail);
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

@interface BrowserTabIconLoader () <NSURLSessionDataDelegate>
@property (nonatomic) NSURLSession *session;
@property (nonatomic) NSMutableData *bytes;
@property (nonatomic) NSURL *fallback;
@property (nonatomic, copy) void (^completion)(UIImage *);
@end

@implementation BrowserTabIconLoader

- (void)loadURL:(NSURL *)url fallbackURL:(NSURL *)fallbackURL completion:(void (^)(UIImage *))completion {
    self.completion = completion;
    self.fallback = [url isEqual:fallbackURL] ? nil : fallbackURL;
    [self start:url];
}

- (void)start:(NSURL *)url {
    if (!IsWebIconURL(url)) {
        [self decode:nil inlineURL:url];
        return;
    }
    if (!self.session) {
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.HTTPShouldSetCookies = NO;
        config.HTTPCookieStorage = nil;
        config.URLCredentialStorage = nil;
        config.timeoutIntervalForResource = 8;
        self.session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
    }
    self.bytes = [NSMutableData data];
    [[self.session dataTaskWithURL:url] resume];
}

- (void)cancel {
    self.completion = nil;
    [self.session invalidateAndCancel];
    self.session = nil;
    self.bytes = nil;
}

- (void)decode:(NSData *)data inlineURL:(NSURL *)url {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        UIImage *icon = IconThumbnail(url ? InlineIconData(url) : data);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.completion) return;
            if (!icon && self.fallback) {
                NSURL *fallback = self.fallback;
                self.fallback = nil;
                [self start:fallback];
                return;
            }
            void (^completion)(UIImage *) = self.completion;
            [self cancel];
            completion(icon);
        });
    });
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(IsWebIconURL(request.URL) ? request : nil);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    NSInteger status = [(NSHTTPURLResponse *)response statusCode];
    BOOL valid = status >= 200 && status < 300 && response.expectedContentLength <= (int64_t)IconByteLimit;
    completionHandler(valid ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (data.length > IconByteLimit - self.bytes.length) [task cancel];
    else [self.bytes appendData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (self.completion) [self decode:error ? nil : self.bytes inlineURL:nil];
    self.bytes = nil;
}

@end
