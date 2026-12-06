/* Generic data-driven DS-mode controller deck renderer with on-demand remote skin pack caching. */
#import "HaloDSSkin.h"
#import <CommonCrypto/CommonDigest.h>
#import <CoreText/CoreText.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static NSString *const kHaloSkinDefaultBaseURL = @"https://skins.venivci.com";
static NSString *const kHaloSkinPackID         = @"haloce";
static const NSTimeInterval kHaloSkinRevalidateSec = 7.0 * 86400.0;
static const NSTimeInterval kHaloSkinNegativeSec   = 1.0 * 86400.0;

static NSString *halo_sha256_hex(NSData *data) {
    if (!data) return @"";
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static UIColor *halo_parse_color(id val, UIColor *fallback) {
    if (![val isKindOfClass:[NSArray class]]) return fallback;
    NSArray *arr = (NSArray *)val;
    if (arr.count < 1 || ![arr[0] isKindOfClass:[NSString class]]) return fallback;
    NSString *hexStr = (NSString *)arr[0];
    if ([hexStr hasPrefix:@"#"]) hexStr = [hexStr substringFromIndex:1];
    if (hexStr.length != 6) return fallback;
    unsigned int hex = 0;
    if (![[NSScanner scannerWithString:hexStr] scanHexInt:&hex]) return fallback;
    CGFloat a = (arr.count >= 2 && [arr[1] respondsToSelector:@selector(doubleValue)]) ? [arr[1] doubleValue] : 1.0;
    return [UIColor colorWithRed:((hex >> 16) & 0xFF) / 255.0
                           green:((hex >> 8) & 0xFF) / 255.0
                            blue:(hex & 0xFF) / 255.0
                           alpha:MAX(0.0, MIN(1.0, a))];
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

static CGImageRef render_image(CGSize size, CGFloat scale, void (^draw)(CGContextRef ctx, CGSize sz)) {
    if (size.width < 1 || size.height < 1) return NULL;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = MAX(scale, 1.0);
    fmt.opaque = NO;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:size format:fmt];
    UIImage *img = [r imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        draw(rc.CGContext, size);
    }];
    CGImageRef cg = img.CGImage;
    return cg ? CGImageRetain(cg) : NULL;
}

static void draw_centered_text(CGContextRef ctx, NSString *text, CGPoint center, CGFloat fontSize,
                               UIFontWeight weight, UIColor *color, BOOL shadow) {
    UIFont *font = [UIFont systemFontOfSize:fontSize weight:weight];
    NSMutableDictionary *attrs = [@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    } mutableCopy];
    if (shadow) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [UIColor colorWithWhite:0 alpha:0.75];
        sh.shadowBlurRadius = 2.0;
        sh.shadowOffset = CGSizeMake(0, 1.0);
        attrs[NSShadowAttributeName] = sh;
    }
    CGSize sz = [text sizeWithAttributes:attrs];
    UIGraphicsPushContext(ctx);
    [text drawAtPoint:CGPointMake(center.x - sz.width * 0.5, center.y - sz.height * 0.5) withAttributes:attrs];
    UIGraphicsPopContext();
}

static void fill_linear_gradient(CGContextRef ctx, CGPoint a, CGPoint b, NSArray<UIColor *> *colors, const CGFloat *locs) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    NSMutableArray *cgColors = [NSMutableArray arrayWithCapacity:colors.count];
    for (UIColor *c in colors) [cgColors addObject:(id)c.CGColor];
    CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)cgColors, locs);
    CGContextDrawLinearGradient(ctx, g, a, b, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g);
    CGColorSpaceRelease(cs);
}

static void fill_radial_gradient(CGContextRef ctx, CGPoint c0, CGFloat r0, CGPoint c1, CGFloat r1,
                                 NSArray<UIColor *> *colors, const CGFloat *locs) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    NSMutableArray *cgColors = [NSMutableArray arrayWithCapacity:colors.count];
    for (UIColor *c in colors) [cgColors addObject:(id)c.CGColor];
    CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)cgColors, locs);
    CGContextDrawRadialGradient(ctx, g, c0, r0, c1, r1, kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g);
    CGColorSpaceRelease(cs);
}

static void draw_hex_bolt(CGContextRef ctx, CGPoint c, CGFloat r) {
    CGContextSaveGState(ctx);
    CGRect outer = CGRectMake(c.x - r, c.y - r, r * 2, r * 2);
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.06 green:0.08 blue:0.06 alpha:0.95].CGColor);
    CGContextFillEllipseInRect(ctx, outer);
    CGRect mid = CGRectInset(outer, r * 0.16, r * 0.16);
    CGContextAddEllipseInRect(ctx, mid);
    CGContextClip(ctx);
    const CGFloat locs[2] = {0, 1};
    fill_linear_gradient(ctx, CGPointMake(c.x, c.y - r), CGPointMake(c.x, c.y + r),
                         @[[UIColor colorWithRed:0.36 green:0.42 blue:0.34 alpha:1],
                           [UIColor colorWithRed:0.14 green:0.18 blue:0.13 alpha:1]], locs);
    CGContextRestoreGState(ctx);
    /* Inner hex socket */
    CGMutablePathRef hex = CGPathCreateMutable();
    CGFloat hr = r * 0.45;
    for (int i = 0; i < 6; i++) {
        CGFloat a = (CGFloat)i * M_PI / 3.0 + M_PI / 6.0;
        CGPoint p = CGPointMake(c.x + cos(a) * hr, c.y + sin(a) * hr);
        if (i == 0) CGPathMoveToPoint(hex, NULL, p.x, p.y);
        else CGPathAddLineToPoint(hex, NULL, p.x, p.y);
    }
    CGPathCloseSubpath(hex);
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.04 alpha:0.9].CGColor);
    CGContextAddPath(ctx, hex);
    CGContextFillPath(ctx);
    CGPathRelease(hex);
}

static CGImageRef make_deck_image(HaloDSSkinGeometry g, CGFloat scale, NSDictionary *pack, UIImage *crestImg) {
    CGSize sz = g.deckRect.size;
    CGFloat u = g.unit;
    UIColor *deckTop = halo_parse_color(pack[@"deckTop"], [UIColor colorWithRed:0.15 green:0.16 blue:0.18 alpha:1.0]);
    UIColor *deckMid = halo_parse_color(pack[@"deckMid"], [UIColor colorWithRed:0.11 green:0.12 blue:0.14 alpha:1.0]);
    UIColor *deckBot = halo_parse_color(pack[@"deckBot"], [UIColor colorWithRed:0.07 green:0.08 blue:0.09 alpha:1.0]);
    UIColor *plateFill = halo_parse_color(pack[@"plateFill"], [UIColor colorWithRed:0.08 green:0.09 blue:0.11 alpha:0.58]);
    UIColor *plateStroke = halo_parse_color(pack[@"plateStroke"], [UIColor colorWithWhite:1.0 alpha:0.18]);
    UIColor *hingeLine = halo_parse_color(pack[@"hingeLine"], [UIColor colorWithWhite:1.0 alpha:0.26]);
    CGFloat crestSizeU = [pack[@"crestSizeU"] respondsToSelector:@selector(doubleValue)] ? [pack[@"crestSizeU"] doubleValue] : 138.0;

    return render_image(sz, scale, ^(CGContextRef ctx, CGSize s) {
        /* Base anodized metallic gradient (neutral matte graphite default, tinted by remote skin pack if cached) */
        const CGFloat locs[3] = {0.0, 0.45, 1.0};
        fill_linear_gradient(ctx, CGPointMake(0, 0), CGPointMake(0, s.height),
                             @[deckTop, deckMid, deckBot], locs);

        /* Subtle brushed horizontal metal grain */
        CGContextSaveGState(ctx);
        for (CGFloat y = 2.0; y < s.height; y += 3.0) {
            CGFloat a = ((int)y % 6 == 0) ? 0.035 : 0.015;
            CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:a].CGColor);
            CGContextFillRect(ctx, CGRectMake(0, y, s.width, 1.0));
        }
        CGContextRestoreGState(ctx);

        /* Angled chamfered dark-gunmetal side grip plates */
        CGFloat inset = 10.0 * u;
        CGFloat topBand = MAX(8.0 * u, CGRectGetMinY(g.controlsRect) - CGRectGetMinY(g.deckRect));
        CGFloat panelTop = topBand + 4.0 * u;
        CGFloat cham = 24.0 * u;
        CGFloat sideW = s.width * 0.37;

        for (int side = 0; side < 2; side++) {
            CGMutablePathRef p = CGPathCreateMutable();
            if (side == 0) {
                CGPathMoveToPoint(p, NULL, inset, panelTop + cham);
                CGPathAddLineToPoint(p, NULL, inset + cham, panelTop);
                CGPathAddLineToPoint(p, NULL, sideW, panelTop);
                CGPathAddLineToPoint(p, NULL, sideW - cham * 0.8, s.height - inset);
                CGPathAddLineToPoint(p, NULL, inset + cham * 0.6, s.height - inset);
                CGPathAddLineToPoint(p, NULL, inset, s.height - inset - cham * 0.6);
            } else {
                CGFloat rx = s.width - inset;
                CGFloat lx = s.width - sideW;
                CGPathMoveToPoint(p, NULL, rx, panelTop + cham);
                CGPathAddLineToPoint(p, NULL, rx - cham, panelTop);
                CGPathAddLineToPoint(p, NULL, lx, panelTop);
                CGPathAddLineToPoint(p, NULL, lx + cham * 0.8, s.height - inset);
                CGPathAddLineToPoint(p, NULL, rx - cham * 0.6, s.height - inset);
                CGPathAddLineToPoint(p, NULL, rx, s.height - inset - cham * 0.6);
            }
            CGPathCloseSubpath(p);
            CGContextSaveGState(ctx);
            CGContextAddPath(ctx, p);
            CGContextSetFillColorWithColor(ctx, plateFill.CGColor);
            CGContextFillPath(ctx);
            CGContextAddPath(ctx, p);
            CGContextSetStrokeColorWithColor(ctx, plateStroke.CGColor);
            CGContextSetLineWidth(ctx, 1.2 * u);
            CGContextStrokePath(ctx);
            CGContextRestoreGState(ctx);
            CGPathRelease(p);
        }

        /* Recessed hinge bezel strip + accent pinstripe */
        CGRect hinge = CGRectMake(0, 0, s.width, MAX(6.0, topBand));
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.04 alpha:0.85].CGColor);
        CGContextFillRect(ctx, hinge);

        CGFloat lineY = MAX(3.0, topBand - 1.5);
        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeZero, 6.0 * u, [hingeLine colorWithAlphaComponent:0.70].CGColor);
        const CGFloat glowLocs[5] = {0.0, 0.15, 0.5, 0.85, 1.0};
        CGContextClipToRect(ctx, CGRectMake(0, lineY, s.width, 2.0));
        fill_linear_gradient(ctx, CGPointMake(0, lineY), CGPointMake(s.width, lineY),
                             @[[hingeLine colorWithAlphaComponent:0.05],
                               [hingeLine colorWithAlphaComponent:0.65],
                               [hingeLine colorWithAlphaComponent:0.95],
                               [hingeLine colorWithAlphaComponent:0.65],
                               [hingeLine colorWithAlphaComponent:0.05]], glowLocs);
        CGContextRestoreGState(ctx);

        /* Corner hex bolts */
        CGFloat br = 4.2 * u;
        draw_hex_bolt(ctx, CGPointMake(11 * u, panelTop + 9 * u), br);
        draw_hex_bolt(ctx, CGPointMake(s.width - 11 * u, panelTop + 9 * u), br);
        draw_hex_bolt(ctx, CGPointMake(11 * u, s.height - 11 * u), br);
        draw_hex_bolt(ctx, CGPointMake(s.width - 11 * u, s.height - 11 * u), br);

        /* Optional center emblem from cached remote skin pack */
        if (crestImg) {
            CGFloat cs = crestSizeU * u;
            CGPoint cc = CGPointMake(s.width * 0.5, panelTop + (s.height - panelTop) * 0.54);
            UIGraphicsPushContext(ctx);
            [crestImg drawInRect:CGRectMake(cc.x - cs * 0.5, cc.y - cs * 0.5, cs, cs)];
            UIGraphicsPopContext();
        }
    });
}

static CGImageRef make_xbox_face_image(NSString *glyph, UIColor *gemColor, CGFloat r, CGFloat scale, BOOL pressed) {
    CGFloat pad = 6.0;
    CGSize sz = CGSizeMake(r * 2 + pad * 2, r * 2 + pad * 2);
    return render_image(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        /* Titanium recessed collar */
        CGRect collar = CGRectMake(c.x - r, c.y - r, r * 2, r * 2);
        CGContextSaveGState(ctx);
        if (pressed) {
            CGContextSetShadowWithColor(ctx, CGSizeZero, 7.0, [gemColor colorWithAlphaComponent:0.9].CGColor);
        } else {
            CGContextSetShadowWithColor(ctx, CGSizeMake(0, 2.5), 4.0, [UIColor colorWithWhite:0 alpha:0.75].CGColor);
        }
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.09 green:0.11 blue:0.09 alpha:1.0].CGColor);
        CGContextFillEllipseInRect(ctx, collar);
        CGContextRestoreGState(ctx);

        /* Jewel dome fill */
        CGFloat ir = r * 0.87;
        CGRect dome = CGRectMake(c.x - ir, c.y - ir, ir * 2, ir * 2);
        CGFloat rr = 0, gg = 0, bb = 0, aa = 1;
        [gemColor getRed:&rr green:&gg blue:&bb alpha:&aa];
        UIColor *hi = [UIColor colorWithRed:MIN(1, rr * (pressed ? 1.45 : 1.15) + 0.18)
                                      green:MIN(1, gg * (pressed ? 1.45 : 1.15) + 0.18)
                                       blue:MIN(1, bb * (pressed ? 1.45 : 1.15) + 0.18) alpha:1];
        UIColor *mid = [UIColor colorWithRed:rr * (pressed ? 1.15 : 0.88)
                                       green:gg * (pressed ? 1.15 : 0.88)
                                        blue:bb * (pressed ? 1.15 : 0.88) alpha:1];
        UIColor *lo = [UIColor colorWithRed:rr * 0.35 green:gg * 0.35 blue:bb * 0.35 alpha:1];

        CGContextSaveGState(ctx);
        CGContextAddEllipseInRect(ctx, dome);
        CGContextClip(ctx);
        const CGFloat locs[3] = {0.0, 0.55, 1.0};
        fill_radial_gradient(ctx, CGPointMake(c.x - ir * 0.25, c.y - ir * 0.32), ir * 0.08,
                             c, ir * 1.05, @[hi, mid, lo], locs);
        /* Top glass specular crescent */
        CGRect spec = CGRectMake(c.x - ir * 0.62, c.y - ir * 0.82, ir * 1.24, ir * 0.68);
        const CGFloat slocs[2] = {0, 1};
        CGContextAddEllipseInRect(ctx, spec);
        CGContextClip(ctx);
        fill_linear_gradient(ctx, CGPointMake(c.x, CGRectGetMinY(spec)), CGPointMake(c.x, CGRectGetMaxY(spec)),
                             @[[UIColor colorWithWhite:1 alpha:pressed ? 0.58 : 0.42],
                               [UIColor colorWithWhite:1 alpha:0.0]], slocs);
        CGContextRestoreGState(ctx);

        /* Outer bevel rim */
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:pressed ? 0.65 : 0.28].CGColor);
        CGContextSetLineWidth(ctx, 1.25);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(dome, 0.7, 0.7));

        /* Crisp Xbox glyph */
        draw_centered_text(ctx, glyph, CGPointMake(c.x, c.y + (pressed ? 0.8 : 0)),
                           r * 0.82, UIFontWeightHeavy,
                           [UIColor colorWithWhite:1 alpha:0.96], YES);
    });
}

static CGImageRef make_tactical_pill(CGSize size, NSString *title, CGFloat fontSize, UIColor *accent,
                                     CGFloat scale, BOOL pressed, BOOL ledPip) {
    CGFloat pad = 5.0;
    CGSize sz = CGSizeMake(size.width + pad * 2, size.height + pad * 2);
    return render_image(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGRect r = CGRectMake(pad, pad, size.width, size.height);
        CGFloat rad = MIN(r.size.height * 0.34, 14.0);
        UIBezierPath *bp = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:rad];

        CGContextSaveGState(ctx);
        if (pressed) {
            CGContextSetShadowWithColor(ctx, CGSizeZero, 6.0, [accent colorWithAlphaComponent:0.85].CGColor);
        } else {
            CGContextSetShadowWithColor(ctx, CGSizeMake(0, 2.0), 3.5, [UIColor colorWithWhite:0 alpha:0.65].CGColor);
        }
        CGContextAddPath(ctx, bp.CGPath);
        CGContextFillPath(ctx);
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        CGContextAddPath(ctx, bp.CGPath);
        CGContextClip(ctx);
        const CGFloat locs[2] = {0, 1};
        if (pressed) {
            CGFloat rr = 0, gg = 0, bb = 0, aa = 1;
            [accent getRed:&rr green:&gg blue:&bb alpha:&aa];
            fill_linear_gradient(ctx, CGPointMake(0, CGRectGetMinY(r)), CGPointMake(0, CGRectGetMaxY(r)),
                                 @[[UIColor colorWithRed:rr * 0.55 + 0.14 green:gg * 0.55 + 0.14 blue:bb * 0.55 + 0.14 alpha:1],
                                   [UIColor colorWithRed:rr * 0.30 + 0.05 green:gg * 0.30 + 0.05 blue:bb * 0.30 + 0.05 alpha:1]], locs);
        } else {
            fill_linear_gradient(ctx, CGPointMake(0, CGRectGetMinY(r)), CGPointMake(0, CGRectGetMaxY(r)),
                                 @[[UIColor colorWithRed:0.24 green:0.29 blue:0.23 alpha:1],
                                   [UIColor colorWithRed:0.12 green:0.15 blue:0.12 alpha:1]], locs);
        }
        /* Top chamfer gleam */
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:pressed ? 0.25 : 0.12].CGColor);
        CGContextFillRect(ctx, CGRectMake(CGRectGetMinX(r), CGRectGetMinY(r), r.size.width, 1.5));
        CGContextRestoreGState(ctx);

        CGContextSetStrokeColorWithColor(ctx, (pressed ? accent : [UIColor colorWithRed:0.42 green:0.52 blue:0.40 alpha:0.7]).CGColor);
        CGContextSetLineWidth(ctx, pressed ? 1.6 : 1.1);
        CGContextAddPath(ctx, bp.CGPath);
        CGContextStrokePath(ctx);

        if (ledPip) {
            CGFloat d = MAX(3.5, MIN(4.5, r.size.height * 0.16));
            CGRect pip = CGRectMake(CGRectGetMinX(r) + 6.5, CGRectGetMidY(r) - d * 0.5, d, d);
            CGContextSetFillColorWithColor(ctx, (pressed ? accent : [accent colorWithAlphaComponent:0.55]).CGColor);
            CGContextFillEllipseInRect(ctx, pip);
        }

        CGPoint tc = CGPointMake(CGRectGetMidX(r) + (ledPip ? 4.5 : 0), CGRectGetMidY(r));
        draw_centered_text(ctx, title, tc, fontSize, UIFontWeightBold,
                           pressed ? UIColor.whiteColor : [UIColor colorWithRed:0.86 green:0.93 blue:0.87 alpha:0.95], YES);
    });
}

static CGImageRef make_round_key(NSString *title, CGFloat r, UIColor *accent, CGFloat scale, BOOL pressed) {
    CGFloat pad = 5.0;
    CGSize sz = CGSizeMake(r * 2 + pad * 2, r * 2 + pad * 2);
    return render_image(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        CGRect rect = CGRectMake(c.x - r, c.y - r, r * 2, r * 2);
        CGContextSaveGState(ctx);
        if (pressed) CGContextSetShadowWithColor(ctx, CGSizeZero, 6.0, [accent colorWithAlphaComponent:0.85].CGColor);
        else CGContextSetShadowWithColor(ctx, CGSizeMake(0, 2.0), 3.0, [UIColor colorWithWhite:0 alpha:0.65].CGColor);
        CGContextAddEllipseInRect(ctx, rect);
        CGContextClip(ctx);
        const CGFloat locs[2] = {0, 1};
        fill_linear_gradient(ctx, CGPointMake(c.x, c.y - r), CGPointMake(c.x, c.y + r),
                             pressed
                                 ? @[[UIColor colorWithRed:0.20 green:0.56 blue:0.66 alpha:1],
                                     [UIColor colorWithRed:0.09 green:0.26 blue:0.32 alpha:1]]
                                 : @[[UIColor colorWithRed:0.23 green:0.28 blue:0.22 alpha:1],
                                     [UIColor colorWithRed:0.11 green:0.14 blue:0.11 alpha:1]], locs);
        CGContextRestoreGState(ctx);
        CGContextSetStrokeColorWithColor(ctx, (pressed ? accent : [UIColor colorWithRed:0.42 green:0.52 blue:0.40 alpha:0.7]).CGColor);
        CGContextSetLineWidth(ctx, pressed ? 1.5 : 1.1);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(rect, 0.8, 0.8));
        draw_centered_text(ctx, title, c, r * 0.52, UIFontWeightBold,
                           pressed ? UIColor.whiteColor : [UIColor colorWithRed:0.85 green:0.93 blue:0.87 alpha:0.95], YES);
    });
}

static CGImageRef make_stick_well(CGFloat ringR, NSString *caption, CGFloat scale) {
    CGFloat pad = 6.0;
    CGSize sz = CGSizeMake(ringR * 2 + pad * 2, ringR * 2 + pad * 2);
    return render_image(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        CGRect rect = CGRectMake(c.x - ringR, c.y - ringR, ringR * 2, ringR * 2);
        CGContextSaveGState(ctx);
        CGContextAddEllipseInRect(ctx, rect);
        CGContextClip(ctx);
        const CGFloat locs[2] = {0, 1};
        fill_radial_gradient(ctx, c, ringR * 0.1, c, ringR,
                             @[[UIColor colorWithRed:0.04 green:0.05 blue:0.04 alpha:0.95],
                               [UIColor colorWithRed:0.10 green:0.13 blue:0.10 alpha:0.95]], locs);
        CGContextRestoreGState(ctx);

        /* Metallic bezel + cardinal ticks */
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.38 green:0.47 blue:0.36 alpha:0.75].CGColor);
        CGContextSetLineWidth(ctx, 1.8);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(rect, 1.0, 1.0));
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.22 green:0.85 blue:1.0 alpha:0.35].CGColor);
        CGContextSetLineWidth(ctx, 1.4);
        for (int i = 0; i < 4; i++) {
            CGFloat a = i * M_PI_2;
            CGContextMoveToPoint(ctx, c.x + cos(a) * (ringR - 7), c.y + sin(a) * (ringR - 7));
            CGContextAddLineToPoint(ctx, c.x + cos(a) * (ringR - 2), c.y + sin(a) * (ringR - 2));
        }
        CGContextStrokePath(ctx);
        draw_centered_text(ctx, caption, CGPointMake(c.x, c.y + ringR - 11.5), 8.0, UIFontWeightBold,
                           [UIColor colorWithRed:0.55 green:0.85 blue:0.95 alpha:0.55], NO);
    });
}

static CGImageRef make_stick_knob(CGFloat knobR, CGFloat scale, BOOL held) {
    CGFloat pad = 6.0;
    CGSize sz = CGSizeMake(knobR * 2 + pad * 2, knobR * 2 + pad * 2);
    return render_image(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        CGRect outer = CGRectMake(c.x - knobR, c.y - knobR, knobR * 2, knobR * 2);
        CGContextSaveGState(ctx);
        if (held) {
            CGContextSetShadowWithColor(ctx, CGSizeZero, 7.0, [UIColor colorWithRed:0.22 green:0.85 blue:1.0 alpha:0.85].CGColor);
        } else {
            CGContextSetShadowWithColor(ctx, CGSizeMake(0, 3.0), 4.5, [UIColor colorWithWhite:0 alpha:0.8].CGColor);
        }
        CGContextAddEllipseInRect(ctx, outer);
        CGContextClip(ctx);
        const CGFloat locs[2] = {0, 1};
        fill_linear_gradient(ctx, CGPointMake(c.x, c.y - knobR), CGPointMake(c.x, c.y + knobR),
                             @[[UIColor colorWithRed:0.28 green:0.32 blue:0.28 alpha:1],
                               [UIColor colorWithRed:0.11 green:0.13 blue:0.11 alpha:1]], locs);
        CGContextRestoreGState(ctx);

        /* Concave inner thumb dish */
        CGRect inner = CGRectInset(outer, knobR * 0.24, knobR * 0.24);
        CGContextSaveGState(ctx);
        CGContextAddEllipseInRect(ctx, inner);
        CGContextClip(ctx);
        fill_linear_gradient(ctx, CGPointMake(c.x, CGRectGetMinY(inner)), CGPointMake(c.x, CGRectGetMaxY(inner)),
                             @[[UIColor colorWithRed:0.08 green:0.09 blue:0.08 alpha:1],
                               [UIColor colorWithRed:0.20 green:0.23 blue:0.20 alpha:1]], locs);
        CGContextRestoreGState(ctx);

        CGContextSetStrokeColorWithColor(ctx, (held
            ? [UIColor colorWithRed:0.30 green:0.88 blue:1.0 alpha:0.95]
            : [UIColor colorWithRed:0.46 green:0.54 blue:0.45 alpha:0.65]).CGColor);
        CGContextSetLineWidth(ctx, held ? 1.8 : 1.2);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(outer, 0.8, 0.8));
    });
}

static CGImageRef make_dpad_image(CGFloat R, CGFloat armW, CGFloat scale, uint32_t mask) {
    CGFloat pad = 6.0;
    CGSize sz = CGSizeMake(R * 2 + pad * 2, R * 2 + pad * 2);
    return render_image(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        UIBezierPath *cross = [UIBezierPath bezierPath];
        CGFloat w = armW, L = R;
        [cross appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(c.x - w, c.y - L, w * 2, L * 2) cornerRadius:w * 0.35]];
        [cross appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(c.x - L, c.y - w, L * 2, w * 2) cornerRadius:w * 0.35]];

        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeMake(0, 2.5), 4.0, [UIColor colorWithWhite:0 alpha:0.75].CGColor);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.15 green:0.18 blue:0.15 alpha:1.0].CGColor);
        CGContextAddPath(ctx, cross.CGPath);
        CGContextFillPath(ctx);
        CGContextRestoreGState(ctx);

        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.40 green:0.48 blue:0.39 alpha:0.7].CGColor);
        CGContextSetLineWidth(ctx, 1.1);
        CGContextAddPath(ctx, cross.CGPath);
        CGContextStrokePath(ctx);

        /* Directional chevrons */
        struct { int bit; CGPoint p; NSString *g; } dirs[4] = {
            { HALO_DS_UP,    CGPointMake(c.x, c.y - L * 0.64), @"▲" },
            { HALO_DS_DOWN,  CGPointMake(c.x, c.y + L * 0.64), @"▼" },
            { HALO_DS_LEFT,  CGPointMake(c.x - L * 0.64, c.y), @"◀" },
            { HALO_DS_RIGHT, CGPointMake(c.x + L * 0.64, c.y), @"▶" },
        };
        for (int i = 0; i < 4; i++) {
            BOOL on = (mask >> dirs[i].bit) & 1u;
            UIColor *col = on
                ? [UIColor colorWithRed:0.25 green:0.90 blue:1.0 alpha:1.0]
                : [UIColor colorWithRed:0.65 green:0.74 blue:0.66 alpha:0.65];
            draw_centered_text(ctx, dirs[i].g, dirs[i].p, armW * 0.72, UIFontWeightBold, col, on);
        }
    });
}

@implementation HaloDSSkin {
    CALayer *_root;
    CALayer *_deckLayer;
    CALayer *_controlsRoot;
    CALayer *_btnLayer[12];  /* A..BACK */
    CALayer *_hideLayer;
    CALayer *_dpadLayer;
    CALayer *_moveWell, *_moveKnob;
    CALayer *_lookWell, *_lookKnob;

    CGImageRef _btnIdle[12], _btnOn[12];
    CGImageRef _hideIdle, _hideOn;
    CGImageRef _moveKnobIdle, _moveKnobHeld;
    CGImageRef _lookKnobIdle, _lookKnobHeld;
    CGImageRef _dpadSprites[16]; /* 4-bit direction mask cache */

    HaloDSSkinGeometry _geom;
    CGFloat _scale;
    BOOL _hasGeom;
    uint32_t _lastButtons;
    BOOL _lastMoveHeld, _lastLookHeld, _lastHidden;
    NSDictionary *_skinPack;
    UIImage *_crestImage;
}

- (instancetype)init {
    if ((self = [super init])) {
        _root = [CALayer layer];
        _root.hidden = YES;
        _deckLayer = [CALayer layer];
        [_root addSublayer:_deckLayer];
        _controlsRoot = [CALayer layer];
        [_root addSublayer:_controlsRoot];

        _moveWell = [CALayer layer]; [_controlsRoot addSublayer:_moveWell];
        _moveKnob = [CALayer layer]; [_controlsRoot addSublayer:_moveKnob];
        _lookWell = [CALayer layer]; [_controlsRoot addSublayer:_lookWell];
        _lookKnob = [CALayer layer]; [_controlsRoot addSublayer:_lookKnob];
        _dpadLayer = [CALayer layer]; [_controlsRoot addSublayer:_dpadLayer];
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

- (BOOL)applyHaloPack:(NSDictionary *)manifest cacheDir:(NSURL *)cacheDir {
    if (![manifest isKindOfClass:[NSDictionary class]]) return NO;
    if (![manifest[@"schema"] respondsToSelector:@selector(intValue)] || [manifest[@"schema"] intValue] != 1) return NO;
    UIImage *crest = nil;
    NSDictionary *crestSpec = [manifest[@"crest"] isKindOfClass:[NSDictionary class]] ? manifest[@"crest"] : nil;
    NSString *sha = [crestSpec[@"sha256"] isKindOfClass:[NSString class]] ? [crestSpec[@"sha256"] lowercaseString] : nil;
    if (sha.length == 64) {
        NSURL *fileURL = [[cacheDir URLByAppendingPathComponent:@"assets" isDirectory:YES]
                             URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.webp", sha]];
        crest = [UIImage imageWithContentsOfFile:fileURL.path];
        if (!crest) return NO;
    }
    _skinPack = [manifest copy];
    _crestImage = crest;
    return YES;
}

- (void)writeHaloMeta:(NSURL *)metaURL etag:(NSString *)etag notFound:(BOOL)notFound {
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
    NSURL *assetsDir = [cacheDir URLByAppendingPathComponent:@"assets" isDirectory:YES];

    NSDictionary *meta = nil;
    NSData *metaData = [NSData dataWithContentsOfURL:metaURL];
    if (metaData) {
        id parsed = [NSJSONSerialization JSONObjectWithData:metaData options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) meta = parsed;
    }

    BOOL hasLocal = NO;
    NSData *skinData = [NSData dataWithContentsOfURL:skinURL];
    if (skinData) {
        id parsed = [NSJSONSerialization JSONObjectWithData:skinData options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) hasLocal = [self applyHaloPack:parsed cacheDir:cacheDir];
    }

    const char *remoteEnv = getenv("DM_SKIN_REMOTE");
    if (remoteEnv && !strcmp(remoteEnv, "0")) return;

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval fetchedAt = [meta[@"fetchedAt"] respondsToSelector:@selector(doubleValue)] ? [meta[@"fetchedAt"] doubleValue] : 0.0;
    BOOL notFound = [meta[@"notFound"] respondsToSelector:@selector(boolValue)] ? [meta[@"notFound"] boolValue] : NO;
    NSString *etag = [meta[@"etag"] isKindOfClass:[NSString class]] ? meta[@"etag"] : nil;

    if (hasLocal && (now - fetchedAt) < kHaloSkinRevalidateSec) return;
    if (!hasLocal && notFound && (now - fetchedAt) < kHaloSkinNegativeSec) return;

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
    if (hasLocal && etag.length) [req setValue:etag forHTTPHeaderField:@"If-None-Match"];

    __weak typeof(self) weakSelf = self;
    [[session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)resp : nil;
        if (err || !http) { [session finishTasksAndInvalidate]; return; }
        NSString *newETag = http.allHeaderFields[@"ETag"] ?: http.allHeaderFields[@"etag"] ?: etag;
        if (http.statusCode == 304) { [weakSelf writeHaloMeta:metaURL etag:newETag notFound:NO]; [session finishTasksAndInvalidate]; return; }
        if (http.statusCode == 404) { [weakSelf writeHaloMeta:metaURL etag:nil notFound:YES]; [session finishTasksAndInvalidate]; return; }
        if (http.statusCode != 200 || data.length == 0) { [session finishTasksAndInvalidate]; return; }

        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![parsed isKindOfClass:[NSDictionary class]]) { [session finishTasksAndInvalidate]; return; }
        NSDictionary *manifest = (NSDictionary *)parsed;

        void (^commitOnMain)(void) = ^{
            [session finishTasksAndInvalidate];
            if (![data writeToURL:skinURL atomically:YES]) return;
            [weakSelf writeHaloMeta:metaURL etag:newETag notFound:NO];
            dispatch_async(dispatch_get_main_queue(), ^{
                HaloDSSkin *s = weakSelf;
                if (!s) return;
                if ([s applyHaloPack:manifest cacheDir:cacheDir] && s->_hasGeom) {
                    CATransition *fade = [CATransition animation];
                    fade.type = kCATransitionFade;
                    fade.duration = 0.22;
                    [s->_deckLayer addAnimation:fade forKey:@"haloSkinSwap"];
                    CGImageRef deck = make_deck_image(s->_geom, s->_scale, s->_skinPack, s->_crestImage);
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    s->_deckLayer.contents = (__bridge id)deck;
                    [CATransaction commit];
                    if (deck) CGImageRelease(deck);
                }
            });
        };

        NSDictionary *crestSpec = [manifest[@"crest"] isKindOfClass:[NSDictionary class]] ? manifest[@"crest"] : nil;
        NSString *urlStr = [crestSpec[@"url"] isKindOfClass:[NSString class]] ? crestSpec[@"url"] : nil;
        NSString *sha = [crestSpec[@"sha256"] isKindOfClass:[NSString class]] ? [crestSpec[@"sha256"] lowercaseString] : nil;
        if (!urlStr.length || sha.length != 64) { commitOnMain(); return; }

        NSURL *dst = [assetsDir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.webp", sha]];
        NSData *existing = [NSData dataWithContentsOfURL:dst];
        if (existing && [halo_sha256_hex(existing) isEqualToString:sha]) { commitOnMain(); return; }

        NSURL *assetURL = halo_resolve_url(baseStr, urlStr);
        if (!assetURL) { [session finishTasksAndInvalidate]; return; }

        [[session dataTaskWithURL:assetURL completionHandler:^(NSData *aData, NSURLResponse *aResp, NSError *aErr) {
            NSHTTPURLResponse *aHttp = [aResp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)aResp : nil;
            if (!aErr && aHttp && aHttp.statusCode == 200 && aData.length > 0 && [halo_sha256_hex(aData) isEqualToString:sha]) {
                if ([aData writeToURL:dst atomically:YES]) { commitOnMain(); return; }
            }
            [session finishTasksAndInvalidate];
        }] resume];
    }] resume];
}

- (void)releaseSprites {
    for (int i = 0; i < 12; i++) {
        if (_btnIdle[i]) { CGImageRelease(_btnIdle[i]); _btnIdle[i] = NULL; }
        if (_btnOn[i]) { CGImageRelease(_btnOn[i]); _btnOn[i] = NULL; }
    }
    if (_hideIdle) { CGImageRelease(_hideIdle); _hideIdle = NULL; }
    if (_hideOn) { CGImageRelease(_hideOn); _hideOn = NULL; }
    if (_moveKnobIdle) { CGImageRelease(_moveKnobIdle); _moveKnobIdle = NULL; }
    if (_moveKnobHeld) { CGImageRelease(_moveKnobHeld); _moveKnobHeld = NULL; }
    if (_lookKnobIdle) { CGImageRelease(_lookKnobIdle); _lookKnobIdle = NULL; }
    if (_lookKnobHeld) { CGImageRelease(_lookKnobHeld); _lookKnobHeld = NULL; }
    for (int i = 0; i < 16; i++) {
        if (_dpadSprites[i]) { CGImageRelease(_dpadSprites[i]); _dpadSprites[i] = NULL; }
    }
}

- (void)dealloc { [self releaseSprites]; }

- (CALayer *)rootLayer { return _root; }

- (void)attachToLayer:(CALayer *)parentLayer {
    if (_root.superlayer != parentLayer) [parentLayer insertSublayer:_root atIndex:0];
}

static BOOL same_geom(HaloDSSkinGeometry a, HaloDSSkinGeometry b) {
    return fabs(a.unit - b.unit) < 0.01 &&
           CGRectEqualToRect(a.deckRect, b.deckRect) &&
           CGRectEqualToRect(a.controlsRect, b.controlsRect) &&
           CGPointEqualToPoint(a.faceCenter, b.faceCenter) &&
           CGPointEqualToPoint(a.moveCenter, b.moveCenter) &&
           CGPointEqualToPoint(a.lookCenter, b.lookCenter) &&
           a.hideControls == b.hideControls;
}

static void place_centered(CALayer *l, CGPoint c, CGFloat r, CGFloat pad) {
    CGFloat d = (r + pad) * 2.0;
    l.bounds = CGRectMake(0, 0, d, d);
    l.position = c;
}

static void place_rect(CALayer *l, CGRect rect, CGFloat pad) {
    l.frame = CGRectInset(rect, -pad, -pad);
}

- (void)configureActive:(BOOL)active geometry:(HaloDSSkinGeometry)g scale:(CGFloat)scale {
    scale = MAX(scale, 1.0);
    _active = active;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _root.hidden = !active;
    if (!active) {
        [CATransaction commit];
        return;
    }
    _root.frame = _root.superlayer ? _root.superlayer.bounds : g.deckRect;
    _controlsRoot.frame = _root.bounds;
    _controlsRoot.hidden = g.hideControls;

    if (!_hasGeom || fabs(_scale - scale) > 0.01 || !same_geom(_geom, g)) {
        _geom = g;
        _scale = scale;
        _hasGeom = YES;
        [self releaseSprites];

        /* Deck surface */
        CGImageRef deck = make_deck_image(g, scale, _skinPack, _crestImage);
        _deckLayer.frame = g.deckRect;
        _deckLayer.contents = (__bridge id)deck;
        _deckLayer.contentsScale = scale;
        if (deck) CGImageRelease(deck);

        UIColor *cyan = [UIColor colorWithRed:0.22 green:0.85 blue:1.0 alpha:1.0];
        UIColor *amber = [UIColor colorWithRed:1.0 green:0.72 blue:0.18 alpha:1.0];

        /* Classic Xbox ABXY jewel face buttons */
        NSArray<NSString *> *fNames = @[@"A", @"B", @"X", @"Y"];
        NSArray<UIColor *> *fCols = @[
            [UIColor colorWithRed:0.15 green:0.78 blue:0.25 alpha:1], /* A Green */
            [UIColor colorWithRed:0.88 green:0.21 blue:0.19 alpha:1], /* B Red */
            [UIColor colorWithRed:0.12 green:0.53 blue:0.90 alpha:1], /* X Blue */
            [UIColor colorWithRed:0.96 green:0.74 blue:0.14 alpha:1], /* Y Yellow */
        ];
        CGPoint fPos[4] = {
            CGPointMake(g.faceCenter.x, g.faceCenter.y + g.faceGap), /* A bottom (Xbox layout!) */
            CGPointMake(g.faceCenter.x + g.faceGap, g.faceCenter.y), /* B right */
            CGPointMake(g.faceCenter.x - g.faceGap, g.faceCenter.y), /* X left */
            CGPointMake(g.faceCenter.x, g.faceCenter.y - g.faceGap), /* Y top */
        };
        for (int i = 0; i < 4; i++) {
            _btnIdle[i] = make_xbox_face_image(fNames[i], fCols[i], g.faceR, scale, NO);
            _btnOn[i] = make_xbox_face_image(fNames[i], fCols[i], g.faceR, scale, YES);
            place_centered(_btnLayer[i], fPos[i], g.faceR, 6.0);
            _btnLayer[i].contentsScale = scale;
            _btnLayer[i].contents = (__bridge id)_btnIdle[i];
        }

        /* Triggers & bumpers */
        CGFloat u = g.unit;
        _btnIdle[HALO_DS_FIRE]    = make_tactical_pill(g.fireRect.size,    @"FIRE",    13 * u, amber, scale, NO,  YES);
        _btnOn[HALO_DS_FIRE]      = make_tactical_pill(g.fireRect.size,    @"FIRE",    13 * u, amber, scale, YES, YES);
        place_rect(_btnLayer[HALO_DS_FIRE], g.fireRect, 5.0);

        _btnIdle[HALO_DS_GRENADE] = make_tactical_pill(g.grenadeRect.size, @"GRENADE", 11 * u, cyan,  scale, NO,  YES);
        _btnOn[HALO_DS_GRENADE]   = make_tactical_pill(g.grenadeRect.size, @"GRENADE", 11 * u, cyan,  scale, YES, YES);
        place_rect(_btnLayer[HALO_DS_GRENADE], g.grenadeRect, 5.0);

        _btnIdle[HALO_DS_LIGHT]   = make_tactical_pill(g.lightRect.size,   @"LIGHT",   11 * u, cyan,  scale, NO,  NO);
        _btnOn[HALO_DS_LIGHT]     = make_tactical_pill(g.lightRect.size,   @"LIGHT",   11 * u, cyan,  scale, YES, NO);
        place_rect(_btnLayer[HALO_DS_LIGHT], g.lightRect, 5.0);

        _btnIdle[HALO_DS_SWAP_G]  = make_tactical_pill(g.swapGRect.size,   @"SWAP G",  11 * u, cyan,  scale, NO,  NO);
        _btnOn[HALO_DS_SWAP_G]    = make_tactical_pill(g.swapGRect.size,   @"SWAP G",  11 * u, cyan,  scale, YES, NO);
        place_rect(_btnLayer[HALO_DS_SWAP_G], g.swapGRect, 5.0);

        _btnIdle[HALO_DS_CROUCH]  = make_round_key(@"L3", g.crouchR, cyan, scale, NO);
        _btnOn[HALO_DS_CROUCH]    = make_round_key(@"L3", g.crouchR, cyan, scale, YES);
        place_centered(_btnLayer[HALO_DS_CROUCH], g.crouchCenter, g.crouchR, 5.0);

        _btnIdle[HALO_DS_ZOOM]    = make_round_key(@"R3", g.zoomR, cyan, scale, NO);
        _btnOn[HALO_DS_ZOOM]      = make_round_key(@"R3", g.zoomR, cyan, scale, YES);
        place_centered(_btnLayer[HALO_DS_ZOOM], g.zoomCenter, g.zoomR, 5.0);

        _btnIdle[HALO_DS_PAUSE]   = make_tactical_pill(g.pauseRect.size, @"PAUSE", 10.5 * u, cyan, scale, NO,  YES);
        _btnOn[HALO_DS_PAUSE]     = make_tactical_pill(g.pauseRect.size, @"PAUSE", 10.5 * u, cyan, scale, YES, YES);
        place_rect(_btnLayer[HALO_DS_PAUSE], g.pauseRect, 5.0);

        _btnIdle[HALO_DS_BACK]    = make_tactical_pill(g.backRect.size,  @"BACK",  11 * u, cyan, scale, NO,  NO);
        _btnOn[HALO_DS_BACK]      = make_tactical_pill(g.backRect.size,  @"BACK",  11 * u, cyan, scale, YES, NO);
        place_rect(_btnLayer[HALO_DS_BACK], g.backRect, 5.0);

        for (int i = 4; i < 12; i++) {
            _btnLayer[i].contentsScale = scale;
            _btnLayer[i].contents = (__bridge id)_btnIdle[i];
        }

        _hideIdle = make_tactical_pill(g.hideRect.size, @"HIDE", 10 * u, cyan, scale, NO,  NO);
        _hideOn   = make_tactical_pill(g.hideRect.size, @"SHOW", 10 * u, cyan, scale, YES, YES);
        place_rect(_hideLayer, g.hideRect, 5.0);
        _hideLayer.contentsScale = scale;
        _hideLayer.contents = (__bridge id)(g.hideControls ? _hideOn : _hideIdle);

        /* Dual thumbsticks */
        CGImageRef mw = make_stick_well(g.moveRingR, @"MOVE", scale);
        place_centered(_moveWell, g.moveCenter, g.moveRingR, 6.0);
        _moveWell.contentsScale = scale; _moveWell.contents = (__bridge id)mw;
        if (mw) CGImageRelease(mw);
        _moveKnobIdle = make_stick_knob(g.moveKnobR, scale, NO);
        _moveKnobHeld = make_stick_knob(g.moveKnobR, scale, YES);
        place_centered(_moveKnob, g.moveCenter, g.moveKnobR, 6.0);
        _moveKnob.contentsScale = scale; _moveKnob.contents = (__bridge id)_moveKnobIdle;

        CGImageRef lw = make_stick_well(g.lookRingR, @"LOOK", scale);
        place_centered(_lookWell, g.lookCenter, g.lookRingR, 6.0);
        _lookWell.contentsScale = scale; _lookWell.contents = (__bridge id)lw;
        _lookWell.hidden = YES;
        if (lw) CGImageRelease(lw);
        _lookKnobIdle = make_stick_knob(g.lookKnobR, scale, NO);
        _lookKnobHeld = make_stick_knob(g.lookKnobR, scale, YES);
        place_centered(_lookKnob, g.lookCenter, g.lookKnobR, 6.0);
        _lookKnob.contentsScale = scale; _lookKnob.contents = (__bridge id)_lookKnobIdle;
        _lookKnob.hidden = YES;

        /* D-pad */
        _dpadSprites[0] = make_dpad_image(g.dpadR, g.dpadArmW, scale, 0);
        place_centered(_dpadLayer, g.dpadCenter, g.dpadR, 6.0);
        _dpadLayer.contentsScale = scale;
        _dpadLayer.contents = (__bridge id)_dpadSprites[0];

        _lastButtons = ~0u;
        _lastMoveHeld = !g.hideControls;
        _lastLookHeld = !g.hideControls;
        _lastHidden = !g.hideControls;
    }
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
    if (controlsHidden != _lastHidden) {
        _hideLayer.contents = (__bridge id)(controlsHidden ? _hideOn : _hideIdle);
        _lastHidden = controlsHidden;
    }
    if (buttonMask != _lastButtons) {
        for (int i = 0; i < 12; i++) {
            BOOL on = (buttonMask >> i) & 1u;
            _btnLayer[i].contents = (__bridge id)(on ? _btnOn[i] : _btnIdle[i]);
        }
        uint32_t dmask = (buttonMask >> HALO_DS_UP) & 0xFu;
        if (!_dpadSprites[dmask]) {
            _dpadSprites[dmask] = make_dpad_image(_geom.dpadR, _geom.dpadArmW, _scale, buttonMask);
        }
        _dpadLayer.contents = (__bridge id)_dpadSprites[dmask];
        _lastButtons = buttonMask;
    }
    CGPoint moveBase = CGPointMake(_geom.moveCenter.x + moveCenterOffset.x, _geom.moveCenter.y + moveCenterOffset.y);
    _moveWell.position = moveBase;
    _moveKnob.position = CGPointMake(moveBase.x + moveOffset.x, moveBase.y + moveOffset.y);
    if (moveHeld != _lastMoveHeld) {
        _moveKnob.contents = (__bridge id)(moveHeld ? _moveKnobHeld : _moveKnobIdle);
        _lastMoveHeld = moveHeld;
    }
    /* Dynamic right-half LOOK reticle appears right where your thumb aims and stays hidden when idle. */
    _lookWell.hidden = !lookHeld;
    _lookKnob.hidden = !lookHeld;
    if (lookHeld) {
        _lookWell.position = lookCenter;
        _lookKnob.position = CGPointMake(lookCenter.x + lookOffset.x, lookCenter.y + lookOffset.y);
    }
    if (lookHeld != _lastLookHeld) {
        _lookKnob.contents = (__bridge id)(lookHeld ? _lookKnobHeld : _lookKnobIdle);
        _lastLookHeld = lookHeld;
    }
    [CATransaction commit];
}

@end
