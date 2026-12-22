#import <Foundation/Foundation.h>

// YES if the video was last loaded with the streams of the visionOS client.
BOOL UYTSpoofStreamsUsedForVideo(NSString *videoID);
// Whether the video is played with the app's own streams from now on.
void UYTSpoofStreamsRejectVideo(NSString *videoID, BOOL reject);
// Ask for a new visitor ID with the next video.
void UYTSpoofStreamsDiscardVisitorID(void);
