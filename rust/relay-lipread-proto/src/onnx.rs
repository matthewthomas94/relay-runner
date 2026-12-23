//! FLARE Large on ONNX Runtime, from the graphs `export_onnx.py` writes: the CPU, or Core ML
//! on the GPU or Neural Engine for the encoder.

use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use ort::environment::Environment;
use ort::ep;
use ort::ep::coreml::{ComputeUnits, ModelFormat};
use ort::session::Session;
use ort::value::{DynValue, Tensor};

use crate::search::{Decoder, Encoder, Result, WIDTH};

/// ONNX Runtime allows one environment per process.
fn environment() -> Result<Environment> {
    static ENVIRONMENT: OnceLock<Environment> = OnceLock::new();
    if ENVIRONMENT.get().is_none() {
        let _ = ENVIRONMENT.set(ort::init().build()?);
    }
    Ok(ENVIRONMENT.get().unwrap().clone())
}

fn session(path: &Path, units: Option<ComputeUnits>, fixed: bool) -> Result<Session> {
    let mut builder = Session::builder(&environment()?)?;
    match units {
        Some(units) => {
            let cache = path.with_file_name(format!("coreml-{units}"));
            std::fs::create_dir_all(&cache)?;
            builder = builder.with_execution_providers([ep::CoreML::default()
                .with_model_format(ModelFormat::MLProgram)
                .with_compute_units(units)
                .with_static_input_shapes(fixed)
                .with_model_cache_dir(cache.display().to_string())
                .build()
                .error_on_failure()])?;
        }
        None => builder = builder.with_intra_threads(6)?,
    }
    Ok(builder.commit_from_file(path)?)
}

pub struct OnnxEncoder {
    folder: PathBuf,
    units: Option<ComputeUnits>,
    /// Core ML wants fixed shapes, so it gets a graph per clip length.
    fixed: bool,
    // (frames, session); frames is 0 for the graph that takes any length.
    session: Option<(usize, Session)>,
}

impl OnnxEncoder {
    pub fn load(folder: &Path, runtime: &str) -> Result<Self> {
        let units = match runtime {
            "onnx-cpu" => None,
            "onnx-coreml-gpu" | "onnx-coreml-any" => Some(ComputeUnits::CPUAndGPU),
            "onnx-coreml-ane" => Some(ComputeUnits::CPUAndNeuralEngine),
            "onnx-coreml-all" => Some(ComputeUnits::All),
            _ => return Err(format!("unknown runtime {runtime}").into()),
        };
        Ok(Self {
            folder: folder.to_owned(),
            units,
            fixed: units.is_some() && runtime != "onnx-coreml-any",
            session: None,
        })
    }
}

impl Encoder for OnnxEncoder {
    fn encode(&mut self, lip: &[f32], face: &[f32], frames: usize) -> Result<Vec<f32>> {
        let key = if self.fixed { frames } else { 0 };
        if self
            .session
            .as_ref()
            .is_none_or(|(loaded, _)| *loaded != key)
        {
            self.session = None;
            let name = if key == 0 {
                "encoder.onnx".to_owned()
            } else {
                format!("encoder-{key}.onnx")
            };
            self.session = Some((
                key,
                session(&self.folder.join(name), self.units, self.fixed)?,
            ));
        }
        let (_, session) = self.session.as_mut().unwrap();
        let clip = |pixels: &[f32]| Tensor::from_array(([1, 1, frames, 88, 88], pixels.to_vec()));
        let outputs = session.run(ort::inputs!["lip" => clip(lip)?, "face" => clip(face)?])?;
        Ok(outputs["encoder"].try_extract_tensor::<f32>()?.1.to_vec())
    }
}

pub struct OnnxDecoder {
    cross: Session,
    step: Session,
    cross_kv: Option<[DynValue; 2]>,
    self_kv: Option<[DynValue; 2]>,
}

impl OnnxDecoder {
    pub fn load(folder: &Path) -> Result<Self> {
        Ok(Self {
            cross: session(&folder.join("cross.onnx"), None, false)?,
            step: session(&folder.join("step.onnx"), None, false)?,
            cross_kv: None,
            self_kv: None,
        })
    }
}

impl Decoder for OnnxDecoder {
    fn start(&mut self, encoded: &[f32], frames: usize) -> Result<()> {
        let encoded = Tensor::from_array(([1, frames, WIDTH], encoded.to_vec()))?;
        let mut outputs = self.cross.run(ort::inputs!["encoder" => encoded])?;
        self.cross_kv = Some([
            outputs.remove("cross_k").unwrap(),
            outputs.remove("cross_v").unwrap(),
        ]);
        self.self_kv = None;
        Ok(())
    }

    fn step(&mut self, tokens: &[u32], step: usize, parents: &[u32]) -> Result<Vec<f32>> {
        let ids = |x: &[u32]| {
            Tensor::from_array((
                [x.len()],
                x.iter().map(|&i| i64::from(i)).collect::<Vec<_>>(),
            ))
        };
        let empty =
            || Tensor::<f32>::new(&ort::memory::Allocator::default(), [6_usize, 1, 4, 0, 192]);
        let [self_k, self_v] = match self.self_kv.take() {
            Some(kv) => kv,
            None => [empty()?.into_dyn(), empty()?.into_dyn()],
        };
        let [cross_k, cross_v] = self.cross_kv.as_ref().ok_or("start() was not called")?;
        let position = Tensor::from_array(([(); 0].map(|()| 0usize), vec![step as i64 + 1]))?;
        let mut outputs = self.step.run(ort::inputs![
            "tokens" => ids(tokens)?,
            "position" => position,
            "parents" => ids(parents)?,
            "self_k" => self_k,
            "self_v" => self_v,
            "cross_k" => cross_k,
            "cross_v" => cross_v,
        ])?;
        let logits = outputs["logits"].try_extract_tensor::<f32>()?.1.to_vec();
        self.self_kv = Some([
            outputs.remove("next_k").unwrap(),
            outputs.remove("next_v").unwrap(),
        ]);
        Ok(logits)
    }
}
