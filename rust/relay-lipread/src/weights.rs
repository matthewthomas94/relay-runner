//! A safetensors file on the GPU, and the layers the encoder and the decoder share.

use std::collections::HashMap;
use std::path::Path;

use mlx_rs::fast::layer_norm;
use mlx_rs::{Array, Dtype};

use crate::{Precision, Result};

pub struct Weights {
    tensors: HashMap<String, Array>,
    pub dtype: Dtype,
}

impl Weights {
    pub fn load(path: &Path, precision: Precision) -> Result<Self> {
        let dtype = match precision {
            Precision::Half => Dtype::Float16,
            Precision::Full => Dtype::Float32,
        };
        let mut tensors = Array::load_safetensors(path)
            .map_err(|error| format!("lip-reading model file {}: {error}", path.display()))?;
        for (name, tensor) in &mut tensors {
            let t = tensor.as_dtype(dtype)?;
            // PyTorch stores convolutions as O×I×spatial and linears as O×I. MLX wants
            // O×spatial×I, and multiplying by I×O saves a transpose per call.
            *tensor = match t.ndim() {
                5 => t.transpose_axes(&[0, 2, 3, 4, 1])?,
                4 => t.transpose_axes(&[0, 2, 3, 1])?,
                3 => t.transpose_axes(&[0, 2, 1])?,
                2 if name != "embed_tokens.weight" => t.transpose()?,
                _ => t,
            };
        }
        mlx_rs::transforms::eval(tensors.values())?;
        Ok(Self { tensors, dtype })
    }

    pub fn get(&self, name: &str) -> Result<&Array> {
        self.tensors
            .get(name)
            .ok_or_else(|| format!("the lip-reading model has no tensor {name}").into())
    }

    /// Adds `change` to a tensor, which keeps its type.
    pub fn add(&mut self, name: &str, change: &Array) -> Result<()> {
        let dtype = self.dtype;
        let tensor = self.get(name)?;
        if tensor.shape() != change.shape() {
            let (is, wanted) = (change.shape(), tensor.shape());
            return Err(format!("the change to {name} is {is:?}, not {wanted:?}").into());
        }
        // In FP32, so that only the sum is rounded.
        let sum = tensor
            .as_dtype(Dtype::Float32)?
            .add(change)?
            .as_dtype(dtype)?;
        mlx_rs::transforms::eval([&sum])?;
        self.tensors.insert(name.to_owned(), sum);
        Ok(())
    }

    pub fn linear(&self, x: &Array, name: &str) -> Result<Array> {
        let y = x.matmul(self.get(&format!("{name}.weight"))?)?;
        Ok(match self.tensors.get(&format!("{name}.bias")) {
            Some(bias) => y.add(bias)?,
            None => y,
        })
    }

    pub fn layer_norm(&self, x: &Array, name: &str, eps: f32) -> Result<Array> {
        let weight = self.get(&format!("{name}.weight"))?;
        let bias = self.get(&format!("{name}.bias"))?;
        Ok(layer_norm(x, weight, bias, eps)?)
    }
}
