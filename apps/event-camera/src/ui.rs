use eframe::egui;
use event_camera_capture::{list_monitors, start_capture, CaptureHandle, CaptureMessage, CaptureSource, MonitorInfo};
use event_camera_core::{FrameResult, ProcessingConfig, Processor};
use image::RgbaImage;
use serde::{Deserialize, Serialize};
use crossbeam_channel::{bounded, Receiver, Sender, TryRecvError};
use std::{fs, path::PathBuf, thread, time::{Duration, Instant}};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ViewMode { Source, Events, Overlay }

#[derive(Serialize, Deserialize)]
struct AppSettings {
    #[serde(flatten)]
    processing: ProcessingConfig,
    #[serde(default = "default_target_fps")]
    target_fps: u32,
}

fn default_target_fps() -> u32 { 60 }

enum ProcessingCommand {
    SetConfig(ProcessingConfig),
    SetTargetFps(u32),
    Stop,
}

enum ProcessingOutput {
    Frame {
        result: FrameResult,
        capture_fps: f32,
        captured_frames: u64,
        dropped_frames: u64,
        processed_fps: f32,
    },
    Error(String),
}

struct ProcessingWorker {
    commands: Sender<ProcessingCommand>,
    outputs: Receiver<ProcessingOutput>,
    thread: Option<thread::JoinHandle<()>>,
}

impl ProcessingWorker {
    fn start(capture_rx: Receiver<CaptureMessage>, config: ProcessingConfig, target_fps: u32) -> anyhow::Result<Self> {
        let (command_tx, command_rx) = bounded(8);
        let (output_tx, output_rx) = bounded(1);
        let output_evict_rx = output_rx.clone();
        let worker = thread::Builder::new()
            .name("event-camera-processor".into())
            .spawn(move || {
                let mut processor = Processor::new(config);
                let mut interval = Duration::from_secs_f64(1.0 / target_fps.clamp(1, 360) as f64);
                let mut next_process = Instant::now();
                let mut previous_processed: Option<Instant> = None;
                loop {
                    loop {
                        match command_rx.try_recv() {
                            Ok(ProcessingCommand::SetConfig(config)) => processor.set_config(config),
                            Ok(ProcessingCommand::SetTargetFps(fps)) => {
                                interval = Duration::from_secs_f64(1.0 / fps.clamp(1, 360) as f64);
                                next_process = Instant::now();
                            }
                            Ok(ProcessingCommand::Stop) => return,
                            Err(TryRecvError::Empty | TryRecvError::Disconnected) => break,
                        }
                    }

                    let now = Instant::now();
                    if now < next_process {
                        thread::sleep((next_process - now).min(Duration::from_millis(2)));
                        continue;
                    }

                    match capture_rx.try_recv() {
                        Ok(CaptureMessage::Frame { image, timestamp_ns, capture_fps, captured_frames, dropped_frames }) => {
                            let started = Instant::now();
                            let result = processor.process(image, timestamp_ns);
                            let processed_fps = previous_processed
                                .map(|previous| 1.0 / started.duration_since(previous).as_secs_f32())
                                .unwrap_or(0.0);
                            previous_processed = Some(started);
                            let output = ProcessingOutput::Frame {
                                result, capture_fps, captured_frames, dropped_frames, processed_fps,
                            };
                            match output_tx.try_send(output) {
                                Ok(()) => {}
                                Err(crossbeam_channel::TrySendError::Full(output)) => {
                                    let _ = output_evict_rx.try_recv();
                                    let _ = output_tx.try_send(output);
                                }
                                Err(crossbeam_channel::TrySendError::Disconnected(_)) => return,
                            }
                            next_process += interval;
                            let finished = Instant::now();
                            if next_process <= finished {
                                next_process = finished + interval;
                            }
                        }
                        Ok(CaptureMessage::Error(message)) => {
                            let error = ProcessingOutput::Error(message);
                            if let Err(crossbeam_channel::TrySendError::Full(error)) = output_tx.try_send(error) {
                                let _ = output_evict_rx.try_recv();
                                let _ = output_tx.try_send(error);
                            }
                            return;
                        }
                        Err(TryRecvError::Disconnected) => {
                            let error = ProcessingOutput::Error("Источник отключён".into());
                            if let Err(crossbeam_channel::TrySendError::Full(error)) = output_tx.try_send(error) {
                                let _ = output_evict_rx.try_recv();
                                let _ = output_tx.try_send(error);
                            }
                            return;
                        }
                        Err(TryRecvError::Empty) => {
                            thread::sleep(Duration::from_millis(1));
                        }
                    }
                }
            })?;
        Ok(Self { commands: command_tx, outputs: output_rx, thread: Some(worker) })
    }

    fn send(&self, command: ProcessingCommand) {
        let _ = self.commands.try_send(command);
    }

    fn stop(&mut self) {
        let _ = self.commands.try_send(ProcessingCommand::Stop);
        let _ = self.thread.take();
    }
}

pub struct RetinaForgeApp {
    config: ProcessingConfig,
    capture: Option<CaptureHandle>,
    processing: Option<ProcessingWorker>,
    latest: Option<FrameResult>,
    texture: Option<egui::TextureHandle>,
    view_mode: ViewMode,
    source_kind: usize,
    camera_index: u32,
    monitor_index: usize,
    monitors: Vec<MonitorInfo>,
    status: String,
    config_path: PathBuf,
    last_texture_size: [usize; 2],
    texture_dirty: bool,
    target_fps: u32,
    processed_fps: f32,
    capture_fps: f32,
    captured_frames: u64,
    dropped_frames: u64,
    texture_upload_us: u64,
}

impl RetinaForgeApp {
    pub fn new(_cc: &eframe::CreationContext<'_>) -> Self {
        let config_path = config_path();
        let settings = fs::read(&config_path).ok()
            .and_then(|bytes| serde_json::from_slice::<AppSettings>(&bytes).ok());
        let config = settings.as_ref().map(|s| s.processing.clone()).unwrap_or_default();
        let target_fps = settings.map(|s| s.target_fps.clamp(1, 360)).unwrap_or_else(default_target_fps);
        let monitors = list_monitors().unwrap_or_default();
        Self {
            config, capture: None, processing: None, latest: None, texture: None,
            view_mode: ViewMode::Source, source_kind: 1, camera_index: 0, monitor_index: 0,
            monitors, status: "Ожидание источника".into(), config_path,
            last_texture_size: [0, 0], texture_dirty: false, target_fps,
            processed_fps: 0.0, capture_fps: 0.0, captured_frames: 0, dropped_frames: 0, texture_upload_us: 0,
        }
    }

    fn start(&mut self) {
        self.stop();
        let source = if self.source_kind == 0 {
            CaptureSource::Camera { index: self.camera_index }
        } else {
            CaptureSource::Screen { monitor_index: self.monitor_index }
        };
        match start_capture(source) {
            Ok(capture) => {
                match ProcessingWorker::start(capture.receiver.clone(), self.config.clone(), self.target_fps) {
                    Ok(worker) => {
                        self.capture = Some(capture);
                        self.processing = Some(worker);
                        self.latest = None;
                        self.texture_dirty = false;
                        self.processed_fps = 0.0;
                        self.capture_fps = 0.0;
                        self.captured_frames = 0;
                        self.dropped_frames = 0;
                        self.status = "Захват и обработка запущены".into();
                    }
                    Err(error) => {
                        let mut capture = capture;
                        capture.stop();
                        self.status = format!("Не удалось запустить поток обработки: {error}");
                    }
                }
            }
            Err(error) => self.status = format!("Ошибка запуска: {error:#}"),
        }
    }

    fn stop(&mut self) {
        if let Some(mut processing) = self.processing.take() { processing.stop(); }
        if let Some(mut capture) = self.capture.take() { capture.stop(); }
        self.status = "Захват остановлен".into();
    }

    fn save_config(&mut self) {
        self.config.clamp();
        self.target_fps = self.target_fps.clamp(1, 360);
        if let Some(worker) = self.processing.as_ref() {
            worker.send(ProcessingCommand::SetConfig(self.config.clone()));
            worker.send(ProcessingCommand::SetTargetFps(self.target_fps));
        }
        if let Some(parent) = self.config_path.parent() {
            if let Err(error) = fs::create_dir_all(parent) { self.status = format!("Не удалось создать каталог настроек: {error}"); return; }
        }
        let settings = AppSettings { processing: self.config.clone(), target_fps: self.target_fps };
        match serde_json::to_vec_pretty(&settings) {
            Ok(bytes) => match fs::write(&self.config_path, bytes) {
                Ok(()) => self.status = format!("Настройки сохранены: {}", self.config_path.display()),
                Err(error) => self.status = format!("Ошибка сохранения настроек: {error}"),
            },
            Err(error) => self.status = format!("Ошибка сериализации настроек: {error}"),
        }
    }

    fn receive_processed(&mut self) {
        let Some(worker) = self.processing.as_ref() else { return; };
        let mut latest = None;
        loop {
            match worker.outputs.try_recv() {
                Ok(output) => latest = Some(output),
                Err(TryRecvError::Empty | TryRecvError::Disconnected) => break,
            }
        }
        match latest {
            Some(ProcessingOutput::Frame { result, capture_fps, captured_frames, dropped_frames, processed_fps }) => {
                self.latest = Some(result);
                self.capture_fps = capture_fps;
                self.captured_frames = captured_frames;
                self.dropped_frames = dropped_frames;
                self.processed_fps = processed_fps;
                self.texture_dirty = true;
                if self.status == "Захват и обработка запущены" { self.status = "Захват активен".into(); }
            }
            Some(ProcessingOutput::Error(message)) => {
                if let Some(mut processing) = self.processing.take() { processing.stop(); }
                if let Some(mut capture) = self.capture.take() { capture.stop(); }
                self.status = message;
            }
            None => {}
        }
    }

    fn selected_image(&self) -> Option<&RgbaImage> {
        let result = self.latest.as_ref()?;
        Some(match self.view_mode { ViewMode::Source => &result.source, ViewMode::Events => &result.events_image, ViewMode::Overlay => &result.overlay })
    }

    fn update_texture(&mut self, ctx: &egui::Context) {
        let started = Instant::now();
        let Some(image) = self.selected_image() else { return; };
        let size = [image.width() as usize, image.height() as usize];
        let color_image = egui::ColorImage::from_rgba_unmultiplied(size, image.as_raw());
        if let Some(texture) = self.texture.as_mut() {
            texture.set(color_image, egui::TextureOptions::LINEAR);
        } else {
            self.texture = Some(ctx.load_texture("camera-preview", color_image, egui::TextureOptions::LINEAR));
        }
        self.last_texture_size = size;
        self.texture_dirty = false;
        self.texture_upload_us = started.elapsed().as_micros() as u64;
    }
}

impl eframe::App for RetinaForgeApp {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.receive_processed();
        if self.texture_dirty { self.update_texture(ctx); }
        egui::TopBottomPanel::top("toolbar").show(ctx, |ui| {
            ui.horizontal(|ui| {
                ui.heading("RetinaForge");
                ui.separator();
                let mut view_changed = false;
                view_changed |= ui.selectable_value(&mut self.view_mode, ViewMode::Source, "Исходник").changed();
                view_changed |= ui.selectable_value(&mut self.view_mode, ViewMode::Events, "События ON/OFF").changed();
                view_changed |= ui.selectable_value(&mut self.view_mode, ViewMode::Overlay, "Наложение").changed();
                if view_changed { self.texture_dirty = true; }
                ui.separator();
                if self.capture.is_some() {
                    if ui.button("Остановить").clicked() { self.stop(); }
                } else if ui.button("Запустить").clicked() { self.start(); }
                if ui.button("Сохранить настройки").clicked() { self.save_config(); }
                if ui.button("По умолчанию").clicked() {
                    self.config = ProcessingConfig::default();
                    self.target_fps = default_target_fps();
                    if let Some(worker) = self.processing.as_ref() {
                        worker.send(ProcessingCommand::SetConfig(self.config.clone()));
                        worker.send(ProcessingCommand::SetTargetFps(self.target_fps));
                    }
                }
            });
        });
        if self.texture_dirty { self.update_texture(ctx); }
        egui::SidePanel::left("settings").resizable(true).default_width(330.0).show(ctx, |ui| {
            ui.heading("Источник");
            ui.horizontal(|ui| {
                ui.selectable_value(&mut self.source_kind, 1, "Экран");
                ui.selectable_value(&mut self.source_kind, 0, "Камера");
            });
            if self.source_kind == 0 {
                ui.add(egui::DragValue::new(&mut self.camera_index).range(0..=32).prefix("V4L2 index: "));
            } else {
                let labels: Vec<String> = self.monitors.iter().map(|m| format!("{} — {}×{}{}", m.name, m.width, m.height, if m.primary { " (основной)" } else { "" })).collect();
                if self.monitors.is_empty() {
                    ui.label("Мониторы не обнаружены. Для Wayland проверь поддержку XDG Desktop Portal в текущем окружении.");
                    if ui.button("Обновить список").clicked() { self.monitors = list_monitors().unwrap_or_default(); }
                } else {
                    egui::ComboBox::from_label("Монитор").selected_text(labels.get(self.monitor_index).cloned().unwrap_or_default()).show_ui(ui, |ui| {
                        for (index, label) in labels.iter().enumerate() { ui.selectable_value(&mut self.monitor_index, index, label.as_str()); }
                    });
                }
            }
            ui.separator();
            ui.heading("Синхронизация FPS");
            let fps_changed = ui.add(egui::DragValue::new(&mut self.target_fps).range(1..=360).speed(1).prefix("Целевой FPS: ")).changed();
            if fps_changed {
                self.target_fps = self.target_fps.clamp(1, 360);
                if let Some(worker) = self.processing.as_ref() { worker.send(ProcessingCommand::SetTargetFps(self.target_fps)); }
            }
            ui.label("Частота обработки. Выставь частоту игры/захвата (например, 30, 60, 120 или 144).");
            ui.label("Если источник выдаёт меньше кадров, программа не создаёт недостающие кадры.");
            ui.separator();
            ui.heading("Фотометрия");
            ui.add(egui::Slider::new(&mut self.config.exposure, 0.05..=8.0).logarithmic(true).text("Экспозиция"));
            ui.add(egui::Slider::new(&mut self.config.gamma, 0.1..=4.0).text("Гамма"));
            ui.add(egui::Slider::new(&mut self.config.sensitivity, 0.05..=8.0).logarithmic(true).text("Чувствительность"));
            ui.separator();
            ui.heading("Генерация событий");
            ui.add(egui::Slider::new(&mut self.config.contrast_threshold, 0.005..=1.0).text("Порог контраста"));
            ui.add(egui::Slider::new(&mut self.config.max_events_per_pixel, 1..=32).text("Макс. событий/пиксель"));
            ui.add(egui::Slider::new(&mut self.config.max_events_per_frame, 10_000..=2_000_000).logarithmic(true).text("Макс. событий/кадр"));
            ui.label("Ограничения снижают нагрузку ценой подавления части пересечений. Число подавленных событий отображается ниже.");
            ui.separator();
            ui.heading("Область внимания");
            ui.add(egui::Slider::new(&mut self.config.attention_x, 0.0..=1.0).text("Центр X"));
            ui.add(egui::Slider::new(&mut self.config.attention_y, 0.0..=1.0).text("Центр Y"));
            ui.add(egui::Slider::new(&mut self.config.attention_radius, 0.02..=1.5).text("Радиус"));
            ui.add(egui::Slider::new(&mut self.config.attention_gain, 0.05..=8.0).logarithmic(true).text("Локальная чувствительность"));
            ui.add(egui::Slider::new(&mut self.config.attention_visualization, 0.0..=1.0).text("Визуализация маски"));
            if ui.button("Применить параметры").clicked() {
                self.config.clamp();
                if let Some(worker) = self.processing.as_ref() { worker.send(ProcessingCommand::SetConfig(self.config.clone())); }
            }
            ui.separator();
            ui.label(format!("Состояние: {}", self.status));
            ui.heading("Диагностика потока");
            ui.label(format!("FPS захвата: {:.1}", self.capture_fps));
            ui.label(format!("FPS обработки: {:.1} / целевой {}", self.processed_fps, self.target_fps));
            ui.label(format!("Получено кадров: {}", self.captured_frames));
            ui.label(format!("Пропущено кадров: {}", self.dropped_frames));
            if let Some(result) = self.latest.as_ref() {
                ui.label(format!("Разрешение: {}×{}", result.stats.frame_width, result.stats.frame_height));
                ui.label(format!("Интервал между обработанными кадрами: {:.2} мс", result.stats.frame_interval_us as f64 / 1_000.0));
                ui.label(format!("ON: {}  OFF: {}", result.stats.on_events, result.stats.off_events));
                ui.label(format!("Подавлено событий (лимиты потока): {}", result.stats.suppressed_events));
                ui.label(format!("Плотность событий: {:.3} события/пиксель", result.stats.event_density));
                ui.label(format!("Время обработки: {:.2} мс", result.stats.processing_time_us as f64 / 1_000.0));
                ui.label(format!("Обновление текстуры GUI: {:.2} мс", self.texture_upload_us as f64 / 1_000.0));
            }
        });
        egui::CentralPanel::default().show(ctx, |ui| {
            if let Some(texture) = self.texture.as_ref() {
                let available = ui.available_size();
                let image_size = egui::vec2(self.last_texture_size[0] as f32, self.last_texture_size[1] as f32);
                let scale = (available.x / image_size.x).min(available.y / image_size.y).clamp(0.01, 1.0);
                let size = image_size * scale;
                ui.centered_and_justified(|ui| { ui.add(egui::Image::new(texture).fit_to_exact_size(size)); });
            } else {
                ui.centered_and_justified(|ui| { ui.label("Выберите источник и нажмите «Запустить»."); });
            }
        });
        if self.capture.is_some() {
            ctx.request_repaint_after(Duration::from_millis(4));
        }
    }
}

fn config_path() -> PathBuf {
    if let Some(xdg) = std::env::var_os("XDG_CONFIG_HOME") { return PathBuf::from(xdg).join("event-camera/config.json"); }
    if let Some(home) = std::env::var_os("HOME") { return PathBuf::from(home).join(".config/event-camera/config.json"); }
    PathBuf::from("event-camera.json")
}
