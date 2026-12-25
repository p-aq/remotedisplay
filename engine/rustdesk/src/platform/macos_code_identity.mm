// remotedisplay: who is on the other end of an IPC socket, and secrets kept in the login
// Keychain instead of the configuration files (decision 0044). Same shape and flags as
// macos_owner_auth.mm: extern "C" functions named Mac…, -std=c++17, no ARC.
//
// The code check: the peer's audit token (LOCAL_PEERTOKEN, taken by the caller) names one
// process for its life; SecCodeCopyGuestWithAttributes fails once that process has exited or
// exec'd into something else, which a pid lookup can't tell. The peer must then satisfy a
// requirement made from this process's own signature, read at run time: with a team identity,
// the same team and signing identifier; ad hoc (or only linker-signed), the same code (cdhash).

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <string.h>

static void copy_message(char *out, size_t len, NSString *text) {
    if (out == NULL || len == 0) return;
    const char *c = text ? [text UTF8String] : "";
    strlcpy(out, c ? c : "", len);
}

static NSString *status_text(OSStatus status) {
    CFStringRef text = SecCopyErrorMessageString(status, NULL);
    NSString *result = text ? [NSString stringWithFormat:@"%@ (%d)", (NSString *)text, (int)status]
                            : [NSString stringWithFormat:@"OSStatus %d", (int)status];
    if (text) CFRelease(text);
    return result;
}

// Writes the requirement this process's own signature calls for into `out`.
// Returns 2 for a team identity, 1 for an ad hoc or linker signature, 0 when this process has
// no signature at all, -1 on an error (message in `out`).
extern "C" int MacOwnCodeRequirement(char *out, size_t len) {
    @autoreleasepool {
        SecCodeRef me = NULL;
        OSStatus status = SecCodeCopySelf(kSecCSDefaultFlags, &me);
        if (status != errSecSuccess) {
            copy_message(out, len, [@"SecCodeCopySelf: " stringByAppendingString:status_text(status)]);
            return -1;
        }
        SecStaticCodeRef staticMe = NULL;
        status = SecCodeCopyStaticCode(me, kSecCSDefaultFlags, &staticMe);
        CFRelease(me);
        if (status != errSecSuccess) {
            copy_message(out, len, [@"SecCodeCopyStaticCode: " stringByAppendingString:status_text(status)]);
            return -1;
        }
        CFDictionaryRef info = NULL;
        status = SecCodeCopySigningInformation(staticMe, kSecCSSigningInformation, &info);
        CFRelease(staticMe);
        if (status != errSecSuccess || info == NULL) {
            copy_message(out, len, [@"SecCodeCopySigningInformation: " stringByAppendingString:status_text(status)]);
            return -1;
        }
        NSDictionary *d = (NSDictionary *)info;
        NSString *team = d[(NSString *)kSecCodeInfoTeamIdentifier];
        NSString *identifier = d[(NSString *)kSecCodeInfoIdentifier];
        NSData *cdhash = d[(NSString *)kSecCodeInfoUnique];
        int kind;
        NSString *requirement = nil;
        if (team.length > 0 && identifier.length > 0) {
            requirement = [NSString stringWithFormat:
                @"anchor apple generic and identifier \"%@\" and certificate leaf[subject.OU] = \"%@\"",
                identifier, team];
            kind = 2;
        } else if (cdhash.length > 0) {
            NSMutableString *hex = [NSMutableString stringWithCapacity:cdhash.length * 2];
            const unsigned char *bytes = (const unsigned char *)cdhash.bytes;
            for (NSUInteger i = 0; i < cdhash.length; i++) [hex appendFormat:@"%02x", bytes[i]];
            requirement = [NSString stringWithFormat:@"cdhash H\"%@\"", hex];
            kind = 1;
        } else {
            requirement = @"";
            kind = 0;
        }
        CFRelease(info);
        if (requirement.length + 1 > len) {
            copy_message(out, len, @"requirement too long");
            return -1;
        }
        copy_message(out, len, requirement);
        return kind;
    }
}

// 1 when the process named by the audit token (32 bytes) is still the same running process and
// its code satisfies `requirement`; 0 otherwise, with the reason in `err`.
extern "C" int MacPeerSatisfies(const unsigned char *token, size_t token_len, const char *requirement,
                                char *err, size_t err_len) {
    @autoreleasepool {
        if (token == NULL || token_len != 32 || requirement == NULL || requirement[0] == 0) {
            copy_message(err, err_len, @"no audit token or requirement");
            return 0;
        }
        SecRequirementRef req = NULL;
        OSStatus status = SecRequirementCreateWithString(
            (CFStringRef)[NSString stringWithUTF8String:requirement], kSecCSDefaultFlags, &req);
        if (status != errSecSuccess) {
            copy_message(err, err_len, [@"requirement: " stringByAppendingString:status_text(status)]);
            return 0;
        }
        NSData *tokenData = [NSData dataWithBytes:token length:token_len];
        NSDictionary *attributes = @{(NSString *)kSecGuestAttributeAudit : tokenData};
        SecCodeRef peer = NULL;
        status = SecCodeCopyGuestWithAttributes(NULL, (CFDictionaryRef)attributes, kSecCSDefaultFlags, &peer);
        if (status != errSecSuccess) {
            CFRelease(req);
            copy_message(err, err_len, [@"peer process: " stringByAppendingString:status_text(status)]);
            return 0;
        }
        CFErrorRef cfError = NULL;
        status = SecCodeCheckValidityWithErrors(peer, kSecCSDefaultFlags, req, &cfError);
        CFRelease(peer);
        CFRelease(req);
        if (status != errSecSuccess) {
            NSString *why = cfError ? [(NSError *)cfError localizedDescription] : status_text(status);
            copy_message(err, err_len, [@"peer code: " stringByAppendingString:why]);
            if (cfError) CFRelease(cfError);
            return 0;
        }
        return 1;
    }
}

// --- login Keychain: one generic password per (service, account) ---

static NSMutableDictionary *item_query(const char *service, const char *account) {
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    q[(NSString *)kSecClass] = (NSString *)kSecClassGenericPassword;
    q[(NSString *)kSecAttrService] = [NSString stringWithUTF8String:service];
    q[(NSString *)kSecAttrAccount] = [NSString stringWithUTF8String:account];
    return q;
}

// 1 with the value in *out (free it with MacKeychainFree), 0 when there is no such item,
// -1 on an error (message in `err`). macOS asks the owner when this program isn't on the
// item's access list (another program, or an ad hoc rebuild of this one).
extern "C" int MacKeychainGet(const char *service, const char *account, unsigned char **out,
                              size_t *out_len, char *err, size_t err_len) {
    @autoreleasepool {
        *out = NULL;
        *out_len = 0;
        NSMutableDictionary *q = item_query(service, account);
        q[(NSString *)kSecReturnData] = @YES;
        q[(NSString *)kSecMatchLimit] = (NSString *)kSecMatchLimitOne;
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching((CFDictionaryRef)q, &result);
        if (status == errSecItemNotFound) return 0;
        if (status != errSecSuccess) {
            copy_message(err, err_len, status_text(status));
            return -1;
        }
        NSData *data = (NSData *)result;
        size_t n = data.length;
        unsigned char *copy = (unsigned char *)malloc(n ? n : 1);
        if (copy == NULL) {
            CFRelease(result);
            copy_message(err, err_len, @"out of memory");
            return -1;
        }
        memcpy(copy, data.bytes, n);
        CFRelease(result);
        *out = copy;
        *out_len = n;
        return 1;
    }
}

extern "C" void MacKeychainFree(unsigned char *p) { free(p); }

// Whether the item exists, without reading its value: a query for attributes alone never asks
// the owner, whoever created the item. 1 present, 0 absent, -1 on an error.
extern "C" int MacKeychainHas(const char *service, const char *account, char *err, size_t err_len) {
    @autoreleasepool {
        NSMutableDictionary *q = item_query(service, account);
        q[(NSString *)kSecReturnAttributes] = @YES;
        q[(NSString *)kSecMatchLimit] = (NSString *)kSecMatchLimitOne;
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching((CFDictionaryRef)q, &result);
        if (result != NULL) CFRelease(result);
        if (status == errSecItemNotFound) return 0;
        if (status != errSecSuccess) {
            copy_message(err, err_len, status_text(status));
            return -1;
        }
        return 1;
    }
}

// Creates the item or replaces its value. 0 on success, -1 on an error (message in `err`).
// A new item's access list is this program alone (the Keychain's default for its creator).
extern "C" int MacKeychainSet(const char *service, const char *account, const unsigned char *value,
                              size_t value_len, const char *label, char *err, size_t err_len) {
    @autoreleasepool {
        NSData *data = [NSData dataWithBytes:value length:value_len];
        NSMutableDictionary *q = item_query(service, account);
        NSDictionary *update = @{(NSString *)kSecValueData : data};
        OSStatus status = SecItemUpdate((CFDictionaryRef)q, (CFDictionaryRef)update);
        if (status == errSecItemNotFound) {
            q[(NSString *)kSecValueData] = data;
            if (label) q[(NSString *)kSecAttrLabel] = [NSString stringWithUTF8String:label];
            status = SecItemAdd((CFDictionaryRef)q, NULL);
        }
        if (status != errSecSuccess) {
            copy_message(err, err_len, status_text(status));
            return -1;
        }
        return 0;
    }
}

// 0 when the item is gone (or never was), -1 on an error (message in `err`).
extern "C" int MacKeychainDelete(const char *service, const char *account, char *err, size_t err_len) {
    @autoreleasepool {
        OSStatus status = SecItemDelete((CFDictionaryRef)item_query(service, account));
        if (status == errSecSuccess || status == errSecItemNotFound) return 0;
        copy_message(err, err_len, status_text(status));
        return -1;
    }
}
