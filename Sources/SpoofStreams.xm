/*
 * Plays videos with the streams of YouTube's visionOS client.
 *
 * The server can ask the app to prove that it is genuine while a video plays, and stops sending the video
 * if it does not get a valid answer. A re-signed app may not be able to give one. The streams of the visionOS
 * client do not need the answer, unless their URLs have "pcm2=yes".
 *
 * Modified port, from Java to Objective-C, of "Spoof video streams" of Morphe (GPLv3), with changes for iOS:
 * https://github.com/MorpheApp/morphe-patches (commit 49148694a883212f597255b7a197e8794e6908b0)
 *   ClientType.java           the VISIONOS_1_02 client
 *   PlayerRoutes.java         the player request
 *   VisitorIdRequester.java   the visitor ID request
 *   StreamingDataRequest.java the checks of the response, "pcm2" included
 *   ForceOriginalAudioPatch.java the language of the request
 *   SpoofVideoStreamsPatch.java   isPlainStreamRequest()
 * See Sources/NOTICE-Morphe.txt for the terms that apply to it. This is not the Morphe software itself.
 *
 * New code: the hooks, and handing the streams to the iOS player.
 */
#import "uYouPlus.h"
#import "UYTLog.h"
#import "SpoofStreams.h"

#import <YouTubeHeader/YTIFormatStream.h>
#import <YouTubeHeader/YTIMediaCommonConfig.h>
#import <YouTubeHeader/YTIPlayerRequest.h>
#import <YouTubeHeader/YTIPlayerResponse.h>
#import <YouTubeHeader/YTIStreamingData.h>
#import <YouTubeHeader/YTPlaybackData.h>
#import <YouTubeHeader/YTPlayerResponse.h>

// Members of YouTube 21.49.5 that the pinned YouTubeHeader does not declare.
@interface YTIResponseContext : NSObject
@property (nonatomic, copy) NSString *visitorData;
@end

@interface YTIPlayabilityStatus : NSObject
@property (nonatomic, assign) int status;
@end

@interface YTIPlayerConfig : NSObject
@property (nonatomic, strong) YTIMediaCommonConfig *mediaCommonConfig;
@end

@interface YTIVideoDetails (uYouSpoofStreams)
@property (nonatomic, assign) BOOL isLive;
@property (nonatomic, assign) BOOL isPostLiveDvr;
@end

@interface YTIStreamingData (uYouSpoofStreams)
@property (nonatomic, copy) NSString *serverAbrStreamingURL;
@property (nonatomic, strong) NSMutableArray *licenseInfosArray;
@end

@interface YTIPlayerResponse (uYouSpoofStreams) <NSCopying>
@property (nonatomic, strong) YTIResponseContext *responseContext;
@property (nonatomic, strong) YTIPlayabilityStatus *playabilityStatus;
@property (nonatomic, strong) YTIPlayerConfig *playerConfig;
@property (nonatomic, strong) YTIStreamingData *streamingData;
@property (nonatomic, assign) BOOL hasStreamingData;
+ (instancetype)parseFromData:(NSData *)data error:(NSError **)error;
@end

@interface YTPlayerResponse (uYouSpoofStreams)
- (instancetype)initWithPlayerData:(id)playerData responseDate:(id)responseDate offlineStateDate:(id)offlineStateDate mutableState:(id)mutableState trailer:(BOOL)trailer QOEController:(id)QOEController cacheKey:(id)cacheKey cacheContext:(id)cacheContext latencyLogger:(id)latencyLogger offlineRentalActivated:(BOOL)offlineRentalActivated;
- (id)responseDate;
- (id)offlineStateDate;
- (id)mutableState;
- (BOOL)isTrailer;
- (id)QOEController;
- (id)cacheKey;
- (id)cacheContext;
- (id)latencyLogger;
- (BOOL)isOfflineRentalActivated;
@end

@interface YTPlaybackData (uYouSpoofStreams)
+ (instancetype)playbackDataWithPlayerResponse:(id)playerResponse CPN:(id)CPN;
- (id)CPN;
@end

@interface YTPlaybackRequest : NSObject
- (YTIPlayerRequest *)protoRequest;
@end

#pragma mark - visionOS client

static NSString *const kClientName = @"VISIONOS";
static NSString *const kClientID = @"101";
static NSString *const kClientVersion = @"1.02";
static NSString *const kUserAgent = @"com.google.visionosyoutube/1.02 (RealityDevice14,1; U; CPU visionOS 26_6_1 like Mac OS X; en_US) gzip";
// The client gets a single audio track: the dub in the language of the request, or the original audio if there is
// none. YouTube does not dub into Norwegian on its own, so this gets the original audio.
static NSString *const kStreamLanguage = @"nb";
static NSString *const kAPI = @"https://youtubei.googleapis.com/youtubei/v1/";

static NSString *const kVisitorIDKey = @"uYouSpoofStreamsVisitorID";
static NSString *const kVisitorDateKey = @"uYouSpoofStreamsVisitorDate";
static const NSTimeInterval kVisitorLifetime = 30 * 24 * 60 * 60;
static const NSInteger kVisitorAttempts = 3;

static const NSTimeInterval kRequestTimeout = 5;
// How long a video may wait for the streams after its own response has arrived.
static const NSTimeInterval kMaxWait = 4;

static NSMutableSet<NSString *> *UYTSet(NSInteger which) {
    static NSMutableSet *used, *rejected;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ used = [NSMutableSet set]; rejected = [NSMutableSet set]; });
    return which ? rejected : used;
}

static BOOL UYTSetHas(NSInteger which, NSString *videoID) {
    if (!videoID.length) return NO;
    @synchronized (UYTSet(which)) { return [UYTSet(which) containsObject:videoID]; }
}

static void UYTSetPut(NSInteger which, NSString *videoID, BOOL present) {
    if (!videoID.length) return;
    @synchronized (UYTSet(which)) {
        if (present) [UYTSet(which) addObject:videoID];
        else [UYTSet(which) removeObject:videoID];
    }
}

BOOL UYTSpoofStreamsUsedForVideo(NSString *videoID) { return UYTSetHas(0, videoID); }

void UYTSpoofStreamsRejectVideo(NSString *videoID, BOOL reject) { UYTSetPut(1, videoID, reject); }

void UYTSpoofStreamsDiscardVisitorID(void) {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kVisitorIDKey];
}

static NSString *UYTSavedVisitorID(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSTimeInterval age = [NSDate date].timeIntervalSince1970 - [defaults doubleForKey:kVisitorDateKey];
    return age >= 0 && age < kVisitorLifetime ? [defaults stringForKey:kVisitorIDKey] : nil;
}

static void UYTSaveVisitorID(NSString *visitorID) {
    if (!visitorID.length) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:visitorID forKey:kVisitorIDKey];
    [defaults setDouble:[NSDate date].timeIntervalSince1970 forKey:kVisitorDateKey];
}

static NSURLSession *UYTSpoofSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Without cookies, so the requests are signed out.
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        configuration.HTTPShouldSetCookies = NO;
        configuration.URLCache = nil;
        configuration.timeoutIntervalForRequest = kRequestTimeout;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

static void UYTPost(NSString *path, NSDictionary *body, NSDictionary *headers, void (^completion)(NSData *data)) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[kAPI stringByAppendingString:path]]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = kRequestTimeout;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:kUserAgent forHTTPHeaderField:@"User-Agent"];
    [request setValue:kClientID forHTTPHeaderField:@"X-YouTube-Client-Name"];
    [request setValue:kClientVersion forHTTPHeaderField:@"X-YouTube-Client-Version"];
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *field, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:field];
    }];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[UYTSpoofSession() dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (status != 200) UYTDebugWarn(@"SpoofStreams: %@ failed, status %ld", [path componentsSeparatedByString:@"?"].firstObject, (long)status);
        completion(status == 200 && !error ? data : nil);
    }] resume];
}

static void UYTGetVisitorID(void (^completion)(NSString *visitorID)) {
    NSString *saved = UYTSavedVisitorID();
    if (saved.length) {
        completion(saved);
        return;
    }
    NSDictionary *body = @{ @"context": @{
        @"client": @{ @"clientName": kClientName, @"clientVersion": kClientVersion, @"hl": @"en-GB", @"gl": @"GB", @"utcOffsetMinutes": @0 },
        @"request": @{ @"useSsl": @YES },
        @"user": @{ @"lockedSafetyMode": @NO }
    } };
    UYTPost(@"visitor_id?prettyPrint=false&fields=responseContext.visitorData", body, @{ @"Accept-Language": @"en-GB, en;q=0.9" }, ^(NSData *data) {
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id context = [json isKindOfClass:[NSDictionary class]] ? json[@"responseContext"] : nil;
        id visitorID = [context isKindOfClass:[NSDictionary class]] ? context[@"visitorData"] : nil;
        if (![visitorID isKindOfClass:[NSString class]]) visitorID = nil;
        UYTSaveVisitorID(visitorID);
        completion(visitorID);
    });
}

static NSString *UYTQueryValue(NSString *url, NSString *name) {
    for (NSURLQueryItem *item in [NSURLComponents componentsWithString:url].queryItems)
        if ([item.name isEqualToString:name]) return item.value;
    return nil;
}

// Calls back with nil if the client has no usable streams of the video.
static void UYTFetchStreams(NSString *videoID, NSInteger attempt, void (^completion)(YTIStreamingData *streamingData)) {
    UYTGetVisitorID(^(NSString *visitorID) {
        NSMutableDictionary *client = [@{
            @"deviceMake": @"Apple",
            @"deviceModel": @"RealityDevice14,1",
            @"clientName": kClientName,
            @"clientVersion": kClientVersion,
            @"osName": @"visionOS",
            @"osVersion": @"26.6.1",
            @"hl": kStreamLanguage,
            @"gl": [NSLocale currentLocale].countryCode ?: @"US"
        } mutableCopy];
        NSMutableDictionary *headers = [@{ @"X-GOOG-API-FORMAT-VERSION": @"2" } mutableCopy];
        if (visitorID.length) {
            client[@"visitorData"] = visitorID;
            headers[@"X-Goog-Visitor-Id"] = visitorID;
        }
        NSDictionary *body = @{ @"context": @{ @"client": client }, @"contentCheckOk": @YES, @"racyCheckOk": @YES, @"videoId": videoID };
        UYTPost(@"player?fields=responseContext.visitorData,playabilityStatus,streamingData,playerConfig&alt=proto", body, headers, ^(NSData *data) {
            YTIPlayerResponse *response = data.length ? [%c(YTIPlayerResponse) parseFromData:data error:nil] : nil;
            if (!response) {
                completion(nil);
                return;
            }
            UYTSaveVisitorID(response.responseContext.visitorData);
            YTIStreamingData *streamingData = response.hasStreamingData ? response.streamingData : nil;
            if (response.playabilityStatus.status != 0 || !streamingData.adaptiveFormatsArray.count) { // 0 is OK
                UYTDebugWarn(@"SpoofStreams: no streams of %@, status %d", videoID, response.playabilityStatus.status);
                completion(nil);
                return;
            }
            for (YTIFormatStream *format in streamingData.adaptiveFormatsArray) {
                if (!format.URL.length) {
                    UYTDebugWarn(@"SpoofStreams: a stream of %@ has no URL", videoID);
                    completion(nil);
                    return;
                }
                // The server put this visitor ID in the test whose streams stop without the answer.
                if ([UYTQueryValue(format.URL, @"pcm2") isEqualToString:@"yes"]) {
                    UYTDebugWarn(@"SpoofStreams: visitor ID is in the attestation test, attempt %ld", (long)attempt);
                    UYTSpoofStreamsDiscardVisitorID();
                    if (attempt < kVisitorAttempts) UYTFetchStreams(videoID, attempt + 1, completion);
                    else completion(nil);
                    return;
                }
            }
            completion(streamingData);
        });
    });
}

#pragma mark - Player

// The streams of one playback request.
@interface UYTSpoofFetch : NSObject
@property (nonatomic, strong) YTIStreamingData *streamingData;
@property (nonatomic, strong) dispatch_group_t group;
@end

@implementation UYTSpoofFetch
@end

static UYTSpoofFetch *UYTStartFetch(NSString *videoID) {
    UYTSpoofFetch *fetch = [UYTSpoofFetch new];
    fetch.group = dispatch_group_create();
    dispatch_group_enter(fetch.group);
    UYTFetchStreams(videoID, 1, ^(YTIStreamingData *streamingData) {
        fetch.streamingData = streamingData;
        dispatch_group_leave(fetch.group);
    });
    return fetch;
}

static BOOL UYTCanReplaceStreams(YTPlaybackData *playbackData, NSString *videoID) {
    YTPlayerResponse *response = playbackData.playerResponse;
    YTIPlayerResponse *data = response.playerData;
    YTIVideoDetails *details = data.videoDetails;
    return playbackData.video && data.hasStreamingData && !response.isTrailer
        && [details.videoId isEqualToString:videoID]
        && !details.isLive && !details.isPostLiveDvr
        && !data.streamingData.licenseInfosArray.count;     // a protected video
}

// Returns a copy, because the app keeps the original response in its cache.
static YTPlaybackData *UYTReplaceStreams(YTPlaybackData *playbackData, YTIStreamingData *streamingData) {
    YTPlayerResponse *old = playbackData.playerResponse;
    YTIPlayerResponse *data = [old.playerData copy];
    streamingData.serverAbrStreamingURL = nil;
    data.streamingData = streamingData;
    // -[MLHAMPlayerItem loadWithInitialSeekRequired:initialSeekTime:] loads the URLs of the streams if this is NO.
    data.playerConfig.mediaCommonConfig.useServerDrivenAbr = NO;
    YTPlayerResponse *response = [[%c(YTPlayerResponse) alloc] initWithPlayerData:data responseDate:old.responseDate offlineStateDate:old.offlineStateDate mutableState:old.mutableState trailer:old.isTrailer QOEController:old.QOEController cacheKey:old.cacheKey cacheContext:old.cacheContext latencyLogger:old.latencyLogger offlineRentalActivated:old.isOfflineRentalActivated];
    YTPlaybackData *replaced = response ? [%c(YTPlaybackData) playbackDataWithPlayerResponse:response CPN:playbackData.CPN] : nil;
    return replaced.video ? replaced : nil;
}

%hook YTPlayerService

- (id)makePlaybackRequest:(YTPlaybackRequest *)request responseBlock:(void (^)(YTPlaybackData *))responseBlock errorBlock:(id)errorBlock {
    NSString *videoID = [request.protoRequest.videoId copy];
    if (!videoID.length || !responseBlock || UYTSetHas(1, videoID)) {
        UYTSetPut(0, videoID, NO);
        return %orig;
    }
    UYTSpoofFetch *fetch = UYTStartFetch(videoID);
    void (^replacement)(YTPlaybackData *) = ^(YTPlaybackData *playbackData) {
        if (!UYTCanReplaceStreams(playbackData, videoID)) {
            UYTSetPut(0, videoID, NO);
            responseBlock(playbackData);
            return;
        }
        void (^deliver)(BOOL) = ^(BOOL finished) {
            YTIStreamingData *streamingData = finished ? fetch.streamingData : nil;
            YTPlaybackData *replaced = streamingData ? UYTReplaceStreams(playbackData, streamingData) : nil;
            UYTSetPut(0, videoID, replaced != nil);
            UYTDebugInfo(@"SpoofStreams: %@ plays with %@", videoID, replaced ? @"visionOS streams" : @"its own streams");
            responseBlock(replaced ?: playbackData);
        };
        dispatch_time_t limit = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kMaxWait * NSEC_PER_SEC));
        if (![NSThread isMainThread]) {
            deliver(dispatch_group_wait(fetch.group, limit) == 0);
            return;
        }
        // Do not block the main thread.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL finished = dispatch_group_wait(fetch.group, limit) == 0;
            dispatch_async(dispatch_get_main_queue(), ^{ deliver(finished); });
        });
    };
    return %orig(request, replacement, errorBlock);
}

%end

// The app can request media with a POST body made for its own client, which these URLs do not accept.
%hook HAMDataLoadRequest

- (NSURLRequest *)buildURLRequest {
    NSURLRequest *request = %orig;
    NSURL *url = request.URL;
    if (![url.host hasSuffix:@".googlevideo.com"] || ![url.path isEqualToString:@"/videoplayback"]) return request;
    if (![request.HTTPMethod isEqualToString:@"POST"] || ![UYTQueryValue(url.absoluteString, @"c") isEqualToString:kClientName]) return request;
    NSMutableURLRequest *plain = [request mutableCopy];
    plain.HTTPMethod = @"GET";
    plain.HTTPBody = nil;
    for (NSString *field in @[@"Content-Type", @"Content-Encoding", @"Content-Length"]) [plain setValue:nil forHTTPHeaderField:field];
    return plain;
}

%end

%ctor {
    %init;
}
