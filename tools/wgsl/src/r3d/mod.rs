// SPDX-License-Identifier: MIT OR Apache-2.0
//! SGL3D shader registration. Input WGSL and program templates are UTF-8.
//! Results are little-endian u32s with length-prefixed UTF-8 strings.
//! See pkg/r3d/shading_validate.blood for the corresponding decoder.
mod calls;
mod contracts;
mod derivatives;
mod resources;
mod tokens;
mod types;
mod validate;
use resources::{Dim, Kind};
use types::*;

fn word(out: &mut Vec<u8>, value: u32) {
    out.extend(value.to_le_bytes());
}
fn string(out: &mut Vec<u8>, value: &str) {
    word(out, value.len() as u32);
    out.extend(value.as_bytes());
}

fn encode_error(err: ShaderError) -> Vec<u8> {
    use ShaderError::*;
    let mut out = Vec::new();
    match err {
        Input { slot, reason } => {
            word(&mut out, 1);
            word(&mut out, slot as u32);
            string(&mut out, reason);
        }
        Limit {
            resource,
            required,
            limit,
        } => {
            word(&mut out, 2);
            string(&mut out, resource);
            word(&mut out, required);
            word(&mut out, limit);
        }
        Parse {
            message,
            line,
            column,
        } => {
            word(&mut out, 3);
            string(&mut out, &message);
            word(&mut out, line);
            word(&mut out, column);
        }
        Validate { message } => {
            word(&mut out, 4);
            string(&mut out, &message);
        }
        MissingFunction { name } => {
            word(&mut out, 5);
            string(&mut out, name);
        }
        Signature { name, expected } => {
            word(&mut out, 6);
            string(&mut out, name);
            string(&mut out, expected);
        }
        Forbidden { item, name } => {
            word(&mut out, 7);
            word(&mut out, item as u32);
            string(&mut out, &name);
        }
        Discard { function } => {
            word(&mut out, 8);
            string(&mut out, &function);
        }
        UnboundedLoop { function } => {
            word(&mut out, 9);
            string(&mut out, &function);
        }
        LoopBudget {
            function,
            iterations,
        } => {
            word(&mut out, 10);
            string(&mut out, &function);
            out.extend(iterations.to_le_bytes());
        }
        SceneDepthInVertex { function } => {
            word(&mut out, 11);
            string(&mut out, &function);
        }
        NonUniformDerivative { function } => {
            word(&mut out, 12);
            string(&mut out, &function);
        }
        NameTaken { name } => {
            word(&mut out, 13);
            string(&mut out, &name);
        }
        ParamsTooLarge { size, max } => {
            word(&mut out, 14);
            word(&mut out, size);
            word(&mut out, max);
        }
    }
    out
}

fn run(
    kind: u32,
    tier: u32,
    prefix: &str,
    source: &str,
    programs: &str,
    inputs: &[u8],
) -> Result<Vec<u8>, ShaderError> {
    let kinds = inputs
        .iter()
        .enumerate()
        .map(|(slot, b)| {
            Ok(match b {
                1 => Kind::Texture(Dim::D2),
                2 => Kind::Texture(Dim::D2Array),
                3 => Kind::Texture(Dim::D3),
                4 => Kind::Buffer,
                5 => Kind::Ocean,
                _ => {
                    return Err(ShaderError::Input {
                        slot,
                        reason: "unknown resource type",
                    });
                }
            })
        })
        .collect::<Result<Vec<_>, _>>()?;
    let mut source = source.to_owned();
    let shader = validate::validate(kind, tier == 1, prefix, &mut source, programs, &kinds)?;
    let mut out = Vec::new();
    word(&mut out, 0);
    let flags = [
        shader.may_coat,
        shader.reads_volume_path,
        shader.reads_time,
        shader.vertex_reads_time,
        shader.reads_sun,
    ];
    word(
        &mut out,
        flags
            .iter()
            .enumerate()
            .fold(0, |bits, (i, &v)| bits | ((v as u32) << i)),
    );
    word(&mut out, shader.layout.size);
    word(&mut out, shader.layout.alignment);
    word(&mut out, shader.layout.fields.len() as u32);
    for field in shader.layout.fields {
        string(&mut out, &field.name);
        word(&mut out, field.offset);
        word(&mut out, field.size);
    }
    word(&mut out, shader.inputs.len() as u32);
    for (i, input) in shader.inputs.iter().enumerate() {
        word(&mut out, inputs[i].into());
        word(&mut out, input.binding);
        word(&mut out, input.stages);
        word(&mut out, input.shades.into());
    }
    string(&mut out, &source);
    Ok(out)
}

/// Returns required bytes, writes only when the entire result fits.
/// Zero means invalid ABI input. The output may be null on a sizing call.
///
/// # Safety
/// Nonempty slices must each reference a live allocation for the indicated
/// byte count. The output must be writable and disjoint from the inputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_r3d_validate(
    kind: u32,
    tier: u32,
    prefix: *const u8,
    prefix_len: usize,
    source: *const u8,
    source_len: usize,
    programs: *const u8,
    programs_len: usize,
    inputs: *const u8,
    inputs_len: usize,
    out: *mut u8,
    out_len: usize,
) -> u32 {
    if kind > 5
        || tier > 1
        || prefix_len > 1 << 20
        || source_len > 1 << 20
        || programs_len > 32 << 20
        || inputs_len > 64
        || (out_len != 0 && out.is_null())
        || out_len > isize::MAX as usize
        || (out as usize).checked_add(out_len).is_none()
    {
        return 0;
    }
    // Unwinding native builds can recover here. On aborting Wasm builds a
    // panic traps instead, so the JavaScript host catches it and frees scratch.
    let result = std::panic::catch_unwind(|| {
        let bytes = |p: *const u8, n: usize| {
            if n == 0 {
                Some(&[][..])
            } else if p.is_null() || (p as usize).checked_add(n).is_none() {
                None
            } else {
                // SAFETY: Bounded, non-null borrowed slice per ABI contract.
                Some(unsafe { std::slice::from_raw_parts(p, n) })
            }
        };
        let text = |p, n| std::str::from_utf8(bytes(p, n)?).ok();
        Some(
            run(
                kind,
                tier,
                text(prefix, prefix_len)?,
                text(source, source_len)?,
                text(programs, programs_len)?,
                bytes(inputs, inputs_len)?,
            )
            .unwrap_or_else(encode_error),
        )
    });
    let Ok(Some(data)) = result else {
        return 0;
    };
    if data.len() <= out_len {
        // SAFETY: The caller lent an exclusive output slice with enough space.
        unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(), out, data.len()) };
    }
    data.len() as u32
}

#[cfg(test)]
mod tests;
