#import "LyricsEngine.h"
#include <float.h>
#include <math.h>
#include <sys/stat.h>

@implementation NTBLyricLine

- (instancetype)initWithTimestamp:(double)timestamp text:(NSString *)text {
    self = [super init];
    if (self) {
        _timestamp = timestamp;
        _text = [text copy] ?: @"";
    }
    return self;
}

@end

static NSString *NTBTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSString *NTBMatchKey(NSString *value) {
    NSString *trimmed = NTBTrimmed(value);
    if (trimmed.length == 0) return @"";
    NSString *normalized = [[trimmed precomposedStringWithCompatibilityMapping] lowercaseString];
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *result = [NSMutableString stringWithCapacity:normalized.length];
    [normalized enumerateSubstringsInRange:NSMakeRange(0, normalized.length)
                                   options:NSStringEnumerationByComposedCharacterSequences
                                usingBlock:^(NSString * _Nullable substring,
                                             __unused NSRange substringRange,
                                             __unused NSRange enclosingRange,
                                             __unused BOOL * _Nonnull stop) {
        if (substring.length > 0 && [substring rangeOfCharacterFromSet:alnum].location != NSNotFound) {
            // Ensure pure punctuation composed sequences are skipped
            BOOL allValid = YES;
            for (NSUInteger i = 0; i < substring.length; i++) {
                unichar c = [substring characterAtIndex:i];
                if (CFCharacterSetIsCharacterMember((__bridge CFCharacterSetRef)alnum, c) ||
                    (c >= 0xD800 && c <= 0xDFFF)) {
                    continue;
                }
                allValid = NO;
                break;
            }
            if (allValid) {
                [result appendString:substring];
            }
        }
    }];
    return [result copy];
}

NSString *NTBTrackCacheKey(NSString *title, NSString *artist, double durationSeconds) {
    NSString *t = NTBTrimmed(title);
    NSString *a = NTBTrimmed(artist);
    NSString *durKey = (durationSeconds > 0.5 && !isnan(durationSeconds) && !isinf(durationSeconds))
        ? [NSString stringWithFormat:@"%ld", (long)llround(durationSeconds)]
        : @"unknown";
    return [NSString stringWithFormat:@"%@\037%@\037%@", t, a, durKey];
}

NSString *NTBFallbackTrackTitle(NSString *title, NSString *artist) {
    NSString *t = NTBTrimmed(title);
    if (t.length == 0) return @"";
    NSString *a = NTBTrimmed(artist);
    if (a.length == 0) return t;
    return [NSString stringWithFormat:@"%@ - %@", t, a];
}

static BOOL NTBIsPureMusicPlaceholder(NSString *line) {
    NSString *trimmed = NTBTrimmed(line);
    if (trimmed.length == 0) return NO;
    return [trimmed isEqualToString:@"纯音乐，请欣赏"] ||
           [trimmed isEqualToString:@"纯音乐,请欣赏"] ||
           [trimmed isEqualToString:@"纯音乐，敬请欣赏"] ||
           [trimmed containsString:@"没有填词的纯音乐"];
}

NSArray<NTBLyricLine *> *NTBParseLRC(NSString *lrcText) {
    if (![lrcText isKindOfClass:[NSString class]] || lrcText.length == 0) {
        return @[];
    }

    static NSRegularExpression *timeRegex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        timeRegex = [NSRegularExpression regularExpressionWithPattern:@"\\[(\\d{1,3}):(\\d{2})(?:[.:](\\d{1,3}))?\\]"
                                                              options:0
                                                                error:nil];
    });

    NSMutableArray<NTBLyricLine *> *parsed = [NSMutableArray array];
    NSArray<NSString *> *rawLines = [lrcText componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];

    NSUInteger nonEmptyCount = 0;
    NSUInteger pureMusicMarkerCount = 0;

    for (NSString *rawLine in rawLines) {
        if (rawLine.length == 0) continue;
        NSArray<NSTextCheckingResult *> *matches = [timeRegex matchesInString:rawLine
                                                                      options:0
                                                                        range:NSMakeRange(0, rawLine.length)];
        if (matches.count == 0) continue;

        NSTextCheckingResult *lastMatch = matches.lastObject;
        NSUInteger lyricStart = NSMaxRange(lastMatch.range);
        NSString *lyric = lyricStart < rawLine.length
            ? NTBTrimmed([rawLine substringFromIndex:lyricStart])
            : @"";

        if (lyric.length > 0) {
            nonEmptyCount++;
            if (NTBIsPureMusicPlaceholder(lyric)) {
                pureMusicMarkerCount++;
            }
        }

        for (NSTextCheckingResult *match in matches) {
            NSString *minStr = [rawLine substringWithRange:[match rangeAtIndex:1]];
            NSString *secStr = [rawLine substringWithRange:[match rangeAtIndex:2]];
            double seconds = [minStr integerValue] * 60.0 + [secStr integerValue];
            NSRange fracRange = [match rangeAtIndex:3];
            if (fracRange.location != NSNotFound && fracRange.length > 0) {
                NSString *fracStr = [rawLine substringWithRange:fracRange];
                seconds += [fracStr integerValue] / pow(10.0, (double)fracStr.length);
            }
            [parsed addObject:[[NTBLyricLine alloc] initWithTimestamp:seconds text:lyric]];
        }
    }

    if (nonEmptyCount > 0 && nonEmptyCount == pureMusicMarkerCount) {
        return @[];
    }

    [parsed sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NTBLyricLine *a, NTBLyricLine *b) {
        if (a.timestamp < b.timestamp) return NSOrderedAscending;
        if (a.timestamp > b.timestamp) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    return [parsed copy];
}

NSString *NTBCurrentLyricLine(NSArray<NTBLyricLine *> *lines, double elapsedSeconds) {
    if (lines.count == 0) return nil;
    NSString *selected = nil;
    for (NTBLyricLine *item in lines) {
        if (item.timestamp > elapsedSeconds) {
            break;
        }
        if (item.text.length > 0) {
            selected = item.text;
        }
    }
    return selected;
}

NSString *NTBDisplayTextForTrack(NSString *title,
                                 NSString *artist,
                                 NSArray<NTBLyricLine *> *lines,
                                 double elapsedSeconds) {
    NSString *trimmedTitle = NTBTrimmed(title);
    if (trimmedTitle.length == 0) {
        return @"";
    }
    NSString *lyric = NTBCurrentLyricLine(lines, elapsedSeconds);
    if (lyric.length > 0) {
        return lyric;
    }
    return NTBFallbackTrackTitle(trimmedTitle, artist);
}

NSDictionary *NTBChooseBestSong(NSArray<NSDictionary *> *candidates,
                                NSString *title,
                                NSString *artist,
                                double targetDurationSeconds) {
    if (![candidates isKindOfClass:[NSArray class]] || candidates.count == 0) {
        return nil;
    }

    NSString *titleKey = NTBMatchKey(title);
    NSString *artistKey = NTBMatchKey(artist);

    NSDictionary *bestSong = nil;
    int bestTitleRank = INT_MAX;
    int bestArtistRank = INT_MAX;
    double bestDurationDelta = DBL_MAX;
    NSUInteger bestIndex = NSUIntegerMax;

    for (NSUInteger idx = 0; idx < candidates.count; idx++) {
        NSDictionary *song = candidates[idx];
        if (![song isKindOfClass:[NSDictionary class]]) continue;

        NSString *songNameKey = NTBMatchKey(song[@"name"]);
        int titleRank = [songNameKey isEqualToString:titleKey] ? 0 : 1;

        int artistRank = 2;
        if (artistKey.length == 0) {
            artistRank = 0;
        } else {
            NSArray *artistList = [song[@"artists"] isKindOfClass:[NSArray class]]
                ? song[@"artists"]
                : ([song[@"ar"] isKindOfClass:[NSArray class]] ? song[@"ar"] : @[]);
            NSMutableString *joinedArtists = [NSMutableString string];
            NSMutableArray<NSString *> *singleKeys = [NSMutableArray arrayWithCapacity:artistList.count];
            for (NSDictionary *artistObj in artistList) {
                if (![artistObj isKindOfClass:[NSDictionary class]]) continue;
                NSString *k = NTBMatchKey(artistObj[@"name"]);
                if (k.length > 0) {
                    [singleKeys addObject:k];
                    [joinedArtists appendString:k];
                }
            }
            if ([singleKeys containsObject:artistKey] || [joinedArtists isEqualToString:artistKey]) {
                artistRank = 0;
            } else if (singleKeys.count > 0 && [artistKey containsString:singleKeys.firstObject]) {
                artistRank = 1;
            }
        }

        id rawDur = song[@"duration"] ?: song[@"dt"];
        double songDuration = [rawDur respondsToSelector:@selector(doubleValue)]
            ? ([rawDur doubleValue] / 1000.0)
            : 0.0;
        double durationDelta = (targetDurationSeconds > 0.5 && songDuration > 0.5)
            ? fabs(songDuration - targetDurationSeconds)
            : DBL_MAX;

        BOOL isBetter = NO;
        if (titleRank != bestTitleRank) {
            isBetter = titleRank < bestTitleRank;
        } else if (artistRank != bestArtistRank) {
            isBetter = artistRank < bestArtistRank;
        } else if (fabs(durationDelta - bestDurationDelta) > 1e-6) {
            isBetter = durationDelta < bestDurationDelta;
        } else {
            isBetter = idx < bestIndex;
        }

        if (isBetter) {
            bestSong = song;
            bestTitleRank = titleRank;
            bestArtistRank = artistRank;
            bestDurationDelta = durationDelta;
            bestIndex = idx;
        }
    }

    return bestSong;
}

@interface NTBLyricsStore ()
@property(nonatomic, copy, nullable) NSString *cacheFilePath;
@property(nonatomic, strong) dispatch_queue_t lockQueue;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NTBLyricLine *> *> *memoryCache;
@property(nonatomic, strong) NSMutableSet<NSString *> *inFlightKeys;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *retryAfterByKey;
@property(nonatomic, strong) NSMutableSet<NSString *> *confirmedNoLyricKeys;
@property(nonatomic, strong) NSURLSession *session;
@end

@implementation NTBLyricsStore

- (instancetype)initWithCacheFilePath:(NSString *)cacheFilePath {
    self = [super init];
    if (self) {
        _cacheFilePath = [cacheFilePath copy];
        _lockQueue = dispatch_queue_create("local.netease.touchbar.lyrics-store", DISPATCH_QUEUE_SERIAL);
        _memoryCache = [NSMutableDictionary dictionary];
        _inFlightKeys = [NSMutableSet set];
        _retryAfterByKey = [NSMutableDictionary dictionary];
        _confirmedNoLyricKeys = [NSMutableSet set];

        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 8.0;
        config.timeoutIntervalForResource = 12.0;
        config.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        config.HTTPShouldSetCookies = NO;
        config.URLCache = nil;
        _session = [NSURLSession sessionWithConfiguration:config];

        [self loadDiskCache];
    }
    return self;
}

- (void)loadDiskCache {
    if (self.cacheFilePath.length == 0) return;
    NSData *data = [NSData dataWithContentsOfFile:self.cacheFilePath];
    if (data.length == 0) return;
    NSDictionary *raw = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![raw isKindOfClass:[NSDictionary class]]) return;

    for (NSString *key in raw) {
        if (![key isKindOfClass:[NSString class]]) continue;
        NSArray *entries = raw[key];
        if (![entries isKindOfClass:[NSArray class]] || entries.count == 0) {
            // Ignore empty entries so any historical empty cache entries never block future fetches.
            continue;
        }
        NSMutableArray<NTBLyricLine *> *lines = [NSMutableArray arrayWithCapacity:entries.count];
        for (NSArray *pair in entries) {
            if (![pair isKindOfClass:[NSArray class]] || pair.count < 2) continue;
            if (![pair[0] isKindOfClass:[NSNumber class]] || ![pair[1] isKindOfClass:[NSString class]]) continue;
            [lines addObject:[[NTBLyricLine alloc] initWithTimestamp:[pair[0] doubleValue] text:pair[1]]];
        }
        if (lines.count > 0) {
            self.memoryCache[key] = [lines copy];
        }
    }
}

- (void)persistDiskCacheLocked {
    if (self.cacheFilePath.length == 0) return;
    NSString *dir = [self.cacheFilePath stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir
  withIntermediateDirectories:YES
                   attributes:@{NSFilePosixPermissions: @0700}
                        error:nil];

    NSMutableDictionary *serializable = [NSMutableDictionary dictionaryWithCapacity:self.memoryCache.count];
    for (NSString *key in self.memoryCache) {
        NSArray<NTBLyricLine *> *lines = self.memoryCache[key];
        if (lines.count == 0) continue;
        NSMutableArray *pairs = [NSMutableArray arrayWithCapacity:lines.count];
        for (NTBLyricLine *line in lines) {
            [pairs addObject:@[@(line.timestamp), line.text ?: @""]];
        }
        serializable[key] = pairs;
    }

    NSData *json = [NSJSONSerialization dataWithJSONObject:serializable options:0 error:nil];
    if (json.length > 0) {
        [json writeToFile:self.cacheFilePath options:NSDataWritingAtomic error:nil];
        chmod(self.cacheFilePath.fileSystemRepresentation, S_IRUSR | S_IWUSR);
    }
}

- (void)clearCache {
    dispatch_sync(self.lockQueue, ^{
        [self.memoryCache removeAllObjects];
        [self.confirmedNoLyricKeys removeAllObjects];
        [self.retryAfterByKey removeAllObjects];
        if (self.cacheFilePath.length > 0) {
            [[NSFileManager defaultManager] removeItemAtPath:self.cacheFilePath error:nil];
        }
    });
}

- (NSArray<NTBLyricLine *> *)cachedOrFetchLyricsForTitle:(NSString *)title
                                                  artist:(NSString *)artist
                                                duration:(double)durationSeconds
                                              completion:(void (^)(NSString *cacheKey, NSArray<NTBLyricLine *> *lines))completion {
    NSString *trimmedTitle = NTBTrimmed(title);
    if (trimmedTitle.length == 0) return @[];

    NSString *key = NTBTrackCacheKey(trimmedTitle, artist, durationSeconds);
    __block NSArray<NTBLyricLine *> *cached = nil;
    __block BOOL shouldFetch = NO;

    dispatch_sync(self.lockQueue, ^{
        cached = self.memoryCache[key];
        if (cached != nil) {
            return;
        }
        if ([self.confirmedNoLyricKeys containsObject:key]) {
            cached = @[];
            return;
        }
        if ([self.inFlightKeys containsObject:key]) {
            return;
        }
        NSDate *retryAfter = self.retryAfterByKey[key];
        if (retryAfter && [retryAfter timeIntervalSinceNow] > 0.0) {
            return;
        }
        [self.inFlightKeys addObject:key];
        shouldFetch = YES;
    });

    if (cached != nil) {
        return cached;
    }
    if (shouldFetch) {
        [self fetchRemoteLyricsForTitle:trimmedTitle
                                 artist:NTBTrimmed(artist)
                               duration:durationSeconds
                               cacheKey:key
                             completion:completion];
    }
    return nil;
}

- (NSURLRequest *)neteaseRequestWithURL:(NSURL *)url {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"GET";
    [req setValue:@"Mozilla/5.0 NeteaseTouchBar/1.0" forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"https://music.163.com/" forHTTPHeaderField:@"Referer"];
    return req;
}

- (void)finishFetchForKey:(NSString *)key
                    lines:(NSArray<NTBLyricLine *> *)lines
           networkSuccess:(BOOL)networkSuccess
               completion:(void (^)(NSString *cacheKey, NSArray<NTBLyricLine *> *lines))completion {
    dispatch_async(self.lockQueue, ^{
        [self.inFlightKeys removeObject:key];
        if (!networkSuccess) {
            // Network error: never poison disk cache; retry after 20 seconds if still playing.
            self.retryAfterByKey[key] = [NSDate dateWithTimeIntervalSinceNow:20.0];
        } else {
            [self.retryAfterByKey removeObjectForKey:key];
            if (lines.count > 0) {
                self.memoryCache[key] = lines;
                [self persistDiskCacheLocked];
            } else {
                // Confirmed no lyrics on NetEase (e.g. instrumental / unindexed track): remember for this session only.
                [self.confirmedNoLyricKeys addObject:key];
            }
        }
        if (completion) {
            NSArray<NTBLyricLine *> *safeLines = lines ?: @[];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(key, safeLines);
            });
        }
    });
}

- (void)fetchRemoteLyricsForTitle:(NSString *)title
                           artist:(NSString *)artist
                         duration:(double)durationSeconds
                         cacheKey:(NSString *)key
                       completion:(void (^)(NSString *cacheKey, NSArray<NTBLyricLine *> *lines))completion {
    NSString *query = artist.length > 0
        ? [NSString stringWithFormat:@"%@ %@", title, artist]
        : title;

    NSURLComponents *searchComp = [NSURLComponents componentsWithString:@"https://music.163.com/api/search/get/web"];
    searchComp.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"type" value:@"1"],
        [NSURLQueryItem queryItemWithName:@"limit" value:@"10"],
        [NSURLQueryItem queryItemWithName:@"s" value:query],
    ];
    NSURL *searchURL = searchComp.URL;
    if (!searchURL) {
        [self finishFetchForKey:key lines:@[] networkSuccess:NO completion:completion];
        return;
    }

    NSURLSessionDataTask *searchTask = [self.session dataTaskWithRequest:[self neteaseRequestWithURL:searchURL]
                                                       completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        if (error || !data || (http && (http.statusCode < 200 || http.statusCode >= 300))) {
            [self finishFetchForKey:key lines:@[] networkSuccess:NO completion:completion];
            return;
        }
        NSDictionary *searchJSON = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![searchJSON isKindOfClass:[NSDictionary class]]) {
            [self finishFetchForKey:key lines:@[] networkSuccess:NO completion:completion];
            return;
        }
        NSDictionary *resultObj = [searchJSON[@"result"] isKindOfClass:[NSDictionary class]] ? searchJSON[@"result"] : nil;
        NSArray *songs = [resultObj[@"songs"] isKindOfClass:[NSArray class]] ? resultObj[@"songs"] : @[];
        NSDictionary *chosen = NTBChooseBestSong(songs, title, artist, durationSeconds);
        id songID = chosen[@"id"];
        if (!songID) {
            [self finishFetchForKey:key lines:@[] networkSuccess:YES completion:completion];
            return;
        }

        NSString *songIDStr = [NSString stringWithFormat:@"%@", songID];
        NSURLComponents *lyricComp = [NSURLComponents componentsWithString:@"https://music.163.com/api/song/lyric"];
        lyricComp.queryItems = @[
            [NSURLQueryItem queryItemWithName:@"id" value:songIDStr],
            [NSURLQueryItem queryItemWithName:@"lv" value:@"1"],
            [NSURLQueryItem queryItemWithName:@"kv" value:@"1"],
            [NSURLQueryItem queryItemWithName:@"tv" value:@"-1"],
        ];
        NSURL *lyricURL = lyricComp.URL;
        if (!lyricURL) {
            [self finishFetchForKey:key lines:@[] networkSuccess:NO completion:completion];
            return;
        }

        NSURLSessionDataTask *lyricTask = [self.session dataTaskWithRequest:[self neteaseRequestWithURL:lyricURL]
                                                          completionHandler:^(NSData *lData, NSURLResponse *lResp, NSError *lErr) {
            NSHTTPURLResponse *lHttp = [lResp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)lResp : nil;
            if (lErr || !lData || (lHttp && (lHttp.statusCode < 200 || lHttp.statusCode >= 300))) {
                [self finishFetchForKey:key lines:@[] networkSuccess:NO completion:completion];
                return;
            }
            NSDictionary *lyricJSON = [NSJSONSerialization JSONObjectWithData:lData options:0 error:nil];
            if (![lyricJSON isKindOfClass:[NSDictionary class]]) {
                [self finishFetchForKey:key lines:@[] networkSuccess:NO completion:completion];
                return;
            }
            if ([lyricJSON[@"nolyric"] respondsToSelector:@selector(boolValue)] && [lyricJSON[@"nolyric"] boolValue]) {
                [self finishFetchForKey:key lines:@[] networkSuccess:YES completion:completion];
                return;
            }
            NSDictionary *lrcObj = [lyricJSON[@"lrc"] isKindOfClass:[NSDictionary class]] ? lyricJSON[@"lrc"] : nil;
            NSString *rawLyric = [lrcObj[@"lyric"] isKindOfClass:[NSString class]] ? lrcObj[@"lyric"] : nil;
            NSArray<NTBLyricLine *> *parsedLines = NTBParseLRC(rawLyric);
            [self finishFetchForKey:key lines:parsedLines networkSuccess:YES completion:completion];
        }];
        [lyricTask resume];
    }];
    [searchTask resume];
}

@end
