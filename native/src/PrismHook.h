// Minimal Objective-C method replacement (no Substrate).

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

NS_ASSUME_NONNULL_BEGIN

/**
 * Replaces -[cls sel] with `replacement` and stores the previous
 * implementation in `*original` before the swap, so a call racing the hook
 * never sees NULL. If the method is inherited, it is added to `cls` instead
 * of changing the superclass. Returns NO if `cls` has no such method.
 */
BOOL PrismHookInstanceMethod(Class cls, SEL sel, IMP replacement, IMP _Nullable *_Nonnull original);

/** Same, for +[cls sel]. */
BOOL PrismHookClassMethod(Class cls, SEL sel, IMP replacement, IMP _Nullable *_Nonnull original);

NS_ASSUME_NONNULL_END
