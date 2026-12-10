//! T2: every OpenMCM2 shader, compiled by the driver.
//!
//! Creating a shader module only translates WGSL to SPIR-V; the driver's compiler (RADV's ACO on the
//! PS5) runs when a pipeline is made. So for every entry point of every shader this makes a pipeline:
//!   * compute: `layout: None` (wgpu derives the bind groups from the shader);
//!   * vertex: its inputs as vertex buffers (one per location, from naga's reflection), no fragment
//!     stage, a depth target so the pipeline has an output;
//!   * fragment: behind a vertex shader generated from the fragment's inputs (same locations, types
//!     and interpolation), colour targets matching its outputs, a depth target.
//! Each pipeline runs inside validation + internal error scopes; the result says which compiled, how
//! long the driver took, and the first error otherwise. The same code runs on the Mac (Metal) as a
//! test, so a failure on the console is the driver's, not this file's.
// SPDX-License-Identifier: GPL-3.0-or-later

use naga::{Binding, ScalarKind, ShaderStage, TypeInner};
use std::time::Instant;

/// One pipeline to make.
#[derive(Debug, Clone)]
pub enum Plan {
    Compute { entry: String },
    Vertex { entry: String, inputs: Vec<(u32, wgpu::VertexFormat)> },
    Fragment { entry: String, generated_vs: String, targets: Vec<Option<wgpu::TextureFormat>> },
}

impl Plan {
    pub fn describe(&self) -> String {
        match self {
            Plan::Compute { entry } => format!("compute {entry}"),
            Plan::Vertex { entry, inputs } => format!("vertex {entry} ({} inputs)", inputs.len()),
            Plan::Fragment { entry, targets, .. } => format!("fragment {entry} ({} targets)", targets.len()),
        }
    }
}

/// The result of one pipeline.
#[derive(Debug, Clone)]
pub struct Outcome {
    pub shader: String,
    pub plan: String,
    pub ok: bool,
    pub ms: f64,
    pub error: Option<String>,
}

fn vertex_format(inner: &TypeInner) -> Option<wgpu::VertexFormat> {
    use wgpu::VertexFormat as F;
    let (n, s) = match *inner {
        TypeInner::Scalar(s) => (1u32, s),
        TypeInner::Vector { size, scalar } => (size as u32, scalar),
        _ => return None,
    };
    Some(match (s.kind, s.width, n) {
        (ScalarKind::Float, 4, 1) => F::Float32,
        (ScalarKind::Float, 4, 2) => F::Float32x2,
        (ScalarKind::Float, 4, 3) => F::Float32x3,
        (ScalarKind::Float, 4, 4) => F::Float32x4,
        (ScalarKind::Float, 2, 2) => F::Float16x2,
        (ScalarKind::Float, 2, 4) => F::Float16x4,
        (ScalarKind::Uint, 4, 1) => F::Uint32,
        (ScalarKind::Uint, 4, 2) => F::Uint32x2,
        (ScalarKind::Uint, 4, 3) => F::Uint32x3,
        (ScalarKind::Uint, 4, 4) => F::Uint32x4,
        (ScalarKind::Sint, 4, 1) => F::Sint32,
        (ScalarKind::Sint, 4, 2) => F::Sint32x2,
        (ScalarKind::Sint, 4, 3) => F::Sint32x3,
        (ScalarKind::Sint, 4, 4) => F::Sint32x4,
        _ => return None,
    })
}

/// A colour target the output can be written to: same component type, no more components than the
/// shader writes.
fn target_format(inner: &TypeInner) -> Option<wgpu::TextureFormat> {
    use wgpu::TextureFormat as T;
    let (n, s) = match *inner {
        TypeInner::Scalar(s) => (1u32, s),
        TypeInner::Vector { size, scalar } => (size as u32, scalar),
        _ => return None,
    };
    Some(match (s.kind, n) {
        (ScalarKind::Float, 1) => T::R16Float,
        (ScalarKind::Float, 2 | 3) => T::Rg16Float,
        (ScalarKind::Float, _) => T::Rgba16Float,
        (ScalarKind::Uint, 1) => T::R32Uint,
        (ScalarKind::Uint, 2 | 3) => T::Rg32Uint,
        (ScalarKind::Uint, _) => T::Rgba32Uint,
        (ScalarKind::Sint, 1) => T::R32Sint,
        (ScalarKind::Sint, 2 | 3) => T::Rg32Sint,
        (ScalarKind::Sint, _) => T::Rgba32Sint,
        _ => return None,
    })
}

fn wgsl_type(inner: &TypeInner) -> Option<String> {
    let scalar = |s: naga::Scalar| match (s.kind, s.width) {
        (ScalarKind::Float, 4) => Some("f32"),
        (ScalarKind::Float, 2) => Some("f16"),
        (ScalarKind::Uint, 4) => Some("u32"),
        (ScalarKind::Sint, 4) => Some("i32"),
        _ => None,
    };
    match *inner {
        TypeInner::Scalar(s) => scalar(s).map(str::to_string),
        TypeInner::Vector { size, scalar: s } => scalar(s).map(|t| format!("vec{}<{t}>", size as u32)),
        _ => None,
    }
}

/// `(binding, type)` of an argument or result: itself, or each member of its struct.
fn flatten<'m>(module: &'m naga::Module, ty: naga::Handle<naga::Type>, binding: Option<&'m Binding>) -> Vec<(&'m Binding, &'m TypeInner)> {
    let inner = &module.types[ty].inner;
    match (binding, inner) {
        (Some(b), _) => vec![(b, inner)],
        (None, TypeInner::Struct { members, .. }) => members
            .iter()
            .filter_map(|m| m.binding.as_ref().map(|b| (b, &module.types[m.ty].inner)))
            .collect(),
        _ => Vec::new(),
    }
}

fn interpolate_attr(binding: &Binding) -> String {
    let Binding::Location { interpolation, sampling, .. } = binding else {
        return String::new();
    };
    let i = match interpolation {
        Some(naga::Interpolation::Perspective) => "perspective",
        Some(naga::Interpolation::Linear) => "linear",
        Some(naga::Interpolation::Flat) => "flat",
        _ => return String::new(),
    };
    let s = match sampling {
        Some(naga::Sampling::Center) => ", center",
        Some(naga::Sampling::Centroid) => ", centroid",
        Some(naga::Sampling::Sample) => ", sample",
        Some(naga::Sampling::First) => ", first",
        Some(naga::Sampling::Either) => ", either",
        _ => "",
    };
    format!("@interpolate({i}{s}) ")
}

/// The pipelines to make for one shader, from naga's reflection of it.
pub fn plans(source: &str) -> Result<Vec<Plan>, String> {
    let module = naga::front::wgsl::parse_str(source).map_err(|e| e.emit_to_string(source))?;
    let mut plans = Vec::new();
    for ep in &module.entry_points {
        let entry = ep.name.clone();
        match ep.stage {
            ShaderStage::Compute => plans.push(Plan::Compute { entry }),
            ShaderStage::Vertex => {
                let mut inputs = Vec::new();
                for arg in &ep.function.arguments {
                    for (b, inner) in flatten(&module, arg.ty, arg.binding.as_ref()) {
                        if let Binding::Location { location, .. } = b {
                            let f = vertex_format(inner).ok_or_else(|| format!("{entry}: vertex input @location({location}) of a type no vertex format has"))?;
                            inputs.push((*location, f));
                        }
                    }
                }
                inputs.sort_by_key(|i| i.0);
                plans.push(Plan::Vertex { entry, inputs });
            }
            ShaderStage::Fragment => {
                let mut fields = vec!["@builtin(position) position: vec4<f32>".to_string()];
                let mut needs_f16 = false;
                for arg in &ep.function.arguments {
                    for (b, inner) in flatten(&module, arg.ty, arg.binding.as_ref()) {
                        if let Binding::Location { location, .. } = b {
                            let t = wgsl_type(inner).ok_or_else(|| format!("{entry}: fragment input @location({location}) of an unexpected type"))?;
                            needs_f16 |= t.contains("f16");
                            fields.push(format!("@location({location}) {}v{location}: {t}", interpolate_attr(b)));
                        }
                    }
                }
                let mut targets: Vec<Option<wgpu::TextureFormat>> = Vec::new();
                if let Some(result) = &ep.function.result {
                    for (b, inner) in flatten(&module, result.ty, result.binding.as_ref()) {
                        if let Binding::Location { location, .. } = b {
                            let f = target_format(inner).ok_or_else(|| format!("{entry}: fragment output @location({location}) of an unexpected type"))?;
                            let at = *location as usize;
                            if targets.len() <= at {
                                targets.resize(at + 1, None);
                            }
                            targets[at] = Some(f);
                        }
                    }
                }
                let generated_vs = format!(
                    "{}struct Out {{\n    {},\n}}\n@vertex fn main(@builtin(vertex_index) i: u32) -> Out {{\n    var o: Out;\n    o.position = vec4<f32>(f32(i & 1u), f32(i >> 1u), 0.0, 1.0);\n    return o;\n}}\n",
                    if needs_f16 { "enable f16;\n" } else { "" },
                    fields.join(",\n    ")
                );
                plans.push(Plan::Fragment { entry, generated_vs, targets });
            }
            _ => {}
        }
    }
    Ok(plans)
}

/// Blocks on a future that resolves without a runtime (wgpu's error scopes on native backends).
fn block_on<F: std::future::Future>(f: F) -> F::Output {
    use std::task::{Context, Poll, RawWaker, RawWakerVTable, Waker};
    fn noop(_: *const ()) {}
    fn clone(_: *const ()) -> RawWaker {
        RawWaker::new(std::ptr::null(), &VTABLE)
    }
    static VTABLE: RawWakerVTable = RawWakerVTable::new(clone, noop, noop, noop);
    let waker = unsafe { Waker::from_raw(RawWaker::new(std::ptr::null(), &VTABLE)) };
    let mut cx = Context::from_waker(&waker);
    let mut f = std::pin::pin!(f);
    loop {
        if let Poll::Ready(v) = f.as_mut().poll(&mut cx) {
            return v;
        }
        std::thread::yield_now();
    }
}

/// Runs `make` inside validation, internal and out-of-memory error scopes; the first error, if any.
pub fn scoped(device: &wgpu::Device, make: impl FnOnce()) -> Option<String> {
    let oom = device.push_error_scope(wgpu::ErrorFilter::OutOfMemory);
    let internal = device.push_error_scope(wgpu::ErrorFilter::Internal);
    let validation = device.push_error_scope(wgpu::ErrorFilter::Validation);
    make();
    let errors = [validation.pop(), internal.pop(), oom.pop()].map(block_on);
    errors.into_iter().flatten().next().map(|e| e.to_string())
}

const DEPTH: wgpu::DepthStencilState = wgpu::DepthStencilState {
    format: wgpu::TextureFormat::Depth32Float,
    depth_write_enabled: Some(false),
    depth_compare: Some(wgpu::CompareFunction::Always),
    stencil: wgpu::StencilState {
        front: wgpu::StencilFaceState::IGNORE,
        back: wgpu::StencilFaceState::IGNORE,
        read_mask: 0,
        write_mask: 0,
    },
    bias: wgpu::DepthBiasState { constant: 0, slope_scale: 0.0, clamp: 0.0 },
};

/// Makes the pipeline `plan` describes; the error, if wgpu or the driver refused it.
pub fn build(device: &wgpu::Device, module: &wgpu::ShaderModule, plan: &Plan) -> Option<String> {
    scoped(device, || match plan {
        Plan::Compute { entry } => {
            let _ = device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                label: Some(entry),
                layout: None,
                module,
                entry_point: Some(entry),
                compilation_options: Default::default(),
                cache: None,
            });
        }
        Plan::Vertex { entry, inputs } => {
            let attrs: Vec<[wgpu::VertexAttribute; 1]> = inputs
                .iter()
                .map(|&(location, format)| [wgpu::VertexAttribute { format, offset: 0, shader_location: location }])
                .collect();
            let buffers: Vec<Option<wgpu::VertexBufferLayout>> = attrs
                .iter()
                .map(|a| {
                    Some(wgpu::VertexBufferLayout {
                        array_stride: a[0].format.size().max(4),
                        step_mode: wgpu::VertexStepMode::Vertex,
                        attributes: a,
                    })
                })
                .collect();
            let _ = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(entry),
                layout: None,
                vertex: wgpu::VertexState { module, entry_point: Some(entry), compilation_options: Default::default(), buffers: &buffers },
                primitive: Default::default(),
                depth_stencil: Some(DEPTH),
                multisample: Default::default(),
                fragment: None,
                multiview_mask: None,
                cache: None,
            });
        }
        Plan::Fragment { entry, generated_vs, targets } => {
            let vs = device.create_shader_module(wgpu::ShaderModuleDescriptor {
                label: Some("generated vertex"),
                source: wgpu::ShaderSource::Wgsl(generated_vs.as_str().into()),
            });
            let color: Vec<Option<wgpu::ColorTargetState>> = targets
                .iter()
                .map(|t| t.map(|format| wgpu::ColorTargetState { format, blend: None, write_mask: wgpu::ColorWrites::ALL }))
                .collect();
            let _ = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(entry),
                layout: None,
                vertex: wgpu::VertexState { module: &vs, entry_point: Some("main"), compilation_options: Default::default(), buffers: &[] },
                primitive: Default::default(),
                depth_stencil: Some(DEPTH),
                multisample: Default::default(),
                fragment: Some(wgpu::FragmentState { module, entry_point: Some(entry), compilation_options: Default::default(), targets: &color }),
                multiview_mask: None,
                cache: None,
            });
        }
    })
}

/// Compiles one shader and every pipeline of it. `before` is called with a description before each
/// step, so a driver crash leaves the step it died in as the last log line.
pub fn run_shader(device: &wgpu::Device, name: &str, source: &str, before: &mut dyn FnMut(&str)) -> Vec<Outcome> {
    let mut out = Vec::new();
    let fail = |plan: &str, e: String| Outcome { shader: name.into(), plan: plan.into(), ok: false, ms: 0.0, error: Some(e) };
    let plans = match plans(source) {
        Ok(p) => p,
        Err(e) => return vec![fail("reflect", e)],
    };
    before(&format!("{name}: module"));
    let t = Instant::now();
    let mut module = None;
    let err = scoped(device, || {
        module = Some(device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some(name),
            source: wgpu::ShaderSource::Wgsl(source.into()),
        }))
    });
    let module_ms = t.elapsed().as_secs_f64() * 1e3;
    if let Some(e) = err {
        return vec![fail("module", e)];
    }
    out.push(Outcome { shader: name.into(), plan: "module".into(), ok: true, ms: module_ms, error: None });
    let module = module.expect("module made");
    for plan in &plans {
        let d = plan.describe();
        before(&format!("{name}: {d}"));
        let t = Instant::now();
        let err = build(device, &module, plan);
        out.push(Outcome { shader: name.into(), plan: d, ok: err.is_none(), ms: t.elapsed().as_secs_f64() * 1e3, error: err });
    }
    out
}

#[cfg(all(test, not(target_vendor = "sie")))]
mod tests {
    use super::*;

    fn device() -> Option<(wgpu::Device, wgpu::Features)> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let adapter = block_on(instance.request_adapter(&wgpu::RequestAdapterOptions::default())).ok()?;
        let features = adapter.features() & wgpu::Features::TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES;
        let (device, _queue) = block_on(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("host"),
            required_features: features,
            required_limits: adapter.limits(),
            ..Default::default()
        }))
        .ok()?;
        Some((device, features))
    }

    #[test]
    fn every_shader_reflects() {
        for (name, _rt, source) in crate::corpus::CORPUS {
            let p = plans(source).unwrap_or_else(|e| panic!("{name}: {e}"));
            assert!(!p.is_empty(), "{name}: no entry points");
        }
    }

    /// The whole non-ray-traced corpus through the host's own driver (Metal on a Mac): every
    /// pipeline must be made, so the console's results measure its driver, not this harness.
    #[test]
    fn every_pipeline_builds_on_the_host() {
        let Some((device, _)) = device() else {
            eprintln!("no GPU adapter on this host: skipped");
            return;
        };
        let mut failed = Vec::new();
        let mut count = 0;
        for (name, rt, source) in crate::corpus::CORPUS {
            if *rt {
                continue;
            }
            for o in run_shader(&device, name, source, &mut |_| {}) {
                count += 1;
                if !o.ok {
                    failed.push(format!("{} / {}: {}", o.shader, o.plan, o.error.unwrap_or_default()));
                }
            }
        }
        assert!(failed.is_empty(), "{} of {count} failed:\n{}", failed.len(), failed.join("\n"));
        eprintln!("{count} modules + pipelines built on the host");
    }
}
