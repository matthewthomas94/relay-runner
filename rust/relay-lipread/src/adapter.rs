//! A personal adapter: what one speaker's sentences change in the encoder. Each layer it changes
//! gets a low-rank matrix added to its weights (LoRA, arXiv 2106.09685), kept as two narrow
//! factors.

use std::collections::BTreeMap;
use std::path::Path;

use mlx_rs::Array;
use mlx_rs::transforms::eval;

use crate::{Result, load_tensors};

/// Columns of the first factor and rows of the second.
const RANK: i32 = 8;

/// The factors of each layer, by its name: `inputs × RANK` and `RANK × outputs`.
#[derive(Clone, Default)]
pub struct Factors(BTreeMap<String, [Array; 2]>);

impl Factors {
    /// Factors that change nothing yet: the second of each pair is zero.
    pub fn new(layers: Vec<(String, [i32; 2])>, seed: u64) -> Result<Self> {
        let mut key = mlx_rs::random::key(seed)?;
        let mut factors = BTreeMap::new();
        for (name, [inputs, outputs]) in layers {
            let (next, own) = mlx_rs::random::split(&key, 2)?;
            key = next;
            let spread = 1.0 / (inputs as f32).sqrt();
            let shape = [inputs, RANK];
            let first = mlx_rs::random::uniform::<_, f32>(-spread, spread, &shape[..], &own)?;
            factors.insert(name, [first, Array::zeros::<f32>(&[RANK, outputs])?]);
        }
        Ok(Self(factors))
    }

    /// Reads what `save` wrote.
    pub fn load(path: &Path) -> Result<Self> {
        let mut tensors = load_tensors(path)?;
        let ending = ".first";
        let names: Vec<String> = tensors
            .keys()
            .filter_map(|name| Some(name.strip_suffix(ending)?.to_owned()))
            .collect();
        let mut factors = BTreeMap::new();
        for name in names {
            let mut take = |part: &str| tensors.remove(&format!("{name}.{part}"));
            let (Some(first), Some(second)) = (take("first"), take("second")) else {
                return Err(format!("the personal adapter lacks a part of {name}").into());
            };
            factors.insert(name, [first, second]);
        }
        if factors.is_empty() || !tensors.is_empty() {
            return Err("not a personal adapter".into());
        }
        Ok(Self(factors))
    }

    pub fn save(&self, path: &Path) -> Result<()> {
        let tensors = self.0.iter().flat_map(|(name, [first, second])| {
            [
                (format!("{name}.first"), first),
                (format!("{name}.second"), second),
            ]
        });
        Array::save_safetensors(tensors, None, path)
            .map_err(|error| format!("{}: {error}", path.display()).into())
    }

    /// Whether these are factors for exactly these layers.
    pub fn fit(&self, layers: &[(String, [i32; 2])]) -> bool {
        let fits = |(name, [inputs, outputs]): &(String, [i32; 2])| {
            self.0.get(name).is_some_and(|[first, second]| {
                matches!((first.shape(), second.shape()), ([a, b], [c, d])
                    if a == inputs && b == c && d == outputs)
            })
        };
        self.0.len() == layers.len() && layers.iter().all(fits)
    }

    /// Whether every factor is a number throughout.
    pub fn is_finite(&self) -> Result<bool> {
        // Anything that is not makes the sum so too.
        let mut sum = Array::from_f32(0.0);
        for factor in self.0.values().flatten() {
            sum = sum.add(factor.abs()?.sum(None)?)?;
        }
        eval([&sum])?;
        Ok(sum.item_exact::<f32>().is_finite())
    }

    /// Every factor, in a fixed order.
    pub fn arrays(&self) -> Vec<Array> {
        self.0.values().flatten().cloned().collect()
    }

    /// The same layers with other factors, in the order of `arrays`.
    pub fn with(&self, arrays: &[Array]) -> Self {
        let pairs = arrays.chunks_exact(2);
        let pairs = pairs.map(|pair| [pair[0].clone(), pair[1].clone()]);
        Self(self.0.keys().cloned().zip(pairs).collect())
    }

    /// `y`, the output of a layer for `x`, with this adapter's part added.
    pub fn apply(&self, x: &Array, name: &str, y: Array) -> Result<Array> {
        match self.0.get(name) {
            Some([first, second]) => Ok(y.add(x.matmul(first)?.matmul(second)?)?),
            None => Ok(y),
        }
    }

    /// What is added to the weights of each layer.
    pub fn changes(&self) -> Result<Vec<(&str, Array)>> {
        let changes = self.0.iter();
        changes
            .map(|(name, [first, second])| Ok((name.as_str(), first.matmul(second)?)))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn layers() -> Vec<(String, [i32; 2])> {
        vec![("a".to_owned(), [12, 16]), ("b".to_owned(), [16, 12])]
    }

    fn values(factors: &Factors) -> Vec<Vec<f32>> {
        let arrays = factors.arrays();
        let values = arrays.iter().map(|x| x.to_vec_cast::<f32>().unwrap());
        values.collect()
    }

    #[test]
    fn factors_come_back_from_their_file() {
        let name = format!("relay-lipread-adapter-{}.safetensors", std::process::id());
        let path = std::env::temp_dir().join(name);
        let factors = Factors::new(layers(), 1).unwrap();
        factors.save(&path).unwrap();
        let found = Factors::load(&path).unwrap();
        assert_eq!(values(&found), values(&factors));
        assert!(found.fit(&layers()));
        Array::save_safetensors([("a.first", &factors.arrays()[0])], None, &path).unwrap();
        let error = Factors::load(&path).err().unwrap().to_string();
        assert_eq!(error, "the personal adapter lacks a part of a");
        std::fs::write(&path, "no").unwrap();
        assert!(Factors::load(&path).is_err());
        std::fs::remove_file(&path).unwrap();
    }

    #[test]
    fn factors_for_other_layers_do_not_fit() {
        let factors = Factors::new(layers(), 1).unwrap();
        let mut others = layers();
        others[1].1 = [16, 13];
        assert!(!factors.fit(&others));
        assert!(!factors.fit(&layers()[..1]));
        let more = [layers(), vec![("c".to_owned(), [1, 1])]].concat();
        assert!(!factors.fit(&more));
    }

    #[test]
    fn a_factor_that_is_no_number_is_noticed() {
        let factors = Factors::new(layers(), 1).unwrap();
        assert!(factors.is_finite().unwrap());
        for value in [f32::NAN, f32::NEG_INFINITY] {
            let mut arrays = factors.arrays();
            arrays[1] = arrays[1].add(Array::from_f32(value)).unwrap();
            assert!(!factors.with(&arrays).is_finite().unwrap());
        }
    }
}
