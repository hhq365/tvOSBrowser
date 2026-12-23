#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Private, in-memory origin for one embedded player. No files or remote URLs.
@interface BrowserHLSServer : NSObject
- (nullable instancetype)init;
@property (nonatomic, readonly, copy) NSString *baseURL;
- (BOOL)putData:(NSData *)data forName:(NSString *)name;
- (void)removeNames:(NSArray<NSString *> *)names;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
