// Logging. Every line Prism writes to the system log starts with "[Prism]",
// so it can be filtered in Console.app or `idevicesyslog | grep Prism`.

#import <Foundation/Foundation.h>

#define PrismLog(fmt, ...) NSLog(@"[Prism] " fmt, ##__VA_ARGS__)
