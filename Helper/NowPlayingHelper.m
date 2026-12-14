// Reads macOS's system "Now Playing" (any app or browser tab) and sends it media
// commands. Built as a dylib and loaded into /usr/bin/perl, which Apple allows
// to use MediaRemote (third-party apps can't since macOS 15.4).
//
// Prints one JSON line per change on stdout. Reads commands on stdin:
//   "cmd <n>"  MRMediaRemoteSendCommand (0 play, 1 pause, 2 toggle, 4 next, 5 previous)
//   "seek <seconds>"
#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef void (*GetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*GetPlaying)(dispatch_queue_t, void (^)(Boolean));
typedef void (*GetClient)(dispatch_queue_t, void (^)(id));
typedef NSString *(*ClientString)(id);
typedef Boolean (*SendCommand)(int, NSDictionary *);
typedef void (*SetElapsed)(double);
typedef void (*Register)(dispatch_queue_t);

static GetInfo getInfo; static GetPlaying getPlaying; static GetClient getClient;
static ClientString clientBundle, clientParent; static SendCommand sendCommand; static SetElapsed setElapsed;
static NSString *lastLine, *lastArtKey;

static void emit(void) {
    dispatch_queue_t q = dispatch_get_main_queue();
    getClient(q, ^(id client) {
        NSString *bundle = client && clientBundle ? clientBundle(client) : nil;
        NSString *parent = client && clientParent ? clientParent(client) : nil;
        getPlaying(q, ^(Boolean playing) {
            getInfo(q, ^(NSDictionary *info) {
                NSMutableDictionary *o = [NSMutableDictionary dictionary];
                o[@"bundle"] = bundle ?: @"";
                o[@"parent"] = parent ?: @"";
                o[@"playing"] = @(playing);
                NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"] ?: @"";
                NSString *artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"] ?: @"";
                o[@"title"] = title;
                o[@"artist"] = artist;
                o[@"album"] = info[@"kMRMediaRemoteNowPlayingInfoAlbum"] ?: @"";
                o[@"duration"] = info[@"kMRMediaRemoteNowPlayingInfoDuration"] ?: @0;
                o[@"elapsed"] = info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] ?: @0;
                o[@"rate"] = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] ?: @0;
                NSDate *ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                o[@"timestamp"] = @(ts ? ts.timeIntervalSince1970 : 0);
                // Compare without the artwork, then add it only when the song changes.
                NSData *json = [NSJSONSerialization dataWithJSONObject:o options:NSJSONWritingSortedKeys error:nil];
                NSString *line = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
                if ([line isEqualToString:lastLine]) return;
                lastLine = line;
                NSString *artKey = [NSString stringWithFormat:@"%@|%@|%@", bundle, title, artist];
                NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                if (art && ![artKey isEqualToString:lastArtKey]) {
                    lastArtKey = artKey;
                    o[@"artwork"] = [art base64EncodedStringWithOptions:0];
                    json = [NSJSONSerialization dataWithJSONObject:o options:0 error:nil];
                    line = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
                }
                printf("%s\n", line.UTF8String);
                fflush(stdout);
            });
        });
    });
}

// Called by perl after loading (as an XSUB, whose arguments we ignore). Not a
// load-time constructor: running a run loop while the loader's lock is held
// made MediaRemote's callbacks stall after the first reading.
__attribute__((visibility("default"))) void np_main(void *interp, void *cv) {
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!mr) { printf("{\"error\":\"no MediaRemote\"}\n"); exit(1); }
    getInfo = dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getClient = dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
    clientBundle = dlsym(mr, "MRNowPlayingClientGetBundleIdentifier");
    clientParent = dlsym(mr, "MRNowPlayingClientGetParentAppBundleIdentifier");
    sendCommand = dlsym(mr, "MRMediaRemoteSendCommand");
    setElapsed = dlsym(mr, "MRMediaRemoteSetElapsedTime");
    Register reg = dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getPlaying || !getClient) { printf("{\"error\":\"missing symbols\"}\n"); exit(1); }

    if (reg) reg(dispatch_get_main_queue());
    for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
        [[NSNotificationCenter defaultCenter] addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *note) { emit(); }];
    }
    // Also re-read now and then: some players don't post every change.
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC, NSEC_PER_SEC / 4);
    // Every 10 s say the same thing again, so the app knows the helper is alive.
    __block int ticks = 0;
    dispatch_source_set_event_handler(t, ^{ if (++ticks % 5 == 0) lastLine = nil; emit(); });
    dispatch_resume(t);

    // Commands from the app; quit when it goes away (stdin closes).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char buf[256];
        while (fgets(buf, sizeof buf, stdin)) {
            int n; double s;
            if (sscanf(buf, "cmd %d", &n) == 1 && sendCommand) sendCommand(n, nil);
            else if (sscanf(buf, "seek %lf", &s) == 1 && setElapsed) setElapsed(s);
            dispatch_async(dispatch_get_main_queue(), ^{ emit(); });
        }
        exit(0);
    });
    if (getenv("NOWPLAYING_ONCE")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(0); });
    }
    CFRunLoopRun();
}
