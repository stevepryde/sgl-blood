// Instantiate once per host. The Blood module owns the incoming string, so
// consult its current memory buffer on each call (memory.grow can replace it).
export async function validator(url, getMemory) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`WGSL validator HTTP ${response.status}`);
  const { instance } = await WebAssembly.instantiate(await response.arrayBuffer());
  const { memory, shader_alloc, shader_free, sgl_validate } = instance.exports;
  return (ptr, len, start) => {
    const source = getMemory().buffer;
    ptr >>>= 0;
    len >>>= 0;
    if (len > 0x7fff_ffff || ptr + len > source.byteLength || (start >>> 0) > len) return 1;
    const bytes = shader_alloc(len) >>> 0;
    try {
      new Uint8Array(memory.buffer, bytes, len).set(new Uint8Array(source, ptr, len));
      return sgl_validate(bytes, len, start);
    } finally {
      shader_free(bytes, len);
    }
  };
}
