#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>

#import "LyricsEngine.h"

typedef void (*NTBDFRCloseBoxSetter)(BOOL visible);

@interface NSTouchBar (NTBPrivateSystemModal)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)touchBar
          systemTrayItemIdentifier:(NSTouchBarItemIdentifier)identifier;
+ (void)minimizeSystemModalTouchBar:(NSTouchBar *)touchBar;
@end

@interface NSTouchBarItem (NTBPrivateSystemTray)
+ (void)addSystemTrayItem:(NSTouchBarItem *)item;
@end

static NSString *const kNetEaseBundleIdentifier = @"com.netease.163music";
static NSTouchBarItemIdentifier const kTrayItemID = @"local.netease.touchbar.tray";
static NSTouchBarItemIdentifier const kControlsItemID = @"local.netease.touchbar.controls";
static NSTouchBarItemIdentifier const kLyricItemID = @"local.netease.touchbar.lyric";
static NSString *const kSleepSyncDefaultsKey = @"NTBSyncTouchBarWithDisplaySleep";

static const CGFloat kSegmentWidth = 50.0;
static const CGFloat kBarHeight = 30.0;
static const CGFloat kLyricItemWidth = 340.0;

static void NTBSetSystemModalCloseBoxHidden(void) {
    void *dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY);
    if (!dfr) return;
    NTBDFRCloseBoxSetter setter = (NTBDFRCloseBoxSetter)dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost");
    if (setter) {
        setter(NO);
    }
}

static BOOL NTBEnsureAccessibilityTrusted(BOOL promptIfNeeded) {
    if (AXIsProcessTrusted()) return YES;
    if (!promptIfNeeded) return NO;
    NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
}

#pragma mark - SF Symbols Native Vector Icons

static NSImage *NTBSymbolImage(NSString *symbolName, CGFloat pointSize, NSFontWeight weight, BOOL templateMode) {
    NSImage *base = [NSImage imageWithSystemSymbolName:symbolName accessibilityDescription:nil];
    if (!base) return nil;

    NSImageSymbolConfiguration *sizeCfg = [NSImageSymbolConfiguration configurationWithPointSize:pointSize
                                                                                          weight:weight];
    NSImage *configured = [base imageWithSymbolConfiguration:sizeCfg] ?: base;
    if (templateMode) {
        configured = [configured copy];
        configured.template = YES;
        return configured;
    }

    if (@available(macOS 12.0, *)) {
        NSImageSymbolConfiguration *whiteCfg = [NSImageSymbolConfiguration configurationWithHierarchicalColor:NSColor.whiteColor];
        NSImage *tinted = [configured imageWithSymbolConfiguration:whiteCfg];
        if (tinted) {
            tinted = [tinted copy];
            tinted.template = NO;
            return tinted;
        }
    }

    // Fallback tint render for macOS 11
    NSSize sz = configured.size;
    NSImage *rendered = [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect dstRect) {
        [configured drawInRect:dstRect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        [NSColor.whiteColor setFill];
        NSRectFillUsingOperation(dstRect, NSCompositingOperationSourceAtop);
        return YES;
    }];
    rendered.template = NO;
    return rendered;
}

#pragma mark - Targeted NetEase Menu Action via Accessibility

static AXUIElementRef NTBFindAXChild(AXUIElementRef container, BOOL (^predicate)(AXUIElementRef element)) {
    if (!container || !predicate) return NULL;
    CFTypeRef rawChildren = NULL;
    if (AXUIElementCopyAttributeValue(container, kAXChildrenAttribute, &rawChildren) != kAXErrorSuccess || !rawChildren) {
        return NULL;
    }
    AXUIElementRef hit = NULL;
    if (CFGetTypeID(rawChildren) == CFArrayGetTypeID()) {
        CFArrayRef list = (CFArrayRef)rawChildren;
        CFIndex count = CFArrayGetCount(list);
        for (CFIndex idx = 0; idx < count; idx++) {
            AXUIElementRef candidate = (AXUIElementRef)CFArrayGetValueAtIndex(list, idx);
            if (predicate(candidate)) {
                hit = (AXUIElementRef)CFRetain(candidate);
                break;
            }
        }
    }
    CFRelease(rawChildren);
    return hit;
}

static NSString *NTBReadAXString(AXUIElementRef element, CFStringRef attr) {
    CFTypeRef val = NULL;
    if (!element || AXUIElementCopyAttributeValue(element, attr, &val) != kAXErrorSuccess || !val) {
        return nil;
    }
    NSString *str = (CFGetTypeID(val) == CFStringGetTypeID()) ? [(__bridge NSString *)val copy] : nil;
    CFRelease(val);
    return str;
}

static BOOL NTBInvokeNetEaseMenuAction(NSArray<NSString *> *candidateItemTitles) {
    if (!AXIsProcessTrusted() || candidateItemTitles.count == 0) return NO;

    NSRunningApplication *targetApp = [[NSRunningApplication runningApplicationsWithBundleIdentifier:kNetEaseBundleIdentifier] firstObject];
    if (!targetApp || targetApp.isTerminated) return NO;

    AXUIElementRef axApp = AXUIElementCreateApplication(targetApp.processIdentifier);
    if (!axApp) return NO;
    AXUIElementSetMessagingTimeout(axApp, 0.6);

    CFTypeRef rawMenuBar = NULL;
    AXError barErr = AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute, &rawMenuBar);
    if (barErr != kAXErrorSuccess || !rawMenuBar || CFGetTypeID(rawMenuBar) != AXUIElementGetTypeID()) {
        if (rawMenuBar) CFRelease(rawMenuBar);
        CFRelease(axApp);
        return NO;
    }

    NSSet<NSString *> *controlBarNames = [NSSet setWithArray:@[@"控制", @"Control", @"Controls", @"播放控制"]];
    AXUIElementRef controlItem = NTBFindAXChild((AXUIElementRef)rawMenuBar, ^BOOL(AXUIElementRef el) {
        NSString *title = NTBReadAXString(el, kAXTitleAttribute);
        return title != nil && [controlBarNames containsObject:title];
    });

    AXUIElementRef submenu = NTBFindAXChild(controlItem, ^BOOL(AXUIElementRef el) {
        NSString *role = NTBReadAXString(el, kAXRoleAttribute);
        return [role isEqualToString:(__bridge NSString *)kAXMenuRole];
    });

    AXUIElementRef actionItem = NULL;
    for (NSString *wanted in candidateItemTitles) {
        actionItem = NTBFindAXChild(submenu, ^BOOL(AXUIElementRef el) {
            return [NTBReadAXString(el, kAXTitleAttribute) isEqualToString:wanted];
        });
        if (actionItem) break;
    }

    BOOL pressed = (actionItem != NULL) && (AXUIElementPerformAction(actionItem, kAXPressAction) == kAXErrorSuccess);

    if (actionItem) CFRelease(actionItem);
    if (submenu) CFRelease(submenu);
    if (controlItem) CFRelease(controlItem);
    CFRelease(rawMenuBar);
    CFRelease(axApp);
    return pressed;
}

#pragma mark - Native Touch Bar Components

@interface NTBSegmentButton : NSButton
@end

@implementation NTBSegmentButton

+ (instancetype)buttonWithSymbol:(NSString *)symbolName
                           label:(NSString *)label
                          target:(id)target
                          action:(SEL)action {
    NTBSegmentButton *btn = [[self alloc] initWithFrame:NSMakeRect(0, 0, kSegmentWidth, kBarHeight)];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.bordered = NO;
    btn.buttonType = NSButtonTypeMomentaryChange;
    btn.title = @"";
    btn.alternateTitle = @"";
    btn.image = NTBSymbolImage(symbolName, 15.5, NSFontWeightMedium, YES);
    btn.imagePosition = NSImageOnly;
    btn.imageScaling = NSImageScaleProportionallyDown;
    btn.contentTintColor = NSColor.whiteColor;
    btn.focusRingType = NSFocusRingTypeNone;
    btn.accessibilityLabel = label;
    btn.target = target;
    btn.action = action;
    btn.wantsLayer = YES;
    return btn;
}

- (void)drawRect:(NSRect)dirtyRect {
    if (self.isHighlighted) {
        [[NSColor colorWithWhite:1.0 alpha:0.14] setFill];
        NSRectFillUsingOperation(self.bounds, NSCompositingOperationSourceOver);
    }
    [super drawRect:dirtyRect];
}

@end

@interface NTBTransportGroupView : NSView
@property(nonatomic, assign) BOOL playingState;
@property(nonatomic, strong) NTBSegmentButton *toggleButton;
@property(nonatomic, strong) NSImage *playSymbol;
@property(nonatomic, strong) NSImage *pauseSymbol;
- (instancetype)initWithTarget:(id)target;
@end

@implementation NTBTransportGroupView

- (instancetype)initWithTarget:(id)target {
    self = [super initWithFrame:NSMakeRect(0, 0, kSegmentWidth * 3.0 + 2.0, kBarHeight)];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor colorWithWhite:0.20 alpha:1.0].CGColor;
        self.layer.cornerRadius = 7.0;
        self.layer.masksToBounds = YES;

        _playSymbol = NTBSymbolImage(@"play.fill", 15.5, NSFontWeightMedium, YES);
        _pauseSymbol = NTBSymbolImage(@"pause.fill", 15.5, NSFontWeightMedium, YES);

        NTBSegmentButton *prev = [NTBSegmentButton buttonWithSymbol:@"backward.end.fill"
                                                              label:@"上一首"
                                                             target:target
                                                             action:@selector(onPreviousTrack:)];
        NTBSegmentButton *toggle = [NTBSegmentButton buttonWithSymbol:@"play.fill"
                                                                label:@"播放或暂停"
                                                               target:target
                                                               action:@selector(onTogglePlayPause:)];
        NTBSegmentButton *next = [NTBSegmentButton buttonWithSymbol:@"forward.end.fill"
                                                              label:@"下一首"
                                                             target:target
                                                             action:@selector(onNextTrack:)];
        _toggleButton = toggle;

        NSView *divLeft = [[NSView alloc] initWithFrame:NSZeroRect];
        divLeft.translatesAutoresizingMaskIntoConstraints = NO;
        divLeft.wantsLayer = YES;
        divLeft.layer.backgroundColor = [NSColor colorWithWhite:0.08 alpha:1.0].CGColor;

        NSView *divRight = [[NSView alloc] initWithFrame:NSZeroRect];
        divRight.translatesAutoresizingMaskIntoConstraints = NO;
        divRight.wantsLayer = YES;
        divRight.layer.backgroundColor = [NSColor colorWithWhite:0.08 alpha:1.0].CGColor;

        NSStackView *stack = [NSStackView stackViewWithViews:@[prev, divLeft, toggle, divRight, next]];
        stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        stack.spacing = 0.0;
        stack.alignment = NSLayoutAttributeCenterY;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];

        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

            [prev.widthAnchor constraintEqualToConstant:kSegmentWidth],
            [prev.heightAnchor constraintEqualToConstant:kBarHeight],
            [toggle.widthAnchor constraintEqualToConstant:kSegmentWidth],
            [toggle.heightAnchor constraintEqualToConstant:kBarHeight],
            [next.widthAnchor constraintEqualToConstant:kSegmentWidth],
            [next.heightAnchor constraintEqualToConstant:kBarHeight],

            [divLeft.widthAnchor constraintEqualToConstant:1.0],
            [divLeft.heightAnchor constraintEqualToConstant:kBarHeight],
            [divRight.widthAnchor constraintEqualToConstant:1.0],
            [divRight.heightAnchor constraintEqualToConstant:kBarHeight],
        ]];
    }
    return self;
}

- (void)setPlayingState:(BOOL)playingState {
    if (_playingState == playingState) return;
    _playingState = playingState;
    self.toggleButton.image = playingState ? self.pauseSymbol : self.playSymbol;
}

@end

@interface NTBCenteredLyricLabel : NSTextField
- (void)updateDisplayString:(NSString *)value;
@end

@implementation NTBCenteredLyricLabel

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.editable = NO;
        self.selectable = NO;
        self.bezeled = NO;
        self.drawsBackground = NO;
        self.alignment = NSTextAlignmentCenter;
        self.textColor = NSColor.whiteColor;
        self.font = [NSFont systemFontOfSize:16.5 weight:NSFontWeightRegular];
        self.lineBreakMode = NSLineBreakByTruncatingTail;
        self.maximumNumberOfLines = 1;
        self.cell.usesSingleLineMode = YES;
        self.cell.scrollable = NO;
        self.stringValue = @"";
    }
    return self;
}

- (void)updateDisplayString:(NSString *)value {
    NSString *clean = value ?: @"";
    if ([self.stringValue isEqualToString:clean]) return;
    self.stringValue = clean;
}

@end

#pragma mark - App Controller

@interface NTBAppController : NSObject <NSApplicationDelegate, NSTouchBarDelegate, NSMenuDelegate>
@property(nonatomic, strong) NSTouchBar *systemTouchBar;
@property(nonatomic, strong) NSButtonTouchBarItem *trayTouchBarItem;
@property(nonatomic, strong) NTBTransportGroupView *transportView;
@property(nonatomic, strong) NTBCenteredLyricLabel *lyricLabel;

@property(nonatomic, strong) NSStatusItem *statusItem;
@property(nonatomic, strong) NSMenuItem *trackStatusMenuItem;
@property(nonatomic, strong) NSMenuItem *axStatusMenuItem;
@property(nonatomic, strong) NSMenuItem *sleepSyncMenuItem;

@property(nonatomic, assign) BOOL syncWithScreenSleep;
@property(nonatomic, assign) BOOL displayAsleep;
@property(nonatomic, assign) BOOL shuttingDown;

@property(nonatomic, strong) NTBLyricsStore *lyricsStore;
@property(nonatomic, strong) dispatch_queue_t axDispatchQueue;
@property(nonatomic, strong) dispatch_queue_t streamQueue;

@property(nonatomic, strong) NSTask *bridgeTask;
@property(nonatomic, strong) NSPipe *bridgeStdout;
@property(nonatomic, strong) NSPipe *bridgeStdin;
@property(nonatomic, strong) NSMutableData *lineAccumulator;

@property(nonatomic, assign) BOOL neteaseActive;
@property(nonatomic, copy) NSString *trackTitle;
@property(nonatomic, copy) NSString *trackArtist;
@property(nonatomic, assign) double trackDuration;
@property(nonatomic, copy) NSString *activeCacheKey;
@property(nonatomic, strong) NSArray<NTBLyricLine *> *activeLyrics;
@property(nonatomic, assign) double baseElapsed;
@property(nonatomic, assign) CFTimeInterval baseTimestamp;
@property(nonatomic, assign) double currentRate;
@property(nonatomic, assign) BOOL currentlyPlaying;
@property(nonatomic, strong) NSTimer *interpolationTimer;
@end

@implementation NTBAppController

- (void)applicationDidFinishLaunching:(__unused NSNotification *)notification {
    NTBSetSystemModalCloseBoxHidden();

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    self.syncWithScreenSleep = ([ud objectForKey:kSleepSyncDefaultsKey] == nil)
        ? YES
        : [ud boolForKey:kSleepSyncDefaultsKey];

    NSString *cacheDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/NeteaseTouchBar"];
    self.lyricsStore = [[NTBLyricsStore alloc] initWithCacheFilePath:[cacheDir stringByAppendingPathComponent:@"lyrics-cache.json"]];

    self.axDispatchQueue = dispatch_queue_create("local.netease.touchbar.ax", DISPATCH_QUEUE_SERIAL);
    self.streamQueue = dispatch_queue_create("local.netease.touchbar.stream", DISPATCH_QUEUE_SERIAL);
    self.lineAccumulator = [NSMutableData data];

    [self configureStatusBarMenu];
    [self configureSystemTouchBar];
    [self registerDisplaySleepNotifications];
    [self launchMediaRemoteBridge];

    NTBEnsureAccessibilityTrusted(YES);
}

- (void)applicationWillTerminate:(__unused NSNotification *)notification {
    self.shuttingDown = YES;
    [self haltInterpolationTimer];
    [self terminateMediaRemoteBridge];
}

#pragma mark - Status Bar Menu

- (void)configureStatusBarMenu {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
    self.statusItem.button.image = NTBSymbolImage(@"music.note", 14.0, NSFontWeightMedium, YES);
    self.statusItem.button.toolTip = @"NeteaseTouchBar";

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"NeteaseTouchBar"];
    menu.delegate = self;

    self.trackStatusMenuItem = [[NSMenuItem alloc] initWithTitle:@"网易云音乐：未在播放" action:nil keyEquivalent:@""];
    self.trackStatusMenuItem.enabled = NO;
    [menu addItem:self.trackStatusMenuItem];

    self.axStatusMenuItem = [[NSMenuItem alloc] initWithTitle:@"辅助功能权限：检查中…"
                                                       action:@selector(promptAccessibilityFromMenu:)
                                                keyEquivalent:@""];
    self.axStatusMenuItem.target = self;
    [menu addItem:self.axStatusMenuItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *showBarItem = [[NSMenuItem alloc] initWithTitle:@"恢复触控栏显示"
                                                         action:@selector(presentTouchBarModal:)
                                                  keyEquivalent:@""];
    showBarItem.target = self;
    [menu addItem:showBarItem];

    self.sleepSyncMenuItem = [[NSMenuItem alloc] initWithTitle:@"屏幕休眠时同步收起触控栏"
                                                        action:@selector(toggleSleepSyncOption:)
                                                 keyEquivalent:@""];
    self.sleepSyncMenuItem.target = self;
    self.sleepSyncMenuItem.state = self.syncWithScreenSleep ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:self.sleepSyncMenuItem];

    NSMenuItem *reloadCacheItem = [[NSMenuItem alloc] initWithTitle:@"清空并重载歌词缓存"
                                                             action:@selector(purgeAndReloadLyrics:)
                                                      keyEquivalent:@""];
    reloadCacheItem.target = self;
    [menu addItem:reloadCacheItem];

    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"退出 NeteaseTouchBar" action:@selector(terminate:) keyEquivalent:@"q"];

    self.statusItem.menu = menu;
}

- (void)menuNeedsUpdate:(__unused NSMenu *)menu {
    if (self.neteaseActive && self.trackTitle.length > 0) {
        NSString *summary = NTBFallbackTrackTitle(self.trackTitle, self.trackArtist);
        self.trackStatusMenuItem.title = [NSString stringWithFormat:@"%@：%@",
            self.currentlyPlaying ? @"正在播放" : @"已暂停", summary];
    } else {
        self.trackStatusMenuItem.title = @"网易云音乐：未在播放";
    }

    if (AXIsProcessTrusted()) {
        self.axStatusMenuItem.title = @"辅助功能权限：已就绪";
        self.axStatusMenuItem.action = nil;
    } else {
        self.axStatusMenuItem.title = @"辅助功能权限：未授权（点击授权）";
        self.axStatusMenuItem.action = @selector(promptAccessibilityFromMenu:);
    }
}

- (void)promptAccessibilityFromMenu:(__unused id)sender {
    NTBEnsureAccessibilityTrusted(YES);
}

- (void)purgeAndReloadLyrics:(__unused id)sender {
    [self.lyricsStore clearCache];
    if (self.neteaseActive && self.trackTitle.length > 0) {
        self.activeLyrics = nil;
        [self ensureLyricsLoadedForceReload:YES];
        [self syncUIWithCurrentTimeline];
    }
}

#pragma mark - System Modal Touch Bar & Display Sleep

- (void)configureSystemTouchBar {
    self.systemTouchBar = [[NSTouchBar alloc] init];
    self.systemTouchBar.delegate = self;
    self.systemTouchBar.defaultItemIdentifiers = @[
        kControlsItemID,
        NSTouchBarItemIdentifierFlexibleSpace,
        kLyricItemID,
        NSTouchBarItemIdentifierFlexibleSpace,
    ];

    NSImage *trayIcon = NTBSymbolImage(@"music.note", 16.0, NSFontWeightMedium, YES);
    self.trayTouchBarItem = [NSButtonTouchBarItem buttonTouchBarItemWithIdentifier:kTrayItemID
                                                                             image:trayIcon
                                                                            target:self
                                                                            action:@selector(presentTouchBarModal:)];
    self.trayTouchBarItem.customizationLabel = @"网易云歌词";

    if ([NSTouchBarItem respondsToSelector:@selector(addSystemTrayItem:)]) {
        [NSTouchBarItem addSystemTrayItem:self.trayTouchBarItem];
    }
    [self presentTouchBarModal:nil];
}

- (NSTouchBarItem *)touchBar:(__unused NSTouchBar *)touchBar
       makeItemForIdentifier:(NSTouchBarItemIdentifier)identifier {
    if ([identifier isEqualToString:kControlsItemID]) {
        NSCustomTouchBarItem *item = [[NSCustomTouchBarItem alloc] initWithIdentifier:identifier];
        NTBTransportGroupView *group = [[NTBTransportGroupView alloc] initWithTarget:self];
        self.transportView = group;
        item.view = group;
        [NSLayoutConstraint activateConstraints:@[
            [group.widthAnchor constraintEqualToConstant:kSegmentWidth * 3.0 + 2.0],
            [group.heightAnchor constraintEqualToConstant:kBarHeight],
        ]];
        item.customizationLabel = @"网易云播放控制";
        return item;
    }

    if ([identifier isEqualToString:kLyricItemID]) {
        NSCustomTouchBarItem *item = [[NSCustomTouchBarItem alloc] initWithIdentifier:identifier];
        NTBCenteredLyricLabel *label = [[NTBCenteredLyricLabel alloc] initWithFrame:NSMakeRect(0, 0, kLyricItemWidth, 24.0)];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        self.lyricLabel = label;

        NSView *holder = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kLyricItemWidth, kBarHeight)];
        holder.translatesAutoresizingMaskIntoConstraints = NO;
        [holder addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [holder.widthAnchor constraintEqualToConstant:kLyricItemWidth],
            [holder.heightAnchor constraintEqualToConstant:kBarHeight],
            [label.leadingAnchor constraintEqualToAnchor:holder.leadingAnchor],
            [label.trailingAnchor constraintEqualToAnchor:holder.trailingAnchor],
            [label.centerYAnchor constraintEqualToAnchor:holder.centerYAnchor],
        ]];
        item.view = holder;
        return item;
    }

    return nil;
}

- (void)registerDisplaySleepNotifications {
    NSNotificationCenter *nc = [NSWorkspace sharedWorkspace].notificationCenter;
    [nc addObserver:self selector:@selector(handleDisplaySleep:) name:NSWorkspaceScreensDidSleepNotification object:nil];
    [nc addObserver:self selector:@selector(handleDisplayWake:) name:NSWorkspaceScreensDidWakeNotification object:nil];
}

- (void)toggleSleepSyncOption:(NSMenuItem *)sender {
    self.syncWithScreenSleep = !self.syncWithScreenSleep;
    [[NSUserDefaults standardUserDefaults] setBool:self.syncWithScreenSleep forKey:kSleepSyncDefaultsKey];
    sender.state = self.syncWithScreenSleep ? NSControlStateValueOn : NSControlStateValueOff;
    if (self.syncWithScreenSleep && !self.displayAsleep) {
        [self presentTouchBarModal:nil];
    }
}

- (void)handleDisplaySleep:(__unused NSNotification *)note {
    self.displayAsleep = YES;
    [self evaluateTimerLifecycle];
    if (self.syncWithScreenSleep && self.systemTouchBar &&
        [NSTouchBar respondsToSelector:@selector(minimizeSystemModalTouchBar:)]) {
        [NSTouchBar minimizeSystemModalTouchBar:self.systemTouchBar];
    }
}

- (void)handleDisplayWake:(__unused NSNotification *)note {
    self.displayAsleep = NO;
    if (self.syncWithScreenSleep) {
        [self presentTouchBarModal:nil];
    }
    [self syncUIWithCurrentTimeline];
    [self evaluateTimerLifecycle];
}

- (void)presentTouchBarModal:(__unused id)sender {
    if (!self.systemTouchBar || self.displayAsleep) return;
    if ([NSTouchBar respondsToSelector:@selector(presentSystemModalTouchBar:systemTrayItemIdentifier:)]) {
        [NSTouchBar presentSystemModalTouchBar:self.systemTouchBar systemTrayItemIdentifier:kTrayItemID];
    }
}

#pragma mark - MediaRemote Event Stream Consumer

- (void)launchMediaRemoteBridge {
    if (self.shuttingDown || self.bridgeTask != nil) return;

    NSBundle *bundle = [NSBundle mainBundle];
    NSString *perlLoader = [bundle pathForResource:@"mediaremote-stream" ofType:@"pl"];
    NSString *streamDylib = [bundle pathForResource:@"MediaRemoteStream" ofType:@"dylib"];
    if (perlLoader.length == 0 || streamDylib.length == 0) return;

    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/perl"];
    task.arguments = @[perlLoader, streamDylib, @"stream_now_playing"];

    NSPipe *stdoutPipe = [NSPipe pipe];
    NSPipe *stdinPipe = [NSPipe pipe];
    task.standardOutput = stdoutPipe;
    task.standardInput = stdinPipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];

    __weak typeof(self) weakSelf = self;
    stdoutPipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *fh) {
        NSData *data = [fh availableData];
        if (data.length == 0) {
            fh.readabilityHandler = nil;
            return;
        }
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        dispatch_async(strongSelf.streamQueue, ^{
            [strongSelf appendAndSplitStreamBytes:data];
        });
    };

    task.terminationHandler = ^(NSTask *terminated) {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (strongSelf.bridgeTask == terminated) {
                strongSelf.bridgeTask = nil;
                strongSelf.bridgeStdout = nil;
                strongSelf.bridgeStdin = nil;
            }
            if (!strongSelf.shuttingDown) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                    [strongSelf launchMediaRemoteBridge];
                });
            }
        });
    };

    if ([task launchAndReturnError:nil]) {
        self.bridgeTask = task;
        self.bridgeStdout = stdoutPipe;
        self.bridgeStdin = stdinPipe;
    } else {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil;
    }
}

- (void)terminateMediaRemoteBridge {
    if (self.bridgeStdout) {
        self.bridgeStdout.fileHandleForReading.readabilityHandler = nil;
    }
    if (self.bridgeStdin) {
        @try {
            [self.bridgeStdin.fileHandleForWriting closeFile];
        } @catch (__unused NSException *ex) {}
    }
    if (self.bridgeTask.isRunning) {
        [self.bridgeTask terminate];
    }
    self.bridgeTask = nil;
    self.bridgeStdout = nil;
    self.bridgeStdin = nil;
}

- (void)appendAndSplitStreamBytes:(NSData *)chunk {
    [self.lineAccumulator appendData:chunk];
    const char *raw = (const char *)self.lineAccumulator.bytes;
    NSUInteger len = self.lineAccumulator.length;
    NSUInteger cursor = 0;

    for (NSUInteger i = 0; i < len; i++) {
        if (raw[i] == '\n') {
            if (i > cursor) {
                NSData *line = [self.lineAccumulator subdataWithRange:NSMakeRange(cursor, i - cursor)];
                [self decodeStreamJSONLine:line];
            }
            cursor = i + 1;
        }
    }
    if (cursor > 0) {
        [self.lineAccumulator replaceBytesInRange:NSMakeRange(0, cursor) withBytes:NULL length:0];
    }
}

- (void)decodeStreamJSONLine:(NSData *)line {
    if (line.length == 4 && memcmp(line.bytes, "null", 4) == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self ingestNowPlayingPayload:nil timestamp:CACurrentMediaTime()];
        });
        return;
    }
    NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if (![payload isKindOfClass:[NSDictionary class]]) return;
    CFTimeInterval ts = CACurrentMediaTime();
    dispatch_async(dispatch_get_main_queue(), ^{
        [self ingestNowPlayingPayload:payload timestamp:ts];
    });
}

- (void)ingestNowPlayingPayload:(NSDictionary *)payload timestamp:(CFTimeInterval)ts {
    NSString *bundle = [payload[@"bundleIdentifier"] isKindOfClass:[NSString class]] ? payload[@"bundleIdentifier"] : @"";
    NSString *title = [payload[@"title"] isKindOfClass:[NSString class]]
        ? [payload[@"title"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";

    if (![bundle isEqualToString:kNetEaseBundleIdentifier] || title.length == 0) {
        self.neteaseActive = NO;
        self.trackTitle = @"";
        self.trackArtist = @"";
        self.trackDuration = 0.0;
        self.activeCacheKey = nil;
        self.activeLyrics = nil;
        self.currentlyPlaying = NO;
        self.currentRate = 0.0;
        [self.lyricLabel updateDisplayString:@""];
        self.transportView.playingState = NO;
        [self evaluateTimerLifecycle];
        return;
    }

    NSString *artist = [payload[@"artist"] isKindOfClass:[NSString class]]
        ? [payload[@"artist"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    double duration = [payload[@"duration"] respondsToSelector:@selector(doubleValue)] ? [payload[@"duration"] doubleValue] : 0.0;
    double elapsed = [payload[@"elapsed"] respondsToSelector:@selector(doubleValue)] ? [payload[@"elapsed"] doubleValue] : 0.0;
    double rate = [payload[@"rate"] respondsToSelector:@selector(doubleValue)] ? [payload[@"rate"] doubleValue] : 0.0;
    BOOL playing = [payload[@"playing"] respondsToSelector:@selector(boolValue)] ? [payload[@"playing"] boolValue] : (rate > 0.01);

    self.neteaseActive = YES;
    self.trackTitle = title;
    self.trackArtist = artist;
    self.trackDuration = duration;
    self.baseElapsed = MAX(0.0, elapsed);
    self.baseTimestamp = ts;
    self.currentlyPlaying = playing;
    self.currentRate = playing ? MAX(0.0, rate) : 0.0;

    [self ensureLyricsLoadedForceReload:NO];
    [self syncUIWithCurrentTimeline];
    [self evaluateTimerLifecycle];
}

- (void)ensureLyricsLoadedForceReload:(BOOL)force {
    if (!self.neteaseActive || self.trackTitle.length == 0) return;

    NSString *key = NTBTrackCacheKey(self.trackTitle, self.trackArtist, self.trackDuration);
    BOOL isNewTrack = ![key isEqualToString:self.activeCacheKey];
    if (!force && !isNewTrack && self.activeLyrics != nil) return;

    if (isNewTrack) {
        self.activeCacheKey = key;
        self.activeLyrics = nil;
    }

    __weak typeof(self) weakSelf = self;
    NSArray<NTBLyricLine *> *hit = [self.lyricsStore cachedOrFetchLyricsForTitle:self.trackTitle
                                                                          artist:self.trackArtist
                                                                        duration:self.trackDuration
                                                                      completion:^(NSString *completedKey, NSArray<NTBLyricLine *> *lines) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if ([strongSelf.activeCacheKey isEqualToString:completedKey]) {
            strongSelf.activeLyrics = lines.count > 0 ? lines : nil;
            [strongSelf syncUIWithCurrentTimeline];
        }
    }];

    if (hit != nil) {
        self.activeLyrics = hit;
    }
}

- (double)projectedPlaybackSeconds {
    if (!self.neteaseActive) return 0.0;
    double pos = self.baseElapsed;
    if (self.currentlyPlaying && self.currentRate > 0.0) {
        pos += MAX(0.0, CACurrentMediaTime() - self.baseTimestamp) * self.currentRate;
    }
    if (self.trackDuration > 0.0 && pos > self.trackDuration) {
        pos = self.trackDuration;
    }
    return MAX(0.0, pos);
}

- (void)syncUIWithCurrentTimeline {
    if (!self.neteaseActive) {
        [self.lyricLabel updateDisplayString:@""];
        self.transportView.playingState = NO;
        return;
    }
    self.transportView.playingState = self.currentlyPlaying;
    NSString *line = NTBDisplayTextForTrack(self.trackTitle,
                                            self.trackArtist,
                                            self.activeLyrics,
                                            [self projectedPlaybackSeconds]);
    [self.lyricLabel updateDisplayString:line];
}

- (void)evaluateTimerLifecycle {
    BOOL needed = self.neteaseActive && self.currentlyPlaying && !self.displayAsleep && !self.shuttingDown;
    if (needed && !self.interpolationTimer) {
        self.interpolationTimer = [NSTimer scheduledTimerWithTimeInterval:0.05
                                                                   target:self
                                                                 selector:@selector(handleTimerTick:)
                                                                 userInfo:nil
                                                                  repeats:YES];
    } else if (!needed && self.interpolationTimer) {
        [self haltInterpolationTimer];
    }
}

- (void)haltInterpolationTimer {
    [self.interpolationTimer invalidate];
    self.interpolationTimer = nil;
}

- (void)handleTimerTick:(__unused NSTimer *)timer {
    [self syncUIWithCurrentTimeline];
}

#pragma mark - Transport Button Callbacks

- (void)sendMenuActionCandidates:(NSArray<NSString *> *)titles {
    if (!NTBEnsureAccessibilityTrusted(YES)) return;
    dispatch_async(self.axDispatchQueue, ^{
        NTBInvokeNetEaseMenuAction(titles);
    });
}

- (void)onPreviousTrack:(__unused id)sender {
    [self sendMenuActionCandidates:@[@"上一个", @"上一首", @"Previous", @"Previous Track"]];
}

- (void)onTogglePlayPause:(__unused id)sender {
    [self sendMenuActionCandidates:@[@"暂停", @"Pause", @"播放", @"Play", @"播放/暂停", @"Play/Pause"]];
}

- (void)onNextTrack:(__unused id)sender {
    [self sendMenuActionCandidates:@[@"下一个", @"下一首", @"Next", @"Next Track"]];
}

@end

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];
        NTBAppController *controller = [[NTBAppController alloc] init];
        application.delegate = controller;
        [application run];
    }
    return 0;
}
