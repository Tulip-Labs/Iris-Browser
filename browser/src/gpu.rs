//! Pages on the GPU.
//!
//! CEF paints a tab into a BGRA buffer and says which rectangles changed;
//! [`paint`] writes only those rectangles from CEF's own buffer into the
//! tab's texture (one copy, straight to the GPU queue, no buffer kept on the
//! CPU side). The interface draws that texture as an iced shader primitive,
//! with rounded corners, pixel for pixel.

use crate::engine::{Cmd, Engine, TabShared};
use iced::Rectangle;
use iced::wgpu;
use iced::widget::shader::{self, Viewport};
use std::sync::{Arc, OnceLock};

struct Gpu {
    device: wgpu::Device,
    queue: wgpu::Queue,
    layout: wgpu::BindGroupLayout,
    sampler: wgpu::Sampler,
    format: wgpu::TextureFormat,
}

static GPU: OnceLock<Gpu> = OnceLock::new();

#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
struct Uniforms {
    /// the drawn rectangle, in physical pixels
    dest: [f32; 2],
    /// the texture, in physical pixels (it lags the rectangle while resizing)
    tex: [f32; 2],
    radius: f32,
    _pad: [f32; 3],
}

/// one texture CEF paints into, with what drawing it needs
pub struct Surface {
    texture: wgpu::Texture,
    uniforms: wgpu::Buffer,
    bind_group: wgpu::BindGroup,
    width: u32,
    height: u32,
}

/// a `<select>` list or similar, drawn over the page
#[derive(Default)]
pub struct Popup {
    pub surface: Option<Surface>,
    /// x, y, width, height in the view's logical pixels
    pub rect: Option<[i32; 4]>,
    viewport: Option<[f32; 4]>,
}

impl Gpu {
    fn surface(&self, width: u32, height: u32) -> Surface {
        let texture = self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("iris page"),
            size: wgpu::Extent3d { width, height, depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: self.format,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });
        let uniforms = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("iris page uniforms"),
            size: std::mem::size_of::<Uniforms>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
        let bind_group = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("iris page"),
            layout: &self.layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: wgpu::BindingResource::TextureView(&view) },
                wgpu::BindGroupEntry { binding: 1, resource: wgpu::BindingResource::Sampler(&self.sampler) },
                wgpu::BindGroupEntry { binding: 2, resource: uniforms.as_entire_binding() },
            ],
        });
        Surface { texture, uniforms, bind_group, width, height }
    }
}

/// writes what changed of a CEF frame into `slot`'s texture (made, or made
/// again at a new size, as needed). False until the GPU is up.
pub fn paint(slot: &mut Option<Surface>, width: u32, height: u32, pixels: &[u8], dirty: &[[u32; 4]]) -> bool {
    let Some(gpu) = GPU.get() else { return false };
    let resized = slot.as_ref().is_none_or(|s| s.width != width || s.height != height);
    if resized {
        *slot = Some(gpu.surface(width, height));
    }
    let Some(surface) = slot.as_ref() else { return false };
    let full = [[0, 0, width, height]];
    let rects = if resized || dirty.is_empty() { &full[..] } else { dirty };
    for &[x, y, w, h] in rects {
        let (x, y) = (x.min(width), y.min(height));
        let (w, h) = (w.min(width - x), h.min(height - y));
        if w == 0 || h == 0 {
            continue;
        }
        gpu.queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &surface.texture,
                mip_level: 0,
                origin: wgpu::Origin3d { x, y, z: 0 },
                aspect: wgpu::TextureAspect::All,
            },
            pixels,
            wgpu::TexelCopyBufferLayout { offset: u64::from(y * width + x) * 4, bytes_per_row: Some(width * 4), rows_per_image: None },
            wgpu::Extent3d { width: w, height: h, depth_or_array_layers: 1 },
        );
    }
    true
}

pub struct PagePipeline {
    pipeline: wgpu::RenderPipeline,
}

impl shader::Pipeline for PagePipeline {
    fn new(device: &wgpu::Device, queue: &wgpu::Queue, format: wgpu::TextureFormat) -> Self {
        let gpu = GPU.get_or_init(|| {
            let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                label: Some("iris page"),
                entries: &[
                    wgpu::BindGroupLayoutEntry {
                        binding: 0,
                        visibility: wgpu::ShaderStages::FRAGMENT,
                        ty: wgpu::BindingType::Texture {
                            multisampled: false,
                            view_dimension: wgpu::TextureViewDimension::D2,
                            sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        },
                        count: None,
                    },
                    wgpu::BindGroupLayoutEntry {
                        binding: 1,
                        visibility: wgpu::ShaderStages::FRAGMENT,
                        ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                        count: None,
                    },
                    wgpu::BindGroupLayoutEntry {
                        binding: 2,
                        visibility: wgpu::ShaderStages::VERTEX_FRAGMENT,
                        ty: wgpu::BindingType::Buffer {
                            ty: wgpu::BufferBindingType::Uniform,
                            has_dynamic_offset: false,
                            min_binding_size: None,
                        },
                        count: None,
                    },
                ],
            });
            let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
                label: Some("iris page"),
                mag_filter: wgpu::FilterMode::Nearest,
                min_filter: wgpu::FilterMode::Nearest,
                ..Default::default()
            });
            // the page's bytes are sRGB: sampled as such, the target encodes
            // them back unchanged
            let texture_format = if format.is_srgb() { wgpu::TextureFormat::Bgra8UnormSrgb } else { wgpu::TextureFormat::Bgra8Unorm };
            Gpu { device: device.clone(), queue: queue.clone(), layout, sampler, format: texture_format }
        });

        let module = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("iris page"),
            source: wgpu::ShaderSource::Wgsl(include_str!("page.wgsl").into()),
        });
        let layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("iris page"),
            bind_group_layouts: &[&gpu.layout],
            push_constant_ranges: &[],
        });
        let pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("iris page"),
            layout: Some(&layout),
            vertex: wgpu::VertexState { module: &module, entry_point: Some("vs"), buffers: &[], compilation_options: Default::default() },
            fragment: Some(wgpu::FragmentState {
                module: &module,
                entry_point: Some("fs"),
                targets: &[Some(wgpu::ColorTargetState {
                    format,
                    blend: Some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING),
                    write_mask: wgpu::ColorWrites::ALL,
                })],
                compilation_options: Default::default(),
            }),
            primitive: wgpu::PrimitiveState { topology: wgpu::PrimitiveTopology::TriangleStrip, ..Default::default() },
            depth_stencil: None,
            multisample: wgpu::MultisampleState::default(),
            multiview: None,
            cache: None,
        });
        // tabs that painted before there was a GPU to paint on
        Engine.send(Cmd::RepaintAll);
        PagePipeline { pipeline }
    }
}

/// a tab's page, as iced draws it
#[derive(Debug)]
pub struct PagePrimitive {
    pub shared: Arc<TabShared>,
    pub radius: f32,
}

fn write_uniforms(queue: &wgpu::Queue, s: &Surface, dest: [f32; 2], radius: f32) {
    let u = Uniforms { dest, tex: [s.width as f32, s.height as f32], radius, _pad: [0.0; 3] };
    queue.write_buffer(&s.uniforms, 0, bytemuck::bytes_of(&u));
}

impl shader::Primitive for PagePrimitive {
    type Pipeline = PagePipeline;

    fn prepare(&self, _pipeline: &mut PagePipeline, _device: &wgpu::Device, queue: &wgpu::Queue, bounds: &Rectangle, viewport: &Viewport) {
        let scale = viewport.scale_factor();
        if let Some(s) = self.shared.surface.lock().unwrap_or_else(|p| p.into_inner()).as_ref() {
            write_uniforms(queue, s, [bounds.width * scale, bounds.height * scale], self.radius * scale);
        }
        let mut popup = self.shared.popup.lock().unwrap_or_else(|p| p.into_inner());
        popup.viewport = match (popup.rect, popup.surface.as_ref()) {
            (Some([x, y, w, h]), Some(s)) => {
                // a viewport must stay inside the target
                let target = viewport.physical_size();
                let (tw, th) = (target.width as f32, target.height as f32);
                let px = ((bounds.x + x as f32) * scale).clamp(0.0, tw - 1.0);
                let py = ((bounds.y + y as f32) * scale).clamp(0.0, th - 1.0);
                let vp = [px, py, (w as f32 * scale).min(tw - px).max(1.0), (h as f32 * scale).min(th - py).max(1.0)];
                write_uniforms(queue, s, [vp[2], vp[3]], 6.0 * scale);
                Some(vp)
            }
            _ => None,
        };
    }

    fn draw(&self, pipeline: &PagePipeline, pass: &mut wgpu::RenderPass<'_>) -> bool {
        pass.set_pipeline(&pipeline.pipeline);
        if let Some(s) = self.shared.surface.lock().unwrap_or_else(|p| p.into_inner()).as_ref() {
            pass.set_bind_group(0, &s.bind_group, &[]);
            pass.draw(0..4, 0..1);
        }
        let popup = self.shared.popup.lock().unwrap_or_else(|p| p.into_inner());
        if let (Some([x, y, w, h]), Some(s)) = (popup.viewport, popup.surface.as_ref()) {
            pass.set_viewport(x, y, w, h, 0.0, 1.0);
            pass.set_bind_group(0, &s.bind_group, &[]);
            pass.draw(0..4, 0..1);
        }
        true
    }
}
