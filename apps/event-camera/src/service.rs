use anyhow::{Context, Result};
use crossbeam_channel::{unbounded, Sender};
use event_camera_capture::{start_capture, CaptureMessage, CaptureSource};
use event_camera_core::{ProcessingConfig, Processor};
use serde::{Deserialize, Serialize};
use std::{
    fs,
    io::{BufRead, BufReader, Write},
    os::unix::{fs::{FileTypeExt, PermissionsExt}, net::{UnixListener, UnixStream}},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    thread,
    time::Duration,
};

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum ControlRequest {
    GetConfig,
    SetConfig { config: ProcessingConfig },
}

#[derive(Debug, Serialize)]
struct ControlResponse<'a> {
    status: &'a str,
    config: Option<ProcessingConfig>,
    message: Option<String>,
}

pub fn run(source: CaptureSource, config_path: Option<&Path>, socket_path: Option<&Path>) -> Result<()> {
    let initial_config = match config_path {
        Some(path) => serde_json::from_slice::<ProcessingConfig>(&fs::read(path)
            .with_context(|| format!("Не удалось прочитать конфигурацию {}", path.display()))?)
            .context("Некорректная конфигурация JSON")?,
        None => ProcessingConfig::default(),
    };
    let shared_config = Arc::new(Mutex::new(initial_config.clone()));
    let (commands_tx, commands_rx) = unbounded();
    let socket = socket_path.map(Path::to_path_buf).unwrap_or_else(default_socket_path);
    let capture = start_capture(source)?;
    let _socket_guard = start_control_socket(&socket, commands_tx, Arc::clone(&shared_config))?;
    eprintln!("RetinaForge control socket: {}", socket.display());
    eprintln!("Set config: {{\"type\":\"set_config\",\"config\":{{...}}}}");

    let mut processor = Processor::new(initial_config);
    let stdout = std::io::stdout();
    let mut output = std::io::BufWriter::new(stdout.lock());

    loop {
        while let Ok(config) = commands_rx.try_recv() {
            processor.set_config(config);
        }
        match capture.receiver.recv_timeout(Duration::from_millis(25)) {
            Ok(CaptureMessage::Frame { image, timestamp_ns, .. }) => {
                let result = processor.process(image, timestamp_ns);
                serde_json::to_writer(&mut output, &result.batch)?;
                output.write_all(b"\n")?;
                output.flush()?;
            }
            Ok(CaptureMessage::Error(message)) => anyhow::bail!(message),
            Err(crossbeam_channel::RecvTimeoutError::Timeout) => continue,
            Err(crossbeam_channel::RecvTimeoutError::Disconnected) => anyhow::bail!("Источник изображения отключён"),
        }
    }
}

fn default_socket_path() -> PathBuf {
    if let Some(runtime) = std::env::var_os("XDG_RUNTIME_DIR") {
        PathBuf::from(runtime).join("event-camera.sock")
    } else {
        PathBuf::from(format!("/tmp/event-camera-{}.sock", std::process::id()))
    }
}

struct SocketGuard(PathBuf);

impl Drop for SocketGuard {
    fn drop(&mut self) { let _ = fs::remove_file(&self.0); }
}

fn start_control_socket(
    path: &Path,
    commands: Sender<ProcessingConfig>,
    shared_config: Arc<Mutex<ProcessingConfig>>,
) -> Result<SocketGuard> {
    if let Ok(metadata) = fs::symlink_metadata(path) {
        if metadata.file_type().is_socket() {
            if UnixStream::connect(path).is_ok() {
                anyhow::bail!("RetinaForge service уже работает и использует socket: {}", path.display());
            }
            fs::remove_file(path).with_context(|| format!("Не удалось удалить устаревший socket {}", path.display()))?;
        } else {
            anyhow::bail!("Путь socket уже занят не-сокетным файлом: {}", path.display());
        }
    }
    if let Some(parent) = path.parent().filter(|parent| !parent.as_os_str().is_empty()) {
        fs::create_dir_all(parent).with_context(|| format!("Не удалось создать {}", parent.display()))?;
    }
    let listener = UnixListener::bind(path).with_context(|| format!("Не удалось создать control socket {}", path.display()))?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))?;
    listener.set_nonblocking(true)?;

    let _control_thread = thread::Builder::new().name("event-camera-control".into()).spawn(move || {
        loop {
            match listener.accept() {
                Ok((stream, _)) => {
                    if let Err(error) = handle_client(stream, &commands, &shared_config) {
                        eprintln!("Control client: {error:#}");
                    }
                }
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => thread::sleep(Duration::from_millis(20)),
                Err(error) => {
                    eprintln!("Control socket failed: {error}");
                    break;
                }
            }
        }
    }).context("Не удалось запустить control socket thread")?;
    Ok(SocketGuard(path.to_path_buf()))
}

fn handle_client(
    stream: UnixStream,
    commands: &Sender<ProcessingConfig>,
    shared_config: &Arc<Mutex<ProcessingConfig>>,
) -> Result<()> {
    let mut reader = BufReader::new(stream.try_clone()?);
    let mut writer = stream;
    let mut line = String::new();
    while reader.read_line(&mut line)? > 0 {
        let response = match serde_json::from_str::<ControlRequest>(&line) {
            Ok(ControlRequest::GetConfig) => {
                let config = shared_config.lock().map_err(|_| anyhow::anyhow!("config lock poisoned"))?.clone();
                ControlResponse { status: "ok", config: Some(config), message: None }
            }
            Ok(ControlRequest::SetConfig { mut config }) => {
                config.clamp();
                commands.send(config.clone()).context("Сервис уже завершает работу")?;
                *shared_config.lock().map_err(|_| anyhow::anyhow!("config lock poisoned"))? = config.clone();
                ControlResponse { status: "accepted", config: Some(config), message: None }
            }
            Err(error) => ControlResponse { status: "error", config: None, message: Some(error.to_string()) },
        };
        serde_json::to_writer(&mut writer, &response)?;
        writer.write_all(b"\n")?;
        writer.flush()?;
        line.clear();
    }
    Ok(())
}

