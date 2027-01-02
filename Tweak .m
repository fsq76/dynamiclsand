// DynamicIsland - a free Dynamic Island style tweak for notched iPhones
// Target: iPhone 12, iOS 15.4.1, Dopamine (rootless), injects into SpringBoard
// Pure Objective-C (no Logos) so it builds with a plain Theos setup.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

// ---------- Tunables ----------
static const CGFloat kCompactWidth   = 200.0;
static const CGFloat kCompactHeight  = 30.0;
static const CGFloat kExpandedWidth  = 272.0;
static const CGFloat kExpandedHeight = 72.0;
static const CGFloat kTopInset       = 3.0;
static const NSTimeInterval kAutoCollapseDelay = 10.0;


// ---------- Preferences (settings switches + per-app control) ----------
static NSString *const kPrefDomain = @"com.feng.dynamicisland";
static NSString *const kPrefNotify = @"com.feng.dynamicisland/prefsChanged";
static NSDictionary *gPrefs = nil;

static void ReloadPrefs(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefDomain);
    CFArrayRef keys = CFPreferencesCopyKeyList((__bridge CFStringRef)kPrefDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    NSDictionary *d = nil;
    if (keys) {
        d = (__bridge_transfer NSDictionary *)CFPreferencesCopyMultiple(keys, (__bridge CFStringRef)kPrefDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFRelease(keys);
    }
    if (!d) {
        NSArray *paths = @[
            [@"/var/jb/var/mobile/Library/Preferences/" stringByAppendingFormat:@"%@.plist", kPrefDomain],
            [@"/var/mobile/Library/Preferences/" stringByAppendingFormat:@"%@.plist", kPrefDomain],
        ];
        for (NSString *p in paths) { d = [NSDictionary dictionaryWithContentsOfFile:p]; if (d) break; }
    }
    gPrefs = d ?: @{};
}
static BOOL PrefBool(NSString *key) { // every switch defaults to ON
    id v = gPrefs[key];
    return v ? [v boolValue] : YES;
}
static NSString *FrontmostBundleID(void) {
    id sb = [UIApplication sharedApplication];
    SEL sel = NSSelectorFromString(@"_accessibilityFrontMostApplication");
    if (![sb respondsToSelector:sel]) return nil;
    id app = ((id (*)(id, SEL))[sb methodForSelector:sel])(sb, sel);
    SEL bidSel = NSSelectorFromString(@"bundleIdentifier");
    if (![app respondsToSelector:bidSel]) return nil;
    return ((id (*)(id, SEL))[app methodForSelector:bidSel])(app, bidSel);
}
static BOOL AppAllowed(NSString *bundleID) {
    if (!PrefBool(@"enabled")) return NO;
    if (!bundleID.length || [bundleID isEqualToString:@"com.apple.springboard"]) return YES;
    id disabled = gPrefs[@"disabledApps"];
    return !([disabled isKindOfClass:[NSArray class]] && [disabled containsObject:bundleID]);
}
static BOOL FrontmostAllowed(void) { return AppAllowed(FrontmostBundleID()); }

// ---------- MediaRemote (private, loaded at runtime) ----------
typedef void (*MRGetNowPlayingInfoFn)(dispatch_queue_t queue, void (^completion)(NSDictionary *info));
typedef BOOL (*MRSendCommandFn)(int command, id userInfo);
// MRMediaRemoteCommand: 0=Play 1=Pause 2=TogglePlayPause 4=NextTrack 5=PreviousTrack
static MRGetNowPlayingInfoFn MRGetNowPlayingInfo = NULL;
static MRSendCommandFn MRSendCommand = NULL;

static void LoadMediaRemote(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!handle) return;
        MRGetNowPlayingInfo = (MRGetNowPlayingInfoFn)dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
        MRSendCommand = (MRSendCommandFn)dlsym(handle, "MRMediaRemoteSendCommand");
    });
}

// ---------- Passthrough window: only the pill receives touches ----------
@interface DIWindow : UIWindow
@property (nonatomic, weak) UIView *pillView;
@end

@implementation DIWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.pillView && CGRectContainsPoint(self.pillView.frame, point)) {
        return [super hitTest:point withEvent:event];
    }
    return nil; // let everything else fall through to SpringBoard / apps
}
@end

// ---------- Controller ----------
@interface DIController : NSObject
@property (nonatomic, strong) DIWindow *window;
@property (nonatomic, strong) UIView *pill;
@property (nonatomic, strong) UILabel *iconLabel;
@property (nonatomic, strong) UIView *titleClip;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *batteryLabel;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *prevButton;
@property (nonatomic, strong) UIButton *nextButton;
@property (nonatomic, strong) NSString *marqueeKey;
@property (nonatomic, strong) CAGradientLayer *glowLayer;
@property (nonatomic, strong) CAShapeLayer *glowMask;
@property (nonatomic, strong) UIView *waveView;
@property (nonatomic, strong) NSMutableArray<UIView *> *waveBars;
@property (nonatomic, strong) NSTimer *waveTimer;
@property (nonatomic, assign) CGFloat wavePhase;
@property (nonatomic, strong) NSString *autoExpandedTitle;
@property (nonatomic, strong) NSDate *bannerUntil;
@property (nonatomic, assign) BOOL callActive;
@property (nonatomic, strong) id callObserver;
@property (nonatomic, assign) BOOL expanded;
@property (nonatomic, assign) BOOL isPlaying;
@property (nonatomic, strong) NSTimer *pollTimer;
@property (nonatomic, strong) NSTimer *collapseTimer;
- (void)updateVisibility;
- (void)refresh;
@end

@implementation DIController

+ (instancetype)shared {
    static DIController *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[DIController alloc] init]; });
    return instance;
}

static void PrefsChangedCallback(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef info) {
    ReloadPrefs();
    dispatch_async(dispatch_get_main_queue(), ^{
        [[DIController shared] updateVisibility];
        [[DIController shared] refresh];
    });
}

- (void)updateVisibility {
    if (!self.window) return;
    BOOL bannerActive = (self.bannerUntil && [self.bannerUntil timeIntervalSinceNow] > 0);
    BOOL shouldShow = FrontmostAllowed() &&
        (PrefBool(@"idleEnabled") || bannerActive ||
         (self.isPlaying && PrefBool(@"musicEnabled")) ||
         (self.callActive && PrefBool(@"callEnabled")));
    self.window.hidden = !shouldShow;
}

- (void)start {
    ReloadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        (CFNotificationCallback)PrefsChangedCallback, (__bridge CFStringRef)kPrefNotify, NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    LoadMediaRemote();
    [UIDevice currentDevice].batteryMonitoringEnabled = YES;

    CGRect screen = [UIScreen mainScreen].bounds;
    self.window = [[DIWindow alloc] initWithFrame:screen];
    self.window.windowLevel = UIWindowLevelStatusBar + 100.0;
    self.window.backgroundColor = [UIColor clearColor];
    self.window.hidden = NO;

    self.pill = [[UIView alloc] initWithFrame:[self compactFrame]];
    self.pill.backgroundColor = [UIColor blackColor];
    self.pill.layer.cornerRadius = kCompactHeight / 2.0;
    self.pill.layer.masksToBounds = YES;
    self.pill.clipsToBounds = YES;
    [self.window addSubview:self.pill];
    self.window.pillView = self.pill;

    // Rainbow flowing border (visible while playing)
    self.glowLayer = [CAGradientLayer layer];
    self.glowLayer.colors = @[(id)[UIColor systemPinkColor].CGColor,
                              (id)[UIColor systemOrangeColor].CGColor,
                              (id)[UIColor systemYellowColor].CGColor,
                              (id)[UIColor systemGreenColor].CGColor,
                              (id)[UIColor systemTealColor].CGColor,
                              (id)[UIColor systemBlueColor].CGColor,
                              (id)[UIColor systemPurpleColor].CGColor,
                              (id)[UIColor systemPinkColor].CGColor];
    self.glowLayer.type = kCAGradientLayerConic;
    self.glowLayer.startPoint = CGPointMake(0.5, 0.5);
    self.glowLayer.endPoint = CGPointMake(1, 0.5);
    self.glowLayer.opacity = 0;
    self.glowMask = [CAShapeLayer layer];
    self.glowMask.fillColor = [UIColor clearColor].CGColor;
    self.glowMask.strokeColor = [UIColor whiteColor].CGColor;
    self.glowMask.lineWidth = 3.0;
    self.glowLayer.mask = self.glowMask;
    [self.pill.layer addSublayer:self.glowLayer];
    CABasicAnimation *flow = [CABasicAnimation animationWithKeyPath:@"locations"];
    flow.fromValue = @[@0.0, @0.14, @0.28, @0.42, @0.56, @0.70, @0.84, @1.0];
    flow.toValue = @[@0.14, @0.28, @0.42, @0.56, @0.70, @0.84, @1.0, @1.14];
    flow.duration = 2.5;
    flow.repeatCount = HUGE_VALF;
    [self.glowLayer addAnimation:flow forKey:@"flow"];

    // Equalizer wave bars
    self.waveView = [[UIView alloc] init];
    self.waveView.userInteractionEnabled = NO;
    [self.pill addSubview:self.waveView];
    self.waveBars = [NSMutableArray array];
    NSArray<UIColor *> *barColors = @[[UIColor systemPinkColor], [UIColor systemOrangeColor],
                                      [UIColor systemGreenColor], [UIColor systemTealColor],
                                      [UIColor systemPurpleColor]];
    for (UIColor *color in barColors) {
        UIView *bar = [[UIView alloc] init];
        bar.backgroundColor = color;
        bar.layer.cornerRadius = 1.5;
        [self.waveView addSubview:bar];
        [self.waveBars addObject:bar];
    }
    self.waveTimer = [NSTimer scheduledTimerWithTimeInterval:0.12
                                                      target:self
                                                    selector:@selector(waveTick)
                                                    userInfo:nil
                                                     repeats:YES];

    self.iconLabel = [self makeLabelWithSize:15 weight:UIFontWeightSemibold];
    self.iconLabel.text = @"♪";
    self.iconLabel.textAlignment = NSTextAlignmentCenter;
    [self.pill addSubview:self.iconLabel];

    self.titleClip = [[UIView alloc] init];
    self.titleClip.clipsToBounds = YES;
    [self.pill addSubview:self.titleClip];
    self.titleLabel = [self makeLabelWithSize:14 weight:UIFontWeightSemibold];
    [self.titleClip addSubview:self.titleLabel];

    self.subtitleLabel = [self makeLabelWithSize:12 weight:UIFontWeightRegular];
    self.subtitleLabel.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    [self.pill addSubview:self.subtitleLabel];

    self.batteryLabel = [self makeLabelWithSize:12 weight:UIFontWeightSemibold];
    self.batteryLabel.textAlignment = NSTextAlignmentRight;
        self.batteryLabel.alpha = 0.0; // battery hidden
    [self.pill addSubview:self.batteryLabel];

    self.playPauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.playPauseButton setTitle:@"▶︎" forState:UIControlStateNormal];
    [self.playPauseButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.playPauseButton.titleLabel.font = [UIFont systemFontOfSize:20];
    [self.playPauseButton addTarget:self action:@selector(playPauseTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.pill addSubview:self.playPauseButton];

    self.prevButton = [self makeControlButtonWithTitle:@"|◀" action:@selector(prevTapped)];
    [self.pill addSubview:self.prevButton];
    self.nextButton = [self makeControlButtonWithTitle:@"▶|" action:@selector(nextTapped)];
    [self.pill addSubview:self.nextButton];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(pillTapped:)];
    [self.pill addGestureRecognizer:tap];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(batteryStateChanged)
                                                 name:UIDeviceBatteryStateDidChangeNotification
                                               object:nil];

    [self layoutSubviewsAnimated:NO];
    [self refresh];
    [self startCallObserver];

    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                      target:self
                                                    selector:@selector(refresh)
                                                    userInfo:nil
                                                     repeats:YES];
}

- (UILabel *)makeLabelWithSize:(CGFloat)size weight:(UIFontWeight)weight {
    UILabel *label = [[UILabel alloc] init];
    label.textColor = [UIColor whiteColor];
    label.font = [UIFont systemFontOfSize:size weight:weight];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    return label;
}

- (CGRect)compactFrame {
    CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
    return CGRectMake((screenWidth - kCompactWidth) / 2.0, kTopInset, kCompactWidth, kCompactHeight);
}

- (CGRect)expandedFrame {
    CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
    CGFloat width = MIN(kExpandedWidth, screenWidth - 24.0);
    return CGRectMake((screenWidth - width) / 2.0, kTopInset, width, kExpandedHeight);
}

- (void)layoutSubviewsAnimated:(BOOL)animated {
    CGRect target = self.expanded ? [self expandedFrame] : [self compactFrame];
    void (^changes)(void) = ^{
        self.pill.frame = target;
        self.pill.layer.cornerRadius = self.expanded ? 36.0 : kCompactHeight / 2.0;

        CGFloat w = target.size.width;
        CGFloat h = target.size.height;
        self.glowLayer.frame = CGRectMake(0, 0, w, h);
        CGFloat radius = self.expanded ? 36.0 : h / 2.0;
        self.glowMask.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(CGRectMake(0, 0, w, h), 1.5, 1.5)
                                                        cornerRadius:radius - 1.5].CGPath;
        self.waveView.frame = self.expanded ? CGRectMake(w - 54, 9, 42, 16)
                                            : CGRectMake(w - 54, (h - 16) / 2.0, 42, 16);
        if (self.expanded) {
            self.iconLabel.frame = CGRectMake(12, 8, 28, 28);
            self.titleClip.frame = CGRectMake(48, 27, w - 48 - 14, 20);
            self.titleClip.alpha = 1.0;
            self.subtitleLabel.frame = CGRectMake(48, 9, w - 48 - 58, 16);
            self.batteryLabel.frame = CGRectMake(w - 62, 10, 48, 20);
            self.prevButton.frame = CGRectMake(w / 2 - 84, 46, 44, 24);
            self.playPauseButton.frame = CGRectMake(w / 2 - 24, 46, 44, 24);
            self.nextButton.frame = CGRectMake(w / 2 + 36, 46, 44, 24);
            self.subtitleLabel.alpha = 1.0;
            self.playPauseButton.alpha = 1.0;
            self.prevButton.alpha = 1.0;
            self.nextButton.alpha = 1.0;
        } else {
            self.iconLabel.frame = CGRectMake(10, 0, 28, h);
            self.titleClip.frame = CGRectMake(42, 0, 72, h);
            self.titleClip.alpha = 0.0;
            self.subtitleLabel.frame = CGRectZero;
            self.batteryLabel.frame = CGRectMake(w - 64, 0, 54, h);
            self.playPauseButton.frame = CGRectZero;
            self.prevButton.frame = CGRectZero;
            self.nextButton.frame = CGRectZero;
            self.subtitleLabel.alpha = 0.0;
            self.playPauseButton.alpha = 0.0;
            self.prevButton.alpha = 0.0;
            self.nextButton.alpha = 0.0;
        }
    };
    if (animated) {
        [UIView animateWithDuration:0.45
                              delay:0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.4
                            options:UIViewAnimationOptionCurveEaseInOut
                         animations:changes
                         completion:nil];
    } else {
        changes();
    }
    self.marqueeKey = nil;
    [self updateMarquee];
}

- (void)setExpanded:(BOOL)expanded {
    if (_expanded == expanded) return;
    _expanded = expanded;
    [self layoutSubviewsAnimated:YES];
    [self.collapseTimer invalidate];
    if (expanded) {
        self.collapseTimer = [NSTimer scheduledTimerWithTimeInterval:kAutoCollapseDelay
                                                              target:self
                                                            selector:@selector(autoCollapse)
                                                            userInfo:nil
                                                             repeats:NO];
    }
}

- (void)autoCollapse { self.expanded = NO; }

- (UIButton *)makeControlButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:18];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)updateMarquee {
    NSString *text = self.titleLabel.text ?: @"";
    CGFloat clipW = self.titleClip.bounds.size.width;
    CGFloat clipH = self.titleClip.bounds.size.height;
    if (clipW <= 0 || clipH <= 0) return;
    CGFloat textW = ceil([text sizeWithAttributes:@{NSFontAttributeName: self.titleLabel.font}].width);
    NSString *key = [NSString stringWithFormat:@"%@|%.0f", text, clipW];
    if ([key isEqualToString:self.marqueeKey] && self.titleLabel.layer.animationKeys.count > 0) return;
    self.marqueeKey = key;
    [self.titleLabel.layer removeAllAnimations];
    if (textW <= clipW) {
        self.titleLabel.frame = CGRectMake(0, 0, clipW, clipH);
        return;
    }
    self.titleLabel.frame = CGRectMake(0, 0, textW, clipH);
    CGFloat distance = textW - clipW;
    [UIView animateWithDuration:distance / 18.0
                          delay:1.0
                        options:UIViewAnimationOptionRepeat | UIViewAnimationOptionAutoreverse | UIViewAnimationOptionCurveLinear | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
                         self.titleLabel.frame = CGRectMake(-distance, 0, textW, clipH);
                     }
                     completion:nil];
}

- (void)showBannerWithIcon:(NSString *)icon subtitle:(NSString *)subtitle title:(NSString *)title seconds:(NSTimeInterval)seconds {
    self.bannerUntil = [NSDate dateWithTimeIntervalSinceNow:seconds];
    self.iconLabel.text = icon;
    self.subtitleLabel.text = subtitle;
    self.titleLabel.text = title;
    self.marqueeKey = nil;
    self.expanded = YES;
    [self updateMarquee];
}

- (void)startCallObserver {
    Class cls = NSClassFromString(@"CXCallObserver");
    if (!cls) return;
    self.callObserver = [[cls alloc] init];
    ((void (*)(id, SEL, id, id))objc_msgSend)(self.callObserver, @selector(setDelegate:queue:), self, dispatch_get_main_queue());
}

- (void)callObserver:(id)observer callChanged:(id)call {
    BOOL ended = [[call valueForKey:@"hasEnded"] boolValue];
    BOOL outgoing = [[call valueForKey:@"isOutgoing"] boolValue];
    if (!ended) {
        self.callActive = YES;
        if (!PrefBool(@"callEnabled") || !FrontmostAllowed()) { [self updateVisibility]; return; }
        [self showBannerWithIcon:@"CALL" subtitle:outgoing ? @"Calling" : @"Incoming call" title:@"On call" seconds:3600];
    } else {
        self.callActive = NO;
        self.bannerUntil = nil;
        self.expanded = NO;
        [self refresh];
    }
}

- (void)waveTick {
    self.wavePhase += 0.55;
    CGFloat bw = 3.0, gap = 4.5;
    CGFloat totalW = self.waveBars.count * bw + (self.waveBars.count - 1) * gap;
    CGFloat x = (self.waveView.bounds.size.width - totalW) / 2.0;
    CGFloat maxH = self.waveView.bounds.size.height;
    for (NSInteger i = 0; i < (NSInteger)self.waveBars.count; i++) {
        CGFloat level = self.isPlaying ? (0.35 + 0.65 * fabs(sin(self.wavePhase + i * 0.9))) : 0.18;
        CGFloat bh = MAX(3.0, maxH * level);
        self.waveBars[i].frame = CGRectMake(x + i * (bw + gap), (maxH - bh) / 2.0, bw, bh);
    }
    self.waveView.alpha = self.isPlaying ? 1.0 : 0.35;
    self.glowLayer.opacity = (self.isPlaying || self.callActive) ? 1.0 : 0.0;
}

- (void)prevTapped {
    if (MRSendCommand) MRSendCommand(5, nil);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self refresh]; });
}

- (void)nextTapped {
    if (MRSendCommand) MRSendCommand(4, nil);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self refresh]; });
}

- (void)pillTapped:(UITapGestureRecognizer *)gesture {
    CGPoint point = [gesture locationInView:self.pill];
    // Taps on the play/pause area are handled by the button itself.
    if (self.expanded && (CGRectContainsPoint(self.playPauseButton.frame, point) ||
                          CGRectContainsPoint(self.prevButton.frame, point) ||
                          CGRectContainsPoint(self.nextButton.frame, point))) return;
    self.expanded = !self.expanded;
}

- (void)playPauseTapped {
    if (MRSendCommand) MRSendCommand(2, nil); // toggle play/pause
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self refresh]; });
}

- (void)batteryStateChanged {
    UIDeviceBatteryState state = [UIDevice currentDevice].batteryState;
    if (PrefBool(@"chargingEnabled") && FrontmostAllowed() &&
        (state == UIDeviceBatteryStateCharging || state == UIDeviceBatteryStateFull)) {
        self.expanded = YES; // pop open briefly, like the real Dynamic Island
    }
    [self refresh];
}

- (void)refresh {
    ReloadPrefs();
    [self updateVisibility];
    if (!FrontmostAllowed()) return;
    if (self.bannerUntil && [self.bannerUntil timeIntervalSinceNow] > 0) return;
    float level = [UIDevice currentDevice].batteryLevel;
    UIDeviceBatteryState state = [UIDevice currentDevice].batteryState;
    BOOL charging = (state == UIDeviceBatteryStateCharging || state == UIDeviceBatteryStateFull);
    if (level >= 0) {
        self.batteryLabel.text = [NSString stringWithFormat:@"%@%d%%", charging ? @"⚡" : @"", (int)lroundf(level * 100)];
    } else {
        self.batteryLabel.text = @"";
    }

    if (!PrefBool(@"musicEnabled") || !MRGetNowPlayingInfo) {
        [self showIdle];
        return;
    }
    MRGetNowPlayingInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
        NSString *artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
        NSNumber *rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
        self.isPlaying = (rate && rate.doubleValue > 0);

        if (title.length > 0) {
            self.iconLabel.text = self.isPlaying ? @"♪" : @"❚❚";
            self.titleLabel.text = title;
            self.subtitleLabel.text = artist.length > 0 ? artist : @"正在播放";
            [self.playPauseButton setTitle:(self.isPlaying ? @"❚❚" : @"▶︎") forState:UIControlStateNormal];
            if (self.isPlaying && ![title isEqualToString:self.autoExpandedTitle]) {
                self.autoExpandedTitle = title;
                self.expanded = YES; // auto-expand on new song, auto-shrink after 10s
            }
            [self updateMarquee];
        } else {
            [self showIdle];
        }
    });
}

- (void)showIdle {
    self.isPlaying = NO;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"HH:mm";
    self.iconLabel.text = @"◐";
    self.titleLabel.text = @"";
    self.subtitleLabel.text = @"灵动岛";
    [self updateMarquee];
    [self updateVisibility];
}

@end

// ---------- Notification hook (SpringBoard BulletinBoard) ----------
static void (*orig_publishBulletin)(id self, SEL _cmd, id bulletin, unsigned long long destinations);
static void hook_publishBulletin(id self, SEL _cmd, id bulletin, unsigned long long destinations) {
    orig_publishBulletin(self, _cmd, bulletin, destinations);
    NSString *title = nil, *message = nil, *sectionID = nil;
    @try {
        title = [bulletin valueForKey:@"title"];
        message = [bulletin valueForKey:@"message"];
        sectionID = [bulletin valueForKey:@"sectionID"];
    } @catch (NSException *e) {}
    if (message.length == 0 && title.length == 0) return;
    if (!PrefBool(@"notificationEnabled")) return;
    if (!AppAllowed(sectionID) || !FrontmostAllowed()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[DIController shared] showBannerWithIcon:@"MSG"
                                         subtitle:title.length ? title : @"Notification"
                                            title:message.length ? message : title
                                          seconds:6.0];
    });
}

static void InstallBulletinHook(void) {
    Class cls = NSClassFromString(@"BBServer");
    if (!cls) return;
    typedef void (*MSHookFn)(Class, SEL, IMP, IMP *);
    MSHookFn hookFn = NULL;
    void *h = dlopen("/var/jb/usr/lib/libsubstrate.dylib", RTLD_NOW);
    if (!h) h = dlopen("/usr/lib/libsubstrate.dylib", RTLD_NOW);
    if (h) hookFn = (MSHookFn)dlsym(h, "MSHookMessageEx");
    if (!hookFn) return;
    hookFn(cls, NSSelectorFromString(@"publishBulletin:destinations:"),
           (IMP)hook_publishBulletin, (IMP *)&orig_publishBulletin);
}

// ---------- Entry point ----------
__attribute__((constructor))
static void DynamicIslandInit(void) {
    // Wait for SpringBoard UI to exist before adding our window.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[DIController shared] start];
        InstallBulletinHook();
    });
}
