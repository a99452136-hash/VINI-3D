#import <UIKit/UIKit.h>
NS_ASSUME_NONNULL_BEGIN
void WQIntegratedInitialize(void);
UIViewController *WQIntegratedMakeViewController(void);
// Only the Apps browser, without the WQ Files start screen or its bar at the
// root: meant to sit inside another app's own navigation.
UIViewController *WQIntegratedMakeAppsBrowser(void);
NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *WQIntegratedIdentities(NSArray<NSString *> *paths);
NSDictionary<NSString *, id> *WQIntegratedRuntimeReport(void);
NS_ASSUME_NONNULL_END
