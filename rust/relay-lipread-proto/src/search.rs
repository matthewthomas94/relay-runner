//! What every runtime shares: the traits, the decoder's positions and the beam search, ported
//! from Speechless `Engine/fast_beam.py` (MIT).

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

pub const WIDTH: usize = 768;
pub const VOCAB: usize = 1000;
const BOS: u32 = 0;
const PAD: u32 = 1;
const EOS: u32 = 2;
const UNK: u32 = 3;

pub trait Encoder {
    /// Two `T×88×88` streams of normalised pixels to `T×768` features.
    fn encode(&mut self, lip: &[f32], face: &[f32], frames: usize) -> Result<Vec<f32>>;
}

pub trait Decoder {
    /// Computes the cross-attention keys and values and forgets any earlier tokens.
    fn start(&mut self, encoded: &[f32], frames: usize) -> Result<()>;
    /// One token per beam: `parents[i]` is the beam of the previous step that beam `i`
    /// continues. Returns `beams×VOCAB` logits.
    fn step(&mut self, tokens: &[u32], position: usize, parents: &[u32]) -> Result<Vec<f32>>;
}

/// The sinusoidal position of the token fed at `step` (from 1), as fairseq builds it.
#[cfg(any(feature = "mlx", feature = "candle"))]
pub fn position(step: usize) -> Vec<f32> {
    let half = WIDTH / 2;
    let scale = -(10000f64.ln() / (half - 1) as f64) as f32;
    let angle = |i: usize| (step + PAD as usize) as f32 * (i as f32 * scale).exp();
    let sin = (0..half).map(|i| angle(i).sin());
    sin.chain((0..half).map(|i| angle(i).cos())).collect()
}

pub fn log_softmax(logits: &[f32]) -> Vec<f32> {
    let max = logits.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let sum: f32 = logits.iter().map(|x| (x - max).exp()).sum();
    logits.iter().map(|x| x - max - sum.ln()).collect()
}

/// The best token sequence without its start and end tokens.
pub fn beam_search(
    decoder: &mut dyn Decoder,
    encoded: &[f32],
    frames: usize,
    beam: usize,
) -> Result<Vec<u32>> {
    decoder.start(encoded, frames)?;
    let limit = 110.min(frames / 3 + 8);
    let (mut tokens, mut parents) = (vec![EOS], vec![0]);
    let mut scores = vec![0f32];
    let mut paths: Vec<Vec<u32>> = vec![vec![]];
    let mut finished: Vec<(f32, Vec<u32>)> = vec![];
    for step in 1..=limit {
        let logits = decoder.step(&tokens, step, &parents)?;
        let mut candidates: Vec<(f32, usize, u32)> = vec![];
        for (parent, row) in logits.chunks_exact(VOCAB).enumerate() {
            for (token, logp) in log_softmax(row).into_iter().enumerate() {
                let token = token as u32;
                let allowed = if step == limit {
                    token == EOS
                } else {
                    ![BOS, PAD, UNK].contains(&token)
                };
                if allowed {
                    candidates.push((scores[parent] + logp, parent, token));
                }
            }
        }
        candidates.sort_by(|a, b| b.0.total_cmp(&a.0));
        candidates.truncate(2 * beam);
        (tokens, parents, scores) = (vec![], vec![], vec![]);
        for (score, parent, token) in candidates {
            if token == EOS {
                finished.push((score / step as f32, paths[parent].clone()));
            } else {
                parents.push(parent as u32);
                tokens.push(token);
                scores.push(score);
            }
            if parents.len() == beam {
                break;
            }
        }
        if finished.len() >= beam || parents.is_empty() {
            break;
        }
        paths = parents
            .iter()
            .zip(&tokens)
            .map(|(&parent, &token)| {
                let mut path = paths[parent as usize].clone();
                path.push(token);
                path
            })
            .collect();
    }
    // Python's max() keeps the first of equal scores.
    let best = finished
        .into_iter()
        .reduce(|a, b| if b.0 > a.0 { b } else { a });
    Ok(best.map_or_else(|| paths.swap_remove(0), |(_, path)| path))
}
