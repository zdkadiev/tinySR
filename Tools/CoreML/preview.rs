// Included in the pinned TinyASR model module. Each Session owns its own
// preview state for a single model and language.
#[derive(Default)]
pub(crate) struct PreviewCache {
    states: std::collections::HashMap<Vec<u32>, Decoding>,
    prefix: Vec<i64>,
    buckets: Vec<Vec<Hyp>>,
    cut: usize,
    passes: usize,
}

impl PreviewCache {
    // Revisit at least 2.56 s of speech, plus the synthetic silence appended
    // by compress(). Full-context embeddings can change anywhere, so restart
    // periodically even when all preceding source frame indices still match.
    const REVISIT: usize = 64;
    const MAX_PASSES: usize = 5;
    const MAX_STATES: usize = 512;

    fn prepare(&mut self, map: &[i64], beam: usize) {
        self.cut = if beam == 2 {
            map.len().saturating_sub(Self::REVISIT)
        } else {
            0
        };
        if self.passes >= Self::MAX_PASSES
            || self.cut <= self.prefix.len()
            || !map.starts_with(&self.prefix)
        {
            self.buckets.clear();
            self.passes = 0;
        }
        self.passes += 1;
    }

    // Keep an incremental pass inside the 1607-feature Core ML window.
    // Four 40 ms frames align all downsampling stages of this Zipformer.
    // Only trim frames the decoder will skip, retaining at least four
    // seconds of left context before the first resumed hypothesis.
    fn trim_frames(&self, speech_frames: usize, total_frames: usize) -> usize {
        const WINDOW: usize = 400;
        const CONTEXT: usize = 100;
        const ALIGN: usize = 4;
        if self.buckets.is_empty() || self.prefix.len() + self.buckets.len() > speech_frames {
            return 0;
        }
        let excess = total_frames.saturating_sub(WINDOW).next_multiple_of(ALIGN);
        excess.min(self.prefix.len().saturating_sub(CONTEXT) / ALIGN * ALIGN)
    }

    fn resume(&mut self, buckets: &mut [Vec<Hyp>]) -> usize {
        let start = self.prefix.len();
        if self.buckets.is_empty() || start + self.buckets.len() > buckets.len() {
            self.buckets.clear();
            return 0;
        }
        for (dst, saved) in buckets[start..].iter_mut().zip(self.buckets.drain(..)) {
            *dst = saved;
        }
        start
    }

    // Duration predictions can skip frames. Retain every pending destination
    // reachable from the prefix, including hypotheses yet to advance.
    fn save(&mut self, buckets: &[Vec<Hyp>], durations: usize) {
        self.buckets = buckets.iter().take(durations).cloned().collect();
    }

    // LSTM state depends on the complete token history. Never cache acoustic
    // scores here. Recompute the joiner for each frame in the revised suffix.
    fn advance(
        &mut self,
        model: &Model,
        pending: &mut [&mut Decoding],
        ids: &[u32],
        ihc: &mut IhCache,
    ) {
        let mut missing = Vec::new();
        let mut tokens = Vec::new();
        for (dec, &id) in pending.iter_mut().zip(ids) {
            dec.ctx.push(id);
            if let Some(state) = self.states.get(&dec.ctx) {
                dec.clone_from(state);
            } else {
                dec.ctx.pop();
                tokens.push(id);
                missing.push(&mut **dec);
            }
        }
        if missing.is_empty() {
            return;
        }
        model.advance_batch(&mut missing, &tokens, ihc);
        for dec in missing {
            if self.states.len() >= Self::MAX_STATES {
                self.states.clear();
            }
            self.states.insert(dec.ctx.clone(), dec.clone());
        }
    }
}

impl Model {
    pub(crate) fn preview(
        &self,
        audio: &[f32],
        lang: usize,
        beam: usize,
        map: &[i64],
        cache: &mut PreviewCache,
    ) -> Vec<Token> {
        let Some(dur) = self.dur.as_ref() else {
            return self.full(audio, lang, beam, true, None);
        };
        cache.prepare(map, beam);
        const SAMPLES_PER_FRAME: usize = 640;
        let trim = cache.trim_frames(map.len(), audio.len() / SAMPLES_PER_FRAME);
        let Some((mut enc, encoded)) = self.encode_audio(&audio[trim * SAMPLES_PER_FRAME..], lang)
        else {
            *cache = PreviewCache::default();
            return Vec::new();
        };
        let rows = encoded + trim;
        if trim > 0 {
            // Keep the original frame indices for TDT buckets and word times.
            // If the checkpoint can't be restored, never decode a padded prefix.
            if encoded == 0 || cache.prefix.len() + cache.buckets.len() > rows {
                *cache = PreviewCache::default();
                return self.full(audio, lang, beam, true, None);
            }
            let width = enc.len() / encoded;
            enc.resize(rows * width, 0.0);
            enc.rotate_right(trim * width);
        }
        let tokens =
            crate::par::serial(|| self.beam_tdt(dur, &enc, rows, lang, beam, None, Some(cache)));
        cache.prefix.clear();
        if !cache.buckets.is_empty() {
            cache.prefix.extend_from_slice(&map[..cache.cut]);
        }
        tokens
    }
}

#[cfg(test)]
mod preview_tests {
    use super::*;

    #[test]
    fn trims_only_a_resumable_prefix_and_preserves_left_context() {
        let map: Vec<i64> = (0..480).collect();
        let mut cache = PreviewCache::default();
        assert_eq!(cache.trim_frames(480, 500), 0);
        cache.prefix = map[..331].to_vec();
        cache.buckets = vec![vec![], vec![]];
        cache.prepare(&map, 2);
        assert_eq!(cache.trim_frames(480, 400), 0);
        assert_eq!(cache.trim_frames(480, 401), 4);
        assert_eq!(cache.trim_frames(480, 500), 100);
        assert_eq!(cache.trim_frames(480, 650), 228);
        assert_eq!(cache.trim_frames(332, 500), 0);
        cache.prepare(&map[1..], 2);
        assert_eq!(cache.trim_frames(479, 500), 0);
    }

    #[test]
    fn only_resume_growing_windows_with_identical_source_frames() {
        let mut cache = PreviewCache::default();
        let map: Vec<i64> = (0..160).collect();
        for (shift, length, beam, age, expected) in [
            (0, 160, 2, 1, 80),
            (1, 160, 2, 1, 0),
            (0, 144, 2, 1, 0),
            (0, 160, 4, 1, 0),
            (0, 160, 2, 5, 0),
        ] {
            cache.prefix = map[..80].to_vec();
            cache.buckets = vec![vec![], vec![]];
            cache.passes = age;
            cache.prepare(&map[shift..length], beam);
            assert_eq!(cache.resume(&mut vec![vec![]; 160]), expected);
            assert!(cache.buckets.is_empty());
        }
    }
}
