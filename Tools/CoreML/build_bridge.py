"""Build the pinned TinyASR with an optional full-context encoder callback."""

import os
import shutil
import subprocess
from pathlib import Path

from weights import ROOT

src = ROOT / ".deps/tinyasr"
out = ROOT / ".build/encoder/static"
revision = subprocess.check_output(
    ["git", "-C", src, "rev-parse", "HEAD"], text=True
).strip()
if revision != "39021c5372df3d311c9968583c60331e03ab097b":
    raise ValueError("Check encoder shapes before using a different TinyASR")
shutil.copytree(src / "src", out / "src", dirs_exist_ok=True)
for name in ("Cargo.toml", "LICENSE"):
    shutil.copy(src / name, out)
with (out / "src/ffi.rs").open("a") as f:
    f.write("\n" + Path(__file__).with_name("full.rs").read_text())


# Do not modify the dependency checkout. Fail if the pinned code has changed.
def replace(file, anchor, replacement):
    path = out / "src" / file
    s = path.read_text()
    if s.count(anchor) != 1:
        raise ValueError(f"Unexpected TinyASR source in {file}")
    path.write_text(s.replace(anchor, replacement))


# In TinyASR's ARM matrix kernel the first row starts at zero even for
# nonzero column tiles. Subtract the tile origin only after adding j0,
# matching the single-panel path and avoiding debug integer underflow.
replace(
    "kernels.rs",
    "let o0 = (2 * p0 - r0) * stride - c0;",
    "let o0 = (2 * p0 - r0) * stride;",
)
replace(
    "kernels.rs", "assert!(o0 + j0 + (2 * pairs", "assert!(o0 + j0 - c0 + (2 * pairs"
)
replace("kernels.rs", "out[o0 + j0..]", "out[o0 + j0 - c0..]")

signature = "    pub fn encode_full(&self, feats: &[f32], t: usize, lang: usize) -> (Vec<f32>, usize) {"
replace(
    "model.rs",
    signature,
    signature
    + """
        let count = (t.saturating_sub(7) / 2).div_ceil(2);
        if let Some(enc) = crate::ffi::full_encoder(lang, feats, t, count) {
            return (enc, count);
        }""",
)

# KeyMic uses the greedy streaming tail only in revisable editors. For
# append-only sessions use TinyASR's existing full-context-only path: VAD
# drives preview refreshes and end-of-speech passes still use the full beam.
replace(
    "session.rs",
    "        Ok(Session {",
    "        let skip_stream = !opt.low_cpu;\n        Ok(Session {",
)
replace("session.rs", "            skip_stream: false,", "            skip_stream,")

# Bound the repeated beam search on long append-only previews. Short
# histories need the wider search to avoid losing the end of a phrase.
# Exclude replayed context from the four seconds of new speech required.
# Keep the original greedy previews for editors that can revise text.
replace(
    "session.rs",
    "        let beam = if self.opt.low_cpu && !final_pass { 1 } else { self.opt.beam };",
    """        let beam = if final_pass {
            self.opt.beam
        } else if self.opt.low_cpu {
            1
        } else if self.dec_len >= 4 * SR + self.ctx_len {
            self.opt.beam.min(2)
        } else {
            self.opt.beam
        };""",
)

# A temporary omission at a sentence boundary can leave a multi-second hole.
# Cutting halfway across it makes the next pass discard real speech as context.
# Keep that audio eligible for re-decoding, starting at the last confirmed word.
replace(
    "session.rs",
    "            let cut = at(j);\n            self.freeze(j + 1, cut, SR);",
    """            let end = (ws[j].te * SR as f64).round() as i64;
            let cut = if ws[j + 1].t - ws[j].te > 0.8 { end } else { at(j) };
            self.freeze(j + 1, cut, SR);""",
)

# Only live beam previews use the session cache. Final passes, context
# biasing, greedy previews and file recognition keep their original paths.
with (out / "src/model.rs").open("a") as f:
    f.write("\n" + Path(__file__).with_name("preview.rs").read_text())

replace(
    "session.rs",
    "    stoks: Vec<Token>,",
    "    preview: crate::model::PreviewCache,\n    stoks: Vec<Token>,",
)
replace(
    "session.rs",
    "            stoks: Vec::new(),",
    "            preview: Default::default(),\n            stoks: Vec::new(),",
)
replace(
    "session.rs",
    "        let tk = self.m.asr.full(&x, self.lang, beam, true, self.ctx_graph.as_ref());",
    """        let tk = if !final_pass && beam > 1 && self.ctx_graph.is_none() {
            self.m.asr.preview(&x, self.lang, beam, &map, &mut self.preview)
        } else {
            self.preview = Default::default();
            self.m.asr.full(&x, self.lang, beam, true, self.ctx_graph.as_ref())
        };""",
)

replace(
    "model.rs",
    "self.beam_tdt(dur, enc, te, lang, beam, ctx);",
    "self.beam_tdt(dur, enc, te, lang, beam, ctx, None);",
)
replace(
    "model.rs",
    """        ctx: Option<&crate::context::ContextGraph>,
    ) -> Vec<Token> {
        let ep = self.joiner.enc.apply(enc, t);""",
    """        ctx: Option<&crate::context::ContextGraph>,
        mut cache: Option<&mut PreviewCache>,
    ) -> Vec<Token> {
        let ep = self.joiner.enc.apply(enc, t);""",
)
replace(
    "model.rs",
    """        buckets[0] = self.start_beam(lang);
        for i in 0..t {""",
    """        let start = cache.as_deref_mut().map_or(0, |c| c.resume(&mut buckets));
        if start == 0 { buckets[0] = self.start_beam(lang); }
        for i in start..t {
            if let Some(c) = cache.as_deref_mut() {
                if c.cut > 0 && i == c.cut { c.save(&buckets[i..], dur.n()); }
            }""",
)
replace(
    "model.rs",
    "                    self.advance_batch(&mut decs, &pend, &mut ihc);",
    """                    if let Some(c) = cache.as_deref_mut() {
                        c.advance(self, &mut decs, &pend, &mut ihc);
                    } else {
                        self.advance_batch(&mut decs, &pend, &mut ihc);
                    }""",
)

# Report the weakest token score in each complete word of a live preview.
# The separate speculative tail has no influence on early publication.
replace("text.rs", "last.lp = k.logp;", "last.lp = last.lp.min(k.logp);")
replace(
    "text.rs", "log-probability of the last\n/// token", "minimum token log-probability"
)
replace(
    "lib.rs",
    "Partial { open: Vec<Word>, tail: Vec<Word> },",
    "Partial { open: Vec<Word>, tail: Vec<Word>, scores: Vec<f32> },",
)
replace(
    "session.rs",
    "            self.ev.push(Event::Partial { open, tail });",
    """            let scores = self.open.iter().map(|w| w.lp.exp()).collect();
            self.ev.push(Event::Partial { open, tail, scores });""",
)
replace(
    "ffi.rs",
    "Event::Partial { open, tail } => {",
    "Event::Partial { open, tail, scores } => {",
)
replace(
    "ffi.rs",
    "words(open, &mut o);",
    r"""words(open, &mut o);
                o.push_str(",\"scores\":[");
                for (i, score) in scores.iter().enumerate() {
                    if i > 0 { o.push(','); }
                    push_fixed(&mut o, *score, 3);
                }
                o.push(']');""",
)


subprocess.run(
    [
        "cargo",
        "build",
        "--lib",
        "--release",
        "--offline",
        "--features",
        "c-api",
        "--target-dir",
        out / "target",
    ],
    cwd=out,
    check=True,
    env={**os.environ, "MACOSX_DEPLOYMENT_TARGET": "14.0"},
)
