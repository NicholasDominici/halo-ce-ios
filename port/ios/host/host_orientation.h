#pragma once
#import <UIKit/UIKit.h>

/* Keep launch, import, Files, and SDL on the same orientation policy:
   all orientations on iPhone Duo / iPad (for clamshell DS mode), landscape on slab iPhones. */
@interface HaloLandscapeController : UIViewController
@end

@interface HaloLandscapeDocumentPicker : UIDocumentPickerViewController
@end

void host_ios_set_hinge_status(NSInteger status);
BOOL host_ios_allows_portrait(UIWindowScene *_Nullable scene);
void host_ios_require_landscape(UIWindow *_Nullable window);
