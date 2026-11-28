// Checks that a downloaded Prism runtime was signed by Prism, is for this
// platform, and is not older than the build already running.
//
// A signature file (<bundle url>.sig) is JSON:
//   { "v": 1, "platform": "ios", "seq": 1795836398, "sha256": "<hex>", "sig": "<base64 DER>" }
// where sig is an ECDSA P-256 / SHA-256 signature over the text
//   "prism-update-v1\n<platform>\n<seq>\n<sha256>\n"
// made with one of the keys in signing-keys.txt (compiled in by the Makefile).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/** The public keys builds may be signed with (130 hex characters each). Empty: signing isn't set up. */
NSArray<NSString *> *PrismSigningKeys(void);

/** Replaces the compiled-in keys. Pass nil to go back to them. For tests. */
void PrismSetSigningKeysForTesting(NSArray<NSString *> *_Nullable keys);

/**
 * YES if `signatureFile` is a good signature of `bundle` for `platform` and
 * its sequence number is at least `minSeq`. On success *seq is the build's
 * sequence number; on failure *why says what was wrong.
 */
BOOL PrismVerifyBundle(NSData *bundle, NSData *signatureFile, NSString *platform, long long minSeq,
                       long long *_Nullable seq, NSString *_Nullable *_Nullable why);

NS_ASSUME_NONNULL_END
