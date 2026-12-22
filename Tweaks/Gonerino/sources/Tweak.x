// Only subscribed channels can be watched. There is no switch and no settings
// page. Every hooked method and field was checked against YouTube 21.49.5.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import <YouTubeHeader/YTIBrowseEndpoint.h>
#import <YouTubeHeader/YTICommand.h>
#import <YouTubeHeader/YTIElementRenderer.h>
#import <YouTubeHeader/YTIHorizontalListRenderer.h>
#import <YouTubeHeader/YTIHorizontalListSupportedRenderers.h>
#import <YouTubeHeader/YTIItemSectionRenderer.h>
#import <YouTubeHeader/YTIItemSectionSupportedRenderers.h>
#import <YouTubeHeader/YTIShelfRenderer.h>
#import <YouTubeHeader/YTIShelfSupportedRenderers.h>
#import <YouTubeHeader/YTIVideoDetails.h>
#import <YouTubeHeader/YTInnerTubeCollectionViewController.h>
#import <YouTubeHeader/YTLocalPlaybackController.h>
#import <YouTubeHeader/YTPlaybackData.h>
#import <YouTubeHeader/YTPlayerResponse.h>
#import <YouTubeHeader/YTPlayerViewController.h>

#import "ChannelManager.h"
#import "ProtoScan.h"

// In the 21.49.5 binary but missing from YouTubeHeader.
@interface YTIVideoDetails (Gonerino)
@property (nonatomic, copy) NSString *channelId;
@property (nonatomic, copy) NSString *author;
@end

@interface YTPlayerViewController (Gonerino)
- (YTPlayerResponse *)contentPlayerResponse;
- (void)play;
- (void)pause;
@end

@interface YTLocalPlaybackController (Gonerino)
- (YTPlaybackData *)contentPlaybackData;
@end

@interface YTBrowseResponseViewController : UIViewController
- (YTICommand *)navigationEndpoint;
@end

@interface YTSubscriptionStateEntityModel : NSObject
@property (nonatomic, readonly) BOOL      hasSubscribed;
@property (nonatomic, readonly) BOOL      subscribed;
@property (nonatomic, readonly) NSString *entityKey;
@end

@interface YTIdentityControllerImpl : NSObject
- (BOOL)isSignedIn;
@end

@interface YTSignOutCommandHandlerImpl : NSObject
@end

#pragma mark - Messages

static NSString *Text(NSString *japanese, NSString *english)
{
    return [NSLocale.preferredLanguages.firstObject hasPrefix:@"ja"] ? japanese : english;
}

static void ShowMessage(NSString *message)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        // Window lookup as in Gonerino's +[Util showToast:fromView:].
        UIWindow *window = nil;
        for (UIWindow *candidate in UIApplication.sharedApplication.windows)
        {
            if (candidate.isKeyWindow)
                window = candidate;
        }
        UIViewController *top = window.rootViewController;
        while (top.presentedViewController && !top.presentedViewController.isBeingDismissed)
            top = top.presentedViewController;
        if (!top || [top isKindOfClass:[UIAlertController class]])
            return;
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:nil
                                                message:message
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
    });
}

#pragma mark - Which page a feed belongs to

static NSString *BrowseIDOfEndpoint(id command)
{
    if (![command isKindOfClass:%c(YTICommand)])
        return nil;
    NSString *browseID = ((YTICommand *) command).browseEndpoint.browseId;
    return browseID.length > 0 ? browseID : nil;
}

// Set while a browse page builds its feed, which happens before the feed has
// a parent view controller to ask.
static NSString *LoadingBrowseID = nil;
static char      BrowseIDKey;

static NSString *BrowseIDOfFeed(UIViewController *feed)
{
    NSString *browseID = LoadingBrowseID ?: objc_getAssociatedObject(feed, &BrowseIDKey);
    for (UIViewController *parent = feed.parentViewController; !browseID && parent;
         parent                   = parent.parentViewController)
    {
        if ([parent isKindOfClass:%c(YTBrowseResponseViewController)])
            browseID =
                BrowseIDOfEndpoint([(YTBrowseResponseViewController *) parent navigationEndpoint]);
    }
    if (browseID)
        objc_setAssociatedObject(feed, &BrowseIDKey, browseID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return browseID;
}

%hook YTBrowseResponseViewController

- (void)loadWithModel:(id)model
{
    NSString *outer = LoadingBrowseID;
    LoadingBrowseID = BrowseIDOfEndpoint([self navigationEndpoint]);
    %orig;
    LoadingBrowseID = outer;
}

%end

#pragma mark - Feeds

typedef BOOL (^RemoveElement)(YTIElementRenderer *element);

static BOOL RemoveFromItems(NSMutableArray *items, RemoveElement shouldRemove)
{
    NSIndexSet *indexes =
        [items indexesOfObjectsPassingTest:^BOOL(id item, NSUInteger index, BOOL *stop) {
            return shouldRemove([item elementRenderer]);
        }];
    [items removeObjectsAtIndexes:indexes];
    return indexes.count > 0 && items.count == 0;
}

// The section walk of uYouEnhanced's filteredArray (Sources/AdBlocking.xm),
// which comes from YouTube-X.
static NSMutableArray *FilteredSections(NSArray *sections, RemoveElement shouldRemove)
{
    NSMutableArray *result  = [sections mutableCopy];
    NSIndexSet     *indexes = [result
        indexesOfObjectsPassingTest:^BOOL(id section, NSUInteger index, BOOL *stop) {
            if ([section isKindOfClass:%c(YTIShelfRenderer)])
                return RemoveFromItems(
                    ((YTIShelfRenderer *) section).content.horizontalListRenderer.itemsArray,
                    shouldRemove);
            if ([section isKindOfClass:%c(YTIItemSectionRenderer)])
                return RemoveFromItems(((YTIItemSectionRenderer *) section).contentsArray,
                                       shouldRemove);
            return NO;
        }];
    [result removeObjectsAtIndexes:indexes];
    return result;
}

static BOOL IsWatchPage(id feed)
{
    return [feed isKindOfClass:%c(YTWatchNextResultsViewController)] ||
           [feed isKindOfClass:%c(YTWatchFeedEngagementPanelViewController)];
}

static NSArray *SectionsForFeed(UIViewController *feed, NSArray *sections)
{
    if (![sections isKindOfClass:[NSArray class]] || sections.count == 0)
        return sections;
    ChannelManager *channels = [ChannelManager sharedInstance];
    NSString       *browseID = BrowseIDOfFeed(feed);

    // The Subscriptions feed and the list of all subscriptions are where the
    // subscribed channels are read from. Nothing is removed there.
    if ([browseID isEqualToString:@"FEsubscriptions"] || [browseID isEqualToString:@"FEchannels"])
    {
        NSMutableSet *names      = [NSMutableSet set];
        NSMutableSet *channelIDs = [NSMutableSet set];
        FilteredSections(sections, ^BOOL(YTIElementRenderer *element) {
            if (element.hasCompatibilityOptions && element.compatibilityOptions.hasAdLoggingData)
                return NO;
            ProtoScan *scan = [ProtoScan scanData:element.elementData];
            [names unionSet:scan.ownerNames];
            [channelIDs unionSet:scan.channelIDs];
            return NO;
        });
        [channels addSubscribedNames:names channelIDs:channelIDs];
        return sections;
    }

    // A channel's own page is left alone unless the channel is known not to be
    // subscribed. Playback is checked either way.
    if (IsChannelID(browseID) &&
        [channels stateOfChannelID:browseID] != ChannelStateNotSubscribed)
        return sections;

    BOOL watchPage = IsWatchPage(feed);
    return FilteredSections(sections, ^BOOL(YTIElementRenderer *element) {
        ProtoScan *scan = [ProtoScan scanData:element.elementData];
        for (NSString *name in scan.ownerNames)
        {
            if (![channels isNameSubscribed:name])
                return YES;
        }
        // Shorts carry no channel name. Below a playing video a Short can also
        // be a link inside the description, so it is left there.
        return scan.hasShort && scan.ownerNames.count == 0 && !watchPage;
    });
}

%hook YTInnerTubeCollectionViewController

- (void)displaySectionsWithReloadingSectionControllerByRenderer:(id)renderer
{
    NSMutableArray *sections = [self valueForKey:@"_sectionRenderers"];
    NSArray        *filtered = SectionsForFeed((UIViewController *) self, sections);
    if (filtered != sections)
        [self setValue:filtered forKey:@"_sectionRenderers"];
    %orig;
}

- (void)addSectionsFromArray:(NSArray *)array
{
    %orig(SectionsForFeed((UIViewController *) self, array));
}

%end

#pragma mark - Playback

static BOOL IsBlocked(YTPlayerResponse *response)
{
    YTIVideoDetails *details = response.playerData.videoDetails;
    if (!details)
        return NO; // nothing is loaded yet
    return ![[ChannelManager sharedInstance] canWatchChannelID:details.channelId
                                                          name:details.author];
}

static const NSInteger kCoverTag = 0x476F6E65;

static NSHashTable<YTPlayerViewController *> *Players(void)
{
    static NSHashTable    *players;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ players = [NSHashTable weakObjectsHashTable]; });
    return players;
}

static void CheckPlayer(YTPlayerViewController *player)
{
    UIView *playerView = (UIView *) player.playerView;
    UIView *cover      = [playerView viewWithTag:kCoverTag];
    if (IsBlocked([player contentPlayerResponse]))
    {
        [player pause];
        if (cover || !playerView)
        {
            [playerView bringSubviewToFront:cover];
            return;
        }
        UILabel *label               = [[UILabel alloc] initWithFrame:playerView.bounds];
        label.tag                    = kCoverTag;
        label.autoresizingMask       = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.backgroundColor        = UIColor.blackColor;
        label.textColor              = UIColor.whiteColor;
        label.textAlignment          = NSTextAlignmentCenter;
        label.numberOfLines          = 0;
        label.font                   = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        label.userInteractionEnabled = NO; // the close button below keeps working
        label.text = Text(@"登録していないチャンネルの動画は見られません",
                          @"Only subscribed channels can be watched");
        [playerView addSubview:label];
        return;
    }
    if (cover)
    {
        [cover removeFromSuperview];
        [player play];
    }
}

%hook YTPlayerViewController

- (void)playbackController:(id)controller didActivateVideo:(id)video withPlaybackData:(id)data
{
    %orig;
    [Players() addObject:self];
    CheckPlayer(self);
}

// Runs for as long as a video plays, however it was started.
- (void)potentiallyMutatedSingleVideo:(id)video currentVideoTimeDidChange:(id)time
{
    %orig;
    if (IsBlocked([self contentPlayerResponse]))
        CheckPlayer(self);
}

%end

// YouTube asks this before play and replay, from the lock screen and picture in
// picture too, and pauses instead when the answer is YES.
%hook YTLocalPlaybackController

- (BOOL)shouldIgnorePlayRequestForHeldIneligibleVideo
{
    return IsBlocked([self contentPlaybackData].playerResponse) || %orig;
}

%end

#pragma mark - Subscription state

static NSString *ChannelIDOfEntityKey(NSString *key)
{
    NSString *base64 = key.stringByRemovingPercentEncoding ?: key;
    base64           = [base64 stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    base64           = [base64 stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (base64.length % 4)
        base64 = [base64 stringByAppendingString:@"="];
    NSData            *data = [[NSData alloc] initWithBase64EncodedString:base64 options:0];
    NSSet<NSString *> *channelIDs = data ? ChannelIDsInData(data) : nil;
    return channelIDs.count == 1 ? channelIDs.anyObject : nil;
}

// The state behind every subscribe button. All of the class's initializers end here.
%hook YTSubscriptionStateEntityModel

- (id)initWithEntityStore:(id)store
                entityKey:(NSString *)key
                 protoBuf:(id)protoBuf
             protoBufData:(NSData *)data
           entityMetadata:(id)metadata
{
    YTSubscriptionStateEntityModel *model = %orig;
    if (model && (protoBuf || data) && model.hasSubscribed)
        [[ChannelManager sharedInstance] setSubscribed:model.subscribed
                                             channelID:ChannelIDOfEntityKey(key)];
    return model;
}

%end

#pragma mark - No new subscriptions

static void RefuseSubscribing(NSSet<NSString *> *channelIDs)
{
    [[ChannelManager sharedInstance] refuseChannelIDs:channelIDs];
    ShowMessage(Text(@"新しくチャンネル登録することはできません", @"Subscribing is turned off"));
}

%hook YTSubscribeEndpointCommandHandlerImpl

- (void)executeWithCommand:(GPBMessage *)command
                     entry:(id)entry
                  fromView:(id)view
                    sender:(id)sender
           completionBlock:(id)completion
{
    RefuseSubscribing(ChannelIDsInData([command data]));
}

%end

%hook YTSubscriptionServiceImpl

- (void)makeSubscribeRequestWithChannelID:(NSString *)channelID
                      clickTrackingParams:(id)tracking
                                   params:(id)params
                        clientScreenNonce:(id)nonce
                            responseBlock:(id)response
                               errorBlock:(id)error
{
    RefuseSubscribing(channelID ? [NSSet setWithObject:channelID] : [NSSet set]);
}

- (void)makeSubscribeRequestWithChannelIDs:(id)channelIDs
                                  siloName:(id)siloName
                       clickTrackingParams:(id)tracking
                             responseBlock:(id)response
                                errorBlock:(id)error
{
    RefuseSubscribing([channelIDs isKindOfClass:[NSArray class]] ? [NSSet setWithArray:channelIDs]
                                                                 : [NSSet set]);
}

%end

#pragma mark - One account

static __weak YTIdentityControllerImpl *IdentityController = nil;

static void RefuseAccountChange(void)
{
    ShowMessage(Text(@"アカウントの追加・切り替え・ログアウト・シークレットモードは使えません",
                     @"Adding, switching or signing out of accounts and Incognito are turned off"));
}

%hook YTIdentityControllerImpl

- (BOOL)isSignedIn
{
    IdentityController = self;
    return %orig;
}

- (void)requestSwitchAccountsWithSuccessBlock:(id)success
                                   errorBlock:(id)error
                                  cancelBlock:(id)cancel
{
    if ([self isSignedIn])
        RefuseAccountChange();
    else
        %orig;
}

- (void)launchAddAccountWithHintEmail:(id)email successBlock:(id)success
{
    if ([self isSignedIn])
        RefuseAccountChange();
    else
        %orig;
}

- (void)goIncognitoWithVisitorData:(id)visitorData successBlock:(id)success
{
    RefuseAccountChange();
}

%end

%hook YTSignOutCommandHandlerImpl

- (void)executeWithCommand:(id)command
                     entry:(id)entry
                  fromView:(id)view
                    sender:(id)sender
           completionBlock:(id)completion
{
    RefuseAccountChange();
}

%end

%hook YTManageAccountsOnDeviceControllerImpl

- (void)startManageAccountsWithPresentingViewController:(id)controller completionBlock:(id)completion
{
    if ([IdentityController isSignedIn])
        RefuseAccountChange();
    else
        %orig;
}

%end

%ctor
{
    %init;
    [[NSNotificationCenter defaultCenter]
        addObserverForName:ChannelStateDidChangeNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    for (YTPlayerViewController *player in Players().allObjects)
                        CheckPlayer(player);
                }];
}
