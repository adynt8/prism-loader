// Serves https://prism.local/* from PrismRouter, in-process.
//
// NSURLProtocol registration alone only covers NSURLSession.sharedSession and
// NSURLConnection. React Native's fetch() goes through RCTHTTPRequestHandler,
// which builds its own session from +[NSURLSessionConfiguration
// defaultSessionConfiguration], so PrismURLProtocolInstall() also hooks the
// default and ephemeral configuration factories to put this class first in
// protocolClasses. It only claims requests to prism.local; everything else
// passes straight through to the system.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const PrismHost;

@interface PrismURLProtocol : NSURLProtocol
@end

/** Registers the protocol and hooks session configurations. Safe to call twice. */
void PrismURLProtocolInstall(void);

/** Adds PrismURLProtocol to a configuration's protocolClasses if missing. */
void PrismURLProtocolAddToConfiguration(NSURLSessionConfiguration *configuration);

NS_ASSUME_NONNULL_END
