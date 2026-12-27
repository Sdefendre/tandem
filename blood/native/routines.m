#import "bridge.h"

static NSString *const storage = @"launcher.routines";
static NSArray *saved(void) {
    return [NSUserDefaults.standardUserDefaults arrayForKey:storage] ?: @[];
}
static NSDictionary *destination(NSURL *url) {
    if (!url.isFileURL) return nil;
    url = url.URLByStandardizingPath.URLByResolvingSymlinksInPath;
    NSDictionary *info = [url resourceValuesForKeys:@[NSURLIsDirectoryKey,NSURLIsPackageKey] error:nil];
    if (![info[NSURLIsDirectoryKey] boolValue]) return nil;
    if ([url.pathExtension.lowercaseString isEqual:@"app"]) {
        NSBundle *bundle = [NSBundle bundleWithURL:url];
        if (!bundle.bundleIdentifier.length || ![NSFileManager.defaultManager isExecutableFileAtPath:bundle.executablePath] ||
            ![[bundle objectForInfoDictionaryKey:@"CFBundlePackageType"] isEqual:@"APPL"]) return nil;
        return @{@"path":url.path, @"tool":@"open_app", @"bundle":bundle.bundleIdentifier};
    }
    if ([info[NSURLIsPackageKey] boolValue]) return nil;
    return @{@"path":url.path, @"tool":@"open_folder"};
}
uint64_t tandem_routines(void) {
    @autoreleasepool { return TDReply(saved()); }
}
uint64_t tandem_routine_edit(void) {
    @autoreleasepool {
        NSArray *all = saved();
        NSAlert *menu = [NSAlert new];
        menu.messageText = @"Launcher settings";
        menu.informativeText = @"Say “Start coding” to run a routine named Coding. You’ll review every destination before running. Manage clipboard history under Clips.";
        NSPopUpButton *list = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,400,28)];
        for (NSDictionary *item in all) [list addItemWithTitle:item[@"name"]];
        [menu addButtonWithTitle:@"Cancel"];
        [menu addButtonWithTitle:@"New routine"];
        if (all.count) {
            menu.accessoryView = list;
            [menu addButtonWithTitle:@"Edit"];
            [menu addButtonWithTitle:@"Delete…"];
        }
        NSInteger choice = [menu runModal] - NSAlertFirstButtonReturn;
        if (choice < 1 || TDStopped()) return 0;
        NSDictionary *item = choice >= 2 ? all[list.indexOfSelectedItem] : nil;
        if (choice == 3) {
            NSAlert *confirm = [NSAlert new];
            confirm.messageText = [@"Delete routine “" stringByAppendingFormat:@"%@”?",item[@"name"]];
            [confirm addButtonWithTitle:@"Cancel"];
            [confirm addButtonWithTitle:@"Delete"];
            if ([confirm runModal] != NSAlertSecondButtonReturn) return 0;
            return TDReply(@{@"id":item[@"id"], @"delete":@YES});
        }
        NSString *ident = item[@"id"] ?: NSUUID.UUID.UUIDString;
        NSMutableArray *steps = [item[@"steps"] mutableCopy] ?: [NSMutableArray array];
        NSTextField *name = [NSTextField textFieldWithString:item[@"name"] ?: @""];
        name.frame = NSMakeRect(0,34,440,26);
        name.placeholderString = @"Name (up to 48 letters, numbers or spaces)";
        while (!TDStopped()) {
            NSAlert *edit = [NSAlert new];
            edit.messageText = @"Apps and folders in launch order";
            edit.informativeText = @"Add up to 12 destinations. Select an entry to remove it or move it up.";
            NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0,0,440,64)];
            NSPopUpButton *paths = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,440,30)];
            for (NSDictionary *step in steps) [paths addItemWithTitle:step[@"path"]];
            [box addSubview:name];
            [box addSubview:paths];
            edit.accessoryView = box;
            [edit addButtonWithTitle:@"Cancel"];
            [edit addButtonWithTitle:@"Save"].enabled = steps.count > 0;
            [edit addButtonWithTitle:@"Add…"].enabled = steps.count < 12;
            [edit addButtonWithTitle:@"Remove"].enabled = steps.count > 0;
            [edit addButtonWithTitle:@"Move up"].enabled = steps.count > 1;
            NSInteger action = [edit runModal] - NSAlertFirstButtonReturn;
            if (action <= 0) return 0;
            if (action == 1) return TDReply(@{@"id":ident,@"name":name.stringValue,@"steps":steps});
            if (action == 2) {
                NSOpenPanel *picker = [NSOpenPanel openPanel];
                picker.canChooseDirectories = picker.canChooseFiles = picker.allowsMultipleSelection = YES;
                picker.treatsFilePackagesAsDirectories = NO;
                picker.prompt = @"Add apps or folders";
                if ([picker runModal] == NSModalResponseOK) for (NSURL *url in picker.URLs) {
                    NSDictionary *step = destination(url);
                    if (step && ![steps containsObject:step] && steps.count < 12) [steps addObject:step];
                    else NSBeep();
                }
            }
            NSInteger pos = paths.indexOfSelectedItem;
            if (action == 3 && pos >= 0) [steps removeObjectAtIndex:pos];
            if (action == 4 && pos > 0) [steps exchangeObjectAtIndex:pos withObjectAtIndex:pos-1];
        }
        return 0;
    }
}
uint8_t tandem_save_routine(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSDictionary *draft = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:n] options:0 error:nil];
        if (![draft[@"id"] length]) return 0;
        NSMutableArray *updated = [NSMutableArray array];
        for (NSDictionary *item in saved()) if (![item[@"id"] isEqual:draft[@"id"]]) [updated addObject:item];
        if (![draft[@"delete"] boolValue]) [updated addObject:draft];
        [NSUserDefaults.standardUserDefaults setObject:updated forKey:storage];
        return 1;
    }
}
uint8_t tandem_launch_step(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSDictionary *step = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:n] options:0 error:nil];
        NSURL *url = [NSURL fileURLWithPath:step[@"path"]];
        if (![destination(url) isEqual:step] || TDStopped()) return 0;
        if ([step[@"tool"] isEqual:@"open_folder"]) return [NSWorkspace.sharedWorkspace selectFile:nil inFileViewerRootedAtPath:url.path];
        __block BOOL finished = NO, success = NO;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:NSWorkspaceOpenConfiguration.configuration
            completionHandler:^(NSRunningApplication *app, NSError *err){
                dispatch_async(dispatch_get_main_queue(), ^{
                    success = !err && [app.bundleIdentifier isEqual:step[@"bundle"]] &&
                        [app.bundleURL.URLByResolvingSymlinksInPath.path isEqual:url.path];
                    finished = YES;
                });
            }];
        for (int i=0; !finished && !TDStopped() && i<500; i++) TDPump(.02);
        return success && !TDStopped();
    }
}
