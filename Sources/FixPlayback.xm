
#import "uYouPlus.h"
#import "UYTLog.h"
#import "SpoofStreams.h"

#import <YouTubeHeader/YTIHamplayerConfig.h>
#import <YouTubeHeader/YTIHamplayerHotConfig.h>
#import <YouTubeHeader/YTHotConfig.h>
#import <YouTubeHeader/MLInnerTubePlayerConfig.h>
#import <YouTubeHeader/MLDefaultPlayerViewFactory.h>
#import <YouTubeHeader/MLPlayerPool.h>
#import <YouTubeHeader/MLPlayerPoolImpl.h>
#import <YouTubeHeader/MLVideoDecoderFactory.h>
#import <YouTubeHeader/MLVideo.h>
#import <YouTubeHeader/YTMainAppVideoPlayerOverlayViewController.h>
#import <YouTubeHeader/YTPlayerResponse.h>
#import <YouTubeHeader/YTPlayerViewController.h>
#import <YouTubeHeader/YTWatchController.h>

@interface YTWatchController (uYouFixPlayback)
- (void)reload;
@end

@interface YTGLMediaPlayerViewFactory : NSObject
@end

// The pinned YouTubeHeader predates these members, but the shipped binary
// implements them. Declare them in a category so the hooks compile without
// editing the submodule.
@interface MLStreamingData (UYTFixPlayback)
- (BOOL)hasHLSData;
- (BOOL)hasSupportedAudioDASHStreams;
- (BOOL)hasSupportedVideoDASHStreams;
@end

#pragma mark - [1] Render path: force HAM render view to METAL (YTUHD / YouPiP)

%group gFixPlaybackRenderer

static void UYTFixForceRenderTypeBase(YTIHamplayerConfig *hamplayerConfig) {
    if (!hamplayerConfig) return;
    if (hamplayerConfig.renderViewType != HAMPLAYER_RENDER_VIEW_TYPE_METAL) {
        hamplayerConfig.renderViewType = HAMPLAYER_RENDER_VIEW_TYPE_METAL;
    }
}

static void UYTFixForceRenderTypeHot(YTIHamplayerHotConfig *hotConfig) {
    if (!hotConfig) return;
    if (hotConfig.renderViewType != HAMPLAYER_RENDER_VIEW_TYPE_METAL) {
        hotConfig.renderViewType = HAMPLAYER_RENDER_VIEW_TYPE_METAL;
    }
}

static void UYTFixForceRenderType(YTHotConfig *config) {
    if (!config) return;
    UYTFixForceRenderTypeHot(config.hamplayerHotConfig);
}

%hook MLPlayerPoolImpl
- (BOOL)canUsePlayerView:(id)playerView forPlayerConfig:(MLInnerTubePlayerConfig *)playerConfig {
    UYTFixForceRenderTypeBase(playerConfig.hamplayerConfig);
    return %orig;
}
%end

%hook MLPlayerPool
- (BOOL)canUsePlayerView:(id)playerView forVideo:(MLVideo *)video playerConfig:(MLInnerTubePlayerConfig *)playerConfig {
    UYTFixForceRenderTypeBase(playerConfig.hamplayerConfig);
    return %orig;
}
%end

%hook MLDefaultPlayerViewFactory
- (id)hamPlayerViewForVideo:(MLVideo *)video playerConfig:(MLInnerTubePlayerConfig *)playerConfig {
    UYTFixForceRenderType((YTHotConfig *)[self valueForKey:@"_hotConfig"]);
    UYTFixForceRenderTypeBase(playerConfig.hamplayerConfig);
    return %orig;
}
- (id)hamPlayerViewForPlayerConfig:(MLInnerTubePlayerConfig *)playerConfig {
    UYTFixForceRenderType((YTHotConfig *)[self valueForKey:@"_hotConfig"]);
    UYTFixForceRenderTypeBase(playerConfig.hamplayerConfig);
    return %orig;
}
- (BOOL)canUsePlayerView:(id)playerView forVideo:(MLVideo *)video playerConfig:(MLInnerTubePlayerConfig *)playerConfig {
    UYTFixForceRenderTypeBase(playerConfig.hamplayerConfig);
    return %orig;
}
- (BOOL)canUsePlayerView:(id)playerView forPlayerConfig:(MLInnerTubePlayerConfig *)playerConfig {
    UYTFixForceRenderTypeBase(playerConfig.hamplayerConfig);
    return %orig;
}
%end

%hook MLVideoDecoderFactory
- (void)prepareDecoderForFormatDescription:(id)formatDescription delegateQueue:(id)delegateQueue {
    UYTFixForceRenderTypeHot((YTIHamplayerHotConfig *)[self valueForKey:@"_hotConfig"]);
    %orig;
}
- (void)prepareDecoderForFormatDescription:(id)formatDescription setPixelBufferTypeOnlyIfEmpty:(BOOL)setPixelBufferTypeOnlyIfEmpty delegateQueue:(id)delegateQueue {
    UYTFixForceRenderTypeHot((YTIHamplayerHotConfig *)[self valueForKey:@"_hotConfig"]);
    %orig;
}
%end

%hook YTGLMediaPlayerViewFactory
- (BOOL)canUsePlayerView:(id)playerView forPlayerConfig:(MLInnerTubePlayerConfig *)playerConfig {
    UYTFixForceRenderTypeBase(playerConfig.hamplayerConfig);
    return %orig;
}
- (id)hamPlayerViewForPlayerConfig:(MLInnerTubePlayerConfig *)playerConfig {
    UYTFixForceRenderType((YTHotConfig *)[self valueForKey:@"_hotConfig"]);
    UYTFixForceRenderTypeBase(playerConfig.hamplayerConfig);
    return %orig;
}
%end

%end

#pragma mark - [2] Recover from an error in the middle of a video

// Always on. When a video that was already playing fails, fetch it again with
// YouTube's own reload and continue from where it stopped. This does not depend
// on what caused the error. A video that never started keeps its normal error.

@interface YTIPlayerResponse (uYouFixPlayback)
- (BOOL)isLivePlayback;
@end

@interface YTPlayerViewController (uYouFixPlayback)
- (YTPlayerResponse *)contentPlayerResponse;
- (CGFloat)contentVideoMediaTime;
@end

static NSString *uytRecoverVideoID = nil;       // the video the values below belong to
static CGFloat uytRecoverLastTime = 0;          // last position that played
static CGFloat uytRecoverProgress = 0;          // seconds played since the last reload
static CGFloat uytRecoverSeekTime = 0;          // position to return to after a reload
static NSUInteger uytRecoverAttempts = 0;       // reloads without 30 seconds of playback between
static NSTimeInterval uytRecoverLastReload = 0;

static YTWatchController *UYTWatchControllerOfPlayer(YTPlayerViewController *player) {
    if (![player isKindOfClass:%c(YTPlayerViewController)]) return nil;
    id delegate = player.UIDelegate;
    return [delegate isKindOfClass:%c(YTWatchController)] ? delegate : nil;
}

%group gRecoverPlayback

%hook YTPlayerViewController
- (void)potentiallyMutatedSingleVideo:(id)video currentVideoTimeDidChange:(id)time {
    %orig;
    if (self.isPlayingAd || !UYTWatchControllerOfPlayer(self)) return;
    NSString *videoID = [self contentVideoID];
    if (!videoID.length) return;
    CGFloat now = [self contentVideoMediaTime];
    if (![videoID isEqualToString:uytRecoverVideoID]) {
        uytRecoverVideoID = [videoID copy];
        uytRecoverLastTime = now;
        uytRecoverProgress = 0;
        uytRecoverSeekTime = 0;
        uytRecoverAttempts = 0;
        return;
    }
    if (uytRecoverSeekTime > 0) {
        CGFloat target = uytRecoverSeekTime;
        uytRecoverSeekTime = 0;
        uytRecoverLastTime = target;
        if (now < target - 3.0) [self seekToTime:target];
        return;
    }
    CGFloat step = now - uytRecoverLastTime;
    if (step > 0 && step < 5.0) uytRecoverProgress += step;
    uytRecoverLastTime = now;
    if (uytRecoverProgress >= 30.0) uytRecoverAttempts = 0;
}
%end

%hook YTMainAppVideoPlayerOverlayViewController
- (void)handleError:(NSError *)error {
    YTPlayerViewController *player = (YTPlayerViewController *)self.parentViewController;
    YTWatchController *watchController = UYTWatchControllerOfPlayer(player);
    NSString *videoID = watchController ? [player contentVideoID] : nil;
    BOOL wasPlaying = [videoID isEqualToString:uytRecoverVideoID] && (uytRecoverProgress >= 5.0 || uytRecoverAttempts > 0);
    BOOL spoofed = UYTSpoofStreamsUsedForVideo(videoID);
    if (!error || !videoID.length || (!wasPlaying && !spoofed)) {
        %orig;
        return;
    }
    NSTimeInterval now = [[NSProcessInfo processInfo] systemUptime];
    if (now - uytRecoverLastReload < 1.0) { // the same failure reported again
        %orig;
        return;
    }
    if (uytRecoverAttempts >= 3) {
        UYTDebugWarn(@"FixPlayback: giving up after 3 reloads, code %ld", (long)error.code);
        %orig;
        return;
    }
    if (![videoID isEqualToString:uytRecoverVideoID]) { // failed before it played
        uytRecoverVideoID = [videoID copy];
        uytRecoverLastTime = 0;
        uytRecoverProgress = 0;
        uytRecoverAttempts = 0;
    }
    if (spoofed) { // see SpoofStreams.xm
        if (uytRecoverProgress < 30.0) UYTSpoofStreamsRejectVideo(videoID);
        else UYTSpoofStreamsDiscardVisitorID();
    }
    uytRecoverAttempts++;
    uytRecoverLastReload = now;
    uytRecoverProgress = 0;
    uytRecoverSeekTime = player.contentPlayerResponse.playerData.isLivePlayback ? 0 : uytRecoverLastTime;
    UYTDebugInfo(@"FixPlayback: %@ code %ld at %.0f s, reload %lu", error.domain, (long)error.code, uytRecoverLastTime, (unsigned long)uytRecoverAttempts);
    // At once the first time, then after 3 and 6 seconds.
    __weak YTPlayerViewController *weakPlayer = player;
    __weak YTWatchController *weakWatch = watchController;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((uytRecoverAttempts - 1) * 3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ([[weakPlayer contentVideoID] isEqualToString:videoID]) [weakWatch reload];
    });
}
%end

%end

#pragma mark - [3] Route playback through HLS when the video offers a manifest

%group gFixPlaybackHLS

// The player-stack gate (MLPlayerPoolImpl canQueuePlayerPlayVideo /
// acquirePlayerForVideo) reads these two getters when deciding between the
// HAM/DASH path and MLAVPlayer. Reporting NO while HLS data exists routes
// playback to MLAVPlayer, whose MLStreamSelector prefers MLHLSStreamSelector.
// Falls back to the existing behavior when a video has no HLS manifest.
%hook MLStreamingData
- (BOOL)hasSupportedAudioDASHStreams {
    if ([self respondsToSelector:@selector(hasHLSData)] && [self hasHLSData]) return NO;
    return %orig;
}
- (BOOL)hasSupportedVideoDASHStreams {
    if ([self respondsToSelector:@selector(hasHLSData)] && [self hasHLSData]) return NO;
    return %orig;
}
%end

%end

%ctor {
    %init(gRecoverPlayback);
    if (!IS_ENABLED(kFixPlaybackIssues)) return;
    %init(gFixPlaybackRenderer);
    %init(gFixPlaybackHLS);
    UYTDebugInfo(@"[uYouPlus] FixPlayback: renderer and HLS hooks installed");
}
