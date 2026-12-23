//! The FLARE Large encoder: two streams of pixels to one feature vector per frame.
//!
//! Ported from Speechless `Engine/flare` (MIT): `encoder.py` and FLARE's own parts (MIT),
//! `convnext.py` after ConvNeXt (MIT), and `conformer.py` after Hugging Face Transformers'
//! Qwen2, Llama and Mistral code (Apache 2.0). Changed here: rewritten in Rust for MLX, with
//! channels-last convolutions. See THIRD_PARTY_NOTICES.md.

use std::path::Path;

use mlx_rs::Array;
use mlx_rs::fast::{rms_norm, rope, scaled_dot_product_attention};
use mlx_rs::nn::{gelu, silu};
use mlx_rs::ops::{concatenate, conv1d, conv2d, conv3d, sigmoid, zeros_dtype};

use crate::weights::Weights;
use crate::{CROP, Precision, Result, WIDTH};

const LAYERS: usize = 18;
const HEADS: i32 = 12;
const KEY_VALUE_HEADS: i32 = 2;
const HEAD: i32 = 64;
/// Channels and depthwise padding of the four ConvNeXt stages.
const STAGES: [(i32, i32); 4] = [(96, 3), (192, 3), (384, 2), (768, 1)];

pub struct Encoder(Weights);

impl Encoder {
    pub fn load(path: &Path, precision: Precision) -> Result<Self> {
        Ok(Self(Weights::load(path, precision)?))
    }

    /// `frames × WIDTH` features. A stream that is absent counts as zeros, as the audio stream
    /// of the original model always does here.
    pub fn encode(
        &self,
        lip: Option<&[f32]>,
        face: Option<&[f32]>,
        frames: usize,
    ) -> Result<Vec<f32>> {
        let w = &self.0;
        let frames = i32::try_from(frames)?;
        let absent = zeros_dtype(&[frames, WIDTH], w.dtype)?;
        let stream = |pixels: Option<&[f32]>, name: &str| match pixels {
            Some(pixels) => self.frontend(pixels, frames, name),
            None => Ok(absent.clone()),
        };
        let (face, lip) = (stream(face, "face")?, stream(lip, "lip")?);
        let x = concatenate(&[absent, face, lip], -1)?.reshape(&[1, frames, 3 * WIDTH])?;
        let mut x = w.linear(&w.layer_norm(&x, "layer_norm", 1e-5)?, "post_extract_proj")?;
        for i in 0..LAYERS {
            let layer = format!("encoder.layers.{i}");
            x = self.half_mlp(&x, &layer, "input_layernorm1", "mlp1")?;
            x = self.attention(&x, &layer)?;
            x = self.convolution(&x, &layer)?;
            x = self.half_mlp(&x, &layer, "input_layernorm3", "mlp2")?;
            x = self.rms_norm(&x, &format!("{layer}.post_layernorm"))?;
        }
        Ok(x.to_vec_cast::<f32>()?)
    }

    fn rms_norm(&self, x: &Array, name: &str) -> Result<Array> {
        let weight = self.0.get(&format!("{name}.weight"))?;
        Ok(rms_norm(x, Some(weight), 1e-6)?)
    }

    fn conv2d(&self, x: &Array, name: &str, stride: i32, pad: i32, groups: i32) -> Result<Array> {
        let weight = self.0.get(&format!("{name}.weight"))?;
        let y = conv2d(x, weight, (stride, stride), (pad, pad), (1, 1), groups)?;
        Ok(y.add(self.0.get(&format!("{name}.bias"))?)?)
    }

    /// One stream: a 3D convolution over time, then ConvNeXt on every frame. `frames × WIDTH`.
    fn frontend(&self, pixels: &[f32], frames: i32, stream: &str) -> Result<Array> {
        let w = &self.0;
        let p = format!("feature_extractor_video_{stream}.resnet");
        let crop = CROP as i32;
        let x = Array::from_slice(pixels, &[1, frames, crop, crop, 1]).as_dtype(w.dtype)?;
        let kernel = w.get(&format!("{p}.frontend3D.0.weight"))?;
        let x = conv3d(&x, kernel, (1, 4, 4), (2, 0, 0), (1, 1, 1), 1)?;
        let mut x = w
            .layer_norm(&x, &format!("{p}.frontend3D.1"), 1e-6)?
            .reshape(&[frames, crop / 4, crop / 4, STAGES[0].0])?;
        for (stage, (channels, padding)) in STAGES.into_iter().enumerate() {
            if stage > 0 {
                let down = format!("{p}.trunk.downsample_layers.{stage}");
                x = w.layer_norm(&x, &format!("{down}.0"), 1e-6)?;
                // Only the 11×11 input of the third stage is padded, to 6×6 out.
                x = self.conv2d(&x, &format!("{down}.1"), 2, i32::from(stage == 2), 1)?;
            }
            for block in 0..2 {
                let b = format!("{p}.trunk.stages.{stage}.{block}");
                let y = self.conv2d(&x, &format!("{b}.dwconv"), 1, padding, channels)?;
                let y = w.layer_norm(&y, &format!("{b}.norm"), 1e-6)?;
                let y = gelu(w.linear(&y, &format!("{b}.pwconv1"))?)?;
                let y = w.linear(&y, &format!("{b}.pwconv2"))?;
                x = x.add(y.multiply(w.get(&format!("{b}.gamma"))?)?)?;
            }
        }
        let x = x.mean_axes(&[1, 2], false)?;
        let x = w.layer_norm(&x, &format!("{p}.trunk.norm"), 1e-6)?;
        w.linear(&x, &format!("feature_extractor_video_{stream}.proj"))
    }

    fn half_mlp(&self, x: &Array, layer: &str, norm: &str, mlp: &str) -> Result<Array> {
        let w = &self.0;
        let y = self.rms_norm(x, &format!("{layer}.{norm}"))?;
        let gate = silu(w.linear(&y, &format!("{layer}.{mlp}.gate_proj"))?)?;
        let y = gate.multiply(w.linear(&y, &format!("{layer}.{mlp}.up_proj"))?)?;
        let y = w.linear(&y, &format!("{layer}.{mlp}.down_proj"))?;
        Ok(x.add(y.multiply(Array::from_f32(0.5).as_dtype(w.dtype)?)?)?)
    }

    /// Grouped-query attention with rotary positions and no mask.
    fn attention(&self, x: &Array, layer: &str) -> Result<Array> {
        let w = &self.0;
        let frames = x.dim(1);
        let y = self.rms_norm(x, &format!("{layer}.input_layernorm2"))?;
        let heads = |name: &str, n: i32| -> Result<Array> {
            let h = w.linear(&y, &format!("{layer}.self_attn.{name}"))?;
            Ok(h.reshape(&[1, frames, n, HEAD])?
                .transpose_axes(&[0, 2, 1, 3])?)
        };
        let turn = |h: Array| rope(&h, HEAD, false, 1e6, 1.0, 0, None);
        let q = turn(heads("q_proj", HEADS)?)?;
        let k = turn(heads("k_proj", KEY_VALUE_HEADS)?)?;
        let v = heads("v_proj", KEY_VALUE_HEADS)?;
        let scale = 1.0 / (HEAD as f32).sqrt();
        let y = scaled_dot_product_attention(&q, &k, &v, scale, None, None)?
            .transpose_axes(&[0, 2, 1, 3])?
            .reshape(&[1, frames, WIDTH])?;
        Ok(x.add(w.linear(&y, &format!("{layer}.self_attn.o_proj"))?)?)
    }

    /// The numbers are the positions in the reference's `nn.Sequential`.
    fn convolution(&self, x: &Array, layer: &str) -> Result<Array> {
        let w = &self.0;
        let net = format!("{layer}.conv.net");
        let y = w.linear(&self.rms_norm(x, &format!("{net}.0"))?, &format!("{net}.1"))?;
        let halves = y.split_equal(2, -1)?;
        let y = halves[0].multiply(sigmoid(&halves[1])?)?;
        let y = conv1d(&y, w.get(&format!("{net}.4.conv.weight"))?, 1, 7, 1, WIDTH)?;
        let y = y.add(w.get(&format!("{net}.4.conv.bias"))?)?;
        let y = silu(self.rms_norm(&y, &format!("{net}.6"))?)?;
        Ok(x.add(w.linear(&y, &format!("{net}.8"))?)?)
    }
}
