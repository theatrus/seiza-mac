# Local analysis observer patch

This source comes from [seiza-analysis 0.31.0 on crates.io](https://crates.io/crates/seiza-analysis/0.31.0),
published from [the Seiza 0.72.5 release commit](https://github.com/theatrus/seiza/tree/3406033a5e4c56fcd3cb65f381760b59469da13e/seiza-analysis).
The Apache 2.0 license is included.

The local changes to `src/lib.rs` add `analyze_with_progress`, progress counters
and cooperative cancellation checkpoints around the original calculation.
`analyze` calls the same routine with a no-op observer. The manifest uses the
Mac workspace's published dependencies, and the tests include the published
project analysis suite.

Checkpoints cover discovery, reading, detector measurement, registration and
sampling, and depth replay. A decoder, detector, or registrar finishes its
current operation before stopping. Rust drops temporary samples on return.

The Mac adapter provides the host callback ABI in
`Rust/seiza-mac-core/src/analysis.rs`. Remove this local override when upstream
offers an equivalent progress and cancellation API.

Only the project report adapter depends on this local crate. Frame review
uses the published seiza-analysis 0.32.0 through seiza-cabi 0.72.8.
