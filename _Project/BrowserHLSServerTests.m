#import <XCTest/XCTest.h>
#import "Browser/BrowserHLSBridge.h"
#import "Browser/BrowserHLSServer.h"

@interface BrowserHLSBridge (PlaylistTest)
- (id)processRequest:(NSDictionary *)body;
@end

@interface BrowserHLSServerTests : XCTestCase
@property (nonatomic) BrowserHLSServer *server;
@property (nonatomic) NSURL *baseURL;
@property (nonatomic) NSURLSession *session;
@property (nonatomic) NSHTTPURLResponse *response;
@end

@implementation BrowserHLSServerTests

- (void)setUp {
    [super setUp];
    self.continueAfterFailure = NO;
    self.server = [[BrowserHLSServer alloc] init];
    XCTAssertNotNil(self.server);
    self.baseURL = [NSURL URLWithString:self.server.baseURL];
    XCTAssertEqualObjects(self.baseURL.host, @"127.0.0.1");
    XCTAssertTrue([self.server.baseURL hasSuffix:@"/"]);
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 3;
    self.session = [NSURLSession sessionWithConfiguration:config];
}

- (void)tearDown {
    [self.session invalidateAndCancel];
    [self.server stop];
    [super tearDown];
}

- (NSData *)request:(NSString *)path method:(NSString *)method range:(NSString *)range status:(NSInteger)status {
    NSURL *url = [NSURL URLWithString:path relativeToURL:self.baseURL].absoluteURL;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = method;
    if (range) [request setValue:range forHTTPHeaderField:@"Range"];
    XCTestExpectation *done = [self expectationWithDescription:path];
    __block NSData *body;
    __block NSError *failure;
    [[self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        self.response = (NSHTTPURLResponse *)response;
        body = data;
        failure = error;
        [done fulfill];
    }] resume];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    if (status == 0) {
        XCTAssertNotNil(failure);
        XCTAssertNil(self.response);
    } else {
        XCTAssertNil(failure);
        XCTAssertEqual(self.response.statusCode, status);
    }
    return body;
}

- (void)testBridgePreservesAV1AndAACInMasterPlaylist {
    BrowserHLSBridge *bridge = [BrowserHLSBridge new];
    NSString *root = [bridge processRequest:@{@"op": @"open", @"id": @"1"}];
    XCTAssertNotNil(root);
    self.baseURL = [NSURL URLWithString:root];

    // Match the embed's separate video and audio tracks, including AV1 level 5.1.
    NSString *playlist = @"#EXTM3U\n#EXT-X-VERSION:7\n"
        "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aac\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"audio.m3u8\"\n"
        "#EXT-X-STREAM-INF:BANDWIDTH=8000000,AUDIO=\"aac\",CODECS=\"av01.0.13M.08,mp4a.40.2\"\nvideo.m3u8\n";
    NSData *data = [playlist dataUsingEncoding:NSASCIIStringEncoding];
    NSDictionary *put = @{@"op": @"put", @"id": @"1", @"name": @"index.m3u8",
                          @"data": [data base64EncodedStringWithOptions:0]};
    XCTAssertEqualObjects([bridge processRequest:put], @YES);
    XCTAssertEqualObjects([self request:@"index.m3u8" method:@"GET" range:nil status:200], data);
    XCTAssertEqualObjects(self.response.MIMEType.lowercaseString, @"application/vnd.apple.mpegurl");
    [bridge processRequest:@{@"op": @"close", @"id": @"1"}];
}

- (void)testPlaylistChangesAtTheSameURL {
    for (NSString *playlist in @[@"#EXTM3U\n#EXTINF:2,\nv1.m4s\n",
                                 @"#EXTM3U\n#EXTINF:2,\nv1.m4s\n#EXTINF:2,\nv2.m4s\n#EXT-X-ENDLIST\n"]) {
        NSData *data = [playlist dataUsingEncoding:NSUTF8StringEncoding];
        XCTAssertTrue([self.server putData:data forName:@"video.m3u8"]);
        XCTAssertEqualObjects([self request:@"video.m3u8" method:@"GET" range:nil status:200], data);
        XCTAssertEqualObjects(self.response.MIMEType.lowercaseString, @"application/vnd.apple.mpegurl");
        XCTAssertTrue([[self.response valueForHTTPHeaderField:@"Cache-Control"] containsString:@"no-store"]);
    }
}

- (void)testFragmentHeadAndRanges {
    NSData *data = [@"0123456789" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([self.server putData:data forName:@"v1.m4s"]);
    XCTAssertEqual([self request:@"v1.m4s" method:@"HEAD" range:nil status:200].length, 0u);
    XCTAssertEqualObjects([self.response valueForHTTPHeaderField:@"Content-Length"], @"10");
    XCTAssertEqualObjects([self.response valueForHTTPHeaderField:@"Accept-Ranges"], @"bytes");
    for (NSString *range in @[@"bytes=7-9", @"bytes=7-", @"bytes=-3", @"bytes=7-50"]) {
        NSData *result = [self request:@"v1.m4s" method:@"GET" range:range status:206];
        XCTAssertEqualObjects(result, [data subdataWithRange:NSMakeRange(7, 3)]);
        XCTAssertEqualObjects([self.response valueForHTTPHeaderField:@"Content-Range"], @"bytes 7-9/10");
    }
    [self request:@"v1.m4s" method:@"GET" range:@"bytes=10-" status:416];
    XCTAssertEqualObjects([self.response valueForHTTPHeaderField:@"Content-Range"], @"bytes */10");
}

- (void)testScopedFilesRemovalAndShutdown {
    NSData *data = [@"test" dataUsingEncoding:NSUTF8StringEncoding];
    for (NSString *name in @[@"../a.mp4", @"a.mp4?query", @"a.txt", @"a/b.m4s"])
        XCTAssertFalse([self.server putData:data forName:name]);
    XCTAssertTrue([self.server putData:data forName:@"a.mp4"]);
    [self request:@"/wrong/a.mp4" method:@"GET" range:nil status:404];
    XCTAssertEqualObjects([self request:@"a.mp4" method:@"GET" range:nil status:200], data);
    XCTAssertEqualObjects(self.response.MIMEType, @"audio/mp4");
    [self.server removeNames:@[@"a.mp4"]];
    [self request:@"a.mp4" method:@"GET" range:nil status:404];
    [self.server stop];
    XCTAssertFalse([self.server putData:data forName:@"a.mp4"]);
    [self request:@"a.mp4" method:@"GET" range:nil status:0];
}

@end
