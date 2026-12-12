# Contributing

1. Keep processing logic independent from capture and GUI crates.
2. Keep source-specific code behind the capture boundary.
3. Add unit tests for event-generation and configuration behavior.
4. Run `cargo fmt --all`, `cargo clippy --workspace --all-targets -- -D warnings`, and `cargo test --workspace` before submitting changes.
5. Do not add a mandatory dependency on any SNN implementation or desktop environment.
