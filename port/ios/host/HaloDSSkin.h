/* Generic data-driven iPhone Duo DS-mode controller deck renderer with on-demand remote skin pack caching.
   Pre-renders Retina CoreGraphics sprites and swaps CALayer contents on input with zero redraws. */
#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

enum {
    HALO_DS_A = 0,
    HALO_DS_B,
    HALO_DS_X,
    HALO_DS_Y,
    HALO_DS_RT,        /* Right Trigger */
    HALO_DS_LT,        /* Left Trigger */
    HALO_DS_RB,        /* Right Bumper */
    HALO_DS_LB,        /* Left Bumper */
    HALO_DS_LS,        /* L3 */
    HALO_DS_RS,        /* R3 */
    HALO_DS_START,     /* START */
    HALO_DS_BACK,      /* BACK */
    HALO_DS_UP,
    HALO_DS_DOWN,
    HALO_DS_LEFT,
    HALO_DS_RIGHT,
    HALO_DS_COUNT
};

typedef struct {
    CGFloat unit;
    CGRect deckRect;
    CGRect controlsRect;
    CGPoint moveCenter; CGFloat moveRingR; CGFloat moveKnobR;
    CGPoint lookCenter; CGFloat lookRingR; CGFloat lookKnobR;
    CGPoint dpadCenter; CGFloat dpadR; CGFloat dpadArmW;
    CGPoint faceCenter; CGFloat faceGap; CGFloat faceR;
    CGPoint ltCenter; CGFloat ltR;
    CGPoint lbCenter; CGFloat lbR;
    CGPoint rtCenter; CGFloat rtR;
    CGPoint rbCenter; CGFloat rbR;
    CGPoint lsCenter; CGFloat lsR;
    CGPoint rsCenter; CGFloat rsR;
    CGRect startRect;
    CGRect backRect;
    CGRect hideRect;
    BOOL hideControls;
} HaloDSSkinGeometry;

@interface HaloDSSkin : NSObject
@property (nonatomic, readonly) CALayer *rootLayer;
@property (nonatomic, readonly) BOOL active;

- (void)attachToLayer:(CALayer *)parentLayer;
- (void)configureActive:(BOOL)active geometry:(HaloDSSkinGeometry)geometry scale:(CGFloat)scale;
- (void)updateButtons:(uint32_t)buttonMask
     moveCenterOffset:(CGPoint)moveCenterOffset
           moveOffset:(CGPoint)moveOffset moveHeld:(BOOL)moveHeld
           lookCenter:(CGPoint)lookCenter
           lookOffset:(CGPoint)lookOffset lookHeld:(BOOL)lookHeld
        controlsHidden:(BOOL)controlsHidden;
@end

NS_ASSUME_NONNULL_END
