// The keys a connected app encrypts its own messages with, so that the monitor can show those bodies in clear. Off
// unless it was turned on in Simulacro for this app.
//
// Three places see one go by: Security (the key that travels wrapped with RSA), CommonCrypto, and corecrypto as
// CryptoKit calls it. Nothing the app gets changes. A key never leaves the app in clear: it goes into the session
// sealed for the Simulacro that is open, whose own private key is only in its memory. When it closes, nobody can
// read them, itself included.
//
// Interposing only takes effect in a library loaded at launch: not with the connection code (`dlopen`).
// ponytail: AES and ChaCha20 only. Encryption the app carries inside itself (CryptoSwift, OpenSSL, Dart) is not seen.
#import <CommonCrypto/CommonCrypto.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <dlfcn.h>
#import <os/lock.h>
#import "OwnFile.h"

#define SMC_KEYS "/tmp/simulacro-keys.json" // written by Simulacro: {"apps": [bundle ids], "key": its public key}
#define SMC_KEYS_KEPT 200 // to seal them again for a Simulacro opened later
#define SMC_KEYS_MAX 5000 // written per run

void SMCLogAppend(NSDictionary *entry); // SessionLog.m

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static SecKeyRef gReader; // who may read them; NULL: off

static dispatch_queue_t SMCKeysQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("simulacro.keys", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0)); });
    return queue;
}

/// The public key in the file, if this app is among the ones it names.
static SecKeyRef SMCReadReader(void) CF_RETURNS_RETAINED {
    NSData *data = [NSData dataWithContentsOfFile:@SMC_KEYS];
    NSDictionary *wanted = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![wanted isKindOfClass:NSDictionary.class]) return NULL;
    NSArray *apps = wanted[@"apps"];
    NSString *key = wanted[@"key"], *app = NSBundle.mainBundle.bundleIdentifier;
    if (!app || ![apps isKindOfClass:NSArray.class] || ![apps containsObject:app] || ![key isKindOfClass:NSString.class]) return NULL;
    NSData *bytes = [[NSData alloc] initWithBase64EncodedString:key options:0];
    if (!bytes) return NULL;
    return SecKeyCreateWithData((__bridge CFDataRef)bytes, (__bridge CFDictionaryRef)@{
        (id)kSecAttrKeyType: (id)kSecAttrKeyTypeECSECPrimeRandom, (id)kSecAttrKeyClass: (id)kSecAttrKeyClassPublic}, NULL);
}

static NSMutableArray<NSData *> *gKept; // only touched on the queue
static NSUInteger gWritten;

static void SMCSeal(NSData *record, SecKeyRef reader) {
    if (gWritten >= SMC_KEYS_MAX) return;
    CFDataRef sealed = SecKeyCreateEncryptedData(reader, kSecKeyAlgorithmECIESEncryptionCofactorVariableIVX963SHA256AESGCM, (__bridge CFDataRef)record, NULL);
    if (!sealed) return;
    gWritten++;
    SMCLogAppend(@{@"app": NSBundle.mainBundle.bundleIdentifier ?: @"", @"time": @(NSDate.date.timeIntervalSince1970),
                   @"sealed": [(__bridge_transfer NSData *)sealed base64EncodedStringWithOptions:0]});
}

/// Whether to look, asked by every call of the app's: the file is looked at twice a second at most.
static SecKeyRef SMCReader(void) CF_RETURNS_RETAINED {
    static CFAbsoluteTime last;
    static ino_t file;
    os_unfair_lock_lock(&gLock);
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - last > 0.5 || now < last) {
        last = now;
        struct stat info;
        // Like the other files: one Simulacro stopped touching was left behind.
        BOOL alive = SMCOwnFile(SMC_KEYS, &info) && time(NULL) - info.st_mtime < 10 && info.st_size < 1024 * 1024;
        if (!alive || info.st_ino != file) {
            if (gReader) CFRelease(gReader);
            gReader = alive ? SMCReadReader() : NULL;
            file = alive ? info.st_ino : 0;
            // Another Simulacro: what was kept, for it. Turned off: forgotten.
            SecKeyRef reader = gReader ? (SecKeyRef)CFRetain(gReader) : NULL;
            dispatch_async(SMCKeysQueue(), ^{
                if (!reader) { gKept = nil; return; }
                for (NSData *record in gKept) SMCSeal(record, reader);
                CFRelease(reader);
            });
        }
    }
    SecKeyRef reader = gReader ? (SecKeyRef)CFRetain(gReader) : NULL;
    os_unfair_lock_unlock(&gLock);
    return reader;
}

/// `iv` only where the app gives it apart: elsewhere it travels in the message.
static void SMCSawKey(const void *key, size_t length, const void *iv) {
    if (!key || (length != 16 && length != 24 && length != 32 && length != 48 && length != 64 && length != 44)) return;
    SecKeyRef reader = SMCReader();
    if (!reader) return;
    uint8_t size = (uint8_t)length;
    NSMutableData *record = [NSMutableData dataWithBytes:&size length:1];
    [record appendBytes:key length:length];
    if (iv) [record appendBytes:iv length:kCCBlockSizeAES128];
    dispatch_async(SMCKeysQueue(), ^{
        if (!gKept) gKept = [NSMutableArray array];
        // An encrypted database uses one key with an IV per page: past the first few, they say nothing new.
        NSUInteger same = 0;
        BOOL known = NO;
        for (NSData *one in gKept) {
            if ([one isEqualToData:record]) { known = YES; break; }
            if (one.length > length && memcmp(one.bytes, record.bytes, length + 1) == 0) same++;
        }
        if (!known && same < 4) {
            [gKept addObject:record];
            if (gKept.count > SMC_KEYS_KEPT) [gKept removeObjectAtIndex:0];
            SMCSeal(record, reader);
        }
        CFRelease(reader);
    });
}

/// Whether the call comes from the app's own code (or a library it brings), not from the system around it.
static BOOL SMCFromApp(void *caller) {
    static char folder[PATH_MAX];
    static size_t length;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        strlcpy(folder, NSBundle.mainBundle.bundlePath.fileSystemRepresentation ?: "", sizeof folder);
        length = strlen(folder);
    });
    Dl_info from;
    return length && dladdr(caller, &from) && from.dli_fname && strncmp(from.dli_fname, folder, length) == 0;
}

// The key of a message, wrapped for the other side or just unwrapped.
static CFDataRef SMCEncryptData(SecKeyRef key, SecKeyAlgorithm algorithm, CFDataRef plain, CFErrorRef *error) {
    if (plain && SMCFromApp(__builtin_return_address(0))) SMCSawKey(CFDataGetBytePtr(plain), (size_t)CFDataGetLength(plain), NULL);
    return SecKeyCreateEncryptedData(key, algorithm, plain, error);
}
static CFDataRef SMCDecryptData(SecKeyRef key, SecKeyAlgorithm algorithm, CFDataRef text, CFErrorRef *error) {
    CFDataRef plain = SecKeyCreateDecryptedData(key, algorithm, text, error);
    if (plain && SMCFromApp(__builtin_return_address(0))) SMCSawKey(CFDataGetBytePtr(plain), (size_t)CFDataGetLength(plain), NULL);
    return plain;
}

static CCCryptorStatus SMCCrypt(CCOperation operation, CCAlgorithm algorithm, CCOptions options, const void *key, size_t length, const void *iv,
                                const void *in, size_t inLength, void *out, size_t room, size_t *moved) {
    if (algorithm == kCCAlgorithmAES && SMCFromApp(__builtin_return_address(0))) SMCSawKey(key, length, options & kCCOptionECBMode ? NULL : iv);
    return CCCrypt(operation, algorithm, options, key, length, iv, in, inLength, out, room, moved);
}
static CCCryptorStatus SMCCryptorCreate(CCOperation operation, CCAlgorithm algorithm, CCOptions options, const void *key, size_t length,
                                        const void *iv, CCCryptorRef *cryptor) {
    if (algorithm == kCCAlgorithmAES && SMCFromApp(__builtin_return_address(0))) SMCSawKey(key, length, options & kCCOptionECBMode ? NULL : iv);
    return CCCryptorCreate(operation, algorithm, options, key, length, iv, cryptor);
}
static CCCryptorStatus SMCCryptorCreateWithMode(CCOperation operation, CCMode mode, CCAlgorithm algorithm, CCPadding padding, const void *iv,
                                                const void *key, size_t length, const void *tweak, size_t tweakLength, int rounds,
                                                CCModeOptions options, CCCryptorRef *cryptor) {
    if (algorithm == kCCAlgorithmAES && SMCFromApp(__builtin_return_address(0))) SMCSawKey(key, length, mode == kCCModeECB ? NULL : iv);
    return CCCryptorCreateWithMode(operation, mode, algorithm, padding, iv, key, length, tweak, tweakLength, rounds, options, cryptor);
}

// CryptoKit has no function of its own that can be watched (they are Swift generics): these are what it calls. Private,
// so they may be missing one day, and then its keys are not seen. The connections of the system use them too.
static BOOL SMCFromCryptoKit(void *caller) {
    Dl_info from;
    return dladdr(caller, &from) && from.dli_fname && strstr(from.dli_fname, "CryptoKit");
}
extern int ccgcm_init(const void *mode, void *context, size_t length, const void *key) __attribute__((weak_import));
static int SMCGCMInit(const void *mode, void *context, size_t length, const void *key) {
    if (SMCFromCryptoKit(__builtin_return_address(0))) SMCSawKey(key, length, NULL);
    return ccgcm_init(mode, context, length, key);
}
extern int ccchacha20poly1305_init(const void *info, void *context, const uint8_t *key) __attribute__((weak_import));
static int SMCChaChaInit(const void *info, void *context, const uint8_t *key) {
    if (SMCFromCryptoKit(__builtin_return_address(0))) SMCSawKey(key, 32, NULL);
    return ccchacha20poly1305_init(info, context, key);
}

__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *instead; } gInterposeKeys[] = {
    {(const void *)SMCEncryptData, (const void *)SecKeyCreateEncryptedData},
    {(const void *)SMCDecryptData, (const void *)SecKeyCreateDecryptedData},
    {(const void *)SMCCrypt, (const void *)CCCrypt},
    {(const void *)SMCCryptorCreate, (const void *)CCCryptorCreate},
    {(const void *)SMCCryptorCreateWithMode, (const void *)CCCryptorCreateWithMode},
    {(const void *)SMCGCMInit, (const void *)ccgcm_init},
    {(const void *)SMCChaChaInit, (const void *)ccchacha20poly1305_init},
};
