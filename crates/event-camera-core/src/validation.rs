//! Deterministic model-consistency tests for the frame-to-event processor.
//!
//! These tests verify the implementation against a mathematical oracle for the
//! same frame-based log-intensity model. They do not claim equivalence to a physical DVS.

use crate::{Event, EventPolarity, ProcessingConfig, Processor};
use image::{Rgba, RgbaImage};
use serde::Serialize;
use std::time::Instant;

const TIMESTAMP_TOLERANCE_NS: u64 = 1_000;

#[derive(Debug, Clone, Serialize)]
pub struct ValidationCaseReport {
    pub name: String,
    pub frames: usize,
    pub expected_events: usize,
    pub actual_events: usize,
    pub matched_events: usize,
    pub missing_events: usize,
    pub extra_events: usize,
    pub suppressed_events: u64,
    pub precision: f64,
    pub recall: f64,
    pub max_timestamp_error_ns: u64,
    pub mean_timestamp_error_ns: f64,
    pub total_processing_time_us: u64,
    pub mean_processing_time_us: f64,
    pub measured_processing_fps: f64,
    pub passed: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct ValidationReport {
    pub validation_kind: &'static str,
    pub width: u32,
    pub height: u32,
    pub timestamp_tolerance_ns: u64,
    pub cases: Vec<ValidationCaseReport>,
    pub passed: bool,
}

struct Scenario {
    name: &'static str,
    frames: Vec<(u64, RgbaImage)>,
}

pub fn run_validation(width: u32, height: u32) -> ValidationReport {
    let width = width.clamp(16, 4096);
    let height = height.clamp(16, 4096);
    let config = validation_config();
    let cases: Vec<_> = (0..6)
        .map(|index| validate_scenario(build_scenario(index, width, height), &config))
        .collect();
    let passed = cases.iter().all(|case| case.passed);

    ValidationReport {
        validation_kind: "frame_model_consistency_not_physical_dvs_accuracy",
        width,
        height,
        timestamp_tolerance_ns: TIMESTAMP_TOLERANCE_NS,
        cases,
        passed,
    }
}

fn validation_config() -> ProcessingConfig {
    let mut config = ProcessingConfig::default();
    config.contrast_threshold = 0.15;
    config.sensitivity = 1.0;
    config.exposure = 1.0;
    config.gamma = 1.0;
    config.attention_gain = 1.0;
    config.attention_visualization = 0.0;
    config.max_events_per_pixel = 32;
    config.max_events_per_frame = 2_000_000;
    config
}

fn build_scenario(index: usize, width: u32, height: u32) -> Scenario {
    let frame_ns = 33_333_333_u64;
    let patch = |x: u32, y: u32| {
        let half_w = (width / 128).max(1);
        let half_h = (height / 128).max(1);
        x >= width / 2 - half_w && x < width / 2 + half_w
            && y >= height / 2 - half_h && y < height / 2 + half_h
    };

    match index {
        0 => Scenario {
            name: "static_textured_scene",
            frames: (0..12).map(|i| (i * frame_ns + 1, make_frame(width, height, |x, y| {
                24 + ((x * 3 + y * 5) % 48) as u8
            }))).collect(),
        },
        1 | 2 => {
            let (name, from, to) = if index == 1 { ("global_brightness_increase", 32, 200) }
                else { ("global_brightness_decrease", 200, 32) };
            Scenario {
                name,
                frames: vec![
                    (1, make_frame(width, height, |x, y| if patch(x, y) { from } else { 32 })),
                    (frame_ns + 1, make_frame(width, height, |x, y| if patch(x, y) { to } else { 32 })),
                ],
            }
        },
        3 => {
            let moving_bar = (0..20).map(|i| {
                let left = ((i * 3) as u32) % (width + 12);
                (i * frame_ns + 1, make_frame(width, height, |x, _| {
                    if x >= left && x < left.saturating_add(8) { 220 } else { 20 }
                }))
            }).collect();
            Scenario { name: "moving_vertical_bar", frames: moving_bar }
        },
        4 => {
            let values = [80_u8, 84, 88, 92, 96, 100, 104, 108, 112, 116, 120, 124];
            let frames = values.iter().enumerate().map(|(i, value)| {
                (i as u64 * frame_ns + 1, make_frame(width, height, |x, y| if patch(x, y) { *value } else { 32 }))
            }).collect();
            Scenario { name: "subthreshold_accumulation", frames }
        },
        _ => {
            let values = [24_u8, 210, 24, 210, 24, 210, 24, 210];
            let frames = values.iter().enumerate().map(|(i, value)| {
                (i as u64 * frame_ns + 1, make_frame(width, height, |x, y| if patch(x, y) { *value } else { 32 }))
            }).collect();
            Scenario { name: "alternating_on_off", frames }
        }
    }
}

fn make_frame(width: u32, height: u32, mut pixel: impl FnMut(u32, u32) -> u8) -> RgbaImage {
    let mut image = RgbaImage::new(width, height);
    for y in 0..height {
        for x in 0..width {
            let value = pixel(x, y);
            image.put_pixel(x, y, Rgba([value, value, value, 255]));
        }
    }
    image
}

fn validate_scenario(scenario: Scenario, config: &ProcessingConfig) -> ValidationCaseReport {
    let mut expected = oracle_events(&scenario.frames, config);
    let mut processor = Processor::new(config.clone());
    let mut actual = Vec::new();
    let mut suppressed = 0_u64;
    let mut processing_times = Vec::with_capacity(scenario.frames.len());

    for (timestamp_ns, frame) in &scenario.frames {
        let started = Instant::now();
        let result = processor.process(frame.clone(), *timestamp_ns);
        processing_times.push(started.elapsed().as_micros() as u64);
        suppressed += result.stats.suppressed_events;
        actual.extend(result.batch.events);
    }

    expected.sort_by_key(event_order_key);
    actual.sort_by_key(event_order_key);

    let mut matched = 0_usize;
    let mut timestamp_error_total = 0_u128;
    let mut timestamp_error_max = 0_u64;
    let mut expected_index = 0_usize;
    let mut actual_index = 0_usize;

    while expected_index < expected.len() && actual_index < actual.len() {
        let expected_key = event_identity(&expected[expected_index]);
        let actual_key = event_identity(&actual[actual_index]);
        if expected_key < actual_key {
            expected_index += 1;
        } else if actual_key < expected_key {
            actual_index += 1;
        } else {
            let expected_time = expected[expected_index].timestamp_ns;
            let actual_time = actual[actual_index].timestamp_ns;
            let error = expected_time.abs_diff(actual_time);
            if error <= TIMESTAMP_TOLERANCE_NS {
                matched += 1;
                timestamp_error_total += error as u128;
                timestamp_error_max = timestamp_error_max.max(error);
            }
            expected_index += 1;
            actual_index += 1;
        }
    }

    let missing = expected.len().saturating_sub(matched);
    let extra = actual.len().saturating_sub(matched);
    let precision = ratio(matched, actual.len());
    let recall = ratio(matched, expected.len());
    let total_processing_time_us: u64 = processing_times.iter().sum();
    let mean_processing_time_us = if processing_times.is_empty() { 0.0 } else {
        total_processing_time_us as f64 / processing_times.len() as f64
    };
    let measured_processing_fps = if mean_processing_time_us > 0.0 { 1_000_000.0 / mean_processing_time_us } else { 0.0 };
    let mean_timestamp_error_ns = if matched > 0 { timestamp_error_total as f64 / matched as f64 } else { 0.0 };
    let passed = missing == 0 && extra == 0 && suppressed == 0 && timestamp_error_max <= TIMESTAMP_TOLERANCE_NS;

    ValidationCaseReport {
        name: scenario.name.to_string(),
        frames: scenario.frames.len(),
        expected_events: expected.len(),
        actual_events: actual.len(),
        matched_events: matched,
        missing_events: missing,
        extra_events: extra,
        suppressed_events: suppressed,
        precision,
        recall,
        max_timestamp_error_ns: timestamp_error_max,
        mean_timestamp_error_ns,
        total_processing_time_us,
        mean_processing_time_us,
        measured_processing_fps,
        passed,
    }
}

fn oracle_events(frames: &[(u64, RgbaImage)], config: &ProcessingConfig) -> Vec<Event> {
    let Some((first_timestamp, first_frame)) = frames.first() else { return Vec::new(); };
    let (width, height) = first_frame.dimensions();
    let pixel_count = (width as usize) * (height as usize);
    let mut reference = transform_frame(first_frame, config);
    let mut previous_timestamp = *first_timestamp;
    let mut expected = Vec::new();

    for (timestamp, frame) in frames.iter().skip(1) {
        let current = transform_frame(frame, config);
        let interval = timestamp.saturating_sub(previous_timestamp);
        for index in 0..pixel_count {
            let start_value = reference[index];
            let change = current[index] - start_value;
            let crossings = (change.abs() / config.contrast_threshold).floor() as usize;
            let polarity = if change >= 0.0 { EventPolarity::On } else { EventPolarity::Off };
            for crossing in 0..crossings {
                let crossing_level = (crossing + 1) as f32 * config.contrast_threshold;
                let fraction = (crossing_level / change.abs()).clamp(0.0, 1.0);
                let time = previous_timestamp.saturating_add((interval as f64 * fraction as f64).round() as u64);
                expected.push(Event {
                    timestamp_ns: time,
                    x: (index % width as usize) as u32,
                    y: (index / width as usize) as u32,
                    polarity,
                });
            }
            reference[index] = start_value + (crossings as f32 * config.contrast_threshold) * if change >= 0.0 { 1.0 } else { -1.0 };
        }
        previous_timestamp = *timestamp;
    }
    expected
}

fn transform_frame(frame: &RgbaImage, config: &ProcessingConfig) -> Vec<f32> {
    frame.pixels().map(|pixel| {
        let luminance = (0.2126 * pixel[0] as f32 + 0.7152 * pixel[1] as f32 + 0.0722 * pixel[2] as f32) / 255.0;
        let quantized = (luminance * 255.0).round() / 255.0;
        let exposed = (quantized * config.exposure).clamp(0.0, 1.0);
        (exposed.powf(config.gamma) * 255.0 + 1.0).ln() * config.sensitivity
    }).collect()
}

fn event_identity(event: &Event) -> (u32, u32, u8) {
    (event.x, event.y, match event.polarity { EventPolarity::On => 0, EventPolarity::Off => 1 })
}

fn event_order_key(event: &Event) -> (u32, u32, u8, u64) {
    let (x, y, polarity) = event_identity(event);
    (x, y, polarity, event.timestamp_ns)
}

fn ratio(numerator: usize, denominator: usize) -> f64 {
    if denominator == 0 { if numerator == 0 { 1.0 } else { 0.0 } }
    else { numerator as f64 / denominator as f64 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deterministic_scenarios_match_the_reference_model() {
        let report = run_validation(64, 48);
        assert!(report.passed, "validation report: {report:?}");
        assert_eq!(report.cases.len(), 6);
    }
}
