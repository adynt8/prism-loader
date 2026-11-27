// Request router for https://prism.local, independent of NSURLProtocol so it
// can be unit tested on macOS.
//
//   GET          /info                 loader and bundle info (JSON)
//   POST         /log                  {"lines":[{level,text}]} into the system log and prism.log
//   GET          /fs/read/<path>       file contents, 404 if missing
//   PUT|POST     /fs/write/<path>      write the request body (creates folders)
//   DELETE|POST  /fs/delete/<path>     remove a file or folder, 404 if missing
//   GET          /fs/exists/<path>     {"exists":bool,"directory":bool}
//   GET          /fs/list[/<path>]     {"entries":[{name,directory,size,modified}]}
//
// Every <path> is relative to the root folder (Documents/Prism on device).
// Paths with "..", NUL bytes or any symlink along the way are refused, so
// nothing outside the root can be read or written. Root-level files the
// loader itself owns (config.json, prism.js, prism.log) are read-only from here.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/** Largest request body /fs/write accepts. */
extern const NSUInteger PrismFSMaxBodySize;
/** Limits for one POST /log. */
extern const NSUInteger PrismLogMaxBodySize;
extern const NSUInteger PrismLogMaxLines;

@interface PrismHTTPResponse : NSObject
@property (nonatomic, readonly) NSInteger status;
@property (nonatomic, readonly, copy) NSString *contentType;
@property (nonatomic, readonly, copy) NSData *body;
+ (instancetype)status:(NSInteger)status contentType:(NSString *)contentType body:(NSData *)body;
+ (instancetype)status:(NSInteger)status json:(id)object;
+ (instancetype)status:(NSInteger)status error:(NSString *)message;
@end

typedef NSDictionary *_Nonnull (^PrismInfoProvider)(void);

@interface PrismRouter : NSObject
/** Sets the sandbox root. The folder is created if it doesn't exist. */
+ (void)setRootDirectory:(NSString *)root;
+ (nullable NSString *)rootDirectory;
+ (void)setInfoProvider:(nullable PrismInfoProvider)provider;
/** Handles one request. `body` is nil when the request had none. */
+ (PrismHTTPResponse *)handleMethod:(NSString *)method url:(NSURL *)url body:(nullable NSData *)body;
@end

NS_ASSUME_NONNULL_END
