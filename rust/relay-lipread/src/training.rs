//! Training a personal adapter on a speaker's own sentences.
//!
//! The augmentation, the loss, the schedule and the ten epochs are ported from
//! `silentdict/train.py` of Silent Dictation (Apache 2.0; see THIRD_PARTY_NOTICES.md). Changed
//! here: rewritten in Rust for MLX, only a low-rank adapter on the conformer layers is trained,
//! with its own learning rate and at least 50 steps, and the last epoch is kept instead of the one
//! that reads the test sentences best.

use std::f64::consts::PI;
use std::path::Path;
use std::rc::Rc;
use std::sync::Arc;

use mlx_rs::Array;
use mlx_rs::error::Exception;
use mlx_rs::nn::log_softmax;
use mlx_rs::optimizers::{AdamW, Optimizer};
use mlx_rs::transforms::{eval, value_and_grad_with_argnums};

use crate::adapter::Factors;
use crate::align::{CROP_SIDE, Crop};
use crate::decoder::Decoder;
use crate::encoder::Encoder;
use crate::search::EOS;
use crate::{CROP, Clip, Precision, Result, files};

/// How often every sentence is read, at least.
const EPOCHS: usize = 10;
/// With few sentences they are read more often: what counts is the number of steps.
const FEWEST_STEPS: usize = 50;
/// Sentences whose gradients are averaged for one step.
const BATCH: usize = 4;
const LEARNING_RATE: f64 = 3e-4;
/// The part of the steps in which the learning rate rises to its full value.
const WARM_UP: f64 = 0.1;
const LARGEST_GRADIENT: f32 = 5.0;
/// The part of the target that is spread over all tokens.
const SMOOTHING: f32 = 0.1;

/// A sentence to learn: its crops at 25 fps and its tokens.
pub struct Lesson {
    pub crops: Vec<Arc<Crop>>,
    pub tokens: Vec<u32>,
}

/// SplitMix64: the same numbers for the same seed on every Mac.
pub struct Random(pub u64);

impl Random {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    /// From 0 up to and without 1.
    fn fraction(&mut self) -> f64 {
        (self.next() >> 11) as f64 / (1u64 << 53) as f64
    }

    fn between(&mut self, low: f64, high: f64) -> f64 {
        low + self.fraction() * (high - low)
    }

    /// From 0 up to and without `end`.
    fn below(&mut self, end: usize) -> usize {
        (self.fraction() * end as f64) as usize
    }

    pub fn shuffle<T>(&mut self, items: &mut [T]) {
        for i in (1..items.len()).rev() {
            items.swap(i, self.below(i + 1));
        }
    }
}

/// The model's input for one lesson, a little different each time: its speed, where the crops
/// are cut, which side is left, the brightness, and a few frames blanked. Both streams get the
/// same changes.
fn vary(crops: &[Arc<Crop>], random: &mut Random) -> Clip {
    let speed = random.between(0.9, 1.1);
    let frames = ((crops.len() as f64 / speed).round() as usize).max(8);
    let taken = |i: usize| ((i as f64 * speed).round() as usize).min(crops.len() - 1);
    let (top, left) = {
        let mut offset = || random.below(CROP_SIDE - CROP + 1);
        (offset(), offset())
    };
    let flip = random.fraction() < 0.5;
    let gain = random.between(0.85, 1.15) as f32;
    let shift = random.between(-0.3, 0.3) as f32;
    let blanks: Vec<(usize, usize)> = (0..(frames / 25).max(1))
        .map(|_| {
            let length = random.below(11);
            let start = random.below(frames.saturating_sub(length).max(1));
            (start, (start + length).min(frames))
        })
        .collect();
    let stream = |pixels: fn(&Crop) -> &[u8]| {
        let mut values = Vec::with_capacity(frames * CROP * CROP);
        for i in 0..frames {
            let rows = pixels(&crops[taken(i)]).chunks_exact(CROP_SIDE);
            for row in rows.skip(top).take(CROP) {
                let row = &row[left..left + CROP];
                let value = |&x: &u8| (f32::from(x) / 255.0 - 0.421) / 0.165 * gain + shift;
                if flip {
                    values.extend(row.iter().rev().map(value));
                } else {
                    values.extend(row.iter().map(value));
                }
            }
        }
        let mean = values.iter().sum::<f32>() / values.len() as f32;
        for &(start, end) in &blanks {
            values[start * CROP * CROP..end * CROP * CROP].fill(mean);
        }
        Some(values)
    };
    Clip {
        lip: stream(|crop| &crop.lip),
        face: stream(|crop| &crop.face),
    }
}

/// The model in FP32, to train adapters with. It is not changed itself.
pub struct Trainer {
    encoder: Encoder,
    decoder: Decoder,
}

impl Trainer {
    pub fn load(model_dir: &Path) -> Result<Self> {
        Ok(Self {
            encoder: Encoder::load(&model_dir.join(files::ENCODER), Precision::Full)?,
            decoder: Decoder::load(&model_dir.join(files::DECODER), Precision::Full)?,
        })
    }

    /// An adapter that changes nothing yet.
    pub fn blank(&self, seed: u64) -> Result<Factors> {
        Factors::new(self.encoder.adapted()?, seed)
    }

    /// The part of the encoder that is not trained.
    pub fn fused(&self, clip: &Clip) -> Result<Array> {
        let (lip, face) = (clip.lip.as_deref(), clip.face.as_deref());
        let x = self.encoder.fused(lip, face, clip.frames()?)?;
        eval([&x])?;
        Ok(x)
    }

    /// How unlikely the model finds the tokens: the mean cross-entropy with a smoothed target.
    pub fn loss(&self, factors: &Factors, fused: &Array, tokens: &[u32]) -> Result<Array> {
        let features = self.encoder.conformer(fused, Some(factors))?;
        let read: Vec<u32> = [EOS].into_iter().chain(tokens.iter().copied()).collect();
        let next: Vec<u32> = tokens.iter().copied().chain([EOS]).collect();
        let scores = log_softmax(self.decoder.logits(&features, &read)?, -1)?;
        let next = Array::from_slice(&next, &[next.len() as i32, 1]);
        let right = scores.take_along_axis(&next, -1)?.mean(None)?;
        let any = scores.mean(None)?;
        let part = |x: Array, weight: f32| x.multiply(Array::from_f32(-weight));
        Ok(part(right, 1.0 - SMOOTHING)?.add(part(any, SMOOTHING)?)?)
    }

    /// The loss, and what it changes by with each of the adapter's arrays.
    pub fn gradients(
        &self,
        factors: &Factors,
        fused: &Array,
        tokens: &[u32],
    ) -> Result<(f32, Vec<Array>)> {
        let loss = |arrays: &[Array]| {
            let loss = self.loss(&factors.with(arrays), fused, tokens);
            loss.map(|loss| vec![loss])
                .map_err(|error| Exception::custom(error.to_string()))
        };
        let arrays = factors.arrays();
        let all: Vec<i32> = (0..arrays.len() as i32).collect();
        let (loss, gradients) = value_and_grad_with_argnums(loss, &all[..])(&arrays)?;
        eval(gradients.iter().chain(&loss))?;
        Ok((loss[0].item_exact::<f32>(), gradients))
    }

    /// Learns the lessons, from the standard model. `step` hears after every sentence which part
    /// is done, and says whether to stop; then there is no adapter.
    pub fn fit(
        &self,
        lessons: &[&Lesson],
        seed: u64,
        step: &mut dyn FnMut(f64) -> bool,
    ) -> Result<Option<Factors>> {
        if lessons.is_empty() {
            return Err("there is no sentence to train on".into());
        }
        let factors = self.blank(seed)?;
        let mut arrays = factors.arrays();
        let names: Vec<Rc<str>> = (0..arrays.len()).map(|i| i.to_string().into()).collect();
        let mut optimizer = AdamW::new(0.0);
        let mut random = Random(seed);
        let mut order: Vec<usize> = (0..lessons.len()).collect();
        let batches = lessons.len().div_ceil(BATCH);
        let epochs = EPOCHS.max(FEWEST_STEPS.div_ceil(batches));
        let steps = (epochs * batches) as f64;
        let warm = (WARM_UP * steps).floor().max(1.0);
        let (mut taken, mut done) = (0.0, 0);
        for _ in 0..epochs {
            random.shuffle(&mut order);
            for batch in order.chunks(BATCH) {
                // Of the batch's tokens, as if they were one text.
                let count = |i: &usize| lessons[*i].tokens.len() + 1;
                let all = batch.iter().map(count).sum::<usize>() as f32;
                let mut sum: Option<Vec<Array>> = None;
                for i in batch {
                    let lesson = lessons[*i];
                    let fused = self.fused(&vary(&lesson.crops, &mut random))?;
                    let current = factors.with(&arrays);
                    let (loss, gradients) = self.gradients(&current, &fused, &lesson.tokens)?;
                    if !loss.is_finite() {
                        return Err("training gave a loss that is not finite".into());
                    }
                    let part = Array::from_f32(count(i) as f32 / all);
                    let mut total = Vec::with_capacity(gradients.len());
                    for (at, gradient) in gradients.iter().enumerate() {
                        let gradient = gradient.multiply(&part)?;
                        total.push(match &sum {
                            Some(sum) => sum[at].add(gradient)?,
                            None => gradient,
                        });
                    }
                    eval(&total)?;
                    sum = Some(total);
                    done += 1;
                    if step(done as f64 / (epochs * lessons.len()) as f64) {
                        return Ok(None);
                    }
                }
                let gradients = sum.expect("a batch has a sentence");
                let warmth = ((taken + 1.0) / warm).min(1.0);
                let cosine = 0.5 * (1.0 + (PI * taken / steps).cos());
                optimizer.lr = Array::from_f32((LEARNING_RATE * warmth * cosine) as f32);
                let shrink = LARGEST_GRADIENT / (length(&gradients)? + 1e-6);
                let scale = Array::from_f32(shrink.min(1.0));
                for ((name, array), gradient) in names.iter().zip(&mut arrays).zip(&gradients) {
                    optimizer.update_single(name, &gradient.multiply(&scale)?, array)?;
                }
                let state = optimizer.state().values().flat_map(|(m, v)| [m, v]);
                eval(arrays.iter().chain(state))?;
                taken += 1.0;
            }
        }
        let factors = factors.with(&arrays);
        if !factors.is_finite()? {
            return Err("training gave factors that are not finite".into());
        }
        Ok(Some(factors))
    }
}

/// Of all gradients together, as one vector.
fn length(gradients: &[Array]) -> Result<f32> {
    let mut sum = Array::from_f32(0.0);
    for gradient in gradients {
        sum = sum.add(gradient.square()?.sum(None)?)?;
    }
    Ok(sum.sqrt()?.item_exact::<f32>())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::text;

    fn crops(frames: usize) -> Vec<Arc<Crop>> {
        let mut random = Random(7);
        let mut pixels = |_| {
            (0..CROP_SIDE * CROP_SIDE)
                .map(|_| random.below(256) as u8)
                .collect()
        };
        let crops = (0..frames).map(|i| Crop {
            lip: pixels(i),
            face: pixels(i),
        });
        crops.map(Arc::new).collect()
    }

    #[test]
    fn a_varied_lesson_keeps_its_streams_together() {
        // The same picture in both streams must stay the same picture.
        let same = crops(40).into_iter().map(|crop| {
            let face = crop.lip.clone();
            Arc::new(Crop {
                face,
                ..(*crop).clone()
            })
        });
        let same: Vec<_> = same.collect();
        let mut random = Random(1);
        let mut lengths = vec![];
        for _ in 0..20 {
            let clip = vary(&same, &mut random);
            assert_eq!(clip.lip, clip.face);
            lengths.push(clip.frames().unwrap());
        }
        // A tenth faster to a tenth slower.
        assert!(lengths.iter().all(|length| (36..=45).contains(length)));
        assert!(lengths.iter().any(|&length| length != lengths[0]));
        assert_eq!(
            vary(&same, &mut Random(3)).lip,
            vary(&same, &mut Random(3)).lip
        );
        // A take is never this short, but it must not break.
        assert_eq!(vary(&same[..1], &mut random).frames().unwrap(), 8);
    }

    #[test]
    fn a_shuffle_loses_nothing() {
        let mut items: Vec<usize> = (0..50).collect();
        Random(1).shuffle(&mut items);
        assert_ne!(items, (0..50).collect::<Vec<_>>());
        items.sort_unstable();
        assert_eq!(items, (0..50).collect::<Vec<_>>());
    }

    /// The gradients against finite differences, and a merged adapter against one that is being
    /// trained. Skipped without the model, as in CI.
    #[test]
    fn gradients_match_finite_differences() {
        let model_dir = files::default_model_dir();
        if files::check(&model_dir).is_err() {
            eprintln!("skipped: no lip-reading model in {}", model_dir.display());
            return;
        }
        let mut trainer = Trainer::load(&model_dir).unwrap();
        let tokens = text::tokens("open the file for me").unwrap();
        let fused = trainer.fused(&crate::clip(&crops(50))).unwrap();
        let loss = |factors: &Factors| {
            let loss = trainer.loss(factors, &fused, &tokens).unwrap();
            loss.item_exact::<f32>()
        };
        let blank = trainer.blank(1).unwrap();
        let standard = trainer.encoder.conformer(&fused, None).unwrap();
        let unchanged = trainer.encoder.conformer(&fused, Some(&blank)).unwrap();
        let values = |x: &Array| x.to_vec_cast::<f32>().unwrap();
        assert_eq!(values(&standard), values(&unchanged));

        // With its second factors at zero an adapter has no gradient for the first ones.
        let mut arrays = blank.arrays();
        for (seed, second) in arrays.iter_mut().skip(1).step_by(2).enumerate() {
            let key = mlx_rs::random::key(seed as u64).unwrap();
            let shape = second.shape().to_vec();
            *second = mlx_rs::random::normal::<f32>(&shape[..], None, 0.01, &key).unwrap();
        }
        let factors = blank.with(&arrays);
        let (_, gradients) = trainer.gradients(&factors, &fused, &tokens).unwrap();
        for (kind, name) in [(0, "first"), (1, "second")] {
            // Along the gradient itself the loss changes by the gradient's length.
            let chosen: Vec<Array> = gradients
                .iter()
                .enumerate()
                .map(|(i, gradient)| {
                    let part = if i % 2 == kind { 1.0 } else { 0.0 };
                    gradient.multiply(Array::from_f32(part)).unwrap()
                })
                .collect();
            let length = length(&chosen).unwrap();
            let step = 0.1;
            let moved = |by: f32| {
                let by = Array::from_f32(by / length);
                let arrays = arrays.iter().zip(&chosen);
                let arrays = arrays.map(|(x, d)| x.add(d.multiply(&by).unwrap()).unwrap());
                loss(&blank.with(&arrays.collect::<Vec<_>>()))
            };
            let found = (moved(step) - moved(-step)) / (2.0 * step);
            println!("{name} factors: gradient {length:.5}, finite difference {found:.5}");
            assert!((found / length - 1.0).abs() < 0.03, "{found}, not {length}");
        }

        let live = trainer.encoder.conformer(&fused, Some(&factors)).unwrap();
        trainer.encoder.merge(&factors).unwrap();
        let merged = trainer.encoder.conformer(&fused, None).unwrap();
        let pairs = values(&live).into_iter().zip(values(&merged));
        let worst = pairs.map(|(a, b)| (a - b).abs()).fold(0.0, f32::max);
        println!("a merged adapter differs by at most {worst}");
        assert!(worst < 0.001, "{worst}");
    }
}
