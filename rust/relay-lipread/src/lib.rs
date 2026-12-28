//! Open-vocabulary lip reading with FLARE Large (RR-654): normalised pixels in, text out; and
//! the service that turns camera frames into those pixels (RR-656) and punctuates the text
//! (RR-660).
//!
//! The model and every constant are described in docs/specs/lipread-pipeline.md, and the
//! choice of MLX in spikes/lipread-runtime/REPORT.md.

mod adapter;
mod align;
mod calibration;
mod capture;
mod decoder;
mod encoder;
mod files;
mod personal;
mod punctuation;
mod recording;
mod search;
mod sentences;
mod service;
mod text;
mod tokenizer;
mod training;
mod weights;
mod wire;

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use mlx_rs::{Array, Dtype};

pub use adapter::Factors;
pub use align::{Anchors, CROP_SIDE, Crop, Image};
pub use calibration::{Entry, Scores, Store, Take, default_calibration_dir};
pub use capture::{Capture, Event, Face, TimedCrop, at_25_fps, clip};
pub use files::default_model_dir;
pub use personal::{compare, delete, status, train};
pub use punctuation::Punctuator;
pub use recording::record;
pub use search::{Scorer, VOCAB, beam_search, step_limit};
pub use sentences::{SENTENCES, Sentence};
pub use service::serve;

pub type Error = Box<dyn std::error::Error + Send + Sync>;
pub type Result<T> = std::result::Result<T, Error>;

/// Width and height of the pixels the model reads.
pub const CROP: usize = 88;
/// Values per frame that the encoder gives the decoder.
pub const WIDTH: i32 = 768;

/// MLX otherwise keeps every freed GPU buffer: 4.9 GB at the peak instead of 2.1 GB.
const BUFFER_CACHE_BYTES: usize = 256 << 20;

/// Points MLX at the shaders the app ships in `Contents/Resources`, when this program runs from
/// `Contents/MacOS`. Call it before anything else uses MLX.
///
/// MLX looks beside the program and then where the build machine had the file. Beside it is no
/// place for the app's copy: codesign takes every file in `Contents/MacOS` for code.
pub fn use_bundled_shaders() -> Result<()> {
    if let Some(shaders) = bundled_shaders(&std::env::current_exe()?.canonicalize()?) {
        let shaders = shaders.to_str().ok_or("the app's path is not UTF-8")?;
        mlx_rs::metal::set_metallib_path(shaders)?;
    }
    Ok(())
}

fn bundled_shaders(program: &Path) -> Option<PathBuf> {
    let folder = program.parent()?;
    let shaders = folder.parent()?.join("Resources/mlx.metallib");
    (folder.ends_with("Contents/MacOS") && shaders.is_file()).then_some(shaders)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Precision {
    /// FP16, what the app uses.
    Half,
    /// FP32, slower. It matches the reference to 0.0001, which tells a mistake in the port
    /// from rounding.
    Full,
}

/// The two video streams at 25 fps, each `frames × CROP × CROP` normalised pixels. Either may
/// be absent.
#[derive(Clone, Debug, Default)]
pub struct Clip {
    pub lip: Option<Vec<f32>>,
    pub face: Option<Vec<f32>>,
}

impl Clip {
    /// Reads the tensors `lip` and `face`, each `1×1×frames×CROP×CROP` FP32, as the fixtures of
    /// scripts/lipread/reference.py hold them.
    pub fn load(path: &Path) -> Result<Self> {
        let mut tensors = load_tensors(path)?;
        let mut stream = |name: &str| -> Result<Option<Vec<f32>>> {
            let Some(tensor) = tensors.remove(name) else {
                return Ok(None);
            };
            let crop = CROP as i32;
            if !matches!(tensor.shape(), [1, 1, _, h, w] if (*h, *w) == (crop, crop))
                || tensor.dtype() != Dtype::Float32
            {
                return Err(format!(
                    "{}: {name} is {:?} {:?}, not 1×1×frames×{CROP}×{CROP} Float32",
                    path.display(),
                    tensor.shape(),
                    tensor.dtype()
                )
                .into());
            }
            Ok(Some(tensor.to_vec_cast::<f32>()?))
        };
        Ok(Self {
            lip: stream("lip")?,
            face: stream("face")?,
        })
    }

    /// Checks that the streams are whole and equally long.
    pub fn frames(&self) -> Result<usize> {
        let frames = |pixels: &Vec<f32>| {
            let whole = pixels.len().is_multiple_of(CROP * CROP);
            whole.then_some(pixels.len() / (CROP * CROP))
        };
        let lengths: Vec<_> = [&self.lip, &self.face]
            .into_iter()
            .flatten()
            .map(frames)
            .collect();
        match lengths[..] {
            [] => Err("a clip needs lip or face frames".into()),
            [Some(0), ..] => Err("the clip has no frames".into()),
            [Some(frames)] => Ok(frames),
            [Some(lip), Some(face)] if lip == face => Ok(lip),
            [Some(lip), Some(face)] => {
                Err(format!("{lip} lip frames but {face} face frames").into())
            }
            _ => Err(format!("a stream is not whole {CROP}×{CROP} frames").into()),
        }
    }
}

/// Every tensor of a safetensors file.
pub fn load_tensors(path: &Path) -> Result<HashMap<String, Array>> {
    Array::load_safetensors(path).map_err(|error| format!("{}: {error}", path.display()).into())
}

/// The encoder's output for one clip.
#[derive(Clone, Debug)]
pub struct Features {
    /// `frames × WIDTH`.
    pub values: Vec<f32>,
    pub frames: usize,
}

/// The loaded model. MLX arrays belong to the thread that made them, so it stays on one
/// thread; clips, features and tokens may cross.
pub struct Model {
    encoder: encoder::Encoder,
    decoder: decoder::Decoder,
    symbols: files::Symbols,
}

impl Model {
    pub fn load(model_dir: &Path, precision: Precision) -> Result<Self> {
        files::check(model_dir)?;
        let symbols = files::Symbols::load(model_dir)?;
        mlx_rs::memory::set_cache_limit(BUFFER_CACHE_BYTES)?;
        Ok(Self {
            encoder: encoder::Encoder::load(&model_dir.join(files::ENCODER), precision)?,
            decoder: decoder::Decoder::load(&model_dir.join(files::DECODER), precision)?,
            symbols,
        })
    }

    /// Reads with a personal adapter from now on.
    pub fn personalize(&mut self, factors: &Factors) -> Result<()> {
        self.encoder.merge(factors)
    }

    /// Reads two blank seconds, so the first phrase does not wait for shaders to compile. That
    /// takes seconds, unless macOS still has them from an earlier run. A beam of several paths
    /// uses shaders that a beam of one does not.
    pub fn warm_up(&self) -> Result<()> {
        let blank = Some(vec![0.0; 50 * CROP * CROP]);
        let features = self.encode(&Clip {
            lip: blank.clone(),
            face: blank,
        })?;
        self.decode(&features, 10, &|| false)?;
        Ok(())
    }

    /// One call of up to 0.7 s for the longest phrase; it cannot be interrupted.
    pub fn encode(&self, clip: &Clip) -> Result<Features> {
        let frames = clip.frames()?;
        let values = self
            .encoder
            .encode(clip.lip.as_deref(), clip.face.as_deref(), frames)?;
        if !values.iter().all(|value| value.is_finite()) {
            return Err("the lip-reading encoder gave a value that is not finite".into());
        }
        Ok(Features { values, frames })
    }

    /// The best tokens at this beam width, or `None` once `cancelled` says so. It is asked
    /// before every token.
    pub fn decode(
        &self,
        features: &Features,
        beam: usize,
        cancelled: &dyn Fn() -> bool,
    ) -> Result<Option<Vec<u32>>> {
        beam_search(
            &mut *self.scorer(features)?,
            features.frames,
            beam,
            cancelled,
        )
    }

    /// The decoder at the start of a phrase, for scoring chosen tokens.
    pub fn scorer(&self, features: &Features) -> Result<Box<dyn Scorer + '_>> {
        Ok(Box::new(
            self.decoder.read(&features.values, features.frames)?,
        ))
    }

    /// Lowercase and without punctuation, as the model writes.
    pub fn text(&self, tokens: &[u32]) -> String {
        self.symbols.text(tokens)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_missing_model_is_an_error() {
        let error = Model::load(Path::new("/nonexistent/lipread"), Precision::Half)
            .err()
            .expect("no model there");
        assert!(
            error
                .to_string()
                .starts_with("lip-reading model file /nonexistent/lipread/encoder.safetensors: "),
            "{error}"
        );
    }

    #[test]
    fn shaders_come_from_the_app_only_inside_one() {
        let root = std::env::temp_dir().join(format!("relay-lipread-app-{}", std::process::id()));
        let contents = root.join("Relay Runner.app/Contents");
        let program = contents.join("MacOS/relay-lipread");
        let shaders = contents.join("Resources/mlx.metallib");
        std::fs::create_dir_all(shaders.parent().unwrap()).unwrap();
        assert_eq!(bundled_shaders(&program), None);
        std::fs::write(&shaders, "").unwrap();
        assert_eq!(bundled_shaders(&program), Some(shaders));
        assert_eq!(bundled_shaders(&contents.join("debug/relay-lipread")), None);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_clip_needs_whole_streams_of_one_length() {
        let stream = |values: usize| Some(vec![0.0; values]);
        let frames = |lip, face| Clip { lip, face }.frames().map_err(|e| e.to_string());
        let one = CROP * CROP;
        assert_eq!(frames(stream(3 * one), stream(3 * one)), Ok(3));
        assert_eq!(frames(None, stream(2 * one)), Ok(2));
        assert_eq!(frames(stream(2 * one), None), Ok(2));
        for (lip, face, message) in [
            (None, None, "a clip needs lip or face frames"),
            (stream(0), stream(0), "the clip has no frames"),
            (stream(one), stream(0), "1 lip frames but 0 face frames"),
            (stream(one + 1), None, "a stream is not whole 88×88 frames"),
        ] {
            assert_eq!(frames(lip, face), Err(message.to_owned()));
        }
    }
}
