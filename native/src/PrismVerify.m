#import "PrismVerify.h"

#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

// Generated from signing-keys.txt by the Makefile:
//   static NSString *const PrismCompiledSigningKeys = @"<key>\n<key>";
#import "PrismSigningKeys.h"

static NSArray<NSString *> *gTestKeys;

NSArray<NSString *> *PrismSigningKeys(void) {
  @synchronized([NSObject class]) {
    if (gTestKeys) return gTestKeys;
  }
  static NSArray<NSString *> *keys;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    for (NSString *line in [PrismCompiledSigningKeys componentsSeparatedByString:@"\n"]) {
      if (line.length == 130) [found addObject:line.lowercaseString];
    }
    keys = [found copy];
  });
  return keys;
}

void PrismSetSigningKeysForTesting(NSArray<NSString *> *keys) {
  @synchronized([NSObject class]) {
    gTestKeys = [keys copy];
  }
}

static int PrismNibble(unichar c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static NSData *PrismDataFromHex(NSString *hex) {
  if (hex.length % 2 != 0) return nil;
  NSMutableData *out = [NSMutableData dataWithCapacity:hex.length / 2];
  for (NSUInteger i = 0; i < hex.length; i += 2) {
    int hi = PrismNibble([hex characterAtIndex:i]);
    int lo = PrismNibble([hex characterAtIndex:i + 1]);
    if (hi < 0 || lo < 0) return nil;
    unsigned char byte = (unsigned char)((hi << 4) | lo);
    [out appendBytes:&byte length:1];
  }
  return out;
}

static NSString *PrismSHA256Hex(NSData *data) {
  unsigned char digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
  NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
  for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
  return hex;
}

/** YES if `signature` is `key`'s ECDSA P-256 / SHA-256 signature of `message`. */
static BOOL PrismSignedBy(NSString *keyHex, NSData *message, NSData *signature) {
  NSData *raw = PrismDataFromHex(keyHex);
  if (raw.length != 65) return NO;
  NSDictionary *attributes = @{
    (__bridge id)kSecAttrKeyType : (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
    (__bridge id)kSecAttrKeyClass : (__bridge id)kSecAttrKeyClassPublic,
    (__bridge id)kSecAttrKeySizeInBits : @256,
  };
  SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)raw, (__bridge CFDictionaryRef)attributes, NULL);
  if (!key) return NO;
  CFErrorRef error = NULL;
  Boolean ok = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
                                     (__bridge CFDataRef)message, (__bridge CFDataRef)signature, &error);
  if (error) CFRelease(error);
  CFRelease(key);
  return ok ? YES : NO;
}

BOOL PrismVerifyBundle(NSData *bundle, NSData *signatureFile, NSString *platform, long long minSeq, long long *seq,
                       NSString **why) {
  NSString *problem = nil;
  long long found = 0;
  do {
    id json = [NSJSONSerialization JSONObjectWithData:signatureFile options:0 error:nil];
    if (![json isKindOfClass:[NSDictionary class]]) {
      problem = @"the signature file isn't readable";
      break;
    }
    NSDictionary *file = json;
    id version = file[@"v"], forPlatform = file[@"platform"], number = file[@"seq"], sha = file[@"sha256"],
       sig = file[@"sig"];
    if (![version isKindOfClass:[NSNumber class]] || [version integerValue] != 1 ||
        ![forPlatform isKindOfClass:[NSString class]] || ![number isKindOfClass:[NSNumber class]] ||
        ![sha isKindOfClass:[NSString class]] || ![sig isKindOfClass:[NSString class]]) {
      problem = @"the signature file isn't in a form this loader knows";
      break;
    }
    found = [number longLongValue];
    // Whole and positive: a fraction or exponent would not match the signed text.
    if (found <= 0 || [number doubleValue] != (double)found) {
      problem = @"the signature file isn't in a form this loader knows";
      break;
    }
    if (![forPlatform isEqualToString:platform]) {
      problem = [NSString stringWithFormat:@"the build is signed for %@, not %@", forPlatform, platform];
      break;
    }
    NSString *actual = PrismSHA256Hex(bundle);
    if (![actual isEqualToString:[sha lowercaseString]]) {
      problem = @"the build doesn't match its signature file";
      break;
    }
    NSData *signature = [[NSData alloc] initWithBase64EncodedString:sig options:0];
    NSString *statement = [NSString stringWithFormat:@"prism-update-v1\n%@\n%lld\n%@\n", platform, found, actual];
    NSData *message = [statement dataUsingEncoding:NSUTF8StringEncoding];
    BOOL signedByUs = NO;
    if (signature.length > 0 && message) {
      for (NSString *key in PrismSigningKeys()) {
        if (PrismSignedBy(key, message, signature)) {
          signedByUs = YES;
          break;
        }
      }
    }
    if (!signedByUs) {
      problem = @"the signature wasn't made with a Prism key";
      break;
    }
    if (found < minSeq) {
      problem = [NSString stringWithFormat:@"it is older than the build already installed (%lld < %lld)", found, minSeq];
      break;
    }
  } while (0);

  if (problem) {
    if (why) *why = problem;
    return NO;
  }
  if (seq) *seq = found;
  return YES;
}
