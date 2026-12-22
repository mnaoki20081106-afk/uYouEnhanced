#import "uYouPlus.h"
#import "UYTLog.h"
#import "SpoofStreams.h"

#import <YouTubeHeader/YTMainAppVideoPlayerOverlayViewController.h>
#import <YouTubeHeader/YTPlayerResponse.h>
#import <YouTubeHeader/YTPlayerViewController.h>
#import <YouTubeHeader/YTWatchController.h>

@interface YTWatchController (uYouFixPlayback)
- (void)reload;
@end

#pragma mark - Recover from an error in the middle of a video

// Always on. When a video that was already playing fails, fetch it again with
// YouTube's own reload and continue from where it stopped. This does not depend
// on what caused the error. A video that never started keeps its normal error,
// unless it was loaded with the streams of SpoofStreams.xm.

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

%ctor {
    %init(gRecoverPlayback);
}
