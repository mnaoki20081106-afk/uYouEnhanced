#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class FeedMetadataRecord;

NS_ASSUME_NONNULL_BEGIN

// Learning mode: only channels the account is subscribed to can be watched.
//
// The allowed list is collected from the Subscriptions tab while the mode is
// unlocked (setup), and frozen once a parent locks it with a PIN. While locked:
//   - every feed drops videos whose channel is not on the list (Gonerino's
//     blocking path, inverted from "blocked list" to "allowed list");
//   - playback of a video from any other channel is stopped and covered;
//   - nothing new is collected, so subscribing to a new channel, signing in
//     with another account or signing out changes nothing about what can be seen.
@interface LearningMode : NSObject

+ (instancetype)sharedInstance;

// Locked = the allowed list is enforced and frozen.
@property (nonatomic, readonly, getter=isLocked) BOOL locked;
// Locked and the list is not empty. An empty list is never enforced, so a
// mistaken lock cannot leave a blank app.
@property (nonatomic, readonly, getter=isEnforcing) BOOL enforcing;

- (NSArray<NSString *> *)allowedChannels;
- (NSUInteger)allowedChannelIDCount;
- (BOOL)isChannelAllowed:(nullable NSString *)channelName;
- (BOOL)isChannelIDAllowed:(nullable NSString *)channelID;

// Collection. Both do nothing while locked.
- (void)collectAllowedChannel:(nullable NSString *)channelName;
- (void)collectChannelID:(nullable NSString *)channelID forChannel:(nullable NSString *)channelName;

- (void)removeAllowedChannel:(NSString *)channelName;
- (void)removeAllAllowedChannels;

- (BOOL)hasPIN;
- (BOOL)verifyPIN:(nullable NSString *)pin;
- (void)setPIN:(NSString *)pin;
- (void)setLocked:(BOOL)locked;

// Feed decision: YES when enforcing, the channel is known and it is not allowed.
// An unknown channel is left to the playback guard: Gonerino often only learns
// the channel name after the cell has been built.
- (BOOL)blocksChannel:(nullable NSString *)channelName;

// YES when this collection view shows the root feed of the Subscriptions tab
// (the tab the user last tapped in the bottom bar). Main thread only.
- (BOOL)isSubscriptionsFeedCollectionView:(nullable UIView *)collectionView;
- (void)setSelectedPivotIdentifier:(nullable NSString *)pivotIdentifier;

@end

// Called by FeedDataSourceAdapter for every video it learns about.
void LearningModeObserveFeedMetadata(UIView *_Nullable collectionView,
                                     FeedMetadataRecord *_Nullable metadata);

// Asks for the PIN (or to create one) and calls completion with YES only when it
// was entered correctly.
void LearningModeRequestPIN(UIViewController *presenter, NSString *reason,
                            void (^completion)(BOOL granted));

// Asks for a new PIN twice and stores it. completion gets YES once it is saved.
void LearningModeCreatePIN(UIViewController *presenter, void (^completion)(BOOL created));

NS_ASSUME_NONNULL_END
