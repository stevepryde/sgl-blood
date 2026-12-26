// SPDX-License-Identifier: MIT OR Apache-2.0
//! Velox style and SGL3D contract validation. See README.md for source and ABI.
#[cfg(not(target_arch = "wasm32"))]
mod hlsl;
mod loops;
#[cfg(not(target_arch = "wasm32"))]
mod msl;
mod r3d;
#[cfg(not(target_arch = "wasm32"))]
mod spv;
pub use r3d::sgl_r3d_validate;

const INVALID: u32 = 1;
const LOOP_ERROR: u32 = 2;

// Naga lowers left-deep expressions recursively even when the source has
// no parentheses. Bound both shapes before entering it on native and Wasm.
fn complexity_error(source: &str) -> Option<naga::SourceLocation> {
    let mut chars = source.char_indices().peekable();
    let mut comments = 0usize;
    let mut depth = 0usize;
    let mut angles = 0usize;
    let mut operators = 0usize;
    while let Some((i, c)) = chars.next() {
        let next = chars.peek().map(|&(_, c)| c);
        match (c, next) {
            ('/', Some('*')) => {
                chars.next();
                comments += 1;
                continue;
            }
            ('*', Some('/')) if comments > 0 => {
                chars.next();
                comments -= 1;
                continue;
            }
            _ if comments > 0 => continue,
            ('/', Some('/')) => {
                // WGSL line comments also end at Unicode line breaks.
                chars.find(|&(_, c)| matches!(c, '\n'..='\r' | '\u{85}' | '\u{2028}' | '\u{2029}'));
                continue;
            }
            _ => {}
        }
        if matches!(c, ';' | '{' | '}') {
            // Comparisons can leave unmatched '<' within a statement.
            angles = 0;
            operators = 0;
        }
        match c {
            '(' | '{' | '[' => depth += 1,
            ')' | '}' | ']' => depth = depth.saturating_sub(1),
            '<' => angles += 1,
            '>' => angles = angles.saturating_sub(1),
            _ => {}
        }
        match c {
            '.' if next.is_some_and(|n| n.is_ascii_digit())
                || i > 0 && source.as_bytes()[i - 1].is_ascii_digit() => {}
            '=' | '&' | '|' if next == Some(c) => {
                chars.next();
                operators += 1;
            }
            '+' | '-' | '*' | '/' | '%' | '&' | '|' | '^' | '!' | '~' | '<' | '>' | '[' | '.' => {
                operators += 1;
            }
            _ => {}
        }
        if depth + angles > 128 || operators > 256 {
            return Some(naga::Span::from(i..i + 1).location(source));
        }
    }
    None
}

fn diagnostic(source: &str) -> Option<(Option<naga::SourceLocation>, String)> {
    if let Some(loc) = complexity_error(source) {
        return Some((Some(loc), "expression complexity exceeds limit".to_owned()));
    }
    let module = match naga::front::wgsl::parse_str(source) {
        Ok(module) => module,
        Err(err) => return Some((err.location(source), err.message().to_owned())),
    };
    let err = naga::valid::Validator::new(
        naga::valid::ValidationFlags::all(),
        naga::valid::Capabilities::default(),
    )
    .validate(&module)
    .err()?;
    let location = err.spans().next().map(|(span, _)| span.location(source));
    let mut cause: &dyn std::error::Error = &err;
    while let Some(inner) = cause.source() {
        cause = inner;
    }
    Some((location, cause.to_string()))
}

/// Validate a standalone WGSL module. Return zero on success, otherwise the
/// required byte length of "line\tcolumn\tmessage" (1 without an output buffer).
/// Short buffers receive a complete UTF-8 prefix without a NUL terminator.
///
/// # Safety
/// Non-null input and output pointers must be valid for reading `len` bytes
/// and writing `out_cap` bytes respectively, in disjoint allocations.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_wgsl_diagnose(
    wgsl: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
) -> u32 {
    let (location, message) = if wgsl.is_null() || len > isize::MAX as usize {
        (None, "invalid WGSL input buffer".to_owned())
    } else {
        // SAFETY: the caller lends the input for the duration of this call.
        let bytes = unsafe { std::slice::from_raw_parts(wgsl, len) };
        match std::str::from_utf8(bytes) {
            Ok(source) => match diagnostic(source) {
                None => return 0,
                Some(error) => error,
            },
            Err(_) => (None, "WGSL must be UTF-8".to_owned()),
        }
    };
    if out.is_null() || out_cap == 0 {
        return 1;
    }
    let (line, col) = location.map_or((1, 1), |loc| (loc.line_number, loc.line_position));
    let text = format!("{line}\t{col}\t{message}");
    let mut count = out_cap.min(text.len());
    while !text.is_char_boundary(count) {
        count -= 1;
    }
    // SAFETY: the destination is caller-owned and count fits in both buffers.
    unsafe { std::ptr::copy_nonoverlapping(text.as_ptr(), out, count) };
    u32::try_from(text.len()).unwrap_or(u32::MAX)
}

/// Validate one complete Velox WGSL module, with the game style appended at
/// byte offset `style_start`. Returns 0 on success, 1 for invalid WGSL or
/// declarations, and 2 for an unbounded or over-budget loop.
///
/// Passing `style_start == len` selects trusted whole-module offline validation
/// (no appended game style). Built-ins may use subgroups, f16, ray queries
/// and binding arrays without expanding the custom-style capability set.
///
/// # Safety
/// `wgsl` must be readable for `len` bytes in one allocation for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_validate(wgsl: *const u8, len: usize, style_start: u32) -> u32 {
    if wgsl.is_null() || len > isize::MAX as usize {
        return INVALID;
    }
    // SAFETY: The host borrows the shader slice until validation returns.
    let bytes = unsafe { std::slice::from_raw_parts(wgsl, len) };
    let Ok(source) = std::str::from_utf8(bytes) else {
        return INVALID;
    };
    let start = style_start as usize;
    if !source.is_char_boundary(start) || complexity_error(source).is_some() {
        return INVALID;
    }
    // Offline built-ins have no game style. Naga 30 supports subgroup
    // operations but not their enable directive (wgpu#5555). Keep all byte
    // offsets intact and leave the custom style capability set unchanged.
    let mut capabilities = naga::valid::Capabilities::CUBE_ARRAY_TEXTURES
        | naga::valid::Capabilities::SHADER_FLOAT16_IN_FLOAT32;
    if start == len && source.starts_with("enable f16;") {
        capabilities |= naga::valid::Capabilities::SHADER_FLOAT16;
    }
    if start == len {
        // Trusted offline scene queries and Tier 2 material tables only.
        capabilities |= naga::valid::Capabilities::RAY_QUERY
            | naga::valid::Capabilities::TEXTURE_AND_SAMPLER_BINDING_ARRAY
            | naga::valid::Capabilities::TEXTURE_AND_SAMPLER_BINDING_ARRAY_NON_UNIFORM_INDEXING;
    }
    let normalized;
    let source = if start == len && source.starts_with("enable subgroups;\n") {
        capabilities |= naga::valid::Capabilities::SUBGROUP;
        normalized = source.replacen("enable subgroups;", "                 ", 1);
        &normalized
    } else {
        source
    };
    let Ok(module) = naga::front::wgsl::parse_str(source) else {
        return INVALID;
    };
    if naga::valid::Validator::new(naga::valid::ValidationFlags::all(), capabilities)
        .validate(&module)
        .is_err()
    {
        return INVALID;
    }
    // Naga may reorder functions. Inspect source spans, including those of
    // uncalled helpers. A Velox entry point always has an executable body.
    let supplied = |span: naga::Span| span.to_range().is_none_or(|range| range.start >= start);
    if module.entry_points.iter().any(|entry| {
        // An empty shader can have a synthetic return with no source span.
        // Each Velox entry has a real statement in the host prefix.
        entry
            .function
            .body
            .span_iter()
            .all(|(_, span)| supplied(*span))
    }) || module
        .global_variables
        .iter()
        .any(|(handle, _)| supplied(module.global_variables.get_span(handle)))
    {
        return INVALID;
    }
    match loops::check_loops(&module, |_, span| supplied(span)) {
        Ok(()) => 0,
        Err(_) => LOOP_ERROR,
    }
}

// The validator owns separate Wasm memory. The JS adapter copies the module
// here once at renderer creation. No shader data crosses on the frame path.
#[cfg(target_arch = "wasm32")]
#[unsafe(no_mangle)]
pub extern "C" fn shader_alloc(len: usize) -> *mut u8 {
    Box::into_raw(vec![0u8; len].into_boxed_slice()).cast()
}

/// # Safety
/// The same pointer and length returned by shader_alloc must be freed once.
#[cfg(target_arch = "wasm32")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shader_free(ptr: *mut u8, len: usize) {
    // SAFETY: The adapter returns the original boxed slice after validation.
    unsafe { drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len))) }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn diagnose(source: &str, out: &mut [u8]) -> usize {
        // SAFETY: the borrowed slices are live, disjoint and sized as passed.
        unsafe {
            sgl_wgsl_diagnose(source.as_ptr(), source.len(), out.as_mut_ptr(), out.len()) as usize
        }
    }

    #[test]
    fn valid_module_needs_no_buffer() {
        assert_eq!(
            diagnose("@compute @workgroup_size(1) fn main() {}", &mut []),
            0
        );
    }

    #[test]
    fn deep_expressions_are_diagnosed_before_naga() {
        let mut out = [0; 128];
        let source = format!("fn f() {{\n  let a={}1; }}", "1+".repeat(5000));
        let size = diagnose(&source, &mut out);
        assert_eq!(&out[..size], b"2\t522\texpression complexity exceeds limit");
        assert_eq!(validate("", &source), INVALID);
        for open in ["(", "[", "{", "array<"] {
            let source = format!("fn f() {{ let a = {}", open.repeat(5000));
            let size = diagnose(&source, &mut out);
            assert!(out[..size].ends_with(b"\texpression complexity exceeds limit"));
        }
    }

    #[test]
    fn complexity_ignores_nested_comments_and_separate_statements() {
        let floats = format!("fn f() {{ let a = {}1.0; }}", "1.0+".repeat(160));
        assert_eq!(diagnose(&floats, &mut []), 0);
        let noise = "(+/* */".repeat(500);
        let source = format!(
            "/* {noise} */ fn f() {{ // {noise}\n var a = 0; {} }}",
            "a = a + 1;".repeat(300)
        );
        assert_eq!(diagnose(&source, &mut []), 0);
    }

    #[test]
    fn parse_error_points_at_missing_expression() {
        let source = "fn f() {\n  let a = ;\n}";
        let mut out = [0; 256];
        let size = diagnose(source, &mut out);
        let text = std::str::from_utf8(&out[..size]).unwrap();
        assert!(text.starts_with("2\t11\t"), "{text}");
        assert_eq!(diagnose(source, &mut []), 1);
        // SAFETY: null output is explicitly supported.
        assert_eq!(
            unsafe { sgl_wgsl_diagnose(source.as_ptr(), source.len(), std::ptr::null_mut(), 32) },
            1
        );
    }

    #[test]
    fn validation_error_reports_function_span() {
        let source = "\n  fn f() -> u32 { return false; }";
        let module = naga::front::wgsl::parse_str(source).unwrap();
        assert!(!module.functions.is_empty());
        let mut out = [0; 256];
        let size = diagnose(source, &mut out);
        let text = std::str::from_utf8(&out[..size]).unwrap();
        assert!(text.starts_with("2\t3\t"), "{text}");
    }

    #[test]
    fn truncated_diagnostic_preserves_utf8_and_reports_required_length() {
        let source = "fn f() { let a = 未知; }";
        let mut out = [0; 256];
        let size = diagnose(source, &mut out);
        let start = std::str::from_utf8(&out[..size])
            .unwrap()
            .find('未')
            .unwrap();
        let mut short = [0xff; 256];
        assert_eq!(diagnose(source, &mut short[..start + 1]), size);
        assert_eq!(&short[..start], &out[..start]);
        assert_eq!(short[start], 0xff);
    }

    fn validate(host: &str, style: &str) -> u32 {
        let source = format!("{host}\n{style}");
        // SAFETY: source is immutable and live throughout the call.
        unsafe { sgl_validate(source.as_ptr(), source.len(), (host.len() + 1) as u32) }
    }

    #[test]
    fn trusts_existing_bindings_but_rejects_injected_declarations() {
        let host = "@group(0) @binding(0) var<uniform> scale: f32;
                    @fragment fn render() -> @location(0) f32 { return gain(scale); }";
        let style = "fn gain(value: f32) -> f32 { return value * 2.0; }";
        assert_eq!(validate(host, style), 0);
        assert_eq!(validate(host, "fn gain() -> f32 { return 1.0; }"), INVALID);
        assert_eq!(
            validate("", "@group(1) @binding(0) var<uniform> view: f32;"),
            INVALID
        );
        assert_eq!(
            validate("", "@compute @workgroup_size(1) fn main() {}"),
            INVALID
        );
    }

    #[test]
    fn counts_helper_calls_and_unused_dynamic_loops() {
        let host = "fn sample_set() { for (var i = 0u; i < 16u; i++) {} }";
        let under = "fn apply() { for (var j = 0u; j < 16u; j++) {sample_set();} }";
        let over = "fn apply() { for (var j = 0u; j < 17u; j++) {sample_set();} }";
        assert_eq!(validate(host, under), 0);
        assert_eq!(validate(host, over), LOOP_ERROR);
        assert_eq!(
            validate(
                host,
                "fn unused(n: u32) { for (var j = 0u; j < n; j++) {} }"
            ),
            LOOP_ERROR
        );
    }
}
