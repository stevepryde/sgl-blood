// SPDX-License-Identifier: MIT OR Apache-2.0
//! Velox style and SGL3D contract validation. See README.md for source and ABI.
mod loops;
#[cfg(not(target_arch = "wasm32"))]
mod hlsl;
#[cfg(not(target_arch = "wasm32"))]
mod msl;
#[cfg(not(target_arch = "wasm32"))]
mod spv;
mod r3d;
pub use r3d::sgl_r3d_validate;

const INVALID: u32 = 1;
const LOOP_ERROR: u32 = 2;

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
    if !source.is_char_boundary(start) {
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
