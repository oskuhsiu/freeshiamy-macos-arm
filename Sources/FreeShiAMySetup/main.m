#import <Carbon/Carbon.h>
#import <CoreFoundation/CoreFoundation.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

static void fail(const char *msg) {
    fprintf(stderr, "%s\n", msg);
    exit(EXIT_FAILURE);
}

static void check_status(OSStatus status, const char *op) {
    if (status != noErr) {
        fprintf(stderr, "%s failed (OSStatus %d).\n", op, (int)status);
        exit(EXIT_FAILURE);
    }
}

static TISInputSourceRef find_source(CFStringRef identifier) {
    const void *keys[1] = { kTISPropertyInputSourceID };
    const void *vals[1] = { identifier };
    CFDictionaryRef filter = CFDictionaryCreate(NULL, keys, vals, 1,
                                                &kCFTypeDictionaryKeyCallBacks,
                                                &kCFTypeDictionaryValueCallBacks);
    CFArrayRef list = TISCreateInputSourceList(filter, true);
    CFRelease(filter);
    TISInputSourceRef src = NULL;
    if (list && CFArrayGetCount(list) > 0) {
        src = (TISInputSourceRef)CFRetain(CFArrayGetValueAtIndex(list, 0));
    }
    if (list) CFRelease(list);
    return src;
}

static bool get_flag(TISInputSourceRef src, CFStringRef prop) {
    CFBooleanRef v = (CFBooleanRef)TISGetInputSourceProperty(src, prop);
    return v ? CFBooleanGetValue(v) : false;
}

int main(int argc, const char *argv[]) {
    if (argc != 3) {
        fail("Usage: FreeShiAMySetup {status|register|select} /path/to/FreeShiamy.app");
    }
    int action = -1;
    if (strcmp(argv[1], "status") == 0) action = 0;
    else if (strcmp(argv[1], "register") == 0) action = 1;
    else if (strcmp(argv[1], "select") == 0) action = 2;
    else fail("Usage: FreeShiAMySetup {status|register|select} /path/to/FreeShiamy.app");

    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)argv[2], (CFIndex)strlen(argv[2]), true);
    CFBundleRef bundle = url ? CFBundleCreate(NULL, url) : NULL;
    CFStringRef identifier = bundle ? (CFStringRef)CFBundleGetValueForInfoDictionaryKey(bundle, CFSTR("TISInputSourceID")) : NULL;
    if (!identifier || CFGetTypeID(identifier) != CFStringGetTypeID()) {
        fprintf(stderr, "Could not read the input source ID from %s.\n", argv[2]);
        return EXIT_FAILURE;
    }
    CFStringRef displayName = (CFStringRef)CFBundleGetValueForInfoDictionaryKey(bundle, CFSTR("CFBundleDisplayName"));
    if (!displayName || CFGetTypeID(displayName) != CFStringGetTypeID()) displayName = CFSTR("FreeShiamy");

    char idBuf[256] = {0}, nameBuf[256] = {0};
    CFStringGetCString(identifier, idBuf, sizeof(idBuf), kCFStringEncodingUTF8);
    CFStringGetCString(displayName, nameBuf, sizeof(nameBuf), kCFStringEncodingUTF8);

    if (action == 1) {
        check_status(TISRegisterInputSource(url), "Registering the input source");
    }

    TISInputSourceRef src = find_source(identifier);
    if (!src) {
        fprintf(stderr, "macOS did not list %s. Sign out and back in, then check Keyboard → Input Sources.\n", idBuf);
        return EXIT_FAILURE;
    }

    if (action != 0 && !get_flag(src, kTISPropertyInputSourceIsEnabled)) {
        check_status(TISEnableInputSource(src), "Enabling the input source");
        TISInputSourceRef refreshed = find_source(identifier);
        if (refreshed) { CFRelease(src); src = refreshed; }
    }
    if (action == 2) {
        if (!get_flag(src, kTISPropertyInputSourceIsEnabled)) {
            fprintf(stderr, "Add %s in System Settings → Keyboard → Text Input → Edit → + before selecting it.\n", nameBuf);
            return EXIT_FAILURE;
        }
        check_status(TISSelectInputSource(src), "Selecting the input source");
        TISInputSourceRef refreshed = find_source(identifier);
        if (refreshed) { CFRelease(src); src = refreshed; }
    }

    bool enabled = get_flag(src, kTISPropertyInputSourceIsEnabled);
    bool selected = get_flag(src, kTISPropertyInputSourceIsSelected);
    printf("%s registered, enabled=%s, selected=%s\n", idBuf, enabled ? "true" : "false", selected ? "true" : "false");
    if (action == 1 && !enabled) {
        printf("Add %s under Traditional Chinese in System Settings → Keyboard → Text Input → Edit → +.\n", nameBuf);
    }

    CFRelease(src);
    CFRelease(bundle);
    CFRelease(url);
    return EXIT_SUCCESS;
}
