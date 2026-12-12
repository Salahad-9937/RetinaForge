# Control protocol 0.1

The headless service exposes a local Unix-domain socket. Default path:

- `$XDG_RUNTIME_DIR/event-camera.sock`
- fallback: `/tmp/event-camera-<pid>.sock`

The socket is created with mode `0600`. Each request and response is one JSON line. A client may send more than one request per connection.

## Read current configuration

Request:

```json
{"type":"get_config"}
```

Response:

```json
{"status":"ok","config":{"contrast_threshold":0.15,"sensitivity":1.0,"exposure":1.0,"gamma":1.0,"attention_x":0.5,"attention_y":0.5,"attention_radius":0.75,"attention_gain":1.0,"attention_visualization":0.25},"message":null}
```

## Replace configuration

Request:

```json
{"type":"set_config","config":{"contrast_threshold":0.12,"sensitivity":1.4,"exposure":1.0,"gamma":1.0,"attention_x":0.5,"attention_y":0.5,"attention_radius":0.4,"attention_gain":2.0,"attention_visualization":0.25}}
```

Response status `accepted` means the validated configuration has been queued for the processing loop. Parameter ranges are clamped by `ProcessingConfig::clamp`. Replacing the configuration resets the per-pixel reference frame.

## Event output

The service writes newline-delimited JSON `EventBatch` objects to stdout. Diagnostics and socket path are written to stderr. This deliberately keeps stdout parseable by an external SNN process.
