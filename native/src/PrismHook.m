#import "PrismHook.h"

BOOL PrismHookInstanceMethod(Class cls, SEL sel, IMP replacement, IMP *original) {
  Method method = class_getInstanceMethod(cls, sel);
  if (!method) return NO;
  *original = method_getImplementation(method);
  // Succeeds only when the method lives on a superclass; then the original
  // above is the inherited implementation and the superclass is untouched.
  if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) {
    *original = method_setImplementation(method, replacement);
  }
  return YES;
}

BOOL PrismHookClassMethod(Class cls, SEL sel, IMP replacement, IMP *original) {
  Class meta = object_getClass(cls);
  if (!meta) return NO;
  return PrismHookInstanceMethod(meta, sel, replacement, original);
}
