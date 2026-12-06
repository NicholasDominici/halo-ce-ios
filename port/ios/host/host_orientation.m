#import "host_orientation.h"
#include "ios_host.h"

/* SDL 3.4.16 owns these controllers. These categories add only orientation
   preferences inherited from UIKit, never replace SDL's own methods. */
@interface SDL_uikitviewcontroller : UIViewController
@end
@interface SDLLaunchScreenController : UIViewController
@end
@interface SDLUIKitSceneDelegate : NSObject <UIWindowSceneDelegate>
@end

static NSInteger g_hinge_status = 0; /* 0=Unknown, 1=Closed, 2=PartiallyOpen, 3=FullyOpen */

void host_ios_set_hinge_status(NSInteger status) {
    g_hinge_status = status;
}

BOOL host_ios_allows_portrait(UIWindowScene *scene) {
    (void)scene;
    /* Folded cover display stays landscape-only; never allow verticals unless unfolded. */
    if (g_hinge_status == 1) return NO;
    if (g_hinge_status == 2 || g_hinge_status == 3) return YES;
    /* Before hinge updates arrive (or on non-foldables), only iPad idiom (including
       an unfolded Duo inner display) allows portrait. */
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
}

static UIInterfaceOrientationMask halo_supported_mask(UIWindowScene *scene) {
    return host_ios_allows_portrait(scene)
        ? UIInterfaceOrientationMaskAll
        : UIInterfaceOrientationMaskLandscape;
}

static BOOL landscape_lock(UIViewController *controller) {
    UIWindowScene *scene = controller.viewIfLoaded.window.windowScene;
    if (host_ios_allows_portrait(scene)) return NO;
    return UIInterfaceOrientationIsLandscape(scene.interfaceOrientation);
}

#define HALO_ORIENTATION_PREFERENCES \
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; } \
- (BOOL)prefersInterfaceOrientationLocked { return landscape_lock(self); }

@implementation HaloLandscapeController
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return halo_supported_mask(self.viewIfLoaded.window.windowScene);
}
HALO_ORIENTATION_PREFERENCES
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    host_ios_require_landscape(self.view.window);
}
@end

@implementation HaloLandscapeDocumentPicker
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return halo_supported_mask(self.viewIfLoaded.window.windowScene);
}
HALO_ORIENTATION_PREFERENCES
@end

@implementation SDL_uikitviewcontroller (HaloLandscape)
HALO_ORIENTATION_PREFERENCES
@end

@implementation SDLLaunchScreenController (HaloLandscape)
HALO_ORIENTATION_PREFERENCES
@end

@implementation SDLUIKitSceneDelegate (HaloLandscape)
/* iPadOS / iOS 27 consults the scene delegate in preference to Info.plist. */
- (UIInterfaceOrientationMask)supportedInterfaceOrientationsForWindowScene:(UIWindowScene *)scene {
    return halo_supported_mask(scene);
}
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
- (void)windowScene:(UIWindowScene *)scene didUpdateEffectiveGeometry:(UIWindowSceneGeometry *)previousGeometry API_AVAILABLE(ios(26.0)) {
    BOOL wasLandscape = UIInterfaceOrientationIsLandscape(previousGeometry.interfaceOrientation);
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(scene.effectiveGeometry.interfaceOrientation);
    CGSize prevSize = previousGeometry.coordinateSpace.bounds.size;
    CGSize size = scene.effectiveGeometry.coordinateSpace.bounds.size;
    if (wasLandscape != isLandscape || !CGSizeEqualToSize(prevSize, size)) {
        for (UIWindow *window in scene.windows) {
            UIViewController *controller = window.rootViewController;
            while (controller.presentedViewController) controller = controller.presentedViewController;
            [controller setNeedsUpdateOfPrefersInterfaceOrientationLocked];
            [controller setNeedsUpdateOfSupportedInterfaceOrientations];
        }
    }
    host_logf(HOST_LOG_INFO, "scene geometry %.0fx%.0f orientation=%ld locked=%d",
        size.width, size.height, (long)scene.effectiveGeometry.interfaceOrientation,
        scene.effectiveGeometry.isInterfaceOrientationLocked);
    host_ios_scene_geometry_changed();
}
#endif
@end

void host_ios_require_landscape(UIWindow *window) {
    if (!window) return;
    [window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) [window.rootViewController setNeedsUpdateOfPrefersInterfaceOrientationLocked];
#endif
    if (host_ios_allows_portrait(window.windowScene)) return;
    UIWindowSceneGeometryPreferencesIOS *geometry = [[UIWindowSceneGeometryPreferencesIOS alloc]
        initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
    [window.windowScene requestGeometryUpdateWithPreferences:geometry errorHandler:^(NSError *error) {
        host_logf(HOST_LOG_WARN, "landscape request: %s", error.localizedDescription.UTF8String);
    }];
}
