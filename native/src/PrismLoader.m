// Prism native loader. Loads the Prism JS runtime into React Native before
// Discord's own bundle, and serves https://prism.local for it.
//
// Bridgeless (New Architecture, Discord 355+):
//   -[RCTInstance _loadScriptFromSource:(RCTSource *)source]
// Legacy bridge (fallback):
//   -[RCTCxxBridge executeApplicationScript:(NSData *)script url:(NSURL *)url async:(BOOL)async]
//
// Both hooks call the original method twice: first with Prism's source, then
// with Discord's. Each call only schedules evaluation on the JS thread, and
// the scheduler runs them in the order they were queued, so Prism finishes
// before Discord's bundle starts. Work React Native buffers until "the
// bundle" has loaded (surface start) is flushed after the first script, but
// it is queued behind Discord's script, which is already waiting. That is why
// both calls must happen back to back on the same thread, never async.

#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>

#import "PrismBundle.h"
#import "PrismFS.h"
#import "PrismHook.h"
#import "PrismLog.h"
#import "PrismURLProtocol.h"

#ifndef PRISM_VERSION
#define PRISM_VERSION "dev"
#endif

static NSString *const kPrismScriptURL = @"https://prism.local/prism.js";
static NSString *const kPrismPreludeURL = @"https://prism.local/prelude.js";

/** Hermes bytecode files start with this magic number (little endian). */
static const uint64_t kHermesMagic = 0x1F1903C103BC1FC6ULL;

#pragma mark - Injection state

static char kInjectedKey;
static PrismBundle *gInjectedBundle;
static NSUInteger gInjectionCount;

/**
 * A stand-in for RCTSource if the real class can't be filled in. RCTInstance
 * only reads these properties, so any object that has them works.
 */
@interface PrismScriptSource : NSObject
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, strong) NSData *data;
@property (nonatomic, assign) NSUInteger length;
@property (nonatomic, assign) NSInteger filesChangedCount;
@end

@implementation PrismScriptSource
@end

static id PrismMakeSource(NSURL *url, NSData *data) {
  Class cls = objc_getClass("RCTSource");
  if (cls) {
    @try {
      // RCTSource's properties are readonly; KVC sets the backing ivars.
      id source = [[cls alloc] init];
      [source setValue:url forKey:@"url"];
      [source setValue:data forKey:@"data"];
      [source setValue:@(data.length) forKey:@"length"];
      return source;
    } @catch (NSException *e) {
      PrismLog(@"Could not fill RCTSource (%@); using a stand-in", e.reason);
    }
  }
  PrismScriptSource *source = [[PrismScriptSource alloc] init];
  source.url = url;
  source.data = data;
  source.length = data.length;
  return source;
}

/**
 * A one-line script run just before the runtime:
 *   globalThis.__PRISM_NATIVE__ = { loaderVersion, bundleSource, boot: <boot.json> };
 * boot.json holds preferences the runtime needs before Discord renders
 * (theme, experiments, built-in plugins); reading it here keeps that synchronous.
 */
static NSData *PrismPrelude(PrismBundle *bundle) {
  NSDictionary *boot = @{};
  NSString *path = [PrismRootDirectory() stringByAppendingPathComponent:@"boot.json"];
  NSData *raw = [NSData dataWithContentsOfFile:path];
  if (raw.length > 256 * 1024) {
    PrismLog(@"boot.json is too large; ignoring it");
  } else if (raw.length) {
    id json = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
    if ([json isKindOfClass:[NSDictionary class]]) {
      boot = json;
    } else {
      PrismLog(@"boot.json is not a JSON object; ignoring it");
    }
  }
  NSDictionary *info = @{
    @"loaderVersion" : @PRISM_VERSION,
    @"bundleSource" : PrismBundleSourceName(bundle.source),
    @"boot" : boot,
  };
  NSData *json = [NSJSONSerialization dataWithJSONObject:info options:0 error:nil];
  NSString *text = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
  if (!text) text = @"{}";
  // U+2028/2029 are valid in JSON but were line terminators in older JS.
  text = [[text stringByReplacingOccurrencesOfString:@"\u2028" withString:@"\\u2028"]
      stringByReplacingOccurrencesOfString:@"\u2029"
                                withString:@"\\u2029"];
  NSString *script = [NSString stringWithFormat:@"globalThis.__PRISM_NATIVE__=%@;", text];
  return [script dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
}

static NSString *PrismDescribeScript(NSData *data) {
  uint64_t magic = 0;
  if (data.length >= sizeof(magic)) [data getBytes:&magic length:sizeof(magic)];
  return [NSString stringWithFormat:@"%lu bytes, %@", (unsigned long)data.length,
                                    magic == kHermesMagic ? @"Hermes bytecode" : @"source"];
}

/**
 * Runs `inject` with Prism's bundle once per React instance. Never throws:
 * a failure here must not stop Discord's own bundle from loading.
 */
static void PrismInjectOnce(id instance, NSString *kind, NSData *discordScript,
                            void (^inject)(NSData *data, NSURL *url)) {
  @try {
    @synchronized(instance) {
      if (objc_getAssociatedObject(instance, &kInjectedKey)) return;
      objc_setAssociatedObject(instance, &kInjectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (discordScript) PrismLog(@"%@ is loading Discord's bundle (%@)", kind, PrismDescribeScript(discordScript));

    PrismBundle *bundle = [PrismBundle resolvedBundle];
    if (!bundle) {
      PrismLog(@"Nothing to inject into %@", kind);
      return;
    }
    @synchronized([PrismBundle class]) {
      gInjectedBundle = bundle;
      gInjectionCount++;
    }
    PrismLog(@"Injecting %@ bundle into %@ (%@)", PrismBundleSourceName(bundle.source), kind,
             PrismDescribeScript(bundle.data));
    // Queued in order on the JS thread: prelude, Prism, then Discord's bundle.
    inject(PrismPrelude(bundle), [NSURL URLWithString:kPrismPreludeURL]);
    inject(bundle.data, [NSURL URLWithString:kPrismScriptURL]);
  } @catch (NSException *e) {
    PrismLog(@"Injection into %@ failed: %@: %@", kind, e.name, e.reason);
  }
}

#pragma mark - React Native hooks

typedef void (*PrismLoadScriptIMP)(id, SEL, id);
typedef void (*PrismExecScriptIMP)(id, SEL, NSData *, NSURL *, BOOL);

static IMP gOrigLoadScript;
static IMP gOrigExecScript;

static void PrismLoadScriptFromSource(id self, SEL _cmd, id source) {
  PrismLoadScriptIMP orig = (PrismLoadScriptIMP)gOrigLoadScript;
  NSData *discord = nil;
  @try {
    id value = [source valueForKey:@"data"];
    if ([value isKindOfClass:[NSData class]]) discord = value;
  } @catch (NSException *e) {
    // Only used for the log line.
  }
  PrismInjectOnce(self, @"RCTInstance", discord, ^(NSData *data, NSURL *url) {
    orig(self, _cmd, PrismMakeSource(url, data));
  });
  orig(self, _cmd, source);
}

static void PrismExecuteApplicationScript(id self, SEL _cmd, NSData *script, NSURL *url, BOOL async) {
  PrismExecScriptIMP orig = (PrismExecScriptIMP)gOrigExecScript;
  PrismInjectOnce(self, @"RCTCxxBridge", script, ^(NSData *data, NSURL *prismURL) {
    orig(self, _cmd, data, prismURL, async);
  });
  orig(self, _cmd, script, url, async);
}

static BOOL gHookedInstance;
static BOOL gHookedBridge;

static void PrismTryInstallReactHooks(void) {
  @synchronized([PrismBundle class]) {
    if (!gHookedInstance) {
      Class cls = objc_getClass("RCTInstance");
      if (cls && PrismHookInstanceMethod(cls, NSSelectorFromString(@"_loadScriptFromSource:"),
                                         (IMP)PrismLoadScriptFromSource, &gOrigLoadScript)) {
        gHookedInstance = YES;
        PrismLog(@"Hooked -[RCTInstance _loadScriptFromSource:]");
      }
    }
    if (!gHookedBridge) {
      Class cls = objc_getClass("RCTCxxBridge");
      if (cls && PrismHookInstanceMethod(cls, NSSelectorFromString(@"executeApplicationScript:url:async:"),
                                         (IMP)PrismExecuteApplicationScript, &gOrigExecScript)) {
        gHookedBridge = YES;
        PrismLog(@"Hooked -[RCTCxxBridge executeApplicationScript:url:async:]");
      }
    }
  }
}

static void PrismImageAdded(const struct mach_header *header, intptr_t slide) {
  (void)header;
  (void)slide;
  // React Native may live in a framework loaded after us. Cheap once hooked.
  if (gHookedInstance && gHookedBridge) return;
  PrismTryInstallReactHooks();
}

#pragma mark - /info

static id PrismOrNull(id value) {
  return value ?: [NSNull null];
}

static NSDictionary *PrismInfo(void) {
  PrismConfig *config = [PrismConfig shared];
  PrismBundle *bundle;
  NSUInteger injections;
  @synchronized([PrismBundle class]) {
    bundle = gInjectedBundle;
    injections = gInjectionCount;
  }
  NSDictionary *app = [NSBundle mainBundle].infoDictionary;
  return @{
    @"name" : @"Prism",
    @"loaderVersion" : @PRISM_VERSION,
    @"bundle" : @{
      @"source" : PrismBundleSourceName(bundle ? bundle.source : PrismBundleSourceNone),
      @"origin" : PrismOrNull(bundle.origin),
      @"size" : @(bundle.data.length),
      @"injections" : @(injections),
    },
    @"config" : @{
      @"enabled" : @(config.enabled),
      @"devServerURL" : PrismOrNull(config.devServerURL.absoluteString),
      @"bundleURL" : PrismOrNull(config.bundleURL.absoluteString),
    },
    @"hooks" : @{
      @"RCTInstance" : @(gHookedInstance),
      @"RCTCxxBridge" : @(gHookedBridge),
    },
    @"app" : @{
      @"version" : PrismOrNull(app[@"CFBundleShortVersionString"]),
      @"build" : PrismOrNull(app[@"CFBundleVersion"]),
    },
    @"system" : [NSProcessInfo processInfo].operatingSystemVersionString,
  };
}

#pragma mark - Entry point

__attribute__((constructor)) static void PrismLoaderInit(void) {
  @autoreleasepool {
    PrismLog(@"Loader %s starting", PRISM_VERSION);

    NSString *root = PrismRootDirectory();
    [PrismRouter setRootDirectory:root];  // also creates the folder
    PrismLogSetFile([root stringByAppendingPathComponent:@"prism.log"]);
    PrismConfig *config = [PrismConfig shared];
    if (!config.enabled) {
      PrismLog(@"Disabled in config.json; not loading");
      return;
    }

    [PrismRouter setInfoProvider:^NSDictionary *(void) {
      return PrismInfo();
    }];
    PrismURLProtocolInstall();
    [PrismBundle beginResolving];

    PrismTryInstallReactHooks();
    // Calls back for every image already loaded, then for each new one.
    _dyld_register_func_for_add_image(PrismImageAdded);
    if (!gHookedInstance && !gHookedBridge) {
      PrismLog(@"React Native classes not loaded yet; will hook when they appear");
    }
  }
}
