#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

typedef void (*MRRegisterNotificationsFn)(dispatch_queue_t queue);
typedef void (*MRGetPIDFn)(dispatch_queue_t queue, void (^completion)(int pid));
typedef void (*MRGetClientFn)(dispatch_queue_t queue, void (^completion)(id client));
typedef void (*MRGetIsPlayingFn)(dispatch_queue_t queue, void (^completion)(bool isPlaying));
typedef void (*MRGetInfoFn)(dispatch_queue_t queue, void (^completion)(NSDictionary *info));

@interface NSObject (MRClientIntrospection)
- (NSString *)bundleIdentifier;
- (NSString *)parentApplicationBundleIdentifier;
@end

static NSString *const kMRNotifInfoDidChange = @"kMRMediaRemoteNowPlayingInfoDidChangeNotification";
static NSString *const kMRNotifAppDidChange = @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification";
static NSString *const kMRNotifPlayingDidChange = @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification";
static NSString *const kMRNotifQueueDidChange = @"kMRMediaRemoteNowPlayingPlaybackQueueDidChangeNotification";

static NSString *const kMRInfoTitle = @"kMRMediaRemoteNowPlayingInfoTitle";
static NSString *const kMRInfoArtist = @"kMRMediaRemoteNowPlayingInfoArtist";
static NSString *const kMRInfoDuration = @"kMRMediaRemoteNowPlayingInfoDuration";
static NSString *const kMRInfoElapsedTime = @"kMRMediaRemoteNowPlayingInfoElapsedTime";
static NSString *const kMRInfoTimestamp = @"kMRMediaRemoteNowPlayingInfoTimestamp";
static NSString *const kMRInfoPlaybackRate = @"kMRMediaRemoteNowPlayingInfoPlaybackRate";

typedef struct {
    CFBundleRef bundle;
    MRRegisterNotificationsFn registerNotifications;
    MRGetPIDFn getPID;
    MRGetClientFn getClient;
    MRGetIsPlayingFn getIsPlaying;
    MRGetInfoFn getInfo;
} MRBridge;

static BOOL MRBridgeInit(MRBridge *bridge) {
    if (!bridge) return NO;
    memset(bridge, 0, sizeof(*bridge));
    NSURL *url = [NSURL fileURLWithPath:@"/System/Library/PrivateFrameworks/MediaRemote.framework"];
    bridge->bundle = CFBundleCreate(kCFAllocatorDefault, (__bridge CFURLRef)url);
    if (!bridge->bundle) return NO;

    bridge->registerNotifications = (MRRegisterNotificationsFn)CFBundleGetFunctionPointerForName(
        bridge->bundle, CFSTR("MRMediaRemoteRegisterForNowPlayingNotifications"));
    bridge->getPID = (MRGetPIDFn)CFBundleGetFunctionPointerForName(
        bridge->bundle, CFSTR("MRMediaRemoteGetNowPlayingApplicationPID"));
    bridge->getClient = (MRGetClientFn)CFBundleGetFunctionPointerForName(
        bridge->bundle, CFSTR("MRMediaRemoteGetNowPlayingClient"));
    bridge->getIsPlaying = (MRGetIsPlayingFn)CFBundleGetFunctionPointerForName(
        bridge->bundle, CFSTR("MRMediaRemoteGetNowPlayingApplicationIsPlaying"));
    bridge->getInfo = (MRGetInfoFn)CFBundleGetFunctionPointerForName(
        bridge->bundle, CFSTR("MRMediaRemoteGetNowPlayingInfo"));

    return bridge->getPID && bridge->getInfo && bridge->getIsPlaying;
}

static double SanitizeDouble(id value, double fallback) {
    if (![value isKindOfClass:[NSNumber class]]) return fallback;
    double d = [(NSNumber *)value doubleValue];
    if (isnan(d) || isinf(d)) return fallback;
    return d;
}

static NSDictionary *QuerySnapshot(const MRBridge *bridge, dispatch_queue_t callbackQueue) {
    __block int resolvedPID = 0;
    __block NSString *clientBundle = nil;
    __block BOOL isPlaying = NO;
    __block BOOL hasIsPlaying = NO;
    __block NSDictionary *rawInfo = nil;

    dispatch_group_t group = dispatch_group_create();

    dispatch_group_enter(group);
    bridge->getPID(callbackQueue, ^(int pid) {
        resolvedPID = pid;
        dispatch_group_leave(group);
    });

    if (bridge->getClient) {
        dispatch_group_enter(group);
        bridge->getClient(callbackQueue, ^(id client) {
            if (client) {
                if ([client respondsToSelector:@selector(parentApplicationBundleIdentifier)]) {
                    NSString *parent = [client parentApplicationBundleIdentifier];
                    if (parent.length > 0) clientBundle = [parent copy];
                }
                if (clientBundle.length == 0 && [client respondsToSelector:@selector(bundleIdentifier)]) {
                    NSString *bid = [client bundleIdentifier];
                    if (bid.length > 0) clientBundle = [bid copy];
                }
            }
            dispatch_group_leave(group);
        });
    }

    dispatch_group_enter(group);
    bridge->getIsPlaying(callbackQueue, ^(bool playing) {
        isPlaying = playing ? YES : NO;
        hasIsPlaying = YES;
        dispatch_group_leave(group);
    });

    dispatch_group_enter(group);
    bridge->getInfo(callbackQueue, ^(NSDictionary *info) {
        if ([info isKindOfClass:[NSDictionary class]]) {
            // Copy only scalar fields we need; intentionally skip artworkData.
            NSMutableDictionary *slim = [NSMutableDictionary dictionaryWithCapacity:6];
            if (info[kMRInfoTitle]) slim[kMRInfoTitle] = info[kMRInfoTitle];
            if (info[kMRInfoArtist]) slim[kMRInfoArtist] = info[kMRInfoArtist];
            if (info[kMRInfoDuration]) slim[kMRInfoDuration] = info[kMRInfoDuration];
            if (info[kMRInfoElapsedTime]) slim[kMRInfoElapsedTime] = info[kMRInfoElapsedTime];
            if (info[kMRInfoTimestamp]) slim[kMRInfoTimestamp] = info[kMRInfoTimestamp];
            if (info[kMRInfoPlaybackRate]) slim[kMRInfoPlaybackRate] = info[kMRInfoPlaybackRate];
            rawInfo = [slim copy];
        }
        dispatch_group_leave(group);
    });

    dispatch_time_t timeout = dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC);
    if (dispatch_group_wait(group, timeout) != 0) {
        return nil;
    }

    NSString *bundleID = nil;
    if (resolvedPID > 0) {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:resolvedPID];
        if (app.bundleIdentifier.length > 0) {
            bundleID = app.bundleIdentifier;
        }
    }
    if (bundleID.length == 0 && clientBundle.length > 0) {
        bundleID = clientBundle;
    }

    NSString *title = [rawInfo[kMRInfoTitle] isKindOfClass:[NSString class]] ? rawInfo[kMRInfoTitle] : @"";
    NSString *artist = [rawInfo[kMRInfoArtist] isKindOfClass:[NSString class]] ? rawInfo[kMRInfoArtist] : @"";
    double duration = SanitizeDouble(rawInfo[kMRInfoDuration], 0.0);
    double elapsed = SanitizeDouble(rawInfo[kMRInfoElapsedTime], 0.0);
    BOOL hasRate = [rawInfo[kMRInfoPlaybackRate] isKindOfClass:[NSNumber class]];
    double rawRate = SanitizeDouble(rawInfo[kMRInfoPlaybackRate], hasIsPlaying && isPlaying ? 1.0 : 0.0);

    id tsObj = rawInfo[kMRInfoTimestamp];
    if ([tsObj isKindOfClass:[NSDate class]]) {
        NSTimeInterval delta = [[NSDate date] timeIntervalSinceDate:(NSDate *)tsObj];
        if (delta > 0.0 && rawRate > 0.0) {
            elapsed += delta * rawRate;
        }
    }
    if (elapsed < 0.0) elapsed = 0.0;
    if (duration > 0.0 && elapsed > duration) elapsed = duration;

    BOOL effectivePlaying = hasIsPlaying ? isPlaying : (rawRate > 0.01);
    if (hasRate && rawRate <= 0.001) {
        effectivePlaying = NO;
    }
    double effectiveRate = effectivePlaying ? (rawRate > 0.01 ? rawRate : 1.0) : 0.0;

    return @{
        @"bundleIdentifier": bundleID ?: @"",
        @"title": title ?: @"",
        @"artist": artist ?: @"",
        @"duration": @(duration),
        @"elapsed": @(elapsed),
        @"rate": @(effectiveRate),
        @"playing": @(effectivePlaying),
    };
}

static void EmitSnapshot(const MRBridge *bridge, dispatch_queue_t callbackQueue) {
    @autoreleasepool {
        NSDictionary *snapshot = QuerySnapshot(bridge, callbackQueue);
        if (!snapshot) {
            fprintf(stdout, "null\n");
            fflush(stdout);
            return;
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:nil];
        if (json.length > 0) {
            fwrite(json.bytes, 1, json.length, stdout);
            fputc('\n', stdout);
            fflush(stdout);
        }
    }
}

__attribute__((visibility("default")))
void snapshot_now_playing(void) {
    @autoreleasepool {
        MRBridge bridge;
        if (!MRBridgeInit(&bridge)) {
            fprintf(stderr, "Failed to load MediaRemote.framework\n");
            exit(1);
        }
        dispatch_queue_t callbackQueue = dispatch_queue_create("local.netease.touchbar.mr-cb", DISPATCH_QUEUE_SERIAL);
        EmitSnapshot(&bridge, callbackQueue);
    }
}

__attribute__((visibility("default")))
void stream_now_playing(void) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);

        static MRBridge bridge;
        if (!MRBridgeInit(&bridge)) {
            fprintf(stderr, "Failed to load MediaRemote.framework\n");
            exit(1);
        }

        // Exit immediately if parent process closes stdin or terminates.
        dispatch_source_t stdinWatcher = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_event_handler(stdinWatcher, ^{
            char buf[64];
            ssize_t n = read(STDIN_FILENO, buf, sizeof(buf));
            if (n <= 0) {
                _exit(0);
            }
        });
        dispatch_resume(stdinWatcher);

        dispatch_queue_t callbackQueue = dispatch_queue_create("local.netease.touchbar.mr-cb", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_t queryQueue = dispatch_queue_create("local.netease.touchbar.mr-query", DISPATCH_QUEUE_SERIAL);

        __block BOOL coalescePending = NO;
        void (^scheduleQuery)(uint64_t) = ^(uint64_t delayMs) {
            dispatch_async(queryQueue, ^{
                if (coalescePending) return;
                coalescePending = YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delayMs * NSEC_PER_MSEC), queryQueue, ^{
                    coalescePending = NO;
                    EmitSnapshot(&bridge, callbackQueue);
                });
            });
        };

        if (bridge.registerNotifications) {
            bridge.registerNotifications(dispatch_get_main_queue());
        }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        NSArray<NSString *> *notifNames = @[
            kMRNotifInfoDidChange,
            kMRNotifAppDidChange,
            kMRNotifPlayingDidChange,
            kMRNotifQueueDidChange,
        ];
        for (NSString *name in notifNames) {
            [nc addObserverForName:name
                            object:nil
                             queue:nil
                        usingBlock:^(__unused NSNotification *note) {
                            scheduleQuery(25);
                        }];
        }

        // Low-frequency 1.5s anchor refresh inside the same process (zero fork/exec).
        dispatch_source_t timer = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queryQueue);
        dispatch_source_set_timer(timer,
                                  dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC),
                                  1500 * NSEC_PER_MSEC,
                                  150 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{
            if (!coalescePending) {
                EmitSnapshot(&bridge, callbackQueue);
            }
        });
        dispatch_resume(timer);

        // Emit initial snapshot immediately on startup.
        dispatch_async(queryQueue, ^{
            EmitSnapshot(&bridge, callbackQueue);
        });

        [[NSRunLoop mainRunLoop] run];
    }
}
