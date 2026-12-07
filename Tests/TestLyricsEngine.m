#import <Foundation/Foundation.h>
#import "../Sources/LyricsEngine.h"

static int gFailures = 0;

#define ASSERT_TRUE(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        gFailures++; \
    } \
} while (0)

#define ASSERT_EQ_STR(actual, expected, msg) do { \
    NSString *_a = (actual); \
    NSString *_e = (expected); \
    if (!((_a == nil && _e == nil) || [_a isEqualToString:_e])) { \
        fprintf(stderr, "FAIL [%s:%d]: %s (got '%s', expected '%s')\n", \
                __FILE__, __LINE__, (msg), [_a UTF8String] ?: "(nil)", [_e UTF8String] ?: "(nil)"); \
        gFailures++; \
    } \
} while (0)

static void TestLRCParserAndTimeline(void) {
    NSString *sampleLRC =
        @"[00:00.00] 作词 : 方文山\n"
        @"[00:12.50][01:02.05]天青色等烟雨 而我在等你\n"
        @"[00:16.800]炊烟袅袅升起 隔江千万里\n"
        @"[00:20.00]\n";

    NSArray<NTBLyricLine *> *lines = NTBParseLRC(sampleLRC);
    ASSERT_TRUE(lines.count == 5, "Multi-tag LRC should expand and sort into 5 timestamp entries");
    ASSERT_EQ_STR(NTBCurrentLyricLine(lines, 0.5), @"作词 : 方文山", "Early intro matches 00:00 header");
    ASSERT_EQ_STR(NTBCurrentLyricLine(lines, 13.0), @"天青色等烟雨 而我在等你", "First chorus tag matched");
    ASSERT_EQ_STR(NTBCurrentLyricLine(lines, 18.0), @"炊烟袅袅升起 隔江千万里", "Millisecond 3-digit tag matched");
    ASSERT_EQ_STR(NTBCurrentLyricLine(lines, 25.0), @"炊烟袅袅升起 隔江千万里", "Empty timestamp line preserves previous lyric");
    ASSERT_EQ_STR(NTBCurrentLyricLine(lines, 63.0), @"天青色等烟雨 而我在等你", "Second repeated chorus tag matched");
}

static void TestNoLyricsFallbackToTitleArtist(void) {
    // 1. Empty lyrics -> "歌名 - 歌手"
    ASSERT_EQ_STR(NTBDisplayTextForTrack(@"晴天", @"周杰伦", @[], 35.0),
                  @"晴天 - 周杰伦",
                  "No lyrics should fall back to '歌名 - 歌手'");

    // 2. Empty artist -> "歌名"
    ASSERT_EQ_STR(NTBDisplayTextForTrack(@"未命名Demo", @"", @[], 10.0),
                  @"未命名Demo",
                  "No lyrics and empty artist should display '歌名'");

    // 3. Pure music placeholder LRC -> treated as no lyrics -> "歌名 - 歌手"
    NSArray<NTBLyricLine *> *pureMusic = NTBParseLRC(@"[00:00.00] 纯音乐，请欣赏\n");
    ASSERT_TRUE(pureMusic.count == 0, "Pure music placeholder LRC should parse to empty lyrics");
    ASSERT_EQ_STR(NTBDisplayTextForTrack(@"Summer", @"Joe Hisaishi", pureMusic, 42.0),
                  @"Summer - Joe Hisaishi",
                  "Pure music should display '歌名 - 歌手'");

    // 4. Pre-lyric intro before first timestamp -> "歌名 - 歌手", then switches to lyric
    NSArray<NTBLyricLine *> *delayedStart = NTBParseLRC(@"[00:15.00]第一句歌词");
    ASSERT_EQ_STR(NTBDisplayTextForTrack(@"夜曲", @"周杰伦", delayedStart, 3.0),
                  @"夜曲 - 周杰伦",
                  "Before first timestamp should show '歌名 - 歌手'");
    ASSERT_EQ_STR(NTBDisplayTextForTrack(@"夜曲", @"周杰伦", delayedStart, 15.1),
                  @"第一句歌词",
                  "At/after first timestamp should show lyric line");

    // 5. Idle / empty title -> ""
    ASSERT_EQ_STR(NTBDisplayTextForTrack(@"", @"周杰伦", @[], 0.0),
                  @"",
                  "Idle state with empty title should display empty string");
}

static void TestSongMatchingAndDuets(void) {
    NSArray<NSDictionary *> *candidates = @[
        @{
            @"id": @1001,
            @"name": @"千里之外 (Live)",
            @"artists": @[@{@"name": @"周杰伦"}],
            @"duration": @280000
        },
        @{
            @"id": @1002,
            @"name": @"千里之外",
            @"artists": @[@{@"name": @"周杰伦"}, @{@"name": @"费玉清"}],
            @"duration": @256000
        },
        @{
            @"id": @1003,
            @"name": @"千里之外",
            @"artists": @[@{@"name": @"周杰伦"}, @{@"name": @"费玉清"}],
            @"duration": @295000
        }
    ];

    NSDictionary *chosen = NTBChooseBestSong(candidates, @"千里之外", @"周杰伦 / 费玉清", 256.2);
    ASSERT_TRUE([chosen[@"id"] isEqualToNumber:@1002], "Should match duet artist string and closest duration");
}

static void TestEmptyCachePoisonResistance(void) {
    NSString *tmpCache = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"ntb-test-%@.json", NSUUID.UUID.UUIDString]];
    // Write a poisoned cache file with an empty array entry and a valid entry
    NSDictionary *seed = @{
        NTBTrackCacheKey(@"Poisoned", @"Artist", 200.0): @[],
        NTBTrackCacheKey(@"Valid", @"Artist", 180.0): @[@[@12.5, @"测试歌词"]]
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:seed options:0 error:nil];
    [data writeToFile:tmpCache atomically:YES];

    NTBLyricsStore *store = [[NTBLyricsStore alloc] initWithCacheFilePath:tmpCache];
    NSArray<NTBLyricLine *> *validLoaded = [store cachedOrFetchLyricsForTitle:@"Valid"
                                                                       artist:@"Artist"
                                                                     duration:180.0
                                                                   completion:nil];
    ASSERT_TRUE(validLoaded.count == 1, "Valid non-empty cache entry should load");
    ASSERT_EQ_STR(validLoaded.firstObject.text, @"测试歌词", "Valid cached lyric text preserved");

    [store clearCache];
    ASSERT_TRUE(![[NSFileManager defaultManager] fileExistsAtPath:tmpCache], "clearCache should remove cache file");
}

int main(void) {
    @autoreleasepool {
        TestLRCParserAndTimeline();
        TestNoLyricsFallbackToTitleArtist();
        TestSongMatchingAndDuets();
        TestEmptyCachePoisonResistance();

        if (gFailures == 0) {
            printf("ALL TESTS PASSED\n");
            return 0;
        }
        fprintf(stderr, "%d test(s) failed\n", gFailures);
        return 1;
    }
}
