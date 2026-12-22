#import <Foundation/Foundation.h>

// YES if the video was last loaded with the streams of the visionOS client.
BOOL UYTSpoofStreamsUsedForVideo(NSString *videoID);
// Play the video with the app's own streams from now on.
void UYTSpoofStreamsRejectVideo(NSString *videoID);
// Ask for a new visitor ID with the next video.
void UYTSpoofStreamsDiscardVisitorID(void);
