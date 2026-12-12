mod service;
mod ui;

use anyhow::Result;
use clap::{Parser, ValueEnum};

#[derive(Debug, Parser)]
#[command(name = "event-camera", version, about = "Linux software event-camera")]
struct Args {
    /// Run deterministic synthetic validation and print a JSON report.
    #[arg(long)]
    validate: bool,
    /// Width of generated validation frames (clamped to 16..=4096).
    #[arg(long, default_value_t = 640)]
    validation_width: u32,
    /// Height of generated validation frames (clamped to 16..=4096).
    #[arg(long, default_value_t = 360)]
    validation_height: u32,
    /// Run headless and emit event batches as NDJSON to stdout.
    #[arg(long)]
    service: bool,
    /// Capture source for service mode.
    #[arg(long, value_enum, default_value = "screen")]
    source: SourceArg,
    /// V4L2 camera index for --source camera.
    #[arg(long, default_value_t = 0)]
    device: u32,
    /// Monitor index for --source screen.
    #[arg(long, default_value_t = 0)]
    monitor: usize,
    /// Optional JSON processing configuration for service mode.
    #[arg(long)]
    config: Option<std::path::PathBuf>,
    /// Unix-domain control socket path. Defaults to XDG_RUNTIME_DIR/event-camera.sock.
    #[arg(long)]
    socket: Option<std::path::PathBuf>,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum SourceArg { Camera, Screen }

fn main() -> Result<()> {
    let args = Args::parse();
    if args.validate {
        let report = event_camera_core::run_validation(args.validation_width, args.validation_height);
        println!("{}", serde_json::to_string_pretty(&report)?);
        if !report.passed {
            std::process::exit(2);
        }
        return Ok(());
    }
    if args.service {
        let source = match args.source {
            SourceArg::Camera => event_camera_capture::CaptureSource::Camera { index: args.device },
            SourceArg::Screen => event_camera_capture::CaptureSource::Screen { monitor_index: args.monitor },
        };
        service::run(source, args.config.as_deref(), args.socket.as_deref())
    } else {
        let options = eframe::NativeOptions {
            viewport: eframe::egui::ViewportBuilder::default()
                .with_title("EventCamera")
                .with_inner_size([1280.0, 820.0])
                .with_min_inner_size([720.0, 480.0]),
            ..Default::default()
        };
        eframe::run_native(
            "EventCamera",
            options,
            Box::new(|cc| Ok(Box::new(ui::EventCameraApp::new(cc)))),
        ).map_err(|error| anyhow::anyhow!(error.to_string()))
    }
}
