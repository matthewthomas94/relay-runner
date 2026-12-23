//! FLARE Large on Apple MLX through mlx-rs. Layer maths follows Speechless `Engine/flare`
//! (MIT, with ConvNeXt MIT and Transformers Apache 2.0 parts).

use std::collections::HashMap;
use std::path::Path;

use mlx_rs::fast::{layer_norm, rms_norm, rope, scaled_dot_product_attention};
use mlx_rs::nn::{gelu, relu, silu};
use mlx_rs::ops::{concatenate, conv1d, conv2d, conv3d, sigmoid};
use mlx_rs::{Array, Dtype, Stream, with_stream};

use crate::search::{Decoder, Encoder, Result, WIDTH, position};

struct Weights {
    tensors: HashMap<String, Array>,
    dtype: Dtype,
    stream: Stream,
}

impl Weights {
    fn load(path: &Path, runtime: &str) -> Result<Self> {
        let dtype = if runtime == "mlx" {
            Dtype::Float16
        } else {
            Dtype::Float32
        };
        // MLX keeps freed buffers for reuse without limit: 4.9 GB at the peak instead of 2.0 GB.
        mlx_rs::memory::set_cache_limit(256 << 20)?;
        let stream = if runtime == "mlx-cpu" {
            Stream::cpu()
        } else {
            Stream::gpu()
        };
        // MLX reads files on a CPU stream only.
        let tensors = Array::load_safetensors(path)?;
        let tensors = with_stream(&stream, || Self::prepare(tensors, dtype))?;
        Ok(Self {
            tensors,
            dtype,
            stream,
        })
    }

    fn prepare(
        mut tensors: HashMap<String, Array>,
        dtype: Dtype,
    ) -> Result<HashMap<String, Array>> {
        for (name, tensor) in &mut tensors {
            let mut t = tensor.as_dtype(dtype)?;
            // MLX convolutions are channels-last: O×spatial×I. Linear weights are stored transposed.
            t = match t.ndim() {
                5 => t.transpose_axes(&[0, 2, 3, 4, 1])?,
                4 => t.transpose_axes(&[0, 2, 3, 1])?,
                3 => t.transpose_axes(&[0, 2, 1])?,
                2 if name != "embed_tokens.weight" => t.transpose()?,
                _ => t,
            };
            *tensor = t;
        }
        mlx_rs::transforms::eval(tensors.values())?;
        Ok(tensors)
    }

    fn get(&self, name: &str) -> &Array {
        self.tensors
            .get(name)
            .unwrap_or_else(|| panic!("missing weight {name}"))
    }

    fn linear(&self, x: &Array, name: &str) -> Result<Array> {
        let y = x.matmul(self.get(&format!("{name}.weight")))?;
        Ok(match self.tensors.get(&format!("{name}.bias")) {
            Some(bias) => y.add(bias)?,
            None => y,
        })
    }

    fn layer_norm(&self, x: &Array, name: &str, eps: f32) -> Result<Array> {
        let (w, b) = (
            self.get(&format!("{name}.weight")),
            self.get(&format!("{name}.bias")),
        );
        Ok(layer_norm(x, w, b, eps)?)
    }

    fn rms_norm(&self, x: &Array, name: &str) -> Result<Array> {
        Ok(rms_norm(
            x,
            Some(self.get(&format!("{name}.weight"))),
            1e-6,
        )?)
    }

    fn conv2d(
        &self,
        x: &Array,
        name: &str,
        stride: i32,
        padding: i32,
        groups: i32,
    ) -> Result<Array> {
        let y = conv2d(
            x,
            self.get(&format!("{name}.weight")),
            (stride, stride),
            (padding, padding),
            (1, 1),
            groups,
        )?;
        Ok(y.add(self.get(&format!("{name}.bias")))?)
    }
}

pub struct MlxEncoder(Weights);

impl MlxEncoder {
    pub fn load(model: &Path, runtime: &str) -> Result<Self> {
        Ok(Self(Weights::load(
            &model.join("encoder.safetensors"),
            runtime,
        )?))
    }

    /// One stream: 3D convolution over time, then ConvNeXt on every frame. `T×768`.
    fn frontend(&self, pixels: &[f32], frames: i32, stream: &str) -> Result<Array> {
        let w = &self.0;
        let p = format!("feature_extractor_video_{stream}.resnet");
        let x = Array::from_slice(pixels, &[1, frames, 88, 88, 1]).as_dtype(w.dtype)?;
        let kernel = w.get(&format!("{p}.frontend3D.0.weight"));
        let x = conv3d(&x, kernel, (1, 4, 4), (2, 0, 0), (1, 1, 1), 1)?;
        let mut x = w
            .layer_norm(&x, &format!("{p}.frontend3D.1"), 1e-6)?
            .reshape(&[frames, 22, 22, 96])?;
        for (stage, (channels, padding)) in [(96, 3), (192, 3), (384, 2), (768, 1)]
            .into_iter()
            .enumerate()
        {
            if stage > 0 {
                let down = format!("{p}.trunk.downsample_layers.{stage}");
                x = w.layer_norm(&x, &format!("{down}.0"), 1e-6)?;
                x = w.conv2d(
                    &x,
                    &format!("{down}.1"),
                    2,
                    if stage == 2 { 1 } else { 0 },
                    1,
                )?;
            }
            for block in 0..2 {
                let b = format!("{p}.trunk.stages.{stage}.{block}");
                let y = w.conv2d(&x, &format!("{b}.dwconv"), 1, padding, channels)?;
                let y = w.layer_norm(&y, &format!("{b}.norm"), 1e-6)?;
                let y = gelu(w.linear(&y, &format!("{b}.pwconv1"))?)?;
                let y = w.linear(&y, &format!("{b}.pwconv2"))?;
                x = x.add(y.multiply(w.get(&format!("{b}.gamma")))?)?;
            }
        }
        let x = w.layer_norm(
            &x.mean_axes(&[1, 2], false)?,
            &format!("{p}.trunk.norm"),
            1e-6,
        )?;
        w.linear(&x, &format!("feature_extractor_video_{stream}.proj"))
    }

    fn mlp(&self, x: &Array, layer: &str, norm: &str, mlp: &str) -> Result<Array> {
        let w = &self.0;
        let y = w.rms_norm(x, &format!("{layer}.{norm}"))?;
        let gate = silu(w.linear(&y, &format!("{layer}.{mlp}.gate_proj"))?)?;
        let y = gate.multiply(w.linear(&y, &format!("{layer}.{mlp}.up_proj"))?)?;
        let y = w.linear(&y, &format!("{layer}.{mlp}.down_proj"))?;
        Ok(x.add(y.multiply(Array::from_f32(0.5).as_dtype(w.dtype)?)?)?)
    }

    fn attention(&self, x: &Array, layer: &str) -> Result<Array> {
        let w = &self.0;
        let frames = x.dim(1);
        let y = w.rms_norm(x, &format!("{layer}.input_layernorm2"))?;
        let heads = |name: &str, n: i32| -> Result<Array> {
            let h = w.linear(&y, &format!("{layer}.self_attn.{name}"))?;
            Ok(h.reshape(&[1, frames, n, 64])?
                .transpose_axes(&[0, 2, 1, 3])?)
        };
        let turn = |h: Array| rope(&h, 64, false, 1e6, 1.0, 0, None);
        let (q, k, v) = (
            turn(heads("q_proj", 12)?)?,
            turn(heads("k_proj", 2)?)?,
            heads("v_proj", 2)?,
        );
        let y = scaled_dot_product_attention(&q, &k, &v, 1.0 / 8.0, None, None)?;
        let y = y
            .transpose_axes(&[0, 2, 1, 3])?
            .reshape(&[1, frames, WIDTH as i32])?;
        Ok(x.add(w.linear(&y, &format!("{layer}.self_attn.o_proj"))?)?)
    }

    fn convolution(&self, x: &Array, layer: &str) -> Result<Array> {
        let w = &self.0;
        let y = w.linear(
            &w.rms_norm(x, &format!("{layer}.conv.net.0"))?,
            &format!("{layer}.conv.net.1"),
        )?;
        let halves = y.split_equal(2, -1)?;
        let y = halves[0].multiply(sigmoid(&halves[1])?)?;
        let y = conv1d(
            &y,
            w.get(&format!("{layer}.conv.net.4.conv.weight")),
            1,
            7,
            1,
            WIDTH as i32,
        )?;
        let y = y.add(w.get(&format!("{layer}.conv.net.4.conv.bias")))?;
        let y = silu(w.rms_norm(&y, &format!("{layer}.conv.net.6"))?)?;
        Ok(x.add(w.linear(&y, &format!("{layer}.conv.net.8"))?)?)
    }
}

impl Encoder for MlxEncoder {
    fn encode(&mut self, lip: &[f32], face: &[f32], frames: usize) -> Result<Vec<f32>> {
        with_stream(&self.0.stream, || self.run(lip, face, frames))
    }
}

impl MlxEncoder {
    fn run(&self, lip: &[f32], face: &[f32], frames: usize) -> Result<Vec<f32>> {
        let w = &self.0;
        let frames = frames as i32;
        let face = self.frontend(face, frames, "face")?;
        let lip = self.frontend(lip, frames, "lip")?;
        let audio = mlx_rs::ops::zeros_dtype(&[frames, WIDTH as i32], w.dtype)?;
        let x = concatenate(&[audio, face, lip], -1)?.reshape(&[1, frames, 3 * WIDTH as i32])?;
        let mut x = w.linear(&w.layer_norm(&x, "layer_norm", 1e-5)?, "post_extract_proj")?;
        for i in 0..18 {
            let layer = format!("encoder.layers.{i}");
            x = self.mlp(&x, &layer, "input_layernorm1", "mlp1")?;
            x = self.attention(&x, &layer)?;
            x = self.convolution(&x, &layer)?;
            x = self.mlp(&x, &layer, "input_layernorm3", "mlp2")?;
            x = w.rms_norm(&x, &format!("{layer}.post_layernorm"))?;
        }
        Ok(x.to_vec_cast::<f32>()?)
    }
}

pub struct MlxDecoder {
    weights: Weights,
    cross: Vec<(Array, Array)>,
    history: Vec<Option<(Array, Array)>>,
}

impl MlxDecoder {
    pub fn load(model: &Path, runtime: &str) -> Result<Self> {
        let weights = Weights::load(&model.join("decoder.safetensors"), runtime)?;
        Ok(Self {
            weights,
            cross: vec![],
            history: vec![],
        })
    }

    fn heads(&self, x: &Array, name: &str) -> Result<Array> {
        let h = self.weights.linear(x, name)?;
        Ok(h.reshape(&[x.dim(0), x.dim(1), 4, 192])?
            .transpose_axes(&[0, 2, 1, 3])?)
    }

    fn attend(&self, x: &Array, k: &Array, v: &Array, name: &str) -> Result<Array> {
        let q = self.heads(x, &format!("{name}.q_proj"))?;
        let beams = x.dim(0);
        let expand = |a: &Array| mlx_rs::ops::broadcast_to(a, &[beams, 4, a.dim(2), 192]);
        let y = scaled_dot_product_attention(
            &q,
            expand(k)?,
            expand(v)?,
            1.0 / 192f32.sqrt(),
            None,
            None,
        )?;
        let y = y
            .transpose_axes(&[0, 2, 1, 3])?
            .reshape(&[beams, 1, WIDTH as i32])?;
        self.weights.linear(&y, &format!("{name}.out_proj"))
    }
}

impl Decoder for MlxDecoder {
    fn start(&mut self, encoded: &[f32], frames: usize) -> Result<()> {
        let stream = self.weights.stream.clone();
        with_stream(&stream, || self.read(encoded, frames))
    }

    fn step(&mut self, tokens: &[u32], step: usize, parents: &[u32]) -> Result<Vec<f32>> {
        let stream = self.weights.stream.clone();
        with_stream(&stream, || self.next(tokens, step, parents))
    }
}

impl MlxDecoder {
    fn read(&mut self, encoded: &[f32], frames: usize) -> Result<()> {
        let x = Array::from_slice(encoded, &[1, frames as i32, WIDTH as i32])
            .as_dtype(self.weights.dtype)?;
        self.cross = (0..6)
            .map(|i| {
                let name = format!("layers.{i}.encoder_attn");
                Ok((
                    self.heads(&x, &format!("{name}.k_proj"))?,
                    self.heads(&x, &format!("{name}.v_proj"))?,
                ))
            })
            .collect::<Result<_>>()?;
        mlx_rs::transforms::eval(self.cross.iter().flat_map(|(k, v)| [k, v]))?;
        self.history = vec![None; 6];
        Ok(())
    }

    fn next(&mut self, tokens: &[u32], step: usize, parents: &[u32]) -> Result<Vec<f32>> {
        let beams = tokens.len() as i32;
        let w = &self.weights;
        let embedding = w.get("embed_tokens.weight");
        let parents = Array::from_slice(parents, &[beams]);
        let place = Array::from_slice(&position(step), &[1, 1, WIDTH as i32]).as_dtype(w.dtype)?;
        let tokens = Array::from_slice(tokens, &[beams, 1]);
        let mut x = embedding.take_axis(&tokens, 0)?.add(&place)?;
        let mut history = vec![];
        for (i, old) in self.history.iter().enumerate() {
            let layer = format!("layers.{i}");
            let y = w.layer_norm(&x, &format!("{layer}.self_attn_layer_norm"), 1e-5)?;
            let mut k = self.heads(&y, &format!("{layer}.self_attn.k_proj"))?;
            let mut v = self.heads(&y, &format!("{layer}.self_attn.v_proj"))?;
            if let Some((old_k, old_v)) = old {
                k = concatenate(&[old_k.take_axis(&parents, 0)?, k], 2)?;
                v = concatenate(&[old_v.take_axis(&parents, 0)?, v], 2)?;
            }
            x = x.add(self.attend(&y, &k, &v, &format!("{layer}.self_attn"))?)?;
            history.push(Some((k, v)));
            let y = w.layer_norm(&x, &format!("{layer}.encoder_attn_layer_norm"), 1e-5)?;
            let (k, v) = &self.cross[i];
            x = x.add(self.attend(&y, k, v, &format!("{layer}.encoder_attn"))?)?;
            let y = w.layer_norm(&x, &format!("{layer}.final_layer_norm"), 1e-5)?;
            let y = relu(w.linear(&y, &format!("{layer}.fc1"))?)?;
            x = x.add(w.linear(&y, &format!("{layer}.fc2"))?)?;
        }
        self.history = history;
        let logits = w
            .layer_norm(&x, "layer_norm", 1e-5)?
            .matmul(embedding.transpose()?)?;
        Ok(logits.reshape(&[-1])?.to_vec_cast::<f32>()?)
    }
}
