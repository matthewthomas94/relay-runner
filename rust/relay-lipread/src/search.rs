//! The beam search, ported from Speechless `Engine/fast_beam.py` (MIT).

use crate::Result;

/// Tokens the decoder can produce: four special ones, then `dict.wrd.txt`.
pub const VOCAB: usize = 1000;
pub const BOS: u32 = 0;
pub const PAD: u32 = 1;
pub const EOS: u32 = 2;
pub const UNK: u32 = 3;

/// Scores the next token of every beam. The model's decoder is one; the tests use a table.
pub trait Scorer {
    /// Reads one token per beam and returns `beams × VOCAB` logits. `step` counts from 1, and
    /// `parents[i]` is the beam of the previous step that beam `i` continues.
    fn step(&mut self, tokens: &[u32], step: usize, parents: &[u32]) -> Result<Vec<f32>>;
}

/// The most tokens, the end token included, that `frames` frames at 25 fps may give.
pub fn step_limit(frames: usize) -> usize {
    110.min(frames / 3 + 8)
}

fn log_softmax(logits: &[f32]) -> impl Iterator<Item = f32> {
    let max = logits.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let sum: f32 = logits.iter().map(|x| (x - max).exp()).sum();
    let total = sum.ln();
    logits.iter().map(move |x| x - max - total)
}

/// The best token sequence, without its start and end tokens, or `None` once `cancelled` says
/// so. It is asked before every step.
pub fn beam_search(
    scorer: &mut dyn Scorer,
    frames: usize,
    beam: usize,
    cancelled: &dyn Fn() -> bool,
) -> Result<Option<Vec<u32>>> {
    if beam == 0 {
        return Err("the beam must be at least 1".into());
    }
    if frames == 0 {
        return Ok(Some(vec![]));
    }
    let limit = step_limit(frames);
    let (mut tokens, mut parents) = (vec![EOS], vec![0]);
    let mut scores = vec![0f32];
    let mut paths: Vec<Vec<u32>> = vec![vec![]];
    let mut finished: Vec<(f32, Vec<u32>)> = vec![];
    for step in 1..=limit {
        if cancelled() {
            return Ok(None);
        }
        let logits = scorer.step(&tokens, step, &parents)?;
        let mut candidates: Vec<(f32, usize, u32)> = vec![];
        for (parent, row) in logits.chunks_exact(VOCAB).enumerate() {
            for (token, logp) in (0..).zip(log_softmax(row)) {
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
        // Stable, so equal scores keep the order of their beams.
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
    // The last step allows only the end token, so something has always finished. The first of
    // equal scores wins, as with Python's max().
    let best = finished
        .into_iter()
        .reduce(|a, b| if b.0 > a.0 { b } else { a });
    Ok(Some(best.map_or_else(Vec::new, |(_, path)| path)))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A path so far and the probabilities of its next token; anything not listed is impossible.
    type Row = (&'static [u32], &'static [(u32, f32)]);

    struct Table {
        rows: &'static [Row],
        paths: Vec<Vec<u32>>,
        steps: Vec<usize>,
    }

    impl Table {
        fn new(rows: &'static [Row]) -> Self {
            Self {
                rows,
                paths: vec![],
                steps: vec![],
            }
        }
    }

    impl Scorer for Table {
        fn step(&mut self, tokens: &[u32], step: usize, parents: &[u32]) -> Result<Vec<f32>> {
            self.steps.push(step);
            self.paths = if step == 1 {
                assert_eq!((tokens, parents), (&[EOS][..], &[0][..]));
                vec![vec![]]
            } else {
                let extend = |(&token, &parent): (&u32, &u32)| {
                    let mut path = self.paths[parent as usize].clone();
                    path.push(token);
                    path
                };
                tokens.iter().zip(parents).map(extend).collect()
            };
            let mut logits = vec![];
            for path in &self.paths {
                let mut row = vec![-1e9; VOCAB];
                let listed = self.rows.iter().find(|(p, _)| p == path);
                for &(token, probability) in listed.map_or(&[(EOS, 1.0)][..], |(_, next)| next) {
                    row[token as usize] = probability.ln();
                }
                logits.extend(row);
            }
            Ok(logits)
        }
    }

    fn search(table: &mut Table, frames: usize, beam: usize) -> Vec<u32> {
        beam_search(table, frames, beam, &|| false)
            .unwrap()
            .unwrap()
    }

    /// 10 looks better at first, but 11 leads to the likelier sentence.
    const GARDEN_PATH: &[Row] = &[
        (&[], &[(10, 0.6), (11, 0.4)]),
        (&[10], &[(20, 0.35), (21, 0.33), (22, 0.32)]),
        (&[11], &[(30, 1.0)]),
    ];

    #[test]
    fn a_wider_beam_finds_what_a_greedy_search_misses() {
        assert_eq!(search(&mut Table::new(GARDEN_PATH), 30, 1), [10, 20]);
        assert_eq!(search(&mut Table::new(GARDEN_PATH), 30, 4), [11, 30]);
    }

    #[test]
    fn scores_are_normalised_by_length() {
        // Ending at once has probability 0.3, the long path 0.25, but it is spread over three
        // steps: ln(0.3)/1 is below ln(0.25)/3.
        const ROWS: &[Row] = &[
            (&[], &[(EOS, 0.3), (10, 0.7)]),
            (&[10], &[(11, 0.36), (12, 0.34), (13, 0.3)]),
        ];
        assert_eq!(search(&mut Table::new(ROWS), 30, 4), [10, 11]);
    }

    #[test]
    fn special_tokens_are_never_chosen() {
        const ROWS: &[Row] = &[(&[], &[(BOS, 0.4), (PAD, 0.3), (UNK, 0.2), (10, 0.1)])];
        assert_eq!(search(&mut Table::new(ROWS), 30, 2), [10]);
    }

    #[test]
    fn the_step_limit_follows_the_length() {
        for (frames, limit) in [(1, 8), (3, 9), (50, 24), (305, 109), (306, 110), (490, 110)] {
            assert_eq!(step_limit(frames), limit, "{frames} frames");
        }
    }

    #[test]
    fn a_path_that_never_ends_stops_at_the_limit() {
        struct Endless(usize);
        impl Scorer for Endless {
            fn step(&mut self, tokens: &[u32], _: usize, _: &[u32]) -> Result<Vec<f32>> {
                self.0 += 1;
                let mut row = vec![0.0; VOCAB];
                (row[10], row[EOS as usize]) = (50.0, -50.0);
                Ok(row.repeat(tokens.len()))
            }
        }
        let mut endless = Endless(0);
        let tokens = beam_search(&mut endless, 6, 1, &|| false).unwrap().unwrap();
        assert_eq!((endless.0, tokens), (10, vec![10; 9]));
    }

    #[test]
    fn a_cancelled_search_stops_before_the_next_step() {
        let calls = std::cell::Cell::new(0);
        let cancelled = || {
            calls.set(calls.get() + 1);
            calls.get() > 2
        };
        let mut table = Table::new(GARDEN_PATH);
        assert_eq!(beam_search(&mut table, 30, 4, &cancelled).unwrap(), None);
        assert_eq!(table.steps, [1, 2]);
    }

    #[test]
    fn no_frames_give_no_tokens_and_no_beam_is_an_error() {
        let mut table = Table::new(GARDEN_PATH);
        assert!(search(&mut table, 0, 4).is_empty());
        assert!(beam_search(&mut table, 30, 0, &|| false).is_err());
        assert!(table.steps.is_empty());
    }
}
