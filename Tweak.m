// DynamicIsland - a free Dynamic Island style tweak for notched iPhones
// Target: iPhone 12, iOS 15.4.1, Dopamine (rootless), injects into SpringBoard
// Pure Objective-C (no Logos) so it builds with a plain Theos setup.

#import <UIKit/UIKit.h>
#import <dlfcn.h>

// ---------- Tunables ----------
static const CGFloat kCompactWidth   = 236.0;
static const CGFloat kCompactHeight  = 32.0;
static const CGFloat kExpandedWidth  = 320.0;
static const CGFloat kExpandedHeight = 82.0;
static const CGFloat kTopInset       = 3.0;
static const NSTimeInterval kAutoCollapseDelay = 5.0;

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
@property (nonatomic, assign) BOOL expanded;
@property (nonatomic, assign) BOOL isPlaying;
@property (nonatomic, strong) NSTimer *pollTimer;
@property (nonatomic, strong) NSTimer *collapseTimer;
@end

@implementation DIController

+ (instancetype)shared {
    static DIController *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[DIController alloc] init]; });
    return instance;
}

- (void)start {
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
    self.batteryLabel.alpha = 0.0;
    [self.pill addSubview:self.batteryLabel];

    self.playPauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.playPauseButton setTitle:@"▶︎" forState:UIControlStateNormal];
    [self.playPauseButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.playPauseButton.titleLabel.font = [UIFont systemFontOfSize:20];
    [self.playPauseButton addTarget:self action:@selector(playPauseTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.pill addSubview:self.playPauseButton];

    self.prevButton = [self makeControlButtonWithTitle:@"⏮" action:@selector(prevTapped)];
    [self.pill addSubview:self.prevButton];
    self.nextButton = [self makeControlButtonWithTitle:@"⏭" action:@selector(nextTapped)];
    [self.pill addSubview:self.nextButton];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(pillTapped:)];
    [self.pill addGestureRecognizer:tap];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(batteryStateChanged)
                                                 name:UIDeviceBatteryStateDidChangeNotification
                                               object:nil];

    [self layoutSubviewsAnimated:NO];
    [self refresh];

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
        self.pill.layer.cornerRadius = self.expanded ? 28.0 : kCompactHeight / 2.0;

        CGFloat w = target.size.width;
        CGFloat h = target.size.height;
        if (self.expanded) {
            self.iconLabel.frame = CGRectMake(14, 10, 32, 32);
            self.titleClip.frame = CGRectMake(54, 10, w - 54 - 66, 20);
            self.subtitleLabel.frame = CGRectMake(54, 32, w - 54 - 66, 18);
            self.batteryLabel.frame = CGRectMake(w - 62, 10, 48, 20);
            self.prevButton.frame = CGRectMake(w / 2 - 84, 48, 48, 30);
            self.playPauseButton.frame = CGRectMake(w / 2 - 24, 48, 48, 30);
            self.nextButton.frame = CGRectMake(w / 2 + 36, 48, 48, 30);
            self.subtitleLabel.alpha = 1.0;
            self.playPauseButton.alpha = 1.0;
            self.prevButton.alpha = 1.0;
            self.nextButton.alpha = 1.0;
        } else {
            self.iconLabel.frame = CGRectMake(10, 0, 28, h);
            self.titleClip.frame = CGRectMake(42, 0, 72, h);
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
    if (expanded && !self.isPlaying) {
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
    [UIView animateWithDuration:distance / 30.0
                          delay:1.0
                        options:UIViewAnimationOptionRepeat | UIViewAnimationOptionAutoreverse | UIViewAnimationOptionCurveLinear | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
                         self.titleLabel.frame = CGRectMake(-distance, 0, textW, clipH);
                     }
                     completion:nil];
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
    if (state == UIDeviceBatteryStateCharging || state == UIDeviceBatteryStateFull) {
        self.expanded = YES; // pop open briefly, like the real Dynamic Island
    }
    [self refresh];
}

- (void)refresh {
    float level = [UIDevice currentDevice].batteryLevel;
    UIDeviceBatteryState state = [UIDevice currentDevice].batteryState;
    BOOL charging = (state == UIDeviceBatteryStateCharging || state == UIDeviceBatteryStateFull);
    if (level >= 0) {
        self.batteryLabel.text = [NSString stringWithFormat:@"%@%d%%", charging ? @"⚡" : @"", (int)lroundf(level * 100)];
    } else {
        self.batteryLabel.text = @"";
    }

    if (!MRGetNowPlayingInfo) {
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
    self.titleLabel.text = [formatter stringFromDate:[NSDate date]];
    self.subtitleLabel.text = @"灵动岛";
    [self updateMarquee];
}

@end

// ---------- Entry point ----------
__attribute__((constructor))
static void DynamicIslandInit(void) {
    // Wait for SpringBoard UI to exist before adding our window.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[DIController shared] start];
    });
}
