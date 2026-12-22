// Prefer captions in the language of the iPhone.
//
// New code. When captions are on, YouTube takes the language that was last picked, else the default track of the
// video, else its first track, whatever language that is. The streams of SpoofStreams.xm also do not say which
// audio track they are, so the captions meant for another audio track can be taken.
//
// Only the automatic choice changes. A track picked in the captions menu is always used.
#import "uYouPlus.h"
#import <YouTubeHeader/MLInnerTubeCaptionController.h>
#import <YouTubeHeader/MLInnerTubeCaptionTrack.h>

@interface MLInnerTubeCaptionTrack (uYouCaptionLanguage)
- (NSString *)languageCode;
- (NSUInteger)trackType;
@end

@interface MLInnerTubeCaptionController (uYouCaptionLanguage)
- (NSArray *)userVisibleCaptionTracks;
@end

// See +[YTIPlayerCaptionsTrackListRenderer captionTrackWithEntry:]
static const NSUInteger kNormalTrack = 0;
static const NSUInteger kForcedTrack = 1; // "frc"

static NSInteger uytPickingCaptions = 0; // above 0 while a track picked in the menu is loaded

static NSString *UYTBaseLanguage(NSString *code) {
    return [[code stringByReplacingOccurrencesOfString:@"_" withString:@"-"] componentsSeparatedByString:@"-"].firstObject.lowercaseString;
}

static BOOL UYTIsDeviceLanguage(NSString *code) {
    NSString *device = UYTBaseLanguage([NSLocale preferredLanguages].firstObject);
    return device.length && [UYTBaseLanguage(code) isEqualToString:device];
}

%hook MLInnerTubeCaptionController

- (void)setSelectedCaptionTrack:(id)track selectionReason:(NSInteger)reason {
    uytPickingCaptions++;
    %orig;
    uytPickingCaptions--;
}

- (void)loadCaptionsWithTrack:(MLInnerTubeCaptionTrack *)track selectionReason:(NSInteger)reason {
    if (!track || uytPickingCaptions > 0 || ![NSThread isMainThread] || UYTIsDeviceLanguage(track.languageCode)) {
        %orig;
        return;
    }
    if (track.trackType == kForcedTrack) { // shown even if captions are off
        %orig(nil, reason);
        return;
    }
    for (MLInnerTubeCaptionTrack *candidate in [self userVisibleCaptionTracks]) {
        if (candidate.trackType == kNormalTrack && UYTIsDeviceLanguage(candidate.languageCode)) {
            %orig(candidate, reason);
            return;
        }
    }
    %orig(nil, reason); // no captions rather than foreign ones
}

%end
