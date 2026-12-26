#ifndef HARPER_BRIDGE_H
#define HARPER_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Lints `text` (UTF-8, null-terminated) using Harper's offline English spell and grammar checker.
///
/// - `ignored_words`: newline-separated list of custom words to ignore (may be NULL or empty).
/// - `is_markdown`: non-zero to parse as Markdown, zero for plain prose.
///
/// Returns a newly allocated UTF-8 JSON array string, or NULL on invalid input.
/// Free the returned string with `harper_string_free`.
char *harper_lint(const char *text, const char *ignored_words, uint8_t is_markdown);

/// Frees a string previously returned by `harper_lint`.
void harper_string_free(char *ptr);

#ifdef __cplusplus
}
#endif

#endif
