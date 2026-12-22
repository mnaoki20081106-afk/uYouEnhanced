#import "ChannelManager.h"

NSString *const ChannelStateDidChangeNotification = @"GonerinoChannelStateDidChange";

static NSString *const kNamesKey = @"GonerinoSubscribedNames";
static NSString *const kIDsKey   = @"GonerinoSubscribedIDs";

// From Gonerino. A name without any letter or digit is compared as it is.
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
    return key.length > 0 ? key.copy : normalized;
}

@interface ChannelManager ()
@property (nonatomic, strong) NSMutableSet<NSString *> *names; // lookup keys
@property (nonatomic, strong) NSMutableSet<NSString *> *channelIDs;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *states; // this launch
@property (nonatomic, strong) NSMutableSet<NSString *> *refused;                   // this launch
@end

@implementation ChannelManager

+ (instancetype)sharedInstance
{
    static ChannelManager *instance = nil;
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
        _names = [NSMutableSet setWithArray:[defaults stringArrayForKey:kNamesKey] ?: @[]];
        _channelIDs = [NSMutableSet setWithArray:[defaults stringArrayForKey:kIDsKey] ?: @[]];
        _states     = [NSMutableDictionary dictionary];
        _refused    = [NSMutableSet set];
    }
    return self;
}

- (void)saveAndNotify
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:self.names.allObjects forKey:kNamesKey];
    [defaults setObject:self.channelIDs.allObjects forKey:kIDsKey];
    [self notify];
}

- (void)notify
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:ChannelStateDidChangeNotification
                                                            object:nil];
    });
}

- (void)addSubscribedNames:(NSSet<NSString *> *)names channelIDs:(NSSet<NSString *> *)channelIDs
{
    @synchronized(self)
    {
        NSUInteger before = self.names.count + self.channelIDs.count;
        for (NSString *name in names)
        {
            NSString *key = ChannelLookupKey(name);
            if (key.length > 0)
                [self.names addObject:key];
        }
        for (NSString *channelID in channelIDs)
        {
            if ([self stateOfChannelID:channelID] != ChannelStateNotSubscribed)
                [self.channelIDs addObject:channelID];
        }
        if (self.names.count + self.channelIDs.count != before)
            [self saveAndNotify];
    }
}

- (void)setSubscribed:(BOOL)subscribed channelID:(NSString *)channelID
{
    if (channelID.length == 0)
        return;
    @synchronized(self)
    {
        if (subscribed && [self.refused containsObject:channelID])
            return;
        NSNumber *state = self.states[channelID];
        if (state && state.boolValue == subscribed)
            return;
        self.states[channelID] = @(subscribed);
        if (subscribed == [self.channelIDs containsObject:channelID])
        {
            [self notify];
            return;
        }
        if (subscribed)
            [self.channelIDs addObject:channelID];
        else
            [self.channelIDs removeObject:channelID];
        [self saveAndNotify];
    }
}

- (void)refuseChannelIDs:(NSSet<NSString *> *)channelIDs
{
    @synchronized(self)
    {
        for (NSString *channelID in channelIDs)
        {
            [self.refused addObject:channelID];
            self.states[channelID] = @NO;
            [self.channelIDs removeObject:channelID];
        }
        [self saveAndNotify];
    }
}

- (ChannelState)stateOfChannelID:(NSString *)channelID
{
    if (channelID.length == 0)
        return ChannelStateUnknown;
    @synchronized(self)
    {
        NSNumber *state = self.states[channelID];
        if (state)
            return state.boolValue ? ChannelStateSubscribed : ChannelStateNotSubscribed;
        return [self.channelIDs containsObject:channelID] ? ChannelStateSubscribed
                                                          : ChannelStateUnknown;
    }
}

- (BOOL)isNameSubscribed:(NSString *)name
{
    NSString *key = name.length > 0 ? ChannelLookupKey(name) : nil;
    if (key.length == 0)
        return NO;
    @synchronized(self) { return [self.names containsObject:key]; }
}

- (BOOL)canWatchChannelID:(NSString *)channelID name:(NSString *)name
{
    ChannelState state = [self stateOfChannelID:channelID];
    if (state == ChannelStateUnknown)
        return [self isNameSubscribed:name];

    // The ID is exact, so it also corrects the list of names the feeds use.
    BOOL      subscribed = state == ChannelStateSubscribed;
    NSString *key        = name.length > 0 ? ChannelLookupKey(name) : nil;
    @synchronized(self)
    {
        if (key.length > 0 && [self.names containsObject:key] != subscribed)
        {
            if (subscribed)
                [self.names addObject:key];
            else
                [self.names removeObject:key];
            [self saveAndNotify];
        }
    }
    return subscribed;
}

@end
