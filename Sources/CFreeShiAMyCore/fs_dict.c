#include "fs_dict_internal.h"

#include <compression.h>
#include <fcntl.h>
#include <malloc/malloc.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

/* ---------------- UTF-8 & StringList helpers ---------------- */

size_t fs_utf8_decode(const char *s, size_t len, uint32_t *out_cp) {
    if (len == 0) return 0;
    unsigned char c0 = (unsigned char)s[0];
    if (c0 < 0x80) {
        *out_cp = c0;
        return 1;
    } else if ((c0 & 0xE0) == 0xC0 && len >= 2) {
        *out_cp = ((uint32_t)(c0 & 0x1F) << 6) | (uint32_t)((unsigned char)s[1] & 0x3F);
        return 2;
    } else if ((c0 & 0xF0) == 0xE0 && len >= 3) {
        *out_cp = ((uint32_t)(c0 & 0x0F) << 12) |
                  ((uint32_t)((unsigned char)s[1] & 0x3F) << 6) |
                  (uint32_t)((unsigned char)s[2] & 0x3F);
        return 3;
    } else if ((c0 & 0xF8) == 0xF0 && len >= 4) {
        *out_cp = ((uint32_t)(c0 & 0x07) << 18) |
                  ((uint32_t)((unsigned char)s[1] & 0x3F) << 12) |
                  ((uint32_t)((unsigned char)s[2] & 0x3F) << 6) |
                  (uint32_t)((unsigned char)s[3] & 0x3F);
        return 4;
    }
    *out_cp = 0xFFFD;
    return 1;
}

size_t fs_utf8_encode(uint32_t cp, char out[4]) {
    if (cp < 0x80) {
        out[0] = (char)cp;
        return 1;
    } else if (cp < 0x800) {
        out[0] = (char)(0xC0 | (cp >> 6));
        out[1] = (char)(0x80 | (cp & 0x3F));
        return 2;
    } else if (cp < 0x10000) {
        out[0] = (char)(0xE0 | (cp >> 12));
        out[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
        out[2] = (char)(0x80 | (cp & 0x3F));
        return 3;
    } else {
        out[0] = (char)(0xF0 | (cp >> 18));
        out[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
        out[2] = (char)(0x80 | ((cp >> 6) & 0x3F));
        out[3] = (char)(0x80 | (cp & 0x3F));
        return 4;
    }
}

void fs_strlist_init(FSStringList *list) {
    memset(list, 0, sizeof(*list));
}

void fs_strlist_clear(FSStringList *list) {
    list->count = 0;
    list->data_len = 0;
    if (list->offsets) list->offsets[0] = 0;
}

void fs_strlist_free(FSStringList *list) {
    free(list->data);
    free(list->offsets);
    memset(list, 0, sizeof(*list));
}

bool fs_strlist_append(FSStringList *list, const char *s, size_t len) {
    uint32_t need_data = list->data_len + (uint32_t)len + 1;
    if (need_data > list->data_cap) {
        uint32_t cap = list->data_cap ? list->data_cap * 2 : 128;
        while (cap < need_data) cap *= 2;
        char *nd = realloc(list->data, cap);
        if (!nd) return false;
        list->data = nd;
        list->data_cap = cap;
    }
    uint32_t need_off = list->count + 2;
    if (need_off > list->off_cap) {
        uint32_t cap = list->off_cap ? list->off_cap * 2 : 32;
        while (cap < need_off) cap *= 2;
        uint32_t *no = realloc(list->offsets, cap * sizeof(uint32_t));
        if (!no) return false;
        list->offsets = no;
        list->off_cap = cap;
        if (list->count == 0) list->offsets[0] = 0;
    }
    if (len > 0) memcpy(list->data + list->data_len, s, len);
    list->data[list->data_len + len] = '\0';
    list->data_len += (uint32_t)len + 1;
    list->count++;
    list->offsets[list->count] = list->data_len;
    return true;
}

const char *fs_strlist_get(const FSStringList *list, uint32_t index, size_t *out_len) {
    if (index >= list->count) {
        if (out_len) *out_len = 0;
        return "";
    }
    uint32_t start = list->offsets[index];
    uint32_t end = list->offsets[index + 1];
    if (out_len) *out_len = (end > start) ? (size_t)(end - start - 1) : 0;
    return list->data + start;
}

bool fs_wildcard_match_bytes(const char *code, size_t code_len,
                             const char *pat, size_t pat_len) {
    size_t ki = 0, ti = 0;
    size_t last_many = (size_t)-1;
    size_t last_end = 0;
    while (ki < code_len) {
        if (ti < pat_len && (pat[ti] == '[' || pat[ti] == '*')) {
            last_many = ti;
            last_end = ki;
            ti++;
        } else if (ti < pat_len && (pat[ti] == ']' || pat[ti] == '?' || pat[ti] == code[ki])) {
            ki++;
            ti++;
        } else if (last_many != (size_t)-1) {
            last_end++;
            ki = last_end;
            ti = last_many + 1;
        } else {
            return false;
        }
    }
    while (ti < pat_len && (pat[ti] == '[' || pat[ti] == '*')) ti++;
    return ti == pat_len;
}

/* ---------------- Little-endian / ULEB128 readers ---------------- */

static inline uint16_t rd_u16(const uint8_t **p, const uint8_t *end) {
    if (*p + 2 > end) return 0;
    uint16_t v = (uint16_t)(*p)[0] | ((uint16_t)(*p)[1] << 8);
    *p += 2;
    return v;
}

static inline uint32_t rd_u32(const uint8_t **p, const uint8_t *end) {
    if (*p + 4 > end) return 0;
    uint32_t v = (uint32_t)(*p)[0] | ((uint32_t)(*p)[1] << 8) |
                 ((uint32_t)(*p)[2] << 16) | ((uint32_t)(*p)[3] << 24);
    *p += 4;
    return v;
}

static inline uint32_t rd_uleb(const uint8_t **p, const uint8_t *end) {
    uint32_t result = 0;
    unsigned shift = 0;
    while (*p < end) {
        uint8_t b = *(*p)++;
        result |= (uint32_t)(b & 0x7F) << shift;
        if ((b & 0x80) == 0) break;
        shift += 7;
    }
    return result;
}

static inline char ascii_lower(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

static inline int suffix_index(char c) {
    static const char suf[] = FS_SUFFIXES;
    for (int i = 0; i < 8; i++) {
        if (suf[i] == c) return i;
    }
    return -1;
}

static inline uint32_t pack_indices(const uint8_t *idx, uint32_t len) {
    uint32_t p = len & 7U;
    for (uint32_t i = 0; i < len; i++) {
        p |= ((uint32_t)idx[i]) << (27U - 5U * i);
    }
    return p;
}

static inline bool pack_ascii_code(const FSDict *dict, const char *code, size_t len, uint32_t *out) {
    if (len == 0 || len > 5) return false;
    uint32_t p = (uint32_t)len & 7U;
    for (size_t i = 0; i < len; i++) {
        unsigned char ch = (unsigned char)ascii_lower(code[i]);
        if (ch >= 128) return false;
        uint8_t id = dict->char_to_idx[ch];
        if (id == 0) return false;
        p |= ((uint32_t)id) << (27U - 5U * (uint32_t)i);
    }
    *out = p;
    return true;
}

static inline size_t unpack_code(const FSDict *dict, uint32_t packed, char out[8]) {
    uint32_t len = packed & 7U;
    for (uint32_t i = 0; i < len; i++) {
        uint32_t id = (packed >> (27U - 5U * i)) & 31U;
        out[i] = (char)dict->alphabet[id];
    }
    out[len] = '\0';
    return len;
}

static inline uint32_t append_packed_suffix(const FSDict *dict, uint32_t base_packed, int suf_j) {
    uint32_t len = base_packed & 7U;
    uint8_t id = dict->char_to_idx[(unsigned char)FS_SUFFIXES[suf_j]];
    return (base_packed & ~7U) | ((uint32_t)id << (27U - 5U * len)) | ((len + 1U) & 7U);
}

static inline uint32_t pack_reading_ascii(const char *s, size_t len) {
    if (len == 0 || len > 4) return 0;
    uint32_t r = 0;
    for (size_t i = 0; i < len; i++) {
        r |= ((uint32_t)(unsigned char)ascii_lower(s[i])) << (24U - 8U * (uint32_t)i);
    }
    return r;
}

static inline uint32_t reading_without_tone(uint32_t r) {
    for (int shift = 0; shift <= 24; shift += 8) {
        uint8_t b = (uint8_t)((r >> shift) & 0xFFU);
        if (b != 0) {
            if (b == '6' || b == '3' || b == '4' || b == '7') {
                return r & ~(0xFFU << shift);
            }
            return r;
        }
    }
    return r;
}

static inline void emit_u16_value(const FSDict *dict, uint16_t v, FSStringList *out) {
    if (v >= 0xD800 && v <= 0xDFFF) {
        uint16_t mi = (uint16_t)(v - 0xD800);
        if (mi < dict->multi_count) {
            uint16_t s = dict->multi_off[mi];
            uint16_t e = dict->multi_off[mi + 1];
            fs_strlist_append(out, dict->multi_buf + s, (size_t)(e - s));
        }
    } else {
        char buf[4];
        size_t n = fs_utf8_encode(v, buf);
        fs_strlist_append(out, buf, n);
    }
}

static inline uint32_t sp_char_at(const FSDict *dict, uint16_t idx) {
    if (idx < dict->sp_bmp_count) return dict->sp_bmp[idx];
    return dict->sp_ext[idx - dict->sp_bmp_count];
}

static int sp_find_char(const FSDict *dict, uint32_t cp) {
    if (cp <= 0xFFFF) {
        uint32_t lo = 0, hi = dict->sp_bmp_count;
        while (lo < hi) {
            uint32_t mid = lo + ((hi - lo) >> 1);
            uint16_t v = dict->sp_bmp[mid];
            if (v < cp) lo = mid + 1;
            else if (v > cp) hi = mid;
            else return (int)mid;
        }
        return -1;
    } else {
        uint32_t lo = 0, hi = dict->sp_ext_count;
        while (lo < hi) {
            uint32_t mid = lo + ((hi - lo) >> 1);
            uint32_t v = dict->sp_ext[mid];
            if (v < cp) lo = mid + 1;
            else if (v > cp) hi = mid;
            else return (int)(dict->sp_bmp_count + mid);
        }
        return -1;
    }
}

static uint8_t *decompress_xz(const uint8_t *src, size_t src_len, size_t raw_len) {
    uint8_t *dst = malloc(raw_len ? raw_len : 1);
    if (!dst) return NULL;
    size_t out = compression_decode_buffer(dst, raw_len, src, src_len, NULL, COMPRESSION_LZMA);
    if (out != raw_len) {
        free(dst);
        return NULL;
    }
    return dst;
}

/* ---------------- Block 0: FreeShiamy decoder ---------------- */

typedef struct {
    uint32_t packed;
    uint16_t val;
} FSPair;

static int cmp_pair(const void *a, const void *b) {
    const FSPair *pa = (const FSPair *)a;
    const FSPair *pb = (const FSPair *)b;
    if (pa->packed != pb->packed) return (pa->packed < pb->packed) ? -1 : 1;
    return (pa->val < pb->val) ? -1 : ((pa->val > pb->val) ? 1 : 0);
}

static bool decode_fs_block(FSDict *dict, const uint8_t *raw, size_t raw_len) {
    const uint8_t *p = raw;
    const uint8_t *end = raw + raw_len;
    if (p >= end) return false;

    uint8_t alpha_len = *p++;
    if (alpha_len == 0 || alpha_len > 31 || p + alpha_len + 4 > end) return false;
    dict->alphabet_len = alpha_len;
    for (uint8_t i = 0; i < alpha_len; i++) {
        uint8_t ch = *p++;
        dict->alphabet[i + 1] = ch;
        if (ch < 128) {
            dict->char_to_idx[ch] = (uint8_t)(i + 1);
            if (ch < 64) dict->input_keys_lo |= (1ULL << ch);
            else dict->input_keys_hi |= (1ULL << (ch - 64));
        }
    }

    uint16_t single_count = rd_u16(&p, end);
    uint16_t multi_count = rd_u16(&p, end);
    uint32_t total_vals = (uint32_t)single_count + (uint32_t)multi_count;

    uint16_t *val_ids = malloc((total_vals ? total_vals : 1) * sizeof(uint16_t));
    if (!val_ids) return false;

    uint32_t cp = 0;
    for (uint16_t i = 0; i < single_count; i++) {
        cp += rd_uleb(&p, end);
        val_ids[i] = (uint16_t)cp;
    }

    dict->multi_count = multi_count;
    if (multi_count > 0) {
        dict->multi_off = malloc((multi_count + 1) * sizeof(uint16_t));
        size_t mb_cap = 64, mb_len = 0;
        dict->multi_buf = malloc(mb_cap);
        if (!dict->multi_off || !dict->multi_buf) {
            free(val_ids);
            return false;
        }
        dict->multi_off[0] = 0;
        for (uint16_t i = 0; i < multi_count; i++) {
            uint8_t slen = (p < end) ? *p++ : 0;
            if (p + slen > end) { free(val_ids); return false; }
            if (mb_len + slen > mb_cap) {
                while (mb_len + slen > mb_cap) mb_cap *= 2;
                char *nb = realloc(dict->multi_buf, mb_cap);
                if (!nb) { free(val_ids); return false; }
                dict->multi_buf = nb;
            }
            memcpy(dict->multi_buf + mb_len, p, slen);
            p += slen;
            mb_len += slen;
            dict->multi_off[i + 1] = (uint16_t)mb_len;
            val_ids[single_count + i] = (uint16_t)(0xD800 + i);
        }
    }

    /* Decode char-major codes into temporary (packed, val_u16) array */
    uint32_t pair_cap = 24576;
    uint32_t pair_count = 0;
    FSPair *pairs = malloc(pair_cap * sizeof(FSPair));
    if (!pairs) { free(val_ids); return false; }

    uint32_t max_len = 0;
    for (uint32_t vi = 0; vi < total_vals; vi++) {
        uint16_t vid = val_ids[vi];
        uint8_t prim[6];
        uint32_t prim_len = 0;
        uint8_t cur[6];
        uint32_t cur_len = 0;
        bool is_primary = true;

        while (p < end) {
            uint8_t b = *p++;
            if (b == 0 || b == 32) {
                if (cur_len > 0) {
                    if (is_primary) {
                        memcpy(prim, cur, cur_len);
                        prim_len = cur_len;
                        is_primary = false;
                    }
                    if (cur_len > max_len) max_len = cur_len;
                    if (pair_count == pair_cap) {
                        pair_cap *= 2;
                        FSPair *np = realloc(pairs, pair_cap * sizeof(FSPair));
                        if (!np) { free(pairs); free(val_ids); return false; }
                        pairs = np;
                    }
                    pairs[pair_count].packed = pack_indices(cur, cur_len);
                    pairs[pair_count].val = vid;
                    pair_count++;
                }
                cur_len = 0;
                if (b == 0) break;
            } else {
                uint8_t id = b;
                if (b == 33) id = prim[0];
                else if (b == 34) id = prim[prim_len - 1];
                if (cur_len < 5) cur[cur_len++] = id;
            }
        }
    }
    free(val_ids);

    if (pair_count == 0) {
        free(pairs);
        return false;
    }

    qsort(pairs, pair_count, sizeof(FSPair), cmp_pair);

    /* Count unique base codes */
    uint32_t base_count = 1;
    for (uint32_t i = 1; i < pair_count; i++) {
        if (pairs[i].packed != pairs[i - 1].packed) base_count++;
    }

    dict->base_codes = malloc(base_count * sizeof(FSCodeEntry));
    dict->vals = malloc(pair_count * sizeof(uint16_t));
    if (!dict->base_codes || !dict->vals) {
        free(pairs);
        return false;
    }
    dict->base_count = base_count;
    dict->val_total = pair_count;

    uint32_t bi = 0;
    uint32_t vi_out = 0;
    uint32_t multi_code_count = 0;
    for (uint32_t i = 0; i < pair_count; ) {
        uint32_t pk = pairs[i].packed;
        uint32_t j = i;
        while (j < pair_count && pairs[j].packed == pk) {
            dict->vals[vi_out + (j - i)] = pairs[j].val;
            j++;
        }
        uint32_t cnt = j - i;
        dict->base_codes[bi].packed = pk;
        dict->base_codes[bi].val_start = (uint16_t)vi_out;
        dict->base_codes[bi].val_count = (uint8_t)cnt;
        dict->base_codes[bi].suf_mask = 0;
        if (cnt >= 2) {
            uint32_t m = cnt - 1;
            if (m > 8) m = 8;
            dict->base_codes[bi].suf_mask = (uint8_t)((1U << m) - 1U);
            multi_code_count++;
        }
        vi_out += cnt;
        bi++;
        i = j;
    }
    free(pairs);

    /* Apply Lehmer tie-break permutations for multi-candidate base codes */
    uint32_t *multi_indices = multi_code_count ? malloc(multi_code_count * sizeof(uint32_t)) : NULL;
    uint32_t mi = 0;
    for (uint32_t i = 0; i < base_count; i++) {
        uint8_t cnt = dict->base_codes[i].val_count;
        if (cnt < 2) continue;
        if (cnt > 64) { free(multi_indices); return false; }
        if (multi_indices) multi_indices[mi++] = i;
        uint16_t *v = dict->vals + dict->base_codes[i].val_start;
        uint16_t tmp[64];
        uint16_t rem[64];
        memcpy(rem, v, cnt * sizeof(uint16_t));
        uint8_t rem_len = cnt;
        for (uint8_t k = 0; k + 1 < cnt; k++) {
            uint8_t pick = (p < end) ? *p++ : 0;
            if (pick >= rem_len) pick = 0;
            tmp[k] = rem[pick];
            memmove(rem + pick, rem + pick + 1, (rem_len - pick - 1) * sizeof(uint16_t));
            rem_len--;
        }
        tmp[cnt - 1] = rem[0];
        memcpy(v, tmp, cnt * sizeof(uint16_t));
    }

    /* Apply suffix mask exceptions */
    uint16_t exc_count = rd_u16(&p, end);
    uint32_t cur_mi = 0;
    for (uint16_t e = 0; e < exc_count; e++) {
        cur_mi += rd_uleb(&p, end);
        uint8_t mask = (p < end) ? *p++ : 0;
        if (multi_indices && cur_mi < multi_code_count) {
            dict->base_codes[multi_indices[cur_mi]].suf_mask = mask;
        }
    }
    free(multi_indices);

    /* Account for suffix codes potentially extending max_code_len by 1 */
    for (uint32_t i = 0; i < base_count; i++) {
        if (dict->base_codes[i].suf_mask) {
            uint32_t slen = (dict->base_codes[i].packed & 7U) + 1U;
            if (slen > max_len) max_len = slen;
        }
    }
    dict->max_code_len = max_len;
    return true;
}

/* ---------------- Lazy reverse index builder ---------------- */

static void ensure_reverse_index(FSDict *dict) {
    if (atomic_load_explicit(&dict->rev_loaded, memory_order_acquire)) return;
    os_unfair_lock_lock(&dict->lock);
    if (atomic_load_explicit(&dict->rev_loaded, memory_order_relaxed) || dict->base_count == 0) {
        os_unfair_lock_unlock(&dict->lock);
        return;
    }

    /* Count occurrences per u16 value using a temporary 128 KB histogram (freed immediately) */
    uint16_t *counts = calloc(65536, sizeof(uint16_t));
    if (!counts) {
        os_unfair_lock_unlock(&dict->lock);
        return;
    }
    for (uint32_t i = 0; i < dict->val_total; i++) {
        counts[dict->vals[i]]++;
    }

    uint32_t key_count = 0;
    for (uint32_t v = 0; v < 65536; v++) {
        if (counts[v] > 0) key_count++;
    }

    uint16_t *rev_keys = malloc(key_count * sizeof(uint16_t));
    uint16_t *rev_off = malloc((key_count + 1) * sizeof(uint16_t));
    uint16_t *rev_base = malloc(dict->val_total * sizeof(uint16_t));
    uint16_t *cursor = malloc(key_count * sizeof(uint16_t));
    if (!rev_keys || !rev_off || !rev_base || !cursor) {
        free(counts); free(rev_keys); free(rev_off); free(rev_base); free(cursor);
        os_unfair_lock_unlock(&dict->lock);
        return;
    }

    uint32_t ki = 0;
    uint16_t off = 0;
    for (uint32_t v = 0; v < 65536; v++) {
        if (counts[v] > 0) {
            rev_keys[ki] = (uint16_t)v;
            rev_off[ki] = off;
            cursor[ki] = off;
            off = (uint16_t)(off + counts[v]);
            counts[v] = (uint16_t)ki; /* repurpose counts[v] as key index! */
            ki++;
        }
    }
    rev_off[key_count] = off;

    for (uint32_t bi = 0; bi < dict->base_count; bi++) {
        uint16_t vs = dict->base_codes[bi].val_start;
        uint8_t vc = dict->base_codes[bi].val_count;
        for (uint8_t k = 0; k < vc; k++) {
            uint16_t idx = counts[dict->vals[vs + k]];
            rev_base[cursor[idx]++] = (uint16_t)bi;
        }
    }

    free(counts);
    free(cursor);

    dict->rev_keys = rev_keys;
    dict->rev_off = rev_off;
    dict->rev_base = rev_base;
    dict->rev_key_count = key_count;
    atomic_store_explicit(&dict->rev_loaded, true, memory_order_release);
    os_unfair_lock_unlock(&dict->lock);
    malloc_zone_pressure_relief(NULL, 0);
}

/* ---------------- Block 1: Lazy Zhuyin/Phonetics decoder ---------------- */

static void ensure_phonetics(FSDict *dict) {
    if (atomic_load_explicit(&dict->sp_loaded, memory_order_acquire)) return;
    os_unfair_lock_lock(&dict->lock);
    if (atomic_load_explicit(&dict->sp_loaded, memory_order_relaxed) || dict->sp_comp_size == 0) {
        os_unfair_lock_unlock(&dict->lock);
        return;
    }

    uint8_t *raw = decompress_xz(dict->fsdb_data + dict->sp_comp_off, dict->sp_comp_size, dict->sp_raw_size);
    if (!raw) {
        os_unfair_lock_unlock(&dict->lock);
        return;
    }

    const uint8_t *p = raw;
    const uint8_t *end = raw + dict->sp_raw_size;
    uint16_t char_count = rd_u16(&p, end);
    uint16_t run_count = rd_u16(&p, end);

    uint32_t *all_cp = malloc((char_count ? char_count : 1) * sizeof(uint32_t));
    FSPhoneticRun *runs = malloc((run_count ? run_count : 1) * sizeof(FSPhoneticRun));
    if (!all_cp || !runs) {
        free(all_cp); free(runs); free(raw);
        os_unfair_lock_unlock(&dict->lock);
        return;
    }

    uint32_t cp = 0;
    uint32_t bmp_count = 0;
    for (uint16_t i = 0; i < char_count; i++) {
        cp += rd_uleb(&p, end);
        all_cp[i] = cp;
        if (cp <= 0xFFFF) bmp_count++;
    }

    uint32_t ext_count = char_count - bmp_count;
    uint16_t *sp_bmp = malloc((bmp_count ? bmp_count : 1) * sizeof(uint16_t));
    uint32_t *sp_ext = ext_count ? malloc(ext_count * sizeof(uint32_t)) : NULL;
    if (!sp_bmp || (ext_count && !sp_ext)) {
        free(all_cp); free(runs); free(sp_bmp); free(sp_ext); free(raw);
        os_unfair_lock_unlock(&dict->lock);
        return;
    }
    for (uint32_t i = 0; i < bmp_count; i++) sp_bmp[i] = (uint16_t)all_cp[i];
    for (uint32_t i = 0; i < ext_count; i++) sp_ext[i] = all_cp[bmp_count + i];
    free(all_cp);

    /* Front-coded reading names */
    char prev_r[16] = {0};
    for (uint16_t i = 0; i < run_count; i++) {
        uint8_t tag = (p < end) ? *p++ : 0;
        uint8_t lcp = tag >> 4;
        uint8_t slen = tag & 0x0F;
        if (p + slen > end) break;
        memcpy(prev_r + lcp, p, slen);
        p += slen;
        uint8_t rlen = (uint8_t)(lcp + slen);
        prev_r[rlen] = '\0';
        runs[i].reading = pack_reading_ascii(prev_r, rlen);
    }

    /* Run lengths */
    uint32_t total_vals = 0;
    for (uint16_t i = 0; i < run_count; i++) {
        uint32_t cnt = rd_uleb(&p, end);
        runs[i].val_start = (uint16_t)total_vals;
        runs[i].val_count = (uint16_t)cnt;
        total_vals += cnt;
    }

    uint16_t *sp_vals = malloc((total_vals ? total_vals : 1) * sizeof(uint16_t));
    uint16_t *sp_first = malloc((char_count ? char_count : 1) * sizeof(uint16_t));
    uint16_t *seen_syl = malloc(1024 * sizeof(uint16_t));
    uint32_t seen_cap = 1024;
    if (!sp_vals || !sp_first || !seen_syl) {
        free(sp_bmp); free(sp_ext); free(runs); free(sp_vals); free(sp_first); free(seen_syl); free(raw);
        os_unfair_lock_unlock(&dict->lock);
        return;
    }
    memset(sp_first, 0xFF, char_count * sizeof(uint16_t));

    /* Bitset to track whether a char is already in current syllable's seen_syl list */
    uint64_t *in_syl = calloc((char_count + 63) / 64 + 1, sizeof(uint64_t));
    uint32_t cur_syl = 0xFFFFFFFFU;
    uint32_t seen_len = 0;
    uint32_t vi = 0;

    for (uint16_t ri = 0; ri < run_count; ri++) {
        uint32_t syl = reading_without_tone(runs[ri].reading);
        if (syl != cur_syl) {
            for (uint32_t k = 0; k < seen_len; k++) {
                uint16_t cid = seen_syl[k];
                in_syl[cid >> 6] &= ~(1ULL << (cid & 63));
            }
            seen_len = 0;
            cur_syl = syl;
        }
        for (uint16_t k = 0; k < runs[ri].val_count; k++) {
            uint16_t raw_v = 0;
            if (p + 2 <= end) {
                raw_v = ((uint16_t)p[0] << 8) | p[1];
                p += 2;
            }
            uint16_t cid;
            if (raw_v & 0x8000U) {
                uint16_t back = raw_v & 0x7FFFU;
                cid = (back < seen_len) ? seen_syl[back] : 0;
            } else {
                cid = raw_v;
                if (cid < char_count && !(in_syl[cid >> 6] & (1ULL << (cid & 63)))) {
                    in_syl[cid >> 6] |= (1ULL << (cid & 63));
                    if (seen_len == seen_cap) {
                        seen_cap *= 2;
                        uint16_t *ns = realloc(seen_syl, seen_cap * sizeof(uint16_t));
                        if (ns) seen_syl = ns;
                    }
                    if (seen_len < seen_cap) seen_syl[seen_len++] = cid;
                }
            }
            sp_vals[vi++] = cid;
            if (cid < char_count && sp_first[cid] == 0xFFFFU) {
                sp_first[cid] = ri;
            }
        }
    }

    free(in_syl);
    free(seen_syl);
    free(raw);

    dict->sp_bmp = sp_bmp;
    dict->sp_ext = sp_ext;
    dict->sp_bmp_count = bmp_count;
    dict->sp_ext_count = ext_count;
    dict->sp_runs = runs;
    dict->sp_run_count = run_count;
    dict->sp_vals = sp_vals;
    dict->sp_first_run = sp_first;
    atomic_store_explicit(&dict->sp_loaded, true, memory_order_release);
    os_unfair_lock_unlock(&dict->lock);
    malloc_zone_pressure_relief(NULL, 0);
}

/* ---------------- Block 2: Lazy OpenCC Simplified decoder ---------------- */

static void ensure_simplified(FSDict *dict) {
    if (atomic_load_explicit(&dict->ts_loaded, memory_order_acquire)) return;
    os_unfair_lock_lock(&dict->lock);
    if (atomic_load_explicit(&dict->ts_loaded, memory_order_relaxed) || dict->ts_comp_size == 0) {
        os_unfair_lock_unlock(&dict->lock);
        return;
    }

    uint8_t *raw = decompress_xz(dict->fsdb_data + dict->ts_comp_off, dict->ts_comp_size, dict->ts_raw_size);
    if (!raw) {
        os_unfair_lock_unlock(&dict->lock);
        return;
    }

    const uint8_t *p = raw;
    const uint8_t *end = raw + dict->ts_raw_size;
    uint16_t count = rd_u16(&p, end);
    uint32_t *src = malloc((count ? count : 1) * sizeof(uint32_t));
    uint32_t *dst = malloc((count ? count : 1) * sizeof(uint32_t));
    if (!src || !dst) {
        free(src); free(dst); free(raw);
        os_unfair_lock_unlock(&dict->lock);
        return;
    }

    uint32_t s = 0;
    for (uint16_t i = 0; i < count; i++) {
        s += rd_uleb(&p, end);
        src[i] = s;
    }
    int32_t t = 0;
    for (uint16_t i = 0; i < count; i++) {
        uint32_t zz = rd_uleb(&p, end);
        int32_t d = (int32_t)((zz >> 1) ^ (uint32_t)(-(int32_t)(zz & 1U)));
        t += d;
        dst[i] = (uint32_t)t;
    }
    free(raw);

    dict->ts_src = src;
    dict->ts_dst = dst;
    dict->ts_count = count;
    atomic_store_explicit(&dict->ts_loaded, true, memory_order_release);
    os_unfair_lock_unlock(&dict->lock);
    malloc_zone_pressure_relief(NULL, 0);
}

/* ---------------- Public lifecycle ---------------- */

static FSDict *load_fsdb_internal(const uint8_t *data, size_t len, bool is_mmap, bool owned_malloc) {
    if (!data || len < 28 || memcmp(data, "FSDB", 4) != 0) return NULL;
    const uint8_t *p = data + 4;
    const uint8_t *end = data + len;

    uint32_t fs_raw = rd_u32(&p, end);
    uint32_t fs_comp = rd_u32(&p, end);
    uint32_t sp_raw = rd_u32(&p, end);
    uint32_t sp_comp = rd_u32(&p, end);
    uint32_t ts_raw = rd_u32(&p, end);
    uint32_t ts_comp = rd_u32(&p, end);

    size_t fs_off = 28;
    size_t sp_off = fs_off + fs_comp;
    size_t ts_off = sp_off + sp_comp;
    if (ts_off + ts_comp > len) return NULL;

    FSDict *dict = calloc(1, sizeof(FSDict));
    if (!dict) return NULL;
    dict->lock = OS_UNFAIR_LOCK_INIT;
    dict->fsdb_data = data;
    dict->fsdb_len = len;
    dict->fsdb_is_mmap = is_mmap;
    dict->fsdb_owned_malloc = owned_malloc;
    dict->sp_raw_size = sp_raw;
    dict->sp_comp_off = (uint32_t)sp_off;
    dict->sp_comp_size = sp_comp;
    dict->ts_raw_size = ts_raw;
    dict->ts_comp_off = (uint32_t)ts_off;
    dict->ts_comp_size = ts_comp;

    uint8_t *raw = decompress_xz(data + fs_off, fs_comp, fs_raw);
    if (!raw || !decode_fs_block(dict, raw, fs_raw)) {
        free(raw);
        dict->fsdb_is_mmap = false;
        dict->fsdb_owned_malloc = false;
        fs_dict_free(dict);
        return NULL;
    }
    free(raw);
    malloc_zone_pressure_relief(NULL, 0);
    return dict;
}

FSDict *fs_dict_load_fsdb_file(const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return NULL;
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < 28) {
        close(fd);
        return NULL;
    }
    size_t len = (size_t)st.st_size;
    void *mapped = mmap(NULL, len, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (mapped == MAP_FAILED) return NULL;
    FSDict *dict = load_fsdb_internal((const uint8_t *)mapped, len, true, false);
    if (!dict) munmap(mapped, len);
    return dict;
}

FSDict *fs_dict_load_fsdb_memory(const uint8_t *data, size_t len, bool copy_data) {
    if (!data || len < 28) return NULL;
    const uint8_t *buf = data;
    if (copy_data) {
        uint8_t *copy = malloc(len);
        if (!copy) return NULL;
        memcpy(copy, data, len);
        buf = copy;
    }
    FSDict *dict = load_fsdb_internal(buf, len, false, copy_data);
    if (!dict && copy_data) free((void *)buf);
    return dict;
}

void fs_dict_free(FSDict *dict) {
    if (!dict) return;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) fs_text_store_free(dict->custom);
#endif
    free(dict->base_codes);
    free(dict->vals);
    free(dict->multi_buf);
    free(dict->multi_off);
    free(dict->rev_keys);
    free(dict->rev_off);
    free(dict->rev_base);
    free(dict->sp_bmp);
    free(dict->sp_ext);
    free(dict->sp_runs);
    free(dict->sp_vals);
    free(dict->sp_first_run);
    free(dict->ts_src);
    free(dict->ts_dst);
    if (dict->fsdb_is_mmap && dict->fsdb_data) {
        munmap((void *)dict->fsdb_data, dict->fsdb_len);
    } else if (dict->fsdb_owned_malloc && dict->fsdb_data) {
        free((void *)dict->fsdb_data);
    }
    free(dict);
}

/* ---------------- Queries ---------------- */

uint32_t fs_dict_max_code_length(const FSDict *dict) {
    return dict ? dict->max_code_len : 0;
}

bool fs_dict_has_input_key(const FSDict *dict, uint32_t cp) {
    if (!dict) return false;
    if (cp < 64) return (dict->input_keys_lo & (1ULL << cp)) != 0;
    if (cp < 128) return (dict->input_keys_hi & (1ULL << (cp - 64))) != 0;
    return false;
}

void fs_dict_input_keys(const FSDict *dict, FSStringList *out) {
    fs_strlist_clear(out);
    if (!dict) return;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) { fs_text_input_keys(dict->custom, out); return; }
#endif
    for (uint8_t i = 1; i <= dict->alphabet_len; i++) {
        char c = (char)dict->alphabet[i];
        fs_strlist_append(out, &c, 1);
    }
}

static int find_base_code(const FSDict *dict, uint32_t packed) {
    uint32_t lo = 0, hi = dict->base_count;
    while (lo < hi) {
        uint32_t mid = lo + ((hi - lo) >> 1);
        uint32_t v = dict->base_codes[mid].packed;
        if (v < packed) lo = mid + 1;
        else if (v > packed) hi = mid;
        else return (int)mid;
    }
    return -1;
}

static uint32_t lower_bound_base(const FSDict *dict, uint32_t key) {
    uint32_t lo = 0, hi = dict->base_count;
    while (lo < hi) {
        uint32_t mid = lo + ((hi - lo) >> 1);
        if (dict->base_codes[mid].packed < key) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}

static void emit_exact_with_seen(const FSDict *dict, const char *code, size_t len,
                                 uint64_t *seen, FSStringList *out) {
    uint32_t pk;
    if (!pack_ascii_code(dict, code, len, &pk)) return;
    int idx = find_base_code(dict, pk);
    if (idx >= 0) {
        const FSCodeEntry *e = &dict->base_codes[idx];
        for (uint8_t k = 0; k < e->val_count; k++) {
            uint16_t v = dict->vals[e->val_start + k];
            if (!seen || !(seen[v >> 6] & (1ULL << (v & 63)))) {
                if (seen) seen[v >> 6] |= (1ULL << (v & 63));
                emit_u16_value(dict, v, out);
            }
        }
        return;
    }
    if (len >= 2) {
        int sj = suffix_index(ascii_lower(code[len - 1]));
        if (sj >= 0 && pack_ascii_code(dict, code, len - 1, &pk)) {
            idx = find_base_code(dict, pk);
            if (idx >= 0) {
                const FSCodeEntry *e = &dict->base_codes[idx];
                if ((e->suf_mask >> sj) & 1U) {
                    uint16_t v = dict->vals[e->val_start + sj + 1];
                    if (!seen || !(seen[v >> 6] & (1ULL << (v & 63)))) {
                        if (seen) seen[v >> 6] |= (1ULL << (v & 63));
                        emit_u16_value(dict, v, out);
                    }
                }
            }
        }
    }
}

void fs_dict_exact(const FSDict *dict, const char *code, size_t len, FSStringList *out) {
    fs_strlist_clear(out);
    if (!dict || len == 0) return;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) { fs_text_exact(dict->custom, code, len, out); return; }
#endif
    emit_exact_with_seen(dict, code, len, NULL, out);
}

void fs_dict_prefix(const FSDict *dict, const char *code, size_t len, FSStringList *out) {
    fs_strlist_clear(out);
    if (!dict || len == 0) return;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) { fs_text_prefix(dict->custom, code, len, out); return; }
#endif
    if (len > 5) return;

    uint32_t pk;
    if (!pack_ascii_code(dict, code, len, &pk)) return;

    uint64_t seen[1024];
    memset(seen, 0, sizeof(seen));

    emit_exact_with_seen(dict, code, len, seen, out);

    if (len >= dict->max_code_len) return;
    uint32_t lo_key = pk & ~7U;
    uint32_t shift = 32U - 5U * (uint32_t)len;
    uint32_t hi_key = lo_key | ((1U << shift) - 1U);

    uint32_t lo = lower_bound_base(dict, lo_key);
    uint32_t hi = lo;
    while (hi < dict->base_count && dict->base_codes[hi].packed <= hi_key) hi++;

    for (uint32_t target_len = (uint32_t)len + 1; target_len <= dict->max_code_len; target_len++) {
        for (uint32_t i = lo; i < hi; i++) {
            const FSCodeEntry *e = &dict->base_codes[i];
            if ((e->packed & 7U) != target_len) continue;
            for (uint8_t k = 0; k < e->val_count; k++) {
                uint16_t v = dict->vals[e->val_start + k];
                if (!(seen[v >> 6] & (1ULL << (v & 63)))) {
                    seen[v >> 6] |= (1ULL << (v & 63));
                    emit_u16_value(dict, v, out);
                }
            }
        }
    }
}

typedef struct {
    uint32_t order_key; /* (len << 28) | (packed >> 4) -> exact (len, lex) sort! */
    uint32_t packed;
    uint16_t base_idx;
    int8_t   suf_j;     /* -1 = base code, 0..7 = suffix */
} FSWildMatch;

static int cmp_wild_match(const void *a, const void *b) {
    const FSWildMatch *ma = (const FSWildMatch *)a;
    const FSWildMatch *mb = (const FSWildMatch *)b;
    uint32_t la = ma->packed & 7U;
    uint32_t lb = mb->packed & 7U;
    if (la != lb) return (la < lb) ? -1 : 1;
    return (ma->packed < mb->packed) ? -1 : ((ma->packed > mb->packed) ? 1 : 0);
}

void fs_dict_wildcard(const FSDict *dict, const char *pattern, size_t len, FSStringList *out) {
    fs_strlist_clear(out);
    if (!dict || len == 0) return;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) { fs_text_wildcard(dict->custom, pattern, len, out); return; }
#endif

    char pat[64];
    if (len >= sizeof(pat)) len = sizeof(pat) - 1;
    for (size_t i = 0; i < len; i++) pat[i] = ascii_lower(pattern[i]);
    pat[len] = '\0';

    /* Narrow range via literal prefix before first wildcard */
    size_t lit_len = 0;
    while (lit_len < len && pat[lit_len] != '[' && pat[lit_len] != '*' &&
           pat[lit_len] != ']' && pat[lit_len] != '?') {
        lit_len++;
    }

    uint32_t lo = 0, hi = dict->base_count;
    if (lit_len > 0) {
        /* Use lit_len - 1 when lit_len >= 2 so suffix codes whose base shares lit_len-1 are included */
        size_t narrow = (lit_len == 1) ? 1 : (lit_len - 1);
        if (narrow > 4) narrow = 4;
        uint32_t pk;
        if (!pack_ascii_code(dict, pat, narrow, &pk)) return;
        uint32_t lo_key = pk & ~7U;
        uint32_t hi_key = lo_key | ((1U << (32U - 5U * (uint32_t)narrow)) - 1U);
        lo = lower_bound_base(dict, lo_key);
        hi = lo;
        while (hi < dict->base_count && dict->base_codes[hi].packed <= hi_key) hi++;
    }

    uint32_t cap = 256, cnt = 0;
    FSWildMatch *matches = malloc(cap * sizeof(FSWildMatch));
    if (!matches) return;

    char buf[8];
    for (uint32_t i = lo; i < hi; i++) {
        const FSCodeEntry *e = &dict->base_codes[i];
        size_t clen = unpack_code(dict, e->packed, buf);
        if (fs_wildcard_match_bytes(buf, clen, pat, len)) {
            if (cnt == cap) {
                cap *= 2;
                FSWildMatch *nm = realloc(matches, cap * sizeof(FSWildMatch));
                if (!nm) { free(matches); return; }
                matches = nm;
            }
            matches[cnt].packed = e->packed;
            matches[cnt].base_idx = (uint16_t)i;
            matches[cnt].suf_j = -1;
            cnt++;
        }
        if (e->suf_mask) {
            for (int sj = 0; sj < 8; sj++) {
                if (!((e->suf_mask >> sj) & 1U)) continue;
                buf[clen] = FS_SUFFIXES[sj];
                if (fs_wildcard_match_bytes(buf, clen + 1, pat, len)) {
                    if (cnt == cap) {
                        cap *= 2;
                        FSWildMatch *nm = realloc(matches, cap * sizeof(FSWildMatch));
                        if (!nm) { free(matches); return; }
                        matches = nm;
                    }
                    matches[cnt].packed = append_packed_suffix(dict, e->packed, sj);
                    matches[cnt].base_idx = (uint16_t)i;
                    matches[cnt].suf_j = (int8_t)sj;
                    cnt++;
                }
            }
        }
    }

    if (cnt > 1) qsort(matches, cnt, sizeof(FSWildMatch), cmp_wild_match);

    uint64_t seen[1024];
    memset(seen, 0, sizeof(seen));
    for (uint32_t i = 0; i < cnt; i++) {
        const FSCodeEntry *e = &dict->base_codes[matches[i].base_idx];
        if (matches[i].suf_j < 0) {
            for (uint8_t k = 0; k < e->val_count; k++) {
                uint16_t v = dict->vals[e->val_start + k];
                if (!(seen[v >> 6] & (1ULL << (v & 63)))) {
                    seen[v >> 6] |= (1ULL << (v & 63));
                    emit_u16_value(dict, v, out);
                }
            }
        } else {
            uint16_t v = dict->vals[e->val_start + matches[i].suf_j + 1];
            if (!(seen[v >> 6] & (1ULL << (v & 63)))) {
                seen[v >> 6] |= (1ULL << (v & 63));
                emit_u16_value(dict, v, out);
            }
        }
    }
    free(matches);
}

static bool lookup_val_u16(const FSDict *dict, const char *val, size_t len, uint16_t *out) {
    if (len == 0) return false;
    uint32_t cp = 0;
    size_t adv = fs_utf8_decode(val, len, &cp);
    if (adv == len && cp <= 0xFFFF && (cp < 0xD800 || cp > 0xDFFF)) {
        *out = (uint16_t)cp;
        return true;
    }
    for (uint16_t i = 0; i < dict->multi_count; i++) {
        uint16_t s = dict->multi_off[i];
        uint16_t e = dict->multi_off[i + 1];
        if ((size_t)(e - s) == len && memcmp(dict->multi_buf + s, val, len) == 0) {
            *out = (uint16_t)(0xD800 + i);
            return true;
        }
    }
    return false;
}

typedef struct {
    uint32_t packed;
    bool is_unique;
} FSRevCode;

static int cmp_rev_code(const void *a, const void *b) {
    const FSRevCode *ra = (const FSRevCode *)a;
    const FSRevCode *rb = (const FSRevCode *)b;
    uint32_t la = ra->packed & 7U;
    uint32_t lb = rb->packed & 7U;
    if (la != lb) return (la < lb) ? -1 : 1;
    return (ra->packed < rb->packed) ? -1 : ((ra->packed > rb->packed) ? 1 : 0);
}

static uint32_t collect_rev_codes(FSDict *dict, const char *val, size_t len,
                                  FSRevCode *buf, uint32_t cap) {
    uint16_t u16;
    if (!lookup_val_u16(dict, val, len, &u16)) return 0;
    ensure_reverse_index(dict);
    if (!dict->rev_loaded) return 0;

    uint32_t lo = 0, hi = dict->rev_key_count;
    int found = -1;
    while (lo < hi) {
        uint32_t mid = lo + ((hi - lo) >> 1);
        uint16_t k = dict->rev_keys[mid];
        if (k < u16) lo = mid + 1;
        else if (k > u16) hi = mid;
        else { found = (int)mid; break; }
    }
    if (found < 0) return 0;

    uint32_t cnt = 0;
    uint16_t start = dict->rev_off[found];
    uint16_t stop = dict->rev_off[found + 1];
    for (uint16_t i = start; i < stop; i++) {
        const FSCodeEntry *e = &dict->base_codes[dict->rev_base[i]];
        if (cnt < cap) {
            buf[cnt].packed = e->packed;
            buf[cnt].is_unique = (e->val_count == 1);
            cnt++;
        }
        if (e->suf_mask) {
            uint8_t lim = e->val_count < 9 ? e->val_count : 9;
            for (uint8_t pos = 1; pos < lim; pos++) {
                if (dict->vals[e->val_start + pos] == u16 && ((e->suf_mask >> (pos - 1)) & 1U)) {
                    if (cnt < cap) {
                        buf[cnt].packed = append_packed_suffix(dict, e->packed, pos - 1);
                        buf[cnt].is_unique = true;
                        cnt++;
                    }
                }
            }
        }
    }
    if (cnt > 1) qsort(buf, cnt, sizeof(FSRevCode), cmp_rev_code);
    /* Deduplicate */
    uint32_t out_n = 0;
    for (uint32_t i = 0; i < cnt; i++) {
        if (out_n == 0 || buf[i].packed != buf[out_n - 1].packed) {
            buf[out_n++] = buf[i];
        }
    }
    return out_n;
}

void fs_dict_codes_for(FSDict *dict, const char *value, size_t len, FSStringList *out) {
    fs_strlist_clear(out);
    if (!dict || len == 0) return;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) { fs_text_codes_for(dict->custom, value, len, out); return; }
#endif
    FSRevCode codes[64];
    uint32_t n = collect_rev_codes(dict, value, len, codes, 64);
    char tmp[8];
    for (uint32_t i = 0; i < n; i++) {
        size_t clen = unpack_code(dict, codes[i].packed, tmp);
        fs_strlist_append(out, tmp, clen);
    }
}

bool fs_dict_shortest_unique_code(FSDict *dict, const char *value, size_t len,
                                  char *out_buf, size_t out_cap, size_t *out_len) {
    if (!dict || len == 0) return false;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) return fs_text_shortest_unique(dict->custom, value, len, out_buf, out_cap, out_len);
#endif
    FSRevCode codes[64];
    uint32_t n = collect_rev_codes(dict, value, len, codes, 64);
    char tmp[8];
    for (uint32_t i = 0; i < n; i++) {
        if (codes[i].is_unique) {
            size_t clen = unpack_code(dict, codes[i].packed, tmp);
            if (clen + 1 <= out_cap) {
                memcpy(out_buf, tmp, clen + 1);
                if (out_len) *out_len = clen;
                return true;
            }
            return false;
        }
    }
    return false;
}

void fs_dict_homophones(FSDict *dict, const char *value, size_t len, FSStringList *out) {
    fs_strlist_clear(out);
    if (!dict || len == 0) return;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) { fs_text_homophones(dict->custom, value, len, out); return; }
#endif
    uint32_t cp = 0;
    size_t adv = fs_utf8_decode(value, len, &cp);
    if (adv != len) {
        fs_strlist_append(out, value, len);
        return;
    }
    ensure_phonetics(dict);
    if (!dict->sp_loaded) {
        fs_strlist_append(out, value, len);
        return;
    }
    int cid = sp_find_char(dict, cp);
    if (cid < 0 || dict->sp_first_run[cid] == 0xFFFFU) {
        fs_strlist_append(out, value, len);
        return;
    }
    uint32_t target_r = dict->sp_runs[dict->sp_first_run[cid]].reading;
    uint32_t total_chars = dict->sp_bmp_count + dict->sp_ext_count;
    uint64_t seen[512]; /* up to 32,768 chars -> 4 KB on stack */
    memset(seen, 0, ((total_chars + 63) / 64) * sizeof(uint64_t));

    /* Always emit queried value first */
    fs_strlist_append(out, value, len);
    seen[cid >> 6] |= (1ULL << (cid & 63));

    char buf[4];
    for (uint32_t ri = 0; ri < dict->sp_run_count; ri++) {
        if (dict->sp_runs[ri].reading != target_r) continue;
        uint16_t start = dict->sp_runs[ri].val_start;
        uint16_t cnt = dict->sp_runs[ri].val_count;
        for (uint16_t k = 0; k < cnt; k++) {
            uint16_t vc = dict->sp_vals[start + k];
            if (!(seen[vc >> 6] & (1ULL << (vc & 63)))) {
                seen[vc >> 6] |= (1ULL << (vc & 63));
                size_t n = fs_utf8_encode(sp_char_at(dict, vc), buf);
                fs_strlist_append(out, buf, n);
            }
        }
    }
}

void fs_dict_pronunciation(FSDict *dict, const char *code, size_t len, bool match_tone,
                           FSStringList *out) {
    fs_strlist_clear(out);
    if (!dict || len == 0) return;
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) { fs_text_pronunciation(dict->custom, code, len, match_tone, out); return; }
#endif
    uint32_t pk = pack_reading_ascii(code, len);
    if (pk == 0) return;
    ensure_phonetics(dict);
    if (!dict->sp_loaded) return;

    uint32_t target = match_tone ? pk : reading_without_tone(pk);
    uint32_t total_chars = dict->sp_bmp_count + dict->sp_ext_count;
    uint64_t seen[512];
    memset(seen, 0, ((total_chars + 63) / 64) * sizeof(uint64_t));

    char buf[4];
    for (uint32_t ri = 0; ri < dict->sp_run_count; ri++) {
        uint32_t r = dict->sp_runs[ri].reading;
        if ((match_tone ? r : reading_without_tone(r)) != target) continue;
        uint16_t start = dict->sp_runs[ri].val_start;
        uint16_t cnt = dict->sp_runs[ri].val_count;
        for (uint16_t k = 0; k < cnt; k++) {
            uint16_t vc = dict->sp_vals[start + k];
            if (!(seen[vc >> 6] & (1ULL << (vc & 63)))) {
                seen[vc >> 6] |= (1ULL << (vc & 63));
                size_t n = fs_utf8_encode(sp_char_at(dict, vc), buf);
                fs_strlist_append(out, buf, n);
            }
        }
    }
}

size_t fs_dict_simplified(FSDict *dict, const char *utf8, size_t len,
                          char *out_buf, size_t out_cap) {
    if (!dict || len == 0) {
        if (out_cap > 0) out_buf[0] = '\0';
        return 0;
    }
#ifndef FS_NO_TEXT_LOADER
    if (dict->custom) return fs_text_simplified(dict->custom, utf8, len, out_buf, out_cap);
#endif
    ensure_simplified(dict);
    size_t pos = 0, out_pos = 0;
    char enc[4];
    while (pos < len) {
        uint32_t cp = 0;
        size_t adv = fs_utf8_decode(utf8 + pos, len - pos, &cp);
        pos += adv;
        uint32_t repl = cp;
        if (dict->ts_loaded) {
            uint32_t lo = 0, hi = dict->ts_count;
            while (lo < hi) {
                uint32_t mid = lo + ((hi - lo) >> 1);
                uint32_t s = dict->ts_src[mid];
                if (s < cp) lo = mid + 1;
                else if (s > cp) hi = mid;
                else { repl = dict->ts_dst[mid]; break; }
            }
        }
        size_t n = fs_utf8_encode(repl, enc);
        if (out_pos + n < out_cap) {
            memcpy(out_buf + out_pos, enc, n);
        }
        out_pos += n;
    }
    if (out_cap > 0) out_buf[out_pos < out_cap ? out_pos : out_cap - 1] = '\0';
    return out_pos;
}
