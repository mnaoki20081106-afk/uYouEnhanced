#import <Foundation/Foundation.h>

// What a serialized YouTube renderer says about the videos in it. The field
// numbers are the ones registered in the YouTube 21.49.5 binary.
@interface ProtoScan : NSObject

@property (nonatomic, strong, readonly) NSMutableSet<NSString *> *ownerNames; // YTIWatchEndpoint
@property (nonatomic, strong, readonly) NSMutableSet<NSString *> *channelIDs; // YTIBrowseEndpoint
@property (nonatomic, assign, readonly) BOOL                      hasShort;   // YTIReelWatchEndpoint

+ (instancetype)scanData:(NSData *)data;

@end

// Every "UC" + 22 characters channel ID in the bytes.
NSSet<NSString *> *ChannelIDsInData(NSData *data);
BOOL               IsChannelID(NSString *string);
