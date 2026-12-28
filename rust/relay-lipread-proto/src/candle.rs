//! FLARE Large on candle (Metal or CPU). Layer maths follows Speechless `Engine/flare` (MIT,
//! with ConvNeXt MIT and Transformers Apache 2.0 parts).
//!
//! candle 0.11.1 has no 3D convolution, and runs a depthwise convolution as one convolution
//! per channel. Here the 3D convolution, whose spatial stride equals its kernel, is five
//! matrix products over patches; the depthwise one is a small Metal kernel of our own.

use std::collections::HashMap;
use std::path::Path;
use std::sync::OnceLock;

use candle_core::backend::BackendStorage;
use candle_core::{CpuStorage, CustomOp2, D, DType, Device, Layout, MetalStorage, Shape, Tensor};
use candle_metal_kernels::metal::{ComputeCommandEncoder, ComputePipeline};
use candle_nn::ops::{layer_norm, rms_norm, sdpa, sigmoid, silu, softmax_last_dim};
use candle_nn::rotary_emb::rope;

use crate::search::{Decoder, Encoder, Result, WIDTH, position};

const DEPTHWISE: &str = r#"
#include <metal_stdlib>
using namespace metal;
struct Shape { uint height, width, channels, kernel_h, kernel_w, pad_h, pad_w; };

// input N×H×W×C, weight C×KH×KW, output N×H×W×C (stride 1, same size).
template <typename T>
kernel void depthwise(device const T* input [[buffer(0)]], device const T* weight [[buffer(1)]],
                      device T* output [[buffer(2)]], constant Shape& s [[buffer(3)]],
                      uint3 at [[thread_position_in_grid]]) {
    const uint c = at.x, x = at.y, row = at.z;
    const uint y = row % s.height, first = row - y;
    float sum = 0;
    for (uint i = 0; i < s.kernel_h; i++) {
        const int from_y = int(y + i) - int(s.pad_h);
        if (from_y < 0 || from_y >= int(s.height)) continue;
        for (uint j = 0; j < s.kernel_w; j++) {
            const int from_x = int(x + j) - int(s.pad_w);
            if (from_x < 0 || from_x >= int(s.width)) continue;
            sum += float(input[((first + from_y) * s.width + from_x) * s.channels + c]) *
                   float(weight[(c * s.kernel_h + i) * s.kernel_w + j]);
        }
    }
    output[(row * s.width + x) * s.channels + c] = T(sum);
}
template [[host_name("depthwise_f16")]] kernel void depthwise<half>(device const half*, device const half*,
    device half*, constant Shape&, uint3);
template [[host_name("depthwise_f32")]] kernel void depthwise<float>(device const float*, device const float*,
    device float*, constant Shape&, uint3);
"#;

struct Depthwise;

#[repr(C)]
struct DepthwiseShape {
    height: u32,
    width: u32,
    channels: u32,
    kernel_h: u32,
    kernel_w: u32,
    pad_h: u32,
    pad_w: u32,
}

fn metal_error(e: impl std::error::Error + Send + Sync + 'static) -> candle_core::Error {
    candle_core::Error::wrap(e)
}

fn pipeline(
    device: &candle_core::MetalDevice,
    dtype: DType,
) -> candle_core::Result<ComputePipeline> {
    static PIPELINES: OnceLock<[ComputePipeline; 2]> = OnceLock::new();
    if PIPELINES.get().is_none() {
        let metal = device.metal_device();
        let library = metal
            .new_library_with_source(DEPTHWISE, None)
            .map_err(metal_error)?;
        let build = |name| -> candle_core::Result<ComputePipeline> {
            let function = library.get_function(name, None).map_err(metal_error)?;
            metal
                .new_compute_pipeline_state_with_function(&function)
                .map_err(metal_error)
        };
        let _ = PIPELINES.set([build("depthwise_f16")?, build("depthwise_f32")?]);
    }
    Ok(PIPELINES.get().unwrap()[usize::from(dtype == DType::F32)].clone())
}

fn depthwise_shape(
    input: &Layout,
    weight: &Layout,
) -> candle_core::Result<(usize, DepthwiseShape)> {
    let (n, height, width, channels) = input.shape().dims4()?;
    let (_, kernel_h, kernel_w) = weight.shape().dims3()?;
    let of = |x: usize| x as u32;
    Ok((
        n,
        DepthwiseShape {
            height: of(height),
            width: of(width),
            channels: of(channels),
            kernel_h: of(kernel_h),
            kernel_w: of(kernel_w),
            pad_h: of(kernel_h / 2),
            pad_w: of(kernel_w / 2),
        },
    ))
}

impl CustomOp2 for Depthwise {
    fn name(&self) -> &'static str {
        "depthwise"
    }

    fn cpu_fwd(
        &self,
        s1: &CpuStorage,
        l1: &Layout,
        s2: &CpuStorage,
        l2: &Layout,
    ) -> candle_core::Result<(CpuStorage, Shape)> {
        let (n, s) = depthwise_shape(l1, l2)?;
        let (input, weight) = (
            &s1.as_slice::<f32>()?[l1.start_offset()..],
            &s2.as_slice::<f32>()?[l2.start_offset()..],
        );
        let (h, w, c) = (s.height as usize, s.width as usize, s.channels as usize);
        let (kh, kw) = (s.kernel_h as usize, s.kernel_w as usize);
        let mut output = vec![0f32; n * h * w * c];
        for (at, out) in output.chunks_exact_mut(c).enumerate() {
            let (frame, y, x) = (at / (h * w), at / w % h, at % w);
            for i in 0..kh {
                for j in 0..kw {
                    let (from_y, from_x) =
                        ((y + i).wrapping_sub(kh / 2), (x + j).wrapping_sub(kw / 2));
                    if from_y < h && from_x < w {
                        let from = &input[((frame * h + from_y) * w + from_x) * c..][..c];
                        for (channel, (o, v)) in out.iter_mut().zip(from).enumerate() {
                            *o += v * weight[(channel * kh + i) * kw + j];
                        }
                    }
                }
            }
        }
        Ok((CpuStorage::F32(output), l1.shape().clone()))
    }

    fn metal_fwd(
        &self,
        s1: &MetalStorage,
        l1: &Layout,
        s2: &MetalStorage,
        l2: &Layout,
    ) -> candle_core::Result<(MetalStorage, Shape)> {
        if !(l1.is_contiguous() && l2.is_contiguous()) {
            candle_core::bail!("depthwise needs contiguous inputs");
        }
        let (n, shape) = depthwise_shape(l1, l2)?;
        let (device, dtype) = (s1.device(), s1.dtype());
        let elements = l1.shape().elem_count();
        let output = device
            .new_buffer_builder()
            .with_size_for(elements, dtype)
            .with_label("depthwise")
            .build()?;
        let pipeline = pipeline(device, dtype)?;
        let guard = device.command_encoder()?;
        let encoder: &ComputeCommandEncoder = guard.as_ref();
        encoder.set_compute_pipeline_state(&pipeline);
        encoder.set_input_buffer(
            0,
            Some(s1.buffer()),
            l1.start_offset() * dtype.size_in_bytes(),
        );
        encoder.set_input_buffer(
            1,
            Some(s2.buffer()),
            l2.start_offset() * dtype.size_in_bytes(),
        );
        encoder.set_output_buffer(2, Some(&output), 0);
        encoder.set_bytes(3, &shape);
        let size = |width, height, depth| objc2_metal::MTLSize {
            width,
            height,
            depth,
        };
        encoder.dispatch_threads(
            size(
                shape.channels as usize,
                shape.width as usize,
                n * shape.height as usize,
            ),
            size(32, (shape.width as usize).min(8), 1),
        );
        drop(guard);
        Ok((
            MetalStorage::new(output, device.clone(), elements, dtype),
            l1.shape().clone(),
        ))
    }
}

struct Weights {
    tensors: HashMap<String, Tensor>,
    device: Device,
    dtype: DType,
}

impl Weights {
    fn load(path: &Path, runtime: &str) -> Result<Self> {
        let device = if runtime == "candle-cpu" {
            Device::Cpu
        } else {
            Device::new_metal(0)?
        };
        let dtype = if runtime == "candle" {
            DType::F16
        } else {
            DType::F32
        };
        let mut tensors = candle_core::safetensors::load(path, &device)?;
        for (name, tensor) in &mut tensors {
            let mut t = tensor.to_dtype(dtype)?;
            if name.ends_with("dwconv.weight") {
                t = t.squeeze(1)?;
            } else if name.ends_with("net.4.conv.weight") {
                // 1×15, so the depthwise kernel can treat time as width.
                t = t.contiguous()?;
            } else if t.rank() == 2 && name != "embed_tokens.weight" {
                t = t.t()?.contiguous()?;
            }
            *tensor = t;
        }
        Ok(Self {
            tensors,
            device,
            dtype,
        })
    }

    fn get(&self, name: &str) -> &Tensor {
        self.tensors
            .get(name)
            .unwrap_or_else(|| panic!("missing weight {name}"))
    }

    fn tensor(&self, data: &[f32], shape: impl Into<Shape>) -> Result<Tensor> {
        Ok(Tensor::from_slice(data, shape.into(), &self.device)?.to_dtype(self.dtype)?)
    }

    fn linear(&self, x: &Tensor, name: &str) -> Result<Tensor> {
        let y = x.broadcast_matmul(self.get(&format!("{name}.weight")))?;
        Ok(match self.tensors.get(&format!("{name}.bias")) {
            Some(bias) => y.broadcast_add(bias)?,
            None => y,
        })
    }

    fn layer_norm(&self, x: &Tensor, name: &str, eps: f32) -> Result<Tensor> {
        let (w, b) = (
            self.get(&format!("{name}.weight")),
            self.get(&format!("{name}.bias")),
        );
        Ok(layer_norm(&x.contiguous()?, w, b, eps)?)
    }

    fn rms_norm(&self, x: &Tensor, name: &str) -> Result<Tensor> {
        Ok(rms_norm(
            &x.contiguous()?,
            self.get(&format!("{name}.weight")),
            1e-6,
        )?)
    }

    fn depthwise(&self, x: &Tensor, name: &str) -> Result<Tensor> {
        let y = x
            .contiguous()?
            .apply_op2_no_bwd(self.get(&format!("{name}.weight")), &Depthwise)?;
        Ok(y.broadcast_add(self.get(&format!("{name}.bias")))?)
    }
}

pub struct CandleEncoder(Weights);

impl CandleEncoder {
    pub fn load(model: &Path, runtime: &str) -> Result<Self> {
        Ok(Self(Weights::load(
            &model.join("encoder.safetensors"),
            runtime,
        )?))
    }

    /// One stream: 3D convolution over time, then ConvNeXt on every frame. `T×768`.
    fn frontend(&self, pixels: &[f32], frames: usize, stream: &str) -> Result<Tensor> {
        let w = &self.0;
        let p = format!("feature_extractor_video_{stream}.resnet");
        // 4×4 patches of every frame, with two empty frames on each side of the clip.
        let patches = w
            .tensor(pixels, (frames, 22, 4, 22, 4))?
            .permute((0, 1, 3, 2, 4))?
            .reshape((frames, 22 * 22, 16))?
            .pad_with_zeros(0, 2, 2)?;
        let kernel = w
            .get(&format!("{p}.frontend3D.0.weight"))
            .reshape((96, 5, 16))?;
        let mut x = None;
        for k in 0..5 {
            let kernel = kernel.narrow(1, k, 1)?.squeeze(1)?.t()?.contiguous()?;
            let y = patches
                .narrow(0, k, frames)?
                .contiguous()?
                .broadcast_matmul(&kernel)?;
            x = Some(match x {
                Some(x) => (x + y)?,
                None => y,
            });
        }
        let x = x.unwrap().reshape((frames, 22, 22, 96))?;
        let mut x = w.layer_norm(&x, &format!("{p}.frontend3D.1"), 1e-6)?;
        for stage in 0..4 {
            if stage > 0 {
                let down = format!("{p}.trunk.downsample_layers.{stage}");
                x = w.layer_norm(&x, &format!("{down}.0"), 1e-6)?;
                if stage == 2 {
                    x = x.pad_with_zeros(1, 1, 1)?.pad_with_zeros(2, 1, 1)?;
                }
                x = self.halve(&x, &format!("{down}.1"))?;
            }
            for block in 0..2 {
                let b = format!("{p}.trunk.stages.{stage}.{block}");
                let y = w.layer_norm(
                    &w.depthwise(&x, &format!("{b}.dwconv"))?,
                    &format!("{b}.norm"),
                    1e-6,
                )?;
                let y = w.linear(&y, &format!("{b}.pwconv1"))?.gelu_erf()?;
                let y = w.linear(&y, &format!("{b}.pwconv2"))?;
                x = (x + y.broadcast_mul(w.get(&format!("{b}.gamma")))?)?;
            }
        }
        let x = w.layer_norm(&x.mean((1, 2))?, &format!("{p}.trunk.norm"), 1e-6)?;
        w.linear(&x, &format!("feature_extractor_video_{stream}.proj"))
    }

    /// A 2×2 convolution with stride 2, as a matrix product over 2×2 patches. An odd last
    /// row or column is dropped, as the convolution drops it.
    fn halve(&self, x: &Tensor, name: &str) -> Result<Tensor> {
        let w = &self.0;
        let (n, h, wide, c) = x.dims4()?;
        let (h, wide) = (h / 2, wide / 2);
        let kernel = w.get(&format!("{name}.weight"));
        let out = kernel.dim(0)?;
        let kernel = kernel.permute((2, 3, 1, 0))?.reshape((4 * c, out))?;
        let x = x
            .narrow(1, 0, 2 * h)?
            .narrow(2, 0, 2 * wide)?
            .reshape(&[n, h, 2, wide, 2, c][..])?
            .permute([0, 1, 3, 2, 4, 5])?
            .reshape((n, h, wide, 4 * c))?;
        Ok(x.broadcast_matmul(&kernel)?
            .broadcast_add(w.get(&format!("{name}.bias")))?)
    }

    fn mlp(&self, x: &Tensor, layer: &str, norm: &str, mlp: &str) -> Result<Tensor> {
        let w = &self.0;
        let y = w.rms_norm(x, &format!("{layer}.{norm}"))?;
        let gate = silu(&w.linear(&y, &format!("{layer}.{mlp}.gate_proj"))?)?;
        let y = (gate * w.linear(&y, &format!("{layer}.{mlp}.up_proj"))?)?;
        Ok((x + (w.linear(&y, &format!("{layer}.{mlp}.down_proj"))? * 0.5)?)?)
    }

    fn attention(&self, x: &Tensor, layer: &str, cos: &Tensor, sin: &Tensor) -> Result<Tensor> {
        let w = &self.0;
        let frames = x.dim(1)?;
        let y = w.rms_norm(x, &format!("{layer}.input_layernorm2"))?;
        let heads = |name: &str, n: usize| -> Result<Tensor> {
            let h = w.linear(&y, &format!("{layer}.self_attn.{name}"))?;
            Ok(h.reshape((1, frames, n, 64))?
                .transpose(1, 2)?
                .contiguous()?)
        };
        let (q, k, v) = (
            rope(&heads("q_proj", 12)?, cos, sin)?,
            rope(&heads("k_proj", 2)?, cos, sin)?,
            heads("v_proj", 2)?,
        );
        let y = if w.device.is_metal() {
            sdpa(&q, &k, &v, None, false, 1.0 / 8.0, 1.0)?
        } else {
            let repeat = |t: Tensor| {
                t.unsqueeze(2)?
                    .broadcast_as((1, 2, 6, frames, 64))?
                    .reshape((1, 12, frames, 64))
            };
            attend(&q, &repeat(k)?, &repeat(v)?, 1.0 / 8.0)?
        };
        let y = y.transpose(1, 2)?.reshape((1, frames, WIDTH))?;
        Ok((x + w.linear(&y, &format!("{layer}.self_attn.o_proj"))?)?)
    }

    fn convolution(&self, x: &Tensor, layer: &str) -> Result<Tensor> {
        let w = &self.0;
        let y = w.linear(
            &w.rms_norm(x, &format!("{layer}.conv.net.0"))?,
            &format!("{layer}.conv.net.1"),
        )?;
        let y = (y.narrow(2, 0, WIDTH)? * sigmoid(&y.narrow(2, WIDTH, WIDTH)?)?)?;
        let y = w
            .depthwise(&y.unsqueeze(1)?, &format!("{layer}.conv.net.4.conv"))?
            .squeeze(1)?;
        let y = silu(&w.rms_norm(&y, &format!("{layer}.conv.net.6"))?)?;
        Ok((x + w.linear(&y, &format!("{layer}.conv.net.8"))?)?)
    }
}

fn attend(q: &Tensor, k: &Tensor, v: &Tensor, scale: f64) -> candle_core::Result<Tensor> {
    let weights = (q.matmul(&k.transpose(2, 3)?.contiguous()?)? * scale)?.to_dtype(DType::F32)?;
    softmax_last_dim(&weights)?.to_dtype(q.dtype())?.matmul(v)
}

impl Encoder for CandleEncoder {
    fn encode(&mut self, lip: &[f32], face: &[f32], frames: usize) -> Result<Vec<f32>> {
        let w = &self.0;
        let face = self.frontend(face, frames, "face")?;
        let lip = self.frontend(lip, frames, "lip")?;
        let audio = Tensor::zeros((frames, WIDTH), w.dtype, &w.device)?;
        let x = Tensor::cat(&[&audio, &face, &lip], 1)?.unsqueeze(0)?;
        let mut x = w.linear(&w.layer_norm(&x, "layer_norm", 1e-5)?, "post_extract_proj")?;

        let angle = |at: usize| (at / 32) as f32 / 1e6f32.powf((at % 32) as f32 / 32.0);
        let angles: Vec<f32> = (0..frames * 32).map(angle).collect();
        let cos = w.tensor(
            &angles.iter().map(|a| a.cos()).collect::<Vec<_>>(),
            (frames, 32),
        )?;
        let sin = w.tensor(
            &angles.iter().map(|a| a.sin()).collect::<Vec<_>>(),
            (frames, 32),
        )?;
        for i in 0..18 {
            let layer = format!("encoder.layers.{i}");
            x = self.mlp(&x, &layer, "input_layernorm1", "mlp1")?;
            x = self.attention(&x, &layer, &cos, &sin)?;
            x = self.convolution(&x, &layer)?;
            x = self.mlp(&x, &layer, "input_layernorm3", "mlp2")?;
            x = w.rms_norm(&x, &format!("{layer}.post_layernorm"))?;
        }
        Ok(x.to_dtype(DType::F32)?.flatten_all()?.to_vec1()?)
    }
}

pub struct CandleDecoder {
    weights: Weights,
    cross: Vec<(Tensor, Tensor)>,
    history: Vec<Option<(Tensor, Tensor)>>,
}

impl CandleDecoder {
    pub fn load(model: &Path, runtime: &str) -> Result<Self> {
        let weights = Weights::load(&model.join("decoder.safetensors"), runtime)?;
        Ok(Self {
            weights,
            cross: vec![],
            history: vec![],
        })
    }

    fn heads(&self, x: &Tensor, name: &str) -> Result<Tensor> {
        let (b, t, _) = x.dims3()?;
        let h = self.weights.linear(x, name)?;
        Ok(h.reshape((b, t, 4, 192))?.transpose(1, 2)?.contiguous()?)
    }

    /// candle's Metal attention kernel has no 192-wide head, so this one is spelled out.
    fn attend(&self, x: &Tensor, k: &Tensor, v: &Tensor, name: &str) -> Result<Tensor> {
        let q = self.heads(x, &format!("{name}.q_proj"))?;
        let beams = x.dim(0)?;
        let expand = |a: &Tensor| a.broadcast_as((beams, 4, a.dim(2)?, 192))?.contiguous();
        let y = attend(&q, &expand(k)?, &expand(v)?, 1.0 / 192f64.sqrt())?;
        self.weights.linear(
            &y.transpose(1, 2)?.reshape((beams, 1, WIDTH))?,
            &format!("{name}.out_proj"),
        )
    }
}

impl Decoder for CandleDecoder {
    fn start(&mut self, encoded: &[f32], frames: usize) -> Result<()> {
        let x = self.weights.tensor(encoded, (1, frames, WIDTH))?;
        self.cross = (0..6)
            .map(|i| {
                let name = format!("layers.{i}.encoder_attn");
                Ok((
                    self.heads(&x, &format!("{name}.k_proj"))?,
                    self.heads(&x, &format!("{name}.v_proj"))?,
                ))
            })
            .collect::<Result<_>>()?;
        self.history = vec![None; 6];
        Ok(())
    }

    fn step(&mut self, tokens: &[u32], step: usize, parents: &[u32]) -> Result<Vec<f32>> {
        let w = &self.weights;
        let beams = tokens.len();
        let embedding = w.get("embed_tokens.weight");
        let parents = Tensor::from_slice(parents, beams, &w.device)?;
        let tokens = Tensor::from_slice(tokens, beams, &w.device)?;
        let place = w.tensor(&position(step), WIDTH)?;
        let mut x = embedding
            .index_select(&tokens, 0)?
            .broadcast_add(&place)?
            .unsqueeze(1)?;
        let mut history = vec![];
        for (i, old) in self.history.iter().enumerate() {
            let layer = format!("layers.{i}");
            let y = w.layer_norm(&x, &format!("{layer}.self_attn_layer_norm"), 1e-5)?;
            let mut k = self.heads(&y, &format!("{layer}.self_attn.k_proj"))?;
            let mut v = self.heads(&y, &format!("{layer}.self_attn.v_proj"))?;
            if let Some((old_k, old_v)) = old {
                k = Tensor::cat(&[&old_k.index_select(&parents, 0)?, &k], 2)?;
                v = Tensor::cat(&[&old_v.index_select(&parents, 0)?, &v], 2)?;
            }
            x = (x + self.attend(&y, &k, &v, &format!("{layer}.self_attn"))?)?;
            history.push(Some((k, v)));
            let y = w.layer_norm(&x, &format!("{layer}.encoder_attn_layer_norm"), 1e-5)?;
            let (k, v) = &self.cross[i];
            x = (x + self.attend(&y, k, v, &format!("{layer}.encoder_attn"))?)?;
            let y = w.layer_norm(&x, &format!("{layer}.final_layer_norm"), 1e-5)?;
            let y = w.linear(&y, &format!("{layer}.fc1"))?.relu()?;
            x = (x + w.linear(&y, &format!("{layer}.fc2"))?)?;
        }
        self.history = history;
        let logits = w
            .layer_norm(&x, "layer_norm", 1e-5)?
            .broadcast_matmul(&embedding.t()?)?;
        Ok(logits
            .squeeze(D::Minus2)?
            .to_dtype(DType::F32)?
            .flatten_all()?
            .to_vec1()?)
    }
}
