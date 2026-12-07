/* Generic data-driven iPhone Duo DS-mode controller deck renderer + remote skin pack cache.
   Matches the Switch-port DmDSSkin visual system: clean anodized deck + radial vignette +
   recessed wells, 3D beveled Xbox ABXY / L3 / R3 domes, sculpted teardrop LT / LB / RT / RB
   shoulders, capsule BACK / START pills, circular visibility toggle icon, cross D-pad, and
   label-free thumbstick with dynamic stem. */
#import "HaloDSSkin.h"
#import <CommonCrypto/CommonDigest.h>
#import <CoreText/CoreText.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static NSString *const kHaloSkinDefaultBaseURL = @"https://skins.venivci.com";
static NSString *const kHaloSkinPackID         = @"haloce";
static const int kHaloMinPackVersion           = 2;
static const NSTimeInterval kHaloSkinRevalidateSec = 7.0 * 86400.0;
static const NSTimeInterval kHaloSkinNegativeSec   = 1.0 * 86400.0;

typedef struct {
    CGFloat r, g, b, a;
} HaloRGBA;

static inline HaloRGBA hrgba(uint32_t hex, CGFloat a) {
    return (HaloRGBA){
        ((hex >> 16) & 0xFF) / 255.0,
        ((hex >> 8) & 0xFF) / 255.0,
        (hex & 0xFF) / 255.0,
        a
    };
}

static inline UIColor *hColor(HaloRGBA c) {
    return [UIColor colorWithRed:c.r green:c.g blue:c.b alpha:c.a];
}

typedef struct {
    HaloRGBA wellDark, wellRim;
    HaloRGBA capTop, capMid, capBot;
    HaloRGBA capPressedTop, capPressedBot;
    HaloRGBA capBorder;
    HaloRGBA labelA, labelB, labelX, labelY, labelDefault, labelPressed;
    BOOL usePressedLabelColor;
    BOOL hasFaceRings;
    HaloRGBA ringA, ringB, ringX, ringY;
    BOOL hasFaceGlow;
    HaloRGBA glowA, glowB, glowX, glowY;
    HaloRGBA pressGlow;
    HaloRGBA dpadTop, dpadBot, dpadArrowIdle, dpadArrowOn;
    HaloRGBA stickWellTop, stickWellBot, stickRing;
    HaloRGBA knobTop, knobBot, knobAccent;
    HaloRGBA pillTop, pillBot, pillText;
    HaloRGBA gearBg, gearFg;
    BOOL octagonalGate;
    BOOL compassTicks;
    int compassTickCount;
    HaloRGBA compassTickColor;
    BOOL lightGlossCap;
} HaloThemePalette;

static HaloThemePalette haloDefaultPalette(void) {
    HaloThemePalette p;
    memset(&p, 0, sizeof(p));
    p.wellDark = hrgba(0x090A0D, 0.84);
    p.wellRim = hrgba(0xFFFFFF, 0.20);
    p.capTop = hrgba(0x3A3D47, 1.0);
    p.capMid = hrgba(0x282B33, 1.0);
    p.capBot = hrgba(0x191B21, 1.0);
    p.capPressedTop = hrgba(0x23262E, 1.0);
    p.capPressedBot = hrgba(0x13151A, 1.0);
    p.capBorder = hrgba(0xFFFFFF, 0.28);
    /* Classic Xbox ABXY accents matching Switch-style beveled dark domes */
    p.labelA = hrgba(0x4AE36B, 1.0);
    p.labelB = hrgba(0xF5524A, 1.0);
    p.labelX = hrgba(0x45A8FF, 1.0);
    p.labelY = hrgba(0xFFD23F, 1.0);
    p.labelDefault = hrgba(0xDFE3EC, 1.0);
    p.labelPressed = hrgba(0xFFFFFF, 1.0);
    p.usePressedLabelColor = YES;
    p.hasFaceRings = YES;
    p.ringA = hrgba(0x42D862, 0.82);
    p.ringB = hrgba(0xEE4B44, 0.82);
    p.ringX = hrgba(0x3D9EFF, 0.82);
    p.ringY = hrgba(0xF7C938, 0.82);
    p.hasFaceGlow = YES;
    p.glowA = hrgba(0x42D862, 0.62);
    p.glowB = hrgba(0xEE4B44, 0.62);
    p.glowX = hrgba(0x3D9EFF, 0.62);
    p.glowY = hrgba(0xF7C938, 0.62);
    p.pressGlow = hrgba(0xFFFFFF, 0.34);
    p.dpadTop = hrgba(0x3A3D47, 1.0);
    p.dpadBot = hrgba(0x1D2027, 1.0);
    p.dpadArrowIdle = hrgba(0xFFFFFF, 0.26);
    p.dpadArrowOn = hrgba(0xFFFFFF, 0.92);
    p.stickWellTop = hrgba(0x1A1C22, 1.0);
    p.stickWellBot = hrgba(0x0D0F13, 1.0);
    p.stickRing = hrgba(0xFFFFFF, 0.32);
    p.knobTop = hrgba(0x4E5360, 1.0);
    p.knobBot = hrgba(0x22252D, 1.0);
    p.knobAccent = hrgba(0xFFFFFF, 0.28);
    p.pillTop = hrgba(0x333640, 1.0);
    p.pillBot = hrgba(0x1B1D24, 1.0);
    p.pillText = hrgba(0xE2E6F0, 1.0);
    p.gearBg = hrgba(0x2A2D35, 1.0);
    p.gearFg = hrgba(0xEFF2F8, 1.0);
    return p;
}

/* ---- JSON Parsing Helpers ---- */
static BOOL parseColorVal(id val, HaloRGBA *out) {
    if (![val isKindOfClass:[NSArray class]]) return NO;
    NSArray *arr = (NSArray *)val;
    if (arr.count < 1 || ![arr[0] isKindOfClass:[NSString class]]) return NO;
    NSString *hexStr = (NSString *)arr[0];
    if ([hexStr hasPrefix:@"#"]) hexStr = [hexStr substringFromIndex:1];
    if (hexStr.length != 6) return NO;
    unsigned int hex = 0;
    if (![[NSScanner scannerWithString:hexStr] scanHexInt:&hex]) return NO;
    CGFloat alpha = (arr.count >= 2 && [arr[1] respondsToSelector:@selector(doubleValue)]) ? [arr[1] doubleValue] : 1.0;
    *out = hrgba((uint32_t)hex, MAX(0.0, MIN(1.0, alpha)));
    return YES;
}

static BOOL parseBoolVal(NSDictionary *dict, NSString *key, BOOL fallback) {
    id v = dict[key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : fallback;
}

static int parseIntVal(NSDictionary *dict, NSString *key, int fallback) {
    id v = dict[key];
    return [v respondsToSelector:@selector(intValue)] ? [v intValue] : fallback;
}

static CGFloat parseFloatVal(NSDictionary *dict, NSString *key, CGFloat fallback) {
    id v = dict[key];
    return [v respondsToSelector:@selector(doubleValue)] ? (CGFloat)[v doubleValue] : fallback;
}

static HaloThemePalette paletteFromDict(NSDictionary *dict) {
    HaloThemePalette p = haloDefaultPalette();
    if (![dict isKindOfClass:[NSDictionary class]]) return p;
    parseColorVal(dict[@"wellDark"], &p.wellDark);
    parseColorVal(dict[@"wellRim"], &p.wellRim);
    parseColorVal(dict[@"capTop"], &p.capTop);
    parseColorVal(dict[@"capMid"], &p.capMid);
    parseColorVal(dict[@"capBot"], &p.capBot);
    parseColorVal(dict[@"capPressedTop"], &p.capPressedTop);
    parseColorVal(dict[@"capPressedBot"], &p.capPressedBot);
    parseColorVal(dict[@"capBorder"], &p.capBorder);
    parseColorVal(dict[@"labelA"], &p.labelA);
    parseColorVal(dict[@"labelB"], &p.labelB);
    parseColorVal(dict[@"labelX"], &p.labelX);
    parseColorVal(dict[@"labelY"], &p.labelY);
    parseColorVal(dict[@"labelDefault"], &p.labelDefault);
    parseColorVal(dict[@"labelPressed"], &p.labelPressed);
    p.usePressedLabelColor = parseBoolVal(dict, @"usePressedLabelColor", p.usePressedLabelColor);
    p.hasFaceRings = parseBoolVal(dict, @"hasFaceRings", p.hasFaceRings);
    parseColorVal(dict[@"ringA"], &p.ringA);
    parseColorVal(dict[@"ringB"], &p.ringB);
    parseColorVal(dict[@"ringX"], &p.ringX);
    parseColorVal(dict[@"ringY"], &p.ringY);
    p.hasFaceGlow = parseBoolVal(dict, @"hasFaceGlow", p.hasFaceGlow);
    parseColorVal(dict[@"glowA"], &p.glowA);
    parseColorVal(dict[@"glowB"], &p.glowB);
    parseColorVal(dict[@"glowX"], &p.glowX);
    parseColorVal(dict[@"glowY"], &p.glowY);
    parseColorVal(dict[@"pressGlow"], &p.pressGlow);
    parseColorVal(dict[@"dpadTop"], &p.dpadTop);
    parseColorVal(dict[@"dpadBot"], &p.dpadBot);
    parseColorVal(dict[@"dpadArrowIdle"], &p.dpadArrowIdle);
    parseColorVal(dict[@"dpadArrowOn"], &p.dpadArrowOn);
    parseColorVal(dict[@"stickWellTop"], &p.stickWellTop);
    parseColorVal(dict[@"stickWellBot"], &p.stickWellBot);
    parseColorVal(dict[@"stickRing"], &p.stickRing);
    parseColorVal(dict[@"knobTop"], &p.knobTop);
    parseColorVal(dict[@"knobBot"], &p.knobBot);
    parseColorVal(dict[@"knobAccent"], &p.knobAccent);
    parseColorVal(dict[@"pillTop"], &p.pillTop);
    parseColorVal(dict[@"pillBot"], &p.pillBot);
    parseColorVal(dict[@"pillText"], &p.pillText);
    parseColorVal(dict[@"gearBg"], &p.gearBg);
    parseColorVal(dict[@"gearFg"], &p.gearFg);
    p.octagonalGate = parseBoolVal(dict, @"octagonalGate", p.octagonalGate);
    p.compassTicks = parseBoolVal(dict, @"compassTicks", p.compassTicks);
    p.compassTickCount = parseIntVal(dict, @"compassTickCount", p.compassTickCount);
    parseColorVal(dict[@"compassTickColor"], &p.compassTickColor);
    p.lightGlossCap = parseBoolVal(dict, @"lightGlossCap", p.lightGlossCap);
    return p;
}

/* ---- SHA-256 & Cache Helpers ---- */
static NSString *halo_sha256_hex(NSData *data) {
    if (!data) return @"";
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static NSString *halo_skin_base_url(void) {
    const char *env = getenv("DM_SKIN_BASE_URL");
    if (env && env[0]) {
        NSString *s = [[NSString stringWithUTF8String:env] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        while ([s hasSuffix:@"/"]) s = [s substringToIndex:s.length - 1];
        if (s.length) return s;
    }
    NSString *pref = [[NSUserDefaults standardUserDefaults] stringForKey:@"DmSkinBaseURL"];
    if (pref.length) {
        NSString *s = [pref stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        while ([s hasSuffix:@"/"]) s = [s substringToIndex:s.length - 1];
        if (s.length) return s;
    }
    return kHaloSkinDefaultBaseURL;
}

static BOOL halo_skin_remote_enabled(void) {
    const char *env = getenv("DM_SKIN_REMOTE");
    if (env && !strcmp(env, "0")) return NO;
    return YES;
}

static NSURL *halo_skin_cache_dir(void) {
    NSArray<NSURL *> *urls = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask];
    NSURL *base = urls.firstObject ?: [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *dir = [[base URLByAppendingPathComponent:@"GamepadSkins" isDirectory:YES]
                        URLByAppendingPathComponent:kHaloSkinPackID isDirectory:YES];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir.path]) {
        [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
        [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    }
    NSURL *assetsDir = [dir URLByAppendingPathComponent:@"assets" isDirectory:YES];
    if (![fm fileExistsAtPath:assetsDir.path]) {
        [fm createDirectoryAtURL:assetsDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    return dir;
}

static NSURL *halo_resolve_url(NSString *baseStr, NSString *rel) {
    if (![rel isKindOfClass:[NSString class]] || !rel.length) return nil;
    if ([rel hasPrefix:@"https://"] || [rel hasPrefix:@"http://"]) return [NSURL URLWithString:rel];
    if ([rel hasPrefix:@"/"]) return [NSURL URLWithString:[baseStr stringByAppendingString:rel]];
    return [NSURL URLWithString:[NSString stringWithFormat:@"%@/%@", baseStr, rel]];
}

/* ---- CoreGraphics Helpers (exact DmDSSkin parity) ---- */
static void fillLinearGrad(CGContextRef ctx, CGPoint a, CGPoint b, const HaloRGBA *colors, const CGFloat *locs, size_t n) {
    if (n < 2) return;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGFloat *comps = (CGFloat *)malloc(sizeof(CGFloat) * 4 * n);
    for (size_t i = 0; i < n; i++) {
        comps[i * 4 + 0] = colors[i].r;
        comps[i * 4 + 1] = colors[i].g;
        comps[i * 4 + 2] = colors[i].b;
        comps[i * 4 + 3] = colors[i].a;
    }
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, locs, n);
    CGContextDrawLinearGradient(ctx, g, a, b, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g);
    free(comps);
    CGColorSpaceRelease(cs);
}

static void fillRadialGrad(CGContextRef ctx, CGPoint c0, CGFloat r0, CGPoint c1, CGFloat r1, const HaloRGBA *colors, const CGFloat *locs, size_t n) {
    if (n < 2) return;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGFloat *comps = (CGFloat *)malloc(sizeof(CGFloat) * 4 * n);
    for (size_t i = 0; i < n; i++) {
        comps[i * 4 + 0] = colors[i].r;
        comps[i * 4 + 1] = colors[i].g;
        comps[i * 4 + 2] = colors[i].b;
        comps[i * 4 + 3] = colors[i].a;
    }
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, locs, n);
    CGContextDrawRadialGradient(ctx, g, c0, r0, c1, r1, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g);
    free(comps);
    CGColorSpaceRelease(cs);
}

static CGPathRef createDropPath(CGPoint c, CGFloat r, CGFloat tipAngle, CGFloat round) {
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

static CGPathRef createDpadCrossPath(CGPoint c, CGFloat R, CGFloat armW, CGFloat rCorner) {
    CGFloat a = armW, b = R;
    const CGPoint pts[12] = {
        {-a, -b}, {a, -b}, {a, -a}, {b, -a}, {b, a}, {a, a},
        {a, b}, {-a, b}, {-a, a}, {-b, a}, {-b, -a}, {-a, -a}
    };
    CGMutablePathRef p = CGPathCreateMutable();
    for (int i = 0; i < 12; i++) {
        CGPoint prev = pts[(i + 11) % 12];
        CGPoint curr = pts[i];
        CGPoint next = pts[(i + 1) % 12];
        BOOL isOuter = (fabs(curr.x) >= b - 0.01 || fabs(curr.y) >= b - 0.01);
        CGFloat rad = isOuter ? rCorner : rCorner * 0.45;
        if (i == 0) CGPathMoveToPoint(p, NULL, c.x + (prev.x + curr.x) * 0.5, c.y + (prev.y + curr.y) * 0.5);
        CGPathAddArcToPoint(p, NULL, c.x + curr.x, c.y + curr.y, c.x + next.x, c.y + next.y, rad);
    }
    CGPathCloseSubpath(p);
    return p;
}

static CGPathRef createOctagonPath(CGPoint c, CGFloat R) {
    CGMutablePathRef p = CGPathCreateMutable();
    for (int i = 0; i < 8; i++) {
        CGFloat a = (i * M_PI / 4.0) + (M_PI / 8.0);
        CGFloat x = c.x + cos(a) * R, y = c.y + sin(a) * R;
        if (i == 0) CGPathMoveToPoint(p, NULL, x, y);
        else CGPathAddLineToPoint(p, NULL, x, y);
    }
    CGPathCloseSubpath(p);
    return p;
}

static void drawCenteredText(NSString *text, CGPoint center, CGFloat fontSize, UIColor *color) {
    if (!text.length) return;
    UIFont *font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightBold];
    NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color };
    CGSize sz = [text sizeWithAttributes:attrs];
    [text drawAtPoint:CGPointMake(center.x - sz.width * 0.5, center.y - sz.height * 0.5) withAttributes:attrs];
}

/* Clean eye / eye-slash icon for the circular center hide/show button (matches Switch gear button) */
static void drawEyeGlyph(CGContextRef ctx, CGPoint c, CGFloat r, UIColor *fg, BOOL slashed) {
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, c.x, c.y);
    CGContextSetStrokeColorWithColor(ctx, fg.CGColor);
    CGContextSetFillColorWithColor(ctx, fg.CGColor);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    CGFloat w = r * 1.05;
    CGFloat h = r * 0.72;
    CGContextSetLineWidth(ctx, MAX(1.5, r * 0.16));
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, -w, 0);
    CGContextAddQuadCurveToPoint(ctx, 0, -h, w, 0);
    CGContextAddQuadCurveToPoint(ctx, 0, h, -w, 0);
    CGContextClosePath(ctx);
    CGContextStrokePath(ctx);

    CGFloat pr = r * 0.30;
    CGContextFillEllipseInRect(ctx, CGRectMake(-pr, -pr, pr * 2.0, pr * 2.0));

    if (slashed) {
        CGContextSetLineWidth(ctx, MAX(1.8, r * 0.18));
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, -r * 0.85, r * 0.72);
        CGContextAddLineToPoint(ctx, r * 0.85, -r * 0.72);
        CGContextStrokePath(ctx);
    }
    CGContextRestoreGState(ctx);
}

static void drawImageCover(UIImage *img, CGRect rect, CGBlendMode blend, CGFloat alpha) {
    if (!img || img.size.width <= 0 || img.size.height <= 0) return;
    CGFloat ir = img.size.width / img.size.height;
    CGFloat tr = rect.size.width / rect.size.height;
    CGRect dst = rect;
    if (ir > tr) {
        CGFloat w = rect.size.height * ir;
        dst = CGRectMake(CGRectGetMidX(rect) - w * 0.5, rect.origin.y, w, rect.size.height);
    } else {
        CGFloat h = rect.size.width / ir;
        dst = CGRectMake(rect.origin.x, CGRectGetMidY(rect) - h * 0.5, rect.size.width, h);
    }
    [img drawInRect:dst blendMode:blend alpha:alpha];
}

static BOOL geomNearlyEqual(HaloDSSkinGeometry a, HaloDSSkinGeometry b) {
    return fabs(a.unit - b.unit) < 0.001 &&
           CGRectEqualToRect(a.deckRect, b.deckRect) &&
           CGRectEqualToRect(a.controlsRect, b.controlsRect) &&
           CGPointEqualToPoint(a.faceCenter, b.faceCenter) &&
           fabs(a.faceR - b.faceR) < 0.01 &&
           CGPointEqualToPoint(a.moveCenter, b.moveCenter) &&
           CGPointEqualToPoint(a.dpadCenter, b.dpadCenter) &&
           a.hideControls == b.hideControls;
}

@implementation HaloDSSkin {
    HaloThemePalette _pal;
    NSDictionary *_backdropSpec;
    NSDictionary<NSString *, UIImage *> *_layerImages;

    HaloDSSkinGeometry _geom;
    BOOL _hasGeom;
    CGFloat _scale;

    CALayer *_root;
    CALayer *_backdropLayer;
    CALayer *_controlsRoot;
    CALayer *_btnLayer[12];  /* A..BACK */
    UIImage *_btnIdle[12];
    UIImage *_btnDown[12];

    CALayer *_hideLayer;
    UIImage *_hideIdle;
    UIImage *_hideHidden;

    CALayer *_dpadLayer;
    UIImage *_dpadSprites[16]; /* 4-bit direction mask */

    CALayer *_moveWell;
    UIImage *_moveWellImg;
    CAShapeLayer *_moveStemLayer;
    CALayer *_moveKnob;
    UIImage *_moveKnobIdle;
    UIImage *_moveKnobHeld;

    CALayer *_lookWell;
    UIImage *_lookWellImg;
    CAShapeLayer *_lookStemLayer;
    CALayer *_lookKnob;
    UIImage *_lookKnobIdle;
    UIImage *_lookKnobHeld;

    uint32_t _lastButtons;
    BOOL _lastMoveHeld;
    BOOL _lastLookHeld;
    BOOL _lastHidden;
    BOOL _stateInitialized;
}

- (instancetype)init {
    if ((self = [super init])) {
        _pal = haloDefaultPalette();
        _backdropSpec = nil;
        _layerImages = @{};

        _root = [CALayer layer];
        _root.hidden = YES;

        _backdropLayer = [CALayer layer];
        [_root addSublayer:_backdropLayer];

        _controlsRoot = [CALayer layer];
        [_root addSublayer:_controlsRoot];

        _moveWell = [CALayer layer];
        [_controlsRoot addSublayer:_moveWell];

        _moveStemLayer = [CAShapeLayer layer];
        _moveStemLayer.strokeColor = [UIColor colorWithWhite:0 alpha:0.52].CGColor;
        _moveStemLayer.lineCap = kCALineCapRound;
        _moveStemLayer.fillColor = nil;
        [_controlsRoot addSublayer:_moveStemLayer];

        _moveKnob = [CALayer layer];
        [_controlsRoot addSublayer:_moveKnob];

        _lookWell = [CALayer layer];
        _lookWell.hidden = YES;
        _lookWell.opacity = 0.72f;
        [_controlsRoot addSublayer:_lookWell];

        _lookStemLayer = [CAShapeLayer layer];
        _lookStemLayer.strokeColor = [UIColor colorWithWhite:0 alpha:0.42].CGColor;
        _lookStemLayer.lineCap = kCALineCapRound;
        _lookStemLayer.fillColor = nil;
        _lookStemLayer.hidden = YES;
        [_controlsRoot addSublayer:_lookStemLayer];

        _lookKnob = [CALayer layer];
        _lookKnob.hidden = YES;
        _lookKnob.opacity = 0.85f;
        [_controlsRoot addSublayer:_lookKnob];

        _dpadLayer = [CALayer layer];
        [_controlsRoot addSublayer:_dpadLayer];

        for (int i = 0; i < 12; i++) {
            _btnLayer[i] = [CALayer layer];
            [_controlsRoot addSublayer:_btnLayer[i]];
        }

        _hideLayer = [CALayer layer];
        [_root addSublayer:_hideLayer];

        [self loadCachedSkinPackAndRefresh];
    }
    return self;
}

- (CALayer *)rootLayer { return _root; }

- (void)attachToLayer:(CALayer *)parentLayer {
    if (_root.superlayer != parentLayer) {
        [parentLayer insertSublayer:_root atIndex:0];
    }
}

/* ---- Local Cache & Background Remote Fetch (DmDSSkin v2 schema) ---- */
- (BOOL)applyPackManifest:(NSDictionary *)manifest cacheDir:(NSURL *)cacheDir {
    if (![manifest isKindOfClass:[NSDictionary class]]) return NO;
    if (parseIntVal(manifest, @"schema", 0) != 1) return NO;
    if (parseIntVal(manifest, @"version", 0) < kHaloMinPackVersion) return NO;

    NSDictionary *backdrop = [manifest[@"backdrop"] isKindOfClass:[NSDictionary class]] ? manifest[@"backdrop"] : nil;
    if (!backdrop) return NO;

    NSArray *layers = [backdrop[@"layers"] isKindOfClass:[NSArray class]] ? backdrop[@"layers"] : nil;
    NSURL *assetsDir = [cacheDir URLByAppendingPathComponent:@"assets" isDirectory:YES];

    NSMutableDictionary<NSString *, UIImage *> *loaded = [NSMutableDictionary dictionary];
    for (id item in layers) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *key = [item[@"key"] isKindOfClass:[NSString class]] ? item[@"key"] : nil;
        NSDictionary *asset = [item[@"asset"] isKindOfClass:[NSDictionary class]] ? item[@"asset"] : nil;
        NSString *sha = [asset[@"sha256"] isKindOfClass:[NSString class]] ? [asset[@"sha256"] lowercaseString] : nil;
        if (!key.length || sha.length != 64) continue;
        NSURL *fileURL = [assetsDir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.webp", sha]];
        UIImage *img = [UIImage imageWithContentsOfFile:fileURL.path];
        if (!img) return NO;
        loaded[key] = img;
    }

    _pal = paletteFromDict(manifest[@"palette"]);
    _backdropSpec = [backdrop copy];
    _layerImages = [loaded copy];
    return YES;
}

- (void)writeHaloMeta:(NSURL *)metaURL etag:(NSString * _Nullable)etag notFound:(BOOL)notFound {
    NSMutableDictionary *m = [@{
        @"fetchedAt": @([[NSDate date] timeIntervalSince1970]),
        @"notFound": @(notFound),
    } mutableCopy];
    if (etag.length) m[@"etag"] = etag;
    NSData *d = [NSJSONSerialization dataWithJSONObject:m options:0 error:nil];
    if (d) [d writeToURL:metaURL atomically:YES];
}

- (void)loadCachedSkinPackAndRefresh {
    NSURL *cacheDir = halo_skin_cache_dir();
    NSURL *skinURL = [cacheDir URLByAppendingPathComponent:@"skin.json"];
    NSURL *metaURL = [cacheDir URLByAppendingPathComponent:@"meta.json"];

    NSDictionary *meta = nil;
    NSData *metaData = [NSData dataWithContentsOfURL:metaURL];
    if (metaData) {
        id parsed = [NSJSONSerialization JSONObjectWithData:metaData options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) meta = parsed;
    }

    BOOL hasLocalPack = NO;
    NSData *skinData = [NSData dataWithContentsOfURL:skinURL];
    if (skinData) {
        id parsed = [NSJSONSerialization JSONObjectWithData:skinData options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            hasLocalPack = [self applyPackManifest:parsed cacheDir:cacheDir];
        }
    }

    if (!halo_skin_remote_enabled()) return;

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval fetchedAt = [meta[@"fetchedAt"] respondsToSelector:@selector(doubleValue)] ? [meta[@"fetchedAt"] doubleValue] : 0.0;
    BOOL notFound = [meta[@"notFound"] respondsToSelector:@selector(boolValue)] ? [meta[@"notFound"] boolValue] : NO;
    NSString *etag = [meta[@"etag"] isKindOfClass:[NSString class]] ? meta[@"etag"] : nil;

    if (hasLocalPack && (now - fetchedAt) < kHaloSkinRevalidateSec) return;
    if (!hasLocalPack && notFound && (now - fetchedAt) < kHaloSkinNegativeSec) return;

    [self fetchRemotePackWithCacheDir:cacheDir existingETag:(hasLocalPack ? etag : nil)];
}

- (void)fetchRemotePackWithCacheDir:(NSURL *)cacheDir existingETag:(NSString * _Nullable)existingETag {
    NSString *baseStr = halo_skin_base_url();
    NSURL *manifestURL = [NSURL URLWithString:[NSString stringWithFormat:@"%@/v1/packs/%@/skin.json", baseStr, kHaloSkinPackID]];
    if (!manifestURL) return;

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = 10.0;
    cfg.timeoutIntervalForResource = 25.0;
    cfg.waitsForConnectivity = NO;
    cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:manifestURL];
    req.HTTPMethod = @"GET";
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (existingETag.length) [req setValue:existingETag forHTTPHeaderField:@"If-None-Match"];

    NSURL *skinURL = [cacheDir URLByAppendingPathComponent:@"skin.json"];
    NSURL *metaURL = [cacheDir URLByAppendingPathComponent:@"meta.json"];
    NSURL *assetsDir = [cacheDir URLByAppendingPathComponent:@"assets" isDirectory:YES];

    __weak typeof(self) weakSelf = self;
    [[session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)resp : nil;
        if (err || !http) { [session finishTasksAndInvalidate]; return; }
        NSString *newETag = http.allHeaderFields[@"ETag"] ?: http.allHeaderFields[@"etag"] ?: existingETag;
        if (http.statusCode == 304) { [weakSelf writeHaloMeta:metaURL etag:newETag notFound:NO]; [session finishTasksAndInvalidate]; return; }
        if (http.statusCode == 404) { [weakSelf writeHaloMeta:metaURL etag:nil notFound:YES]; [session finishTasksAndInvalidate]; return; }
        if (http.statusCode != 200 || data.length == 0) { [session finishTasksAndInvalidate]; return; }

        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![parsed isKindOfClass:[NSDictionary class]] ||
            parseIntVal(parsed, @"schema", 0) != 1 ||
            parseIntVal(parsed, @"version", 0) < kHaloMinPackVersion) {
            [session finishTasksAndInvalidate];
            return;
        }
        NSDictionary *manifest = (NSDictionary *)parsed;
        NSDictionary *backdrop = [manifest[@"backdrop"] isKindOfClass:[NSDictionary class]] ? manifest[@"backdrop"] : nil;
        NSArray *layers = [backdrop[@"layers"] isKindOfClass:[NSArray class]] ? backdrop[@"layers"] : nil;

        dispatch_group_t group = dispatch_group_create();
        __block BOOL allOK = YES;
        NSFileManager *fm = [NSFileManager defaultManager];

        for (id item in layers) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *asset = [item[@"asset"] isKindOfClass:[NSDictionary class]] ? item[@"asset"] : nil;
            NSString *urlStr = [asset[@"url"] isKindOfClass:[NSString class]] ? asset[@"url"] : nil;
            NSString *sha = [asset[@"sha256"] isKindOfClass:[NSString class]] ? [asset[@"sha256"] lowercaseString] : nil;
            if (!urlStr.length || sha.length != 64) continue;

            NSURL *dst = [assetsDir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.webp", sha]];
            if ([fm fileExistsAtPath:dst.path]) {
                NSData *existing = [NSData dataWithContentsOfURL:dst];
                if (existing && [halo_sha256_hex(existing) isEqualToString:sha]) continue;
            }

            NSURL *assetURL = halo_resolve_url(baseStr, urlStr);
            if (!assetURL) { allOK = NO; continue; }

            dispatch_group_enter(group);
            [[session dataTaskWithURL:assetURL completionHandler:^(NSData *aData, NSURLResponse *aResp, NSError *aErr) {
                NSHTTPURLResponse *aHttp = [aResp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)aResp : nil;
                if (!aErr && aHttp && aHttp.statusCode == 200 && aData.length > 0 && [halo_sha256_hex(aData) isEqualToString:sha]) {
                    if (![aData writeToURL:dst atomically:YES]) allOK = NO;
                } else {
                    allOK = NO;
                }
                dispatch_group_leave(group);
            }] resume];
        }

        dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            [session finishTasksAndInvalidate];
            if (!allOK) return;
            if (![data writeToURL:skinURL atomically:YES]) return;
            [weakSelf writeHaloMeta:metaURL etag:newETag notFound:NO];

            dispatch_async(dispatch_get_main_queue(), ^{
                HaloDSSkin *s = weakSelf;
                if (!s) return;
                if ([s applyPackManifest:manifest cacheDir:cacheDir] && s->_hasGeom) {
                    CATransition *fade = [CATransition animation];
                    fade.type = kCATransitionFade;
                    fade.duration = 0.22;
                    [s->_root addAnimation:fade forKey:@"haloSkinSwap"];
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    [s rebuildAllAssets];
                    s->_stateInitialized = NO;
                    [CATransaction commit];
                }
            });
        });
    }] resume];
}

/* ---- Geometry Helpers ---- */
- (CGPoint)facePoint:(int)b {
    CGPoint c = _geom.faceCenter;
    CGFloat g = _geom.faceGap;
    switch (b) {
        case HALO_DS_A: return CGPointMake(c.x, c.y + g); /* A bottom (Xbox) */
        case HALO_DS_B: return CGPointMake(c.x + g, c.y); /* B right */
        case HALO_DS_X: return CGPointMake(c.x - g, c.y); /* X left */
        default:        return CGPointMake(c.x, c.y - g); /* Y top */
    }
}

/* ---- Data-driven Backdrop Renderer (exact DmDSSkin visual pipeline) ---- */
- (void)drawArtworkLayers:(NSArray *)layers
            underVignette:(BOOL)underVignette
                      ctx:(CGContextRef)ctx
                     full:(CGRect)full
                     ctrl:(CGRect)ctrl
             ctrlTopLocal:(CGFloat)ctrlTopLocal
                    heroY:(CGFloat)heroY
                        u:(CGFloat)u {
    CGFloat w = full.size.width, h = full.size.height, cx = w * 0.5;
    for (id item in layers) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *spec = (NSDictionary *)item;
        BOOL isUnder = parseBoolVal(spec, @"underVignette", NO);
        if (isUnder != underVignette) continue;

        NSString *key = [spec[@"key"] isKindOfClass:[NSString class]] ? spec[@"key"] : nil;
        UIImage *img = key ? _layerImages[key] : nil;
        if (!img) continue;

        NSString *mode = [spec[@"mode"] isKindOfClass:[NSString class]] ? spec[@"mode"] : @"cover";
        CGFloat alpha = parseFloatVal(spec, @"alpha", 1.0);
        NSString *blendStr = [spec[@"blend"] isKindOfClass:[NSString class]] ? spec[@"blend"] : @"normal";
        CGBlendMode blend = [blendStr isEqualToString:@"softLight"] ? kCGBlendModeSoftLight : kCGBlendModeNormal;

        HaloRGBA haloColor;
        if (parseColorVal(spec[@"haloColor"], &haloColor)) {
            CGFloat hr = parseFloatVal(spec, @"haloRadiusU", 130.0) * u;
            CGFloat offY = parseFloatVal(spec, @"offsetYU", 0.0) * u;
            CGPoint hc = CGPointMake(cx, heroY + offY);
            const HaloRGBA hCols[3] = {
                haloColor,
                (HaloRGBA){ haloColor.r, haloColor.g, haloColor.b, haloColor.a * 0.28 },
                (HaloRGBA){ haloColor.r, haloColor.g, haloColor.b, 0.0 }
            };
            const CGFloat hLocs[3] = { 0.0, 0.55, 1.0 };
            fillRadialGrad(ctx, hc, 8.0 * u, hc, hr, hCols, hLocs, 3);
        }

        CGContextSaveGState(ctx);
        HaloRGBA shadowCol;
        if (parseColorVal(spec[@"shadowColor"], &shadowCol)) {
            CGFloat blur = parseFloatVal(spec, @"shadowBlurU", 12.0) * u;
            CGContextSetShadowWithColor(ctx, CGSizeZero, blur, hColor(shadowCol).CGColor);
        }

        if ([mode isEqualToString:@"cover"]) {
            drawImageCover(img, full, blend, alpha);
        } else if ([mode isEqualToString:@"rect_norm"]) {
            NSArray *r = [spec[@"rect"] isKindOfClass:[NSArray class]] ? spec[@"rect"] : nil;
            if (r.count == 4) {
                CGRect dst = CGRectMake([r[0] doubleValue] * w, [r[1] doubleValue] * h,
                                        [r[2] doubleValue] * w, [r[3] doubleValue] * h);
                [img drawInRect:dst blendMode:blend alpha:alpha];
            }
        } else if ([mode isEqualToString:@"hero_square"]) {
            CGFloat sz = parseFloatVal(spec, @"sizeU", 176.0) * u;
            CGFloat offY = parseFloatVal(spec, @"offsetYU", 0.0) * u;
            [img drawInRect:CGRectMake(cx - sz * 0.5, heroY + offY - sz * 0.5, sz, sz) blendMode:blend alpha:alpha];
        } else if ([mode isEqualToString:@"hero_aspect"]) {
            CGFloat ew = parseFloatVal(spec, @"widthU", 190.0) * u;
            CGFloat eh = ew * (img.size.height / MAX(1.0, img.size.width));
            CGFloat offY = parseFloatVal(spec, @"offsetYU", 0.0) * u;
            [img drawInRect:CGRectMake(cx - ew * 0.5, heroY + offY - eh * 0.5, ew, eh) blendMode:blend alpha:alpha];
        } else if ([mode isEqualToString:@"center_min_frac"]) {
            CGFloat s = MIN(w, h) * parseFloatVal(spec, @"minFrac", 0.65);
            CGFloat offX = parseFloatVal(spec, @"offsetXU", 0.0) * u;
            CGFloat cyFrac = parseFloatVal(spec, @"ctrlYFrac", 0.44);
            CGPoint sc = CGPointMake(cx + offX, ctrlTopLocal + ctrl.size.height * cyFrac);
            [img drawInRect:CGRectMake(sc.x - s * 0.5, sc.y - s * 0.5, s, s) blendMode:blend alpha:alpha];
        }
        CGContextRestoreGState(ctx);
    }
}

- (UIImage *)renderBackdropImage {
    CGRect deck = _geom.deckRect;
    CGRect ctrl = _geom.controlsRect;
    CGFloat w = deck.size.width, h = deck.size.height;
    CGFloat u = _geom.unit;
    CGFloat ox = deck.origin.x, oy = deck.origin.y;
    CGFloat cx = w * 0.5;
    CGFloat ctrlTopLocal = ctrl.origin.y - oy;
    CGFloat heroY = ctrlTopLocal + ctrl.size.height * 0.42;

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = _scale;
    fmt.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(w, h) format:fmt];

    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        CGRect full = CGRectMake(0, 0, w, h);

        /* 1. Clean anodized vertical gradient (zero vertical side bars, zero scanlines, zero bolts) */
        NSArray *gradArr = [_backdropSpec[@"gradient"] isKindOfClass:[NSArray class]] ? _backdropSpec[@"gradient"] : nil;
        if (gradArr.count >= 2 && gradArr.count <= 8) {
            HaloRGBA cols[8];
            CGFloat locs[8];
            size_t count = 0;
            for (id s in gradArr) {
                if (![s isKindOfClass:[NSDictionary class]]) continue;
                HaloRGBA col;
                if (parseColorVal(s[@"color"], &col)) {
                    cols[count] = col;
                    locs[count] = parseFloatVal(s, @"pos", (CGFloat)count / MAX(1, (int)gradArr.count - 1));
                    count++;
                }
            }
            if (count >= 2) {
                fillLinearGrad(ctx, CGPointMake(0, 0), CGPointMake(0, h), cols, locs, count);
            }
        } else {
            const HaloRGBA cols[3] = { hrgba(0x25272D, 1), hrgba(0x1C1E23, 1), hrgba(0x13151A, 1) };
            const CGFloat locs[3] = { 0.0, 0.5, 1.0 };
            fillLinearGrad(ctx, CGPointMake(0, 0), CGPointMake(0, h), cols, locs, 3);
        }

        NSArray *layers = [_backdropSpec[@"layers"] isKindOfClass:[NSArray class]] ? _backdropSpec[@"layers"] : nil;
        if (layers.count) {
            [self drawArtworkLayers:layers underVignette:YES ctx:ctx full:full ctrl:ctrl ctrlTopLocal:ctrlTopLocal heroY:heroY u:u];
        }

        /* Subtle radial vignette */
        NSDictionary *vig = [_backdropSpec[@"vignette"] isKindOfClass:[NSDictionary class]] ? _backdropSpec[@"vignette"] : nil;
        NSArray *vStops = [vig[@"stops"] isKindOfClass:[NSArray class]] ? vig[@"stops"] : nil;
        if (vStops.count >= 2 && vStops.count <= 6) {
            HaloRGBA vCols[6];
            CGFloat vLocs[6];
            size_t vn = 0;
            for (id s in vStops) {
                if (![s isKindOfClass:[NSDictionary class]]) continue;
                HaloRGBA col;
                if (parseColorVal(s[@"color"], &col)) {
                    vCols[vn] = col;
                    vLocs[vn] = parseFloatVal(s, @"pos", (CGFloat)vn / MAX(1, (int)vStops.count - 1));
                    vn++;
                }
            }
            if (vn >= 2) {
                CGFloat cyOff = parseFloatVal(vig, @"centerOffsetYU", 8.0) * u;
                CGFloat inR = parseFloatVal(vig, @"innerRU", 24.0) * u;
                CGFloat outF = parseFloatVal(vig, @"outerFrac", 0.64);
                fillRadialGrad(ctx, CGPointMake(cx, heroY + cyOff), inR,
                               CGPointMake(cx, h * 0.5), MAX(w, h) * outF, vCols, vLocs, vn);
            }
        }

        if (layers.count) {
            [self drawArtworkLayers:layers underVignette:NO ctx:ctx full:full ctrl:ctrl ctrlTopLocal:ctrlTopLocal heroY:heroY u:u];
        }

        /* 2. Clean 1px seam + subtle 10pt cast shadow directly beneath the top game viewport */
        const HaloRGBA castCols[2] = { hrgba(0x000000, 0.42), hrgba(0x000000, 0.0) };
        const CGFloat castLocs[2] = { 0.0, 1.0 };
        fillLinearGrad(ctx, CGPointMake(0, 0), CGPointMake(0, 10.0), castCols, castLocs, 2);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0 alpha:0.65].CGColor);
        CGContextFillRect(ctx, CGRectMake(0, 0, w, 1.0));

        /* 3. Recessed circular well for center visibility toggle button */
        CGPoint hc = CGPointMake(CGRectGetMidX(_geom.hideRect) - ox, CGRectGetMidY(_geom.hideRect) - oy);
        CGFloat hr = 17.0 * u;
        CGContextSetFillColorWithColor(ctx, hColor(_pal.wellDark).CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(hc.x - hr - 2.5, hc.y + 1.0 - hr - 2.5, (hr + 2.5) * 2.0, (hr + 2.5) * 2.0));

        if (_geom.hideControls) return;

        /* 4. Recessed circular wells for ABXY & L3 / R3 */
        void (^drawCircleWell)(CGPoint, CGFloat) = ^(CGPoint pt, CGFloat r) {
            CGPoint p = CGPointMake(pt.x - ox, pt.y - oy);
            CGFloat wr = r + 3.2;
            CGContextSetFillColorWithColor(ctx, hColor(_pal.wellDark).CGColor);
            CGContextFillEllipseInRect(ctx, CGRectMake(p.x - wr, p.y + 1.5 - wr, wr * 2.0, wr * 2.0));
            CGContextSetStrokeColorWithColor(ctx, hColor(_pal.wellRim).CGColor);
            CGContextSetLineWidth(ctx, 1.1);
            CGContextBeginPath(ctx);
            CGContextAddArc(ctx, p.x, p.y + 0.5, wr, 0.15 * M_PI, 0.85 * M_PI, false);
            CGContextStrokePath(ctx);
        };

        for (int b = HALO_DS_A; b <= HALO_DS_Y; b++) {
            drawCircleWell([self facePoint:b], _geom.faceR);
        }
        drawCircleWell(_geom.lsCenter, _geom.lsR);
        drawCircleWell(_geom.rsCenter, _geom.rsR);

        /* 5. Recessed teardrop wells for LT / LB / RT / RB */
        const struct { CGPoint c; CGFloat r; CGFloat ang; } drops[4] = {
            { _geom.ltCenter, _geom.ltR, -3.0 * M_PI_4 },
            { _geom.lbCenter, _geom.lbR, -3.0 * M_PI_4 },
            { _geom.rtCenter, _geom.rtR, -M_PI_4 },
            { _geom.rbCenter, _geom.rbR, -M_PI_4 },
        };
        for (int i = 0; i < 4; i++) {
            CGPoint p = CGPointMake(drops[i].c.x - ox, drops[i].c.y - oy + 1.5);
            CGPathRef dp = createDropPath(p, drops[i].r + 3.0, drops[i].ang, 5.0 * u);
            CGContextSetFillColorWithColor(ctx, hColor(_pal.wellDark).CGColor);
            CGContextAddPath(ctx, dp);
            CGContextFillPath(ctx);
            CGPathRelease(dp);
        }

        /* 6. Recessed pill wells for BACK / START */
        CGRect pills[2] = { _geom.backRect, _geom.startRect };
        for (int i = 0; i < 2; i++) {
            CGRect r = CGRectOffset(pills[i], -ox, -oy);
            CGRect wr = CGRectMake(r.origin.x - 2.5, r.origin.y - 1.5, r.size.width + 5.0, r.size.height + 4.0);
            CGPathRef rp = CGPathCreateWithRoundedRect(wr, wr.size.height * 0.5, wr.size.height * 0.5, NULL);
            CGContextSetFillColorWithColor(ctx, hColor(_pal.wellDark).CGColor);
            CGContextAddPath(ctx, rp);
            CGContextFillPath(ctx);
            CGPathRelease(rp);
        }

        /* 7. Tight cross-shaped D-pad cutout well */
        CGPoint dp = CGPointMake(_geom.dpadCenter.x - ox, _geom.dpadCenter.y - oy + 1.2);
        CGPathRef wp = createDpadCrossPath(dp, _geom.dpadR + 3.2, _geom.dpadArmW * 0.96 + 3.2, 7.5 * u);
        CGContextSetFillColorWithColor(ctx, hColor(_pal.wellDark).CGColor);
        CGContextAddPath(ctx, wp);
        CGContextFillPath(ctx);
        CGPathRelease(wp);
    }];
}

/* ---- Control Sprites (exact DmDSSkin parity) ---- */
- (UIImage *)renderStickWellWithRadius:(CGFloat)sr {
    CGFloat pad = 8.0;
    CGSize sz = CGSizeMake((sr + pad) * 2.0, (sr + pad) * 2.0);
    CGPoint sc = CGPointMake(sz.width * 0.5, sz.height * 0.5);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = _scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        const HaloRGBA dishCols[3] = { _pal.stickWellBot, _pal.stickWellTop, hrgba(0x000000, 0.68) };
        const CGFloat dishLocs[3] = { 0.0, 0.78, 1.0 };

        CGContextSaveGState(ctx);
        if (_pal.octagonalGate) {
            CGPathRef oct = createOctagonPath(sc, sr);
            CGContextAddPath(ctx, oct);
            CGContextClip(ctx);
            fillRadialGrad(ctx, CGPointMake(sc.x, sc.y + 6.0), sr * 0.15, sc, sr, dishCols, dishLocs, 3);
            CGContextRestoreGState(ctx);

            CGContextSetStrokeColorWithColor(ctx, hColor(_pal.stickRing).CGColor);
            CGContextSetLineWidth(ctx, 2.2);
            CGContextAddPath(ctx, oct);
            CGContextStrokePath(ctx);
            CGPathRelease(oct);
        } else {
            CGContextAddEllipseInRect(ctx, CGRectMake(sc.x - sr, sc.y - sr, sr * 2.0, sr * 2.0));
            CGContextClip(ctx);
            fillRadialGrad(ctx, CGPointMake(sc.x, sc.y + 6.0), sr * 0.15, sc, sr, dishCols, dishLocs, 3);
            CGContextRestoreGState(ctx);

            CGContextSetStrokeColorWithColor(ctx, hColor(_pal.stickRing).CGColor);
            CGContextSetLineWidth(ctx, 1.9);
            CGContextStrokeEllipseInRect(ctx, CGRectMake(sc.x - sr, sc.y - sr, sr * 2.0, sr * 2.0));

            if (_pal.compassTicks && _pal.compassTickCount > 0) {
                CGContextSetStrokeColorWithColor(ctx, hColor(_pal.compassTickColor).CGColor);
                CGContextSetLineWidth(ctx, 1.3);
                for (int i = 0; i < _pal.compassTickCount; i++) {
                    CGFloat a = (i * 2.0 * M_PI) / _pal.compassTickCount;
                    CGFloat len = (i % 2 == 0) ? 7.5 : 4.0;
                    CGContextMoveToPoint(ctx, sc.x + cos(a) * (sr - len - 2.0), sc.y + sin(a) * (sr - len - 2.0));
                    CGContextAddLineToPoint(ctx, sc.x + cos(a) * (sr - 2.0), sc.y + sin(a) * (sr - 2.0));
                }
                CGContextStrokePath(ctx);
            }
        }
    }];
}

- (UIImage *)renderStickKnobWithRadius:(CGFloat)kr held:(BOOL)held {
    CGFloat pad = 16.0;
    CGSize sz = CGSizeMake((kr + pad) * 2.0, (kr + pad) * 2.0);
    CGPoint c = CGPointMake(sz.width * 0.5, sz.height * 0.5);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = _scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeMake(0, 5.0), held ? 12.0 : 9.0, [UIColor colorWithWhite:0 alpha:0.70].CGColor);
        CGContextSetFillColorWithColor(ctx, hColor(_pal.knobBot).CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(c.x - kr, c.y - kr, kr * 2.0, kr * 2.0));
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        CGContextAddEllipseInRect(ctx, CGRectMake(c.x - kr, c.y - kr, kr * 2.0, kr * 2.0));
        CGContextClip(ctx);
        HaloRGBA cols[2] = { _pal.knobTop, _pal.knobBot };
        CGFloat locs[2] = { 0.0, 1.0 };
        fillRadialGrad(ctx, CGPointMake(c.x - kr * 0.25, c.y - kr * 0.30), kr * 0.1, c, kr, cols, locs, 2);
        CGContextRestoreGState(ctx);

        CGContextSetStrokeColorWithColor(ctx, hColor(_pal.knobAccent).CGColor);
        CGContextSetLineWidth(ctx, 1.6);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(c.x - (kr - 1.5), c.y - (kr - 1.5), (kr - 1.5) * 2.0, (kr - 1.5) * 2.0));

        CGFloat ir = kr * 0.66;
        CGContextSaveGState(ctx);
        CGContextAddEllipseInRect(ctx, CGRectMake(c.x - ir, c.y - ir, ir * 2.0, ir * 2.0));
        CGContextClip(ctx);
        HaloRGBA dCols[3] = { hrgba(0x000000, 0.34), hrgba(0xFFFFFF, 0.05), hrgba(0xFFFFFF, 0.16) };
        CGFloat dLocs[3] = { 0.0, 0.75, 1.0 };
        fillRadialGrad(ctx, CGPointMake(c.x + 2.0, c.y + 3.0), 2.0, c, ir, dCols, dLocs, 3);
        CGContextRestoreGState(ctx);

        CGContextSetStrokeColorWithColor(ctx, hColor(held ? _pal.pressGlow : hrgba(0xFFFFFF, 0.16)).CGColor);
        CGContextSetLineWidth(ctx, 1.15);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(c.x - ir, c.y - ir, ir * 2.0, ir * 2.0));
    }];
}

- (UIImage *)renderCircleButton:(int)bit radius:(CGFloat)r label:(NSString *)labelText fontSize:(CGFloat)fs down:(BOOL)down {
    CGFloat pad = 14.0;
    CGSize sz = CGSizeMake((r + pad) * 2.0, (r + pad) * 2.0);
    CGPoint c = CGPointMake(sz.width * 0.5, sz.height * 0.5);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = _scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        if (down) {
            HaloRGBA gc = _pal.pressGlow;
            if (_pal.hasFaceGlow) {
                if (bit == HALO_DS_A) gc = _pal.glowA;
                else if (bit == HALO_DS_B) gc = _pal.glowB;
                else if (bit == HALO_DS_X) gc = _pal.glowX;
                else if (bit == HALO_DS_Y) gc = _pal.glowY;
            }
            HaloRGBA cols[2] = { gc, (HaloRGBA){gc.r, gc.g, gc.b, 0} };
            CGFloat locs[2] = { 0.0, 1.0 };
            fillRadialGrad(ctx, c, r * 0.4, c, r + 11.0, cols, locs, 2);
        }

        CGFloat dy = down ? 1.8 : 0.0;
        CGPoint cc = CGPointMake(c.x, c.y + dy);

        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeMake(0, down ? 1.0 : 4.5), down ? 2.0 : 7.0, [UIColor colorWithWhite:0 alpha:0.58].CGColor);
        CGContextSetFillColorWithColor(ctx, hColor(down ? _pal.capPressedTop : _pal.capMid).CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(cc.x - r, cc.y - r, r * 2.0, r * 2.0));
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        CGContextAddEllipseInRect(ctx, CGRectMake(cc.x - r, cc.y - r, r * 2.0, r * 2.0));
        CGContextClip(ctx);
        if (down) {
            HaloRGBA cols[2] = { _pal.capPressedTop, _pal.capPressedBot };
            CGFloat locs[2] = { 0.0, 1.0 };
            fillLinearGrad(ctx, CGPointMake(cc.x, cc.y - r), CGPointMake(cc.x, cc.y + r), cols, locs, 2);
        } else {
            HaloRGBA cols[3] = { _pal.capTop, _pal.capMid, _pal.capBot };
            CGFloat locs[3] = { 0.0, 0.55, 1.0 };
            fillLinearGrad(ctx, CGPointMake(cc.x, cc.y - r), CGPointMake(cc.x, cc.y + r), cols, locs, 3);
        }
        CGContextSaveGState(ctx);
        CGRect spRect = CGRectMake(cc.x - r * 0.72, cc.y - r * 0.34 - r * 0.42, r * 1.44, r * 0.84);
        CGContextAddEllipseInRect(ctx, spRect);
        CGContextClip(ctx);
        HaloRGBA sCols[2] = { hrgba(0xFFFFFF, _pal.lightGlossCap ? 0.88 : 0.28), hrgba(0xFFFFFF, 0.0) };
        CGFloat sLocs[2] = { 0.0, 1.0 };
        fillLinearGrad(ctx, CGPointMake(cc.x, cc.y - r), CGPointMake(cc.x, cc.y), sCols, sLocs, 2);
        CGContextRestoreGState(ctx);
        CGContextRestoreGState(ctx);

        HaloRGBA stroke = _pal.capBorder;
        CGFloat lw = 1.3;
        if (_pal.hasFaceRings && bit >= HALO_DS_A && bit <= HALO_DS_Y) {
            stroke = (bit == HALO_DS_A) ? _pal.ringA : (bit == HALO_DS_B) ? _pal.ringB : (bit == HALO_DS_X) ? _pal.ringX : _pal.ringY;
            lw = 2.2;
        }
        CGContextSetStrokeColorWithColor(ctx, hColor(stroke).CGColor);
        CGContextSetLineWidth(ctx, lw);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(cc.x - (r - 0.8), cc.y - (r - 0.8), (r - 0.8) * 2.0, (r - 0.8) * 2.0));

        HaloRGBA fg = _pal.labelDefault;
        if (down && _pal.usePressedLabelColor) fg = _pal.labelPressed;
        else if (bit == HALO_DS_A) fg = _pal.labelA;
        else if (bit == HALO_DS_B) fg = _pal.labelB;
        else if (bit == HALO_DS_X) fg = _pal.labelX;
        else if (bit == HALO_DS_Y) fg = _pal.labelY;
        drawCenteredText(labelText, CGPointMake(cc.x, cc.y + 0.5), fs, hColor(fg));
    }];
}

- (UIImage *)renderDropButton:(CGFloat)r right:(BOOL)right label:(NSString *)labelText fontSize:(CGFloat)fs down:(BOOL)down {
    CGFloat u = _geom.unit;
    CGFloat pad = r * 0.65 + 12.0;
    CGSize sz = CGSizeMake((r + pad) * 2.0, (r + pad) * 2.0);
    CGPoint c = CGPointMake(sz.width * 0.5, sz.height * 0.5);
    CGFloat angle = right ? -M_PI_4 : -3.0 * M_PI_4;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = _scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        if (down) {
            HaloRGBA gc = _pal.pressGlow;
            HaloRGBA cols[2] = { gc, (HaloRGBA){gc.r, gc.g, gc.b, 0} };
            CGFloat locs[2] = { 0.0, 1.0 };
            fillRadialGrad(ctx, c, r * 0.2, c, r + 12.0, cols, locs, 2);
        }
        CGFloat dy = down ? 1.8 : 0.0;
        CGPoint cc = CGPointMake(c.x, c.y + dy);
        CGPathRef dp = createDropPath(cc, r, angle, 4.0 * u);

        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeMake(0, down ? 1.0 : 3.5), down ? 2.0 : 6.0, [UIColor colorWithWhite:0 alpha:0.52].CGColor);
        CGContextSetFillColorWithColor(ctx, hColor(down ? _pal.capPressedTop : _pal.capMid).CGColor);
        CGContextAddPath(ctx, dp);
        CGContextFillPath(ctx);
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        CGContextAddPath(ctx, dp);
        CGContextClip(ctx);
        if (down) {
            HaloRGBA cols[2] = { _pal.capPressedTop, _pal.capPressedBot };
            CGFloat locs[2] = { 0.0, 1.0 };
            fillLinearGrad(ctx, CGPointMake(cc.x, cc.y - r), CGPointMake(cc.x, cc.y + r), cols, locs, 2);
        } else {
            HaloRGBA cols[3] = { _pal.capTop, _pal.capMid, _pal.capBot };
            CGFloat locs[3] = { 0.0, 0.55, 1.0 };
            fillLinearGrad(ctx, CGPointMake(cc.x, cc.y - r), CGPointMake(cc.x, cc.y + r), cols, locs, 3);
        }
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:_pal.lightGlossCap ? 0.52 : 0.16].CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(cc.x - r * 0.56, cc.y - r * 0.32 - r * 0.28, r * 1.12, r * 0.56));
        CGContextRestoreGState(ctx);

        CGContextSetStrokeColorWithColor(ctx, hColor(_pal.capBorder).CGColor);
        CGContextSetLineWidth(ctx, 1.25);
        CGContextAddPath(ctx, dp);
        CGContextStrokePath(ctx);
        CGPathRelease(dp);

        HaloRGBA fg = (down && _pal.usePressedLabelColor) ? _pal.labelPressed : _pal.labelDefault;
        drawCenteredText(labelText, CGPointMake(cc.x, cc.y + 0.5), fs, hColor(fg));
    }];
}

- (UIImage *)renderPillButton:(CGSize)pillSz label:(NSString *)labelText fontSize:(CGFloat)fs down:(BOOL)down {
    CGFloat pad = 10.0;
    CGSize sz = CGSizeMake(pillSz.width + pad * 2.0, pillSz.height + pad * 2.0);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = _scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        CGFloat dy = down ? 1.2 : 0.0;
        CGRect r = CGRectMake(pad, pad + dy, pillSz.width, pillSz.height);
        CGPathRef rp = CGPathCreateWithRoundedRect(r, r.size.height * 0.5, r.size.height * 0.5, NULL);

        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeMake(0, down ? 0.5 : 2.5), down ? 1.5 : 4.0, [UIColor colorWithWhite:0 alpha:0.48].CGColor);
        CGContextSetFillColorWithColor(ctx, hColor(down ? _pal.capPressedTop : _pal.pillTop).CGColor);
        CGContextAddPath(ctx, rp);
        CGContextFillPath(ctx);
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        CGContextAddPath(ctx, rp);
        CGContextClip(ctx);
        HaloRGBA cols[2] = { down ? _pal.capPressedTop : _pal.pillTop, down ? _pal.capPressedBot : _pal.pillBot };
        CGFloat locs[2] = { 0.0, 1.0 };
        fillLinearGrad(ctx, CGPointMake(0, r.origin.y), CGPointMake(0, CGRectGetMaxY(r)), cols, locs, 2);
        CGContextRestoreGState(ctx);

        CGContextSetStrokeColorWithColor(ctx, hColor(_pal.capBorder).CGColor);
        CGContextSetLineWidth(ctx, 1.15);
        CGContextAddPath(ctx, rp);
        CGContextStrokePath(ctx);
        CGPathRelease(rp);

        HaloRGBA fg = (down && _pal.usePressedLabelColor) ? _pal.labelPressed : _pal.pillText;
        drawCenteredText(labelText, CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)), fs, hColor(fg));
    }];
}

- (UIImage *)renderHideButton:(CGFloat)r hiddenState:(BOOL)hiddenState {
    CGFloat pad = 8.0;
    CGSize sz = CGSizeMake((r + pad) * 2.0, (r + pad) * 2.0);
    CGPoint c = CGPointMake(sz.width * 0.5, sz.height * 0.5);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = _scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        CGFloat dy = hiddenState ? 1.2 : 0.0;
        CGPoint cc = CGPointMake(c.x, c.y + dy);
        CGContextSetFillColorWithColor(ctx, hColor(hiddenState ? _pal.capPressedTop : _pal.gearBg).CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(cc.x - r, cc.y - r, r * 2.0, r * 2.0));
        CGContextSetStrokeColorWithColor(ctx, hColor(_pal.capBorder).CGColor);
        CGContextSetLineWidth(ctx, 1.2);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(cc.x - r, cc.y - r, r * 2.0, r * 2.0));
        drawEyeGlyph(ctx, cc, r * 0.54, hColor(_pal.gearFg), hiddenState);
    }];
}

- (UIImage *)renderDpadMask:(uint32_t)dmask {
    CGFloat R = _geom.dpadR, armW = _geom.dpadArmW, u = _geom.unit;
    CGFloat pad = 12.0;
    CGSize sz = CGSizeMake((R + pad) * 2.0, (R + pad) * 2.0);
    CGPoint c = CGPointMake(sz.width * 0.5, sz.height * 0.5);
    BOOL up    = (dmask & (1u << 0)) != 0;
    BOOL down  = (dmask & (1u << 1)) != 0;
    BOOL left  = (dmask & (1u << 2)) != 0;
    BOOL right = (dmask & (1u << 3)) != 0;

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = _scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        CGContextRef ctx = rc.CGContext;
        CGFloat ox = (right ? 1.5 : 0.0) - (left ? 1.5 : 0.0);
        CGFloat oy = (down ? 1.5 : 0.0) - (up ? 1.5 : 0.0);
        CGPoint cc = CGPointMake(c.x + ox, c.y + oy);
        CGPathRef cp = createDpadCrossPath(cc, R, armW * 0.96, 6.0 * u);

        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeMake(0, 3.2), 5.0, [UIColor colorWithWhite:0 alpha:0.52].CGColor);
        CGContextSetFillColorWithColor(ctx, hColor(_pal.dpadTop).CGColor);
        CGContextAddPath(ctx, cp);
        CGContextFillPath(ctx);
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        CGContextAddPath(ctx, cp);
        CGContextClip(ctx);
        HaloRGBA cols[2] = { _pal.dpadTop, _pal.dpadBot };
        CGFloat locs[2] = { 0.0, 1.0 };
        fillLinearGrad(ctx, CGPointMake(cc.x, cc.y - R), CGPointMake(cc.x, cc.y + R), cols, locs, 2);

        HaloRGBA shCols[2] = { hrgba(0xFFFFFF, _pal.lightGlossCap ? 0.65 : 0.22), hrgba(0xFFFFFF, 0.0) };
        fillLinearGrad(ctx, CGPointMake(cc.x, cc.y - R), CGPointMake(cc.x, cc.y - R + 14.0), shCols, locs, 2);
        CGContextRestoreGState(ctx);
        CGPathRelease(cp);

        CGContextSaveGState(ctx);
        CGFloat pr = armW * 0.52;
        CGContextAddEllipseInRect(ctx, CGRectMake(cc.x - pr, cc.y - pr, pr * 2.0, pr * 2.0));
        CGContextClip(ctx);
        HaloRGBA pCols[2] = { hrgba(0x000000, 0.24), hrgba(0xFFFFFF, 0.06) };
        fillRadialGrad(ctx, CGPointMake(cc.x, cc.y + 2.0), 1.0, cc, pr * 1.1, pCols, locs, 2);
        CGContextRestoreGState(ctx);

        const struct { BOOL on; CGFloat dx, dy, ang; } dirs[4] = {
            { up,    0, -R * 0.66, 0 },
            { right, R * 0.66, 0, M_PI_2 },
            { down,  0, R * 0.66, M_PI },
            { left, -R * 0.66, 0, -M_PI_2 },
        };
        for (int i = 0; i < 4; i++) {
            CGContextSaveGState(ctx);
            CGContextTranslateCTM(ctx, cc.x + dirs[i].dx, cc.y + dirs[i].dy);
            CGContextRotateCTM(ctx, dirs[i].ang);
            HaloRGBA col = dirs[i].on ? _pal.dpadArrowOn : _pal.dpadArrowIdle;
            CGContextSetFillColorWithColor(ctx, hColor(col).CGColor);
            CGContextBeginPath(ctx);
            CGContextMoveToPoint(ctx, 0, -6.5 * u);
            CGContextAddLineToPoint(ctx, 5.5 * u, 4.0 * u);
            CGContextAddLineToPoint(ctx, -5.5 * u, 4.0 * u);
            CGContextClosePath(ctx);
            CGContextFillPath(ctx);
            CGContextRestoreGState(ctx);
        }
    }];
}

- (void)placeSpriteLayer:(CALayer *)layer image:(UIImage *)img center:(CGPoint)c {
    layer.bounds = CGRectMake(0, 0, img.size.width, img.size.height);
    layer.position = c;
    layer.contentsScale = _scale;
    layer.contents = (__bridge id)img.CGImage;
}

- (void)rebuildAllAssets {
    CGFloat u = _geom.unit;
    for (int i = 0; i < 16; i++) _dpadSprites[i] = nil;

    UIImage *backdrop = [self renderBackdropImage];
    _backdropLayer.frame = _geom.deckRect;
    _backdropLayer.contentsScale = _scale;
    _backdropLayer.contents = (__bridge id)backdrop.CGImage;

    /* Xbox ABXY face buttons (Switch-style beveled dark domes + Xbox colors) */
    static NSString *const faceLabels[4] = { @"A", @"B", @"X", @"Y" };
    for (int b = HALO_DS_A; b <= HALO_DS_Y; b++) {
        _btnIdle[b] = [self renderCircleButton:b radius:_geom.faceR label:faceLabels[b] fontSize:22.0 * u down:NO];
        _btnDown[b] = [self renderCircleButton:b radius:_geom.faceR label:faceLabels[b] fontSize:22.0 * u down:YES];
        [self placeSpriteLayer:_btnLayer[b] image:_btnIdle[b] center:[self facePoint:b]];
    }

    /* Sculpted teardrop shoulders: LT / LB / RT / RB */
    _btnIdle[HALO_DS_LT] = [self renderDropButton:_geom.ltR right:NO label:@"LT" fontSize:15.5 * u down:NO];
    _btnDown[HALO_DS_LT] = [self renderDropButton:_geom.ltR right:NO label:@"LT" fontSize:15.5 * u down:YES];
    [self placeSpriteLayer:_btnLayer[HALO_DS_LT] image:_btnIdle[HALO_DS_LT] center:_geom.ltCenter];

    _btnIdle[HALO_DS_LB] = [self renderDropButton:_geom.lbR right:NO label:@"LB" fontSize:15.5 * u down:NO];
    _btnDown[HALO_DS_LB] = [self renderDropButton:_geom.lbR right:NO label:@"LB" fontSize:15.5 * u down:YES];
    [self placeSpriteLayer:_btnLayer[HALO_DS_LB] image:_btnIdle[HALO_DS_LB] center:_geom.lbCenter];

    _btnIdle[HALO_DS_RT] = [self renderDropButton:_geom.rtR right:YES label:@"RT" fontSize:15.5 * u down:NO];
    _btnDown[HALO_DS_RT] = [self renderDropButton:_geom.rtR right:YES label:@"RT" fontSize:15.5 * u down:YES];
    [self placeSpriteLayer:_btnLayer[HALO_DS_RT] image:_btnIdle[HALO_DS_RT] center:_geom.rtCenter];

    _btnIdle[HALO_DS_RB] = [self renderDropButton:_geom.rbR right:YES label:@"RB" fontSize:15.5 * u down:NO];
    _btnDown[HALO_DS_RB] = [self renderDropButton:_geom.rbR right:YES label:@"RB" fontSize:15.5 * u down:YES];
    [self placeSpriteLayer:_btnLayer[HALO_DS_RB] image:_btnIdle[HALO_DS_RB] center:_geom.rbCenter];

    /* Stick clicks: L3 / R3 */
    _btnIdle[HALO_DS_LS] = [self renderCircleButton:HALO_DS_LS radius:_geom.lsR label:@"L3" fontSize:12.5 * u down:NO];
    _btnDown[HALO_DS_LS] = [self renderCircleButton:HALO_DS_LS radius:_geom.lsR label:@"L3" fontSize:12.5 * u down:YES];
    [self placeSpriteLayer:_btnLayer[HALO_DS_LS] image:_btnIdle[HALO_DS_LS] center:_geom.lsCenter];

    _btnIdle[HALO_DS_RS] = [self renderCircleButton:HALO_DS_RS radius:_geom.rsR label:@"R3" fontSize:12.5 * u down:NO];
    _btnDown[HALO_DS_RS] = [self renderCircleButton:HALO_DS_RS radius:_geom.rsR label:@"R3" fontSize:12.5 * u down:YES];
    [self placeSpriteLayer:_btnLayer[HALO_DS_RS] image:_btnIdle[HALO_DS_RS] center:_geom.rsCenter];

    /* Capsule system pills: BACK / START */
    _btnIdle[HALO_DS_BACK] = [self renderPillButton:_geom.backRect.size label:@"BACK" fontSize:11.0 * u down:NO];
    _btnDown[HALO_DS_BACK] = [self renderPillButton:_geom.backRect.size label:@"BACK" fontSize:11.0 * u down:YES];
    [self placeSpriteLayer:_btnLayer[HALO_DS_BACK] image:_btnIdle[HALO_DS_BACK] center:CGPointMake(CGRectGetMidX(_geom.backRect), CGRectGetMidY(_geom.backRect))];

    _btnIdle[HALO_DS_START] = [self renderPillButton:_geom.startRect.size label:@"START" fontSize:11.0 * u down:NO];
    _btnDown[HALO_DS_START] = [self renderPillButton:_geom.startRect.size label:@"START" fontSize:11.0 * u down:YES];
    [self placeSpriteLayer:_btnLayer[HALO_DS_START] image:_btnIdle[HALO_DS_START] center:CGPointMake(CGRectGetMidX(_geom.startRect), CGRectGetMidY(_geom.startRect))];

    /* Circular visibility toggle button (eye icon, matching Switch gear button) */
    _hideIdle = [self renderHideButton:17.0 * u hiddenState:NO];
    _hideHidden = [self renderHideButton:17.0 * u hiddenState:YES];
    [self placeSpriteLayer:_hideLayer image:(_geom.hideControls ? _hideHidden : _hideIdle)
                    center:CGPointMake(CGRectGetMidX(_geom.hideRect), CGRectGetMidY(_geom.hideRect))];

    /* Sculpted cross D-pad */
    _dpadSprites[0] = [self renderDpadMask:0];
    [self placeSpriteLayer:_dpadLayer image:_dpadSprites[0] center:_geom.dpadCenter];

    /* Label-free left thumbstick well + dynamic stem + concave knob */
    _moveWellImg = [self renderStickWellWithRadius:_geom.moveRingR];
    [self placeSpriteLayer:_moveWell image:_moveWellImg center:_geom.moveCenter];
    _moveKnobIdle = [self renderStickKnobWithRadius:_geom.moveKnobR held:NO];
    _moveKnobHeld = [self renderStickKnobWithRadius:_geom.moveKnobR held:YES];
    [self placeSpriteLayer:_moveKnob image:_moveKnobIdle center:_geom.moveCenter];
    _moveStemLayer.lineWidth = _geom.moveKnobR * 0.44;
    _moveStemLayer.path = NULL;

    /* Label-free floating right-half look reticle (hidden when idle) */
    _lookWellImg = [self renderStickWellWithRadius:_geom.lookRingR];
    [self placeSpriteLayer:_lookWell image:_lookWellImg center:_geom.lookCenter];
    _lookWell.hidden = YES;
    _lookKnobIdle = [self renderStickKnobWithRadius:_geom.lookKnobR held:NO];
    _lookKnobHeld = [self renderStickKnobWithRadius:_geom.lookKnobR held:YES];
    [self placeSpriteLayer:_lookKnob image:_lookKnobIdle center:_geom.lookCenter];
    _lookKnob.hidden = YES;
    _lookStemLayer.lineWidth = _geom.lookKnobR * 0.44;
    _lookStemLayer.path = NULL;
    _lookStemLayer.hidden = YES;
}

- (void)configureActive:(BOOL)active geometry:(HaloDSSkinGeometry)g scale:(CGFloat)scale {
    if (!(scale > 0)) scale = 3.0;
    _active = active;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _root.hidden = !active;
    if (!active || CGRectIsEmpty(g.deckRect) || g.unit <= 0) {
        [CATransaction commit];
        return;
    }

    _root.frame = _root.superlayer ? _root.superlayer.bounds : g.deckRect;
    _controlsRoot.frame = _root.bounds;

    BOOL changed = !_hasGeom || !geomNearlyEqual(_geom, g) || fabs(_scale - scale) > 0.01;
    _geom = g;
    _scale = scale;
    _hasGeom = YES;

    if (changed) {
        [self rebuildAllAssets];
        _stateInitialized = NO;
    }
    _controlsRoot.hidden = _geom.hideControls;
    [CATransaction commit];
}

- (void)updateButtons:(uint32_t)buttonMask
     moveCenterOffset:(CGPoint)moveCenterOffset
           moveOffset:(CGPoint)moveOffset moveHeld:(BOOL)moveHeld
           lookCenter:(CGPoint)lookCenter
           lookOffset:(CGPoint)lookOffset lookHeld:(BOOL)lookHeld
        controlsHidden:(BOOL)controlsHidden {
    if (!_active || !_hasGeom) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    _controlsRoot.hidden = controlsHidden;
    if (!_stateInitialized || controlsHidden != _lastHidden) {
        UIImage *img = controlsHidden ? _hideHidden : _hideIdle;
        if (img) _hideLayer.contents = (__bridge id)img.CGImage;
    }

    for (int i = 0; i < 12; i++) {
        BOOL down = ((buttonMask >> i) & 1u) != 0;
        BOOL prev = ((_lastButtons >> i) & 1u) != 0;
        if (!_stateInitialized || down != prev) {
            UIImage *img = down ? _btnDown[i] : _btnIdle[i];
            if (img) _btnLayer[i].contents = (__bridge id)img.CGImage;
        }
    }

    uint32_t dmask = (buttonMask >> HALO_DS_UP) & 0xFu;
    uint32_t prevDmask = (_lastButtons >> HALO_DS_UP) & 0xFu;
    if (!_stateInitialized || dmask != prevDmask) {
        if (!_dpadSprites[dmask]) _dpadSprites[dmask] = [self renderDpadMask:dmask];
        UIImage *img = _dpadSprites[dmask];
        if (img) _dpadLayer.contents = (__bridge id)img.CGImage;
    }

    CGPoint moveBase = CGPointMake(_geom.moveCenter.x + moveCenterOffset.x, _geom.moveCenter.y + moveCenterOffset.y);
    CGPoint moveKnobPt = CGPointMake(moveBase.x + moveOffset.x, moveBase.y + moveOffset.y);
    _moveWell.position = moveBase;
    _moveKnob.position = moveKnobPt;
    if (!_stateInitialized || moveHeld != _lastMoveHeld) {
        UIImage *img = moveHeld ? _moveKnobHeld : _moveKnobIdle;
        if (img) _moveKnob.contents = (__bridge id)img.CGImage;
    }
    if (hypot(moveOffset.x, moveOffset.y) > 1.5) {
        CGMutablePathRef sp = CGPathCreateMutable();
        CGPathMoveToPoint(sp, NULL, moveBase.x, moveBase.y);
        CGPathAddLineToPoint(sp, NULL, moveKnobPt.x, moveKnobPt.y);
        _moveStemLayer.path = sp;
        CGPathRelease(sp);
    } else {
        _moveStemLayer.path = NULL;
    }

    _lookWell.hidden = !lookHeld;
    _lookKnob.hidden = !lookHeld;
    _lookStemLayer.hidden = !lookHeld;
    if (lookHeld) {
        CGPoint lookKnobPt = CGPointMake(lookCenter.x + lookOffset.x, lookCenter.y + lookOffset.y);
        _lookWell.position = lookCenter;
        _lookKnob.position = lookKnobPt;
        if (hypot(lookOffset.x, lookOffset.y) > 1.5) {
            CGMutablePathRef sp = CGPathCreateMutable();
            CGPathMoveToPoint(sp, NULL, lookCenter.x, lookCenter.y);
            CGPathAddLineToPoint(sp, NULL, lookKnobPt.x, lookKnobPt.y);
            _lookStemLayer.path = sp;
            CGPathRelease(sp);
        } else {
            _lookStemLayer.path = NULL;
        }
    } else {
        _lookStemLayer.path = NULL;
    }
    if (!_stateInitialized || lookHeld != _lastLookHeld) {
        UIImage *img = lookHeld ? _lookKnobHeld : _lookKnobIdle;
        if (img) _lookKnob.contents = (__bridge id)img.CGImage;
    }

    _lastButtons = buttonMask;
    _lastMoveHeld = moveHeld;
    _lastLookHeld = lookHeld;
    _lastHidden = controlsHidden;
    _stateInitialized = YES;
    [CATransaction commit];
}

@end
