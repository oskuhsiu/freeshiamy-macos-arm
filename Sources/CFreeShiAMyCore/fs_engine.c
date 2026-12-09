#include "fs_dict_internal.h"
#include <stdlib.h>
#include <string.h>

enum {
    LOOKUP_COMPOSING = 0,
    LOOKUP_CHOOSING_HOMOPHONE_BASE = 1,
    LOOKUP_ENTERING_PRONUNCIATION = 2,
    LOOKUP_CHOOSING_HOMOPHONE = 3,
    LOOKUP_CHOOSING_PRONUNCIATION = 4
};

/* ---------------- Zhuyin keyboard mapping ---------------- */

static const char ZY_INITIALS[] = "1qaz2wsxedcrfv5tgbyhn"; /* 21 -> U+3105..U+3119 */
static const char ZY_MEDIALS[]  = "ujm";                   /*  3 -> U+3127..U+3129 */
static const char ZY_FINALS[]   = "8ik,9ol.0p;/-";         /* 13 -> U+311A..U+3126 */
static const char ZY_TONES[]    = "6347";                  /*  4 -> ˊ ˇ ˋ ˙ */
static const uint16_t ZY_TONE_CPS[4] = { 0x02CA, 0x02C7, 0x02CB, 0x02D9 };

static inline char ascii_lower(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static uint32_t zhuyin_key_to_symbol(char key) {
    const char *p;
    if ((p = strchr(ZY_INITIALS, key))) return 0x3105U + (uint32_t)(p - ZY_INITIALS);
    if ((p = strchr(ZY_MEDIALS, key)))  return 0x3127U + (uint32_t)(p - ZY_MEDIALS);
    if ((p = strchr(ZY_FINALS, key)))   return 0x311AU + (uint32_t)(p - ZY_FINALS);
    if ((p = strchr(ZY_TONES, key)))    return ZY_TONE_CPS[p - ZY_TONES];
    return 0;
}

static char zhuyin_symbol_to_key(uint32_t cp) {
    if (cp >= 0x3105U && cp <= 0x3119U) return ZY_INITIALS[cp - 0x3105U];
    if (cp >= 0x311AU && cp <= 0x3126U) return ZY_FINALS[cp - 0x311AU];
    if (cp >= 0x3127U && cp <= 0x3129U) return ZY_MEDIALS[cp - 0x3127U];
    if (cp == 0x02CA) return '6';
    if (cp == 0x02C7) return '3';
    if (cp == 0x02CB) return '4';
    if (cp == 0x02D9) return '7';
    if (cp == 0x02C9) return ' ';
    return 0;
}

bool fs_zhuyin_is_symbol_key(uint32_t cp) {
    return cp < 128 && cp != 0 && zhuyin_key_to_symbol((char)cp) != 0;
}

bool fs_zhuyin_is_tone_key(uint32_t cp) {
    return cp == '6' || cp == '3' || cp == '4' || cp == '7';
}

size_t fs_zhuyin_display(const char *keys, size_t len, char *out_buf, size_t out_cap) {
    uint32_t syms[16];
    size_t count = 0;
    for (size_t i = 0; i < len && count < 16; i++) {
        uint32_t sym = zhuyin_key_to_symbol(ascii_lower(keys[i]));
        if (sym != 0) syms[count++] = sym;
    }
    if (count > 0 && syms[count - 1] == 0x02D9U) {
        memmove(syms + 1, syms, (count - 1) * sizeof(uint32_t));
        syms[0] = 0x02D9U;
    }
    size_t out_pos = 0;
    char enc[4];
    for (size_t i = 0; i < count; i++) {
        size_t n = fs_utf8_encode(syms[i], enc);
        if (out_pos + n < out_cap) memcpy(out_buf + out_pos, enc, n);
        out_pos += n;
    }
    if (out_cap > 0) out_buf[out_pos < out_cap ? out_pos : out_cap - 1] = '\0';
    return out_pos;
}

/* ---------------- Engine helpers ---------------- */

static inline FSInputResult res_passthrough(void) {
    FSInputResult r = { false, false, false, NULL, 0 };
    return r;
}

static inline FSInputResult res_consumed(void) {
    FSInputResult r = { true, false, false, NULL, 0 };
    return r;
}

static inline FSInputResult res_invalid(void) {
    FSInputResult r = { true, true, false, NULL, 0 };
    return r;
}

static bool ensure_commit_buf(FSEngine *e, size_t need) {
    if (need + 1 <= e->commit_cap) return true;
    size_t cap = e->commit_cap ? e->commit_cap * 2 : 64;
    while (cap < need + 1) cap *= 2;
    char *nb = realloc(e->commit_buf, cap);
    if (!nb) return false;
    e->commit_buf = nb;
    e->commit_cap = cap;
    return true;
}

static FSInputResult res_committed(FSEngine *e, bool handled, const char *s, size_t len) {
    FSInputResult r = { handled, false, false, NULL, 0 };
    if (s != NULL) {
        if (ensure_commit_buf(e, len)) {
            if (len > 0) memcpy(e->commit_buf, s, len);
            e->commit_buf[len] = '\0';
            r.has_committed = true;
            r.committed = e->commit_buf;
            r.committed_len = len;
        }
    }
    return r;
}

static size_t code_scalar_count(const FSEngine *e) {
    size_t pos = 0, n = 0;
    uint32_t cp;
    while (pos < e->code_len) {
        pos += fs_utf8_decode(e->code + pos, e->code_len - pos, &cp);
        n++;
    }
    return n;
}

static void normalized_code(const FSEngine *e, char out[FS_MAX_CODE_BYTES]) {
    for (size_t i = 0; i < e->code_len; i++) out[i] = ascii_lower(e->code[i]);
    out[e->code_len] = '\0';
}

static bool has_raw_text(const FSEngine *e) {
    return e->code_len > 0 &&
           e->lookup != LOOKUP_CHOOSING_HOMOPHONE &&
           e->lookup != LOOKUP_CHOOSING_PRONUNCIATION;
}

static bool is_root_key(uint32_t cp) {
    if (cp >= 'a' && cp <= 'z') return true;
    return cp == ',' || cp == '.' || cp == '\'' || cp == '[' || cp == ']' || cp == '*' || cp == '?';
}

static bool is_wildcard_byte(char c) {
    return c == '[' || c == ']' || c == '*' || c == '?';
}

static int suffix_idx(char c) {
    static const char s[] = FS_SUFFIXES;
    for (int i = 0; i < 8; i++) if (s[i] == c) return i;
    return -1;
}

static int command_mode(const char *norm, size_t len) {
    if (len == 3 && memcmp(norm, ",,t", 3) == 0) return FS_MODE_TRADITIONAL;
    if (len == 4 && memcmp(norm, ",,ct", 4) == 0) return FS_MODE_SIMPLIFIED;
    return -1;
}

static void show_candidates(FSEngine *e, uint32_t selectable) {
    e->selectable_count = selectable;
    e->page = 0;
    e->highlighted_index = selectable > 0 ? 0 : -1;
    e->has_explicit_highlight = false;
}

void fs_engine_init(FSEngine *engine, FSDict *dict) {
    memset(engine, 0, sizeof(*engine));
    engine->dict = dict;
    engine->highlighted_index = -1;
    fs_strlist_init(&engine->candidates);
}

void fs_engine_free(FSEngine *engine) {
    fs_strlist_free(&engine->candidates);
    free(engine->commit_buf);
    memset(engine, 0, sizeof(*engine));
}

void fs_engine_reset(FSEngine *engine) {
    engine->code_len = 0;
    engine->code[0] = '\0';
    engine->lookup = LOOKUP_COMPOSING;
    engine->matched_wildcard = false;
    engine->has_last_code_hint = false;
    engine->last_code_hint_len = 0;
    engine->last_code_hint[0] = '\0';
    fs_strlist_clear(&engine->candidates);
    show_candidates(engine, 0);
}

int32_t fs_engine_page_count(const FSEngine *engine) {
    return (int32_t)((engine->candidates.count + FS_PAGE_SIZE - 1) / FS_PAGE_SIZE);
}

bool fs_engine_is_keyboard_selectable(const FSEngine *engine, int32_t page_index) {
    if (page_index < 0 || page_index >= FS_PAGE_SIZE) return false;
    uint32_t abs_idx = (uint32_t)(engine->page * FS_PAGE_SIZE + page_index);
    return abs_idx < engine->selectable_count;
}

size_t fs_engine_display_code(const FSEngine *engine, char *out_buf, size_t out_cap) {
    if (engine->lookup == LOOKUP_ENTERING_PRONUNCIATION ||
        engine->lookup == LOOKUP_CHOOSING_PRONUNCIATION) {
        static const char prefix[] = "\xE6\xB3\xA8\xE9\x9F\xB3\xEF\xBC\x9A"; /* "注音：" */
        size_t plen = sizeof(prefix) - 1;
        char norm[FS_MAX_CODE_BYTES];
        normalized_code(engine, norm);
        const char *keys = engine->code_len > 2 ? norm + 2 : "";
        size_t klen = engine->code_len > 2 ? engine->code_len - 2 : 0;
        char zy[64];
        size_t zlen = fs_zhuyin_display(keys, klen, zy, sizeof(zy));
        size_t total = plen + zlen;
        if (out_cap > 0) {
            size_t cp1 = plen < out_cap - 1 ? plen : out_cap - 1;
            memcpy(out_buf, prefix, cp1);
            size_t rem = out_cap - 1 - cp1;
            size_t cp2 = zlen < rem ? zlen : rem;
            memcpy(out_buf + cp1, zy, cp2);
            out_buf[cp1 + cp2] = '\0';
        }
        return total;
    }
    if (out_cap > 0) {
        size_t n = engine->code_len < out_cap - 1 ? engine->code_len : out_cap - 1;
        memcpy(out_buf, engine->code, n);
        out_buf[n] = '\0';
    }
    return engine->code_len;
}

void fs_engine_set_code_assistance(FSEngine *engine, FSCodeAssistance assist) {
    if (engine->code_assistance == assist) return;
    engine->code_assistance = assist;
    engine->has_last_code_hint = false;
    engine->last_code_hint_len = 0;
    engine->last_code_hint[0] = '\0';
}

FSInputResult fs_engine_set_mode(FSEngine *engine, FSOutputMode mode) {
    if (mode == engine->mode) return res_consumed();
    char raw[FS_MAX_CODE_BYTES];
    size_t raw_len = 0;
    bool emit_raw = (mode == FS_MODE_ENGLISH && has_raw_text(engine));
    if (emit_raw) {
        raw_len = engine->code_len;
        memcpy(raw, engine->code, raw_len + 1);
    }
    engine->mode = mode;
    fs_engine_reset(engine);
    return emit_raw ? res_committed(engine, true, raw, raw_len) : res_consumed();
}

static void engine_refresh(FSEngine *e) {
    e->has_last_code_hint = false;
    e->last_code_hint_len = 0;
    e->last_code_hint[0] = '\0';
    e->lookup = LOOKUP_COMPOSING;
    e->matched_wildcard = false;

    char norm[FS_MAX_CODE_BYTES];
    normalized_code(e, norm);
    const char *query = norm;
    size_t qlen = e->code_len;

    if (qlen >= 2 && query[0] == '\'' && query[1] == ';') {
        e->lookup = LOOKUP_ENTERING_PRONUNCIATION;
        fs_strlist_clear(&e->candidates);
        show_candidates(e, 0);
        return;
    }

    FSStringList exact;
    fs_strlist_init(&exact);

    if (qlen > 1 && query[0] == '\'') {
        fs_dict_exact(e->dict, query, qlen, &exact);
        if (exact.count == 0) {
            query++;
            qlen--;
            e->lookup = LOOKUP_CHOOSING_HOMOPHONE_BASE;
        }
    }

    if (exact.count == 0 && qlen > 0) {
        fs_dict_exact(e->dict, query, qlen, &exact);
    }

    if (exact.count == 0) {
        bool has_wild = false;
        for (size_t i = 0; i < qlen; i++) {
            if (is_wildcard_byte(query[i])) { has_wild = true; break; }
        }
        if (has_wild) {
            e->matched_wildcard = true;
            fs_dict_wildcard(e->dict, query, qlen, &e->candidates);
            show_candidates(e, e->candidates.count);
            fs_strlist_free(&exact);
            return;
        }
        if (qlen > 1) {
            int sj = suffix_idx(query[qlen - 1]);
            if (sj >= 0) {
                FSStringList base;
                fs_strlist_init(&base);
                fs_dict_exact(e->dict, query, qlen - 1, &base);
                if ((uint32_t)(sj + 1) < base.count) {
                    size_t vlen = 0;
                    const char *v = fs_strlist_get(&base, (uint32_t)(sj + 1), &vlen);
                    fs_strlist_append(&exact, v, vlen);
                }
                fs_strlist_free(&base);
            }
        }
    }

    uint32_t exact_cnt = exact.count;
    fs_strlist_clear(&e->candidates);
    for (uint32_t i = 0; i < exact_cnt; i++) {
        size_t vlen = 0;
        const char *v = fs_strlist_get(&exact, i, &vlen);
        fs_strlist_append(&e->candidates, v, vlen);
    }

    if (qlen > 0) {
        FSStringList pref;
        fs_strlist_init(&pref);
        fs_dict_prefix(e->dict, query, qlen, &pref);
        for (uint32_t i = 0; i < pref.count; i++) {
            size_t plen = 0;
            const char *pv = fs_strlist_get(&pref, i, &plen);
            bool dup = false;
            for (uint32_t j = 0; j < exact_cnt; j++) {
                size_t elen = 0;
                const char *ev = fs_strlist_get(&exact, j, &elen);
                if (elen == plen && memcmp(ev, pv, plen) == 0) { dup = true; break; }
            }
            if (!dup) fs_strlist_append(&e->candidates, pv, plen);
        }
        fs_strlist_free(&pref);
    }

    fs_strlist_free(&exact);
    show_candidates(e, exact_cnt);
}

static bool compute_code_hint(FSEngine *e, const char *val, size_t val_len,
                              int shorter_than, char out_hint[FS_MAX_CODE_BYTES],
                              size_t *out_len) {
    if (e->code_assistance != FS_ASSIST_HINTS) {
        if (shorter_than >= 0) return false;
        FSStringList codes;
        fs_strlist_init(&codes);
        fs_dict_codes_for(e->dict, val, val_len, &codes);
        bool ok = false;
        if (codes.count > 0) {
            size_t hlen = 0;
            const char *h = fs_strlist_get(&codes, 0, &hlen);
            if (hlen < FS_MAX_CODE_BYTES) {
                memcpy(out_hint, h, hlen + 1);
                *out_len = hlen;
                ok = true;
            }
        }
        fs_strlist_free(&codes);
        return ok;
    }

    size_t hlen = 0;
    if (!fs_dict_shortest_unique_code(e->dict, val, val_len, out_hint, FS_MAX_CODE_BYTES, &hlen)) {
        return false;
    }
    if (shorter_than >= 0) {
        /* Count unicode scalars in hint */
        size_t pos = 0, sc = 0;
        uint32_t cp;
        while (pos < hlen) { pos += fs_utf8_decode(out_hint + pos, hlen - pos, &cp); sc++; }
        if ((int)sc >= shorter_than) return false;
    }
    *out_len = hlen;
    return true;
}

static FSInputResult engine_commit(FSEngine *e, const char *val, size_t val_len,
                                   const char *hint, size_t hint_len) {
    char stack_out[256];
    char *out_ptr = stack_out;
    size_t out_len = val_len;
    if (e->mode == FS_MODE_SIMPLIFIED) {
        size_t needed = fs_dict_simplified(e->dict, val, val_len, stack_out, sizeof(stack_out));
        if (needed >= sizeof(stack_out)) {
            out_ptr = malloc(needed + 1);
            fs_dict_simplified(e->dict, val, val_len, out_ptr, needed + 1);
        }
        out_len = needed;
    } else {
        if (val_len >= sizeof(stack_out)) out_ptr = malloc(val_len + 1);
        memcpy(out_ptr, val, val_len);
        out_ptr[val_len] = '\0';
    }

    char saved_hint[FS_MAX_CODE_BYTES];
    bool has_hint = (hint != NULL);
    if (has_hint) {
        if (hint_len >= FS_MAX_CODE_BYTES) hint_len = FS_MAX_CODE_BYTES - 1;
        memcpy(saved_hint, hint, hint_len);
        saved_hint[hint_len] = '\0';
    }

    fs_engine_reset(e);
    if (has_hint) {
        memcpy(e->last_code_hint, saved_hint, hint_len + 1);
        e->last_code_hint_len = hint_len;
        e->has_last_code_hint = true;
    }

    FSInputResult r = res_committed(e, true, out_ptr, out_len);
    if (out_ptr != stack_out) free(out_ptr);
    return r;
}

static FSInputResult engine_insert_literal(FSEngine *e, const char *text, size_t len, bool always_handle) {
    char raw[FS_MAX_CODE_BYTES];
    size_t raw_len = 0;
    bool had_raw = has_raw_text(e);
    if (had_raw) {
        raw_len = e->code_len;
        memcpy(raw, e->code, raw_len + 1);
    }
    if (e->code_len > 0) fs_engine_reset(e);

    if (e->is_full_width) {
        size_t cap = raw_len + len * 4 + 8;
        char *buf = malloc(cap);
        size_t pos = 0;
        if (had_raw) { memcpy(buf, raw, raw_len); pos = raw_len; }
        size_t p = 0;
        while (p < len) {
            uint32_t cp = 0;
            size_t adv = fs_utf8_decode(text + p, len - p, &cp);
            p += adv;
            uint32_t mapped = cp;
            if (cp == 0x20) mapped = 0x3000;
            else if (cp >= 0x21 && cp <= 0x7E) mapped = cp + 0xFEE0;
            char enc[4];
            size_t en = fs_utf8_encode(mapped, enc);
            memcpy(buf + pos, enc, en);
            pos += en;
        }
        buf[pos] = '\0';
        FSInputResult r = res_committed(e, true, buf, pos);
        free(buf);
        return r;
    }

    if (always_handle) {
        size_t total = (had_raw ? raw_len : 0) + len;
        char *buf = malloc(total + 1);
        size_t pos = 0;
        if (had_raw) { memcpy(buf, raw, raw_len); pos = raw_len; }
        if (len > 0) memcpy(buf + pos, text, len);
        buf[total] = '\0';
        FSInputResult r = res_committed(e, true, buf, total);
        free(buf);
        return r;
    }

    return had_raw ? res_committed(e, false, raw, raw_len) : res_passthrough();
}

static FSInputResult engine_change_page(FSEngine *e, int32_t index) {
    if (e->candidates.count == 0) return e->code_len == 0 ? res_passthrough() : res_invalid();
    int32_t pc = fs_engine_page_count(e);
    if (index < 0) index = 0;
    if (index >= pc) index = pc - 1;
    e->page = index;
    e->highlighted_index = fs_engine_is_keyboard_selectable(e, 0) ? 0 : -1;
    e->has_explicit_highlight = false;
    return res_consumed();
}

static FSInputResult engine_move_highlight(FSEngine *e, int32_t delta) {
    if (!fs_engine_is_keyboard_selectable(e, e->highlighted_index)) {
        return e->code_len == 0 ? res_passthrough() : res_invalid();
    }
    int32_t current_idx = e->page * FS_PAGE_SIZE + e->highlighted_index;
    int32_t abs_idx = current_idx + delta;
    if (abs_idx < 0) abs_idx = 0;
    if (abs_idx >= (int32_t)e->selectable_count) abs_idx = (int32_t)e->selectable_count - 1;
    if (abs_idx != current_idx) e->has_explicit_highlight = true;
    e->page = abs_idx / FS_PAGE_SIZE;
    e->highlighted_index = abs_idx % FS_PAGE_SIZE;
    return res_consumed();
}

static FSInputResult engine_select(FSEngine *e, int32_t index, bool allow_preview) {
    if (index < 0 || index >= FS_PAGE_SIZE) return res_invalid();
    uint32_t abs_idx = (uint32_t)(e->page * FS_PAGE_SIZE + index);
    if (abs_idx >= e->candidates.count) return res_invalid();
    bool kb_sel = fs_engine_is_keyboard_selectable(e, index);
    if (!allow_preview && !kb_sel) return res_invalid();

    size_t vlen = 0;
    const char *vptr = fs_strlist_get(&e->candidates, abs_idx, &vlen);
    /* Copy value because subsequent refreshes/resets mutate e->candidates */
    char vbuf[128];
    char *val = vlen < sizeof(vbuf) ? vbuf : malloc(vlen + 1);
    memcpy(val, vptr, vlen + 1);

    uint32_t cp = 0;
    bool is_single_scalar = (vlen > 0 && fs_utf8_decode(val, vlen, &cp) == vlen);

    if (e->lookup == LOOKUP_CHOOSING_HOMOPHONE_BASE && kb_sel && is_single_scalar) {
        fs_dict_homophones(e->dict, val, vlen, &e->candidates);
        if (e->candidates.count == 0) fs_strlist_append(&e->candidates, val, vlen);
        e->lookup = LOOKUP_CHOOSING_HOMOPHONE;
        show_candidates(e, e->candidates.count);
        if (val != vbuf) free(val);
        return res_consumed();
    }

    bool is_root_comp = (e->lookup == LOOKUP_COMPOSING && !e->matched_wildcard);
    bool is_exact_sel = (is_root_comp && kb_sel);
    size_t cur_code_chars = code_scalar_count(e);

    if (e->code_assistance == FS_ASSIST_PRACTICE && is_exact_sel) {
        FSStringList codes;
        fs_strlist_init(&codes);
        fs_dict_codes_for(e->dict, val, vlen, &codes);
        if (codes.count > 0) {
            size_t hlen = 0;
            const char *h = fs_strlist_get(&codes, 0, &hlen);
            size_t pos = 0, hchars = 0;
            uint32_t hcp;
            while (pos < hlen) { pos += fs_utf8_decode(h + pos, hlen - pos, &hcp); hchars++; }
            if (hchars < cur_code_chars) {
                size_t copy_len = hlen < FS_MAX_CODE_BYTES - 1 ? hlen : FS_MAX_CODE_BYTES - 1;
                memcpy(e->last_code_hint, h, copy_len);
                e->last_code_hint[copy_len] = '\0';
                e->last_code_hint_len = copy_len;
                e->has_last_code_hint = true;
                fs_strlist_free(&codes);
                if (val != vbuf) free(val);
                return res_invalid();
            }
        }
        fs_strlist_free(&codes);
    }

    bool compare_len = is_root_comp && (e->code_assistance == FS_ASSIST_HINTS || is_exact_sel);
    char hint[FS_MAX_CODE_BYTES];
    size_t hint_len = 0;
    bool has_hint = compute_code_hint(e, val, vlen, compare_len ? (int)cur_code_chars : -1,
                                      hint, &hint_len);
    FSInputResult r = engine_commit(e, val, vlen, has_hint ? hint : NULL, hint_len);
    if (val != vbuf) free(val);
    return r;
}

static FSInputResult engine_append(FSEngine *e, const char *text, size_t len, size_t limit) {
    if (code_scalar_count(e) >= limit || e->code_len + len >= FS_MAX_CODE_BYTES) {
        return res_invalid();
    }
    memcpy(e->code + e->code_len, text, len);
    e->code_len += len;
    e->code[e->code_len] = '\0';
    engine_refresh(e);
    return res_consumed();
}

static FSInputResult engine_set_cmd_mode(FSEngine *e, FSOutputMode mode) {
    e->mode = mode;
    fs_engine_reset(e);
    return res_consumed();
}

static FSInputResult engine_toggle_practice_cmd(FSEngine *e) {
    fs_engine_reset(e);
    fs_engine_set_code_assistance(e, e->code_assistance == FS_ASSIST_PRACTICE ? FS_ASSIST_OFF : FS_ASSIST_PRACTICE);
    return res_consumed();
}

static FSInputResult engine_space(FSEngine *e) {
    if (e->code_len == 0) return engine_insert_literal(e, " ", 1, false);
    char norm[FS_MAX_CODE_BYTES];
    normalized_code(e, norm);
    int cm = command_mode(norm, e->code_len);
    if (cm >= 0) return engine_set_cmd_mode(e, (FSOutputMode)cm);
    if (e->code_len == 4 && memcmp(norm, ",,sp", 4) == 0) return engine_toggle_practice_cmd(e);

    switch (e->lookup) {
    case LOOKUP_ENTERING_PRONUNCIATION: {
        const char *pron = e->code_len > 2 ? norm + 2 : "";
        size_t plen = e->code_len > 2 ? e->code_len - 2 : 0;
        bool match_tone = plen > 0 && fs_zhuyin_is_tone_key((unsigned char)pron[plen - 1]);
        FSStringList vals;
        fs_strlist_init(&vals);
        fs_dict_pronunciation(e->dict, pron, plen, match_tone, &vals);
        if (vals.count == 0) {
            fs_strlist_free(&vals);
            return res_invalid();
        }
        e->lookup = LOOKUP_CHOOSING_PRONUNCIATION;
        fs_strlist_free(&e->candidates);
        e->candidates = vals;
        show_candidates(e, e->candidates.count);
        return res_consumed();
    }
    case LOOKUP_CHOOSING_HOMOPHONE: {
        int32_t pc = fs_engine_page_count(e);
        if (pc <= 0) return res_invalid();
        return engine_change_page(e, (e->page + 1) % pc);
    }
    default:
        return engine_select(e, e->highlighted_index, false);
    }
}

static FSInputResult engine_input(FSEngine *e, const char *text, size_t len) {
    if (len == 0) return res_passthrough();
    if (e->mode == FS_MODE_ENGLISH) return engine_insert_literal(e, text, len, false);

    uint32_t cp = 0;
    size_t adv = fs_utf8_decode(text, len, &cp);
    if (adv != len) return engine_insert_literal(e, text, len, false);

    uint32_t key = (cp >= 'A' && cp <= 'Z') ? (cp + 32) : cp;

    if (e->lookup == LOOKUP_ENTERING_PRONUNCIATION) {
        if (!fs_zhuyin_is_symbol_key(key)) return res_invalid();
        return engine_append(e, text, len, 6);
    }

    if (key >= '0' && key <= '9') {
        int32_t digit = (int32_t)(key - '0');
        if (e->code_len == 0) return engine_insert_literal(e, text, len, false);
        char norm[FS_MAX_CODE_BYTES];
        normalized_code(e, norm);
        int cm = command_mode(norm, e->code_len);
        if (cm >= 0 && digit == 0) return engine_set_cmd_mode(e, (FSOutputMode)cm);
        if (e->code_len == 4 && memcmp(norm, ",,sp", 4) == 0 && digit == 0) {
            return engine_toggle_practice_cmd(e);
        }
        if (e->selectable_count > 0) return engine_select(e, digit, false);

        if (e->code_len + 1 < FS_MAX_CODE_BYTES) {
            norm[e->code_len] = (char)key;
            norm[e->code_len + 1] = '\0';
            FSStringList pref;
            fs_strlist_init(&pref);
            fs_dict_prefix(e->dict, norm, e->code_len + 1, &pref);
            bool has_pref = pref.count > 0;
            fs_strlist_free(&pref);
            if (has_pref) {
                uint32_t mlen = fs_dict_max_code_length(e->dict);
                size_t limit = (mlen > 5 ? mlen : 5) + 1;
                return engine_append(e, text, len, limit);
            }
        }
        return res_invalid();
    }

    if (e->lookup == LOOKUP_CHOOSING_HOMOPHONE || e->lookup == LOOKUP_CHOOSING_PRONUNCIATION) {
        fs_engine_reset(e);
    }

    bool is_pron_prefix = (e->code_len == 1 && e->code[0] == '\'' && key == ';');
    bool is_root = is_root_key(key);
    bool is_imported = false;
    if (!is_pron_prefix && !is_root && fs_dict_has_input_key(e->dict, key)) {
        if (e->code_len > 0) {
            is_imported = true;
        } else {
            char kbuf[4];
            size_t klen = fs_utf8_encode(key, kbuf);
            FSStringList pref;
            fs_strlist_init(&pref);
            fs_dict_prefix(e->dict, kbuf, klen, &pref);
            is_imported = pref.count > 0;
            fs_strlist_free(&pref);
        }
    }
    if (!is_pron_prefix && !is_root && !is_imported) {
        return engine_insert_literal(e, text, len, false);
    }

    uint32_t mlen = fs_dict_max_code_length(e->dict);
    size_t lookup_prefix = (e->code_len > 0 && e->code[0] == '\'') ? 1 : 0;
    size_t limit = (mlen > 5 ? mlen : 5) + lookup_prefix;
    return engine_append(e, text, len, limit);
}

FSInputResult fs_engine_handle(FSEngine *engine, FSKeyKind kind,
                               const char *text, size_t text_len, int32_t select_index) {
    switch (kind) {
    case FS_KEY_TEXT:
        return engine_input(engine, text ? text : "", text_len);
    case FS_KEY_LITERAL:
        return engine_insert_literal(engine, text ? text : "", text_len, engine->mode != FS_MODE_ENGLISH);
    case FS_KEY_SPACE:
        return engine_space(engine);
    case FS_KEY_ENTER:
    case FS_KEY_RAW_COMMIT: {
        if (kind == FS_KEY_ENTER && engine->has_explicit_highlight) {
            return engine_select(engine, engine->highlighted_index, false);
        }
        if (engine->code_len == 0) return res_passthrough();
        char raw[FS_MAX_CODE_BYTES];
        size_t raw_len = 0;
        bool had_raw = has_raw_text(engine);
        if (had_raw) {
            raw_len = engine->code_len;
            memcpy(raw, engine->code, raw_len + 1);
        }
        fs_engine_reset(engine);
        return had_raw ? res_committed(engine, true, raw, raw_len) : res_consumed();
    }
    case FS_KEY_BACKSPACE: {
        if (engine->code_len == 0) return res_passthrough();
        if (engine->lookup != LOOKUP_CHOOSING_HOMOPHONE &&
            engine->lookup != LOOKUP_CHOOSING_PRONUNCIATION) {
            /* Remove last UTF-8 scalar */
            while (engine->code_len > 0) {
                engine->code_len--;
                if (((unsigned char)engine->code[engine->code_len] & 0xC0) != 0x80) break;
            }
            engine->code[engine->code_len] = '\0';
        }
        engine_refresh(engine);
        return res_consumed();
    }
    case FS_KEY_ESCAPE:
        if (engine->code_len == 0) return res_passthrough();
        fs_engine_reset(engine);
        return res_consumed();
    case FS_KEY_LEFT:
    case FS_KEY_UP:
        return engine_move_highlight(engine, -1);
    case FS_KEY_RIGHT:
    case FS_KEY_DOWN:
        return engine_move_highlight(engine, 1);
    case FS_KEY_PAGE_UP:
        return engine_change_page(engine, engine->page - 1);
    case FS_KEY_PAGE_DOWN:
        return engine_change_page(engine, engine->page + 1);
    case FS_KEY_FIRST_PAGE:
        return engine_change_page(engine, 0);
    case FS_KEY_TOGGLE_WIDTH:
        engine->is_full_width = !engine->is_full_width;
        return res_consumed();
    case FS_KEY_TOGGLE_PRACTICE:
        fs_engine_set_code_assistance(engine,
            engine->code_assistance == FS_ASSIST_PRACTICE ? FS_ASSIST_OFF : FS_ASSIST_PRACTICE);
        return res_consumed();
    case FS_KEY_TOGGLE_SHORTEST_HINTS:
        fs_engine_set_code_assistance(engine,
            engine->code_assistance == FS_ASSIST_HINTS ? FS_ASSIST_OFF : FS_ASSIST_HINTS);
        return res_consumed();
    case FS_KEY_SELECT:
        return engine_select(engine, select_index, true);
    }
    return res_passthrough();
}

FSInputResult fs_engine_commit_zhuyin(FSEngine *engine, const char *text, size_t text_len) {
    char hint[FS_MAX_CODE_BYTES];
    size_t hint_len = 0;
    bool has_hint = compute_code_hint(engine, text, text_len, -1, hint, &hint_len);
    return engine_commit(engine, text, text_len, has_hint ? hint : NULL, hint_len);
}

/* ---------------- ZhuyinLookup ---------------- */

static char tone_suffix_char(FSZhuyinTone tone) {
    switch (tone) {
    case FS_TONE_SECOND:  return '6';
    case FS_TONE_THIRD:   return '3';
    case FS_TONE_FOURTH:  return '4';
    case FS_TONE_NEUTRAL: return '7';
    default:              return 0;
    }
}

static size_t build_syllable_code(const FSZhuyinLookup *l, char out[8]) {
    size_t n = 0;
    if (l->initial)   out[n++] = l->initial;
    if (l->medial)    out[n++] = l->medial;
    if (l->final_key) out[n++] = l->final_key;
    out[n] = '\0';
    return n;
}

static void zhuyin_refresh(FSZhuyinLookup *l) {
    char base[8];
    size_t blen = build_syllable_code(l, base);
    if (blen == 0) {
        fs_strlist_clear(&l->candidates);
        return;
    }
    char ts = tone_suffix_char(l->tone);
    if (ts) { base[blen++] = ts; base[blen] = '\0'; }
    fs_dict_pronunciation(l->dict, base, blen, l->tone != FS_TONE_NONE, &l->candidates);
}

void fs_zhuyin_lookup_init(FSZhuyinLookup *lookup, FSDict *dict) {
    memset(lookup, 0, sizeof(*lookup));
    lookup->dict = dict;
    fs_strlist_init(&lookup->candidates);
}

void fs_zhuyin_lookup_free(FSZhuyinLookup *lookup) {
    fs_strlist_free(&lookup->candidates);
    memset(lookup, 0, sizeof(*lookup));
}

bool fs_zhuyin_lookup_select_tone(FSZhuyinLookup *lookup, FSZhuyinTone tone) {
    char base[8];
    if (build_syllable_code(lookup, base) == 0) return false;
    lookup->tone = tone;
    zhuyin_refresh(lookup);
    return true;
}

bool fs_zhuyin_lookup_input(FSZhuyinLookup *lookup, const char *text, size_t len) {
    if (!text || len == 0) return false;
    uint32_t cp = 0;
    if (fs_utf8_decode(text, len, &cp) != len) return false;
    if (cp >= 'A' && cp <= 'Z') cp += 32;

    char mapped = zhuyin_symbol_to_key(cp);
    char key = mapped ? mapped : (cp < 128 ? (char)cp : 0);
    if (key == 0) return false;

    if (key == ' ') return fs_zhuyin_lookup_select_tone(lookup, FS_TONE_FIRST);
    if (key == '6') return fs_zhuyin_lookup_select_tone(lookup, FS_TONE_SECOND);
    if (key == '3') return fs_zhuyin_lookup_select_tone(lookup, FS_TONE_THIRD);
    if (key == '4') return fs_zhuyin_lookup_select_tone(lookup, FS_TONE_FOURTH);
    if (key == '7') return fs_zhuyin_lookup_select_tone(lookup, FS_TONE_NEUTRAL);

    if (strchr(ZY_INITIALS, key))      lookup->initial = key;
    else if (strchr(ZY_MEDIALS, key))  lookup->medial = key;
    else if (strchr(ZY_FINALS, key))   lookup->final_key = key;
    else return false;

    zhuyin_refresh(lookup);
    return true;
}

bool fs_zhuyin_lookup_backspace(FSZhuyinLookup *lookup) {
    if (lookup->tone != FS_TONE_NONE)     lookup->tone = FS_TONE_NONE;
    else if (lookup->final_key != 0)      lookup->final_key = 0;
    else if (lookup->medial != 0)         lookup->medial = 0;
    else if (lookup->initial != 0)        lookup->initial = 0;
    else return false;

    zhuyin_refresh(lookup);
    return true;
}

size_t fs_zhuyin_lookup_syllable(const FSZhuyinLookup *lookup, char *out_buf, size_t out_cap) {
    char code[8];
    size_t n = build_syllable_code(lookup, code);
    char ts = tone_suffix_char(lookup->tone);
    if (ts) { code[n++] = ts; code[n] = '\0'; }
    return fs_zhuyin_display(code, n, out_buf, out_cap);
}

void fs_zhuyin_lookup_candidate_pronunciations(const FSZhuyinLookup *lookup,
                                               uint32_t index, FSStringList *out) {
    fs_strlist_clear(out);
    if (index >= lookup->candidates.count) return;
    size_t clen = 0;
    const char *cand = fs_strlist_get(&lookup->candidates, index, &clen);

    char base[8];
    size_t blen = build_syllable_code(lookup, base);
    if (blen == 0) return;

    static const FSZhuyinTone all_tones[5] = {
        FS_TONE_FIRST, FS_TONE_SECOND, FS_TONE_THIRD, FS_TONE_FOURTH, FS_TONE_NEUTRAL
    };
    const FSZhuyinTone *tones = all_tones;
    int tcount = 5;
    FSZhuyinTone single_tone = lookup->tone;
    if (single_tone != FS_TONE_NONE) {
        tones = &single_tone;
        tcount = 1;
    }

    FSStringList vals;
    fs_strlist_init(&vals);
    for (int i = 0; i < tcount; i++) {
        char reading[8];
        memcpy(reading, base, blen);
        size_t rlen = blen;
        char ts = tone_suffix_char(tones[i]);
        if (ts) reading[rlen++] = ts;
        reading[rlen] = '\0';

        fs_dict_pronunciation(lookup->dict, reading, rlen, true, &vals);
        for (uint32_t j = 0; j < vals.count; j++) {
            size_t vlen = 0;
            const char *v = fs_strlist_get(&vals, j, &vlen);
            if (vlen == clen && memcmp(v, cand, clen) == 0) {
                char disp[32];
                size_t dlen = fs_zhuyin_display(reading, rlen, disp, sizeof(disp));
                fs_strlist_append(out, disp, dlen);
                break;
            }
        }
    }
    fs_strlist_free(&vals);
}

void fs_zhuyin_lookup_candidate_codes(const FSZhuyinLookup *lookup,
                                      uint32_t index, FSStringList *out) {
    fs_strlist_clear(out);
    if (index >= lookup->candidates.count) return;
    size_t clen = 0;
    const char *cand = fs_strlist_get(&lookup->candidates, index, &clen);
    fs_dict_codes_for(lookup->dict, cand, clen, out);
}
