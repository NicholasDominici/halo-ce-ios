/* Pure iPhone Duo clamshell / portrait DS-mode layout math for Halo: CE. */
#pragma once
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    CGRect game;      /* Upper display rectangle (or full bounds in flat landscape) */
    CGRect controls;  /* Lower interactive controls rectangle (below fold) */
    BOOL separated;   /* YES in DS mode (half-folded Duo or portrait) */
    BOOL topSafeOnly; /* YES on Duo portrait so bottom home inset doesn't eat game height */
    CGFloat foldTop;  /* Top Y of the hinge / division band for seamless deck backdrop */
} HaloDuoLayout;

static inline UIEdgeInsets halo_game_safe_insets(CGRect bounds, UIEdgeInsets insets, BOOL duoPortrait) {
    return duoPortrait && bounds.size.height > bounds.size.width
        ? UIEdgeInsetsMake(insets.top, 0, 0, 0)
        : insets;
}

static inline CGRect halo_horizontal_division(CGRect b, CGRect division) {
    if (CGRectIsNull(division) || division.size.width <= division.size.height) return CGRectNull;
    CGFloat x = MAX(CGRectGetMinX(b), CGRectGetMinX(division));
    CGFloat y = MAX(CGRectGetMinY(b), CGRectGetMinY(division));
    CGFloat right = MIN(CGRectGetMaxX(b), CGRectGetMaxX(division));
    CGFloat bottom = MIN(CGRectGetMaxY(b), CGRectGetMaxY(division));
    if (right - x < b.size.width * 0.9 || bottom < y ||
        y <= CGRectGetMinY(b) || bottom >= CGRectGetMaxY(b)) return CGRectNull;
    return CGRectMake(x, y, right - x, bottom - y);
}

static inline HaloDuoLayout halo_duo_layout(CGRect b, UIEdgeInsets insets, BOOL partiallyOpen, CGRect division) {
    HaloDuoLayout l = { b, b, NO, NO, 0 };
    if (CGRectIsEmpty(b)) return l;
    division = halo_horizontal_division(b, division);
    BOOL portrait = b.size.height > b.size.width;
    if (!portrait && (!partiallyOpen || CGRectIsNull(division))) return l;
    if (CGRectIsNull(division)) {
        division = CGRectMake(b.origin.x, floor(CGRectGetMidY(b)), b.size.width, 0);
    }
    CGRect safe = UIEdgeInsetsInsetRect(b, insets);
    CGFloat topY = CGRectGetMinY(safe);
    CGFloat upperH = floor(CGRectGetMinY(division) - topY);
    CGRect upper = CGRectMake(CGRectGetMinX(b), topY, b.size.width, upperH);
    CGRect lower = CGRectMake(CGRectGetMinX(b), CGRectGetMaxY(division),
                              b.size.width, CGRectGetMaxY(b) - CGRectGetMaxY(division));
    if (upper.size.height < 80 || lower.size.height < 80) return l;
    /* Halo: CE renders natively to arbitrary widescreen/4:3 ratios; fill the upper display cleanly. */
    l.game = upper;
    l.controls = lower;
    l.separated = YES;
    l.foldTop = CGRectGetMinY(division);
    return l;
}

NS_ASSUME_NONNULL_END
