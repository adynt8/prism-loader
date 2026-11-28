// Host tests for the https://prism.local router and URL protocol. Runs on
// macOS (same Foundation as iOS); the React Native hooks need the real app.
//
//   make test

#import <Foundation/Foundation.h>

#import "PrismFS.h"
#import "PrismLog.h"
#import "PrismURLProtocol.h"
#import "PrismVerify.h"

static int gFailures = 0;
static int gChecks = 0;

static void Check(bool ok, NSString *name) {
  gChecks++;
  if (!ok) gFailures++;
  printf("%s %s\n", ok ? "ok  " : "FAIL", name.UTF8String);
}

static NSURL *URL(NSString *path) {
  return [NSURL URLWithString:[@"https://prism.local" stringByAppendingString:path]];
}

static NSURL *Absolute(NSString *string) {
  return [NSURL URLWithString:string];
}

static PrismHTTPResponse *Call(NSString *method, NSString *path, NSString *body) {
  return [PrismRouter handleMethod:method url:URL(path) body:[body dataUsingEncoding:NSUTF8StringEncoding]];
}

static NSString *Text(PrismHTTPResponse *r) {
  return [[NSString alloc] initWithData:r.body encoding:NSUTF8StringEncoding] ?: @"";
}

static id JSON(PrismHTTPResponse *r) {
  return [NSJSONSerialization JSONObjectWithData:r.body options:0 error:nil];
}

/** Runs a request through a real NSURLSession built from `configuration`. */
static NSInteger Fetch(NSURLSessionConfiguration *configuration, NSString *method, NSString *path, NSString *body,
                       NSString **text) {
  NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL(path)];
  request.HTTPMethod = method;
  if (body) request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
  __block NSInteger status = -1;
  __block NSString *result = nil;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  [[session dataTaskWithRequest:request
              completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                if (!error && [response isKindOfClass:[NSHTTPURLResponse class]]) {
                  status = ((NSHTTPURLResponse *)response).statusCode;
                  result = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                }
                dispatch_semaphore_signal(done);
              }] resume];
  dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * (int64_t)NSEC_PER_SEC));
  [session finishTasksAndInvalidate];
  if (text) *text = result;
  return status;
}

static void TestRouter(NSString *root) {
  PrismHTTPResponse *r;

  r = Call(@"PUT", @"/fs/write/plugins/a%20b.json", @"{\"x\":1}");
  Check(r.status == 200, @"write creates parent folders");
  r = Call(@"GET", @"/fs/read/plugins/a%20b.json", nil);
  Check(r.status == 200 && [Text(r) isEqualToString:@"{\"x\":1}"], @"read returns what was written");
  Check([r.contentType hasPrefix:@"application/json"], @"read sets a JSON content type for .json");
  Check([[NSFileManager defaultManager] fileExistsAtPath:[root stringByAppendingPathComponent:@"plugins/a b.json"]],
        @"file lands under the root");

  r = Call(@"POST", @"/fs/write/notes.txt", @"hi");
  Check(r.status == 200, @"write accepts POST");

  r = Call(@"GET", @"/fs/exists/plugins", nil);
  Check(r.status == 200 && [JSON(r)[@"exists"] boolValue] && [JSON(r)[@"directory"] boolValue], @"exists: folder");
  r = Call(@"GET", @"/fs/exists/nope.txt", nil);
  Check(r.status == 200 && ![JSON(r)[@"exists"] boolValue], @"exists: missing");

  r = Call(@"GET", @"/fs/list", nil);
  NSArray *entries = JSON(r)[@"entries"];
  Check(r.status == 200 && entries.count == 2 && [entries[0][@"name"] isEqualToString:@"notes.txt"] &&
            [entries[1][@"name"] isEqualToString:@"plugins"] && [entries[1][@"directory"] boolValue],
        @"list root, sorted, with folder flag");
  r = Call(@"GET", @"/fs/list/plugins", nil);
  entries = JSON(r)[@"entries"];
  Check(r.status == 200 && entries.count == 1 && [entries[0][@"size"] integerValue] == 7, @"list subfolder with size");
  Check(Call(@"GET", @"/fs/list/notes.txt", nil).status == 400, @"list on a file is 400");
  Check(Call(@"GET", @"/fs/list/missing", nil).status == 404, @"list on a missing folder is 404");

  Check(Call(@"DELETE", @"/fs/delete/notes.txt", nil).status == 200, @"delete");
  Check(Call(@"GET", @"/fs/read/notes.txt", nil).status == 404, @"read after delete is 404");
  Check(Call(@"DELETE", @"/fs/delete/notes.txt", nil).status == 404, @"delete missing is 404");
  Check(Call(@"DELETE", @"/fs/delete", nil).status == 400, @"root can't be deleted");
  Check(Call(@"GET", @"/fs/read/plugins", nil).status == 400, @"read on a folder is 400");

  // Escapes.
  Check(Call(@"GET", @"/fs/read/..%2F..%2Fetc%2Fpasswd", nil).status == 400, @"encoded slash refused");
  Check(Call(@"GET", @"/fs/read/%2E%2E/secret", nil).status == 400, @"encoded .. refused");
  Check(Call(@"GET", @"/fs/read/a/../../secret", nil).status == 400, @"literal .. refused");
  Check(Call(@"PUT", @"/fs/write/a%00b", @"x").status == 400, @"NUL refused");
  Check(Call(@"PUT", @"/fs/write/a%5Cb", @"x").status == 400, @"backslash refused");

  NSString *outside = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
  [[NSFileManager defaultManager] createDirectoryAtPath:outside withIntermediateDirectories:YES attributes:nil error:nil];
  [@"secret" writeToFile:[outside stringByAppendingPathComponent:@"s.txt"] atomically:YES encoding:NSUTF8StringEncoding
                   error:nil];
  [[NSFileManager defaultManager] createSymbolicLinkAtPath:[root stringByAppendingPathComponent:@"link"]
                                       withDestinationPath:outside
                                                     error:nil];
  Check(Call(@"GET", @"/fs/read/link/s.txt", nil).status == 403, @"read through a symlink refused");
  Check(Call(@"PUT", @"/fs/write/link/new.txt", @"x").status == 403, @"write through a symlink refused");
  Check(![[NSFileManager defaultManager] fileExistsAtPath:[outside stringByAppendingPathComponent:@"new.txt"]],
        @"nothing written outside the root");
  Check(Call(@"DELETE", @"/fs/delete/link", nil).status == 403, @"symlink itself can't be deleted via /fs");
  r = Call(@"GET", @"/fs/list", nil);
  BOOL listsLink = NO;
  for (NSDictionary *e in JSON(r)[@"entries"]) {
    if ([e[@"name"] isEqualToString:@"link"]) listsLink = YES;
  }
  Check(!listsLink, @"list hides symlinks");
  [[NSFileManager defaultManager] removeItemAtPath:outside error:nil];

  // Loader files are read-only from JS.
  Check(Call(@"PUT", @"/fs/write/config.json", @"{}").status == 403, @"config.json is read-only");
  Check(Call(@"PUT", @"/fs/write/Prism.JS", @"x").status == 403, @"prism.js is read-only (any case)");
  Check(Call(@"PUT", @"/fs/write/sub/config.json", @"{}").status == 200, @"config.json in a subfolder is fine");

  // Methods, sizes, routing.
  Check(Call(@"GET", @"/fs/write/x", nil).status == 405, @"GET on write is 405");
  Check(Call(@"PUT", @"/fs/read/x", @"x").status == 405, @"PUT on read is 405");
  Check(Call(@"GET", @"/fs/bogus/x", nil).status == 404, @"unknown op is 404");
  Check(Call(@"GET", @"/nope", nil).status == 404, @"unknown route is 404");
  NSMutableData *big = [NSMutableData dataWithLength:PrismFSMaxBodySize + 1];
  Check([PrismRouter handleMethod:@"PUT" url:URL(@"/fs/write/big.bin") body:big].status == 413, @"oversized body is 413");

  // Log endpoint.
  r = Call(@"POST", @"/log",
           @"{\"lines\":[{\"level\":\"info\",\"text\":\"[Prism:test] hello\"},"
           @"{\"level\":\"error\",\"text\":\"no prefix\"},{\"text\":5},\"junk\"]}");
  Check(r.status == 200 && [JSON(r)[@"count"] integerValue] == 2, @"/log accepts lines, skips junk");
  Check(Call(@"POST", @"/log", @"not json").status == 400, @"/log rejects non-JSON");
  Check(Call(@"GET", @"/log", nil).status == 405, @"/log is POST only");
  NSMutableData *bigLog = [NSMutableData dataWithLength:PrismLogMaxBodySize + 1];
  Check([PrismRouter handleMethod:@"POST" url:URL(@"/log") body:bigLog].status == 413, @"/log body is capped");
  Check(Call(@"PUT", @"/fs/write/prism.log", @"x").status == 403, @"prism.log is read-only");
  Check(Call(@"PUT", @"/fs/write/boot.json", @"{}").status == 200, @"boot.json is writable");

  r = Call(@"GET", @"/info", nil);
  Check(r.status == 200 && [JSON(r)[@"name"] isEqualToString:@"Prism"], @"/info returns the provider's JSON");
  Check(Call(@"POST", @"/info", @"").status == 405, @"/info is GET only");
}

static void TestProtocol(void) {
  Check([PrismURLProtocol canInitWithRequest:[NSURLRequest requestWithURL:URL(@"/info")]], @"claims prism.local");
  Check(![PrismURLProtocol canInitWithRequest:[NSURLRequest requestWithURL:Absolute(@"https://example.com/")]],
        @"ignores other hosts");
  Check(![PrismURLProtocol canInitWithRequest:[NSURLRequest requestWithURL:Absolute(@"http://prism.local/info")]],
        @"ignores plain http");

  NSURLSessionConfiguration *def = [NSURLSessionConfiguration defaultSessionConfiguration];
  Check([def.protocolClasses.firstObject isEqual:[PrismURLProtocol class]], @"default configuration lists Prism first");
  NSURLSessionConfiguration *eph = [NSURLSessionConfiguration ephemeralSessionConfiguration];
  Check([eph.protocolClasses containsObject:[PrismURLProtocol class]], @"ephemeral configuration lists Prism");

  NSString *text = nil;
  // HTTPBody becomes HTTPBodyStream inside NSURLSession; this covers that path.
  Check(Fetch(def, @"PUT", @"/fs/write/session.txt", @"over the wire", &text) == 200, @"session PUT");
  Check(Fetch(eph, @"GET", @"/fs/read/session.txt", nil, &text) == 200 && [text isEqualToString:@"over the wire"],
        @"session GET reads it back");
  Check(Fetch(def, @"GET", @"/fs/read/missing.txt", nil, nil) == 404, @"session 404");
  Check(Fetch(def, @"GET", @"/info", nil, &text) == 200 && [text containsString:@"Prism"], @"session /info");
  Check(Fetch([NSURLSessionConfiguration defaultSessionConfiguration], @"DELETE", @"/fs/delete/session.txt", nil, nil) ==
            200,
        @"session DELETE");
}

// Update signatures, checked against fixtures made with a throwaway key
// (see scripts/sign.mjs in adynt8/prism for the format).
static void TestSignatures(void) {
  NSString *key = @"04e129098ed17537d46103269980aefcbb9cbaf4361e028c63ffd74c69ae6d7e7da8eb6d106b567422104666808bddfbc0a86f56b0e2c85a9a629cdcbbaa64e183";
  NSString *other = @"047506eff983e7e143d6b3e5301ead798002edffbeb6b9f50edbd9624ab4bf873a13844a4af7c85cac3602cccf917e99fa41b925f218c0aa92a7ebd32e28164316";
  NSString *good = @"{\"v\":1,\"platform\":\"ios\",\"seq\":500,\"sha256\":\"124c0d85f00fa49ddb30457f1f064e654c9127996e3a3d708bc9aff4df9cc7f7\",\"sig\":\"MEUCIQCmlbaRXY0y0x7kBlL/+FErQ2vcTD58hzfrx/YlrYf5WwIgYI+xMSnG771RQwH/iyMKz5/N7Hka5+r8iDRrEkN704c=\"}";
  NSString *forDesktop = @"{\"v\":1,\"platform\":\"desktop\",\"seq\":500,\"sha256\":\"124c0d85f00fa49ddb30457f1f064e654c9127996e3a3d708bc9aff4df9cc7f7\",\"sig\":\"MEQCIFqCm5oNxMlRfqRyYkykqjiy5PUKoERmINUZyrD8nujSAiA1uju2eKpGfqoIiTzCfK8bhFoNDXWBXjT00GZENwS2AA==\"}";
  NSString *wrongKey = @"{\"v\":1,\"platform\":\"ios\",\"seq\":500,\"sha256\":\"124c0d85f00fa49ddb30457f1f064e654c9127996e3a3d708bc9aff4df9cc7f7\",\"sig\":\"MEUCIQDEA9DLKFpE6qpTexVh6BQHaBcpi3E4aYxJDD420ZN1eQIgVGS/kh0+pGD6IQlO4lWOpsfzk7HFF4N+YC6bTPBSfEk=\"}";
  NSData *bundle = [@"prism test bundle\n" dataUsingEncoding:NSUTF8StringEncoding];
  NSData * (^data)(NSString *) = ^NSData *(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
  };

  Check(PrismSigningKeys().count == 0 || PrismSigningKeys().firstObject.length == 130, @"compiled-in keys are well formed");
  PrismSetSigningKeysForTesting(@[ key ]);
  long long seq = 0;
  NSString *why = nil;
  Check(PrismVerifyBundle(bundle, data(good), @"ios", 0, &seq, &why) && seq == 500, @"a signed build is accepted");
  Check(PrismVerifyBundle(bundle, data(good), @"ios", 500, &seq, &why), @"the same build again is accepted");
  Check(!PrismVerifyBundle(bundle, data(good), @"ios", 501, &seq, &why) && [why containsString:@"older than"],
        @"an older build is refused");
  NSData *changed = [@"prism test bundle\n// extra" dataUsingEncoding:NSUTF8StringEncoding];
  Check(!PrismVerifyBundle(changed, data(good), @"ios", 0, &seq, &why) && [why containsString:@"doesn't match"],
        @"a changed build is refused");
  Check(!PrismVerifyBundle(bundle, data(forDesktop), @"ios", 0, &seq, &why) && [why containsString:@"signed for desktop"],
        @"a build for another platform is refused");
  Check(!PrismVerifyBundle(bundle, data(wrongKey), @"ios", 0, &seq, &why) && [why containsString:@"Prism key"],
        @"a build signed with another key is refused");
  NSString *bumped = [good stringByReplacingOccurrencesOfString:@"\"seq\":500" withString:@"\"seq\":9999"];
  Check(![bumped isEqualToString:good] && !PrismVerifyBundle(bundle, data(bumped), @"ios", 0, &seq, &why),
        @"the sequence number is covered by the signature");
  for (NSString *junk in @[ @"", @"not json", @"{}", @"{\"v\":2}", @"[1]", @"{\"v\":1,\"platform\":\"ios\",\"seq\":1.5,\"sha256\":\"x\",\"sig\":\"x\"}" ]) {
    Check(!PrismVerifyBundle(bundle, data(junk), @"ios", 0, &seq, &why), [@"junk signature refused: " stringByAppendingString:junk]);
  }
  PrismSetSigningKeysForTesting(@[ other, key ]);
  Check(PrismVerifyBundle(bundle, data(good), @"ios", 0, &seq, &why), @"any of several keys is accepted");
  PrismSetSigningKeysForTesting(@[]);
  Check(!PrismVerifyBundle(bundle, data(good), @"ios", 0, &seq, &why), @"with no keys nothing verifies");
  PrismSetSigningKeysForTesting(nil);
}

int main(void) {
  @autoreleasepool {
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                                 [@"prism-test-" stringByAppendingString:[NSUUID UUID].UUIDString]];
    [PrismRouter setRootDirectory:root];
    root = [PrismRouter rootDirectory];
    [PrismRouter setInfoProvider:^NSDictionary *(void) {
      return @{@"name" : @"Prism", @"loaderVersion" : @"test"};
    }];
    PrismURLProtocolInstall();

    PrismLog(@"test line %d", 42);  // before the file is set: buffered

    TestRouter(root);
    TestProtocol();
    TestSignatures();

    NSString *logPath = [root stringByAppendingPathComponent:@"prism.log"];
    PrismLogSetFile(logPath);

    PrismLogFlush();
    NSString *logText = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:nil] ?: @"";
    Check([logText containsString:@"[Prism] test line 42"], @"native lines reach prism.log");
    Check([logText containsString:@"[Prism:test] hello"], @"JS lines from /log reach prism.log");
    Check([logText containsString:@"[Prism:js] no prefix"], @"unprefixed JS lines are labelled");

    [[NSFileManager defaultManager] removeItemAtPath:root error:nil];
    printf("\n%d/%d checks passed\n", gChecks - gFailures, gChecks);
    return gFailures == 0 ? 0 : 1;
  }
}
