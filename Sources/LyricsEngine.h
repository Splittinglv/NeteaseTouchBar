#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface NTBLyricLine : NSObject
@property(nonatomic, assign, readonly) double timestamp;
@property(nonatomic, copy, readonly) NSString *text;
- (instancetype)initWithTimestamp:(double)timestamp text:(NSString *)text;
@end

/// Normalize text using NFKC + lowercase + Unicode alphanumeric characters only.
NSString *NTBMatchKey(NSString * _Nullable value);

/// Build a unique cache key combining title, artist, and rounded duration.
NSString *NTBTrackCacheKey(NSString *title, NSString * _Nullable artist, double durationSeconds);

/// Format fallback display string: "歌名 - 歌手" (or "歌名" if artist is empty, "" if title is empty).
NSString *NTBFallbackTrackTitle(NSString * _Nullable title, NSString * _Nullable artist);

/// Parse raw LRC text into timestamp-sorted lyric lines. Pure-music placeholder LRC returns empty array.
NSArray<NTBLyricLine *> *NTBParseLRC(NSString * _Nullable lrcText);

/// Return the active non-empty lyric line at elapsedSeconds, or nil if none.
NSString * _Nullable NTBCurrentLyricLine(NSArray<NTBLyricLine *> * _Nullable lines, double elapsedSeconds);

/// Return current lyric line when available; otherwise fall back to "歌名 - 歌手".
NSString *NTBDisplayTextForTrack(NSString * _Nullable title,
                                 NSString * _Nullable artist,
                                 NSArray<NTBLyricLine *> * _Nullable lines,
                                 double elapsedSeconds);

/// Rank NetEase search candidate dictionaries by title match, artist match (including duets), and duration proximity.
NSDictionary * _Nullable NTBChooseBestSong(NSArray<NSDictionary *> * _Nullable candidates,
                                           NSString *title,
                                           NSString * _Nullable artist,
                                           double targetDurationSeconds);

@interface NTBLyricsStore : NSObject
- (instancetype)initWithCacheFilePath:(NSString * _Nullable)cacheFilePath;
/// Returns cached lines immediately if available; otherwise starts an async fetch (if not already in flight / cooled down) and returns nil.
- (NSArray<NTBLyricLine *> * _Nullable)cachedOrFetchLyricsForTitle:(NSString *)title
                                                            artist:(NSString * _Nullable)artist
                                                          duration:(double)durationSeconds
                                                        completion:(void (^ _Nullable)(NSString *cacheKey, NSArray<NTBLyricLine *> *lines))completion;
- (void)clearCache;
@end

NS_ASSUME_NONNULL_END
