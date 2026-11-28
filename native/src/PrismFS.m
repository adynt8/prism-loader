#import "PrismFS.h"
#import "PrismLog.h"

#include <errno.h>
#include <sys/stat.h>

const NSUInteger PrismFSMaxBodySize = 16 * 1024 * 1024;
const NSUInteger PrismLogMaxBodySize = 256 * 1024;
const NSUInteger PrismLogMaxLines = 500;

static const NSUInteger kMaxComponents = 64;
static const NSUInteger kMaxComponentBytes = 255;

#pragma mark - Responses

@implementation PrismHTTPResponse

+ (instancetype)status:(NSInteger)status contentType:(NSString *)contentType body:(NSData *)body {
  PrismHTTPResponse *r = [[self alloc] init];
  r->_status = status;
  r->_contentType = [contentType copy];
  r->_body = [body copy];
  return r;
}

+ (instancetype)status:(NSInteger)status json:(id)object {
  NSError *error = nil;
  NSData *data = nil;
  if ([NSJSONSerialization isValidJSONObject:object]) {
    data = [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingSortedKeys error:&error];
  }
  if (!data) {
    return [self status:500
            contentType:@"application/json; charset=utf-8"
                   body:[@"{\"error\":\"Response could not be encoded\"}" dataUsingEncoding:NSUTF8StringEncoding]
                                 ?: [NSData data]];
  }
  return [self status:status contentType:@"application/json; charset=utf-8" body:data];
}

+ (instancetype)status:(NSInteger)status error:(NSString *)message {
  return [self status:status json:@{@"error" : message}];
}

@end

#pragma mark - Paths

typedef NS_ENUM(NSInteger, PrismPathCheck) {
  PrismPathOK,
  PrismPathInvalid,
  PrismPathSymlink,
};

/** Decodes and validates the components after /fs/<op>/. Returns nil if invalid. */
static NSArray<NSString *> *PrismDecodeComponents(NSArray<NSString *> *encoded) {
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  for (NSString *raw in encoded) {
    NSString *c = [raw stringByRemovingPercentEncoding];
    if (c == nil) return nil;
    if (c.length == 0 || [c isEqualToString:@"."]) continue;
    if ([c isEqualToString:@".."]) return nil;
    if ([c rangeOfString:@"/"].location != NSNotFound) return nil;
    if ([c rangeOfString:@"\\"].location != NSNotFound) return nil;
    if ([c rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location != NSNotFound) return nil;
    if ([c lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaxComponentBytes) return nil;
    [out addObject:c];
  }
  if (out.count > kMaxComponents) return nil;
  return out;
}

/** Refuses any symlink between the root and the target (the target included). */
static PrismPathCheck PrismCheckNoSymlinks(NSString *root, NSArray<NSString *> *components) {
  NSString *current = root;
  for (NSString *c in components) {
    current = [current stringByAppendingPathComponent:c];
    struct stat st;
    if (lstat(current.fileSystemRepresentation, &st) != 0) {
      // Nothing exists from here on, so nothing further can be a link.
      return errno == ENOENT ? PrismPathOK : PrismPathInvalid;
    }
    if (S_ISLNK(st.st_mode)) return PrismPathSymlink;
  }
  return PrismPathOK;
}

static BOOL PrismIsProtected(NSArray<NSString *> *components) {
  if (components.count != 1) return NO;
  NSString *name = components[0].lowercaseString;
  return [name isEqualToString:@"config.json"] || [name isEqualToString:@"prism.js"] ||
         [name isEqualToString:@"prism.log"] || [name isEqualToString:@"update-state.json"];
}

static NSString *PrismContentTypeFor(NSString *path) {
  NSString *ext = path.pathExtension.lowercaseString;
  if ([ext isEqualToString:@"json"]) return @"application/json; charset=utf-8";
  if ([ext isEqualToString:@"js"]) return @"application/javascript; charset=utf-8";
  if ([ext isEqualToString:@"css"]) return @"text/css; charset=utf-8";
  if ([ext isEqualToString:@"txt"] || [ext isEqualToString:@"md"]) return @"text/plain; charset=utf-8";
  if ([ext isEqualToString:@"png"]) return @"image/png";
  if ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"]) return @"image/jpeg";
  if ([ext isEqualToString:@"gif"]) return @"image/gif";
  if ([ext isEqualToString:@"webp"]) return @"image/webp";
  return @"application/octet-stream";
}

#pragma mark - Router

static NSString *gRoot = nil;
static PrismInfoProvider gInfoProvider = nil;

@implementation PrismRouter

+ (void)setRootDirectory:(NSString *)root {
  NSError *error = nil;
  if (![[NSFileManager defaultManager] createDirectoryAtPath:root
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:&error]) {
    PrismLog(@"Could not create %@: %@", root, error.localizedDescription);
  }
  // Resolve once (on iOS /var is a link to /private/var) so the per-request
  // symlink walk only has to look below the root.
  NSString *resolved = [root stringByResolvingSymlinksInPath].stringByStandardizingPath;
  @synchronized(self) {
    gRoot = [resolved copy];
  }
}

+ (NSString *)rootDirectory {
  @synchronized(self) {
    return gRoot;
  }
}

+ (void)setInfoProvider:(PrismInfoProvider)provider {
  @synchronized(self) {
    gInfoProvider = [provider copy];
  }
}

+ (PrismHTTPResponse *)handleMethod:(NSString *)method url:(NSURL *)url body:(NSData *)body {
  method = method.uppercaseString;
  NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
  NSMutableArray<NSString *> *segments = [NSMutableArray array];
  for (NSString *s in [(parts.percentEncodedPath ?: @"") componentsSeparatedByString:@"/"]) {
    if (s.length) [segments addObject:s];
  }

  if (segments.count == 1 && [segments[0] isEqualToString:@"info"]) {
    if (![method isEqualToString:@"GET"]) return [PrismHTTPResponse status:405 error:@"Use GET"];
    PrismInfoProvider provider;
    @synchronized(self) {
      provider = gInfoProvider;
    }
    return [PrismHTTPResponse status:200 json:provider ? provider() : @{@"name" : @"Prism"}];
  }

  if (segments.count == 1 && [segments[0] isEqualToString:@"log"]) {
    if (![method isEqualToString:@"POST"]) return [PrismHTTPResponse status:405 error:@"Use POST"];
    return [self logLines:body];
  }

  if (segments.count < 2 || ![segments[0] isEqualToString:@"fs"]) {
    return [PrismHTTPResponse status:404 error:@"Not found"];
  }

  NSString *root = [self rootDirectory];
  if (!root) return [PrismHTTPResponse status:503 error:@"Storage is not ready"];

  NSString *op = segments[1];
  NSArray<NSString *> *components =
      PrismDecodeComponents([segments subarrayWithRange:NSMakeRange(2, segments.count - 2)]);
  if (!components) return [PrismHTTPResponse status:400 error:@"Invalid path"];

  switch (PrismCheckNoSymlinks(root, components)) {
    case PrismPathOK:
      break;
    case PrismPathSymlink:
      return [PrismHTTPResponse status:403 error:@"Symlinks are not allowed"];
    case PrismPathInvalid:
      return [PrismHTTPResponse status:400 error:@"Path could not be checked"];
  }

  NSString *path = root;
  for (NSString *c in components) path = [path stringByAppendingPathComponent:c];

  if ([op isEqualToString:@"read"]) return [self readPath:path components:components method:method];
  if ([op isEqualToString:@"write"]) return [self writePath:path components:components method:method body:body];
  if ([op isEqualToString:@"delete"]) return [self deletePath:path components:components method:method];
  if ([op isEqualToString:@"exists"]) return [self existsPath:path method:method];
  if ([op isEqualToString:@"list"]) return [self listPath:path method:method];
  return [PrismHTTPResponse status:404 error:@"Unknown fs operation"];
}

/** Body: {"lines":[{"level":"info|warn|error|debug","text":"[Prism:scope] ..."}]} */
+ (PrismHTTPResponse *)logLines:(NSData *)body {
  if (body.length > PrismLogMaxBodySize) return [PrismHTTPResponse status:413 error:@"Too much log data"];
  id json = body.length ? [NSJSONSerialization JSONObjectWithData:body options:0 error:nil] : nil;
  NSArray *lines = [json isKindOfClass:[NSDictionary class]] ? json[@"lines"] : nil;
  if (![lines isKindOfClass:[NSArray class]]) return [PrismHTTPResponse status:400 error:@"Expected {\"lines\":[...]}"];
  NSUInteger count = 0;
  for (id entry in lines) {
    if (count >= PrismLogMaxLines) break;
    if (![entry isKindOfClass:[NSDictionary class]]) continue;
    NSString *text = entry[@"text"];
    if (![text isKindOfClass:[NSString class]] || text.length == 0) continue;
    // Anything that didn't come from Prism's logger is labelled as such.
    if (![text hasPrefix:@"[Prism"]) text = [@"[Prism:js] " stringByAppendingString:text];
    NSString *level = entry[@"level"];
    PrismLogLine(text, [level isKindOfClass:[NSString class]] && [level isEqualToString:@"error"]);
    count++;
  }
  return [PrismHTTPResponse status:200 json:@{@"ok" : @YES, @"count" : @(count)}];
}

+ (PrismHTTPResponse *)readPath:(NSString *)path components:(NSArray<NSString *> *)components method:(NSString *)method {
  if (![method isEqualToString:@"GET"]) return [PrismHTTPResponse status:405 error:@"Use GET"];
  if (components.count == 0) return [PrismHTTPResponse status:400 error:@"Missing path"];
  BOOL isDir = NO;
  if (![[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir]) {
    return [PrismHTTPResponse status:404 error:@"No such file"];
  }
  if (isDir) return [PrismHTTPResponse status:400 error:@"Path is a folder"];
  NSError *error = nil;
  NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:&error];
  if (!data) return [PrismHTTPResponse status:500 error:error.localizedDescription ?: @"Read failed"];
  return [PrismHTTPResponse status:200 contentType:PrismContentTypeFor(path) body:data];
}

+ (PrismHTTPResponse *)writePath:(NSString *)path
                      components:(NSArray<NSString *> *)components
                          method:(NSString *)method
                            body:(NSData *)body {
  if (![method isEqualToString:@"PUT"] && ![method isEqualToString:@"POST"]) {
    return [PrismHTTPResponse status:405 error:@"Use PUT or POST"];
  }
  if (components.count == 0) return [PrismHTTPResponse status:400 error:@"Missing path"];
  if (PrismIsProtected(components)) return [PrismHTTPResponse status:403 error:@"This file is read-only"];
  NSData *data = body ?: [NSData data];
  if (data.length > PrismFSMaxBodySize) return [PrismHTTPResponse status:413 error:@"File is too large"];

  NSFileManager *fm = [NSFileManager defaultManager];
  BOOL isDir = NO;
  if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir) {
    return [PrismHTTPResponse status:409 error:@"Path is a folder"];
  }
  NSError *error = nil;
  NSString *parent = path.stringByDeletingLastPathComponent;
  if (![fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:&error]) {
    return [PrismHTTPResponse status:409 error:@"Could not create the parent folder"];
  }
  if (![data writeToFile:path options:NSDataWritingAtomic error:&error]) {
    return [PrismHTTPResponse status:500 error:error.localizedDescription ?: @"Write failed"];
  }
  return [PrismHTTPResponse status:200 json:@{@"ok" : @YES, @"size" : @(data.length)}];
}

+ (PrismHTTPResponse *)deletePath:(NSString *)path components:(NSArray<NSString *> *)components method:(NSString *)method {
  if (![method isEqualToString:@"DELETE"] && ![method isEqualToString:@"POST"]) {
    return [PrismHTTPResponse status:405 error:@"Use DELETE or POST"];
  }
  if (components.count == 0) return [PrismHTTPResponse status:400 error:@"Refusing to delete the root folder"];
  if (PrismIsProtected(components)) return [PrismHTTPResponse status:403 error:@"This file is read-only"];
  NSFileManager *fm = [NSFileManager defaultManager];
  if (![fm fileExistsAtPath:path]) return [PrismHTTPResponse status:404 error:@"No such file"];
  NSError *error = nil;
  if (![fm removeItemAtPath:path error:&error]) {
    return [PrismHTTPResponse status:500 error:error.localizedDescription ?: @"Delete failed"];
  }
  return [PrismHTTPResponse status:200 json:@{@"ok" : @YES}];
}

+ (PrismHTTPResponse *)existsPath:(NSString *)path method:(NSString *)method {
  if (![method isEqualToString:@"GET"]) return [PrismHTTPResponse status:405 error:@"Use GET"];
  BOOL isDir = NO;
  BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir];
  return [PrismHTTPResponse status:200 json:@{@"exists" : @(exists), @"directory" : @(exists && isDir)}];
}

+ (PrismHTTPResponse *)listPath:(NSString *)path method:(NSString *)method {
  if (![method isEqualToString:@"GET"]) return [PrismHTTPResponse status:405 error:@"Use GET"];
  NSFileManager *fm = [NSFileManager defaultManager];
  BOOL isDir = NO;
  if (![fm fileExistsAtPath:path isDirectory:&isDir]) return [PrismHTTPResponse status:404 error:@"No such folder"];
  if (!isDir) return [PrismHTTPResponse status:400 error:@"Path is not a folder"];
  NSError *error = nil;
  NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:path error:&error];
  if (!names) return [PrismHTTPResponse status:500 error:error.localizedDescription ?: @"List failed"];

  NSMutableArray *entries = [NSMutableArray array];
  for (NSString *name in [names sortedArrayUsingSelector:@selector(compare:)]) {
    NSDictionary<NSFileAttributeKey, id> *attrs =
        [fm attributesOfItemAtPath:[path stringByAppendingPathComponent:name] error:nil];
    if (!attrs) continue;
    NSString *type = attrs[NSFileType];
    // Links are never followed by /fs, so don't advertise them.
    if ([type isEqualToString:NSFileTypeSymbolicLink]) continue;
    NSDate *modified = attrs[NSFileModificationDate];
    [entries addObject:@{
      @"name" : name,
      @"directory" : @([type isEqualToString:NSFileTypeDirectory]),
      @"size" : attrs[NSFileSize] ?: @0,
      @"modified" : @(modified ? (long long)(modified.timeIntervalSince1970 * 1000.0) : 0),
    }];
  }
  return [PrismHTTPResponse status:200 json:@{@"entries" : entries}];
}

@end
