#ifndef FS_NO_TEXT_LOADER

#include "fs_dict_internal.h"
#include <ctype.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char *code;
    size_t code_len;
    uint32_t code_chars; /* unicode scalar count */
    uint32_t order;      /* first-seen table order */
    uint32_t *val_ids;
    uint32_t val_count;
    uint32_t val_cap;
} TextCodeEntry;

typedef struct {
    char *reading;
    size_t r_len;
    char *syllable;
    size_t s_len;
    uint32_t *val_ids;
    uint32_t val_count;
    uint32_t val_cap;
} TextPhoneticEntry;

typedef struct {
    uint32_t src;
    char *dst;
    size_t dst_len;
} TextSimpEntry;

/* Simple open-addressing string->uint32 hash table */
typedef struct {
    char **keys;
    uint32_t *lens;
    uint32_t *vals;
    uint32_t cap;
    uint32_t count;
} StrMap;

static uint64_t fnv1a(const char *s, size_t len) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (unsigned char)s[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static void strmap_init(StrMap *m, uint32_t cap) {
    m->cap = cap < 16 ? 16 : cap;
    m->count = 0;
    m->keys = calloc(m->cap, sizeof(char *));
    m->lens = calloc(m->cap, sizeof(uint32_t));
    m->vals = calloc(m->cap, sizeof(uint32_t));
}

static void strmap_free(StrMap *m, bool free_keys) {
    if (free_keys && m->keys) {
        for (uint32_t i = 0; i < m->cap; i++) free(m->keys[i]);
    }
    free(m->keys);
    free(m->lens);
    free(m->vals);
    memset(m, 0, sizeof(*m));
}

static void strmap_grow(StrMap *m) {
    StrMap nm;
    strmap_init(&nm, m->cap * 2);
    for (uint32_t i = 0; i < m->cap; i++) {
        if (!m->keys[i]) continue;
        uint32_t mask = nm.cap - 1;
        uint32_t slot = (uint32_t)fnv1a(m->keys[i], m->lens[i]) & mask;
        while (nm.keys[slot]) slot = (slot + 1) & mask;
        nm.keys[slot] = m->keys[i];
        nm.lens[slot] = m->lens[i];
        nm.vals[slot] = m->vals[i];
        nm.count++;
    }
    free(m->keys);
    free(m->lens);
    free(m->vals);
    *m = nm;
}

static bool strmap_get(const StrMap *m, const char *k, size_t len, uint32_t *out) {
    if (m->cap == 0) return false;
    uint32_t mask = m->cap - 1;
    uint32_t slot = (uint32_t)fnv1a(k, len) & mask;
    while (m->keys[slot]) {
        if (m->lens[slot] == len && memcmp(m->keys[slot], k, len) == 0) {
            if (out) *out = m->vals[slot];
            return true;
        }
        slot = (slot + 1) & mask;
    }
    return false;
}

static uint32_t strmap_intern(StrMap *m, const char *k, size_t len, uint32_t new_val, bool *inserted) {
    if ((m->count + 1) * 10 >= m->cap * 7) strmap_grow(m);
    uint32_t mask = m->cap - 1;
    uint32_t slot = (uint32_t)fnv1a(k, len) & mask;
    while (m->keys[slot]) {
        if (m->lens[slot] == len && memcmp(m->keys[slot], k, len) == 0) {
            if (inserted) *inserted = false;
            return m->vals[slot];
        }
        slot = (slot + 1) & mask;
    }
    char *dup = malloc(len + 1);
    memcpy(dup, k, len);
    dup[len] = '\0';
    m->keys[slot] = dup;
    m->lens[slot] = (uint32_t)len;
    m->vals[slot] = new_val;
    m->count++;
    if (inserted) *inserted = true;
    return new_val;
}

struct FSTextStore {
    /* Interned output values (shared by codes & phonetics) */
    FSStringList val_pool;
    StrMap val_to_id;

    /* Codes stored in table order */
    TextCodeEntry *codes;
    uint32_t code_count;
    uint32_t code_cap;
    StrMap code_to_idx;

    /* Lex-sorted indices into codes[] for fast prefix lookup */
    uint32_t *lex_order;

    /* Non-ASCII input keys if any */
    uint32_t *extra_keys;
    uint32_t extra_key_count;
    uint64_t ascii_keys_lo;
    uint64_t ascii_keys_hi;

    /* Reverse index: val_id -> code indices */
    os_unfair_lock rev_lock;
    uint32_t *rev_off;
    uint32_t *rev_codes;
    _Atomic bool rev_built;

    /* Phonetics */
    TextPhoneticEntry *runs;
    uint32_t run_count;
    uint32_t run_cap;
    StrMap reading_to_run;
    uint32_t *first_reading; /* val_id -> run index (UINT32_MAX = none) */
    uint32_t first_reading_cap;

    /* Simplified */
    TextSimpEntry *simp;
    uint32_t simp_count;
};

static bool is_ws(unsigned char c) {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\v' || c == '\f';
}

static size_t count_utf8_scalars(const char *s, size_t len) {
    size_t pos = 0, n = 0;
    uint32_t cp;
    while (pos < len) {
        pos += fs_utf8_decode(s + pos, len - pos, &cp);
        n++;
    }
    return n;
}

static void lower_ascii_buf(const char *src, size_t len, char *dst) {
    for (size_t i = 0; i < len; i++) {
        char c = src[i];
        dst[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
    }
    dst[len] = '\0';
}

static uint32_t intern_value(FSTextStore *s, const char *val, size_t len) {
    uint32_t existing = 0;
    if (strmap_get(&s->val_to_id, val, len, &existing)) return existing;
    uint32_t id = s->val_pool.count;
    fs_strlist_append(&s->val_pool, val, len);
    bool ins = false;
    strmap_intern(&s->val_to_id, val, len, id, &ins);
    return id;
}

static void add_input_key(FSTextStore *s, FSDict *dict, uint32_t cp) {
    if (cp < 64) {
        s->ascii_keys_lo |= (1ULL << cp);
        dict->input_keys_lo |= (1ULL << cp);
    } else if (cp < 128) {
        s->ascii_keys_hi |= (1ULL << (cp - 64));
        dict->input_keys_hi |= (1ULL << (cp - 64));
    } else {
        for (uint32_t i = 0; i < s->extra_key_count; i++) {
            if (s->extra_keys[i] == cp) return;
        }
        s->extra_keys = realloc(s->extra_keys, (s->extra_key_count + 1) * sizeof(uint32_t));
        s->extra_keys[s->extra_key_count++] = cp;
    }
}

typedef void (*CinRowCallback)(const char *code, size_t code_len,
                               const char *val, size_t val_len, void *ctx);

static void parse_cin_text(const char *text, size_t len, CinRowCallback cb, void *ctx) {
    if (!text || len == 0) return;
    size_t pos = 0;
    if (len >= 3 && (unsigned char)text[0] == 0xEF &&
        (unsigned char)text[1] == 0xBB && (unsigned char)text[2] == 0xBF) {
        pos = 3;
    }

    /* Pass 1: check if %chardef begin exists */
    bool has_sections = false;
    size_t scan = pos;
    while (scan < len) {
        size_t ls = scan;
        while (scan < len && text[scan] != '\n' && text[scan] != '\r') scan++;
        size_t le = scan;
        while (scan < len && (text[scan] == '\n' || text[scan] == '\r')) scan++;

        while (ls < le && is_ws((unsigned char)text[ls])) ls++;
        while (le > ls && is_ws((unsigned char)text[le - 1])) le--;
        if (le - ls >= 14 && text[ls] == '%') {
            /* tokenize first two words lowercased */
            char w1[16] = {0}, w2[16] = {0};
            size_t p = ls, i1 = 0, i2 = 0;
            while (p < le && !is_ws((unsigned char)text[p]) && i1 < 15) {
                char c = text[p++];
                w1[i1++] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
            }
            while (p < le && is_ws((unsigned char)text[p])) p++;
            while (p < le && !is_ws((unsigned char)text[p]) && i2 < 15) {
                char c = text[p++];
                w2[i2++] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
            }
            while (p < le && is_ws((unsigned char)text[p])) p++;
            if (p == le && strcmp(w1, "%chardef") == 0 && strcmp(w2, "begin") == 0) {
                has_sections = true;
                break;
            }
        }
    }

    bool in_section = !has_sections;
    char *code_buf = NULL;
    size_t code_cap = 0;

    while (pos < len) {
        size_t ls = pos;
        while (pos < len && text[pos] != '\n' && text[pos] != '\r') pos++;
        size_t le = pos;
        while (pos < len && (text[pos] == '\n' || text[pos] == '\r')) pos++;

        while (ls < le && is_ws((unsigned char)text[ls])) ls++;
        while (le > ls && is_ws((unsigned char)text[le - 1])) le--;
        if (ls == le) continue;

        if (text[ls] == '%') {
            char w1[16] = {0}, w2[16] = {0};
            size_t p = ls, i1 = 0, i2 = 0;
            while (p < le && !is_ws((unsigned char)text[p]) && i1 < 15) {
                char c = text[p++];
                w1[i1++] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
            }
            while (p < le && is_ws((unsigned char)text[p])) p++;
            while (p < le && !is_ws((unsigned char)text[p]) && i2 < 15) {
                char c = text[p++];
                w2[i2++] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
            }
            while (p < le && is_ws((unsigned char)text[p])) p++;
            if (p == le && strcmp(w1, "%chardef") == 0) {
                if (strcmp(w2, "begin") == 0) in_section = true;
                else if (strcmp(w2, "end") == 0) in_section = false;
            }
            continue;
        }
        if (!in_section) continue;
        if (le - ls >= 2 && text[ls] == '#' && text[ls + 1] == ' ') continue;

        size_t sep = ls;
        while (sep < le && !is_ws((unsigned char)text[sep])) sep++;
        if (sep == le) continue;
        size_t clen = sep - ls;
        size_t vs = sep;
        while (vs < le && is_ws((unsigned char)text[vs])) vs++;
        if (vs == le) continue;
        size_t vlen = le - vs;

        if (clen + 1 > code_cap) {
            code_cap = clen + 64;
            code_buf = realloc(code_buf, code_cap);
        }
        lower_ascii_buf(text + ls, clen, code_buf);
        cb(code_buf, clen, text + vs, vlen, ctx);
    }
    free(code_buf);
}

typedef struct {
    FSTextStore *store;
    FSDict *dict;
} LoadCtx;

static void on_table_row(const char *code, size_t code_len, const char *val, size_t val_len, void *vctx) {
    LoadCtx *ctx = (LoadCtx *)vctx;
    FSTextStore *s = ctx->store;
    uint32_t vid = intern_value(s, val, val_len);

    uint32_t cidx = 0;
    bool inserted = false;
    if (!strmap_get(&s->code_to_idx, code, code_len, &cidx)) {
        if (s->code_count == s->code_cap) {
            s->code_cap = s->code_cap ? s->code_cap * 2 : 64;
            s->codes = realloc(s->codes, s->code_cap * sizeof(TextCodeEntry));
        }
        cidx = s->code_count++;
        strmap_intern(&s->code_to_idx, code, code_len, cidx, &inserted);
        TextCodeEntry *e = &s->codes[cidx];
        e->code = malloc(code_len + 1);
        memcpy(e->code, code, code_len + 1);
        e->code_len = code_len;
        e->code_chars = (uint32_t)count_utf8_scalars(code, code_len);
        e->order = cidx;
        e->val_ids = NULL;
        e->val_count = 0;
        e->val_cap = 0;
        if (e->code_chars > ctx->dict->max_code_len) {
            ctx->dict->max_code_len = e->code_chars;
        }
        size_t p = 0;
        uint32_t cp;
        while (p < code_len) {
            p += fs_utf8_decode(code + p, code_len - p, &cp);
            add_input_key(s, ctx->dict, cp);
        }
    }

    TextCodeEntry *e = &s->codes[cidx];
    for (uint32_t i = 0; i < e->val_count; i++) {
        if (e->val_ids[i] == vid) return;
    }
    if (e->val_count == e->val_cap) {
        e->val_cap = e->val_cap ? e->val_cap * 2 : 4;
        e->val_ids = realloc(e->val_ids, e->val_cap * sizeof(uint32_t));
    }
    e->val_ids[e->val_count++] = vid;
}

static void on_phonetic_row(const char *reading, size_t r_len, const char *raw_val, size_t raw_len, void *vctx) {
    FSTextStore *s = (FSTextStore *)vctx;
    /* Strip " #" comment */
    size_t vlen = raw_len;
    for (size_t i = 0; i + 1 < raw_len; i++) {
        if (raw_val[i] == ' ' && raw_val[i + 1] == '#') {
            vlen = i;
            break;
        }
    }
    while (vlen > 0 && (raw_val[vlen - 1] == ' ' || raw_val[vlen - 1] == '\t')) vlen--;
    size_t vs = 0;
    while (vs < vlen && (raw_val[vs] == ' ' || raw_val[vs] == '\t')) vs++;
    raw_val += vs;
    vlen -= vs;
    if (vlen == 0) return;

    uint32_t cp = 0;
    if (fs_utf8_decode(raw_val, vlen, &cp) != vlen) return; /* must be single unicode scalar */

    uint32_t vid = intern_value(s, raw_val, vlen);
    if (vid >= s->first_reading_cap) {
        uint32_t ncap = s->first_reading_cap ? s->first_reading_cap * 2 : 256;
        while (ncap <= vid) ncap *= 2;
        uint32_t old_cap = s->first_reading_cap;
        s->first_reading = realloc(s->first_reading, ncap * sizeof(uint32_t));
        for (uint32_t i = old_cap; i < ncap; i++) s->first_reading[i] = UINT32_MAX;
        s->first_reading_cap = ncap;
    }

    uint32_t ridx = 0;
    if (s->run_count > 0 && s->runs[s->run_count - 1].r_len == r_len &&
        memcmp(s->runs[s->run_count - 1].reading, reading, r_len) == 0) {
        ridx = s->run_count - 1;
    } else {
        if (s->run_count == s->run_cap) {
            s->run_cap = s->run_cap ? s->run_cap * 2 : 64;
            s->runs = realloc(s->runs, s->run_cap * sizeof(TextPhoneticEntry));
        }
        ridx = s->run_count++;
        TextPhoneticEntry *re = &s->runs[ridx];
        re->reading = malloc(r_len + 1);
        memcpy(re->reading, reading, r_len + 1);
        re->r_len = r_len;
        size_t slen = r_len;
        if (slen > 0 && fs_zhuyin_is_tone_key((unsigned char)reading[slen - 1])) slen--;
        re->syllable = malloc(slen + 1);
        memcpy(re->syllable, reading, slen);
        re->syllable[slen] = '\0';
        re->s_len = slen;
        re->val_ids = NULL;
        re->val_count = 0;
        re->val_cap = 0;
    }
    if (s->first_reading[vid] == UINT32_MAX) s->first_reading[vid] = ridx;

    TextPhoneticEntry *re = &s->runs[ridx];
    for (uint32_t i = 0; i < re->val_count; i++) {
        if (re->val_ids[i] == vid) return;
    }
    if (re->val_count == re->val_cap) {
        re->val_cap = re->val_cap ? re->val_cap * 2 : 8;
        re->val_ids = realloc(re->val_ids, re->val_cap * sizeof(uint32_t));
    }
    re->val_ids[re->val_count++] = vid;
}

static int cmp_lex_idx(void *ctx, const void *a, const void *b) {
    const FSTextStore *s = (const FSTextStore *)ctx;
    uint32_t ia = *(const uint32_t *)a;
    uint32_t ib = *(const uint32_t *)b;
    const TextCodeEntry *ca = &s->codes[ia];
    const TextCodeEntry *cb = &s->codes[ib];
    size_t m = ca->code_len < cb->code_len ? ca->code_len : cb->code_len;
    int r = memcmp(ca->code, cb->code, m);
    if (r != 0) return r;
    return (ca->code_len < cb->code_len) ? -1 : ((ca->code_len > cb->code_len) ? 1 : 0);
}

static int cmp_uint32(const void *a, const void *b) {
    uint32_t x = *(const uint32_t *)a;
    uint32_t y = *(const uint32_t *)b;
    return (x < y) ? -1 : ((x > y) ? 1 : 0);
}

static int cmp_simp_entry(const void *a, const void *b) {
    uint32_t x = ((const TextSimpEntry *)a)->src;
    uint32_t y = ((const TextSimpEntry *)b)->src;
    return (x < y) ? -1 : ((x > y) ? 1 : 0);
}

FSDict *fs_dict_load_text(const char *table, size_t table_len,
                          const char *phonetics, size_t phonetics_len,
                          const char *simplified, size_t simplified_len) {
    FSDict *dict = calloc(1, sizeof(FSDict));
    if (!dict) return NULL;
    dict->lock = OS_UNFAIR_LOCK_INIT;

    FSTextStore *s = calloc(1, sizeof(FSTextStore));
    if (!s) { free(dict); return NULL; }
    s->rev_lock = OS_UNFAIR_LOCK_INIT;
    fs_strlist_init(&s->val_pool);
    strmap_init(&s->val_to_id, 256);
    strmap_init(&s->code_to_idx, 256);
    strmap_init(&s->reading_to_run, 64);

    LoadCtx lctx = { s, dict };
    parse_cin_text(table, table_len, on_table_row, &lctx);
    if (s->code_count == 0) {
        dict->custom = s;
        fs_dict_free(dict);
        return NULL;
    }

    s->lex_order = malloc(s->code_count * sizeof(uint32_t));
    for (uint32_t i = 0; i < s->code_count; i++) s->lex_order[i] = i;
    qsort_r(s->lex_order, s->code_count, sizeof(uint32_t), s, cmp_lex_idx);

    if (phonetics && phonetics_len > 0) {
        parse_cin_text(phonetics, phonetics_len, on_phonetic_row, s);
    }

    if (simplified && simplified_len > 0) {
        uint32_t cap = 64;
        s->simp = malloc(cap * sizeof(TextSimpEntry));
        size_t pos = 0;
        while (pos < simplified_len) {
            size_t ls = pos;
            while (pos < simplified_len && simplified[pos] != '\n' && simplified[pos] != '\r') pos++;
            size_t le = pos;
            while (pos < simplified_len && (simplified[pos] == '\n' || simplified[pos] == '\r')) pos++;
            while (ls < le && is_ws((unsigned char)simplified[ls])) ls++;
            size_t sep = ls;
            while (sep < le && !is_ws((unsigned char)simplified[sep])) sep++;
            if (sep == le) continue;
            uint32_t src_cp = 0;
            if (fs_utf8_decode(simplified + ls, sep - ls, &src_cp) != sep - ls) continue;
            size_t ts = sep;
            while (ts < le && is_ws((unsigned char)simplified[ts])) ts++;
            size_t te = ts;
            while (te < le && !is_ws((unsigned char)simplified[te])) te++;
            if (te == ts) continue;

            if (s->simp_count == cap) {
                cap *= 2;
                s->simp = realloc(s->simp, cap * sizeof(TextSimpEntry));
            }
            char *dst = malloc(te - ts + 1);
            memcpy(dst, simplified + ts, te - ts);
            dst[te - ts] = '\0';
            s->simp[s->simp_count].src = src_cp;
            s->simp[s->simp_count].dst = dst;
            s->simp[s->simp_count].dst_len = te - ts;
            s->simp_count++;
        }
        if (s->simp_count > 1) {
            qsort(s->simp, s->simp_count, sizeof(TextSimpEntry), cmp_simp_entry);
            /* Keep last entry for duplicate sources (matching Swift dictionary assignment) */
            uint32_t out_n = 0;
            for (uint32_t i = 0; i < s->simp_count; i++) {
                if (out_n > 0 && s->simp[out_n - 1].src == s->simp[i].src) {
                    free(s->simp[out_n - 1].dst);
                    s->simp[out_n - 1] = s->simp[i];
                } else {
                    s->simp[out_n++] = s->simp[i];
                }
            }
            s->simp_count = out_n;
        }
    }

    dict->custom = s;
    return dict;
}

void fs_text_store_free(FSTextStore *s) {
    if (!s) return;
    fs_strlist_free(&s->val_pool);
    strmap_free(&s->val_to_id, true);
    strmap_free(&s->code_to_idx, true);
    strmap_free(&s->reading_to_run, true);
    for (uint32_t i = 0; i < s->code_count; i++) {
        free(s->codes[i].code);
        free(s->codes[i].val_ids);
    }
    free(s->codes);
    free(s->lex_order);
    free(s->extra_keys);
    free(s->rev_off);
    free(s->rev_codes);
    for (uint32_t i = 0; i < s->run_count; i++) {
        free(s->runs[i].reading);
        free(s->runs[i].syllable);
        free(s->runs[i].val_ids);
    }
    free(s->runs);
    free(s->first_reading);
    for (uint32_t i = 0; i < s->simp_count; i++) free(s->simp[i].dst);
    free(s->simp);
    free(s);
}

void fs_text_input_keys(const FSTextStore *s, FSStringList *out) {
    for (int c = 0; c < 64; c++) {
        if ((s->ascii_keys_lo >> c) & 1ULL) {
            char ch = (char)c;
            fs_strlist_append(out, &ch, 1);
        }
    }
    for (int c = 0; c < 64; c++) {
        if ((s->ascii_keys_hi >> c) & 1ULL) {
            char ch = (char)(c + 64);
            fs_strlist_append(out, &ch, 1);
        }
    }
    char buf[4];
    for (uint32_t i = 0; i < s->extra_key_count; i++) {
        size_t n = fs_utf8_encode(s->extra_keys[i], buf);
        fs_strlist_append(out, buf, n);
    }
}

void fs_text_exact(const FSTextStore *s, const char *code, size_t len, FSStringList *out) {
    char stack_buf[64];
    char *low = len < sizeof(stack_buf) ? stack_buf : malloc(len + 1);
    lower_ascii_buf(code, len, low);
    uint32_t cidx = 0;
    if (strmap_get(&s->code_to_idx, low, len, &cidx)) {
        const TextCodeEntry *e = &s->codes[cidx];
        for (uint32_t i = 0; i < e->val_count; i++) {
            size_t vlen = 0;
            const char *v = fs_strlist_get(&s->val_pool, e->val_ids[i], &vlen);
            fs_strlist_append(out, v, vlen);
        }
    }
    if (low != stack_buf) free(low);
}

void fs_text_prefix(const FSTextStore *s, const char *code, size_t len, FSStringList *out) {
    char stack_buf[64];
    char *low = len < sizeof(stack_buf) ? stack_buf : malloc(len + 1);
    lower_ascii_buf(code, len, low);

    /* Binary search lex_order for first code >= low */
    uint32_t lo = 0, hi = s->code_count;
    while (lo < hi) {
        uint32_t mid = lo + ((hi - lo) >> 1);
        const TextCodeEntry *e = &s->codes[s->lex_order[mid]];
        size_t m = e->code_len < len ? e->code_len : len;
        int cmp = memcmp(e->code, low, m);
        if (cmp < 0 || (cmp == 0 && e->code_len < len)) lo = mid + 1;
        else hi = mid;
    }

    uint32_t match_cap = 64, match_cnt = 0;
    uint32_t *longer = malloc(match_cap * sizeof(uint32_t));
    int exact_idx = -1;
    for (uint32_t i = lo; i < s->code_count; i++) {
        uint32_t ci = s->lex_order[i];
        const TextCodeEntry *e = &s->codes[ci];
        if (e->code_len < len || memcmp(e->code, low, len) != 0) break;
        if (e->code_len == len) {
            exact_idx = (int)ci;
        } else {
            if (match_cnt == match_cap) {
                match_cap *= 2;
                longer = realloc(longer, match_cap * sizeof(uint32_t));
            }
            longer[match_cnt++] = ci;
        }
    }
    if (low != stack_buf) free(low);

    /* Preserve exact table order for longer matches */
    if (match_cnt > 1) qsort(longer, match_cnt, sizeof(uint32_t), cmp_uint32);

    uint64_t *seen = calloc((s->val_pool.count + 63) / 64 + 1, sizeof(uint64_t));
    if (exact_idx >= 0) {
        const TextCodeEntry *e = &s->codes[exact_idx];
        for (uint32_t k = 0; k < e->val_count; k++) {
            uint32_t vid = e->val_ids[k];
            if (!(seen[vid >> 6] & (1ULL << (vid & 63)))) {
                seen[vid >> 6] |= (1ULL << (vid & 63));
                size_t vlen = 0;
                const char *v = fs_strlist_get(&s->val_pool, vid, &vlen);
                fs_strlist_append(out, v, vlen);
            }
        }
    }
    for (uint32_t i = 0; i < match_cnt; i++) {
        const TextCodeEntry *e = &s->codes[longer[i]];
        for (uint32_t k = 0; k < e->val_count; k++) {
            uint32_t vid = e->val_ids[k];
            if (!(seen[vid >> 6] & (1ULL << (vid & 63)))) {
                seen[vid >> 6] |= (1ULL << (vid & 63));
                size_t vlen = 0;
                const char *v = fs_strlist_get(&s->val_pool, vid, &vlen);
                fs_strlist_append(out, v, vlen);
            }
        }
    }
    free(seen);
    free(longer);
}

void fs_text_wildcard(const FSTextStore *s, const char *pat, size_t len, FSStringList *out) {
    char stack_buf[64];
    char *low = len < sizeof(stack_buf) ? stack_buf : malloc(len + 1);
    lower_ascii_buf(pat, len, low);

    uint64_t *seen = calloc((s->val_pool.count + 63) / 64 + 1, sizeof(uint64_t));
    for (uint32_t i = 0; i < s->code_count; i++) {
        const TextCodeEntry *e = &s->codes[i];
        if (!fs_wildcard_match_bytes(e->code, e->code_len, low, len)) continue;
        for (uint32_t k = 0; k < e->val_count; k++) {
            uint32_t vid = e->val_ids[k];
            if (!(seen[vid >> 6] & (1ULL << (vid & 63)))) {
                seen[vid >> 6] |= (1ULL << (vid & 63));
                size_t vlen = 0;
                const char *v = fs_strlist_get(&s->val_pool, vid, &vlen);
                fs_strlist_append(out, v, vlen);
            }
        }
    }
    free(seen);
    if (low != stack_buf) free(low);
}

static int cmp_code_len_lex(void *ctx, const void *a, const void *b) {
    const FSTextStore *s = (const FSTextStore *)ctx;
    const TextCodeEntry *ca = &s->codes[*(const uint32_t *)a];
    const TextCodeEntry *cb = &s->codes[*(const uint32_t *)b];
    if (ca->code_chars != cb->code_chars) return (ca->code_chars < cb->code_chars) ? -1 : 1;
    size_t m = ca->code_len < cb->code_len ? ca->code_len : cb->code_len;
    int r = memcmp(ca->code, cb->code, m);
    if (r != 0) return r;
    return (ca->code_len < cb->code_len) ? -1 : ((ca->code_len > cb->code_len) ? 1 : 0);
}

static void ensure_text_rev(FSTextStore *s) {
    if (s->rev_built) return;
    os_unfair_lock_lock(&s->rev_lock);
    if (s->rev_built) {
        os_unfair_lock_unlock(&s->rev_lock);
        return;
    }
    uint32_t vc = s->val_pool.count;
    uint32_t *counts = calloc(vc ? vc : 1, sizeof(uint32_t));
    uint32_t total = 0;
    for (uint32_t i = 0; i < s->code_count; i++) {
        for (uint32_t k = 0; k < s->codes[i].val_count; k++) {
            counts[s->codes[i].val_ids[k]]++;
            total++;
        }
    }
    uint32_t *rev_off = malloc((vc + 1) * sizeof(uint32_t));
    uint32_t *rev_codes = malloc((total ? total : 1) * sizeof(uint32_t));
    uint32_t *cur = malloc((vc ? vc : 1) * sizeof(uint32_t));
    uint32_t off = 0;
    for (uint32_t i = 0; i < vc; i++) {
        rev_off[i] = off;
        cur[i] = off;
        off += counts[i];
    }
    rev_off[vc] = off;
    for (uint32_t i = 0; i < s->code_count; i++) {
        for (uint32_t k = 0; k < s->codes[i].val_count; k++) {
            uint32_t vid = s->codes[i].val_ids[k];
            rev_codes[cur[vid]++] = i;
        }
    }
    for (uint32_t i = 0; i < vc; i++) {
        uint32_t cnt = rev_off[i + 1] - rev_off[i];
        if (cnt > 1) qsort_r(rev_codes + rev_off[i], cnt, sizeof(uint32_t), s, cmp_code_len_lex);
    }
    free(counts);
    free(cur);
    s->rev_off = rev_off;
    s->rev_codes = rev_codes;
    s->rev_built = true;
    os_unfair_lock_unlock(&s->rev_lock);
}

void fs_text_codes_for(const FSTextStore *cs, const char *val, size_t len, FSStringList *out) {
    FSTextStore *s = (FSTextStore *)cs;
    uint32_t vid = 0;
    if (!strmap_get(&s->val_to_id, val, len, &vid)) return;
    ensure_text_rev(s);
    for (uint32_t i = s->rev_off[vid]; i < s->rev_off[vid + 1]; i++) {
        const TextCodeEntry *e = &s->codes[s->rev_codes[i]];
        fs_strlist_append(out, e->code, e->code_len);
    }
}

bool fs_text_shortest_unique(const FSTextStore *cs, const char *val, size_t len,
                             char *out_buf, size_t out_cap, size_t *out_len) {
    FSTextStore *s = (FSTextStore *)cs;
    uint32_t vid = 0;
    if (!strmap_get(&s->val_to_id, val, len, &vid)) return false;
    ensure_text_rev(s);
    for (uint32_t i = s->rev_off[vid]; i < s->rev_off[vid + 1]; i++) {
        const TextCodeEntry *e = &s->codes[s->rev_codes[i]];
        if (e->val_count == 1) {
            if (e->code_len + 1 <= out_cap) {
                memcpy(out_buf, e->code, e->code_len + 1);
                if (out_len) *out_len = e->code_len;
                return true;
            }
            return false;
        }
    }
    return false;
}

void fs_text_homophones(const FSTextStore *s, const char *val, size_t len, FSStringList *out) {
    uint32_t vid = 0;
    if (!strmap_get(&s->val_to_id, val, len, &vid) ||
        vid >= s->first_reading_cap || s->first_reading[vid] == UINT32_MAX) {
        fs_strlist_append(out, val, len);
        return;
    }
    fs_strlist_append(out, val, len);
    const TextPhoneticEntry *first_re = &s->runs[s->first_reading[vid]];
    uint64_t *seen = calloc((s->val_pool.count + 63) / 64 + 1, sizeof(uint64_t));
    seen[vid >> 6] |= (1ULL << (vid & 63));
    for (uint32_t ri = 0; ri < s->run_count; ri++) {
        const TextPhoneticEntry *re = &s->runs[ri];
        if (re->r_len != first_re->r_len || memcmp(re->reading, first_re->reading, first_re->r_len) != 0) continue;
        for (uint32_t i = 0; i < re->val_count; i++) {
            uint32_t ov = re->val_ids[i];
            if (!(seen[ov >> 6] & (1ULL << (ov & 63)))) {
                seen[ov >> 6] |= (1ULL << (ov & 63));
                size_t vlen = 0;
                const char *v = fs_strlist_get(&s->val_pool, ov, &vlen);
                fs_strlist_append(out, v, vlen);
            }
        }
    }
    free(seen);
}

void fs_text_pronunciation(const FSTextStore *s, const char *code, size_t len, bool match_tone,
                           FSStringList *out) {
    char stack_buf[64];
    char *low = len < sizeof(stack_buf) ? stack_buf : malloc(len + 1);
    lower_ascii_buf(code, len, low);

    if (match_tone) {
        uint64_t *seen = calloc((s->val_pool.count + 63) / 64 + 1, sizeof(uint64_t));
        for (uint32_t ri = 0; ri < s->run_count; ri++) {
            const TextPhoneticEntry *re = &s->runs[ri];
            if (re->r_len != len || memcmp(re->reading, low, len) != 0) continue;
            for (uint32_t i = 0; i < re->val_count; i++) {
                uint32_t vid = re->val_ids[i];
                if (!(seen[vid >> 6] & (1ULL << (vid & 63)))) {
                    seen[vid >> 6] |= (1ULL << (vid & 63));
                    size_t vlen = 0;
                    const char *v = fs_strlist_get(&s->val_pool, vid, &vlen);
                    fs_strlist_append(out, v, vlen);
                }
            }
        }
        free(seen);
    } else {
        size_t slen = len;
        if (slen > 0 && fs_zhuyin_is_tone_key((unsigned char)low[slen - 1])) slen--;
        uint64_t *seen = calloc((s->val_pool.count + 63) / 64 + 1, sizeof(uint64_t));
        for (uint32_t ri = 0; ri < s->run_count; ri++) {
            const TextPhoneticEntry *re = &s->runs[ri];
            if (re->s_len != slen || memcmp(re->syllable, low, slen) != 0) continue;
            for (uint32_t i = 0; i < re->val_count; i++) {
                uint32_t vid = re->val_ids[i];
                if (!(seen[vid >> 6] & (1ULL << (vid & 63)))) {
                    seen[vid >> 6] |= (1ULL << (vid & 63));
                    size_t vlen = 0;
                    const char *v = fs_strlist_get(&s->val_pool, vid, &vlen);
                    fs_strlist_append(out, v, vlen);
                }
            }
        }
        free(seen);
    }
    if (low != stack_buf) free(low);
}

size_t fs_text_simplified(const FSTextStore *s, const char *utf8, size_t len,
                          char *out_buf, size_t out_cap) {
    size_t pos = 0, out_pos = 0;
    while (pos < len) {
        uint32_t cp = 0;
        size_t adv = fs_utf8_decode(utf8 + pos, len - pos, &cp);
        const char *repl = utf8 + pos;
        size_t rlen = adv;
        pos += adv;
        if (s->simp_count > 0) {
            uint32_t lo = 0, hi = s->simp_count;
            while (lo < hi) {
                uint32_t mid = lo + ((hi - lo) >> 1);
                uint32_t src = s->simp[mid].src;
                if (src < cp) lo = mid + 1;
                else if (src > cp) hi = mid;
                else {
                    repl = s->simp[mid].dst;
                    rlen = s->simp[mid].dst_len;
                    break;
                }
            }
        }
        if (out_pos + rlen < out_cap) memcpy(out_buf + out_pos, repl, rlen);
        out_pos += rlen;
    }
    if (out_cap > 0) out_buf[out_pos < out_cap ? out_pos : out_cap - 1] = '\0';
    return out_pos;
}

#endif /* !FS_NO_TEXT_LOADER */
