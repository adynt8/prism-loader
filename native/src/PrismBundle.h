// Finds the Prism JS bundle to inject. Order:
//
//   1. config.json "devServerURL"  <url>/prism.js, 3 s timeout (development)
//   2. Documents/Prism/prism.js    cache, refreshed in the background from
//                                  config.json "bundleURL" for next launch
//
// Anything downloaded (1, and the refresh in 2) must come with a good
// signature (see PrismVerify.h) once signing keys are compiled in; a build
// that fails the check is skipped and the next source is used.
//   3. <App>.app/Prism/prism.js    added by `prism-patch.py --embed-bundle`
//   4. Embedded copy               compiled into the dylib by the Makefile
//
// Resolution starts on a background queue as soon as the dylib loads, so by
// the time React Native asks for its bundle the answer is usually ready.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PrismBundleSource) {
  PrismBundleSourceNone,
  PrismBundleSourceDevServer,
  PrismBundleSourceCache,
  PrismBundleSourceApp,
  PrismBundleSourceEmbedded,
};

NSString *PrismBundleSourceName(PrismBundleSource source);

@interface PrismConfig : NSObject
/** Loaded once from Documents/Prism/config.json; a template is written if missing. */
+ (instancetype)shared;
@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly, nullable) NSURL *devServerURL;
/** Where updates come from. Prism's published builds unless config.json sets "bundleURL"; nil if "updates" is false. */
@property (nonatomic, readonly, nullable) NSURL *bundleURL;
/**
 * "allowUnsigned": true lets the dev server (devServerURL) serve a build
 * with no signature. For developing Prism; off unless set. bundleURL is
 * always checked.
 */
@property (nonatomic, readonly) BOOL allowUnsigned;
@end

@interface PrismBundle : NSObject
@property (nonatomic, readonly) NSData *data;
@property (nonatomic, readonly) PrismBundleSource source;
/** Where it came from (dev server URL, file path, or "embedded"). */
@property (nonatomic, readonly, copy) NSString *origin;

/** Starts resolving in the background. Call once, early. */
+ (void)beginResolving;
/**
 * Returns the resolved bundle, waiting briefly if resolution is still running
 * (it can't take much longer than the dev server timeout). nil if there is
 * no usable bundle at all.
 */
+ (nullable PrismBundle *)resolvedBundle;
@end

/** Documents/Prism (not symlink-resolved). */
NSString *PrismRootDirectory(void);

NS_ASSUME_NONNULL_END
