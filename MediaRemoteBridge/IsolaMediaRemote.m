// Runs inside Apple's /usr/bin/perl (see mediaremote.pl). Streams now-playing state as JSON lines
// on stdout and accepts commands on stdin. Every MediaRemote symbol is optional.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

static void (*MRRegister)(dispatch_queue_t);
static void (*MRGetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
static void (*MRGetIsPlaying)(dispatch_queue_t, void (^)(BOOL));
static void (*MRGetClient)(dispatch_queue_t, void (^)(id));
static NSString *(*MRClientBundle)(id);
static NSString *(*MRClientParentBundle)(id);
static void (*MRSendCommand)(int, NSDictionary *);
static void (*MRSetElapsed)(double);

static dispatch_queue_t queue;
static NSUInteger gatherGeneration;   // drops results of superseded gathers (queue only)
static NSUInteger debounceGeneration; // main queue only
static NSData *lastArtwork;           // queue only

static NSNumber *finiteNumber(id value) {
    if (![value isKindOfClass:[NSNumber class]] || !isfinite([value doubleValue])) return nil;
    return value;
}

// A title cut through an emoji leaves half a surrogate pair, which NSJSONSerialization refuses (dropping the update).
static NSString *validString(id value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSMutableString *text = [value mutableCopy];   // by hand: a lossy conversion drops everything from there on
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (CFStringIsSurrogateHighCharacter(c) && i + 1 < text.length
            && CFStringIsSurrogateLowCharacter([text characterAtIndex:i + 1])) i++;
        else if (CFStringIsSurrogateHighCharacter(c) || CFStringIsSurrogateLowCharacter(c))
            [text replaceCharactersInRange:NSMakeRange(i, 1) withString:@"\uFFFD"];
    }
    return text;
}

static void emit(NSDictionary *info, BOOL playing, NSString *bundleID) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (info.count == 0) {
        lastArtwork = nil;   // the app drops its artwork here, so the same art must be re-sent later
        out[@"playing"] = @NO;
        out[@"empty"] = @YES;
    } else {
        NSString *prefix = @"kMRMediaRemoteNowPlayingInfo";
        id (^get)(NSString *) = ^id(NSString *key) { return info[[prefix stringByAppendingString:key]]; };
        for (NSString *key in @[@"Title", @"Artist", @"Album"]) {
            NSString *text = validString(get(key));
            if (text) out[key.lowercaseString] = text;
        }
        NSNumber *duration = finiteNumber(get(@"Duration"));
        NSNumber *elapsed = finiteNumber(get(@"ElapsedTime"));
        NSNumber *rate = finiteNumber(get(@"PlaybackRate"));
        if (duration) out[@"duration"] = duration;
        if (elapsed) out[@"elapsed"] = elapsed;
        if (rate) out[@"rate"] = rate;
        NSDate *timestamp = get(@"Timestamp");
        if ([timestamp isKindOfClass:[NSDate class]]) out[@"timestamp"] = @(timestamp.timeIntervalSince1970);
        out[@"playing"] = @(playing);
        if (bundleID) out[@"bundleID"] = bundleID;

        NSData *art = get(@"ArtworkData");
        if (![art isKindOfClass:[NSData class]] || art.length == 0) art = nil;
        if (art) {
            // Swift only checks artworkID for nil ("art unchanged"); the bytes decide whether to resend.
            out[@"artworkID"] = @"1";
            if (![art isEqualToData:lastArtwork]) {
                out[@"artwork"] = [art base64EncodedStringWithOptions:0];
                lastArtwork = art;
            }
        } else {
            lastArtwork = nil;
        }
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
    if (!json) return;
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void gather(void) {
    if (!MRGetInfo) return;
    MRGetInfo(queue, ^(NSDictionary *info) {
        NSUInteger generation = ++gatherGeneration;
        void (^finish)(BOOL, NSString *) = ^(BOOL playing, NSString *bundleID) {
            if (generation == gatherGeneration) emit(info, playing, bundleID);
        };
        void (^withPlaying)(BOOL) = ^(BOOL playing) {
            if (!MRGetClient) return finish(playing, nil);
            MRGetClient(queue, ^(id client) {
                NSString *bundleID = nil;
                if (client) {
                    if (MRClientParentBundle) bundleID = MRClientParentBundle(client);
                    if (!bundleID.length && MRClientBundle) bundleID = MRClientBundle(client);
                }
                finish(playing, bundleID.length ? bundleID : nil);
            });
        };
        if (MRGetIsPlaying) {
            MRGetIsPlaying(queue, withPlaying);
        } else {
            withPlaying([finiteNumber(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]) doubleValue] > 0);
        }
    });
}

static void scheduleGather(void) {
    NSUInteger generation = ++debounceGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation == debounceGeneration) gather();
    });
}

static void handleCommand(NSString *line) {
    int command = -1;
    if ([line isEqualToString:@"toggle"]) command = 2;
    else if ([line isEqualToString:@"next"]) command = 4;
    else if ([line isEqualToString:@"previous"]) command = 5;
    if (command >= 0) {
        if (MRSendCommand) MRSendCommand(command, nil);
    } else if ([line hasPrefix:@"seek "]) {
        double seconds = [[line substringFromIndex:5] doubleValue];
        if (MRSetElapsed && isfinite(seconds)) MRSetElapsed(seconds);
    }
}

__attribute__((visibility("default")))
void isola_run(void *perl, void *cv) {
    @autoreleasepool {
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (handle) {
            MRRegister = dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications");
            MRGetInfo = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
            MRGetIsPlaying = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
            MRGetClient = dlsym(handle, "MRMediaRemoteGetNowPlayingClient");
            MRClientBundle = dlsym(handle, "MRNowPlayingClientGetBundleIdentifier");
            MRClientParentBundle = dlsym(handle, "MRNowPlayingClientGetParentAppBundleIdentifier");
            MRSendCommand = dlsym(handle, "MRMediaRemoteSendCommand");
            MRSetElapsed = dlsym(handle, "MRMediaRemoteSetElapsedTime");
        }
        queue = dispatch_queue_create("app.isola.mediaremote", DISPATCH_QUEUE_SERIAL);
        if (MRRegister) MRRegister(queue);

        for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                                 @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                                 @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil
                queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) { scheduleGather(); }];
        }
        gather();

        // Parent process closing our stdin (or dying) ends the helper.
        NSThread *reader = [[NSThread alloc] initWithBlock:^{
            char *buffer = NULL;
            size_t capacity = 0;
            while (getline(&buffer, &capacity, stdin) > 0) {
                NSString *line = [[NSString stringWithUTF8String:buffer]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (line) dispatch_async(dispatch_get_main_queue(), ^{ handleCommand(line); });
            }
            exit(0);
        }];
        [reader start];
    }
    CFRunLoopRun();
}
