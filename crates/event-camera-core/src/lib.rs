mod processor;
mod validation;

pub use processor::{Event, EventBatch, EventPolarity, FrameResult, ProcessingConfig, Processor, ProcessingStats};
pub use validation::{run_validation, ValidationCaseReport, ValidationReport};
