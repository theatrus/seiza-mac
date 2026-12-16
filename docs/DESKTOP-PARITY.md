# Seiza Desktop parity

[macOS 0.11.1](https://github.com/theatrus/seiza-mac/releases/tag/v0.11.1)
and [Windows 0.11.1](https://github.com/theatrus/seiza-win/releases/tag/v0.11.1)
ship Seiza Core and C ABI 0.72.5. Both offer HTML Analysis Reports, expanded
mosaic background matching and broad edge-gradient correction, Gaia DR4 solver
sets through G≤20, and local Denoise, Sharpen, and Star Removal. The Mac AI tools
run on Apple silicon. The universal app also supports Intel for viewing,
stacking, and other processing.

For the shared changelog, see the [desktop release notes](https://seiza.fyi/releases).

## Historical Windows parity follow-up, October 18, 2026

Reference: [Windows #66](https://github.com/theatrus/seiza-win/pull/66),
reviewed at `b3d57c249b823a010f93e99905cfdf462c1824ba`. It is an open Windows
proposal; the Mac implementations are native and independently validated.

| Capability | Mac work |
| --- | --- |
| Current core/API baseline | [#76](https://github.com/theatrus/seiza-mac/pull/76): published core/C ABI 0.39.0, full generated header and flat-quality review |
| Persistent RC-Astro command | [#82](https://github.com/theatrus/seiza-mac/pull/82): Settings, bookmark renewal and synchronization across Parallax windows |
| Median Anchor and Layered | [#83](https://github.com/theatrus/seiza-mac/pull/83): complete image recipe controls and selectable live previews |
| Concurrent filter sessions | This branch: recursive discovery, independent calibration/checkpoints/previews, pause all and selected finish |
| Windows #64 long folder labels | Already present in Mac: one-line middle truncation, separate count and full-path help |

#76 and #82 have reached main. #83 was merged into the former dependency
branch; #84 targets current main and carries those stretch changes together with
the independent filter sessions and overview. Layered defaults to linked color on Mac so mono data is valid;
RGB users can explicitly choose luminance-preserving color. Live preview changes
never alter accumulated linear FITS samples.

The published API now also supports measured flat-session response construction,
comparison and change maps. Those workflows still need dedicated Mac interaction
design and evidence handling; see [CALIBRATION-QUALITY.md](CALIBRATION-QUALITY.md).
This work does not silently select replacement flats or treat inconclusive dust
measurements as a passing result.


## Release review

Reviewed main from the published v0.8.6 tag through `28c843d`, plus the complete
#84 integration against that main revision. The review covered native header and
registry dependencies, flat measurement/review and master reuse, RC-Astro setting
lifetimes, image recipe round trips, live preview isolation, filter discovery,
checkpoint ownership/recovery, output protection and shutdown.

Fixes include suppressing active/queued calibration reviews during pause/close,
keeping calibration errors out of automatic-reference fallback, and preserving
all per-frame findings in Copy Report for flat sets larger than 50 flagged frames.
The stop/retry regressions were run against the original code and failed in the
expected ways, then passed with the fixes. See #84 for final validation.
