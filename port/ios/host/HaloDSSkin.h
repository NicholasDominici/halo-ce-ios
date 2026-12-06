/* Generic DS-mode controller deck renderer with on-demand remote skin pack caching.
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
    HALO_DS_FIRE,      /* RT */
    HALO_DS_GRENADE,   /* LT */
    HALO_DS_LIGHT,     /* RB */
    HALO_DS_SWAP_G,    /* LB */
    HALO_DS_CROUCH,    /* L3 */
    HALO_DS_ZOOM,      /* R3 */
    HALO_DS_PAUSE,     /* START */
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
    CGRect fireRect;
    CGRect grenadeRect;
    CGRect lightRect;
    CGRect swapGRect;
    CGPoint crouchCenter; CGFloat crouchR;
    CGPoint zoomCenter; CGFloat zoomR;
    CGRect pauseRect;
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
