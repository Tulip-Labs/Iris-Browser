// The part of Iris's Rust core (core/src/adblock_ffi.rs, lib.rs) the engine
// calls: Brave's adblock-rust behind a flat C interface. Rust is the source;
// tools/abi_rust.nim checks this header against it.
#ifndef IRIS_CORE_H
#define IRIS_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct IrisAdblockBuilder IrisAdblockBuilder;
typedef struct IrisAdblock IrisAdblock;

enum { IRIS_ALLOW = 0, IRIS_BLOCK = 1, IRIS_REDIRECT = 2, IRIS_REWRITE = 3 };

typedef struct IrisVerdict {
    uint32_t action;
    char *payload;
} IrisVerdict;

const char *iris_core_version(void);
void iris_string_free(char *s);
void iris_bytes_free(uint8_t *p, size_t len);

IrisAdblockBuilder *iris_adblock_builder_create(void);
void iris_adblock_builder_destroy(IrisAdblockBuilder *b);
bool iris_adblock_builder_add_list(IrisAdblockBuilder *b, const uint8_t *text, size_t len);
bool iris_adblock_builder_set_resources(IrisAdblockBuilder *b, const uint8_t *json, size_t len);
IrisAdblock *iris_adblock_build(IrisAdblockBuilder *b);
void iris_adblock_destroy(IrisAdblock *e);
bool iris_adblock_check(const IrisAdblock *e, const char *url, const char *source_url, const char *request_type, IrisVerdict *out);
void iris_verdict_free(IrisVerdict *v);
char *iris_adblock_cosmetic(const IrisAdblock *e, const char *url);
char *iris_adblock_class_id_css(const IrisAdblock *e, const char *classes, const char *ids, const char *exceptions);
uint8_t *iris_adblock_serialize(const IrisAdblock *e, size_t *len);
IrisAdblock *iris_adblock_deserialize(const uint8_t *p, size_t len);

#ifdef __cplusplus
}
#endif

#endif
