use anyhow::{anyhow, Context, Result};
use crossbeam_channel::{bounded, Receiver, Sender, TrySendError};
use image::{ImageBuffer, Rgba, RgbaImage};
use std::{thread, time::{Duration, Instant}};

#[derive(Debug, Clone)]
pub enum CaptureSource {
    Camera { index: u32 },
    Screen { monitor_index: usize },
}

#[derive(Debug, Clone)]
pub struct MonitorInfo {
    pub index: usize,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub primary: bool,
}

pub enum CaptureMessage {
    Frame {
        image: RgbaImage,
        timestamp_ns: u64,
        capture_fps: f32,
        captured_frames: u64,
        dropped_frames: u64,
    },
    Error(String),
}

pub struct CaptureHandle {
    pub receiver: Receiver<CaptureMessage>,
    stop: Sender<()>,
    worker: Option<thread::JoinHandle<()>>,
}

impl CaptureHandle {
    pub fn stop(&mut self) {
        let _ = self.stop.try_send(());
        // Do not join a platform capture call from the GUI thread.
        let _ = self.worker.take();
    }
}

impl Drop for CaptureHandle {
    fn drop(&mut self) { self.stop(); }
}

pub fn list_monitors() -> Result<Vec<MonitorInfo>> {
    let monitors = xcap::Monitor::all().context("Не удалось получить список мониторов через XCap")?;
    let mut result = Vec::with_capacity(monitors.len());
    for (index, monitor) in monitors.into_iter().enumerate() {
        result.push(MonitorInfo {
            index,
            name: monitor.friendly_name().unwrap_or_else(|_| format!("Monitor {index}")),
            width: monitor.width().unwrap_or(0),
            height: monitor.height().unwrap_or(0),
            primary: monitor.is_primary().unwrap_or(false),
        });
    }
    Ok(result)
}

pub fn start_capture(source: CaptureSource) -> Result<CaptureHandle> {
    let (frame_tx, frame_rx) = bounded(1);
    let worker_rx = frame_rx.clone();
    let (stop_tx, stop_rx) = bounded(1);
    let worker = thread::Builder::new()
        .name("event-camera-capture".into())
        .spawn(move || {
            let result = match source {
                CaptureSource::Camera { index } => capture_camera(index, &frame_tx, &worker_rx, &stop_rx),
                CaptureSource::Screen { monitor_index } => capture_screen(monitor_index, &frame_tx, &worker_rx, &stop_rx),
            };
            if let Err(error) = result {
                let _ = frame_tx.send(CaptureMessage::Error(format!("{error:#}")));
            }
        })
        .context("Не удалось создать поток захвата")?;
    Ok(CaptureHandle { receiver: frame_rx, stop: stop_tx, worker: Some(worker) })
}

fn capture_camera(index: u32, tx: &Sender<CaptureMessage>, rx: &Receiver<CaptureMessage>, stop: &Receiver<()>) -> Result<()> {
    use nokhwa::{pixel_format::RgbFormat, utils::{CameraIndex, RequestedFormat, RequestedFormatType}, Camera};

    let camera_index = CameraIndex::Index(index);
    let requested = RequestedFormat::new::<RgbFormat>(RequestedFormatType::AbsoluteHighestFrameRate);
    let mut camera = Camera::new(camera_index, requested).context("Не удалось открыть V4L2-камеру")?;
    let origin = Instant::now();
    let mut metrics = CaptureMetrics::default();
    loop {
        if stop.try_recv().is_ok() { break; }
        let frame = camera.frame().context("Ошибка чтения кадра с камеры")?;
        let rgb = frame.decode_image::<RgbFormat>().context("Не удалось декодировать кадр камеры")?;
        let (width, height) = rgb.dimensions();
        let mut rgba = RgbaImage::new(width, height);
        for (x, y, pixel) in rgb.enumerate_pixels() {
            rgba.put_pixel(x, y, Rgba([pixel[0], pixel[1], pixel[2], 255]));
        }
        send_frame(tx, rx, rgba, origin.elapsed().as_nanos() as u64, &mut metrics);
    }
    Ok(())
}

fn capture_screen(index: usize, tx: &Sender<CaptureMessage>, rx: &Receiver<CaptureMessage>, stop: &Receiver<()>) -> Result<()> {
    let monitors = xcap::Monitor::all().context("Не удалось получить список мониторов")?;
    let monitor = monitors.into_iter().nth(index).ok_or_else(|| anyhow!("Монитор с индексом {index} не найден"))?;
    let (recorder, frames) = monitor.video_recorder().context("Не удалось создать PipeWire/XCap screen recorder")?;
    recorder.start().context("Не удалось запустить захват экрана")?;
    let origin = Instant::now();
    let mut metrics = CaptureMetrics::default();
    loop {
        if stop.try_recv().is_ok() { break; }
        match frames.recv_timeout(Duration::from_millis(100)) {
            Ok(frame) => {
                let rgba: RgbaImage = ImageBuffer::from_raw(frame.width, frame.height, frame.raw)
                    .ok_or_else(|| anyhow!("Некорректный буфер кадра экрана"))?;
                send_frame(tx, rx, rgba, origin.elapsed().as_nanos() as u64, &mut metrics);
            }
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue,
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
        }
    }
    recorder.stop().context("Ошибка остановки захвата экрана")?;
    Ok(())
}

#[derive(Default)]
struct CaptureMetrics {
    captured_frames: u64,
    dropped_frames: u64,
    window_started: Option<Instant>,
    window_frames: u64,
    capture_fps: f32,
}

fn send_frame(
    tx: &Sender<CaptureMessage>,
    rx: &Receiver<CaptureMessage>,
    image: RgbaImage,
    timestamp_ns: u64,
    metrics: &mut CaptureMetrics,
) {
    metrics.captured_frames += 1;
    metrics.window_frames += 1;
    let now = Instant::now();
    let window_started = metrics.window_started.get_or_insert(now);
    let elapsed = window_started.elapsed();
    if elapsed >= Duration::from_secs(1) {
        metrics.capture_fps = metrics.window_frames as f32 / elapsed.as_secs_f32();
        metrics.window_frames = 0;
        metrics.window_started = Some(now);
    }

    let message = CaptureMessage::Frame {
        image, timestamp_ns, capture_fps: metrics.capture_fps,
        captured_frames: metrics.captured_frames, dropped_frames: metrics.dropped_frames,
    };
    match tx.try_send(message) {
        Ok(()) => {}
        Err(TrySendError::Full(CaptureMessage::Frame { image, timestamp_ns, .. })) => {
            // Evict the stale queued frame and retain the newest one.
            if rx.try_recv().is_ok() { metrics.dropped_frames += 1; }
            let newest = CaptureMessage::Frame {
                image, timestamp_ns, capture_fps: metrics.capture_fps,
                captured_frames: metrics.captured_frames, dropped_frames: metrics.dropped_frames,
            };
            let _ = tx.try_send(newest);
        }
        Err(TrySendError::Full(CaptureMessage::Error(_))) => {}
        Err(TrySendError::Disconnected(_)) => {}
    }
}
