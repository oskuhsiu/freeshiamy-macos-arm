#ifndef FS_DICT_INTERNAL_H
#define FS_DICT_INTERNAL_H

#include "include/freeshiamy_core.h"
#include <os/lock.h>

#define FS_SUFFIXES "vrsfwlcb"

typedef struct {
    uint32_t packed;    /* c0[31:27] c1[26:22] c2[21:17] c3[16:12] c4[11:7] len[2:0] */
    uint16_t val_start;
    uint8_t  val_count;
    uint8_t  suf_mask;
} FSCodeEntry;

typedef struct {
    uint32_t reading;   /* 4 ASCII bytes packed BE, 0-padded */
    uint16_t val_start;
    uint16_t val_count;
} FSPhoneticRun;

#ifndef FS_NO_TEXT_LOADER
typedef struct FSTextStore FSTextStore;
void fs_text_store_free(FSTextStore *store);
void fs_text_input_keys(const FSTextStore *s, FSStringList *out);
void fs_text_exact(const FSTextStore *s, const char *code, size_t len, FSStringList *out);
void fs_text_prefix(const FSTextStore *s, const char *code, size_t len, FSStringList *out);
void fs_text_wildcard(const FSTextStore *s, const char *pat, size_t len, FSStringList *out);
void fs_text_codes_for(const FSTextStore *s, const char *val, size_t len, FSStringList *out);
bool fs_text_shortest_unique(const FSTextStore *s, const char *val, size_t len,
                             char *out_buf, size_t out_cap, size_t *out_len);
void fs_text_homophones(const FSTextStore *s, const char *val, size_t len, FSStringList *out);
void fs_text_pronunciation(const FSTextStore *s, const char *code, size_t len, bool match_tone,
                           FSStringList *out);
size_t fs_text_simplified(const FSTextStore *s, const char *utf8, size_t len,
                          char *out_buf, size_t out_cap);
#endif

struct FSDict {
    os_unfair_lock lock;

    /* Backing FSDB buffer (mmap or owned copy or borrowed) */
    const uint8_t *fsdb_data;
    size_t fsdb_len;
    bool fsdb_is_mmap;
    bool fsdb_owned_malloc;

    uint32_t sp_raw_size;
    uint32_t sp_comp_off;
    uint32_t sp_comp_size;
    uint32_t ts_raw_size;
    uint32_t ts_comp_off;
    uint32_t ts_comp_size;

    /* Block 0: FreeShiamy forward table (always loaded for FSDB) */
    uint8_t alphabet[32];      /* idx 1..31 -> ASCII char */
    uint8_t char_to_idx[128];  /* ASCII char -> 1..31 (0 = not in alphabet) */
    uint8_t alphabet_len;
    uint32_t max_code_len;
    uint64_t input_keys_lo;    /* ASCII 0..63 */
    uint64_t input_keys_hi;    /* ASCII 64..127 */

    FSCodeEntry *base_codes;
    uint32_t base_count;
    uint16_t *vals;            /* BMP scalar or 0xD800 + multi_idx */
    uint32_t val_total;

    char *multi_buf;
    uint16_t *multi_off;       /* multi_count + 1 */
    uint16_t multi_count;

    /* Lazy reverse index for FSDB */
    _Atomic bool rev_loaded;
    uint16_t *rev_keys;
    uint16_t *rev_off;         /* rev_key_count + 1 */
    uint16_t *rev_base;
    uint32_t rev_key_count;

    /* Block 1: Lazy Zhuyin/Phonetics */
    _Atomic bool sp_loaded;
    uint16_t *sp_bmp;          /* first sp_bmp_count entries (<= 0xFFFF) */
    uint32_t *sp_ext;          /* remaining entries (> 0xFFFF) */
    uint32_t sp_bmp_count;
    uint32_t sp_ext_count;
    FSPhoneticRun *sp_runs;
    uint32_t sp_run_count;
    uint16_t *sp_vals;         /* index into sp_bmp/sp_ext */
    uint16_t *sp_first_run;    /* char index -> run index (0xFFFF = none) */

    /* Block 2: Lazy OpenCC Simplified */
    _Atomic bool ts_loaded;
    uint32_t *ts_src;
    uint32_t *ts_dst;
    uint32_t ts_count;

#ifndef FS_NO_TEXT_LOADER
    FSTextStore *custom;
#endif
};

/* UTF-8 helpers shared across files */
size_t fs_utf8_decode(const char *s, size_t len, uint32_t *out_cp);
size_t fs_utf8_encode(uint32_t cp, char out[4]);
bool fs_wildcard_match_bytes(const char *code, size_t code_len,
                             const char *pat, size_t pat_len);

#endif /* FS_DICT_INTERNAL_H */
