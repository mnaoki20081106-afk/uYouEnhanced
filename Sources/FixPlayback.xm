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

// Always on. When a video fails with an error that YouTube offers to retry, fetch
// it again with its own reload and continue from where it stopped. This does not depend
// on what caused the error.

@interface YTIPlayerResponse (uYouFixPlayback)
- (BOOL)isLivePlayback;
@end

@interface NSError (uYouFixPlayback)
- (BOOL)playbackErrorIsRecoverable;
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
static BOOL uytRecoverPending = NO;             // a reload is about to start
static const NSUInteger kMaxAttempts = 5;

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
    if (uytRecoverPending) return; // still the video that failed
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
    // The app's own rule for "Tap to retry". It leaves out videos that cannot be played at all.
    if (!videoID.length || ![error respondsToSelector:@selector(playbackErrorIsRecoverable)] || ![error playbackErrorIsRecoverable]) {
        %orig;
        return;
    }
    BOOL sameVideo = [videoID isEqualToString:uytRecoverVideoID];
    if (sameVideo && uytRecoverPending) return; // the same failure reported again, a reload is on its way
    if (!sameVideo) { // failed before it played
        uytRecoverVideoID = [videoID copy];
        uytRecoverLastTime = 0;
        uytRecoverProgress = 0;
        uytRecoverSeekTime = 0;
        uytRecoverAttempts = 0;
    }
    if (uytRecoverAttempts >= kMaxAttempts) {
        UYTDebugWarn(@"FixPlayback: giving up after %lu reloads, code %ld", (unsigned long)kMaxAttempts, (long)error.code);
        uytRecoverAttempts = 0; // start over if the user taps to retry
        %orig;
        return;
    }
    // Ask for new streams of the same kind first, then change between the two kinds. See SpoofStreams.xm.
    BOOL spoofed = UYTSpoofStreamsUsedForVideo(videoID);
    if (spoofed && uytRecoverProgress >= 30.0) UYTSpoofStreamsDiscardVisitorID();
    if (uytRecoverAttempts > 0) UYTSpoofStreamsRejectVideo(videoID, spoofed);
    NSTimeInterval delay = 0.5 * (1 << uytRecoverAttempts); // 0.5, 1, 2, 4 and 8 seconds
    // A reload that failed before it returned to the position keeps that position.
    if (uytRecoverSeekTime <= 0) {
        CGFloat now = [player contentVideoMediaTime]; // is ahead of the last position if skipping failed
        uytRecoverSeekTime = sameVideo && now > 0 ? now : uytRecoverLastTime;
    }
    if (player.contentPlayerResponse.playerData.isLivePlayback) uytRecoverSeekTime = 0;
    uytRecoverAttempts++;
    uytRecoverProgress = 0;
    uytRecoverPending = YES;
    UYTDebugInfo(@"FixPlayback: %@ code %ld at %.0f s, reload %lu", error.domain, (long)error.code, uytRecoverSeekTime, (unsigned long)uytRecoverAttempts);
    // Without sound the app can be suspended in the background before it plays again.
    UIApplication *application = [UIApplication sharedApplication];
    __block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
    void (^endTask)(void) = ^{
        if (task == UIBackgroundTaskInvalid) return;
        [application endBackgroundTask:task];
        task = UIBackgroundTaskInvalid;
    };
    task = [application beginBackgroundTaskWithName:@"uYouRecoverPlayback" expirationHandler:endTask];
    __weak YTPlayerViewController *weakPlayer = player;
    __weak YTWatchController *weakWatch = watchController;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        uytRecoverPending = NO;
        if ([[weakPlayer contentVideoID] isEqualToString:videoID]) [weakWatch reload];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)), dispatch_get_main_queue(), endTask);
    });
}
%end

%end

%ctor {
    %init(gRecoverPlayback);
}
