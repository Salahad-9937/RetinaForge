# Architecture notes

## Boundaries

- `event-camera-core`: pure image-to-event transformation and domain types. It has no capture, GUI, filesystem or process-control dependency.
- `event-camera-capture`: adapters that produce timestamped RGBA frames. It does not know about event thresholds or GUI state.
- `event-camera` application: composition root, GUI, CLI and serialization boundary.

## Processing model

For each pixel, RGB is converted to luminance, exposure and gamma are applied, then log intensity is calculated. A configurable sensitivity transform and circular attention gain are applied. A positive/negative contrast change against the per-pixel reference produces ON/OFF. The reference is updated only at pixels that emitted an event.

Changing processing configuration resets the reference image. This avoids interpreting a manual gain/exposure/attention adjustment as scene motion.

## Control plane status

The headless service currently emits NDJSON event batches and accepts basic `get_config` and `set_config` commands over a local Unix-domain socket. This is an initial control surface, not yet a versioned SNN transport protocol. A later protocol revision should add explicit schema versioning, parameter ownership (manual/automatic), acknowledgements, source-state telemetry, and a high-throughput binary event transport. The GUI still owns an independent capture and processor instance; it does not attach to an already running service.

## GUI frame-rate control and telemetry (0.1.5)

The GUI target FPS is a processing-rate limit, not a request to change the monitor refresh rate and not a phase lock to the game's presentation clock. The capture adapter continues receiving frames at the rate offered by its backend. A one-frame latest-value queue replaces stale pending frames so processing samples the newest available image without building latency. The GUI reports the measured capture rate, processing rate, source timestamp interval between processed frames, processing duration, total captured frames, and queue-overwrite count. Capture timestamps are monotonic application-side acquisition timestamps; they are not hardware presentation timestamps.

## Processing hot-path optimization (0.1.6)

The processor caches its photometric lookup table and per-pixel spatial attention coefficients. The cache is rebuilt only when the frame dimensions or processing configuration change. This removes per-frame `powf` and Gaussian `exp` evaluation from the full-resolution pixel loop. Luminance is quantized to an 8-bit lookup index, introducing a small approximation compared with direct floating-point evaluation.

The attention visualization is applied while preparing the overlay buffer rather than in a separate full-frame traversal. Event and overlay pixels are written directly into RGBA byte buffers. GUI texture preparation no longer clones the selected full-resolution image before creating the egui image.

## Dedicated GUI processing worker (0.1.7)

The GUI capture path now has three independently scheduled stages:

1. The capture adapter continuously receives frames and publishes into a bounded one-frame latest-value queue.
2. `event-camera-processor` owns the `Processor`, applies the configured target-FPS cadence, and publishes completed `FrameResult` values through a bounded one-result queue. If the GUI falls behind, an older completed result is evicted rather than accumulating latency.
3. The egui thread polls for the newest completed result and performs texture preparation/upload. It no longer executes `Processor::process`.

Processing configuration and target-FPS changes are sent to the worker over a bounded command channel. The GUI reports processor execution time and texture preparation/upload time separately. This makes it possible to distinguish core computation cost from presentation cost. The processing FPS is measured from actual worker processing start times and is not inferred from GUI repaint frequency.

## Contrast accumulation and temporal estimation (0.1.8)

The per-pixel reference is now the last contrast-threshold crossing level, not the last sampled frame value. A frame-to-frame change that spans multiple thresholds emits multiple events; sub-threshold residual contrast is retained for the next frame. This avoids discarding contrast remainder at every input frame.

Because the source is frame-based, the true event time inside a frame interval is unknowable. Each threshold crossing receives a linearly interpolated estimate between the previous and current capture timestamps. `EventBatch.timestamps_estimated` is always true for this path. Events are globally sorted by estimated timestamp before serialization using an unstable key sort; events sharing the same estimated timestamp have no guaranteed relative order. These timestamps must not be treated as physical sensor timestamps or as recovered sub-frame motion ground truth.

To bound pathological bursts, configurable limits cap events per pixel and per frame. Defaults are 8 events per pixel and 250,000 events per frame; the GUI and JSON configuration expose both values. Further crossings are counted in `ProcessingStats.suppressed_events`, and the affected pixel reference is advanced to the current sample. This is an explicit safety mechanism and a known source of information loss under extreme contrast jumps. The limits are independent of input resolution and hardware model; operators can tune them for their workload.

The GUI worker's target-FPS schedule now advances from absolute deadlines. Processing duration is no longer added to every target interval. If a deadline is missed, the schedule skips forward rather than attempting catch-up processing.

The batch is bounded by both configured crossings per pixel per frame interval and configured events per frame. All crossings beyond either bound are counted in `suppressed_events`; the affected pixel reference advances to the current sample, so suppressed contrast is intentionally not replayed later. This protects the GUI and headless service from unbounded allocations but is a known lossy safety mechanism. The event image remains a per-pixel polarity visualization, not a count map: multiple events at one pixel are represented by one colored pixel.

`event_density` is the emitted event count divided by the number of image pixels (events/pixel/frame), not the fraction of pixels that were active. A pixel can emit multiple events in one frame interval. The GUI labels this unit explicitly. The rendered event image remains a binary per-pixel polarity view and therefore cannot show multiplicity or event ordering.

## Deterministic validation (0.1.10)

The core exports `run_validation(width, height)`. The application exposes it as `event-camera --validate`, with optional `--validation-width` and `--validation-height` parameters. It generates deterministic image sequences and sends them through the same `Processor` used by GUI and service modes. A separate mathematical oracle computes expected threshold crossings from the frame-based log-intensity model. Reports include event precision/recall, missing and extra events, coordinate/polarity matching, timestamp error, suppressed events, processing time and measured throughput.

The scenarios cover a static textured scene, global brightness increase/decrease, a moving vertical bar, sub-threshold accumulation, and alternating ON/OFF changes. This is a model-consistency and regression test, not a measurement of physical DVS accuracy: the oracle shares the same assumptions about frame sampling and linear interpolation. In particular, it cannot infer motion that occurred between captured frames.
