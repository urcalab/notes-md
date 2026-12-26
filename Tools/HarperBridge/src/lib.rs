use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::sync::{Arc, OnceLock};

use harper_core::linting::{LintGroup, LintKind, Linter, Suggestion};
use harper_core::parsers::{Markdown, MarkdownOptions, PlainEnglish};
use harper_core::spell::{FstDictionary, MergedDictionary, MutableDictionary};
use harper_core::{Dialect, Document};

static CURATED_DICT: OnceLock<Arc<FstDictionary>> = OnceLock::new();

fn curated_dictionary() -> Arc<FstDictionary> {
    CURATED_DICT.get_or_init(FstDictionary::curated).clone()
}

fn build_utf16_offsets(text: &str) -> Vec<usize> {
    let mut offsets = Vec::with_capacity(text.chars().count() + 1);
    let mut utf16 = 0usize;
    for ch in text.chars() {
        offsets.push(utf16);
        utf16 += ch.len_utf16();
    }
    offsets.push(utf16);
    offsets
}

fn push_json_string(out: &mut String, s: &str) {
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                use std::fmt::Write;
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

fn lint_kind_name(kind: LintKind) -> &'static str {
    match kind {
        LintKind::Spelling => "spelling",
        _ => "grammar",
    }
}

fn lint_document(text: &str, ignored_words: &str, is_markdown: bool) -> String {
    let curated = curated_dictionary();
    let mut custom = MutableDictionary::new();
    for line in ignored_words.lines() {
        let word = line.trim();
        if !word.is_empty() {
            custom.append_word_str(word, harper_core::DictWordMetadata::default());
        }
    }

    let mut merged = MergedDictionary::new();
    merged.add_dictionary(curated);
    merged.add_dictionary(Arc::new(custom));
    let dict = Arc::new(merged);

    let document = if is_markdown {
        let parser = Markdown::new(MarkdownOptions::default());
        Document::new(text, &parser, &*dict)
    } else {
        Document::new(text, &PlainEnglish, &*dict)
    };

    let mut linter = LintGroup::new_curated(dict, Dialect::American);
    let mut lints = linter.lint(&document);
    lints.sort_by_key(|l| (l.span.start, l.span.end));

    let chars: Vec<char> = text.chars().collect();
    let utf16_offsets = build_utf16_offsets(text);

    let mut json = String::from("[");
    let mut first = true;

    for lint in lints {
        let start = lint.span.start.min(chars.len());
        let end = lint.span.end.min(chars.len());
        if end < start {
            continue;
        }
        let utf16_start = utf16_offsets[start];
        let utf16_end = utf16_offsets[end];
        let utf16_len = utf16_end.saturating_sub(utf16_start);
        if utf16_len == 0 {
            continue;
        }

        let original: String = chars[start..end].iter().collect();

        if !first {
            json.push(',');
        }
        first = false;

        json.push('{');
        json.push_str(&format!("\"location\":{},\"length\":{},", utf16_start, utf16_len));
        json.push_str("\"kind\":");
        push_json_string(&mut json, lint_kind_name(lint.lint_kind));
        json.push_str(",\"message\":");
        push_json_string(&mut json, &lint.message);
        json.push_str(",\"original\":");
        push_json_string(&mut json, &original);
        json.push_str(",\"suggestions\":[");

        for (i, suggestion) in lint.suggestions.iter().take(6).enumerate() {
            if i > 0 {
                json.push(',');
            }
            let (replacement, label): (String, String) = match suggestion {
                Suggestion::ReplaceWith(rep) => {
                    let s: String = rep.iter().collect();
                    (s.clone(), s)
                }
                Suggestion::Remove => (String::new(), format!("Remove \"{}\"", original)),
                Suggestion::InsertAfter(ins) => {
                    let inserted: String = ins.iter().collect();
                    let combined = format!("{}{}", original, inserted);
                    (combined.clone(), combined)
                }
            };
            json.push_str("{\"replacement\":");
            push_json_string(&mut json, &replacement);
            json.push_str(",\"label\":");
            push_json_string(&mut json, &label);
            json.push('}');
        }

        json.push_str("]}");
    }

    json.push(']');
    json
}

#[no_mangle]
pub extern "C" fn harper_lint(
    text: *const c_char,
    ignored_words: *const c_char,
    is_markdown: u8,
) -> *mut c_char {
    if text.is_null() {
        return std::ptr::null_mut();
    }
    let text_str = match unsafe { CStr::from_ptr(text) }.to_str() {
        Ok(s) => s,
        Err(_) => return std::ptr::null_mut(),
    };
    let ignored_str = if ignored_words.is_null() {
        ""
    } else {
        unsafe { CStr::from_ptr(ignored_words) }.to_str().unwrap_or("")
    };

    let result = lint_document(text_str, ignored_str, is_markdown != 0);
    match CString::new(result) {
        Ok(cstr) => cstr.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "C" fn harper_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}
