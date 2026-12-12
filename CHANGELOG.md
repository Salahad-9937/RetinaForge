# Changelog

## 0.1.10

- Added a deterministic synthetic validation suite, accessible with `--validate`.
- Added generated scenarios for static textured input, global brightness increase/decrease, moving vertical bar, sub-threshold accumulation, and alternating ON/OFF changes.
- Added a mathematical reference model and event-level comparison by coordinate, polarity, and estimated timestamp.
- Validation reports expected/actual/matched/missing/extra events, precision, recall, timestamp error, suppressed events, processing time, and measured processing throughput.
- Added configurable validation frame dimensions; the suite does not depend on a particular capture resolution or hardware model.
- Explicitly labels the suite as frame-model consistency validation, not physical DVS accuracy.

## 0.1.9

- Added configurable event limits and replaced stable event sorting with unstable key sorting.

## 0.1.8

- Added multi-event threshold crossing, estimated timestamps, and event suppression telemetry.
