#import "FreeShiAMyIME.h"
#import <Carbon/Carbon.h>
#import <math.h>

static FSOutputMode gSharedMode = FS_MODE_TRADITIONAL;
static BOOL gSharedFullWidth = NO;
static const NSInteger kZhuyinPageSize = 8;

static FSCodeAssistance loadCodeAssistance(void) {
    NSString *v = [[NSUserDefaults standardUserDefaults] stringForKey:@"CodeAssistance"];
    if ([v isEqualToString:@"practice"]) return FS_ASSIST_PRACTICE;
    if ([v isEqualToString:@"hints"]) return FS_ASSIST_HINTS;
    return FS_ASSIST_OFF;
}

static void saveCodeAssistance(FSCodeAssistance a) {
    static NSString *const names[3] = { @"off", @"practice", @"hints" };
    [[NSUserDefaults standardUserDefaults] setObject:names[a] forKey:@"CodeAssistance"];
}

static inline NSString *strFromUtf8(const char *s, size_t len) {
    return [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *joinStrList(const FSStringList *list, NSString *sep) {
    if (list->count == 0) return @"";
    NSMutableString *out = [NSMutableString string];
    for (uint32_t i = 0; i < list->count; i++) {
        if (i > 0) [out appendString:sep];
        size_t len = 0;
        const char *s = fs_strlist_get(list, i, &len);
        [out appendString:strFromUtf8(s, len)];
    }
    return out;
}

#define ENSURE_MAIN_VOID(sel, arg) \
    if (![NSThread isMainThread]) { \
        [self performSelectorOnMainThread:(sel) withObject:(arg) waitUntilDone:YES]; \
        return; \
    }

@implementation FreeShiAMyInputController {
    FSEngine _engine;
    BOOL _engineInit;
    NSString *_markedCode;

    BOOL _zhuyinActive;
    FSZhuyinLookup _zhuyin;
    NSInteger _zyHighlighted;
    NSInteger _zyExpanded;
    __weak id<IMKTextInput> _zhuyinClient;
}

- (instancetype)initWithServer:(IMKServer *)server delegate:(id)delegate client:(id)inputClient {
    FSDict *dict = fs_shared_dictionary();
    if (!dict) return nil;
    self = [super initWithServer:server delegate:delegate client:inputClient];
    if (!self) return nil;
    fs_engine_init(&_engine, dict);
    _engineInit = YES;
    fs_engine_set_code_assistance(&_engine, loadCodeAssistance());
    _markedCode = @"";
    _zyHighlighted = -1;
    _zyExpanded = -1;
    return self;
}

- (void)dealloc {
    if (_zhuyinActive) fs_zhuyin_lookup_free(&_zhuyin);
    if (_engineInit) fs_engine_free(&_engine);
}

- (BOOL)handleEventOnMain:(NSEvent *)event client:(id)sender {
    if (!event || event.type != NSEventTypeKeyDown) return NO;
    if (![sender conformsToProtocol:@protocol(IMKTextInput)]) return NO;
    id<IMKTextInput> client = sender;

    FSKeyKind kind = FS_KEY_TEXT;
    NSString *text = nil;
    BOOL hasKey = [self decodeEvent:event outKind:&kind outText:&text];

    if (_zhuyinActive) {
        if (_zhuyinClient == client && hasKey) {
            [self handleZhuyinKey:kind text:text forClient:client];
            return YES;
        }
        [self closeZhuyinLookup];
    }
    if (!hasKey) return NO;
    return [self processKey:kind text:text selectIndex:0 forClient:client].handled;
}

- (BOOL)handleEvent:(NSEvent *)event client:(id)sender {
    if ([NSThread isMainThread]) return [self handleEventOnMain:event client:sender];
    __block BOOL handled = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{ handled = [self handleEventOnMain:event client:sender]; });
    return handled;
}

- (void)activateServer:(id)sender {
    ENSURE_MAIN_VOID(_cmd, sender);
    [self closeZhuyinLookup];
    fs_engine_reset(&_engine);
    _markedCode = @"";
    fs_engine_set_mode(&_engine, gSharedMode);
    if (_engine.is_full_width != (bool)gSharedFullWidth) {
        fs_engine_handle(&_engine, FS_KEY_TOGGLE_WIDTH, NULL, 0, 0);
    }
    fs_engine_set_code_assistance(&_engine, loadCodeAssistance());
}

- (void)deactivateServer:(id)sender {
    ENSURE_MAIN_VOID(_cmd, sender);
    [self closeZhuyinLookup];
    if (_markedCode.length > 0 && [sender conformsToProtocol:@protocol(IMKTextInput)]) {
        [self setMarkedText:@"" forClient:sender];
    }
    fs_engine_reset(&_engine);
    _markedCode = @"";
    [[CandidatePanel shared] hideForOwner:self];
}

- (void)commitComposition:(id)sender {
    ENSURE_MAIN_VOID(_cmd, sender);
    [self closeZhuyinLookup];
    if (_engine.code_len == 0 || ![sender conformsToProtocol:@protocol(IMKTextInput)]) return;
    FSInputResult res = fs_engine_handle(&_engine, FS_KEY_RAW_COMMIT, NULL, 0, 0);
    [self presentResult:&res forClient:sender practiceChanged:NO];
}

- (void)hidePalettesOnMain {
    [self closeZhuyinLookup];
    [[CandidatePanel shared] hideForOwner:self];
}

- (void)hidePalettes {
    if ([NSThread isMainThread]) [self hidePalettesOnMain];
    else [self performSelectorOnMainThread:@selector(hidePalettesOnMain) withObject:nil waitUntilDone:YES];
    [super hidePalettes];
}

- (void)willCloseOnMain {
    [self closeZhuyinLookup];
    fs_engine_reset(&_engine);
    _markedCode = @"";
    [[CandidatePanel shared] hideForOwner:self];
}

- (void)inputControllerWillClose {
    if ([NSThread isMainThread]) [self willCloseOnMain];
    else [self performSelectorOnMainThread:@selector(willCloseOnMain) withObject:nil waitUntilDone:YES];
    [super inputControllerWillClose];
}

- (NSMenu *)buildMenu {
    NSString *name = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if (![name isKindOfClass:[NSString class]]) name = @"FreeShiamy";
    NSMenu *m = [[NSMenu alloc] initWithTitle:name];

    static NSString *const titles[8] = {
        @"繁體中文", @"簡體中文", @"英文",
        @"全形英數", @"練習模式", @"最簡碼提示",
        @"注音找字…", @"查詢選取文字的字碼"
    };
    const BOOL checked[8] = {
        _engine.mode == FS_MODE_TRADITIONAL,
        _engine.mode == FS_MODE_SIMPLIFIED,
        _engine.mode == FS_MODE_ENGLISH,
        (BOOL)_engine.is_full_width,
        _engine.code_assistance == FS_ASSIST_PRACTICE,
        _engine.code_assistance == FS_ASSIST_HINTS,
        NO, NO
    };
    for (int i = 0; i < 8; i++) {
        if (i == 3 || i == 6) [m addItem:[NSMenuItem separatorItem]];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:titles[i] action:@selector(menuAction:) keyEquivalent:@""];
        item.target = self;
        item.tag = i;
        item.state = checked[i] ? NSControlStateValueOn : NSControlStateValueOff;
        [m addItem:item];
    }
    return m;
}

- (NSMenu *)menu {
    if ([NSThread isMainThread]) return [self buildMenu];
    __block NSMenu *m = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{ m = [self buildMenu]; });
    return m;
}

- (id<IMKTextInput>)menuClient:(id)sender {
    if ([sender isKindOfClass:[NSDictionary class]]) {
        id c = [(NSDictionary *)sender objectForKey:kIMKCommandClientName];
        if ([c conformsToProtocol:@protocol(IMKTextInput)]) return c;
    }
    id c = [self client];
    return [c conformsToProtocol:@protocol(IMKTextInput)] ? c : nil;
}

- (void)menuAction:(id)sender {
    ENSURE_MAIN_VOID(_cmd, sender);
    NSMenuItem *item = [sender isKindOfClass:[NSMenuItem class]]
        ? sender
        : ([sender isKindOfClass:[NSDictionary class]] ? [(NSDictionary *)sender objectForKey:kIMKCommandMenuItemName] : nil);
    id<IMKTextInput> client = [self menuClient:sender];
    if (!item || !client) return;

    NSInteger tag = item.tag;
    if (tag <= 2) {
        [self closeZhuyinLookup];
        FSInputResult res = fs_engine_set_mode(&_engine, (FSOutputMode)tag);
        gSharedMode = _engine.mode;
        [self presentResult:&res forClient:client practiceChanged:NO];
    } else if (tag <= 5) {
        static const FSKeyKind keys[3] = { FS_KEY_TOGGLE_WIDTH, FS_KEY_TOGGLE_PRACTICE, FS_KEY_TOGGLE_SHORTEST_HINTS };
        [self closeZhuyinLookup];
        [self processKey:keys[tag - 3] text:nil selectIndex:0 forClient:client];
    } else if (tag == 6) {
        if (_zhuyinClient != client || !_zhuyinActive) {
            if (_zhuyinActive) fs_zhuyin_lookup_free(&_zhuyin);
            fs_zhuyin_lookup_init(&_zhuyin, _engine.dict);
            _zhuyinActive = YES;
            _zyHighlighted = -1;
            _zyExpanded = -1;
            _zhuyinClient = client;
        }
        [self showZhuyinLookupForClient:client];
    } else if (tag == 7) {
        [self lookupSelectionForClient:client];
    }
}

- (void)lookupSelectionForClient:(id<IMKTextInput>)client {
    [self closeZhuyinLookup];
    NSRange range = [client selectedRange];
    NSRect caret = [self caretRectForClient:client];
    NSString *sel = (range.location != NSNotFound && range.length >= 1 && range.length <= 32)
        ? [[client attributedSubstringFromRange:range] string] : nil;

    NSMutableArray<NSString *> *chars = [NSMutableArray array];
    for (NSUInteger idx = 0; idx < sel.length && chars.count <= 6; ) {
        NSRange cr = [sel rangeOfComposedCharacterSequenceAtIndex:idx];
        [chars addObject:[sel substringWithRange:cr]];
        idx = NSMaxRange(cr);
    }
    if (chars.count < 1 || chars.count > 6) {
        [[CandidatePanel shared] showMessage:@[@"請先選取一至六個字。"] heading:@"字碼查詢" atCaret:caret owner:self];
        return;
    }

    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:chars.count];
    FSStringList codes;
    fs_strlist_init(&codes);
    for (NSString *ch in chars) {
        const char *u8 = ch.UTF8String;
        fs_dict_codes_for(_engine.dict, u8, strlen(u8), &codes);
        NSString *joined = codes.count ? joinStrList(&codes, @"  ") : @"無字碼";
        [lines addObject:[NSString stringWithFormat:@"%@  %@", ch, joined]];
    }
    fs_strlist_free(&codes);
    [[CandidatePanel shared] showMessage:lines heading:@"字碼查詢" atCaret:caret owner:self];
}

/* ---------------- Panel callbacks ---------------- */

- (void)panelDidSelectIndex:(NSInteger)index {
    if (_zhuyinActive) {
        id<IMKTextInput> c = [self activeZhuyinClient];
        if (!c) return;
        NSInteger pageStart = ((_zyHighlighted >= 0 ? _zyHighlighted : 0) / kZhuyinPageSize) * kZhuyinPageSize;
        [self commitZhuyinCandidateAt:pageStart + index forClient:c];
        return;
    }
    if (_engine.code_len == 0) return;
    id c = [self client];
    if (![c conformsToProtocol:@protocol(IMKTextInput)]) return;
    FSInputResult r = fs_engine_handle(&_engine, FS_KEY_SELECT, NULL, 0, (int32_t)index);
    [self presentResult:&r forClient:c practiceChanged:NO];
}

- (void)panelDidToggleCodesAtIndex:(NSInteger)index {
    id<IMKTextInput> c = [self activeZhuyinClient];
    if (!c) return;
    NSInteger pageStart = ((_zyHighlighted >= 0 ? _zyHighlighted : 0) / kZhuyinPageSize) * kZhuyinPageSize;
    NSInteger absIdx = pageStart + index;
    _zyExpanded = (_zyExpanded == absIdx) ? -1 : absIdx;
    [self showZhuyinLookupForClient:c];
}

- (void)panelDidSelectFirstTone {
    id<IMKTextInput> c = [self activeZhuyinClient];
    if (c) [self handleZhuyinKey:FS_KEY_SPACE text:nil forClient:c];
}

/* ---------------- Zhuyin lookup ---------------- */

- (void)closeZhuyinLookup {
    if (!_zhuyinActive) return;
    fs_zhuyin_lookup_free(&_zhuyin);
    _zhuyinActive = NO;
    _zyHighlighted = -1;
    _zyExpanded = -1;
    _zhuyinClient = nil;
    [[CandidatePanel shared] hideForOwner:self];
}

- (id<IMKTextInput>)activeZhuyinClient {
    id<IMKTextInput> c = _zhuyinClient;
    if (!c || c != [self client]) {
        [self closeZhuyinLookup];
        return nil;
    }
    return c;
}

- (void)commitZhuyinCandidateAt:(NSInteger)index forClient:(id<IMKTextInput>)client {
    if (!_zhuyinActive || index < 0 || (uint32_t)index >= _zhuyin.candidates.count) return;
    size_t len = 0;
    const char *s = fs_strlist_get(&_zhuyin.candidates, (uint32_t)index, &len);
    char copy[64];
    size_t clen = len < sizeof(copy) - 1 ? len : sizeof(copy) - 1;
    memcpy(copy, s, clen);
    copy[clen] = '\0';
    FSInputResult res = fs_engine_commit_zhuyin(&_engine, copy, clen);
    [self closeZhuyinLookup];
    [self presentResult:&res forClient:client practiceChanged:NO];
}

- (void)handleZhuyinKey:(FSKeyKind)kind text:(NSString *)text forClient:(id<IMKTextInput>)client {
    if (!_zhuyinActive) return;
    BOOL edited = NO;
    NSInteger count = (NSInteger)_zhuyin.candidates.count;
    NSInteger pageCount = (count + kZhuyinPageSize - 1) / kZhuyinPageSize;
    NSInteger curPage = (_zyHighlighted >= 0 ? _zyHighlighted : 0) / kZhuyinPageSize;

    switch (kind) {
    case FS_KEY_ESCAPE:
        [self closeZhuyinLookup];
        [self presentResult:NULL forClient:client practiceChanged:NO];
        return;
    case FS_KEY_ENTER:
        if (_zyHighlighted >= 0) [self commitZhuyinCandidateAt:_zyHighlighted forClient:client];
        return;
    case FS_KEY_TEXT:
    case FS_KEY_LITERAL:
        if (text.length > 0) {
            const char *u8 = text.UTF8String;
            edited = fs_zhuyin_lookup_input(&_zhuyin, u8, strlen(u8));
        }
        break;
    case FS_KEY_SPACE:     edited = fs_zhuyin_lookup_select_tone(&_zhuyin, FS_TONE_FIRST); break;
    case FS_KEY_BACKSPACE: edited = fs_zhuyin_lookup_backspace(&_zhuyin); break;
    case FS_KEY_LEFT:
    case FS_KEY_UP:
        if (count > 0) _zyHighlighted = MIN(MAX(0, (_zyHighlighted >= 0) ? _zyHighlighted - 1 : count - 1), count - 1);
        break;
    case FS_KEY_RIGHT:
    case FS_KEY_DOWN:
        if (count > 0) _zyHighlighted = MIN(MAX(0, (_zyHighlighted >= 0) ? _zyHighlighted + 1 : 0), count - 1);
        break;
    case FS_KEY_PAGE_UP:
        if (pageCount > 0) _zyHighlighted = MIN(MAX(0, curPage - 1), pageCount - 1) * kZhuyinPageSize;
        break;
    case FS_KEY_PAGE_DOWN:
        if (pageCount > 0) _zyHighlighted = MIN(MAX(0, curPage + 1), pageCount - 1) * kZhuyinPageSize;
        break;
    case FS_KEY_FIRST_PAGE:
        if (pageCount > 0) _zyHighlighted = 0;
        break;
    default:
        return;
    }

    if (edited) { _zyHighlighted = -1; _zyExpanded = -1; }
    [self showZhuyinLookupForClient:client];
}

- (void)showZhuyinLookupForClient:(id<IMKTextInput>)client {
    if (!_zhuyinActive) return;
    char sylBuf[64];
    size_t sylLen = fs_zhuyin_lookup_syllable(&_zhuyin, sylBuf, sizeof(sylBuf));
    BOOL opening = (sylLen == 0);

    static NSString *const toneNames[6] = { @"全部聲調", @"一聲", @"二聲", @"三聲", @"四聲", @"輕聲" };
    NSString *toneLabel = opening ? nil : toneNames[_zhuyin.tone];

    NSInteger count = (NSInteger)_zhuyin.candidates.count;
    NSInteger pageCount = (count + kZhuyinPageSize - 1) / kZhuyinPageSize;
    NSInteger page = (_zyHighlighted >= 0 ? _zyHighlighted : 0) / kZhuyinPageSize;
    NSInteger pageStart = page * kZhuyinPageSize;
    NSInteger rowCount = MIN(kZhuyinPageSize, MAX(0, count - pageStart));

    NSMutableArray *retainBag = [NSMutableArray arrayWithCapacity:(NSUInteger)(rowCount * 4)];
    FSZhuyinRow rows[8];
    FSStringList prons, codes;
    fs_strlist_init(&prons);
    fs_strlist_init(&codes);

    for (NSInteger i = 0; i < rowCount; i++) {
        NSInteger idx = pageStart + i;
        size_t tlen = 0;
        const char *ts = fs_strlist_get(&_zhuyin.candidates, (uint32_t)idx, &tlen);
        fs_zhuyin_lookup_candidate_pronunciations(&_zhuyin, (uint32_t)idx, &prons);
        fs_zhuyin_lookup_candidate_codes(&_zhuyin, (uint32_t)idx, &codes);

        NSString *tStr = strFromUtf8(ts, tlen);
        NSString *pStr = joinStrList(&prons, @"、");
        NSString *shortest = nil;
        NSString *allC = nil;
        if (codes.count > 0) {
            size_t clen = 0;
            const char *cs = fs_strlist_get(&codes, 0, &clen);
            shortest = strFromUtf8(cs, clen);
            if (_zyExpanded == idx) {
                allC = [NSString stringWithFormat:@"字碼  %@", joinStrList(&codes, @"  ")];
            }
        }
        [retainBag addObject:tStr];
        [retainBag addObject:pStr];
        if (shortest) [retainBag addObject:shortest];
        if (allC) [retainBag addObject:allC];

        rows[i] = (FSZhuyinRow){
            tStr, pStr, shortest, allC,
            codes.count > 1, (_zyExpanded == idx), (_zyHighlighted == idx)
        };
    }
    fs_strlist_free(&prons);
    fs_strlist_free(&codes);

    NSString *status = rowCount == 0
        ? (opening ? @"用標準注音鍵位輸入一個音節。" : @"找不到符合這個注音的字。") : nil;
    NSString *pageDesc = (pageCount > 1) ? [NSString stringWithFormat:@"%ld / %ld", (long)(page + 1), (long)pageCount] : nil;
    NSString *heading = opening ? @"注音找字" : [NSString stringWithFormat:@"注音找字　%@", strFromUtf8(sylBuf, sylLen)];

    [[CandidatePanel shared] showZhuyinLookupWithHeading:heading
                                               toneLabel:toneLabel
                                                    rows:rows
                                                rowCount:rowCount
                                                  status:status
                                         pageDescription:pageDesc
                                                 atCaret:[self caretRectForClient:client]
                                                   owner:self];
    (void)retainBag;
}

/* ---------------- Event decoding & Engine presentation ---------------- */

- (BOOL)decodeEvent:(NSEvent *)event outKind:(FSKeyKind *)outKind outText:(NSString **)outText {
    NSEventModifierFlags mods = event.modifierFlags;
    if (mods & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) return NO;
    BOOL shift = (mods & NSEventModifierFlagShift) != 0;

    switch (event.keyCode) {
    case kVK_Space:            *outKind = shift ? FS_KEY_TOGGLE_WIDTH : FS_KEY_SPACE; return YES;
    case kVK_Return:
    case kVK_ANSI_KeypadEnter: *outKind = FS_KEY_ENTER; return YES;
    case kVK_Delete:           *outKind = FS_KEY_BACKSPACE; return YES;
    case kVK_Escape:           *outKind = FS_KEY_ESCAPE; return YES;
    case kVK_LeftArrow:        *outKind = FS_KEY_LEFT; return YES;
    case kVK_RightArrow:       *outKind = FS_KEY_RIGHT; return YES;
    case kVK_UpArrow:          *outKind = FS_KEY_UP; return YES;
    case kVK_DownArrow:        *outKind = FS_KEY_DOWN; return YES;
    case kVK_PageUp:           *outKind = FS_KEY_PAGE_UP; return YES;
    case kVK_PageDown:         *outKind = FS_KEY_PAGE_DOWN; return YES;
    default: break;
    }

    NSString *chars = event.characters;
    if (chars.length == 0) return NO;
    NSCharacterSet *ctrl = NSCharacterSet.controlCharacterSet;
    BOOL allAsciiLetters = YES;
    for (NSUInteger i = 0; i < chars.length; i++) {
        unichar u = [chars characterAtIndex:i];
        if ([ctrl characterIsMember:u] || (u >= 0xF700 && u <= 0xF8FF)) return NO;
        if (!((u >= 'A' && u <= 'Z') || (u >= 'a' && u <= 'z'))) allAsciiLetters = NO;
    }

    if (shift) {
        if (_zhuyinActive || _engine.code_len > 0) {
            if ([chars isEqualToString:@"<"]) { *outKind = FS_KEY_PAGE_UP; return YES; }
            if ([chars isEqualToString:@">"]) { *outKind = FS_KEY_PAGE_DOWN; return YES; }
            if ([chars isEqualToString:@"?"]) { *outKind = FS_KEY_FIRST_PAGE; return YES; }
        }
        if (allAsciiLetters) {
            if (!_zhuyinActive && _engine.mode != FS_MODE_ENGLISH) {
                BOOL capsLock = (mods & NSEventModifierFlagCapsLock) != 0;
                chars = capsLock ? chars.uppercaseString : chars.lowercaseString;
            }
            *outKind = FS_KEY_LITERAL;
            *outText = chars;
            return YES;
        }
    }
    if ([chars isEqualToString:@"*"] || [chars isEqualToString:@"?"]) {
        *outKind = FS_KEY_LITERAL; *outText = chars; return YES;
    }
    *outKind = FS_KEY_TEXT; *outText = chars; return YES;
}

- (FSInputResult)processKey:(FSKeyKind)kind text:(NSString *)text selectIndex:(int32_t)selIdx
                  forClient:(id<IMKTextInput>)client {
    FSOutputMode oldMode = _engine.mode;
    bool oldFW = _engine.is_full_width;
    FSCodeAssistance oldAssist = _engine.code_assistance;

    const char *u8 = text ? text.UTF8String : NULL;
    FSInputResult res = fs_engine_handle(&_engine, kind, u8, u8 ? strlen(u8) : 0, selIdx);

    if (_engine.mode != oldMode) gSharedMode = _engine.mode;
    if (_engine.is_full_width != oldFW) gSharedFullWidth = _engine.is_full_width ? YES : NO;
    if (_engine.code_assistance != oldAssist) saveCodeAssistance(_engine.code_assistance);

    BOOL practiceChanged = ((_engine.code_assistance == FS_ASSIST_PRACTICE) != (oldAssist == FS_ASSIST_PRACTICE));
    [self presentResult:&res forClient:client practiceChanged:practiceChanged];
    return res;
}

- (void)presentResult:(const FSInputResult *)result
            forClient:(id<IMKTextInput>)client
      practiceChanged:(BOOL)practiceChanged {
    if (result && result->has_committed) {
        [client insertText:strFromUtf8(result->committed, result->committed_len)
          replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
        _markedCode = @"";
    }

    char dispBuf[160];
    size_t dispLen = fs_engine_display_code(&_engine, dispBuf, sizeof(dispBuf));
    NSString *displayCode = strFromUtf8(dispBuf, dispLen);
    if (![_markedCode isEqualToString:displayCode]) [self setMarkedText:displayCode forClient:client];

    BOOL rejected = (result && result->rejected);
    if (rejected) NSBeep();

    CandidatePanel *panel = [CandidatePanel shared];
    uint32_t pageStart = (uint32_t)(_engine.page * FS_PAGE_SIZE);
    if (pageStart < _engine.candidates.count) {
        uint32_t pageEnd = pageStart + FS_PAGE_SIZE;
        if (pageEnd > _engine.candidates.count) pageEnd = _engine.candidates.count;
        uint32_t n = pageEnd - pageStart;
        NSMutableArray<NSString *> *texts = [NSMutableArray arrayWithCapacity:n];
        for (uint32_t i = 0; i < n; i++) {
            size_t len = 0;
            const char *s = fs_strlist_get(&_engine.candidates, pageStart + i, &len);
            [texts addObject:strFromUtf8(s, len)];
        }
        NSInteger selCount = (_engine.selectable_count > pageStart)
            ? MIN((NSInteger)n, (NSInteger)(_engine.selectable_count - pageStart)) : 0;
        int32_t pc = fs_engine_page_count(&_engine);
        NSString *paging = (pc > 1) ? [NSString stringWithFormat:@"%d / %d", _engine.page + 1, pc] : nil;
        NSString *hint = (rejected && _engine.has_last_code_hint)
            ? strFromUtf8(_engine.last_code_hint, _engine.last_code_hint_len) : nil;

        [panel showCandidates:texts
              selectableCount:selCount
             highlightedIndex:_engine.highlighted_index
                         code:displayCode
              pageDescription:paging
                     codeHint:hint
                 isPracticing:(_engine.code_assistance == FS_ASSIST_PRACTICE)
                      atCaret:[self caretRectForClient:client]
                        owner:self];
    } else if (result && result->has_committed && _engine.has_last_code_hint && _engine.last_code_hint_len > 0) {
        [panel showMessage:@[strFromUtf8(_engine.last_code_hint, _engine.last_code_hint_len)]
                   heading:@"字碼提示" atCaret:[self caretRectForClient:client] owner:self];
    } else if (practiceChanged) {
        NSString *msg = (_engine.code_assistance == FS_ASSIST_PRACTICE)
            ? @"已開啟。若長碼被攔下，請改用提示的最簡碼。" : @"已關閉。";
        [panel showMessage:@[msg] heading:@"練習模式" atCaret:[self caretRectForClient:client] owner:self];
    } else {
        [panel hideForOwner:self];
    }
}

- (void)setMarkedText:(NSString *)text forClient:(id<IMKTextInput>)client {
    _markedCode = [text copy];
    [client setMarkedText:text
           selectionRange:NSMakeRange(text.length, 0)
         replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
}

- (NSRect)caretRectForClient:(id<IMKTextInput>)client {
    NSRect rect = NSZeroRect;
    [client attributesForCharacterIndex:0 lineHeightRectangle:&rect];
    if (!isfinite(rect.origin.x) || !isfinite(rect.origin.y) ||
        !isfinite(rect.size.width) || !isfinite(rect.size.height)) {
        return NSZeroRect;
    }
    return rect;
}

@end
