# Mosaic stacking and GPU performance

Expanded mosaics use Seiza's shared native stacking implementation. The normal
path needs no plate-solving or sky-panel analysis.

## Stack selected lights on an expanding canvas

1. Open images, a directory, or a TXT/CSV image list and choose **File → Stack Images…**.
   To start without open images, choose **Mosaic…** on the opening screen, then
   **Add Frames**; **Expanded Mosaic** is already selected.
2. On **Stack**, choose **Stacking Mode → Expanded Mosaic**. All lights are
   selected, and included calibration is matched automatically.
3. Choose **Stack…** and an output destination. Frame selection, filter splitting
   and calibration settings are optional adjustments. The canvas memory ceiling
   is under **Processing → Registration and Canvas Limits** if it needs changing.


Each output registers its selected lights onto one expanding canvas. Inputs can
come from different folders; overlapping panels can connect through other panels.
No sky-panel analysis or pre-solving catalogs are required for this workflow.
Native star registration decides which lights join, and disconnected images may
be rejected. Filter splitting creates one output for each filter; by default
they are planned on [one shared canvas](#one-canvas-for-every-filter).
There is no 512-light selection cap; canvas size and available resources still
bound what can be processed.

## One canvas for every filter

On **Stack**, choose **Expanded Mosaic**. **Put every filter on one canvas**
starts on. With two or more filter outputs, Seiza plans one canvas from the
lights of every filter and stacks each filter onto it. The outputs have the
same dimensions and pixel positions, so you can combine them into a color
image without registering them to each other.

- Seiza registers the lights of all filters together. A panel that one filter
  covers thinly can connect through another filter's exposures. To match in
  brightness, a filter's lights must still overlap one another.
- Each filter uses only its own lights, calibration masters and brightness
  reference. Nothing is blended between filters.
- The filter whose light anchors the canvas is stacked first. Results stay in
  the listed order.
- Planning reads every light once more than separate canvases do.
- A filter that covers only part of the mosaic gets the full canvas, blank
  where it has no exposures.
- A filter gets its own canvas when fewer than half of its lights fit the
  shared one. Every filter does when the shared canvas exceeds the memory
  limit, no anchor connects to another light, or the selection mixes mono and
  color lights. The completion sheet says so.
- A light that Seiza cannot read normally stops the batch before it writes the
  first output of that canvas. Outputs already written stay saved.
- Stacks on a shared canvas accumulate in main memory. The GPU still detects
  stars, resamples and integrates.

With **Group by sky position**, outputs share a canvas when their lights
connect through the selected panels of any filter. Without it, Seiza treats
the selected lights as one mosaic. Turn the option off to give each filter its
own canvas. Automatic calibration always does, because the core's shared
planner takes one set of masters for each filter.

### The anchor check

Every other light registers to the anchor, directly or through panels that
already joined. If the camera was refitted at a different angle before the
newest light, that light may match its own panel but not the next one. Every
panel reachable only through the next one is then left out.

Before stacking, Seiza plans the mosaic with the default or scored anchor and
counts the lights that do not fit. When more than a tenth are left out (and at
least three, or over a third of a small set), it tries up to three others:

- for one output, lights from the middle and the quarters of the capture-time
  order;
- for a shared canvas, the first lights of the next two filters, then a light
  from the middle of a filter.

Another anchor replaces the default only when it places at least a tenth more
of the lights. Selections of more than 96 lights are first tried on a sample
of about 32. The completion sheet names a replaced anchor and says why.

Seiza never replaces a reference you pick in **Processing**, or the central
panel of prestacked panels. The completion sheet also says so when more than a
tenth of an output's lights were not stacked, with the most common reason.

## Optional sky-panel analysis

This is a selection aid for reviewing pointings and separating disconnected sky
fields before stacking. It is independent of the chosen stacking mode.

1. Expand **Sky Panels** and turn on **Group by sky position**.
2. Select at least two lights and click **Analyze Panels**.
   Install the standard solving catalogs in Settings first.
3. Under **Select panels to include**, select whole panels or expand them to
   select individual exposures. The first sky field is selected initially;
   other fields are available but unchecked. Calibration frames, masters,
   failed solves and unconfirmed coordinates appear under **Excluded**.
4. Review the selected-light/output summary, filter splitting, calibration and
   stack options, then choose **Stack…**. Every output needs
   at least two lights. Multiple outputs use a folder and base name with unique
   field/region/filter suffixes.

**Select All** selects only successfully analyzed lights once an analysis exists.
To analyze previously excluded or unselected files, turn automatic grouping off,
select the files, turn it back on and solve again. A cancelled analysis keeps
its prior result and selection. Cancellation waits for the current solve to
return; footprint comparison checks cancellation between batches.
Larger selections use smaller row batches to keep cancellation responsive.
The full footprint matrix and pair comparisons grow quadratically with the number
of successfully solved lights, so large selections need more time and memory.

The app compares footprints through the published native TAN/SIP transforms,
including rotation, RA wrap and polar fields. At least 85% mutual footprint
coverage groups repeated pointings into a panel; at least 5% connects panels
into a sky field. Complete-link repeat clustering prevents a chain of dithers
from swallowing a whole mosaic. Removing a bridge splits disconnected outputs.
Connectivity is recomputed separately for each selected filter, so another
filter cannot supply a bridge for that output. Field labels stay stable when
other fields are deselected.

This grouping selects inputs. Native star registration still determines which
lights can be integrated. Sources are checked for size, modification time and
file identity before using solved selections; solve again if a source changes.
Outputs cannot replace any original input, including unselected or excluded
files, calibration masters or a shared alignment image.

Automatic calibration can grade a library, match each light independently, and
build/reuse its native master recipes. One mosaic output can use several
calibration sessions. Expanded canvas planning and integration receive the same
per-light assignments, including when lights alternate between sessions. See
[graded calibration setup](STACKING-CALIBRATION.md) for review and global/per-rig
settings. Flat responses and requested pair comparisons feed Seiza's measured groups
and change boundaries automatically. Flats and darks can independently use
automatic association or one compatible supplied set. Light-background evidence,
correction maps and manual group choices remain outside this setup.

## Choose canvas and memory

**Fixed Reference** retains the reference grid. An optional shared alignment
image puts filter stacks onto one common fixed grid while each channel retains
its own brightness scale.

**Expanded Mosaic** plans bounds from the full selected light list and retains
panel edges. The first ordered light anchors geometry and brightness, unless
[the anchor check](#the-anchor-check) replaces it. Automatic
reference selection can choose the anchor. The planner starts empty, so every
light, including the anchor, is integrated exactly once. Results report canvas
size, native planning notes and any measured lens correction.

Import prestacked **Master Light** panels together in a separate stack. Seiza
keeps them separate from raw light and calibration imports. A batch of solved
panels suggests a central reference when every panel has sky coordinates. You
can select a different reference in Stack.

**Automatic Canvas Memory Limit** estimates available RAM before each mosaic
from free and inactive pages. It reserves 25% and budgets about 40 bytes per
sample, up to 1,024 million samples. Filters that share a canvas budget 60
bytes per sample. Each pixel uses one sample per channel.
To enter a ceiling manually, turn off the automatic limit under
**Registration and Canvas Limits**. The planner rejects a canvas beyond the
ceiling before writing the output.

The initial minimum overlap is 60% for fixed grids and 5% for expanded canvases.
Editing the overlap explicitly preserves that value across canvas switches.
Expanded canvases cannot use local normalization, Bayer drizzle or a shared fixed alignment image.
Choose local-background, global, or no normalization for expanded mosaics.
Live acquisition uses a fixed canvas. Filter mosaics share a grid for RGB only
through [one shared canvas](#one-canvas-for-every-filter). No new binned or drizzle reintegration controls are
introduced.

## Inspect coverage and alignment

The completion sheet shows a map of how many accepted inputs contributed to
each pixel in the final mosaic, including when backgrounds were matched during
final integration. Each prestacked master counts as one input. The legend gives
the share of the full canvas in each depth category, including empty pixels.
The map uses the most frequent category in each tile. The statistics use all
full-resolution pixels.

Overlap measures the share of covered pixels with at least two contributing
inputs. Mean depth also uses covered pixels. For color data, Seiza counts the
least-covered channel at each pixel. Registration RMS summarizes star matches
for accepted inputs after the anchor.

Expand **Details** for the input with the highest registration RMS, canvas
dimensions, processing notes, and the estimated seam step when available. The
seam estimate samples linear brightness on either side of positive-depth
boundaries, subtracts a local linear gradient, and reports the median absolute
step. Sky structure, noise, and rejection can affect this estimate. Seams at
constant depth are outside its sampling.

When a panel starts with fewer than 30 matched star pairs, Seiza can retry
the shared lens fit once with another exposure of that pointing. The anchor
stays fixed. The replacement must have more detected stars and pass the
same fit checks. The planning notes name both exposures. If the fit still
fails, Seiza keeps the original plan without the shared correction.

Expand **Lens fit by sensor region** under **Details** when Core
supplies regional statistics. The nine cells follow detector storage order.
In each cell, a panel start needs 12 or more retained star pairs to qualify.
The app shows how many panel starts qualify, the highest RMS among them in
native anchor pixels, and the pair count for that measurement. A highlighted
cell reached 1 pixel RMS. This is a visual cue and does not reject a frame.

**No data** means no panel qualified in that cell. This often happens near
the center when only the edges overlap. The grid describes the fitted stars,
so it cannot establish alignment in unmeasured areas or identify missing
sky coverage. Older Core builds and reopened contexts omit the grid.

## Use GPU for stacking

**Seiza Desktop → Settings → Stacking performance → Use GPU for stacking** persists
across application restarts and defaults to on. Automatic mode uses available
native GPU operations, with CPU fallback for small frames and unsupported
operations. Turning it off sends `gpu.enabled=false` for new directory and live
stacks, including native cosmetic processing and final reintegration. GPU and
CPU results can differ slightly; automatic mode does not promise a speedup for
every image or device.

Each run captures its policy when it starts. Changing Settings does not alter an
active accumulator. A compatible resumed live stack applies the current GPU mode
and planning budget through the native resume API, retaining frame history,
registration and rejection state. The next checkpoint records the updated
policy. GPU policy alone does not invalidate a checkpoint; other processing
options still must match. A checkpoint does not require its original reference
file merely to restore the accumulator.

The **GPU planning budget (MiB)** is persistent. `0` selects automatic planning;
positive values through 1048576 are a soft device-memory planning budget. This
can keep work on the CPU when GPU memory is insufficient; it is not a process
memory limit. Every filter, including filters discovered later, inherits its
run's captured mode and budget.

The Mac viewer renders through CPU-backed CGImages, so the Windows-specific
Win2D virtual-bitmap implementation is unnecessary. Full-resolution 8/16-bit
renders wider than 20000 pixels are covered by integration tests, and the
viewer can fit images at zoom levels below 1%.

## Port validation

The original PR #70 port was validated with catalog-star procedural mosaics
(1211 × 609, four accepted frames, source hashes unchanged). Current automated
coverage also exercises published expanded planning, sample ceilings,
checkpoint resume with changed GPU mode and budget, and multi-filter resume
after removing the source images. Small procedural fixtures do not demonstrate
device GPU execution or performance.
