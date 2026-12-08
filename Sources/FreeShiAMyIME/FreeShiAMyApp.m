#import "FreeShiAMyIME.h"

extern const uint8_t fs_embedded_dict_start[];
extern const uint8_t fs_embedded_dict_end[];

static FSDict *gSharedDict = NULL;

FSDict *fs_shared_dictionary(void) {
    return gSharedDict;
}

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        NSString *identifier = bundle.bundleIdentifier;
        NSString *connection = [bundle objectForInfoDictionaryKey:@"InputMethodConnectionName"];
        NSString *className = [bundle objectForInfoDictionaryKey:@"InputMethodServerControllerClass"];
        if (![identifier isKindOfClass:[NSString class]] ||
            ![connection isKindOfClass:[NSString class]] ||
            ![className isKindOfClass:[NSString class]] ||
            NSClassFromString(className) != [FreeShiAMyInputController class]) {
            NSLog(@"FreeShiamy could not read its input method bundle metadata.");
            return EXIT_FAILURE;
        }

        size_t dictLen = (size_t)(fs_embedded_dict_end - fs_embedded_dict_start);
        if (!(gSharedDict = fs_dict_load_fsdb_memory(fs_embedded_dict_start, dictLen, false))) {
            NSLog(@"FreeShiamy could not load its bundled dictionaries.");
            return EXIT_FAILURE;
        }

        NSApplication *application = [NSApplication sharedApplication];
        IMKServer *server = [[IMKServer alloc] initWithName:connection bundleIdentifier:identifier];
        if (!server) {
            NSLog(@"FreeShiamy could not start its input method server.");
            fs_dict_free(gSharedDict);
            return EXIT_FAILURE;
        }

        [application run];
        (void)server;
        fs_dict_free(gSharedDict);
    }
    return EXIT_SUCCESS;
}
