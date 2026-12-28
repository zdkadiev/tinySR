// The callback is installed once, after GPU warmup. Its buffers are borrowed
// for the duration of this synchronous call only. Streaming caches stay in Rust.
type FullEncoder = extern "C" fn(usize, *const f32, usize, *mut f32, usize) -> i32;
static FULL_ENCODER: std::sync::OnceLock<FullEncoder> = std::sync::OnceLock::new();

#[unsafe(no_mangle)]
pub extern "C" fn keymic_set_encoder(encode: FullEncoder) {
    let _ = FULL_ENCODER.set(encode);
}

pub(crate) fn full_encoder(
    lang: usize,
    features: &[f32],
    frames: usize,
    rows: usize,
) -> Option<Vec<f32>> {
    let encode = FULL_ENCODER.get()?;
    if features.len() != frames * 80 {
        return None;
    }
    let mut output = vec![0.0; rows * 512];
    let ok = encode(lang, features.as_ptr(), frames, output.as_mut_ptr(), rows);
    (ok == 1).then_some(output)
}
