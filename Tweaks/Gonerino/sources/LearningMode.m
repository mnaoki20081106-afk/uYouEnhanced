#import "LearningMode.h"

#import <CommonCrypto/CommonDigest.h>
#import <objc/message.h>

#import "Localization.h"
#import "Util.h"

static NSString *const LearningModeLockedKey          = @"LearningModeLocked";
static NSString *const LearningModeAllowedChannelsKey = @"LearningModeAllowedChannels";
static NSString *const LearningModeChannelIDsKey      = @"LearningModeAllowedChannelIDs";
static NSString *const LearningModePINHashKey         = @"LearningModePINHash";

// Same normalisation as Gonerino's ChannelManager, so a channel is "the same"
// here exactly when Gonerino would consider it the same for blocking.
static NSString *ChannelLookupKey(NSString *channel)
{
    NSString        *normalized        = [channel.lowercaseString
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableString *key               = [NSMutableString stringWithCapacity:normalized.length];
    NSCharacterSet  *allowedCharacters = [NSCharacterSet alphanumericCharacterSet];
    for (NSUInteger index = 0; index < normalized.length; index++)
    {
        unichar character = [normalized characterAtIndex:index];
        if ([allowedCharacters characterIsMember:character])
            [key appendFormat:@"%C", character];
    }
    return key.copy;
}

static NSString *TrimmedString(id value)
{
    if (![value isKindOfClass:[NSString class]])
        return nil;
    NSString *trimmed =
        [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}

static NSString *PINHash(NSString *pin)
{
    NSData       *data = [pin dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG) data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger index = 0; index < CC_SHA256_DIGEST_LENGTH; index++)
        [hex appendFormat:@"%02x", digest[index]];
    return hex.copy;
}

@interface LearningMode ()
// Display name -> lookup key, and the set of lookup keys for fast checks.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *channels;
@property (copy) NSSet<NSString *>                                       *channelLookup;
// Channel ID -> lookup key of the channel it was seen with.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *channelIDs;
@property (nonatomic, readwrite, getter=isLocked) BOOL                    locked;
// Atomic: read by the feed adapters off the main thread.
@property (copy, nullable) NSString                                       *selectedPivotIdentifier;
@end

@implementation LearningMode

+ (instancetype)sharedInstance
{
    static LearningMode   *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [[self alloc] init]; });
    return instance;
}

- (instancetype)init
{
    self = [super init];
    if (self)
    {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        _channels                = [NSMutableDictionary dictionary];
        _channelIDs              = [NSMutableDictionary dictionary];
        for (id value in [defaults arrayForKey:LearningModeAllowedChannelsKey])
        {
            NSString *channel = TrimmedString(value);
            NSString *key     = channel ? ChannelLookupKey(channel) : nil;
            if (key.length > 0)
                _channels[channel] = key;
        }
        NSDictionary *storedIDs = [defaults dictionaryForKey:LearningModeChannelIDsKey];
        for (id channelID in storedIDs)
        {
            NSString *key = storedIDs[channelID];
            if ([channelID isKindOfClass:[NSString class]] && [key isKindOfClass:[NSString class]])
                _channelIDs[channelID] = key;
        }
        _channelLookup = [NSSet setWithArray:_channels.allValues];
        _locked        = [defaults boolForKey:LearningModeLockedKey];
    }
    return self;
}

#pragma mark - State

- (BOOL)isEnforcing
{
    return self.locked && self.channelLookup.count > 0;
}

- (NSArray<NSString *> *)allowedChannels
{
    @synchronized(self)
    {
        return [self.channels.allKeys
            sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    }
}

- (NSUInteger)allowedChannelIDCount
{
    @synchronized(self)
    {
        return self.channelIDs.count;
    }
}

- (BOOL)isChannelAllowed:(NSString *)channelName
{
    NSString *channel = TrimmedString(channelName);
    if (!channel)
        return NO;
    return [self.channelLookup containsObject:ChannelLookupKey(channel)];
}

- (BOOL)isChannelIDAllowed:(NSString *)channelID
{
    NSString *identifier = TrimmedString(channelID);
    if (!identifier)
        return NO;
    NSString *key;
    @synchronized(self)
    {
        key = self.channelIDs[identifier];
    }
    // The ID only counts while the channel it was learned with is still allowed.
    return key.length > 0 && [self.channelLookup containsObject:key];
}

- (BOOL)blocksChannel:(NSString *)channelName
{
    if (!self.enforcing)
        return NO;
    NSString *channel = TrimmedString(channelName);
    if (!channel)
        return NO;
    return ![self isChannelAllowed:channel];
}

#pragma mark - Collecting

- (void)collectAllowedChannel:(NSString *)channelName
{
    if (self.locked)
        return;
    NSString *channel = TrimmedString(channelName);
    NSString *key     = channel ? ChannelLookupKey(channel) : nil;
    if (key.length == 0)
        return;
    BOOL added = NO;
    @synchronized(self)
    {
        if (![self.channelLookup containsObject:key])
        {
            self.channels[channel] = key;
            self.channelLookup     = [NSSet setWithArray:self.channels.allValues];
            added                  = YES;
        }
    }
    if (added)
        [self save];
}

- (void)collectChannelID:(NSString *)channelID forChannel:(NSString *)channelName
{
    if (self.locked)
        return;
    NSString *identifier = TrimmedString(channelID);
    NSString *channel    = TrimmedString(channelName);
    if (!identifier || !channel || ![self isChannelAllowed:channel])
        return;
    NSString *key   = ChannelLookupKey(channel);
    BOOL      added = NO;
    @synchronized(self)
    {
        if (![self.channelIDs[identifier] isEqualToString:key])
        {
            self.channelIDs[identifier] = key;
            added                       = YES;
        }
    }
    if (added)
        [self save];
}

- (void)removeAllowedChannel:(NSString *)channelName
{
    NSString *channel = TrimmedString(channelName);
    if (!channel)
        return;
    NSString *key = ChannelLookupKey(channel);
    @synchronized(self)
    {
        for (NSString *name in self.channels.allKeys)
        {
            if ([self.channels[name] isEqualToString:key])
                [self.channels removeObjectForKey:name];
        }
        for (NSString *identifier in self.channelIDs.allKeys)
        {
            if ([self.channelIDs[identifier] isEqualToString:key])
                [self.channelIDs removeObjectForKey:identifier];
        }
        self.channelLookup = [NSSet setWithArray:self.channels.allValues];
    }
    [self save];
}

- (void)removeAllAllowedChannels
{
    @synchronized(self)
    {
        [self.channels removeAllObjects];
        [self.channelIDs removeAllObjects];
        self.channelLookup = [NSSet set];
    }
    [self save];
}

- (void)save
{
    NSArray      *channels;
    NSDictionary *channelIDs;
    @synchronized(self)
    {
        channels   = self.channels.allKeys;
        channelIDs = self.channelIDs.copy;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:channels forKey:LearningModeAllowedChannelsKey];
    [defaults setObject:channelIDs forKey:LearningModeChannelIDsKey];
    [defaults synchronize];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:FeedFilterStateDidChangeNotification
                          object:nil];
    });
}

#pragma mark - PIN and lock

- (BOOL)hasPIN
{
    return [[NSUserDefaults standardUserDefaults] stringForKey:LearningModePINHashKey].length > 0;
}

- (BOOL)verifyPIN:(NSString *)pin
{
    NSString *stored = [[NSUserDefaults standardUserDefaults] stringForKey:LearningModePINHashKey];
    if (stored.length == 0 || pin.length == 0)
        return NO;
    return [stored isEqualToString:PINHash(pin)];
}

- (void)setPIN:(NSString *)pin
{
    if (pin.length == 0)
        return;
    [[NSUserDefaults standardUserDefaults] setObject:PINHash(pin) forKey:LearningModePINHashKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)setLocked:(BOOL)locked
{
    _locked = locked;
    [[NSUserDefaults standardUserDefaults] setBool:locked forKey:LearningModeLockedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [Util refreshPreferenceSnapshot];
    [[NSNotificationCenter defaultCenter] postNotificationName:FeedFilterStateDidChangeNotification
                                                        object:nil];
}

#pragma mark - Subscriptions tab

static NSString *SubscriptionsBrowseID(void)
{
    // YTIBrowseRequest exposes the tab's browse ID; the literal is only the
    // fallback for builds where the class method is missing.
    Class requestClass = NSClassFromString(@"YTIBrowseRequest");
    SEL   selector     = NSSelectorFromString(@"browseIDForSubscriptionsTab");
    if (requestClass && [requestClass respondsToSelector:selector])
    {
        NSString *browseID = ((NSString * (*) (id, SEL)) objc_msgSend)(requestClass, selector);
        if ([browseID isKindOfClass:[NSString class]] && browseID.length > 0)
            return browseID;
    }
    return @"FEsubscriptions";
}

- (BOOL)isSubscriptionsFeedCollectionView:(UIView *)collectionView
{
    if (!collectionView || ![self.selectedPivotIdentifier isEqualToString:SubscriptionsBrowseID()])
        return NO;

    Class        browseClass = NSClassFromString(@"YTBrowseViewController");
    UIResponder *responder   = collectionView;
    while (responder)
    {
        if (browseClass && [responder isKindOfClass:browseClass])
        {
            // Only the tab's own first page: a channel page or a list opened
            // from it is pushed on top and must not add to the allowed list.
            UINavigationController *navigationController =
                ((UIViewController *) responder).navigationController;
            return navigationController && navigationController.viewControllers.count == 1;
        }
        responder = responder.nextResponder;
    }
    return NO;
}

@end

void LearningModeObserveFeedMetadata(UIView *collectionView, FeedMetadataRecord *metadata)
{
    LearningMode *mode    = [LearningMode sharedInstance];
    NSString     *channel = TrimmedString(metadata.channel);
    if (mode.locked || !channel || !collectionView || [mode isChannelAllowed:channel])
        return;
    // Cheap test first: this runs for every item of every feed.
    if (![mode.selectedPivotIdentifier isEqualToString:SubscriptionsBrowseID()])
        return;

    __weak UIView *weakCollectionView = collectionView;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([mode isSubscriptionsFeedCollectionView:weakCollectionView])
            [mode collectAllowedChannel:channel];
    });
}

#pragma mark - PIN prompt

static UIAlertController *PINAlert(NSString *title, NSString *message, NSUInteger fields)
{
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    for (NSUInteger index = 0; index < fields; index++)
    {
        [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
            textField.secureTextEntry = YES;
            textField.keyboardType    = UIKeyboardTypeNumberPad;
            textField.placeholder     = index == 0 ? LocalizedString(@"PIN")
                                                   : LocalizedString(@"Confirm PIN");
        }];
    }
    return alert;
}

void LearningModeCreatePIN(UIViewController *presenter, void (^completion)(BOOL created))
{
    if (!presenter || !completion)
        return;
    LearningMode *mode = [LearningMode sharedInstance];
    UIAlertController *alert = PINAlert(LocalizedString(@"Create a PIN"),
                                        LocalizedString(@"Only someone who knows this PIN can "
                                                        @"change Learning Mode."),
                                        2);
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:LocalizedString(@"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
                                                completion(NO);
                                            }]];
    [alert addAction:[UIAlertAction
                         actionWithTitle:LocalizedString(@"OK")
                                   style:UIAlertActionStyleDefault
                                 handler:^(__unused UIAlertAction *action) {
                                     NSString *pin     = weakAlert.textFields[0].text;
                                     NSString *confirm = weakAlert.textFields[1].text;
                                     if (pin.length < 4 || ![pin isEqualToString:confirm])
                                     {
                                         [Util showToast:LocalizedString(
                                                             @"PINs must match and have at "
                                                             @"least 4 digits")
                                                fromView:presenter.view];
                                         completion(NO);
                                         return;
                                     }
                                     [mode setPIN:pin];
                                     completion(YES);
                                 }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

void LearningModeRequestPIN(UIViewController *presenter, NSString *reason,
                            void (^completion)(BOOL granted))
{
    if (!presenter || !completion)
        return;
    LearningMode *mode = [LearningMode sharedInstance];

    if (![mode hasPIN])
    {
        LearningModeCreatePIN(presenter, completion);
        return;
    }

    UIAlertController        *alert     = PINAlert(LocalizedString(@"Enter PIN"), reason, 1);
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:LocalizedString(@"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
                                                completion(NO);
                                            }]];
    [alert addAction:[UIAlertAction
                         actionWithTitle:LocalizedString(@"OK")
                                   style:UIAlertActionStyleDefault
                                 handler:^(__unused UIAlertAction *action) {
                                     BOOL granted = [mode verifyPIN:weakAlert.textFields[0].text];
                                     if (!granted)
                                         [Util showToast:LocalizedString(@"Wrong PIN")
                                                fromView:presenter.view];
                                     completion(granted);
                                 }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}
