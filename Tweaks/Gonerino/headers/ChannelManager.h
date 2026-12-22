#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, ChannelState) {
    ChannelStateUnknown,
    ChannelStateSubscribed,
    ChannelStateNotSubscribed,
};

// Posted on the main queue when a channel's state may have changed.
extern NSString *const ChannelStateDidChangeNotification;

// Gonerino's ChannelManager with the list turned around: it holds the
// subscribed channels, and everything else is blocked.
@interface ChannelManager : NSObject

+ (instancetype)sharedInstance;

// From the Subscriptions feed.
- (void)addSubscribedNames:(NSSet<NSString *> *)names channelIDs:(NSSet<NSString *> *)channelIDs;

// From YouTube's own subscription state of one channel.
- (void)setSubscribed:(BOOL)subscribed channelID:(NSString *)channelID;

// The app was asked to subscribe to these. They stay blocked even when the
// button already shows them as subscribed.
- (void)refuseChannelIDs:(NSSet<NSString *> *)channelIDs;

- (ChannelState)stateOfChannelID:(NSString *)channelID;
- (BOOL)isNameSubscribed:(NSString *)name;
- (BOOL)canWatchChannelID:(NSString *)channelID name:(NSString *)name;

@end
