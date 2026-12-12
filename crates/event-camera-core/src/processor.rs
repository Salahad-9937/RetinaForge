use image::{Rgba, RgbaImage};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EventPolarity {
    On,
    Off,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub struct Event {
    /// Estimated crossing time interpolated between two captured frame timestamps.
    pub timestamp_ns: u64,
    pub x: u32,
    pub y: u32,
    pub polarity: EventPolarity,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EventBatch {
    /// Timestamp of the input frame that completed this batch.
    pub timestamp_ns: u64,
    pub width: u32,
    pub height: u32,
    /// True because frame-based interpolation estimates, rather than measures, event times.
    pub timestamps_estimated: bool,
    /// Events suppressed by per-pixel or per-batch safety limits for this frame interval.
    pub suppressed_events: u64,
    pub events: Vec<Event>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct ProcessingConfig {
    /// Log-intensity change required to emit an event.
    pub contrast_threshold: f32,
    /// Multiplicative input sensitivity, analogous to changing sensor gain.
    pub sensitivity: f32,
    /// Exposure multiplier applied before logarithmic encoding.
    pub exposure: f32,
    /// Gamma applied to normalized luminance.
    pub gamma: f32,
    /// Attention centre in normalized image coordinates.
    pub attention_x: f32,
    pub attention_y: f32,
    /// Gaussian attention sigma in normalized image coordinates.
    pub attention_radius: f32,
    /// Sensitivity multiplier inside the attention region.
    pub attention_gain: f32,
    /// Blend strength for the attention mask visualization.
    pub attention_visualization: f32,
    /// Maximum events emitted by one pixel during one input-frame interval.
    pub max_events_per_pixel: u32,
    /// Maximum events emitted in one batch. Further crossings are reported as suppressed.
    pub max_events_per_frame: u32,
}

impl Default for ProcessingConfig {
    fn default() -> Self {
        Self {
            contrast_threshold: 0.15,
            sensitivity: 1.0,
            exposure: 1.0,
            gamma: 1.0,
            attention_x: 0.5,
            attention_y: 0.5,
            attention_radius: 0.75,
            attention_gain: 1.0,
            attention_visualization: 0.25,
            max_events_per_pixel: 8,
            max_events_per_frame: 250_000,
        }
    }
}

impl ProcessingConfig {
    pub fn clamp(&mut self) {
        self.contrast_threshold = self.contrast_threshold.clamp(0.005, 2.0);
        self.sensitivity = self.sensitivity.clamp(0.05, 8.0);
        self.exposure = self.exposure.clamp(0.05, 8.0);
        self.gamma = self.gamma.clamp(0.1, 4.0);
        self.attention_x = self.attention_x.clamp(0.0, 1.0);
        self.attention_y = self.attention_y.clamp(0.0, 1.0);
        self.attention_radius = self.attention_radius.clamp(0.02, 1.5);
        self.attention_gain = self.attention_gain.clamp(0.05, 8.0);
        self.attention_visualization = self.attention_visualization.clamp(0.0, 1.0);
        self.max_events_per_pixel = self.max_events_per_pixel.clamp(1, 32);
        self.max_events_per_frame = self.max_events_per_frame.clamp(10_000, 2_000_000);
    }
}

#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize)]
pub struct ProcessingStats {
    pub on_events: u64,
    pub off_events: u64,
    /// Crossings suppressed by per-pixel or per-batch safety limits in this frame interval.
    pub suppressed_events: u64,
    pub event_density: f32,
    pub frame_width: u32,
    pub frame_height: u32,
    pub processing_time_us: u64,
    pub frame_interval_us: u64,
}

pub struct FrameResult {
    pub source: RgbaImage,
    pub events_image: RgbaImage,
    pub overlay: RgbaImage,
    pub batch: EventBatch,
    pub stats: ProcessingStats,
}

pub struct Processor {
    config: ProcessingConfig,
    /// Last contrast threshold crossing reference, not simply the previous frame value.
    reference: Option<Vec<f32>>,
    current: Vec<f32>,
    dimensions: (u32, u32),
    previous_timestamp_ns: Option<u64>,
    photometric_lut: [f32; 256],
    spatial_gain: Vec<f32>,
    attention_mask: Vec<f32>,
    cached_dimensions: (u32, u32),
}

impl Processor {
    pub fn new(mut config: ProcessingConfig) -> Self {
        config.clamp();
        Self {
            config,
            reference: None,
            current: Vec::new(),
            dimensions: (0, 0),
            previous_timestamp_ns: None,
            photometric_lut: [0.0; 256],
            spatial_gain: Vec::new(),
            attention_mask: Vec::new(),
            cached_dimensions: (0, 0),
        }
    }

    pub fn config(&self) -> &ProcessingConfig { &self.config }

    pub fn set_config(&mut self, mut config: ProcessingConfig) {
        config.clamp();
        self.config = config;
        // A changed photometric/attention transform invalidates the previous baseline.
        self.reset();
    }

    pub fn reset(&mut self) {
        self.reference = None;
        self.current.clear();
        self.dimensions = (0, 0);
        self.previous_timestamp_ns = None;
        self.cached_dimensions = (0, 0);
        self.spatial_gain.clear();
        self.attention_mask.clear();
    }

    fn rebuild_lookup_tables(&mut self, width: u32, height: u32) {
        for (value, output) in self.photometric_lut.iter_mut().enumerate() {
            let luminance = value as f32 / 255.0;
            let exposed = (luminance * self.config.exposure).clamp(0.0, 1.0);
            *output = ((exposed.powf(self.config.gamma) * 255.0 + 1.0).ln())
                * self.config.sensitivity;
        }

        let pixel_count = (width as usize).saturating_mul(height as usize);
        self.spatial_gain.clear();
        self.attention_mask.clear();
        self.spatial_gain.reserve(pixel_count);
        self.attention_mask.reserve(pixel_count);
        for y in 0..height {
            let ny = if height > 1 { y as f32 / (height - 1) as f32 } else { 0.5 };
            let dy = (ny - self.config.attention_y) / self.config.attention_radius;
            for x in 0..width {
                let nx = if width > 1 { x as f32 / (width - 1) as f32 } else { 0.5 };
                let dx = (nx - self.config.attention_x) / self.config.attention_radius;
                let mask = (-0.5 * (dx * dx + dy * dy)).exp();
                self.attention_mask.push(mask);
                self.spatial_gain.push(1.0 + (self.config.attention_gain - 1.0) * mask);
            }
        }
        self.cached_dimensions = (width, height);
    }

    pub fn process(&mut self, source: RgbaImage, timestamp_ns: u64) -> FrameResult {
        let started = std::time::Instant::now();
        let previous_frame_timestamp_ns = self.previous_timestamp_ns;
        let frame_interval_ns = previous_frame_timestamp_ns
            .map(|previous| timestamp_ns.saturating_sub(previous))
            .unwrap_or(0);
        let frame_interval_us = frame_interval_ns / 1_000;
        self.previous_timestamp_ns = Some(timestamp_ns);

        let (width, height) = source.dimensions();
        let pixel_count = (width as usize).saturating_mul(height as usize);
        if self.cached_dimensions != (width, height) || self.spatial_gain.len() != pixel_count {
            self.rebuild_lookup_tables(width, height);
        }

        self.current.clear();
        self.current.reserve(pixel_count);
        let mut events_image = RgbaImage::from_pixel(width, height, Rgba([0, 0, 0, 255]));
        let mut overlay = source.clone();
        let source_raw = source.as_raw();
        let overlay_raw = overlay.as_mut();
        let events_raw = events_image.as_mut();

        if self.config.attention_visualization > 0.0 {
            let alpha = self.config.attention_visualization * 0.28;
            for index in 0..pixel_count {
                let mask = self.attention_mask[index];
                if mask > 0.002 {
                    blend_into(overlay_raw, index * 4, [40, 100, 255], alpha * mask);
                }
            }
        }

        for index in 0..pixel_count {
            let offset = index * 4;
            let r = source_raw[offset] as f32;
            let g = source_raw[offset + 1] as f32;
            let b = source_raw[offset + 2] as f32;
            let luminance = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0;
            let lut_index = (luminance * 255.0).round() as usize;
            self.current.push(self.photometric_lut[lut_index] * self.spatial_gain[index]);
        }

        let mut events = Vec::new();
        let mut on_count = 0_u64;
        let mut off_count = 0_u64;
        let mut suppressed_events = 0_u64;

        if self.reference.is_none() || self.dimensions != (width, height) {
            self.reference = Some(self.current.clone());
            self.dimensions = (width, height);
        } else if let Some(reference) = self.reference.as_mut() {
            let threshold = self.config.contrast_threshold;
            let interval_start = previous_frame_timestamp_ns
                .filter(|previous| *previous <= timestamp_ns)
                .unwrap_or(timestamp_ns);

            for (index, current_value) in self.current.iter().copied().enumerate() {
                let baseline = reference[index];
                let delta = current_value - baseline;
                if delta.abs() < threshold { continue; }

                let polarity = if delta > 0.0 { EventPolarity::On } else { EventPolarity::Off };
                let crossings = (delta.abs() / threshold).floor() as usize;
                let remaining_batch_capacity = (self.config.max_events_per_frame as usize).saturating_sub(events.len());
                let emitted = crossings
                    .min(self.config.max_events_per_pixel as usize)
                    .min(remaining_batch_capacity);
                let x = (index % width as usize) as u32;
                let y = (index / width as usize) as u32;
                let color = match polarity {
                    EventPolarity::On => [0, 255, 80],
                    EventPolarity::Off => [255, 48, 48],
                };
                let offset = index * 4;
                events_raw[offset..offset + 4].copy_from_slice(&[color[0], color[1], color[2], 255]);
                blend_into(overlay_raw, offset, color, 0.8);

                for crossing_index in 0..emitted {
                    let signed_crossing = (crossing_index + 1) as f32 * threshold * if delta > 0.0 { 1.0 } else { -1.0 };
                    let crossing_value = baseline + signed_crossing;
                    let fraction = ((crossing_value - baseline) / delta).clamp(0.0, 1.0);
                    let event_timestamp_ns = interval_start.saturating_add(
                        (frame_interval_ns as f64 * fraction as f64).round() as u64,
                    );
                    events.push(Event { timestamp_ns: event_timestamp_ns, x, y, polarity });
                    match polarity {
                        EventPolarity::On => on_count += 1,
                        EventPolarity::Off => off_count += 1,
                    }
                }

                if crossings > emitted {
                    suppressed_events += (crossings - emitted) as u64;
                    // Bound pathological event bursts. Move the reference to the current value
                    // so a huge residual cannot produce an unbounded catch-up burst next frame.
                    reference[index] = current_value;
                } else {
                    // Preserve sub-threshold residual contrast for the next input frame.
                    let signed_emitted = emitted as f32 * threshold * if delta > 0.0 { 1.0 } else { -1.0 };
                    reference[index] = baseline + signed_emitted;
                }
            }
        }

        // A batch is a temporal stream. Unstable sorting is sufficient because events with
        // identical estimated timestamps have no meaningful intra-timestamp ordering.
        events.sort_unstable_by_key(|event| event.timestamp_ns);

        let total = on_count + off_count;
        let stats = ProcessingStats {
            on_events: on_count,
            off_events: off_count,
            suppressed_events,
            event_density: if pixel_count == 0 { 0.0 } else { total as f32 / pixel_count as f32 },
            frame_width: width,
            frame_height: height,
            processing_time_us: started.elapsed().as_micros() as u64,
            frame_interval_us,
        };

        FrameResult {
            source,
            events_image,
            overlay,
            batch: EventBatch {
                timestamp_ns,
                width,
                height,
                timestamps_estimated: true,
                suppressed_events,
                events,
            },
            stats,
        }
    }
}

fn blend_into(target: &mut [u8], offset: usize, color: [u8; 3], alpha: f32) {
    let inverse = 1.0 - alpha;
    target[offset] = (target[offset] as f32 * inverse + color[0] as f32 * alpha) as u8;
    target[offset + 1] = (target[offset + 1] as f32 * inverse + color[1] as f32 * alpha) as u8;
    target[offset + 2] = (target[offset + 2] as f32 * inverse + color[2] as f32 * alpha) as u8;
    target[offset + 3] = 255;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_frame_initializes_without_events() {
        let mut processor = Processor::new(ProcessingConfig::default());
        let frame = RgbaImage::from_pixel(4, 4, Rgba([80, 80, 80, 255]));
        let result = processor.process(frame, 1);
        assert!(result.batch.events.is_empty());
        assert!(result.batch.timestamps_estimated);
        assert_eq!(result.stats.event_density, 0.0);
    }

    #[test]
    fn large_brightness_step_emits_multiple_on_events() {
        let mut config = ProcessingConfig::default();
        config.attention_visualization = 0.0;
        let mut processor = Processor::new(config);
        processor.process(RgbaImage::from_pixel(1, 1, Rgba([20, 20, 20, 255])), 1_000);
        let result = processor.process(RgbaImage::from_pixel(1, 1, Rgba([220, 220, 220, 255])), 34_334_333);
        assert!(result.stats.on_events > 1);
        assert_eq!(result.stats.off_events, 0);
        assert!(result.batch.events.windows(2).all(|pair| pair[0].timestamp_ns <= pair[1].timestamp_ns));
        assert!(result.batch.events.iter().all(|event| event.timestamp_ns >= 1_000 && event.timestamp_ns <= 34_334_333));
    }

    #[test]
    fn subthreshold_residual_is_preserved() {
        let mut config = ProcessingConfig::default();
        config.contrast_threshold = 0.15;
        config.attention_visualization = 0.0;
        let mut processor = Processor::new(config);
        processor.process(RgbaImage::from_pixel(1, 1, Rgba([100, 100, 100, 255])), 1);
        let first = processor.process(RgbaImage::from_pixel(1, 1, Rgba([110, 110, 110, 255])), 2);
        assert!(first.batch.events.is_empty());
        let second = processor.process(RgbaImage::from_pixel(1, 1, Rgba([120, 120, 120, 255])), 3);
        assert_eq!(second.stats.on_events, 1);
    }

    #[test]
    fn stable_scene_does_not_repeat_events() {
        let mut processor = Processor::new(ProcessingConfig::default());
        let frame = RgbaImage::from_pixel(2, 2, Rgba([120, 120, 120, 255]));
        processor.process(frame.clone(), 1);
        processor.process(frame.clone(), 2);
        let result = processor.process(frame, 3);
        assert!(result.batch.events.is_empty());
    }

    #[test]
    fn brightness_drop_emits_multiple_off_events() {
        let mut processor = Processor::new(ProcessingConfig::default());
        processor.process(RgbaImage::from_pixel(1, 1, Rgba([220, 220, 220, 255])), 1);
        let result = processor.process(RgbaImage::from_pixel(1, 1, Rgba([20, 20, 20, 255])), 34_334_333);
        assert!(result.stats.off_events > 1);
        assert_eq!(result.stats.on_events, 0);
    }

    #[test]
    fn frame_interval_uses_source_timestamps() {
        let mut processor = Processor::new(ProcessingConfig::default());
        let frame = RgbaImage::from_pixel(1, 1, Rgba([100, 100, 100, 255]));
        processor.process(frame.clone(), 1_000);
        let result = processor.process(frame, 1_001_001);
        assert_eq!(result.stats.frame_interval_us, 1_000);
    }

    #[test]
    fn event_safety_limit_is_reported_and_does_not_replay_backlog() {
        let mut config = ProcessingConfig::default();
        config.contrast_threshold = 0.005;
        config.sensitivity = 8.0;
        config.attention_gain = 8.0;
        config.attention_visualization = 0.0;
        let per_pixel_limit = config.max_events_per_pixel as usize;
        let mut processor = Processor::new(config);
        processor.process(RgbaImage::from_pixel(1, 1, Rgba([20, 20, 20, 255])), 1);
        let burst = processor.process(RgbaImage::from_pixel(1, 1, Rgba([220, 220, 220, 255])), 2);
        assert_eq!(burst.batch.events.len(), per_pixel_limit);
        assert!(burst.stats.suppressed_events > 0);
        assert_eq!(burst.batch.suppressed_events, burst.stats.suppressed_events);
        let stable = processor.process(RgbaImage::from_pixel(1, 1, Rgba([220, 220, 220, 255])), 3);
        assert!(stable.batch.events.is_empty());
    }

    #[test]
    fn frame_event_budget_is_enforced_and_reported() {
        let mut config = ProcessingConfig::default();
        config.contrast_threshold = 0.005;
        config.sensitivity = 8.0;
        config.attention_visualization = 0.0;
        config.max_events_per_pixel = 32;
        config.max_events_per_frame = 10_000;
        let mut processor = Processor::new(config);
        let dark = RgbaImage::from_pixel(101, 100, Rgba([20, 20, 20, 255]));
        let bright = RgbaImage::from_pixel(101, 100, Rgba([220, 220, 220, 255]));
        processor.process(dark, 1);
        let result = processor.process(bright, 2);
        assert_eq!(result.batch.events.len(), 10_000);
        assert!(result.stats.suppressed_events > 0);
        assert_eq!(result.batch.suppressed_events, result.stats.suppressed_events);
    }

    #[test]
    fn config_values_are_clamped() {
        let mut config = ProcessingConfig::default();
        config.sensitivity = 100.0;
        config.attention_radius = 0.0;
        config.clamp();
        assert_eq!(config.sensitivity, 8.0);
        assert_eq!(config.attention_radius, 0.02);
    }

    #[test]
    fn event_budget_is_clamped_and_configurable() {
        let mut config = ProcessingConfig::default();
        config.max_events_per_pixel = 0;
        config.max_events_per_frame = u32::MAX;
        config.clamp();
        assert_eq!(config.max_events_per_pixel, 1);
        assert_eq!(config.max_events_per_frame, 2_000_000);
    }
}
