#import "FreeShiAMyIME.h"
#import <QuartzCore/QuartzCore.h>

enum { FS_HIT_CAND = 1, FS_HIT_TOGGLE = 2, FS_HIT_FIRST_TONE = 3 };
enum { FS_PANEL_CANDS = 0, FS_PANEL_ZY = 1, FS_PANEL_MSG = 2 };

typedef struct {
    NSRect rect;
    int kind;
    NSInteger index;
    BOOL enabled;
} FSHitTarget;

#define FS_MAX_HITS 32
#define FS_MAX_ZY_ROWS 8

typedef struct {
    NSString *text, *pron, *shortest, *allCodes;
    BOOL hasMore, expanded, highlighted;
} FSZhuyinStoredRow;

enum {
    A_HEAD = 0, A_DETAIL, A_KEY, A_CREG, A_CSEMI,
    A_HREG, A_HPRACT, A_SEC, A_SUBT, A_SUBW, A_MSG, A_BTNE, A_BTND, A_N
};
static NSDictionary *gA[A_N];
static CGFloat gHeadH, gCandH, gHintH, gSubH;

static void ensureAttrs(void) {
    if (gA[0]) return;
    NSMutableParagraphStyle *trunc = [[NSMutableParagraphStyle alloc] init];
    trunc.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableParagraphStyle *wrap = [[NSMutableParagraphStyle alloc] init];
    wrap.lineBreakMode = NSLineBreakByWordWrapping;

    NSFont *fn[9] = {
        [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightMedium],
        [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightSemibold],
        [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular],
        [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium],
        [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular],
        [NSFont systemFontOfSize:16 weight:NSFontWeightRegular],
        [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold],
        [NSFont systemFontOfSize:13 weight:NSFontWeightRegular],
        [NSFont systemFontOfSize:12 weight:NSFontWeightRegular]
    };
    NSColor *cl[4] = {
        NSColor.secondaryLabelColor, NSColor.labelColor,
        NSColor.controlTextColor, NSColor.disabledControlTextColor
    };
    NSParagraphStyle *ps[3] = { nil, trunc, wrap };
    static const uint8_t spec[A_N][3] = {
        {0,0,1}, {4,0,0}, {3,0,0}, {5,1,1}, {6,1,1},
        {0,0,1}, {1,1,1}, {8,0,2}, {2,0,1}, {2,0,2},
        {7,1,2}, {8,2,0}, {8,3,0}
    };
    for (int i = 0; i < A_N; i++) {
        NSParagraphStyle *p = ps[spec[i][2]];
        gA[i] = p
            ? @{ NSFontAttributeName: fn[spec[i][0]], NSForegroundColorAttributeName: cl[spec[i][1]], NSParagraphStyleAttributeName: p }
            : @{ NSFontAttributeName: fn[spec[i][0]], NSForegroundColorAttributeName: cl[spec[i][1]] };
    }
    gHeadH = ceil([@"A" sizeWithAttributes:gA[A_HEAD]].height);
    gCandH = ceil([@"漢" sizeWithAttributes:gA[A_CREG]].height);
    gHintH = ceil([@"A" sizeWithAttributes:gA[A_HPRACT]].height);
    gSubH  = ceil([@"A" sizeWithAttributes:gA[A_SUBT]].height);
}

static CGFloat wrapH(NSString *s, int ai, CGFloat w) {
    if (!s.length || w <= 1) return 0;
    return ceil([s boundingRectWithSize:NSMakeSize(w, 10000)
                                options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                             attributes:gA[ai]].size.height);
}

static void drawBtn(NSRect r, NSString *title, BOOL en) {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:5 yRadius:5];
    [[NSColor.controlColor colorWithAlphaComponent:en ? 0.9 : 0.45] setFill];
    [p fill];
    [[NSColor.separatorColor colorWithAlphaComponent:en ? 0.9 : 0.45] setStroke];
    p.lineWidth = 0.75;
    [p stroke];
    NSDictionary *a = gA[en ? A_BTNE : A_BTND];
    NSSize ts = [title sizeWithAttributes:a];
    [title drawAtPoint:NSMakePoint(r.origin.x + floor((r.size.width - ts.width) * 0.5),
                                   r.origin.y + floor((r.size.height - ts.height) * 0.5))
        withAttributes:a];
}

static NSString *keyLabel(NSInteger i, NSInteger sel) {
    static NSString *const L[11] = {
        @"0   ",@"1   ",@"2   ",@"3   ",@"4   ",@"5   ",@"6   ",@"7   ",@"8   ",@"9   ",@"    "
    };
    return (i >= 0 && i < sel && i < 10) ? L[i] : L[10];
}

@interface FSCandidateContentView : NSView {
@public
    __weak FreeShiAMyInputController *_owner;
    int _mode;
    NSString *_heading, *_detail, *_codeHint, *_toneLabel, *_statusText, *_footerText;
    BOOL _isPracticing;
    NSArray<NSString *> *_candTexts, *_messageLines;
    NSInteger _selectableCount, _highlightedIndex, _zyCount;
    FSZhuyinStoredRow _zyRows[FS_MAX_ZY_ROWS];
    FSHitTarget _hits[FS_MAX_HITS];
    int _hitCount;
    CGFloat _w, _h;
}
- (void)layoutForDesiredWidth:(CGFloat)dw maxWidth:(CGFloat)mw;
@end

@implementation FSCandidateContentView

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }

- (void)runPass:(BOOL)draw width:(CGFloat)width {
    ensureAttrs();
    const CGFloat pad = 10.0, rowH = 25.0, gap = 2.0;
    const CGFloat innerW = MAX(40.0, width - 2.0 * pad);
    CGFloat y = pad;
    if (!draw) _hitCount = 0;

    if (draw) {
        CGFloat detW = 0;
        if (_detail.length) {
            NSSize ds = [_detail sizeWithAttributes:gA[A_DETAIL]];
            detW = ceil(ds.width) + 6.0;
            [_detail drawAtPoint:NSMakePoint(pad + innerW - ceil(ds.width), y + floor((gHeadH - ds.height) * 0.5))
                  withAttributes:gA[A_DETAIL]];
        }
        if (_heading.length) {
            [_heading drawInRect:NSMakeRect(pad, y, MAX(0, innerW - detW), gHeadH) withAttributes:gA[A_HEAD]];
        }
    }
    y += gHeadH + 5.0;

    NSColor *hlBg = draw ? [NSColor.controlAccentColor colorWithAlphaComponent:0.19] : nil;

    if (_mode == FS_PANEL_CANDS) {
        NSInteger n = (NSInteger)_candTexts.count;
        for (NSInteger i = 0; i < n; i++) {
            NSRect r = NSMakeRect(pad, y, innerW, rowH);
            if (!draw) {
                if (_hitCount < FS_MAX_HITS) _hits[_hitCount++] = (FSHitTarget){ r, FS_HIT_CAND, i, YES };
            } else {
                BOOL hl = (i == _highlightedIndex);
                if (hl) { [hlBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:r xRadius:5 yRadius:5] fill]; }
                NSString *ks = keyLabel(i, _selectableCount);
                NSSize ksz = [ks sizeWithAttributes:gA[A_KEY]];
                CGFloat tx = pad + 4.0;
                [ks drawAtPoint:NSMakePoint(tx, y + floor((rowH - ksz.height) * 0.5)) withAttributes:gA[A_KEY]];
                [_candTexts[(NSUInteger)i] drawInRect:NSMakeRect(tx + ksz.width, y + floor((rowH - gCandH) * 0.5),
                                                                 MAX(0, innerW - 8.0 - ksz.width), gCandH)
                                       withAttributes:gA[hl ? A_CSEMI : A_CREG]];
            }
            y += rowH + (i + 1 < n ? gap : 0);
        }
        if (_codeHint.length) {
            if (n > 0) y += gap;
            if (draw) [_codeHint drawInRect:NSMakeRect(pad, y, innerW, gHintH) withAttributes:gA[_isPracticing ? A_HPRACT : A_HREG]];
            y += gHintH;
        }
    } else if (_mode == FS_PANEL_ZY) {
        NSString *tStr = _toneLabel ?: @"全部聲調";
        NSSize ts = [tStr sizeWithAttributes:gA[A_SEC]];
        NSRect btnR = NSMakeRect(pad + ceil(ts.width) + 8.0, y, 42.0, 20.0);
        if (!draw) {
            if (_hitCount < FS_MAX_HITS) _hits[_hitCount++] = (FSHitTarget){ btnR, FS_HIT_FIRST_TONE, 0, _toneLabel != nil };
        } else {
            [tStr drawAtPoint:NSMakePoint(pad, y + floor((20.0 - ts.height) * 0.5)) withAttributes:gA[A_SEC]];
            drawBtn(btnR, @"一聲", _toneLabel != nil);
        }
        y += 20.0 + gap;

        if (_statusText.length) {
            CGFloat sh = wrapH(_statusText, A_SEC, innerW);
            if (draw) [_statusText drawInRect:NSMakeRect(pad, y, innerW, sh) withAttributes:gA[A_SEC]];
            y += sh + gap;
        }
        for (NSInteger i = 0; i < _zyCount; i++) {
            FSZhuyinStoredRow *r = &_zyRows[i];
            CGFloat selW = r->hasMore ? (innerW - 48.0) : innerW;
            NSRect selR = NSMakeRect(pad, y, selW, rowH);
            NSRect discR = NSMakeRect(pad + selW + 6.0, y + 2.0, 42.0, 20.0);
            if (!draw) {
                if (_hitCount < FS_MAX_HITS) _hits[_hitCount++] = (FSHitTarget){ selR, FS_HIT_CAND, i, YES };
                if (r->hasMore && _hitCount < FS_MAX_HITS) _hits[_hitCount++] = (FSHitTarget){ discR, FS_HIT_TOGGLE, i, YES };
            } else {
                if (r->highlighted) { [hlBg setFill]; [[NSBezierPath bezierPathWithRoundedRect:selR xRadius:5 yRadius:5] fill]; }
                NSDictionary *ca = gA[r->highlighted ? A_CSEMI : A_CREG];
                NSSize cs = [r->text sizeWithAttributes:ca];
                CGFloat tx = pad + 4.0;
                [r->text drawAtPoint:NSMakePoint(tx, y + floor((rowH - cs.height) * 0.5)) withAttributes:ca];
                NSString *meta = [NSString stringWithFormat:@"   %@   %@", r->pron ?: @"", r->shortest ?: @"無嘸蝦米碼"];
                [meta drawInRect:NSMakeRect(tx + cs.width, y + floor((rowH - gSubH) * 0.5),
                                            MAX(0, selW - 8.0 - cs.width), gSubH)
                  withAttributes:gA[A_SUBT]];
                if (r->hasMore) drawBtn(discR, r->expanded ? @"收合" : @"更多", YES);
            }
            y += rowH + gap;
            if (r->expanded && r->allCodes.length) {
                CGFloat ch = wrapH(r->allCodes, A_SUBW, innerW);
                if (draw) [r->allCodes drawInRect:NSMakeRect(pad, y, innerW, ch) withAttributes:gA[A_SUBW]];
                y += ch + gap;
            }
        }
        if (_footerText.length) {
            CGFloat fh = wrapH(_footerText, A_SEC, innerW);
            if (draw) [_footerText drawInRect:NSMakeRect(pad, y, innerW, fh) withAttributes:gA[A_SEC]];
            y += fh;
        }
    } else {
        NSInteger n = (NSInteger)_messageLines.count;
        for (NSInteger i = 0; i < n; i++) {
            NSString *line = _messageLines[(NSUInteger)i];
            CGFloat lh = wrapH(line, A_MSG, innerW);
            if (draw) [line drawInRect:NSMakeRect(pad, y, innerW, lh) withAttributes:gA[A_MSG]];
            y += lh + (i + 1 < n ? gap : 0);
        }
    }

    if (!draw) {
        _w = width;
        _h = y + pad;
        self.frame = NSMakeRect(0, 0, _w, _h);
    }
}

- (void)layoutForDesiredWidth:(CGFloat)dw maxWidth:(CGFloat)mw {
    ensureAttrs();
    if (_mode == FS_PANEL_CANDS) {
        CGFloat maxW = 0;
        NSInteger n = (NSInteger)_candTexts.count;
        for (NSInteger i = 0; i < n; i++) {
            CGFloat w = [keyLabel(i, _selectableCount) sizeWithAttributes:gA[A_KEY]].width +
                        [_candTexts[(NSUInteger)i] sizeWithAttributes:gA[i == _highlightedIndex ? A_CSEMI : A_CREG]].width + 8.0;
            if (w > maxW) maxW = w;
        }
        if (_codeHint.length) {
            CGFloat w = [_codeHint sizeWithAttributes:gA[_isPracticing ? A_HPRACT : A_HREG]].width;
            if (w > maxW) maxW = w;
        }
        dw = MIN(360.0, MAX(164.0, ceil(maxW) + 32.0));
    }
    [self runPass:NO width:MIN(dw, mw)];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [self runPass:YES width:_w];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    FreeShiAMyInputController *o = _owner;
    if (!o) return;
    for (int i = 0; i < _hitCount; i++) {
        if (_hits[i].enabled && NSPointInRect(pt, _hits[i].rect)) {
            if (_hits[i].kind == FS_HIT_CAND) [o panelDidSelectIndex:_hits[i].index];
            else if (_hits[i].kind == FS_HIT_TOGGLE) [o panelDidToggleCodesAtIndex:_hits[i].index];
            else if (_hits[i].kind == FS_HIT_FIRST_TONE) [o panelDidSelectFirstTone];
            return;
        }
    }
}

- (NSArray *)accessibilityChildren {
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:(NSUInteger)_hitCount];
    for (int i = 0; i < _hitCount; i++) {
        FSHitTarget t = _hits[i];
        NSString *lbl = @"一聲";
        if (t.kind == FS_HIT_CAND) {
            if (_mode == FS_PANEL_CANDS && (NSUInteger)t.index < _candTexts.count) {
                lbl = _candTexts[(NSUInteger)t.index];
            } else if (_mode == FS_PANEL_ZY && t.index < _zyCount) {
                FSZhuyinStoredRow *r = &_zyRows[t.index];
                lbl = [NSString stringWithFormat:@"插入%@，%@，%@", r->text, r->pron ?: @"", r->shortest ?: @"無嘸蝦米碼"];
            }
        } else if (t.kind == FS_HIT_TOGGLE && t.index < _zyCount) {
            FSZhuyinStoredRow *r = &_zyRows[t.index];
            lbl = [NSString stringWithFormat:@"%@%@的字碼", r->expanded ? @"收合" : @"展開", r->text];
        }
        NSRect sr = [self.window convertRectToScreen:[self convertRect:t.rect toView:nil]];
        [out addObject:[NSAccessibilityElement accessibilityElementWithRole:NSAccessibilityButtonRole
                                                                      frame:sr label:lbl parent:self]];
    }
    return out;
}

@end

@implementation CandidatePanel {
    __weak FreeShiAMyInputController *_owner;
    NSUInteger _presentation;
    NSVisualEffectView *_surface;
    FSCandidateContentView *_content;
    NSSize _lastSize;
}

+ (instancetype)shared {
    static CandidatePanel *s = nil;
    if (!s) s = [[self alloc] initPrivate];
    return s;
}

- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }

- (instancetype)initPrivate {
    self = [super initWithContentRect:NSZeroRect
                            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                              backing:NSBackingStoreBuffered defer:YES];
    if (!self) return nil;
    self.opaque = NO;
    self.backgroundColor = NSColor.clearColor;
    self.hasShadow = YES;
    self.hidesOnDeactivate = NO;
    self.floatingPanel = YES;
    self.level = NSPopUpMenuWindowLevel;
    self.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                              NSWindowCollectionBehaviorFullScreenAuxiliary |
                              NSWindowCollectionBehaviorIgnoresCycle;
    self.animationBehavior = NSWindowAnimationBehaviorNone;
    self.releasedWhenClosed = NO;

    _surface = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    _surface.material = NSVisualEffectMaterialPopover;
    _surface.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    _surface.state = NSVisualEffectStateActive;
    _surface.wantsLayer = YES;
    _surface.layer.cornerRadius = 11.0;
    _surface.layer.masksToBounds = YES;

    _content = [[FSCandidateContentView alloc] initWithFrame:NSZeroRect];
    [_surface addSubview:_content];
    self.contentView = _surface;
    return self;
}

- (void)presentWidth:(CGFloat)dw caret:(NSRect)caret owner:(FreeShiAMyInputController *)owner {
    BOOL chg = (_owner != owner);
    _owner = owner;
    _content->_owner = owner;
    _presentation++;

    NSRect anchor = NSEqualRects(caret, NSZeroRect)
        ? NSMakeRect(NSEvent.mouseLocation.x, NSEvent.mouseLocation.y, 0, 0) : caret;
    NSScreen *scr = nil;
    for (NSScreen *s in NSScreen.screens) if (NSPointInRect(anchor.origin, s.frame)) { scr = s; break; }
    if (!scr) scr = NSScreen.mainScreen;
    NSRect sf = scr ? scr.visibleFrame : NSMakeRect(anchor.origin.x, anchor.origin.y, 800, 600);

    [_content layoutForDesiredWidth:dw maxWidth:sf.size.width - 16.0];
    CGFloat w = _content->_w, h = _content->_h;
    _surface.frame = NSMakeRect(0, 0, w, h);

    CGFloat x = MIN(MAX(NSMinX(anchor), NSMinX(sf) + 8.0), NSMaxX(sf) - w - 8.0);
    CGFloat below = NSMinY(anchor) - h - 5.0;
    CGFloat py = (below >= NSMinY(sf) + 8.0) ? below : (NSMaxY(anchor) + 5.0);
    CGFloat y = MAX(NSMinY(sf) + 8.0, MIN(py, NSMaxY(sf) - h - 8.0));

    [self setFrame:NSMakeRect(x, y, w, h) display:NO];
    [_content setNeedsDisplay:YES];
    if (_lastSize.width != w || _lastSize.height != h) {
        _lastSize = NSMakeSize(w, h);
        [self invalidateShadow];
    }
    if (NSApp.isHidden) [NSApp unhideWithoutActivation];
    if (!self.isVisible || chg) [self orderFrontRegardless];
}

- (void)showCandidates:(NSArray<NSString *> *)texts
       selectableCount:(NSInteger)selectableCount
      highlightedIndex:(NSInteger)highlightedIndex
                  code:(NSString *)code
       pageDescription:(NSString *)pageDescription
              codeHint:(NSString *)codeHint
          isPracticing:(BOOL)isPracticing
               atCaret:(NSRect)caret
                 owner:(FreeShiAMyInputController *)owner {
    _content->_mode = FS_PANEL_CANDS;
    _content->_heading = isPracticing ? [NSString stringWithFormat:@"練習模式　%@", code] : code;
    _content->_detail = pageDescription;
    _content->_codeHint = codeHint.length
        ? [NSString stringWithFormat:@"%@  %@", isPracticing ? @"請改用最簡碼" : @"最簡碼", codeHint] : nil;
    _content->_isPracticing = isPracticing;
    _content->_candTexts = texts;
    _content->_selectableCount = selectableCount;
    _content->_highlightedIndex = highlightedIndex;
    _content->_zyCount = 0;
    _content->_messageLines = nil;
    [self presentWidth:164.0 caret:caret owner:owner];
}

- (void)showZhuyinLookupWithHeading:(NSString *)heading
                          toneLabel:(NSString *)toneLabel
                              rows:(const FSZhuyinRow *)rows
                          rowCount:(NSInteger)rowCount
                            status:(NSString *)status
                   pageDescription:(NSString *)pageDescription
                           atCaret:(NSRect)caret
                             owner:(FreeShiAMyInputController *)owner {
    _content->_mode = FS_PANEL_ZY;
    _content->_heading = heading;
    _content->_detail = pageDescription;
    _content->_toneLabel = toneLabel;
    NSInteger n = MIN(rowCount, FS_MAX_ZY_ROWS);
    _content->_zyCount = n;
    for (NSInteger i = 0; i < n; i++) {
        _content->_zyRows[i] = (FSZhuyinStoredRow){
            [rows[i].text copy], [rows[i].pronunciation copy],
            [rows[i].shortestCode copy], [rows[i].allCodes copy],
            rows[i].hasMoreCodes, rows[i].expanded, rows[i].highlighted
        };
    }
    _content->_statusText = status;
    NSString *sc = (n == 0) ? @"Esc 關閉" : @"↑↓ 選字　Return 插入　Esc 關閉";
    _content->_footerText = pageDescription ? [NSString stringWithFormat:@"%@　Page Up／Down 翻頁", sc] : sc;
    _content->_candTexts = nil;
    _content->_codeHint = nil;
    _content->_messageLines = nil;
    [self presentWidth:336.0 caret:caret owner:owner];
}

- (void)showMessage:(NSArray<NSString *> *)lines
            heading:(NSString *)heading
            atCaret:(NSRect)caret
              owner:(FreeShiAMyInputController *)owner {
    _content->_mode = FS_PANEL_MSG;
    _content->_heading = heading;
    _content->_detail = nil;
    _content->_messageLines = lines;
    _content->_candTexts = nil;
    _content->_zyCount = 0;
    _content->_codeHint = nil;
    [self presentWidth:284.0 caret:caret owner:owner];

    NSUInteger p = _presentation;
    __weak typeof(self) ws = self;
    __weak FreeShiAMyInputController *wo = owner;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CandidatePanel *s = ws;
        FreeShiAMyInputController *o = wo;
        if (s && o && s->_presentation == p) [s hideForOwner:o];
    });
}

- (void)hideForOwner:(FreeShiAMyInputController *)owner {
    if (_owner != owner) return;
    _owner = nil;
    _content->_owner = nil;
    [self orderOut:nil];
}

@end
