//! One ONNX session. The listener only needs named float/int64 tensors in and out.

use ort::session::{Session, SessionInputValue};
use ort::tensor::TensorElementType;
use ort::value::Tensor as OrtTensor;
use std::collections::HashMap;
use std::path::Path;

#[derive(Clone, Debug)]
pub enum Data {
    F32(Vec<f32>),
    I64(Vec<i64>),
}

#[derive(Clone, Debug)]
pub struct Tensor {
    pub dims: Vec<i64>,
    pub data: Data,
}

impl Tensor {
    pub fn zeros(dims: &[i64], int64: bool) -> Tensor {
        let n: usize = dims.iter().map(|d| *d as usize).product();
        Tensor {
            dims: dims.to_vec(),
            data: if int64 { Data::I64(vec![0; n]) } else { Data::F32(vec![0.0; n]) },
        }
    }
    pub fn f32(&self) -> &[f32] {
        match &self.data {
            Data::F32(v) => v,
            Data::I64(_) => &[],
        }
    }
}

pub type Outputs = HashMap<String, Tensor>;

pub trait Backend {
    fn run(&mut self, feeds: &[(&str, &Tensor)]) -> Result<Outputs, String>;
}

pub struct OrtBackend {
    session: Session,
    outputs: Vec<(String, bool)>,
}

impl OrtBackend {
    pub fn load(path: &Path, threads: usize) -> Result<Self, String> {
        Self::open(path, threads, false)
    }

    /// For a model fed a different length every time: without the arena and the memory pattern, which keep the largest
    /// run's buffers for good.
    pub fn load_lean(path: &Path, threads: usize) -> Result<Self, String> {
        Self::open(path, threads, true)
    }

    fn open(path: &Path, threads: usize, lean: bool) -> Result<Self, String> {
        let e = |x: ort::Error| x.to_string();
        let mut builder = Session::builder().map_err(e)?;
        if lean {
            builder = builder
                .with_execution_providers([ort::execution_providers::CPUExecutionProvider::default().with_arena_allocator(false).build()])
                .map_err(e)?
                .with_memory_pattern(false)
                .map_err(e)?;
        }
        let session = builder
            .with_intra_threads(threads)
            .map_err(e)?
            .commit_from_file(path)
            .map_err(e)?;
        let outputs = session
            .outputs
            .iter()
            .map(|o| (o.name.clone(), o.output_type.tensor_type() == Some(TensorElementType::Int64)))
            .collect();
        Ok(OrtBackend { session, outputs })
    }
}

impl Backend for OrtBackend {
    fn run(&mut self, feeds: &[(&str, &Tensor)]) -> Result<Outputs, String> {
        let e = |x: ort::Error| x.to_string();
        let mut inputs: Vec<(String, SessionInputValue<'static>)> = Vec::with_capacity(feeds.len());
        for (name, t) in feeds {
            let v: SessionInputValue<'static> = match &t.data {
                Data::F32(d) => OrtTensor::from_array((t.dims.clone(), d.clone())).map_err(e)?.into(),
                Data::I64(d) => OrtTensor::from_array((t.dims.clone(), d.clone())).map_err(e)?.into(),
            };
            inputs.push((name.to_string(), v));
        }
        let out = self.session.run(inputs).map_err(e)?;
        let mut res = Outputs::new();
        for (name, int64) in &self.outputs {
            let Some(v) = out.get(name.as_str()) else { continue };
            let t = if *int64 {
                let (shape, d) = v.try_extract_tensor::<i64>().map_err(e)?;
                Tensor { dims: shape.iter().copied().collect(), data: Data::I64(d.to_vec()) }
            } else {
                let (shape, d) = v.try_extract_tensor::<f32>().map_err(e)?;
                Tensor { dims: shape.iter().copied().collect(), data: Data::F32(d.to_vec()) }
            };
            res.insert(name.clone(), t);
        }
        Ok(res)
    }
}
