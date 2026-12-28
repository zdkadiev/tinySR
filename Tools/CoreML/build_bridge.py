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
