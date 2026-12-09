#ifndef FREESHIAMY_CORE_H
#define FREESHIAMY_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FSDict FSDict;

typedef enum {
    FS_MODE_TRADITIONAL = 0,
    FS_MODE_SIMPLIFIED  = 1,
    FS_MODE_ENGLISH     = 2
} FSOutputMode;

typedef enum {
    FS_ASSIST_OFF      = 0,
    FS_ASSIST_PRACTICE = 1,
    FS_ASSIST_HINTS    = 2
} FSCodeAssistance;

typedef enum {
    FS_KEY_TEXT = 0,
    FS_KEY_LITERAL,
    FS_KEY_SPACE,
    FS_KEY_ENTER,
    FS_KEY_RAW_COMMIT,
    FS_KEY_BACKSPACE,
    FS_KEY_ESCAPE,
    FS_KEY_LEFT,
    FS_KEY_RIGHT,
    FS_KEY_UP,
    FS_KEY_DOWN,
    FS_KEY_PAGE_UP,
    FS_KEY_PAGE_DOWN,
    FS_KEY_FIRST_PAGE,
    FS_KEY_TOGGLE_WIDTH,
    FS_KEY_TOGGLE_PRACTICE,
    FS_KEY_TOGGLE_SHORTEST_HINTS,
    FS_KEY_SELECT
} FSKeyKind;

typedef enum {
    FS_TONE_NONE    = 0,
    FS_TONE_FIRST   = 1, /* ' ' */
    FS_TONE_SECOND  = 2, /* '6' */
    FS_TONE_THIRD   = 3, /* '3' */
    FS_TONE_FOURTH  = 4, /* '4' */
    FS_TONE_NEUTRAL = 5  /* '7' */
} FSZhuyinTone;

/* Reusable flat UTF-8 string list (single contiguous buffer + offset table). */
typedef struct {
    char *data;
    uint32_t *offsets; /* count + 1 entries; item i is data[offsets[i]..offsets[i+1]] */
    uint32_t count;
    uint32_t data_len;
    uint32_t data_cap;
    uint32_t off_cap;
} FSStringList;

void fs_strlist_init(FSStringList *list);
void fs_strlist_clear(FSStringList *list);
void fs_strlist_free(FSStringList *list);
bool fs_strlist_append(FSStringList *list, const char *s, size_t len);
const char *fs_strlist_get(const FSStringList *list, uint32_t index, size_t *out_len);

/* Dictionary lifecycle */
FSDict *fs_dict_load_fsdb_file(const char *path);
FSDict *fs_dict_load_fsdb_memory(const uint8_t *data, size_t len, bool copy_data);
FSDict *fs_dict_load_text(const char *table, size_t table_len,
                          const char *phonetics, size_t phonetics_len,
                          const char *simplified, size_t simplified_len);
void fs_dict_free(FSDict *dict);

/* Dictionary metadata & queries */
uint32_t fs_dict_max_code_length(const FSDict *dict);
bool fs_dict_has_input_key(const FSDict *dict, uint32_t unicode_scalar);
void fs_dict_input_keys(const FSDict *dict, FSStringList *out);

void fs_dict_exact(const FSDict *dict, const char *code, size_t len, FSStringList *out);
void fs_dict_prefix(const FSDict *dict, const char *code, size_t len, FSStringList *out);
void fs_dict_wildcard(const FSDict *dict, const char *pattern, size_t len, FSStringList *out);
void fs_dict_codes_for(FSDict *dict, const char *value, size_t len, FSStringList *out);
bool fs_dict_shortest_unique_code(FSDict *dict, const char *value, size_t len,
                                  char *out_buf, size_t out_cap, size_t *out_len);
void fs_dict_homophones(FSDict *dict, const char *value, size_t len, FSStringList *out);
void fs_dict_pronunciation(FSDict *dict, const char *code, size_t len, bool match_tone,
                           FSStringList *out);
size_t fs_dict_simplified(FSDict *dict, const char *utf8, size_t len,
                          char *out_buf, size_t out_cap);

/* Zhuyin keyboard helpers */
bool fs_zhuyin_is_symbol_key(uint32_t cp);
bool fs_zhuyin_is_tone_key(uint32_t cp);
size_t fs_zhuyin_display(const char *keys, size_t len, char *out_buf, size_t out_cap);

/* Input engine */
#define FS_PAGE_SIZE 10
#define FS_MAX_CODE_BYTES 128

typedef struct {
    bool handled;
    bool rejected;
    bool has_committed;
    char *committed;       /* points into engine->commit_buf when has_committed */
    size_t committed_len;
} FSInputResult;

typedef struct {
    FSDict *dict;
    int lookup; /* internal Lookup enum */
    uint32_t selectable_count;
    bool matched_wildcard;

    char code[FS_MAX_CODE_BYTES];
    size_t code_len;

    FSStringList candidates;
    int32_t page;
    int32_t highlighted_index;
    bool has_explicit_highlight;
    FSOutputMode mode;
    bool is_full_width;
    FSCodeAssistance code_assistance;

    char last_code_hint[FS_MAX_CODE_BYTES];
    size_t last_code_hint_len;
    bool has_last_code_hint;

    char *commit_buf;
    size_t commit_cap;
} FSEngine;

void fs_engine_init(FSEngine *engine, FSDict *dict);
void fs_engine_free(FSEngine *engine);
void fs_engine_reset(FSEngine *engine);

FSInputResult fs_engine_set_mode(FSEngine *engine, FSOutputMode mode);
void fs_engine_set_code_assistance(FSEngine *engine, FSCodeAssistance assist);
FSInputResult fs_engine_handle(FSEngine *engine, FSKeyKind kind,
                               const char *text, size_t text_len, int32_t select_index);
FSInputResult fs_engine_commit_zhuyin(FSEngine *engine, const char *text, size_t text_len);

int32_t fs_engine_page_count(const FSEngine *engine);
bool fs_engine_is_keyboard_selectable(const FSEngine *engine, int32_t page_index);
size_t fs_engine_display_code(const FSEngine *engine, char *out_buf, size_t out_cap);

/* Zhuyin lookup session */
typedef struct {
    FSDict *dict;
    char initial;
    char medial;
    char final_key;
    FSZhuyinTone tone;
    FSStringList candidates; /* candidate texts */
    /* Per-candidate pronunciations & codes retrieved on demand via helpers or cached list */
} FSZhuyinLookup;

void fs_zhuyin_lookup_init(FSZhuyinLookup *lookup, FSDict *dict);
void fs_zhuyin_lookup_free(FSZhuyinLookup *lookup);
bool fs_zhuyin_lookup_input(FSZhuyinLookup *lookup, const char *text, size_t len);
bool fs_zhuyin_lookup_select_tone(FSZhuyinLookup *lookup, FSZhuyinTone tone);
bool fs_zhuyin_lookup_backspace(FSZhuyinLookup *lookup);
size_t fs_zhuyin_lookup_syllable(const FSZhuyinLookup *lookup, char *out_buf, size_t out_cap);
void fs_zhuyin_lookup_candidate_pronunciations(const FSZhuyinLookup *lookup,
                                               uint32_t index, FSStringList *out);
void fs_zhuyin_lookup_candidate_codes(const FSZhuyinLookup *lookup,
                                      uint32_t index, FSStringList *out);

#ifdef __cplusplus
}
#endif

#endif /* FREESHIAMY_CORE_H */
