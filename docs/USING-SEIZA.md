# Using Seiza

Seiza is built for two jobs: moving quickly through real observing data and
getting trustworthy sky context when you ask for it. Image loading, stretching,
catalog access, and solving all stay on the Mac.

The screenshots in this guide show Seiza for Mac 0.4.0.

## Open one image or a directory

Choose **File > Open** and select a FITS, XISF, JPEG, PNG, or TIFF image. You can also
select a directory or drop a new image or directory onto an existing viewer
window.

Opening a directory includes supported images in its nested subdirectories.
Links to image files are supported; linked subdirectories are skipped. If a
file or subfolder cannot be read, the drawer shows **items skipped** with
details while retaining the readable images. Closing the window or replacing
its contents cancels discovery.

The thumbnail drawer's **Group by** control defaults to **Folder Path**, with
collapsible groups labeled by their relative paths. Choose **File Type** to group
by FITS, JPEG, PNG, TIFF, or XISF, **Filter** to group by astronomy filter names
detected in filenames, or **None** for a flat list. File type, filter, and flat
views show each image's parent path to distinguish repeated filenames.
The left and right arrow keys follow the displayed group order and
expand the next image's group when needed. Seiza remembers your grouping choice.

![The image browser grouping a sample capture session by nested folder paths](images/nested-directory-browser/folder-path.jpg)

Seiza caches thumbnails locally and preloads nearby entries, so
moving through a long sequence does not require each thumbnail to be decoded
again. Seiza reads directory entries away from the main thread, so a slow
network share does not freeze the app. A directory may mix FITS, XISF, and
ordinary raster images. The last
committed astronomy processing recipe carries forward as you move between
frames, so a stack
chosen for one exposure becomes the starting point for the next. Automatic
stages still measure every image independently. The stretch undo and redo
timeline follows the recipe through the directory, so moving to another frame
does not discard your recent adjustments.

Use **Edit > Copy Adjustments** (**Shift-Command-C**) and **Paste Adjustments**
(**Shift-Command-V**) to move the complete committed recipe between non-adjacent
frames or separate Seiza windows. The clipboard includes the stretch stack,
background correction, and deconvolution settings; pasting is one undoable edit.

![Seiza browsing 299 FITS frames with cached thumbnails and live stretch controls](images/seiza-directory-stretch.png)

The viewer starts each image fitted to the available window. Pinch around the
pointer to zoom, drag or scroll to pan, and press **Command-0** to fit again.

## Stack a directory

1. Choose **File → Stack Images…** or the toolbar's stack icon. Use **Add Frames**
   to import images, a folder, or a TXT/CSV image list. If a viewer collection
   is open, it is included automatically. At least two FITS/XISF lights are
   needed; raster images stay in the browser.
2. On **Stack**, keep **Fixed Reference** for repeated exposures of one field,
   or choose **Expanded Mosaic** for overlapping fields. All lights are already
   selected. Included calibration files are analyzed and matched automatically.
3. Choose **Stack…** and select an output. Calibration masters are built or
   reused automatically, then the lights are aligned and integrated. The saved
   linear FITS result opens in the viewer.

You do not need to visit every tab, start calibration analysis, build masters
separately, or approve the review. Wait for automatic matching to finish. If
calibration is incomplete, the default stops with an explanation; use Calibration
or Review to resolve it, or explicitly choose a different incomplete-light policy.

To build calibration masters without lights, choose **File → Build Calibration
Masters…**. See the [calibration guide](STACKING-CALIBRATION.md#build-masters-without-lights)
for frame selection and dependencies.

### Optional adjustments

**Stack** contains **Light Frames** if you want to exclude frames. **Calibration**
contains sources and matching settings; **Processing** contains alignment and
integration options; **Review** shows calibration evidence. These are settings
pages, not steps that must be completed in order.

The collection includes FITS and XISF images throughout the opened folder tree,
across all sidebar groups, including collapsed groups. It may contain calibration
frames alongside lights. Stack Images reads their header roles, offers only
lights in the frame list, and sends bias/dark/dark-flat/flat files to automatic
graded matching. Existing calibration masters are included under the native
master policy. Unknown frame types are offered as lights with an import note;
unreadable images and non-calibration masters are set aside with explanations.

The first selected light supplies the reference by default. Change it in
**Processing → Registration Reference**, or enable automatic reference selection
to score the current inputs when stacking starts. You do not need to choose a
reference to use the default path.

When filenames show two or more common filters such as L, R, G, B, Ha, OIII,
S/SII, or H-beta, Seiza splits them into separate outputs. Each group gets its
own reference and output file; files with no filter token stay in an Other group.
Turn **Split by filename filter** off on Stack if the guess is wrong. Names after
a `filter` token and unknown single-letter or uppercase tokens keep their label.

You can also choose:

- no, global, local, or local-background normalization;
- no sample rejection or delta-sigma rejection;
- registration error, drift, and overlap limits; and
- calibration from existing masters or built automatically.

In Processing, expand **Registration and processing** for additional controls.
The defaults are: similarity registration, equal frame weights, bilinear interpolation,
VNG demosaicing, normal Bayer integration, and no hot/dead pixel suppression.

- **Affine** registration adds shear and unequal scale. **Quadratic** can fit
  lens distortion. If too few stars match, the core keeps the similarity fit.
- **Local background** uses a global gain with tiled background offsets to
  reduce seams without fitting a separate local gain.
- **Inverse noise variance** gives noisier frames less weight. Its minimum and
  maximum weights bound that change; the reference has weight 1.
- **Lanczos-3** can keep stars sharper than bilinear interpolation, at more CPU
  cost and with possible ringing near bright edges.
- **MHC** demosaicing is sharper but can ring. **Bilinear** is faster and softer.
  **VNG** remains the default for even star colors.
- **Bayer drizzle** fills color channels from dithered photosites at the same
  output size. It needs enough well-dithered frames; it can lower SNR with too
  little coverage. Demosaicing still supplies registration and normalization.
- **Suppress hot and dead pixels** replaces isolated outliers after calibration
  and before demosaicing, with separate low and high sigma limits.
- **Learn sensor defects from dithered lights** finds pixels that stay hot or
  dead while the stars move between lights, then repairs them in every light
  before demosaicing and registration. Use it when you dithered but have no
  master dark. It needs at least three lights per stack, and is unavailable
  with a master dark or automatic calibration. It is off by default for a
  fixed reference and on for an expanded mosaic, where it is under
  **Registration and Canvas Limits**. Leave it off for undithered lights. Live
  stacking does not offer it.

**Remove transients after stacking** remains on by default. Progress now covers
all three rejection passes. The core caches prepared frames on disk where
supported; Bayer drizzle still rereads the sources. Allow space for that cache.

For calibration, either pick integrated bias, dark and flat masters, or use
**Calibration Files**. A mixed folder prepopulates its
calibration files; you can add more files or a separate library. Seiza grades,
groups and matches them to each light. You can inspect grades and matches in
Review, but no approval is required when calibration is complete. Masters are built in dependency order and cached for reuse. Flats and darks can
each use automatic grouping or all compatible inputs as one set. Incomplete
lights follow your **Stop**, **Keep** or **Exclude** choice. Fixed and expanded
canvases use the per-light assignments, including during transient removal.
See [graded calibration setup](STACKING-CALIBRATION.md) for the controls and
source/cache guarantees.

Calibration settings and review choices become saved defaults when stacking
starts. Cancel or close the setup to discard edits.

For a filter split, enter a base name, choose **Stack…**, and
choose an output folder. Seiza adds suffixes such as `-Ha` and `-OIII`. Without
a split, choose one FITS output file. Seiza shows the current frame and the
accepted and rejected counts while it works. You can cancel between frames.
When the work finishes, Seiza opens the saved 32-bit floating-point FITS results
in the same window. Each output stays linear and unstretched, ready for display
stretches or later work. While stacking, Seiza measures the accumulator's noise
at doubling depths; the completion summary reports the achieved noise reduction
against the square-root ideal, with a depth chart for a single stack.

## Stack a folder live

The same **Registration and processing** controls are available here. Turn on
**Choose reference automatically** to rank stable, compatible raw lights already
in the capture folder when starting a new stack. This stays off by default.
Saved sessions restore their original reference before any scoring runs.
If the folder is empty or candidates change during scoring, Seiza waits for
the first stable light. Files from another sensor/filter group, calibration
masters, and session files do not enter the candidate list.

Choose **File > Live Stack** to watch a capture folder while an imaging
session runs. Pick the folder where new exposures appear, choose stacking and
calibration settings, and click **Start Live Stack**. Seiza waits until each
FITS or XISF file has stopped changing, checks that it is a raw light frame,
and registers it into the stack. The first compatible light locks the image
dimensions and filter for the window; Seiza ignores frames for other filters,
so use one capture folder per simultaneous filter stack.

The live window shows a bounded autostretched preview, accepted, rejected, and
skipped counts, the active calibration, checkpoint health, and a depth chart of
measured relative SNR against the square-root ideal. **Save Snapshot** writes a
non-destructive FITS of the current accumulator without stopping ingestion.
**Finish and Save** writes the final 32-bit floating-point FITS stack and opens
it.

Live sessions checkpoint the exact native accumulator state. **Pause and Save**
makes the session resumable; closing the window checkpoints it too. Reopen the
live window on the same folder later and Seiza restores the newest matching
checkpoint, falling back to the previous complete generation after an
interrupted write. Calibration works like directory stacking: keep the
checkpoint's masters by choosing **None**, pick existing masters, or build them
from a raw library; a new selection applies atomically as a fresh calibration
epoch for future frames.

## Measure stars and sensor tilt

Click **Analyze** in the toolbar (or **Analyze Stars** in the inspector) to
measure stars in the linear FITS or XISF source. No plate solve or catalog is
needed, and nothing leaves the Mac. The inspector reports the star count,
average HFR and FWHM, background, noise, a corner-tilt percentage, a signed
field-curvature percentage, and a 3-by-3 cell grid with per-region medians.
Seiza withholds a verdict until every required region holds at least three
stars, and flags a verdict computed from sparse regions as low confidence.

After an analysis, the Overlays menu adds four layers: **Measured Stars**
(HFR-scaled ellipses with labels), **Sensor Tilt Grid** (the shaded 3-by-3
diagnostic), and the off-by-default **Parallelogram Tilt Diagram** and
**Triangle Tilt Diagram**. The parallelogram normalizes each corner against
the softest corner; the triangle normalizes each 120-degree sector against
the worst sector, with angle 0 pointing to the top of the image. The two
percentages differ by design: corner tilt comes from the four grid corners,
sector tilt from the triangle annulus. Exports and the image clipboard
composite whichever layers are visible. Compare several frames before
drawing conclusions: seeing, guiding, and wind can imitate optical tilt.

## Build an astronomy stretch

Click the **Stretch** toolbar button to open the compact editor. Stages run from
top to bottom and keep floating-point data between them; Seiza only makes an
8-bit display image after the final stage.

In the live stack editor you can:

- add another stage without closing the editor;
- select any existing stage and edit its method or parameters;
- move a stage earlier or later with the arrow controls;
- remove a stage with its × button;
- undo or redo committed stretch changes;
- copy and paste committed adjustments between images or windows;
- correct a smooth background gradient before the first stage, with a chosen
  model, mode, and amount; and
- open the same editor in a persistent, resizable utility panel with the
  pop-out button.

The toolbar, stretch panel, and **Edit > Undo Stretch / Redo Stretch** use the
same per-window history. Their enabled state stays synchronized as you edit or
move between directory frames, and the menu owns the standard **Command-Z** and
**Shift-Command-Z** shortcuts.

![A two-stage Generalized Hyperbolic and Linear stretch with background correction enabled](images/seiza-stretch-stack.png)

Automatic methods include Auto MTF and Percentile Asinh. Manual methods include
Linear, Asinh, Midtones Transfer, and Generalized Hyperbolic Stretch (GHS). GHS
can sample its symmetry point directly from the displayed image. Color FITS or XISF
data can use linked channels, independent channels, or luminance-preserving
color handling.

Edits are debounced and rendered away from the main thread. The responsive pass
uses enough pixels for the current zoom and Retina display, then immediately
refines the same draft at source resolution. Newer edits cancel obsolete queued
work. Once that refinement is ready, **Save Changes** commits it directly as one
undoable operation; **Cancel** returns to the committed image.

Background correction starts in **Automatic** mode, which compares conservative
polynomial surfaces on held-out background samples. You can instead choose a
fixed polynomial degree or a flexible radial-basis surface. Radial-basis fitting
can follow an irregular field, but it can also mistake real nebula or galaxy
detail for background. It stays out of automatic selection unless you turn it
on. Use **Subtract Gradient** for additive glow and **Correct Illumination** for
a multiplicative field response. **Amount** blends from the original image at
zero to the full correction at one.

Seiza also offers **Apply light deconvolution** in the same linear-processing
section. Enable it only when you have measured the FWHM of
unsaturated stars in source-image pixels. Seiza applies background correction
first, then conservative damped Richardson–Lucy restoration, then the display
stretch. The default four iterations and 35% amount are deliberately light;
larger values can amplify noise or draw dark rings around stars. The responsive
pass scales the PSF for its working resolution; its full-resolution refinement
uses the measured source-pixel value. Deconvolution never runs unless the toggle
is on.

## Read the image before and after stretching

Open the inspector with the right-sidebar toolbar button. For FITS and XISF images it
shows dimensions, encoding, full input statistics, the active stretch,
background removal, deconvolution settings, and paired histograms:

- **Input** is computed from normalized linear samples before stretching.
- **Display** is computed from the rendered display pixels after the complete
  stretch stack.

The plots suppress the visual dominance of clipped endpoint bins without
changing the recorded counts. This makes the useful distribution readable
while preserving the distinction between input data and display output.

Image headers can be filtered by keyword or value. **Copy Visible** writes the
filtered rows to the clipboard as plain `KEY = value` lines. After a solve, the
same inspector shows elapsed time, detected and matched star counts, WCS
quality, and overlay diagnostics.

## Inspect a flat

Select a flat in the browser and click the toolbar's **Inspect Flat** action to
open the right-hand **Inspector** and measure it. The inspector can also be
toggled with **⌥⌘I**. Flat inspection appears before image metadata and histograms.
Click **Inspect Flat** in the sidebar to measure the linear
source, independently of its display stretch. The sidebar reports median/channel
levels, clipped samples, response noise, detection depth, dust and vignetting
counts, and a coarse illumination map. Expand dust details for locations, shapes,
radii and depths; optional optical geometry adds distance estimates.

**Measurement settings** controls saturation (usually 65535 for 16-bit ADU or
1 for normalized samples), focal ratio, binned pixel size and obstruction.
Changing settings requires **Inspect Flat** again. A raw flat receives Seiza's
default single-frame grade and findings. Masters and preprocessed flats show
measurements without a raw-exposure grade. Group stability and association with
lights are reviewed separately in Stack Images.

## Solve only when you ask

Seiza does not solve while opening, browsing, stretching, or exporting an
image. Press **Solve** when you want a WCS solution and catalog context. The
inspector then reports the field center, pixel scale, match count, RMS error,
acquisition time, and overlay counts.

The inspector also has a **Solve Image** button while it shows **Not solved**.
After a successful solve, use **Export WCS…** there to write a header-only FITS
`.wcs` sidecar. The file contains the linear WCS and all fitted SIP terms, and
it leaves the source image unchanged.

![A solved North America and Pelican Nebula frame with catalog-colored outlines, named stars, WCS grid, histograms, and solve quality](images/seiza-solved-overlays.png)

Solving requires a local Seiza catalog directory. Open **Seiza Desktop > Settings**,
choose the standard package, and use **Download and Install Catalogs**. Setup
reports manifest, download, verification, installation, and completion
progress. Settings also reports the status and path of the star catalog, blind
index, deep-sky objects, transients, and minor bodies. See
[Catalogs and distance data](../README.md#catalogs-and-distance-data) for the data layout
and command-line equivalents.

## Choose the sky context you need

After a successful solve, the **Overlays** menu controls each layer without
rerunning the solver. Available layers include:

- named and field stars;
- individual deep-sky catalogs and object labels;
- detailed OpenNGC outlines;
- current and older transients;
- acquisition-time comets and asteroids;
- the RA/Dec grid and field center; and
- detected image stars.

![Seiza's overlay menu showing independently toggleable catalogs, outlines, stars, transients, Solar System bodies, grid, and field center](images/seiza-overlay-controls.png)

Catalog colors and outline styling match Seiza Server. Catalog association is
sky-coordinate context, not a claim that an object is visibly detected in the
pixels. Satellite overlays are not included yet.

## Export the result

Choose **File > Export** or press **Shift-Command-E**. Seiza writes PNG, JPEG,
or TIFF at the source image dimensions. PNG and TIFF default to 16 bits per
channel, with an 8-bit option; JPEG is always 8-bit. You can export the image by
itself or include the currently visible solve overlays without reducing a
16-bit export to 8-bit. A 16-bit export is rendered directly from the committed
full-precision processing stack even when a smaller live preview is on screen.

Choose **Edit > Copy Image** or press **Command-C** while the viewer has focus to
place the full source-resolution displayed image on the Mac clipboard as PNG and
TIFF. Visible solve overlays are composited exactly as they appear in the
viewer. If a live stretch refinement is still running, Seiza waits for its
full-resolution pass instead of copying the temporary bounded preview.

## Finder Quick Look

After installing Seiza, Finder shows stretched image thumbnails for `.fits`,
`.fit`, `.fts`, and `.xisf` files. Select one and press Space for a larger
preview. The bundled Quick Look extensions render both views without launching
the full viewer or opening solver catalogs.
