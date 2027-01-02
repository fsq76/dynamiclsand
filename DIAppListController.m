#import "DIAppListController.h"
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kDomain = @"com.feng.dynamicisland";
static NSString *const kNotify = @"com.feng.dynamicisland/prefsChanged";

@interface DIAppListController ()
@property (nonatomic, strong) NSArray *apps; // dicts: name, bundleID, icon
@property (nonatomic, strong) NSMutableSet *disabled;
@property (nonatomic, strong) UISearchController *search;
@property (nonatomic, strong) NSArray *filtered;
@end

@implementation DIAppListController

- (NSString *)prefsPath {
    return [@"/var/jb/var/mobile/Library/Preferences/" stringByAppendingFormat:@"%@.plist", kDomain];
}
- (void)loadDisabled {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[self prefsPath]]
        ?: [NSDictionary dictionaryWithContentsOfFile:
            [@"/var/mobile/Library/Preferences/" stringByAppendingFormat:@"%@.plist", kDomain]];
    id v = d[@"disabledApps"];
    self.disabled = [NSMutableSet setWithArray:[v isKindOfClass:[NSArray class]] ? v : @[]];
}
- (void)saveDisabled {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithContentsOfFile:[self prefsPath]] ?: [NSMutableDictionary dictionary];
    d[@"disabledApps"] = [self.disabled allObjects];
    [d writeToFile:[self prefsPath] atomically:YES];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)kNotify, NULL, NULL, YES);
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"应用开关";
    [self loadDisabled];
    self.apps = [self installedApps];
    self.filtered = self.apps;
    self.search = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.search.searchResultsUpdater = (id<UISearchResultsUpdating>)self;
    self.search.obscuresBackgroundDuringPresentation = NO;
    self.navigationItem.searchController = self.search;
    self.definesPresentationContext = YES;
}

- (NSArray *)installedApps {
    NSMutableArray *result = [NSMutableArray array];
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    id ws = ((id (*)(id, SEL))objc_msgSend)(wsClass, NSSelectorFromString(@"defaultWorkspace"));
    NSArray *proxies = ((id (*)(id, SEL))objc_msgSend)(ws, NSSelectorFromString(@"allApplications"));
    for (id proxy in proxies) {
      @try {
        NSString *bid = [proxy valueForKey:@"bundleIdentifier"];
        NSString *name = [proxy valueForKey:@"localizedName"] ?: bid;
        NSString *type = nil;
        @try { type = [proxy valueForKey:@"applicationType"]; } @catch (__unused NSException *e) {}
        if (!bid.length) continue;
        if ([bid isEqualToString:@"com.apple.springboard"]) continue;
        // Skip hidden/system daemons: keep User apps and visible System apps
        id hidden = nil;
        @try { hidden = [proxy valueForKey:@"isHidden"]; } @catch (__unused NSException *e) {}
        if ([hidden boolValue]) continue;
        if (type && ![type isEqualToString:@"User"] && ![type isEqualToString:@"System"]) continue;
        [result addObject:@{@"name": name ?: bid, @"bundleID": bid}];
      } @catch (__unused NSException *e) { continue; }
    }
    [result sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCompare:b[@"name"]];
    }];
    return result;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)sc {
    NSString *q = sc.searchBar.text;
    if (!q.length) { self.filtered = self.apps; }
    else {
        self.filtered = [self.apps filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"name CONTAINS[cd] %@ OR bundleID CONTAINS[cd] %@", q, q]];
    }
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.filtered.count; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"app"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"app"];
    NSDictionary *app = self.filtered[ip.row];
    cell.textLabel.text = app[@"name"];
    cell.detailTextLabel.text = app[@"bundleID"];
    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = ![self.disabled containsObject:app[@"bundleID"]];
    sw.tag = ip.row;
    [sw addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)toggled:(UISwitch *)sw {
    NSDictionary *app = self.filtered[sw.tag];
    if (sw.on) [self.disabled removeObject:app[@"bundleID"]];
    else [self.disabled addObject:app[@"bundleID"]];
    [self saveDisabled];
}
@end
