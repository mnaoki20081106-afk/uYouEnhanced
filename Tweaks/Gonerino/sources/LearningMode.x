// Learning mode hooks: which bottom tab is selected, and the playback guard.

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "LearningMode.h"
#import "Localization.h"

@interface YTIPivotBarItemRenderer : NSObject
@property (nonatomic, copy, readwrite) NSString *pivotIdentifier;
@end

@interface YTPivotBarItemView : UIView
@property (nonatomic, strong, readwrite) YTIPivotBarItemRenderer *renderer;
@property (nonatomic, strong, readwrite) UIButton *navigationButton;
- (void)learningModePivotTapped:(id)sender;
@end

@interface YTPlayerViewController : UIViewController
@property (nonatomic, readonly, assign) BOOL isPlayingAd;
@property (nonatomic, strong, readwrite) NSString *channelID;
- (id)activeVideo;
@end

#pragma mark - Selected tab

// YTPivotBarItemView.navigationButton is a YTQTMButton, which is a UIButton
// (YouTubeHeader), so a plain target-action pair reports the tapped tab.
static const void *LearningModePivotTargetKey = &LearningModePivotTargetKey;

%hook YTPivotBarItemView

- (void)layoutSubviews
{
    %orig;
    UIButton *button = self.navigationButton;
    if (![button isKindOfClass:[UIButton class]] ||
        objc_getAssociatedObject(button, LearningModePivotTargetKey))
        return;
    [button addTarget:self
                  action:@selector(learningModePivotTapped:)
        forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(button, LearningModePivotTargetKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

%new - (void)learningModePivotTapped:(id)sender
{
    NSString *pivotIdentifier = self.renderer.pivotIdentifier;
    if ([pivotIdentifier isKindOfClass:[NSString class]])
        [[LearningMode sharedInstance] setSelectedPivotIdentifier:pivotIdentifier];
}

%end

#pragma mark - Video details

// From uYouEnhanced's Sources/uYouPlus.xm (UYTSafeValueForKey,
// UYTShortsStringValue and the videoDetails paths of UYTShortsVideoDetails).
static id LearningModeSafeValueForKey(id object, NSString *key)
{
    if (!object || !key.length)
        return nil;
    @try
    {
        if ([object respondsToSelector:NSSelectorFromString(key)])
            return [object valueForKey:key];
    }
    @catch (NSException *e)
    {
    }
    return nil;
}

static NSString *LearningModeStringValue(id object, NSString *key)
{
    id value = LearningModeSafeValueForKey(object, key);
    if ([value isKindOfClass:[NSString class]] && [value length])
        return value;
    for (NSString *textKey in @[ @"simpleText", @"toString", @"text", @"string" ])
    {
        id text = LearningModeSafeValueForKey(value, textKey);
        if ([text isKindOfClass:[NSString class]] && [text length])
            return text;
    }
    return nil;
}

static id LearningModeVideoDetails(YTPlayerViewController *player)
{
    id controller = LearningModeSafeValueForKey(player, @"activeVideo");
    id playerItem = LearningModeSafeValueForKey(controller, @"playerItem");
    id details =
        LearningModeSafeValueForKey(LearningModeSafeValueForKey(playerItem, @"video"),
                                    @"videoDetails")
            ?: LearningModeSafeValueForKey(playerItem, @"videoDetails");
    if (details)
        return details;

    id single = LearningModeSafeValueForKey(controller, @"singleVideo")
                    ?: LearningModeSafeValueForKey(controller, @"videoData");
    details = LearningModeSafeValueForKey(LearningModeSafeValueForKey(single, @"video"),
                                          @"videoDetails");
    if (details)
        return details;

    id playback = LearningModeSafeValueForKey(single, @"playbackData");
    details = LearningModeSafeValueForKey(LearningModeSafeValueForKey(playback, @"video"),
                                          @"videoDetails");
    if (details)
        return details;
    id response = LearningModeSafeValueForKey(playback, @"playerResponse");
    return LearningModeSafeValueForKey(LearningModeSafeValueForKey(response, @"playerData"),
                                       @"videoDetails")
               ?: LearningModeSafeValueForKey(response, @"videoDetails");
}

#pragma mark - Blocking screen

static BOOL                          LearningModePlaybackBlocked = NO;
static __weak id                     LearningModeLastHAMPlayer   = nil;
static __weak UIViewController      *LearningModeBlockingScreen  = nil;

@interface LearningModeBlockedViewController : UIViewController
@property (nonatomic, copy) NSString *channel;
@end

@implementation LearningModeBlockedViewController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    UILabel *label      = [UILabel new];
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    label.font          = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
    NSString *message   = LocalizedString(@"This channel is not one of your subscriptions, so it "
                                            @"can't be watched in Learning Mode.");
    label.text = self.channel.length > 0 ? [NSString stringWithFormat:@"%@\n\n%@", self.channel,
                                                                      message]
                                         : message;

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:LocalizedString(@"Close") forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightMedium];
    [button addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack =
        [[UIStackView alloc] initWithArrangedSubviews:@[ label, button ]];
    stack.axis                                      = UILayoutConstraintAxisVertical;
    stack.spacing                                   = 24.0;
    stack.alignment                                 = UIStackViewAlignmentCenter;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.trailingAnchor],
    ]];
}

- (void)close
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

static UIViewController *LearningModeTopViewController(UIViewController *viewController)
{
    // Window lookup as in Gonerino's +[Util showToast:fromView:].
    UIWindow *window = viewController.view.window;
    if (!window)
    {
        for (UIWindow *candidate in [UIApplication sharedApplication].windows)
        {
            if (candidate.isKeyWindow)
            {
                window = candidate;
                break;
            }
        }
    }
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed)
        top = top.presentedViewController;
    return top;
}

static void LearningModeStopPlayback(YTPlayerViewController *player)
{
    // Neither selector is in YouTubeHeader, so each is only sent when the object
    // answers to it. The play hook below is what keeps the video from starting.
    SEL pause = NSSelectorFromString(@"pause");
    id  ham   = LearningModeLastHAMPlayer;
    if ([ham respondsToSelector:pause])
        ((void (*)(id, SEL)) objc_msgSend)(ham, pause);
    if ([player respondsToSelector:pause])
        ((void (*)(id, SEL)) objc_msgSend)(player, pause);
}

static void LearningModeShowBlockingScreen(YTPlayerViewController *player, NSString *channel)
{
    if (LearningModeBlockingScreen)
        return;
    UIViewController *presenter = LearningModeTopViewController(player);
    if (!presenter)
        return;
    LearningModeBlockedViewController *screen = [LearningModeBlockedViewController new];
    screen.channel                            = channel;
    screen.modalPresentationStyle             = UIModalPresentationFullScreen;
    LearningModeBlockingScreen                = screen;
    [presenter presentViewController:screen animated:YES completion:nil];
}

static void LearningModeHideBlockingScreen(void)
{
    UIViewController *screen = LearningModeBlockingScreen;
    if (screen.presentingViewController)
        [screen dismissViewControllerAnimated:YES completion:nil];
    LearningModeBlockingScreen = nil;
}

#pragma mark - Playback guard

// YES = allowed, NO = blocked, nil = not readable yet.
static NSNumber *LearningModePlaybackDecision(YTPlayerViewController *player, NSString **channelOut)
{
    // Ads are not judged: holding one back could keep the real video from
    // ever being reached. YTSingleVideoTypeVideo is 0 (YouTubeHeader).
    if ([player respondsToSelector:@selector(isPlayingAd)] && player.isPlayingAd)
        return @YES;
    id single = LearningModeSafeValueForKey(LearningModeSafeValueForKey(player, @"activeVideo"),
                                            @"singleVideo");
    SEL videoType = NSSelectorFromString(@"videoType");
    if ([single respondsToSelector:videoType] &&
        ((NSInteger (*)(id, SEL)) objc_msgSend)(single, videoType) != 0)
        return @YES;

    LearningMode *mode      = [LearningMode sharedInstance];
    id            details   = LearningModeVideoDetails(player);
    NSString     *channel   = LearningModeStringValue(details, @"author");
    NSString     *channelID = LearningModeStringValue(details, @"channelId");
    if (!channelID.length)
    {
        id value = LearningModeSafeValueForKey(player, @"channelID");
        if ([value isKindOfClass:[NSString class]] && [value length])
            channelID = value;
    }
    if (channelOut)
        *channelOut = channel;

    if (!mode.locked)
    {
        // Setup: remember the IDs of allowed channels, so a later video whose
        // author name is missing can still be recognised by its channel ID.
        [mode collectChannelID:channelID forChannel:channel];
        return @YES;
    }
    if (!mode.enforcing)
        return @YES;
    if ([mode isChannelIDAllowed:channelID] || [mode isChannelAllowed:channel])
        return @YES;
    if (channel.length > 0)
        return @NO;
    return nil;
}

static void LearningModeCheckPlayer(YTPlayerViewController *player, NSUInteger attempt)
{
    if (!player)
        return;
    NSString *channel  = nil;
    NSNumber *decision = LearningModePlaybackDecision(player, &channel);
    if (!decision)
    {
        // videoDetails can still be filling in right after activation.
        if (attempt < 3)
        {
            __weak YTPlayerViewController *weakPlayer = player;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(),
                           ^{ LearningModeCheckPlayer(weakPlayer, attempt + 1); });
        }
        return;
    }
    if (decision.boolValue)
    {
        LearningModePlaybackBlocked = NO;
        LearningModeHideBlockingScreen();
        return;
    }
    LearningModePlaybackBlocked = YES;
    LearningModeStopPlayback(player);
    LearningModeShowBlockingScreen(player, channel);
}

// The same activation callback uYouEnhanced uses in ForceOriginalAudioTrack.xm.
%hook YTPlayerViewController

- (void)playbackController:(id)arg1 didActivateVideo:(id)arg2 withPlaybackData:(id)arg3
{
    %orig;
    __weak YTPlayerViewController *weakPlayer = self;
    dispatch_async(dispatch_get_main_queue(), ^{ LearningModeCheckPlayer(weakPlayer, 0); });
}

%end

// uYouEnhanced already hooks -[HAMPlayerInternal play] (Sources/uYouPatches.xm);
// refusing it here keeps a blocked video from starting or being resumed.
%hook HAMPlayerInternal

- (void)play
{
    LearningModeLastHAMPlayer = self;
    if (LearningModePlaybackBlocked)
        return;
    %orig;
}

%end

%ctor
{
    %init;
}
