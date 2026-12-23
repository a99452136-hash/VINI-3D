#define main WQStandaloneMain
#include "main.m"
#undef main
#import "WQEmbedded.h"

void WQIntegratedInitialize(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        wq_set_container_label_resolver(wq_bundle_id_for_container);
        wq_set_container_list_provider(wq_ls_container_paths);
        wq_set_full_scan_ui(wq_confirm_full_scan, wq_full_scan_progress);
        wq_media_sweep_stale();
        wq_share_sweep_stale_exports();
    });
}

@interface WQEmbeddedHost : UIViewController
@end
@implementation WQEmbeddedHost
- (void)viewDidLoad {
    [super viewDidLoad];
    [self rebuild];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(rebuild)
        name:@"WQEmbeddedDesignChanged" object:nil];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)rebuild {
    for (UIViewController *child in self.childViewControllers) {
        [child willMoveToParentViewController:nil];
        [child.view removeFromSuperview];
        [child removeFromParentViewController];
    }
    UIViewController *root = wq_make_root_view_controller();
    [self addChildViewController:root];
    root.view.frame = self.view.bounds;
    root.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:root.view];
    [root didMoveToParentViewController:self];
}
@end

UIViewController *WQIntegratedMakeViewController(void) {
    WQIntegratedInitialize();
    return [WQEmbeddedHost new];
}

// VINI's accent: a metallic monochrome, as in AppTheme.
static UIColor *wq_vini_accent(void)
{
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark)
            return [UIColor colorWithRed:0.91 green:0.91 blue:0.91 alpha:1.0];
        return [UIColor colorWithRed:0.25 green:0.25 blue:0.25 alpha:1.0];
    }];
}

// The Apps screen as VINI shows it: no WQ Files version strip, no WQ Files
// credits footer, and VINI's accent instead of the WQ theme tint. The list,
// its cells and its textures stay exactly as they are.
@interface WQIntegratedAppsViewController : WQAppsViewController
@end

// Implemented in WQApps.m; used only by this integrated subclass.
@interface WQAppsViewController (WQIntegratedAutoRefresh)
- (void)wq_autoRefreshOnFirstAppearance;
@end

@implementation WQIntegratedAppsViewController

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self wq_autoRefreshOnFirstAppearance];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    // Appearance only: keep WQFiles data/scan/protocol intact, but match VINI's
    // cleaner grouped proportions and neutral background.
    self.tableView.tableHeaderView = nil;
    self.view.tintColor = wq_vini_accent();
    self.tableView.tintColor = wq_vini_accent();
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 84, 0, 16);
    self.tableView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 20, 0, 20);
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    if ([cell.contentConfiguration isKindOfClass:[UIListContentConfiguration class]]) {
        UIListContentConfiguration *content = [(UIListContentConfiguration *)cell.contentConfiguration copy];
        content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 0, 12, 0);
        content.imageToTextPadding = 14;
        content.textToSecondaryTextVerticalPadding = 3;
        content.textProperties.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        content.secondaryTextProperties.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        content.imageProperties.maximumSize = CGSizeMake(42, 42);
        content.imageProperties.reservedLayoutSize = CGSizeMake(42, 42);
        content.imageProperties.cornerRadius = 10;
        cell.contentConfiguration = content;
    }
    return cell;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    return nil;
}

@end

// The Apps list alone, hosted on its own navigation stack. The WQ Files start
// screen is not shown and the bar stays hidden while the list is the root, so
// the screen reads as part of the host app; a container's folders get the bar
// back, because they need Back.
@interface WQIntegratedAppsNavigationController : WQNavigationController
@end

@implementation WQIntegratedAppsNavigationController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationBar.prefersLargeTitles = NO;
    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    [appearance configureWithDefaultBackground];
    appearance.backgroundColor = [UIColor clearColor];
    appearance.shadowColor = [UIColor clearColor];
    self.navigationBar.standardAppearance = appearance;
    self.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationBar.compactAppearance = appearance;
    self.navigationBar.tintColor = wq_vini_accent();
}

- (void)navigationController:(UINavigationController *)navigationController
      willShowViewController:(UIViewController *)viewController
                    animated:(BOOL)animated {
    [super navigationController:navigationController willShowViewController:viewController animated:animated];
    BOOL isRoot = navigationController.viewControllers.firstObject == viewController;
    [navigationController setNavigationBarHidden:isRoot animated:animated];
}

@end

UIViewController *WQIntegratedMakeAppsBrowser(void) {
    WQIntegratedInitialize();
    WQIntegratedAppsViewController *apps = [WQIntegratedAppsViewController new];
    return [[WQIntegratedAppsNavigationController alloc] initWithRootViewController:apps];
}

NSDictionary *WQIntegratedIdentities(NSArray<NSString *> *paths) {
    WQIntegratedInitialize();
    wq_load_display_names();
    NSMutableDictionary *result = [NSMutableDictionary new];
    for (NSString *path in paths) {
        NSString *identifier = wq_container_label(path);
        if (!identifier.length) continue;
        result[path] = @{ @"bundleID": identifier,
            @"displayName": wq_display_name(identifier) ?: identifier };
    }
    return result;
}

NSDictionary<NSString *, id> *WQIntegratedRuntimeReport(void) {
    WQIntegratedInitialize();
    wq_load_display_names();
    NSMutableDictionary *containers = [NSMutableDictionary new];
    NSMutableDictionary *display = [NSMutableDictionary new];
    for (NSString *path in wq_ls_container_paths(nil)) {
        NSString *bid = wq_bundle_id_for_container(path);
        if (!bid.length) continue;
        containers[path] = bid;
        NSString *name = wq_display_name(bid);
        if (name.length) display[bid] = name;
    }
    NSString *path = [NSUserDefaults.standardUserDefaults stringForKey:@"WQLaunchServicesStore"];
    struct stat st = {0};
    BOOL readable = wq_display_names_loaded() && path.length && wq_stat(path, &st);
    NSMutableDictionary *report = [@{
        @"sourceState": readable ? @"valid" : @"unavailable",
        @"sourceFound": @(path.length > 0), @"sourceReadable": @(readable),
        @"storeBytes": readable ? @(st.st_size) : @0,
        // The original parser logs its layout and raw record counts itself.
        // These are not inferred from the number of mapped container paths.
        @"layout": @"original-parser (see WQFiles names log)", @"records": @(-1),
        @"containers": containers, @"display": display, @"bundleNames": @{},
        @"bundleIDs": @([NSSet setWithArray:containers.allValues].count),
        @"verifiedNames": @(display.count)
    } mutableCopy];
    if (path.length) report[@"sourcePath"] = path;
    return report;
}
