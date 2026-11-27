#import "PrismLog.h"

#import <os/log.h>

static const NSUInteger kMaxLineLength = 4096;
/** Lines kept in memory before the log file is set. */
static const NSUInteger kMaxPending = 500;
/** One launch's log file stops growing here. */
static const unsigned long long kMaxFileSize = 2 * 1024 * 1024;

static NSFileHandle *gFile;
static unsigned long long gFileSize;
static BOOL gFileFull;
static NSMutableArray<NSString *> *gPending;

static dispatch_queue_t PrismLogQueue(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create("app.prism.log", DISPATCH_QUEUE_SERIAL);
    gPending = [NSMutableArray array];
  });
  return queue;
}

static os_log_t PrismOSLog(void) {
  static os_log_t log;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    log = os_log_create("app.prism", "prism");
  });
  return log;
}

/** On the log queue. */
static void PrismWriteToFile(NSString *stamped) {
  if (!gFile) {
    if (gPending.count < kMaxPending) [gPending addObject:stamped];
    return;
  }
  if (gFileFull) return;
  NSData *data = [[stamped stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
  if (!data) return;
  if (gFileSize + data.length > kMaxFileSize) {
    gFileFull = YES;
    data = [@"[Prism] prism.log is full; further lines go to the system log only\n"
        dataUsingEncoding:NSUTF8StringEncoding];
  }
  if (data && [gFile writeData:data error:nil]) gFileSize += data.length;
}

static NSString *PrismTimestamp(NSDate *date) {
  // Only used on the log queue, so one formatter is safe.
  static NSDateFormatter *formatter;
  if (!formatter) {
    formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"HH:mm:ss.SSS";
  }
  return [formatter stringFromDate:date];
}

void PrismLogLine(NSString *line, BOOL isError) {
  if (line.length > kMaxLineLength) {
    NSRange keep = [line rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, kMaxLineLength)];
    line = [[line substringWithRange:keep] stringByAppendingString:@"…"];
  }
  os_log_with_type(PrismOSLog(), isError ? OS_LOG_TYPE_ERROR : OS_LOG_TYPE_DEFAULT, "%{public}s", line.UTF8String);
  NSDate *now = [NSDate date];
  dispatch_async(PrismLogQueue(), ^{
    PrismWriteToFile([NSString stringWithFormat:@"%@ %@", PrismTimestamp(now), line]);
  });
}

void PrismLog(NSString *format, ...) {
  va_list args;
  va_start(args, format);
  NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  PrismLogLine([@"[Prism] " stringByAppendingString:message], NO);
}

void PrismLogSetFile(NSString *path) {
  dispatch_async(PrismLogQueue(), ^{
    [gFile closeAndReturnError:nil];
    gFile = nil;
    [[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    if (![[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil]) {
      os_log_with_type(PrismOSLog(), OS_LOG_TYPE_ERROR, "[Prism] Could not create %{public}s",
                       path.fileSystemRepresentation);
      return;
    }
    gFile = [NSFileHandle fileHandleForWritingAtPath:path];
    gFileSize = 0;
    gFileFull = NO;
    NSArray<NSString *> *pending = [gPending copy];
    [gPending removeAllObjects];
    for (NSString *stamped in pending) PrismWriteToFile(stamped);
  });
}

void PrismLogFlush(void) {
  dispatch_sync(PrismLogQueue(), ^{
    [gFile synchronizeAndReturnError:nil];
  });
}
