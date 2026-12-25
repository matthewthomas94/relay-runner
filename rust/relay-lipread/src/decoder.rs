//! FLARE's Transformer decoder, one token at a time with cached keys and values. Ported from
//! Speechless `Engine/flare/small_decoder.py` and `Engine/fast_beam.py` (MIT).

use std::path::Path;

use mlx_rs::Array;
use mlx_rs::fast::{ScaledDotProductAttentionMask as Mask, scaled_dot_product_attention};
use mlx_rs::nn::relu;
use mlx_rs::ops::{broadcast_to, concatenate};

use crate::search::{PAD, Scorer};
use crate::weights::Weights;
use crate::{Precision, Result, WIDTH};

const LAYERS: usize = 6;
const HEADS: i32 = 4;
const HEAD: i32 = WIDTH / HEADS;

/// Keys and values, each `beams × HEADS × length × HEAD`.
type KeysValues = (Array, Array);

pub struct Decoder(Weights);

impl Decoder {
    pub fn load(path: &Path, precision: Precision) -> Result<Self> {
        Ok(Self(Weights::load(path, precision)?))
    }

    /// Starts reading `frames × WIDTH` features. Every beam and every token sees the same
    /// ones, so their keys and values are computed once.
    pub fn read(&self, features: &[f32], frames: usize) -> Result<Reading<'_>> {
        let x = Array::from_slice(features, &[1, i32::try_from(frames)?, WIDTH])
            .as_dtype(self.0.dtype)?;
        let cross = self.cross(&x)?;
        mlx_rs::transforms::eval(cross.iter().flat_map(|(k, v)| [k, v]))?;
        Ok(Reading {
            decoder: self,
            cross,
            history: vec![],
        })
    }

    /// The keys and values of the features, `1 × frames × WIDTH`, for every layer.
    fn cross(&self, features: &Array) -> Result<Vec<KeysValues>> {
        (0..LAYERS)
            .map(|i| self.keys_values(features, &format!("layers.{i}.encoder_attn")))
            .collect()
    }

    /// The scores of the token after each of `tokens`, `tokens × VOCAB`, all at once as training
    /// needs them. `features` are `1 × frames × WIDTH`.
    pub fn logits(&self, features: &Array, tokens: &[u32]) -> Result<Array> {
        let count = i32::try_from(tokens.len())?;
        let mut x = self.embed(&Array::from_slice(tokens, &[1, count]), 1)?;
        for (i, cross) in self.cross(features)?.iter().enumerate() {
            (x, _) = self.layer(&x, i, cross, None)?;
        }
        Ok(self.scores(&x)?.squeeze_axes(&[0])?)
    }

    /// Tokens, `beams × length`, with their positions. The first is read at `step`.
    fn embed(&self, tokens: &Array, step: usize) -> Result<Array> {
        let length = tokens.dim(1);
        let places: Vec<f32> = (step..step + length as usize).flat_map(position).collect();
        let places = Array::from_slice(&places, &[1, length, WIDTH]).as_dtype(self.0.dtype)?;
        let embedding = self.0.get("embed_tokens.weight")?;
        Ok(embedding.take_axis(tokens, 0)?.add(&places)?)
    }

    /// One layer, and its keys and values for the tokens to come. With those of the tokens
    /// before, `x` is one token; without, it is all of them.
    fn layer(
        &self,
        x: &Array,
        i: usize,
        cross: &KeysValues,
        past: Option<KeysValues>,
    ) -> Result<(Array, KeysValues)> {
        let w = &self.0;
        let layer = format!("layers.{i}");
        let y = w.layer_norm(x, &format!("{layer}.self_attn_layer_norm"), 1e-5)?;
        let mut own = self.keys_values(&y, &format!("{layer}.self_attn"))?;
        if let Some((k, v)) = past {
            own = (concatenate(&[k, own.0], 2)?, concatenate(&[v, own.1], 2)?);
        }
        // A single token is the latest: every key comes before it or is its own.
        let causal = (x.dim(1) > 1).then_some(Mask::Causal);
        let x = x.add(self.attend(&y, &own, &format!("{layer}.self_attn"), causal)?)?;
        let y = w.layer_norm(&x, &format!("{layer}.encoder_attn_layer_norm"), 1e-5)?;
        let x = x.add(self.attend(&y, cross, &format!("{layer}.encoder_attn"), None)?)?;
        let y = w.layer_norm(&x, &format!("{layer}.final_layer_norm"), 1e-5)?;
        let y = relu(w.linear(&y, &format!("{layer}.fc1"))?)?;
        Ok((x.add(w.linear(&y, &format!("{layer}.fc2"))?)?, own))
    }

    /// The scores of the next token, `beams × length × VOCAB`.
    fn scores(&self, x: &Array) -> Result<Array> {
        let x = self.0.layer_norm(x, "layer_norm", 1e-5)?;
        Ok(x.matmul(self.0.get("embed_tokens.weight")?.transpose()?)?)
    }

    fn heads(&self, x: &Array, name: &str) -> Result<Array> {
        let h = self.0.linear(x, name)?;
        Ok(h.reshape(&[x.dim(0), x.dim(1), HEADS, HEAD])?
            .transpose_axes(&[0, 2, 1, 3])?)
    }

    fn keys_values(&self, x: &Array, name: &str) -> Result<KeysValues> {
        Ok((
            self.heads(x, &format!("{name}.k_proj"))?,
            self.heads(x, &format!("{name}.v_proj"))?,
        ))
    }

    fn attend(
        &self,
        x: &Array,
        (k, v): &KeysValues,
        name: &str,
        mask: Option<Mask>,
    ) -> Result<Array> {
        let q = self.heads(x, &format!("{name}.q_proj"))?;
        let (beams, length) = (x.dim(0), x.dim(1));
        let expand = |a: &Array| broadcast_to(a, &[beams, HEADS, a.dim(2), HEAD]);
        let scale = 1.0 / (HEAD as f32).sqrt();
        let y = scaled_dot_product_attention(&q, expand(k)?, expand(v)?, scale, mask, None)?
            .transpose_axes(&[0, 2, 1, 3])?
            .reshape(&[beams, length, WIDTH])?;
        self.0.linear(&y, &format!("{name}.out_proj"))
    }
}

/// One phrase being decoded.
pub struct Reading<'a> {
    decoder: &'a Decoder,
    cross: Vec<KeysValues>,
    /// Self-attention keys and values of the tokens so far, per layer; empty before the first.
    history: Vec<KeysValues>,
}

impl Scorer for Reading<'_> {
    fn step(&mut self, tokens: &[u32], step: usize, parents: &[u32]) -> Result<Vec<f32>> {
        let d = self.decoder;
        let beams = tokens.len() as i32;
        let mut x = d.embed(&Array::from_slice(tokens, &[beams, 1]), step)?;
        let parents = Array::from_slice(parents, &[beams]);
        let mut history = vec![];
        for (i, cross) in self.cross.iter().enumerate() {
            let past = match self.history.get(i) {
                Some((k, v)) => Some((k.take_axis(&parents, 0)?, v.take_axis(&parents, 0)?)),
                None => None,
            };
            let own;
            (x, own) = d.layer(&x, i, cross, past)?;
            history.push(own);
        }
        self.history = history;
        Ok(d.scores(&x)?.reshape(&[-1])?.to_vec_cast::<f32>()?)
    }
}

/// The sinusoidal position of the token read at `step` (from 1), as fairseq builds it: sines,
/// then cosines, counted from the padding token.
fn position(step: usize) -> Vec<f32> {
    let half = WIDTH as usize / 2;
    let scale = -(10000f64.ln() / (half - 1) as f64) as f32;
    let angle = |i: usize| (step + PAD as usize) as f32 * (i as f32 * scale).exp();
    let sines = (0..half).map(|i| angle(i).sin());
    sines.chain((0..half).map(|i| angle(i).cos())).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn positions_match_the_reference_formula() {
        let close = |a: f32, b: f64| assert!((f64::from(a) - b).abs() < 1e-6, "{a} is not {b}");
        for (step, p) in [(1, 2.0f64), (110, 111.0)] {
            let place = position(step);
            assert_eq!(place.len(), 768);
            // Frequencies run from 1 to 1/10000.
            close(place[0], p.sin());
            close(place[383], (p / 10000.0).sin());
            close(place[384], p.cos());
            close(place[767], (p / 10000.0).cos());
        }
        let middle = 2.0 * 10000f64.powf(-100.0 / 383.0);
        close(position(1)[100], middle.sin());
        close(position(1)[484], middle.cos());
    }
}
