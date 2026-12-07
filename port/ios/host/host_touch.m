/* UIKit touch controls + iPhone Duo DS-mode split screen & UNSC MJOLNIR skin.
   Uses the exact unified layout geometry, enlarged (+17%) dynamic left thumbstick,
   and full right-half swipe aiming shared across all iPhone Duo ports. */
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreText/CoreText.h>
#include <SDL3/SDL.h>
#include "ios_host.h"
#import "host_orientation.h"
#import "HaloDuoLayout.h"
#import "HaloDSSkin.h"
#include <math.h>
#include <string.h>

static SDL_Joystick *touch_joystick;
static SDL_JoystickID touch_id, primary_hardware;
static SDL_WindowID g_sdl_window_id;

static const float kHaloTrackpadLookSpeed      = 1.8f;   /* calibrated to Portal 2's 0.00395 rad/pt slow drag */
static const float kHaloTrackballMaxVel        = 2000.0f;
static const float kHaloTrackballMinLaunchVel  = 48.0f;
static const float kHaloTrackballStopVel       = 10.0f;
static const float kHaloTrackballDecay         = 7.2f;

/* Smoothstep trackpad velocity acceleration (exact Portal 2 curve: 1.0x -> 2.4x over 300..1500 pt/s). */
static float halo_trackpad_gain(double speed) {
    const double low = 300.0, high = 1500.0, maxGain = 2.4;
    double t = fmin(1.0, fmax(0.0, (speed - low) / (high - low)));
    return (float)(1.0 + (maxGain - 1.0) * (t * t * (3.0 - 2.0 * t)));
}

static void push_trackpad_look(float dx, float dy) {
    if (fabsf(dx) < 1e-4f && fabsf(dy) < 1e-4f) return;
    SDL_Event e;
    memset(&e, 0, sizeof(e));
    e.type = SDL_EVENT_MOUSE_MOTION;
    e.motion.windowID = g_sdl_window_id;
    e.motion.which = 1;
    e.motion.x = -1.0f;
    e.motion.y = -1.0f;
    e.motion.xrel = dx;
    e.motion.yrel = dy;
    SDL_PushEvent(&e);
}

@interface HaloDisplayLinkProxy : NSObject
@property (nonatomic, weak) id target;
@property (nonatomic) SEL action;
@end

@implementation HaloDisplayLinkProxy
- (void)tick:(CADisplayLink *)link {
    id t = self.target;
    if (t && self.action) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [t performSelector:self.action withObject:link];
#pragma clang diagnostic pop
    } else {
        [link invalidate];
    }
}
@end

@class HaloDuoContainerVC;
@class HaloControls;
static __weak HaloDuoContainerVC *g_duo_container;
static __weak HaloControls *g_controls_view;

static void button_state(int button, BOOL down) {
    if (touch_joystick) SDL_SetJoystickVirtualButton(touch_joystick, button, down);
}
static void axis_state(int axis, float value) {
    if (touch_joystick) SDL_SetJoystickVirtualAxis(touch_joystick, axis, (Sint16)(fmaxf(-1.0f, fminf(1.0f, value)) * 32767.0f));
}

void host_ios_touch_initialize(void) {
    SDL_VirtualJoystickDesc desc;
    SDL_INIT_INTERFACE(&desc);
    desc.type = SDL_JOYSTICK_TYPE_GAMEPAD;
    desc.naxes = SDL_GAMEPAD_AXIS_COUNT;
    desc.nbuttons = SDL_GAMEPAD_BUTTON_COUNT;
    desc.axis_mask = (1u << SDL_GAMEPAD_AXIS_COUNT) - 1;
    desc.button_mask = (1u << SDL_GAMEPAD_BUTTON_COUNT) - 1;
    desc.name = "Halo Touch Controls";
    touch_id = SDL_AttachVirtualJoystick(&desc);
    touch_joystick = SDL_OpenJoystick(touch_id);
    if (!touch_joystick) host_fatal("Could not initialize touch controls: %s", SDL_GetError());
    axis_state(SDL_GAMEPAD_AXIS_LEFT_TRIGGER, -1.0f);
    axis_state(SDL_GAMEPAD_AXIS_RIGHT_TRIGGER, -1.0f);
}

static void notify_hardware_controller_state(BOOL connected);

int host_ios_gamepads(uint32_t *out, int capacity) {
    int count = 0, used = 0;
    SDL_JoystickID *ids = SDL_GetGamepads(&count);
    SDL_JoystickID prev_hw = primary_hardware;
    primary_hardware = 0;
    if (capacity > 0 && touch_id) out[used++] = touch_id;
    for (int i = 0; i < count; i++) {
        if (ids[i] == touch_id) continue;
        if (!primary_hardware) {
            primary_hardware = ids[i];
            if (!SDL_GetGamepadFromID(ids[i])) SDL_OpenGamepad(ids[i]);
        } else if (used < capacity) {
            out[used++] = ids[i];
        }
    }
    SDL_free(ids);
    if ((prev_hw != 0) != (primary_hardware != 0)) {
        notify_hardware_controller_state(primary_hardware != 0);
    }
    return used;
}

int host_ios_gamepad_type(SDL_Gamepad *pad) {
    return SDL_GetGamepadID(pad) == touch_id ? SDL_GAMEPAD_TYPE_XBOX360 : SDL_GetGamepadType(pad);
}

int host_ios_gamepad_axis(SDL_Gamepad *pad, int axis) {
    int value = SDL_GetGamepadAxis(pad, axis);
    if (SDL_GetGamepadID(pad) == touch_id && primary_hardware) {
        SDL_Gamepad *hw = SDL_GetGamepadFromID(primary_hardware);
        if (hw) {
            int physical = SDL_GetGamepadAxis(hw, axis);
            if (abs(physical) > abs(value)) value = physical;
        }
    }
    return value;
}

int host_ios_gamepad_button(SDL_Gamepad *pad, int button) {
    SDL_Gamepad *hw = (SDL_GetGamepadID(pad) == touch_id && primary_hardware)
        ? SDL_GetGamepadFromID(primary_hardware) : NULL;
    return SDL_GetGamepadButton(pad, button) || (hw && SDL_GetGamepadButton(hw, button));
}

void host_ios_touch_reset(void) {
    for (int i = 0; i < SDL_GAMEPAD_BUTTON_COUNT; i++) button_state(i, NO);
    for (int i = 0; i < SDL_GAMEPAD_AXIS_COUNT; i++) {
        axis_state(i, i >= SDL_GAMEPAD_AXIS_LEFT_TRIGGER ? -1.0f : 0.0f);
    }
}

/* ---------- Unified layout constants (matching DmGamepad.m across all Duo games) */

static const CGFloat
    H_STICK_X     = 96.0,   /* left stick center from outer edge */
    H_FACE_X      = 96.0,   /* ABXY diamond center from outer edge */
    H_PAD_Y       = 96.0,   /* stick & ABXY center from bottom */
    H_STICK_R     = 90.0,   /* +17% enlarged left stick radius */
    H_KNOB_R      = 35.0,   /* +17% enlarged left stick knob radius */
    H_FOLDED_STICK_SCALE = 0.85,
    H_FOLDED_STICK_X     = 82.5,
    H_FOLDED_PAD_Y       = 82.5,
    H_FOLDED_LOW_X       = 221.0,
    H_STICK_GRAB  = 1.55,   /* generous grab radius around left stick */
    H_STICK_DRIFT = 0.65,   /* dynamic left stick max center shift from home */
    H_FULL        = 0.78,   /* full tilt fraction of ring radius */
    H_DEAD        = 0.09,   /* stick deadzone fraction */
    H_FACE_GAP    = 54.0,   /* ABXY key distance from diamond center */
    H_FACE_R      = 31.5,   /* ABXY key radius */
    H_LOW_X       = 248.0,  /* D-pad center from outer left edge */
    H_LOW_Y       = 64.0,   /* D-pad center from bottom */
    H_DPAD_R      = 46.0,   /* D-pad arm outer radius */
    H_DPAD_ARM_W  = 16.5,   /* D-pad arm half-width */
    H_DPAD_GRAB   = 1.25,   /* D-pad grab radius multiplier */
    H_LOOK_R      = 64.0,   /* dynamic right-half swipe camera stick radius */
    H_LOOK_KNOB_R = 24.0,   /* floating right-half reticle knob radius */
    H_SHLD_X      = 44.0,   /* teardrop trigger/bumper center from outer edge */
    H_TRIG_Y      = 40.0,   /* LT/RT center from top */
    H_TRIG_R      = 26.0,   /* LT/RT teardrop radius */
    H_BMP_Y       = 108.0,  /* LB/RB center from top */
    H_BMP_R       = 24.0,   /* LB/RB teardrop radius */
    H_CLICK_X     = 106.0,  /* L3/R3 center from outer edge */
    H_CLICK_R     = 17.0,   /* L3/R3 button radius */
    H_PILL_DX     = 58.0,   /* BACK / START horizontal offset from midline */
    H_PILL_Y      = 24.0,   /* top system pills center Y from top */
    H_PILL_W      = 58.0,   /* BACK / START capsule width */
    H_PILL_H      = 28.0,   /* BACK / START capsule height */
    H_HIDE_R      = 17.0;   /* center circular visibility toggle radius */

/* ---------- Multi-touch unified tracker + flat wireframe / DS skin renderer */

typedef NS_ENUM(NSInteger, HaloTouchRole) {
    HaloTouchNone = 0,
    HaloTouchButton,      /* locked on one button index (4..11) */
    HaloTouchFace,        /* slide-across Xbox ABXY diamond (0..3) */
    HaloTouchDpad,        /* 8-way D-pad (12..15) */
    HaloTouchMoveStick,   /* dynamic left analog stick */
    HaloTouchLookSwipe,   /* right-half trackpad swipe-to-look with trackball inertia */
    HaloTouchHide,        /* visibility toggle button */
};

typedef struct {
    __unsafe_unretained UITouch *touch;
    HaloTouchRole role;
    int buttonIndex;
    CGPoint origin;       /* dynamic center for MOVE stick */
    CGPoint point;        /* current touch position */
    CGPoint prevPoint;    /* previous touch position for trackpad delta */
    NSTimeInterval prevStamp;
    double smoothSpeed;   /* EMA touch speed (pt/s) for smoothstep trackpad gain */
} HaloTouchSlot;

#define HALO_MAX_TOUCHES 16

static CGPathRef make_circle_path(CGPoint c, CGFloat r) {
    return CGPathCreateWithEllipseInRect(CGRectMake(c.x - r, c.y - r, 2 * r, 2 * r), NULL);
}

static CGPathRef make_drop_path(CGPoint c, CGFloat r, CGFloat tipAngle, CGFloat round) {
    CGFloat d = r * 1.45;
    CGFloat th = acos(r / d);
    CGPoint tip = CGPointMake(c.x + d * cos(tipAngle), c.y + d * sin(tipAngle));
    CGPoint p1 = CGPointMake(c.x + r * cos(tipAngle + th), c.y + r * sin(tipAngle + th));
    CGPoint p2 = CGPointMake(c.x + r * cos(tipAngle - th), c.y + r * sin(tipAngle - th));
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, p2.x, p2.y);
    CGPathAddArcToPoint(p, NULL, tip.x, tip.y, p1.x, p1.y, round);
    CGPathAddArc(p, NULL, c.x, c.y, r, tipAngle + th, tipAngle - th + 2.0 * M_PI, false);
    CGPathCloseSubpath(p);
    return p;
}

static CGPathRef make_eye_icon_path(CGPoint c, CGFloat r, BOOL slashed) {
    CGMutablePathRef p = CGPathCreateMutable();
    CGFloat w = r * 1.05, h = r * 0.72;
    CGPathMoveToPoint(p, NULL, c.x - w, c.y);
    CGPathAddQuadCurveToPoint(p, NULL, c.x, c.y - h, c.x + w, c.y);
    CGPathAddQuadCurveToPoint(p, NULL, c.x, c.y + h, c.x - w, c.y);
    CGPathCloseSubpath(p);
    CGFloat pr = r * 0.28;
    CGPathAddEllipseInRect(p, NULL, CGRectMake(c.x - pr, c.y - pr, pr * 2.0, pr * 2.0));
    if (slashed) {
        CGPathMoveToPoint(p, NULL, c.x - r * 0.85, c.y + r * 0.72);
        CGPathAddLineToPoint(p, NULL, c.x + r * 0.85, c.y - r * 0.72);
    }
    return p;
}

static CGPathRef make_dpad_arm_path(CGPoint c, CGFloat R, CGFloat w, CGFloat inR, CGFloat angle, CGFloat round) {
    CGPoint v[5] = {{-w, -R}, {w, -R}, {w, -(inR + w)}, {0, -inR}, {-w, -(inR + w)}};
    CGFloat cs = cos(angle), sn = sin(angle);
    for (int i = 0; i < 5; i++) {
        v[i] = CGPointMake(c.x + v[i].x * cs - v[i].y * sn, c.y + v[i].x * sn + v[i].y * cs);
    }
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, (v[4].x + v[0].x) * 0.5, (v[4].y + v[0].y) * 0.5);
    for (int i = 0; i < 5; i++) {
        CGPathAddArcToPoint(p, NULL, v[i].x, v[i].y, v[(i + 1) % 5].x, v[(i + 1) % 5].y, round);
    }
    CGPathCloseSubpath(p);
    return p;
}

static void set_shape_path(CAShapeLayer *layer, CGPathRef path) {
    layer.path = path;
    CGPathRelease(path);
}

static void place_wire_label(CATextLayer *t, CGPoint c, CGFloat fs, CGFloat width) {
    CTFontRef f = CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, fs, NULL);
    t.font = f;
    t.fontSize = fs;
    CGFloat h = CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f);
    t.frame = CGRectMake(c.x - width * 0.5, c.y - h * 0.5, width, h);
    CFRelease(f);
}

@interface HaloControls : UIView
@property (nonatomic, strong) HaloDSSkin *dsSkin;
@property (nonatomic, strong) UIImpactFeedbackGenerator *haptics;
@property (nonatomic) HaloDuoLayout duoLayout;
@property (nonatomic) BOOL foldedCover;
@property (nonatomic) HaloDSSkinGeometry geom;
@property (nonatomic) BOOL userHidden;
@property (nonatomic) BOOL hardwareConnected;
- (void)arrangeLayout:(HaloDuoLayout)layout folded:(BOOL)folded;
- (void)setHardwareControllerConnected:(BOOL)connected;
@end

@implementation HaloControls {
    HaloTouchSlot _slots[HALO_MAX_TOUCHES];
    int _slotCount;
    uint32_t _lastButtonMask;

    /* Trackball flick inertia (Portal 2 swipe-to-look physics) */
    CADisplayLink *_trackballLink;
    float _trackballVel[2];
    BOOL _trackballActive;
    NSTimeInterval _lastLookMoveAt;
    CFTimeInterval _lastStepAt;

    /* Translucent flat-landscape wireframe layers (hidden in DS mode when HaloDSSkin is active) */
    CALayer *_wireRoot;
    CALayer *_wireControls;
    CAShapeLayer *_wireBtn[HALO_DS_COUNT];
    CATextLayer *_wireLbl[12];
    CAShapeLayer *_wireHide;
    CAShapeLayer *_wireHideIcon;
    CAShapeLayer *_wireMoveRing;
    CAShapeLayer *_wireMoveKnob;
    CAShapeLayer *_wireLookRing;
    CAShapeLayer *_wireLookKnob;
}

static UIColor *w_idle, *w_on, *w_line, *w_ring, *w_text, *w_textOn;

static CAShapeLayer *make_wire_shape(CALayer *parent) {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.fillColor = w_idle.CGColor;
    l.strokeColor = w_line.CGColor;
    l.lineWidth = 1.4;
    [parent addSublayer:l];
    return l;
}

static CATextLayer *make_wire_text(CALayer *parent, NSString *text) {
    CATextLayer *t = [CATextLayer layer];
    t.string = text;
    t.alignmentMode = kCAAlignmentCenter;
    t.foregroundColor = w_text.CGColor;
    [parent addSublayer:t];
    return t;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.multipleTouchEnabled = YES;
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.haptics = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        w_idle   = [UIColor colorWithWhite:1 alpha:0.14];
        w_on     = [UIColor colorWithWhite:1 alpha:0.44];
        w_line   = [UIColor colorWithWhite:1 alpha:0.40];
        w_ring   = [UIColor colorWithWhite:1 alpha:0.06];
        w_text   = [UIColor colorWithWhite:1 alpha:0.72];
        w_textOn = [UIColor colorWithWhite:0 alpha:0.78];
    });

    /* DS-mode skin layer */
    self.dsSkin = [[HaloDSSkin alloc] init];
    [self.dsSkin attachToLayer:self.layer];

    /* Flat-landscape wireframe layers */
    _wireRoot = [CALayer layer];
    [self.layer addSublayer:_wireRoot];
    _wireControls = [CALayer layer];
    [_wireRoot addSublayer:_wireControls];

    _wireMoveRing = make_wire_shape(_wireControls);
    _wireMoveRing.fillColor = w_ring.CGColor;
    _wireMoveKnob = make_wire_shape(_wireControls);

    _wireLookRing = make_wire_shape(_wireControls);
    _wireLookRing.fillColor = w_ring.CGColor;
    _wireLookRing.hidden = YES;
    _wireLookKnob = make_wire_shape(_wireControls);
    _wireLookKnob.hidden = YES;

    static NSString *const names[12] = {
        @"A", @"B", @"X", @"Y",
        @"RT", @"LT", @"RB", @"LB",
        @"L3", @"R3", @"START", @"BACK"
    };
    for (int i = 0; i < HALO_DS_COUNT; i++) {
        _wireBtn[i] = make_wire_shape(_wireControls);
        if (i < 12) _wireLbl[i] = make_wire_text(_wireBtn[i], names[i]);
    }
    _wireHide = make_wire_shape(_wireRoot);
    _wireHideIcon = [CAShapeLayer layer];
    _wireHideIcon.fillColor = nil;
    _wireHideIcon.strokeColor = w_text.CGColor;
    _wireHideIcon.lineWidth = 1.6;
    _wireHideIcon.lineCap = kCALineCapRound;
    _wireHideIcon.lineJoin = kCALineJoinRound;
    [_wireHide addSublayer:_wireHideIcon];

    HaloDisplayLinkProxy *proxy = [HaloDisplayLinkProxy new];
    proxy.target = self;
    proxy.action = @selector(stepTrackball:);
    _trackballLink = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(tick:)];
    _trackballLink.paused = YES;
    [_trackballLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reset)
                                                 name:UIApplicationWillResignActiveNotification object:nil];
    return self;
}

- (void)dealloc {
    [_trackballLink invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)startTrackball {
    _trackballActive = YES;
    _lastStepAt = CACurrentMediaTime();
    _trackballLink.paused = NO;
}

- (void)stopTrackball {
    _trackballVel[0] = 0.0f;
    _trackballVel[1] = 0.0f;
    _trackballActive = NO;
    _lastLookMoveAt = 0.0;
    _trackballLink.paused = YES;
}

- (void)stepTrackball:(CADisplayLink *)link {
    (void)link;
    if (!_trackballActive || self.effectiveControlsHidden || [self hasActiveRole:HaloTouchLookSwipe]) {
        [self stopTrackball];
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    double stepDt = _lastStepAt > 0.0 ? fmin(0.05, fmax(0.001, now - _lastStepAt)) : (1.0 / 60.0);
    _lastStepAt = now;

    float speed = hypotf(_trackballVel[0], _trackballVel[1]);
    if (speed > kHaloTrackballStopVel) {
        push_trackpad_look(_trackballVel[0] * (float)stepDt, _trackballVel[1] * (float)stepDt);
        float decay = expf(-kHaloTrackballDecay * (float)stepDt);
        _trackballVel[0] *= decay;
        _trackballVel[1] *= decay;
    } else {
        [self stopTrackball];
    }
}

- (BOOL)effectiveControlsHidden {
    return self.userHidden || self.hardwareConnected;
}

- (void)reset {
    _slotCount = 0;
    _lastButtonMask = 0;
    [self stopTrackball];
    host_ios_touch_reset();
    [self applyStateAndTriggerHaptics:NO];
}

- (void)toggleControls {
    [self reset];
    self.userHidden = !self.userHidden;
    [self applyStateAndTriggerHaptics:NO];
}

- (void)setHardwareControllerConnected:(BOOL)connected {
    if (self.hardwareConnected == connected) return;
    self.hardwareConnected = connected;
    if (connected) [self reset];
    [self applyStateAndTriggerHaptics:NO];
}

- (HaloDSSkinGeometry)computeGeometryForLayout:(HaloDuoLayout)layout {
    CGRect b = self.bounds;
    UIEdgeInsets sa = self.safeAreaInsets;

    /* Match DmGamepad's exact safe-area policy for both DS mode and flat landscape:
       - Duo portrait (topSafeOnly): strip asymmetric side insets so controls stay symmetric.
       - Landscape clamshell / flat landscape: use reduced symmetric corner insets so controls
         never compress inward on compact displays while staying clear of Dynamic Island/notches. */
    CGFloat sideInset = layout.topSafeOnly
        ? 0.0
        : (layout.separated ? MAX(sa.left, sa.right) : MIN(MAX(sa.left, sa.right) * 0.5, 24.0));
    CGFloat topInset = layout.separated ? 0.0 : MAX(sa.top, 4.0);
    CGFloat bottomInset = layout.separated ? MAX(sa.bottom, 0.0) : MAX(sa.bottom * 0.5, 6.0);

    CGRect safeBounds = UIEdgeInsetsInsetRect(b, UIEdgeInsetsMake(topInset, sideInset, bottomInset, sideInset));
    CGRect safe = CGRectIntersection(layout.controls, safeBounds);
    if (CGRectIsEmpty(safe) || safe.size.width < 120 || safe.size.height < 80) safe = layout.controls;

    /* Identical scaling unit u to DmGamepad.m */
    CGFloat u = MIN(MIN(safe.size.height / 430.0, safe.size.width / 700.0), 1.3);
    u = MAX(u, 0.45);

    CGFloat minX = CGRectGetMinX(safe);
    CGFloat maxX = CGRectGetMaxX(safe);
    CGFloat minY = CGRectGetMinY(safe);
    CGFloat maxY = CGRectGetMaxY(safe);
    CGFloat midX = CGRectGetMidX(safe);

    HaloDSSkinGeometry g;
    memset(&g, 0, sizeof(g));
    g.unit = u;
    CGFloat deckTop = MIN(layout.foldTop, layout.controls.origin.y);
    g.deckRect = CGRectMake(b.origin.x, deckTop, b.size.width, CGRectGetMaxY(b) - deckTop);
    g.controlsRect = layout.controls;

    /* Left thumb cluster: unified enlarged (+17%) left stick + D-pad (15% smaller when folded on Duo cover) */
    BOOL folded = self.foldedCover && !layout.separated;
    CGFloat stickScale = folded ? H_FOLDED_STICK_SCALE : 1.0;
    CGFloat stickX = folded ? H_FOLDED_STICK_X : H_STICK_X;
    CGFloat padY   = folded ? H_FOLDED_PAD_Y : H_PAD_Y;
    CGFloat lowX   = folded ? H_FOLDED_LOW_X : H_LOW_X;

    g.moveRingR  = H_STICK_R * stickScale * u;
    g.moveKnobR  = H_KNOB_R * stickScale * u;
    g.moveCenter = CGPointMake(minX + stickX * u, maxY - padY * u);

    g.dpadR      = H_DPAD_R * u;
    g.dpadArmW   = H_DPAD_ARM_W * u;
    g.dpadCenter = CGPointMake(minX + lowX * u, maxY - H_LOW_Y * u);

    /* Right thumb cluster: unified ABXY diamond mirroring left stick + floating right-half look reticle */
    g.faceGap    = H_FACE_GAP * u;
    g.faceR      = H_FACE_R * u;
    g.faceCenter = CGPointMake(maxX - H_FACE_X * u, maxY - H_PAD_Y * u);

    g.lookRingR  = H_LOOK_R * u;
    g.lookKnobR  = H_LOOK_KNOB_R * u;
    g.lookCenter = CGPointMake(midX + safe.size.width * 0.22, CGRectGetMidY(safe));

    /* Sculpted teardrop shoulders + stick clicks (exact alignment with DmGamepad's ZL/L/L3 & ZR/R/R3) */
    CGFloat edge = layout.separated ? 22.0 : 0.0;
    CGFloat shldOff = MAX(H_SHLD_X * u, edge);
    CGFloat trigY = minY + MAX(H_TRIG_Y * u, edge);
    CGFloat bmpY  = minY + MAX(H_BMP_Y * u, edge);
    CGFloat clickOff = MAX(H_CLICK_X * u, edge);

    g.ltR      = H_TRIG_R * u;
    g.ltCenter = CGPointMake(minX + shldOff, trigY);
    g.lbR      = H_BMP_R * u;
    g.lbCenter = CGPointMake(minX + shldOff, bmpY);
    g.lsR      = H_CLICK_R * u;
    g.lsCenter = CGPointMake(minX + clickOff, trigY);

    g.rtR      = H_TRIG_R * u;
    g.rtCenter = CGPointMake(maxX - shldOff, trigY);
    g.rbR      = H_BMP_R * u;
    g.rbCenter = CGPointMake(maxX - shldOff, bmpY);
    g.rsR      = H_CLICK_R * u;
    g.rsCenter = CGPointMake(maxX - clickOff, trigY);

    /* Center system pills (BACK / eye toggle / START — exact alignment with DmGamepad's − / Gear / +) */
    CGFloat pillW = H_PILL_W * u, pillH = H_PILL_H * u;
    CGFloat hideD = H_HIDE_R * 2.0 * u;
    CGFloat pillY = minY + MAX(H_PILL_Y * u, layout.separated ? 14.0 : 0.0);
    g.backRect  = CGRectMake(midX - H_PILL_DX * u - pillW * 0.5, pillY - pillH * 0.5, pillW, pillH);
    g.hideRect  = CGRectMake(midX - hideD * 0.5,                 pillY - hideD * 0.5, hideD, hideD);
    g.startRect = CGRectMake(midX + H_PILL_DX * u - pillW * 0.5, pillY - pillH * 0.5, pillW, pillH);

    g.hideControls = self.effectiveControlsHidden;
    return g;
}

- (void)layoutWireframe:(HaloDSSkinGeometry)g scale:(CGFloat)scale {
    CGFloat u = g.unit;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _wireRoot.frame = self.layer.bounds;
    _wireControls.frame = _wireRoot.bounds;
    _wireRoot.hidden = self.duoLayout.separated;
    if (self.duoLayout.separated) {
        [CATransaction commit];
        return;
    }

    for (int i = 0; i < 12; i++) _wireLbl[i].contentsScale = scale;

    /* Xbox ABXY face buttons */
    CGPoint fPos[4] = {
        CGPointMake(g.faceCenter.x, g.faceCenter.y + g.faceGap), /* A bottom */
        CGPointMake(g.faceCenter.x + g.faceGap, g.faceCenter.y), /* B right */
        CGPointMake(g.faceCenter.x - g.faceGap, g.faceCenter.y), /* X left */
        CGPointMake(g.faceCenter.x, g.faceCenter.y - g.faceGap), /* Y top */
    };
    for (int i = 0; i < 4; i++) {
        set_shape_path(_wireBtn[i], make_circle_path(fPos[i], g.faceR));
        place_wire_label(_wireLbl[i], fPos[i], 20 * u, g.faceR * 2);
    }

    /* Sculpted teardrop shoulders: LT / LB / RT / RB */
    set_shape_path(_wireBtn[HALO_DS_LT], make_drop_path(g.ltCenter, g.ltR, -3.0 * M_PI_4, 4.0 * u));
    place_wire_label(_wireLbl[HALO_DS_LT], g.ltCenter, 14.5 * u, g.ltR * 2.2);

    set_shape_path(_wireBtn[HALO_DS_LB], make_drop_path(g.lbCenter, g.lbR, -3.0 * M_PI_4, 4.0 * u));
    place_wire_label(_wireLbl[HALO_DS_LB], g.lbCenter, 14.5 * u, g.lbR * 2.2);

    set_shape_path(_wireBtn[HALO_DS_RT], make_drop_path(g.rtCenter, g.rtR, -M_PI_4, 4.0 * u));
    place_wire_label(_wireLbl[HALO_DS_RT], g.rtCenter, 14.5 * u, g.rtR * 2.2);

    set_shape_path(_wireBtn[HALO_DS_RB], make_drop_path(g.rbCenter, g.rbR, -M_PI_4, 4.0 * u));
    place_wire_label(_wireLbl[HALO_DS_RB], g.rbCenter, 14.5 * u, g.rbR * 2.2);

    /* System capsule pills: BACK / START */
    CGRect pills[2] = { g.startRect, g.backRect };
    int pIdx[2] = { HALO_DS_START, HALO_DS_BACK };
    for (int i = 0; i < 2; i++) {
        CGRect rc = pills[i];
        int b = pIdx[i];
        CGFloat cr = rc.size.height * 0.5;
        set_shape_path(_wireBtn[b], CGPathCreateWithRoundedRect(rc, cr, cr, NULL));
        place_wire_label(_wireLbl[b], CGPointMake(CGRectGetMidX(rc), CGRectGetMidY(rc)), 11.0 * u, rc.size.width);
    }

    /* L3 / R3 */
    set_shape_path(_wireBtn[HALO_DS_LS], make_circle_path(g.lsCenter, g.lsR));
    place_wire_label(_wireLbl[HALO_DS_LS], g.lsCenter, 12.5 * u, g.lsR * 2.2);
    set_shape_path(_wireBtn[HALO_DS_RS], make_circle_path(g.rsCenter, g.rsR));
    place_wire_label(_wireLbl[HALO_DS_RS], g.rsCenter, 12.5 * u, g.rsR * 2.2);

    /* Circular center visibility toggle button (eye icon, matching Switch gear button) */
    CGPoint hc = CGPointMake(CGRectGetMidX(g.hideRect), CGRectGetMidY(g.hideRect));
    CGFloat hr = g.hideRect.size.width * 0.5;
    set_shape_path(_wireHide, make_circle_path(hc, hr));
    set_shape_path(_wireHideIcon, make_eye_icon_path(hc, hr * 0.52, self.userHidden));

    /* 4-way D-pad arms */
    static const struct { int idx; CGFloat angle; } arms[4] = {
        {HALO_DS_UP, 0}, {HALO_DS_RIGHT, M_PI_2}, {HALO_DS_DOWN, M_PI}, {HALO_DS_LEFT, -M_PI_2}
    };
    for (int i = 0; i < 4; i++) {
        set_shape_path(_wireBtn[arms[i].idx],
                       make_dpad_arm_path(g.dpadCenter, g.dpadR, g.dpadArmW, 11 * u, arms[i].angle, 6 * u));
    }

    /* Dynamic MOVE stick ring & knob */
    _wireMoveRing.bounds = CGRectMake(0, 0, 2 * g.moveRingR, 2 * g.moveRingR);
    set_shape_path(_wireMoveRing, make_circle_path(CGPointMake(g.moveRingR, g.moveRingR), g.moveRingR));
    _wireMoveRing.position = g.moveCenter;

    _wireMoveKnob.bounds = CGRectMake(0, 0, 2 * g.moveKnobR, 2 * g.moveKnobR);
    set_shape_path(_wireMoveKnob, make_circle_path(CGPointMake(g.moveKnobR, g.moveKnobR), g.moveKnobR));
    _wireMoveKnob.position = g.moveCenter;

    /* Dynamic floating LOOK reticle */
    _wireLookRing.bounds = CGRectMake(0, 0, 2 * g.lookRingR, 2 * g.lookRingR);
    set_shape_path(_wireLookRing, make_circle_path(CGPointMake(g.lookRingR, g.lookRingR), g.lookRingR));
    _wireLookKnob.bounds = CGRectMake(0, 0, 2 * g.lookKnobR, 2 * g.lookKnobR);
    set_shape_path(_wireLookKnob, make_circle_path(CGPointMake(g.lookKnobR, g.lookKnobR), g.lookKnobR));

    [CATransaction commit];
}

- (void)arrangeLayout:(HaloDuoLayout)layout folded:(BOOL)folded {
    BOOL wasSeparated = self.duoLayout.separated;
    self.duoLayout = layout;
    self.foldedCover = folded;
    if (wasSeparated != layout.separated) [self reset];
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat scale = MAX(self.window.screen.scale ?: UIScreen.mainScreen.scale, 1.0);
    HaloDSSkinGeometry g = [self computeGeometryForLayout:self.duoLayout];
    self.geom = g;
    if (self.duoLayout.separated) {
        [self.dsSkin configureActive:YES geometry:g scale:scale];
    } else {
        HaloDSSkinGeometry empty;
        memset(&empty, 0, sizeof(empty));
        [self.dsSkin configureActive:NO geometry:empty scale:scale];
    }
    [self layoutWireframe:g scale:scale];
    [self applyStateAndTriggerHaptics:NO];
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    if (self.duoLayout.separated) {
        return CGRectContainsPoint(self.geom.deckRect, point);
    }
    if (self.hardwareConnected) return NO;
    if (self.userHidden) {
        return CGRectContainsPoint(CGRectInset(self.geom.hideRect, -12, -12), point);
    }
    return CGRectContainsPoint(self.bounds, point);
}

/* ---------- Unified dynamic multi-touch engine (DS mode + flat landscape) */

static CGFloat pt_dist(CGPoint a, CGPoint b) {
    return hypot(a.x - b.x, a.y - b.y);
}

- (CGPoint)clampedMoveCenterForPoint:(CGPoint)p {
    HaloDSSkinGeometry g = self.geom;
    CGPoint home = g.moveCenter;
    CGFloat R = g.moveRingR;
    CGFloat maxDrift = R * H_STICK_DRIFT;
    CGFloat dx = p.x - home.x, dy = p.y - home.y, d = hypot(dx, dy);
    if (d > maxDrift && d > 0.001) { dx *= maxDrift / d; dy *= maxDrift / d; }
    CGPoint c = CGPointMake(home.x + dx, home.y + dy);
    CGRect lim = CGRectInset(g.controlsRect, R * 0.45, R * 0.45);
    if (!CGRectIsEmpty(lim)) {
        c.x = MIN(MAX(c.x, CGRectGetMinX(lim)), CGRectGetMaxX(lim));
        c.y = MIN(MAX(c.y, CGRectGetMinY(lim)), CGRectGetMaxY(lim));
    }
    CGFloat dpadGuard = g.dpadCenter.x - g.dpadR - R * 0.35;
    if (dpadGuard > home.x) c.x = MIN(c.x, dpadGuard);
    return c;
}

static uint32_t face_mask_for_point(HaloDSSkinGeometry g, CGPoint p) {
    CGPoint pos[4] = {
        CGPointMake(g.faceCenter.x, g.faceCenter.y + g.faceGap), /* A bottom (Xbox) */
        CGPointMake(g.faceCenter.x + g.faceGap, g.faceCenter.y), /* B right */
        CGPointMake(g.faceCenter.x - g.faceGap, g.faceCenter.y), /* X left */
        CGPointMake(g.faceCenter.x, g.faceCenter.y - g.faceGap), /* Y top */
    };
    uint32_t m = 0;
    CGFloat hitR = MAX(g.faceR * 1.25, 22.0);
    for (int i = 0; i < 4; i++) {
        if (pt_dist(p, pos[i]) <= hitR) m |= (1u << i);
    }
    if (m) return m;
    /* Fallback to nearest button within diamond grab envelope */
    int best = -1;
    CGFloat bestD = g.faceR * 1.55;
    for (int i = 0; i < 4; i++) {
        CGFloat d = pt_dist(p, pos[i]);
        if (d < bestD) { bestD = d; best = i; }
    }
    return best >= 0 ? (1u << best) : 0u;
}

static uint32_t dpad_mask_for_point(HaloDSSkinGeometry g, CGPoint p) {
    CGFloat dx = p.x - g.dpadCenter.x;
    CGFloat dy = p.y - g.dpadCenter.y;
    if (hypot(dx, dy) < g.dpadR * 0.22) return 0;
    CGFloat deg = atan2(dy, dx) * (180.0 / M_PI);
    uint32_t m = 0;
    if (deg > -157.5 && deg < -22.5) m |= (1u << HALO_DS_UP);
    if (deg > 22.5 && deg < 157.5)   m |= (1u << HALO_DS_DOWN);
    if (deg > -67.5 && deg < 67.5)   m |= (1u << HALO_DS_RIGHT);
    if (deg < -112.5 || deg > 112.5) m |= (1u << HALO_DS_LEFT);
    return m;
}

static void eval_stick(CGPoint center, CGFloat ringR, CGPoint p, CGFloat deadFrac, CGFloat fullFrac,
                       float *outX, float *outY, CGPoint *outVisualOffset) {
    CGFloat dx = p.x - center.x;
    CGFloat dy = p.y - center.y;
    CGFloat dist = hypot(dx, dy);
    CGFloat visDist = MIN(dist, ringR);
    if (dist > 0.001) {
        *outVisualOffset = CGPointMake(dx / dist * visDist, dy / dist * visDist);
    } else {
        *outVisualOffset = CGPointZero;
    }
    CGFloat dead = ringR * deadFrac;
    CGFloat full = MAX(ringR * fullFrac, dead + 1.0);
    if (dist <= dead) {
        *outX = 0.0f;
        *outY = 0.0f;
        return;
    }
    CGFloat mag = MIN((dist - dead) / (full - dead), 1.0);
    *outX = (float)(dx / dist * mag);
    *outY = (float)(dy / dist * mag);
}

- (BOOL)hasActiveRole:(HaloTouchRole)role {
    for (int i = 0; i < _slotCount; i++) if (_slots[i].role == role) return YES;
    return NO;
}

- (void)classifyTouch:(UITouch *)touch atPoint:(CGPoint)p intoSlot:(HaloTouchSlot *)slot {
    HaloDSSkinGeometry g = self.geom;
    slot->touch = touch;
    slot->role = HaloTouchNone;
    slot->buttonIndex = -1;
    slot->origin = p;
    slot->point = p;
    slot->prevPoint = p;
    slot->prevStamp = touch.timestamp;
    slot->smoothSpeed = 0.0;

    /* HIDE / SHOW pill always responds when no hardware controller is connected */
    if (!self.hardwareConnected && CGRectContainsPoint(CGRectInset(g.hideRect, -10, -10), p)) {
        slot->role = HaloTouchHide;
        return;
    }
    if (self.effectiveControlsHidden) return;

    /* System pills: START / BACK */
    CGRect pills[2] = { g.startRect, g.backRect };
    int pIds[2] = { HALO_DS_START, HALO_DS_BACK };
    for (int i = 0; i < 2; i++) {
        if (CGRectContainsPoint(CGRectInset(pills[i], -8, -8), p)) {
            slot->role = HaloTouchButton;
            slot->buttonIndex = pIds[i];
            return;
        }
    }

    /* Sculpted teardrop triggers & bumpers: LT / LB / RT / RB */
    const struct { CGPoint c; CGFloat r; int idx; } drops[4] = {
        { g.ltCenter, g.ltR, HALO_DS_LT },
        { g.lbCenter, g.lbR, HALO_DS_LB },
        { g.rtCenter, g.rtR, HALO_DS_RT },
        { g.rbCenter, g.rbR, HALO_DS_RB },
    };
    for (int i = 0; i < 4; i++) {
        if (pt_dist(p, drops[i].c) <= MAX(drops[i].r * 1.45, 24.0)) {
            slot->role = HaloTouchButton;
            slot->buttonIndex = drops[i].idx;
            return;
        }
    }

    /* Circular L3 / R3 buttons */
    if (pt_dist(p, g.lsCenter) <= MAX(g.lsR * 1.4, 22.0)) {
        slot->role = HaloTouchButton;
        slot->buttonIndex = HALO_DS_LS;
        return;
    }
    if (pt_dist(p, g.rsCenter) <= MAX(g.rsR * 1.4, 22.0)) {
        slot->role = HaloTouchButton;
        slot->buttonIndex = HALO_DS_RS;
        return;
    }

    /* Closest normalized match among ABXY diamond, D-pad, and enlarged left MOVE stick */
    CGFloat best = 1.0;
    HaloTouchRole chosen = HaloTouchNone;

    CGFloat fNorm = pt_dist(p, g.faceCenter) / (g.faceGap + MAX(g.faceR * 1.6, 22.0));
    if (fNorm <= best) { best = fNorm; chosen = HaloTouchFace; }

    CGFloat dNorm = pt_dist(p, g.dpadCenter) / MAX(g.dpadR * H_DPAD_GRAB, 22.0);
    if (dNorm < best) { best = dNorm; chosen = HaloTouchDpad; }

    if (![self hasActiveRole:HaloTouchMoveStick]) {
        CGFloat mNorm = pt_dist(p, g.moveCenter) / MAX(g.moveRingR * H_STICK_GRAB, 22.0);
        if (mNorm < best) { best = mNorm; chosen = HaloTouchMoveStick; }
    }

    /* Any empty space on the ENTIRE right half triggers dynamic LOOK swipe aiming! */
    if (chosen == HaloTouchNone && ![self hasActiveRole:HaloTouchLookSwipe] &&
        p.x >= CGRectGetMidX(g.controlsRect) && p.y >= CGRectGetMinY(g.controlsRect)) {
        chosen = HaloTouchLookSwipe;
    }

    /* Any empty space on the left half triggers the dynamic MOVE stick! */
    if (chosen == HaloTouchNone && ![self hasActiveRole:HaloTouchMoveStick] &&
        p.x < CGRectGetMidX(g.controlsRect) && p.y >= CGRectGetMinY(g.controlsRect)) {
        chosen = HaloTouchMoveStick;
    }

    slot->role = chosen;
    if (chosen == HaloTouchMoveStick) {
        slot->origin = [self clampedMoveCenterForPoint:p];
    } else if (chosen == HaloTouchLookSwipe) {
        slot->origin = p;
    }
}

- (void)applyStateAndTriggerHaptics:(BOOL)haptics {
    uint32_t mask = 0;
    float lx = 0, ly = 0, rx = 0, ry = 0;
    CGPoint moveOrigin = self.geom.moveCenter;
    CGPoint moveVis = CGPointZero;
    CGPoint lookOrigin = self.geom.lookCenter;
    CGPoint lookVis = CGPointZero;
    BOOL moveHeld = NO, lookHeld = NO;

    for (int i = 0; i < _slotCount; i++) {
        HaloTouchSlot *s = &_slots[i];
        switch (s->role) {
            case HaloTouchButton:
                if (s->buttonIndex >= 0 && s->buttonIndex < HALO_DS_COUNT) {
                    mask |= (1u << s->buttonIndex);
                }
                break;
            case HaloTouchFace:
                mask |= face_mask_for_point(self.geom, s->point);
                break;
            case HaloTouchDpad:
                mask |= dpad_mask_for_point(self.geom, s->point);
                break;
            case HaloTouchMoveStick:
                moveHeld = YES;
                moveOrigin = s->origin;
                eval_stick(s->origin, self.geom.moveRingR, s->point, H_DEAD, H_FULL, &lx, &ly, &moveVis);
                break;
            case HaloTouchLookSwipe:
                /* Trackpad swipe-to-look emits direct relative mouse motion in touchesMoved + trackball coast;
                   never show a floating look joystick or deflect the virtual right stick. */
                break;
            default:
                break;
        }
    }

    if (haptics && (mask & ~_lastButtonMask) != 0) {
        [self.haptics impactOccurredWithIntensity:0.6];
    }
    _lastButtonMask = mask;

    /* Feed SDL virtual Xbox 360 gamepad */
    button_state(SDL_GAMEPAD_BUTTON_SOUTH,          (mask >> HALO_DS_A) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_EAST,           (mask >> HALO_DS_B) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_WEST,           (mask >> HALO_DS_X) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_NORTH,          (mask >> HALO_DS_Y) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER, (mask >> HALO_DS_RB) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_LEFT_SHOULDER,  (mask >> HALO_DS_LB) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_LEFT_STICK,     (mask >> HALO_DS_LS) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_RIGHT_STICK,    (mask >> HALO_DS_RS) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_START,          (mask >> HALO_DS_START) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_BACK,           (mask >> HALO_DS_BACK) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_DPAD_UP,        (mask >> HALO_DS_UP) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_DPAD_DOWN,      (mask >> HALO_DS_DOWN) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_DPAD_LEFT,      (mask >> HALO_DS_LEFT) & 1u);
    button_state(SDL_GAMEPAD_BUTTON_DPAD_RIGHT,     (mask >> HALO_DS_RIGHT) & 1u);

    axis_state(SDL_GAMEPAD_AXIS_RIGHT_TRIGGER, ((mask >> HALO_DS_RT) & 1u) ? 1.0f : -1.0f);
    axis_state(SDL_GAMEPAD_AXIS_LEFT_TRIGGER,  ((mask >> HALO_DS_LT) & 1u) ? 1.0f : -1.0f);
    axis_state(SDL_GAMEPAD_AXIS_LEFTX, lx);
    axis_state(SDL_GAMEPAD_AXIS_LEFTY, ly);
    axis_state(SDL_GAMEPAD_AXIS_RIGHTX, rx);
    axis_state(SDL_GAMEPAD_AXIS_RIGHTY, ry);

    CGPoint moveShift = CGPointMake(moveOrigin.x - self.geom.moveCenter.x,
                                    moveOrigin.y - self.geom.moveCenter.y);
    BOOL hidden = self.effectiveControlsHidden;

    if (self.duoLayout.separated) {
        [self.dsSkin updateButtons:mask
                  moveCenterOffset:moveShift
                        moveOffset:moveVis moveHeld:moveHeld
                        lookCenter:lookOrigin
                        lookOffset:lookVis lookHeld:lookHeld
                    controlsHidden:hidden];
    } else {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _wireControls.hidden = hidden;
        _wireHide.hidden = self.hardwareConnected;
        CGPoint hc = CGPointMake(CGRectGetMidX(self.geom.hideRect), CGRectGetMidY(self.geom.hideRect));
        CGFloat hr = self.geom.hideRect.size.width * 0.5;
        if (hr > 0.5) {
            set_shape_path(_wireHideIcon, make_eye_icon_path(hc, hr * 0.52, self.userHidden));
        }
        for (int i = 0; i < HALO_DS_COUNT; i++) {
            BOOL on = ((mask >> i) & 1u) != 0;
            _wireBtn[i].fillColor = (on ? w_on : w_idle).CGColor;
            if (i < 12) _wireLbl[i].foregroundColor = (on ? w_textOn : w_text).CGColor;
        }
        _wireMoveRing.position = moveOrigin;
        _wireMoveKnob.position = CGPointMake(moveOrigin.x + moveVis.x, moveOrigin.y + moveVis.y);
        _wireMoveKnob.fillColor = (moveHeld ? w_on : w_idle).CGColor;
        _wireLookRing.hidden = !lookHeld;
        _wireLookKnob.hidden = !lookHeld;
        if (lookHeld) {
            _wireLookRing.position = lookOrigin;
            _wireLookKnob.position = CGPointMake(lookOrigin.x + lookVis.x, lookOrigin.y + lookVis.y);
            _wireLookKnob.fillColor = w_on.CGColor;
        }
        [CATransaction commit];
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    [self.haptics prepare];
    for (UITouch *t in touches) {
        if (_slotCount >= HALO_MAX_TOUCHES) break;
        CGPoint p = [t locationInView:self];
        HaloTouchSlot *s = &_slots[_slotCount++];
        [self classifyTouch:t atPoint:p intoSlot:s];
        if (s->role == HaloTouchLookSwipe) {
            /* Touching down brakes any active trackball flick cleanly on target. */
            [self stopTrackball];
        }
    }
    [self applyStateAndTriggerHaptics:YES];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    for (UITouch *t in touches) {
        for (int i = 0; i < _slotCount; i++) {
            if (_slots[i].touch == t) {
                HaloTouchSlot *s = &_slots[i];
                CGPoint p = [t locationInView:self];
                CGFloat dx = p.x - s->prevPoint.x;
                CGFloat dy = p.y - s->prevPoint.y;
                NSTimeInterval dt = t.timestamp - s->prevStamp;
                s->point = p;
                if (s->role == HaloTouchLookSwipe && !self.effectiveControlsHidden) {
                    double inst = dt > 1e-4 ? hypot(dx, dy) / dt : 0.0;
                    s->smoothSpeed = s->smoothSpeed > 0.0 ? (s->smoothSpeed * 0.65 + inst * 0.35) : inst;
                    float g = kHaloTrackpadLookSpeed * halo_trackpad_gain(s->smoothSpeed);
                    float mx = (float)dx * g;
                    float my = (float)dy * g;
                    push_trackpad_look(mx, my);

                    double velDt = fmin(0.05, fmax(0.004, dt));
                    float vx = mx / (float)velDt;
                    float vy = my / (float)velDt;
                    float mag = hypotf(vx, vy);
                    if (mag > kHaloTrackballMaxVel) {
                        vx *= kHaloTrackballMaxVel / mag;
                        vy *= kHaloTrackballMaxVel / mag;
                    }
                    if (_lastLookMoveAt == 0.0 || (t.timestamp - _lastLookMoveAt) > 0.06) {
                        _trackballVel[0] = vx;
                        _trackballVel[1] = vy;
                    } else {
                        _trackballVel[0] = _trackballVel[0] * 0.45f + vx * 0.55f;
                        _trackballVel[1] = _trackballVel[1] * 0.45f + vy * 0.55f;
                    }
                    _lastLookMoveAt = t.timestamp;
                }
                s->prevPoint = p;
                s->prevStamp = t.timestamp;
                break;
            }
        }
    }
    [self applyStateAndTriggerHaptics:YES];
}

- (void)removeTouches:(NSSet<UITouch *> *)touches cancelled:(BOOL)cancelled {
    BOOL toggleHide = NO;
    for (UITouch *t in touches) {
        for (int i = 0; i < _slotCount; i++) {
            if (_slots[i].touch == t) {
                if (!cancelled && _slots[i].role == HaloTouchHide) {
                    CGPoint p = [t locationInView:self];
                    if (CGRectContainsPoint(CGRectInset(self.geom.hideRect, -12, -12), p)) {
                        toggleHide = YES;
                    }
                } else if (_slots[i].role == HaloTouchLookSwipe) {
                    BOOL recentMove = !cancelled && !self.effectiveControlsHidden &&
                                      _lastLookMoveAt > 0.0 && (t.timestamp - _lastLookMoveAt) <= 0.045;
                    if (recentMove && hypotf(_trackballVel[0], _trackballVel[1]) >= kHaloTrackballMinLaunchVel) {
                        [self startTrackball];
                    } else {
                        [self stopTrackball];
                    }
                }
                _slots[i] = _slots[--_slotCount];
                break;
            }
        }
    }
    if (toggleHide) {
        [self.haptics impactOccurredWithIntensity:0.5];
        [self toggleControls];
    } else {
        [self applyStateAndTriggerHaptics:NO];
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    [self removeTouches:touches cancelled:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    [self removeTouches:touches cancelled:YES];
}
@end

static void notify_hardware_controller_state(BOOL connected) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_controls_view setHardwareControllerConnected:connected];
    });
}

/* ---------- iPhone Duo Container View Controller (splits SDL GL view & DS deck) */

@interface HaloDuoRootView : UIView
@end

@implementation HaloDuoRootView
- (void)updateConstraints {
#if __has_include(<UIKit/UIHingeInteraction.h>)
    if (@available(iOS 27.1, *)) {
        [self reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind
                            options:UIViewReservedRegionQueryOptionsIncludeInactive];
        [self setNeedsLayout];
    }
#endif
    [super updateConstraints];
}
@end

@interface HaloDuoContainerVC : UIViewController
@property (nonatomic, strong) UIViewController *sdlVC;
@property (nonatomic, strong) HaloControls *controls;
@property (nonatomic) BOOL partiallyOpen;
@property (nonatomic) NSInteger hingeStatus;
@property (nonatomic, copy) NSString *layoutLog;
- (instancetype)initWithSDLController:(UIViewController *)sdlVC;
- (void)refreshLayout;
@end

@implementation HaloDuoContainerVC
- (instancetype)initWithSDLController:(UIViewController *)sdlVC {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _sdlVC = sdlVC;
    return self;
}

- (void)loadView {
    HaloDuoRootView *root = [[HaloDuoRootView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    root.backgroundColor = UIColor.blackColor;
    self.view = root;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
#if __has_include(<UIKit/UIHingeInteraction.h>)
    if (@available(iOS 27.1, *)) {
        __weak HaloDuoContainerVC *weakSelf = self;
        [self.view addInteraction:[[UIHingeInteraction alloc] initWithUpdateHandler:^(UIHingeInteraction *interaction, UIHingeInteractionUpdate *update) {
            (void)interaction;
            [weakSelf hingeChanged:update.hinge];
        }]];
    }
#endif
    if (self.sdlVC) {
        [self addChildViewController:self.sdlVC];
        self.sdlVC.view.autoresizingMask = UIViewAutoresizingNone;
        self.sdlVC.view.frame = self.view.bounds;
        [self.view addSubview:self.sdlVC.view];
        [self.sdlVC didMoveToParentViewController:self];
    }
    self.controls = [[HaloControls alloc] initWithFrame:self.view.bounds];
    self.controls.hardwareConnected = (primary_hardware != 0);
    [self.view addSubview:self.controls];
    g_controls_view = self.controls;
}

#if __has_include(<UIKit/UIHingeInteraction.h>)
- (void)hingeChanged:(UIHinge *)hinge API_AVAILABLE(ios(27.1)) {
    NSInteger status = hinge ? hinge.status : UIHingeStatusUnknown;
    BOOL changed = (self.hingeStatus != status);
    self.hingeStatus = status;
    host_ios_set_hinge_status(status);
    self.partiallyOpen = (status == UIHingeStatusPartiallyOpen);
    if (changed) {
        host_logf(HOST_LOG_INFO, "Duo hinge status %ld, angle %.3f", (long)status, hinge.angle);
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
        if (@available(iOS 26.0, *)) [self setNeedsUpdateOfPrefersInterfaceOrientationLocked];
#endif
        if (status == UIHingeStatusClosed) {
            host_ios_require_landscape(self.view.window);
        }
    }
    [self.view setNeedsUpdateConstraints];
    [self.view setNeedsLayout];
}
#endif

- (void)refreshLayout {
    [self.view setNeedsUpdateConstraints];
    [self.view setNeedsLayout];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    if (CGRectIsEmpty(b)) return;

    CGRect division = CGRectNull;
#if __has_include(<UIKit/UIHingeInteraction.h>)
    if (@available(iOS 27.1, *)) {
        for (UIViewReservedRegion *region in [self.view reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind
                                                                     options:UIViewReservedRegionQueryOptionsIncludeInactive]) {
            CGRect candidate = halo_horizontal_division(b, region.frame);
            if (CGRectIsNull(division) && !CGRectIsNull(candidate)) division = candidate;
        }
    }
#endif

    BOOL allowSplit = host_ios_allows_portrait(self.view.window.windowScene);
    BOOL duoPortrait = allowSplit && b.size.height > b.size.width && (self.hingeStatus != 0 || !CGRectIsNull(division));
    UIEdgeInsets gameInsets = halo_game_safe_insets(b, self.view.safeAreaInsets, duoPortrait);
    HaloDuoLayout layout = allowSplit
        ? halo_duo_layout(b, gameInsets, self.partiallyOpen, division)
        : (HaloDuoLayout){ b, b, NO, NO, 0 };
    layout.topSafeOnly = duoPortrait;

    if (self.sdlVC && !CGRectEqualToRect(self.sdlVC.view.frame, layout.game)) {
        self.sdlVC.view.frame = layout.game;
        [self.sdlVC.view setNeedsLayout];
        [self.sdlVC.view layoutIfNeeded];
    }
    self.controls.frame = b;
    [self.controls arrangeLayout:layout folded:(self.hingeStatus == 1)];

    NSString *line = [NSString stringWithFormat:@"%s, hinge %ld%s, game %@, controls %@",
        layout.separated ? "DS split" : "overlay",
        (long)self.hingeStatus, self.partiallyOpen ? " (half open)" : "",
        NSStringFromCGRect(layout.game), NSStringFromCGRect(layout.controls)];
    if (![line isEqualToString:self.layoutLog]) {
        self.layoutLog = line;
        host_logf(HOST_LOG_INFO, "duo layout: %s", line.UTF8String);
    }
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return host_ios_allows_portrait(self.viewIfLoaded.window.windowScene)
        ? UIInterfaceOrientationMaskAll
        : UIInterfaceOrientationMaskLandscape;
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationLandscapeRight;
}

- (BOOL)prefersInterfaceOrientationLocked {
    UIWindowScene *scene = self.viewIfLoaded.window.windowScene;
    if (host_ios_allows_portrait(scene)) return NO;
    return UIInterfaceOrientationIsLandscape(scene.interfaceOrientation);
}

- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }
@end

void host_ios_scene_geometry_changed(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_duo_container refreshLayout];
    });
}

void host_ios_touch_attach(SDL_Window *window) {
    g_sdl_window_id = window ? SDL_GetWindowID(window) : 0;
    UIWindow *native = (__bridge UIWindow *)SDL_GetPointerProperty(
        SDL_GetWindowProperties(window), SDL_PROP_WINDOW_UIKIT_WINDOW_POINTER, NULL);
    if (!native) return;

    /* Retire SDL's temporary launch window before entering the non-returning game loop. */
    for (UIWindow *candidate in native.windowScene.windows) {
        if (candidate != native && [NSStringFromClass(candidate.rootViewController.class) hasPrefix:@"SDLLaunch"]) {
            candidate.hidden = YES;
        }
    }

    UIViewController *sdlVC = native.rootViewController;
    if (![sdlVC isKindOfClass:HaloDuoContainerVC.class]) {
        HaloDuoContainerVC *container = [[HaloDuoContainerVC alloc] initWithSDLController:sdlVC];
        g_duo_container = container;
        native.rootViewController = container;
    } else {
        g_duo_container = (HaloDuoContainerVC *)sdlVC;
    }

    [native makeKeyAndVisible];
    host_ios_require_landscape(native);
    [native layoutIfNeeded];
    host_logf(HOST_LOG_INFO, "Duo DS controls attached, window %.0fx%.0f",
        native.bounds.size.width, native.bounds.size.height);
}
