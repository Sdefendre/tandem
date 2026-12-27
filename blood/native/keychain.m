#import "bridge.h"
#import <Security/Security.h>
#import <LocalAuthentication/LocalAuthentication.h>

// Deliberately isolate preview credentials from the installed Swift application.
static NSDictionary *query(NSString *account) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: @"com.sdefendre.Tandem.Blood",
             (__bridge id)kSecAttrAccount: account};
}
uint64_t tandem_read_key(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSString *account = TDString(bytes, n);
        if (!account.length) return 0;
        NSMutableDictionary *match = [query(account) mutableCopy];
        match[(__bridge id)kSecReturnData] = @YES;
        match[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
        CFTypeRef data = NULL;
        OSStatus result = SecItemCopyMatching((__bridge CFDictionaryRef)match, &data);
        if (result == errSecItemNotFound) return TDReply(@"absent");
        if (result != errSecSuccess) return TDReply(nil);
        NSString *key = [[NSString alloc] initWithData:CFBridgingRelease(data) encoding:NSUTF8StringEncoding];
        return TDReply(key.length ? [@"key:" stringByAppendingString:key] : nil);
    }
}
uint8_t tandem_edit_key(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSString *account = TDString(bytes, n);
        if (!account.length) return 0;
        NSAlert *dialog = [NSAlert new];
        dialog.messageText = @"Provider key for Tandem Blood";
        dialog.informativeText = account;
        NSSecureTextField *input = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,360,26)];
        dialog.accessoryView = input;
        [dialog addButtonWithTitle:@"Cancel"];
        [dialog addButtonWithTitle:@"Save"];
        [dialog addButtonWithTitle:@"Remove"];
        NSModalResponse action = [dialog runModal];
        if (action == NSAlertFirstButtonReturn) return 2;
        NSDictionary *base = query(account);
        if (action == NSAlertThirdButtonReturn) {
            OSStatus code = SecItemDelete((__bridge CFDictionaryRef)base);
            return code == errSecSuccess || code == errSecItemNotFound;
        }
        if (action != NSAlertSecondButtonReturn || !input.stringValue.length) return 0;
        NSDictionary *change = @{(__bridge id)kSecValueData: [input.stringValue dataUsingEncoding:NSUTF8StringEncoding]};
        input.stringValue = @"";
        OSStatus code = SecItemUpdate((__bridge CFDictionaryRef)base, (__bridge CFDictionaryRef)change);
        if (code == errSecItemNotFound) {
            NSMutableDictionary *item = [base mutableCopy];
            [item addEntriesFromDictionary:change];
            code = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
        }
        return code == errSecSuccess;
    }
}

// Do not read a credential speculatively. An inaccessible entry counts as
// present, so a locked Keychain cannot trigger an unauthenticated request.
uint8_t tandem_key_absent(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSString *account = TDString(bytes,n);
        if (!account.length) return 0;
        NSMutableDictionary *match = [query(account) mutableCopy];
        LAContext *context = [LAContext new];
        context.interactionNotAllowed = YES;
        match[(__bridge id)kSecUseAuthenticationContext] = context;
        return SecItemCopyMatching((__bridge CFDictionaryRef)match,NULL) == errSecItemNotFound;
    }
}
