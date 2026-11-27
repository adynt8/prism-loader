#import "PrismURLProtocol.h"
#import "PrismFS.h"
#import "PrismHook.h"
#import "PrismLog.h"

NSString *const PrismHost = @"prism.local";

/** Reads a request body stream, up to one byte past the limit. Returns nil on stream error. */
static NSData *PrismReadStream(NSInputStream *stream, NSUInteger limit) {
  NSMutableData *data = [NSMutableData data];
  uint8_t buffer[16 * 1024];
  [stream open];
  while (data.length <= limit) {
    NSInteger n = [stream read:buffer maxLength:sizeof(buffer)];
    if (n < 0) {
      [stream close];
      return nil;
    }
    if (n == 0) break;
    [data appendBytes:buffer length:(NSUInteger)n];
  }
  [stream close];
  return data;
}

@implementation PrismURLProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
  NSString *scheme = request.URL.scheme;
  NSString *host = request.URL.host;
  // Check for nil first: a message to nil returns 0, which is NSOrderedSame.
  return scheme != nil && host != nil && [scheme caseInsensitiveCompare:@"https"] == NSOrderedSame &&
         [host caseInsensitiveCompare:PrismHost] == NSOrderedSame;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
  return request;
}

- (void)startLoading {
  NSURLRequest *request = self.request;
  NSURL *url = request.URL;
  if (!url) {
    [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain
                                                                       code:NSURLErrorBadURL
                                                                   userInfo:nil]];
    return;
  }
  NSData *body = request.HTTPBody;
  if (!body && request.HTTPBodyStream) {
    // NSURLSession moves HTTPBody into a stream before protocols see it.
    body = PrismReadStream(request.HTTPBodyStream, PrismFSMaxBodySize);
  }

  PrismHTTPResponse *result;
  if (!body && request.HTTPBodyStream) {
    result = [PrismHTTPResponse status:400 error:@"Could not read the request body"];
  } else {
    @try {
      result = [PrismRouter handleMethod:request.HTTPMethod ?: @"GET" url:url body:body];
    } @catch (NSException *e) {
      PrismLog(@"Request %@ %@ threw %@: %@", request.HTTPMethod, url.path, e.name, e.reason);
      result = [PrismHTTPResponse status:500 error:@"Internal error"];
    }
  }

  NSDictionary<NSString *, NSString *> *headers = @{
    @"Content-Type" : result.contentType,
    @"Content-Length" : [NSString stringWithFormat:@"%lu", (unsigned long)result.body.length],
    @"Cache-Control" : @"no-store",
    @"Access-Control-Allow-Origin" : @"*",
  };
  NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url
                                                            statusCode:result.status
                                                           HTTPVersion:@"HTTP/1.1"
                                                          headerFields:headers];
  id<NSURLProtocolClient> client = self.client;
  [client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
  if (result.body.length) [client URLProtocol:self didLoadData:result.body];
  [client URLProtocolDidFinishLoading:self];
}

- (void)stopLoading {
  // Requests complete synchronously in -startLoading; nothing to cancel.
}

@end

#pragma mark - Session configuration hooks

void PrismURLProtocolAddToConfiguration(NSURLSessionConfiguration *configuration) {
  NSArray<Class> *existing = configuration.protocolClasses ?: @[];
  if ([existing containsObject:[PrismURLProtocol class]]) return;
  configuration.protocolClasses = [@[ [PrismURLProtocol class] ] arrayByAddingObjectsFromArray:existing];
}

typedef NSURLSessionConfiguration *(*PrismConfigFactory)(id, SEL);
// IMP-typed so PrismHookClassMethod can fill them before the swap.
static IMP gOrigDefault;
static IMP gOrigEphemeral;

static NSURLSessionConfiguration *PrismDefaultConfiguration(id self, SEL _cmd) {
  NSURLSessionConfiguration *configuration = ((PrismConfigFactory)gOrigDefault)(self, _cmd);
  if (configuration) PrismURLProtocolAddToConfiguration(configuration);
  return configuration;
}

static NSURLSessionConfiguration *PrismEphemeralConfiguration(id self, SEL _cmd) {
  NSURLSessionConfiguration *configuration = ((PrismConfigFactory)gOrigEphemeral)(self, _cmd);
  if (configuration) PrismURLProtocolAddToConfiguration(configuration);
  return configuration;
}

void PrismURLProtocolInstall(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    [NSURLProtocol registerClass:[PrismURLProtocol class]];

    Class cls = [NSURLSessionConfiguration class];
    if (!PrismHookClassMethod(cls, @selector(defaultSessionConfiguration), (IMP)PrismDefaultConfiguration,
                              &gOrigDefault)) {
      PrismLog(@"Could not hook +defaultSessionConfiguration; fetch() to %@ may fail", PrismHost);
    }
    if (!PrismHookClassMethod(cls, @selector(ephemeralSessionConfiguration), (IMP)PrismEphemeralConfiguration,
                              &gOrigEphemeral)) {
      PrismLog(@"Could not hook +ephemeralSessionConfiguration");
    }
    PrismLog(@"Serving https://%@", PrismHost);
  });
}
