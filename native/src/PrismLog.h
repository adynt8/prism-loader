// Logging. Every line goes to the system log (os_log, subsystem
// "app.prism", text marked public so Console shows it instead of <private>)
// and to Documents/Prism/prism.log, which is started fresh on each launch so
// it can be read in the Files app and attached to bug reports.
//
// Native lines are prefixed "[Prism]"; lines from the JS runtime arrive
// through POST https://prism.local/log already prefixed "[Prism:<scope>]".

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/** Logs "[Prism] <message>". */
void PrismLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

/** Logs a line as-is (it should already carry its own prefix). */
void PrismLogLine(NSString *line, BOOL isError);

/**
 * Starts mirroring to `path`, truncating it. Lines logged before this call
 * (from the start of the launch) are written first.
 */
void PrismLogSetFile(NSString *path);

/** Waits for pending file writes. For tests. */
void PrismLogFlush(void);

NS_ASSUME_NONNULL_END
