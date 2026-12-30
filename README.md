# Seiza Desktop for Mac

**A native Mac workspace for astronomy images, stacking, and parallax video.**

Open one image or a whole night of captures. Step through them instantly. Stretch
FITS or XISF data, inspect headers, plate-solve a frame, and see the stars and deep-sky
objects in it. Turn a finished image into a camera tour with depth, motion, and
titles. Image processing and video encoding run locally; optional online
stellar-distance lookup sends sky coordinates to astronomical catalogues.

[**Download Seiza Desktop for Mac 0.11.7**](https://github.com/theatrus/seiza-mac/releases/download/v0.11.7/Seiza-0.11.7-universal.dmg) · [Release notes and other downloads](https://github.com/theatrus/seiza-mac/releases/latest)

[Seiza Desktop website](https://seiza.fyi/#desktop-downloads) · [Desktop release notes](https://seiza.fyi/releases) · [Core, CLI, and libraries](https://github.com/theatrus/seiza) ·
[Seiza Desktop for Windows](https://github.com/theatrus/seiza-win) ·
[FITS and XISF for Photoshop](https://github.com/theatrus/xisf-photoshop)

Requires macOS 15 or newer on Apple silicon or Intel. The AI models run on Apple silicon. See [Homebrew installation](#download).

## Features

- **[Image viewing and folder review](#image-viewing-and-folder-review)** — Browse FITS, XISF, and common raster images with cached thumbnails, live stretches, headers, and image statistics.
- **[Frame analysis](#star-and-tilt-measurement)** — Measure star quality and sensor tilt. Run an HTML analysis report on an open collection to compare frames, noise, and integration depth.
- **[Plate solving and sky overlays](#plate-solving-and-sky-overlays)** — Solve locally, draw WCS grids and catalog labels, and export WCS. Choose a Gaia DR4 solver catalog and download offline parallax distances in Settings.
- **[Calibrated stacking and mosaics](#directory-and-live-stacking)** — Build or reuse calibration masters, stack a folder or watch it live, and combine expanded mosaics. Match backgrounds across overlapping panels and optionally correct broad edge gradients.
- **[Linear image processing](#ai-models)** — Preview sharpening, star removal, and noise reduction on a selected rectangle. [Save individual layers or a set of aligned FITS files](#save-linear-fits-outputs).
- **[Color Tools](#color-tools)** — Compose HOO or SHO color, review continuum fits, and extract or restore RGB stars.
- **[Parallax videos and tours](#parallax-videos-and-tours)** — Build an editable camera tour from aligned starless and stars images. Use offline distances and export H.264 or HEVC video with a supported encoder.
- **[Image export and Finder integration](#image-export-and-finder-integration)** — Export full-size images and overlays. View FITS and XISF thumbnails and previews in Finder.

## Stack a night of captures

1. Choose **File → Stack Images…**, then **Add Frames** to import images,
   a folder, or a TXT/CSV image list. An open viewer collection is included
   automatically. Folders can contain both lights and calibration. For a mosaic,
   you can instead choose **Mosaic…** on the opening screen; it opens the same
   window with **Expanded Mosaic** selected.
2. On **Stack**, keep **Fixed Reference** for one field or choose
   **Expanded Mosaic** for overlapping fields. Lights are selected and
   included calibration is matched automatically. In an expanded mosaic, filter
   outputs share [one canvas](docs/MOSAIC-STACKING.md#one-canvas-for-every-filter)
   and line up pixel for pixel. When calibration files are matched automatically,
   each filter still has its own canvas.
3. Choose **Stack…**, pick where to save, and start. Seiza builds or reuses the
   calibration masters, aligns and combines the lights, and opens the saved
   linear FITS result. If lights are split by filter, choose an output folder.

You can stay on the **Stack** tab. Frame selection, calibration settings,
processing controls and match review are optional adjustments, not a checklist.
If calibration is incomplete, the default stops and explains what needs attention.
Plate solving and sky-panel analysis are optional, including for mosaics.

![The Stack tab shows selected lights, automatic calibration and the Stack action](docs/images/stacking-calibration/direct-stack.jpg)

## New in 0.11.7

Preview sharpening and star removal in a rectangle, switch layers, and
[choose which FITS files to save](#save-linear-fits-outputs). These tools
share the [Processing editor](#sharpen-and-star-removal) with noise reduction
on Apple silicon. See the [0.11.7 release notes](docs/releases/v0.11.7.md).

## New in 0.11.6

Expanded mosaics put every filter on one canvas, so the outputs line up pixel
for pixel. Seiza also checks the light that anchors a mosaic, and tries others
when it leaves many lights out. See the [0.11.6 release notes](docs/releases/v0.11.6.md).

## New in 0.11.5

The opening screen has a **Mosaic…** button. It opens Stack Images with
**Expanded Mosaic** selected. See the [0.11.5 release notes](docs/releases/v0.11.5.md).

## New in 0.11.3

Expanded mosaics can retry the lens fit with a stronger exposure of the same
panel. Open **Lens fit by sensor region** under **Details** to see where
overlapping stars constrain the fit. See the [0.11.3 release notes](docs/releases/v0.11.3.md).

## New in 0.11.2

Under **Stack → Light Frames**, choose **Review frame quality** to compare the
selected raw lights. Enter a filter for untagged lights only if they share one.
Review uses the filter in the image header first, then the filename and finally
your fallback. With sky grouping enabled, it uses verified panels for repeat
pointings and ignores panel assignments for files changed since solving.

Inspect the warnings and measurements. Choose **Select flagged** or check
individual rows, then **Exclude selected** to leave them out of this stack.
Closing or canceling keeps your original selection. **Select All** restores
the lights. See the [0.11.2 release notes](docs/releases/v0.11.2.md).

## New in 0.11.1

Expanded mosaics can match backgrounds across overlaps and correct broad edge
gradients. Both controls are on the **Stack** tab and start enabled for new
expanded mosaics. See the [0.11.1 release notes](docs/releases/v0.11.1.md).

## New in 0.11.0

Added full-image sharpening and star removal with aligned FITS layers. See the
[AI model workflows](#ai-models) and [0.11.0 release notes](docs/releases/v0.11.0.md).

## New in 0.10.7

Seiza 0.72.3 preserves the input frame dimensions in saved expanded mosaics.
Reopening a stack made with this version keeps the same panel grouping for
background matching. See the [0.10.7 release notes](docs/releases/v0.10.7.md).

## New in 0.10.6

The expanded mosaic completion sheet shows a coverage map, canvas fill,
overlap, integration depth, and registration RMS. Open **Details** to see the
input with the highest RMS and the estimated seam step when available.
See the [0.10.6 release notes](docs/releases/v0.10.6.md).

## New in 0.10.5

Choose **Analysis Report** to save an HTML summary of star measurements and
integration depth for your open FITS/XISF collection. Expanded mosaics can match
backgrounds across overlaps during final integration and choose a stable central
reference for solved prestacked panels. See the [0.10.5 release notes](docs/releases/v0.10.5.md).

## New in 0.10.4

Seiza 0.72.1 improves wide-field mosaic alignment and star detection. The viewer
opens larger mosaics, keeps solve labels legible as you zoom, and offers Gaia DR4
catalog sets. On supported Apple silicon Macs, noise reduction can use the GPU
and Neural Engine together. See the [0.10.4 release notes](docs/releases/v0.10.4.md).

## StarXTerminator works with a standard RC-Astro install in 0.10.2

Seiza 0.10.1 left the App Sandbox so Parallax videos could run your own
licensed `rc-astro`, but **Settings → Star separation** still could not remember
the copy RC-Astro installs by default and showed "Could not open() the item".
0.10.2 remembers it, so StarXTerminator splits stars for Parallax videos. If
0.10.1 did not save your choice, choose `rc-astro` again. This release also
moves to Seiza 0.61.0.

Seiza 0.10.1 runs outside the App Sandbox. It is still signed and notarized,
and its Quick Look and thumbnail extensions stay sandboxed. On first launch it
brings your settings, calibration masters, live stacks, catalogs and AI models
out of the old sandbox folder.

## AI Models

On Apple silicon, open a linear FITS or XISF image and choose **Processing**.
Seiza downloads each model on first use and runs it locally.

### Sharpen and Star Removal

1. Turn on **AI Sharpen**, **AI Star Removal**, or both.
2. Choose **Selected Rectangle** under **Preview** and drag over the area you
   want to inspect. Choose **Full Image** to see the result across the field.
3. With Star Removal on, switch **Output** between **Starless**, **Stars**,
   **Diffraction Spikes**, and **Galaxies**. Outside the rectangle, you see
   the image that went into Star Removal.

<img src="docs/images/processing/preview-controls.png" width="430" alt="Processing with AI Star Removal enabled, Stars selected as the output and a rectangle drawn over the preview">

You can [export FITS files](#save-linear-fits-outputs) directly from the preview.
**Save Changes** applies the settings to the whole image and writes a recipe
beside the source. **Cancel** restores your previous view.

- **AI Sharpen** measures stars across the field and processes the tiles
  needed for the selection. Use the model defaults or adjust **Star width**
  and **Detail width**.
- Stars and Diffraction Spikes previews skip distant tiles. Starless and
  Galaxies previews also skip them with **Keep galaxies** at 100%. Separating
  galaxies needs the full field to trace connected structures and measure
  the sky around them.
- With multiple steps enabled, Seiza sharpens the whole field before star
  removal so the star fit sees a consistent image. Noise reduction applies
  to the selected layer.

**Keep halos** and **Keep galaxies** move signal back into the starless image
as you increase them. The controls start at zero for a full split. With an image
plate solution, select **Gaia DR4 Solver G≤20** in catalog settings for more
faint stars and use the installed object catalog for galaxy separation.

See the [model guide](https://seiza.fyi/models) for before-and-after examples.

### Save linear FITS outputs

**Save Linear AI FITS** saves the current result before display adjustments.
Even with a rectangle selected, the saved FITS covers the whole image.

When more than one output is available, **Save Outputs…** lets you choose
which files to keep. With **AI Star Removal** on, all four layers start
checked. Sharpened and denoised files appear when you enable those steps.

<img src="docs/images/processing/linear-fits-outputs.png" width="284" alt="Linear FITS Outputs with all four Star Removal layers selected and the optional Sharpened and Denoised files unchecked">

- **Sharpened** saves the image before star removal.
- The four Star Removal layers are aligned and saved before noise reduction.
  Together they reconstruct the image that went into Star Removal.
- **Denoised** saves the noise-reduced version of the layer selected under
  **Output**. You can save it without also saving that layer separately.

For a parallax tour, leave only **Starless** and **Stars** checked. Click
**Choose Folder…** to save the pair in a new folder, then **Open Outputs**
to view them. With one box checked, **Save…** lets you name the file.
Exporting leaves the source and any saved recipe untouched.

Seiza caches up to 12 full results across launches, with a 4 GiB disk limit.

### AI noise reduction

Turn on **AI Noise Reduction** in **Processing**. The app includes ONNX Runtime. Intel Macs retain the viewer, stacker, and other processing tools.

- Drag a rectangle in the preview or choose **Full Image**. Adjust grain, mottle, and noise scale. Changing the strengths reuses cached inference. The outline affects only the editor.
- **Save Changes** applies the recipe to the whole image. Image export and parallax use the same processing. **Save Linear AI FITS…** exports denoised linear samples before gradient correction, deconvolution, or stretching.
- **Model and device** provides model downloads, updates, local bundle import, device, precision, and tile size. The runtime and models process images on your Mac.
- Only **Save Changes** writes a recipe beside the source, for example `M31.xisf.seiza.json`. Opening, previewing, cancelling, pasting, undoing, redoing, and exporting leave the saved recipe untouched. Choose **Save Changes** again to remember subsequent edits.
- Keep the recipe with the image when moving or renaming it. Reopening restores AI, gradient correction, deconvolution, ordered stretches, and color handling. If the recipe cannot be applied, Seiza opens with default processing and leaves the saved file intact.

## Stacking workflows from 0.9.2

Start from the welcome window, the File menu, or any viewer. Add frames
directly to setup without opening them in the viewer first. Existing frame
selections are preserved when adding another source.

Choose **File → Build Calibration Masters…** to integrate raw bias, dark,
dark flat, or flat frames without lights. Select one compatible set and supply
a master bias or matching master dark flat when building flats. This is useful
for preparing reusable masters; Stack Images still builds them automatically
when matching raw calibration files.

Uses the published [Seiza 0.50](https://github.com/theatrus/seiza/releases/tag/v0.50.0)
core, including improved dark integration and updated FITS/XISF validation.

## Calibration features from 0.9.0

Build calibrated stacks from a whole night of captures, with shared Seiza grading,
automatic grouping and per-light matching in fixed-reference and expanded mosaics.

- Open a folder containing lights and calibration frames. Stack Images reads
  their FITS/XISF frame types and puts calibration files into the library. You
  can still choose separate light and calibration folders or add individual files.
- **Automatic** for flats and darks, or independently choose
  **All Compatible Frames** for eligible compatible frames. Review grades, light
  matches, flat groups and master recipes before stacking; masters are built or
  reused when processing starts.
- Tune matching and grading globally or per rig. Review exclusions and overrides,
  and choose how to handle lights with incomplete calibration. Settings remain
  drafts until stacking starts.
- Inspect a flat in the sidebar for channel levels, clipping, noise, dust and
  vignetting, using linear source measurements.
- Use the resizable **Stack / Calibration / Processing / Review** setup window.
  Review sections use a segmented control; thumbnails stay active while setup is
  idle, and processing failures remain visible.
- Uses published **Seiza/C ABI 0.48.0**, including shared header I/O that preserves
  FITS commentary and native XISF/PixInsight WCS.

See the [graded calibration guide](docs/STACKING-CALIBRATION.md) for the settings,
matching rules and current limits. Live folder stacking retains its existing
calibration workflow.

![Review calibration grades and per-light matches before stacking](docs/images/stacking-calibration/review.png)

![Inspect a flat from the image sidebar](docs/images/stacking-calibration/flat-inspector.png)

## Color Tools

Choose **File → Color Tools…** to work with aligned, prepared mono or RGB
FITS/XISF images. Compose HOO or SHO palettes, analyze and review stellar
continuum coefficients, build signed linear subtraction previews, or extract
and restore RGB star layers. Prepared display stars can be restored without a
second stretch.

Build and review a float preview before saving FITS or XISF. Saving uses the
reviewed samples and protects original inputs, masks and plans. Display
products retain their transfer tags and reopen with **No Stretch** in the
viewer, Finder thumbnails and Quick Look.

Inputs must share a registered grid and the required linear/display scale.
Automatic continuum fits need producer saturation ceilings or clipping masks;
a skipped fit never falls back to manual weights. See the
[Color Tools guide](docs/COLOR-TOOLS.md) for source requirements, optional
processing and exact-source plan replay.

## Parallax videos and tours

Turn a finished image into a **parallax video**: nearby stars move past distant
ones as the camera travels toward a nebula or across the field. Seiza combines
your starless and stars layers with catalog distances to give the scene depth.
Generate a tour of the objects in your image, or choose the stops yourself.

Watch examples made with Seiza's parallax engine. Click either preview to play
the video in your browser:

| [Watch the seiza.fyi demo](https://seiza.fyi/media/parallax-tour.mp4) | [Watch the Iris Nebula tour](https://theatr.us/gallery/_video/astrobin/iris-nebula/288w86) |
| --- | --- |
| [![Preview of the parallax video featured on seiza.fyi](https://seiza.fyi/media/parallax-tour.jpg)](https://seiza.fyi/media/parallax-tour.mp4) | [![Preview of the Iris Nebula parallax tour on theatr.us](https://theatr.us/gallery/_image/astrobin/iris-nebula/288w86/medium)](https://theatr.us/gallery/_video/astrobin/iris-nebula/288w86) |

Examples from [seiza.fyi](https://seiza.fyi/#parallax-video) and
[Yann Ramin's Iris Nebula gallery on theatr.us](https://theatr.us/gallery/astrobin/iris-nebula).
Browse more astrophotography in the [Astrobin gallery](https://theatr.us/gallery/astrobin).

### Edit the journey in a native Mac workspace

Choose **File → Parallax Video…** to open the video workspace. Each stop has its
own destination, travel time, hold, zoom, pan, roll, spin, and forward push.
Add fading titles, keep the camera gliding through holds, and make the tour loop.
Scrub the preview while you edit; camera changes reuse the prepared scene.
After **Prepare Preview**, generated tours use the scene's depth planes and
distance overrides. Each stop can follow the scene's depth or use an explicit
distance, which is preserved when saving and loading tours.

![Seiza's parallax workspace showing an Iris Nebula preview, editable tour stops, and controls for dolly, pan, roll, a full spin, and forward push](docs/images/seiza-parallax-tour.jpg)

Export a silent MP4 in **H.264 or HEVC** with the Mac's native video encoder.
Choose 720p through 4K presets, portrait or landscape, or custom dimensions.
Use **Show Whole Image** to retain the complete photograph with black space
beside it, or **Match image shape** for a square or tall video without cropping
its edges. Draw a crop in Source when you want to film a particular region.
Save and load tour itineraries as JSON to revisit the route later.

In **Source → Stars and dust**, choose a dust map painted white where dust is
opaque. Export the current map, edit it in an image editor, and reload it without
preparing the scene again. Reset returns to dust estimated from the stars.

Turn on **Source → Depth planes** to move catalogued nebulae at distances of
their own, and dust clouds in front of the nebula, on planes of their own. Dark
nebulae move with the dust they lie in. The section lists the planes found, and
a plane named after a catalogued object takes a distance of your own.
**Object distances** also accepts other catalogue names, including large objects
left on the background. **Custom depth planes** imports painted masks with
names and distances, with controls to replace, reload or remove each mask.

### Make a parallax tour

1. **Open your finished image** and choose **File → Parallax Video…** or the
   film toolbar button. In **Source**, import matching, stretched starless and
   unscreened stars PNG/TIFF layers. Matching alignment is enabled by default. An installed,
   licensed StarXTerminator CLI is also supported.
2. **Give the scene depth.** Download solving catalogues and **Offline parallax**
   data in Settings. The Source inspector also offers the offline distance
   download. Online distance lookup is optional; fields without background
   distance data can use a manual distance.
3. **Plan the camera move.** Click **Prepare Preview** to build the scene, then
   choose Fly In or generate a tour in **Camera** using that scene's depths.
   Review the candidate, click **Apply Tour**, then edit the stops, motion, titles,
   and looping. Camera edits update the preview without repeating star detection
   or distance lookup.
4. **Export the video.** Add annotations, a credit and logo, and title cards in
   **Labels**. In **Output**,
   choose dimensions, frame rate, H.264 or HEVC, and quality, then click
   **Export Video…**. Rendering and encoding run locally.

Pull back a target or custom point with its **Dolly** slider, and use **Zoom**
for finer framing. Pull-back moves toward the whole image while preserving the
opening shot and other stops. Aligned stars supply the solve for a starless
source; the Source inspector makes the solving choice explicit.

![A BigQ target pulled back toward whole-image framing](docs/images/parallax-framing/bigq-target-after-pullback.jpg)

![Seiza's Output inspector beside the Iris Nebula tour, with resolution presets, orientation, frame rate, codec, quality, and MP4 export controls](docs/images/seiza-parallax-output.jpg)

Use **Save…** and **Load…** in the Tour Stops strip to exchange JSON itineraries.
An itinerary saves the route, crop, and tour motion options; it does not include source
images, overall zoom, scene settings, labels, or export preferences. Full
video-project recovery remains planned. See the
[implementation scope and remaining work](docs/PARALLAX-VIDEO.md).

## Image viewing and folder review

Open a FITS, XISF, JPEG, PNG, or TIFF image, or a directory of mixed formats.
Directory browsing includes nested subfolders, with collapsible groups by
folder path, file type, or filename filter. Repeated filenames show their
parent paths, and unreadable locations have details in the browser.
Choose **File → Open Image List…** (⇧⌘O), use the welcome window's image-list
button, or drop a `.txt` or `.csv` list to browse images from several folders as
one collection. TXT accepts one path per line with optional surrounding quotes.
CSV accepts `path`, `filepath`, `file_path`, `file`, or `filename` column headers
(ignoring case and surrounding whitespace); headerless CSV uses the first column.
Quoted commas, escaped quotes, and PixInsight SubframeSelector settings before
the header are supported. Every listed image is included regardless of its
Approved flag. Absolute paths are accepted; relative paths resolve beside the
list file. For example:

```csv
path,rating
/Users/me/Astro/night1/light001.fits,5
"../night2/light,002.xisf",4
```

Duplicate images appear once. The browser reports missing, invalid, unsupported,
or unreadable entries with their list line numbers. Malformed CSV produces an
error without opening a partial collection. Lists open grouped by each image's
source folder, including folders with the same name under different parents.
Choose **Group by → None** to review in list order. When macOS requires access to
referenced images, choose their folders or a shared parent in the **Allow Access**
panel; cancel to skip images
that remain unreadable. This opens only the listed images, without scanning the
authorized folders. Lists inside a browsed folder are not imported automatically.

Drop a new file onto a viewer to replace its image. Move through hundreds of
frames with the arrow keys and thumbnail drawer; local caching and nearby-image
preloading keep review responsive, including on network folders.

Seiza renders mono, planar RGB, and Bayer/OSC data through the full-precision
core. A quick, zoom-aware preview appears first, followed by a source-resolution
render. Filtered reductions limit aliasing while source pixels stay crisp at
1:1 and higher zoom. Fit, zoom, and pan around the pointer, inspect the input
and display histograms, and search or copy image headers.

![Seiza browsing a 299-frame FITS directory while editing a live stretch](docs/images/seiza-directory-stretch.png)

[Read the practical guide to browsing and inspecting images.](docs/USING-SEIZA.md#open-one-image-or-a-directory)

## Stretch and image processing

Add, remove, reorder, and edit automatic or manual stretch stages while viewing
the result. Pick GHS symmetry points from the image, choose linked,
per-channel, or luminance-preserving color, copy adjustments between images,
and undo or redo each change. Stretch controls can detach into a persistent
panel while you browse a directory.

Correct backgrounds with automatic, polynomial, or radial-basis gradient models
on linear mono or color data. Choose additive subtraction or multiplicative
illumination correction and inspect changes through the live preview. Optional
damped Richardson–Lucy deconvolution provides controls for stellar FWHM,
strength, noise, and ringing.

[Learn how to build a processing recipe.](docs/USING-SEIZA.md#build-an-astronomy-stretch)

## Directory and live stacking

### Batch stacking options

The [short stacking path](#stack-a-night-of-captures) uses the current defaults.
Change options only when the data calls for it:

- **Stack**: leave out individual lights, change filename-filter splitting, or
  choose an expanded mosaic. All lights are included initially.
- **Calibration**: add a separate calibration folder or individual files, select
  existing masters, tune grading/matching per rig, or change the policy for
  incomplete lights. Included calibration frames are analyzed automatically;
  matched masters are built when stacking starts.
- **Processing**: choose a different reference, enable automatic reference ranking,
  set a shared alignment image, or tune registration and integration. A shared
  alignment image puts fixed filter outputs on the same grid.
- **Review**: optionally inspect grades, light matches, master recipes and flat
  groups. There is no separate approval or master-building button to press.

Fixed and expanded outputs support per-light calibration sessions. See the
[calibration setup guide](docs/STACKING-CALIBRATION.md) for settings and limits.

### Stack a mosaic from selected lights

Open images, folders, or a TXT/CSV image list, choose **Stack Images**, then select
**Stacking Mode → Expanded Mosaic** on the Stack tab. The selected lights
are registered onto one expanding canvas per output, retaining overlapping panel
edges. This works without sky-panel analysis or pre-solving catalogs and has no
512-light selection cap. The default canvas memory ceiling applies automatically; change it in
**Processing → Registration and Canvas Limits** if needed.

**Sky Panels → Group by sky position** lets you
solve and review whole panels or individual exposures before stacking, and split
disconnected fields into separate outputs. Filter splitting remains independent.
See the [mosaic and GPU guide](docs/MOSAIC-STACKING.md) for calibration scope,
canvas limits, and the time and memory costs of large panel analyses.

In **Settings → Stacking performance**, **Use GPU for stacking** defaults to
automatic GPU use with CPU fallback. Turning it off keeps new stacks on the CPU;
active and resumed live stacks retain their saved mode.

### Stack as exposures arrive

Watch a capture folder during an imaging session. Seiza waits until each FITS
or XISF file stops changing, checks that it is a raw, compatible light, and
registers it into a stack locked to that filter. The live window shows an
autostretched preview, accepted and rejected counts, calibration epochs,
checkpoint health, and an SNR depth chart.

Save a non-destructive FITS snapshot at any time or finish the accumulator into
a final 32-bit floating-point stack. Sessions checkpoint the exact native state:
pause, close, or recover after a crash and resume the same accumulator. A
previous complete generation remains available after an interrupted write.

### Tune alignment and integration

Directory and live stacking share controls for:

- Similarity, affine, or quadratic registration, with error, drift, and overlap limits.
- Global, local, or local-background normalization, or no normalization.
- Delta-sigma sample rejection, or no rejection, and three-pass transient removal for trails left by the live pass.
- Equal or bounded inverse-noise-variance frame weights.
- Bilinear or Lanczos-3 interpolation.
- VNG, MHC, or bilinear demosaicing; Bayer drizzle; and optional hot/dead pixel suppression.

Advanced modes are opt-in; core defaults stay unchanged. Transient removal runs
by default when finishing a stack.

[Stack a directory](docs/USING-SEIZA.md#stack-a-directory) or
[set up live folder stacking](docs/USING-SEIZA.md#stack-a-folder-live). See the
[shared-reference guide](docs/STACKING.md) for alignment-image selection and
checkpoint behavior.

## Plate solving and sky overlays

Press Solve when you want sky context. Seiza draws catalog-colored object
outlines, names, stars, and a WCS grid over the image, while the inspector keeps
the input and display histograms and solve quality visible.

![Seiza displaying a solved narrowband FITS image with catalog outlines, named stars, a WCS grid, paired histograms, and solution quality](docs/images/seiza-solved-overlays.png)

Plate solving runs locally when you press **Solve** or request a video operation
that needs sky coordinates. It sends no image or catalog data off the Mac.
Choose overlays for named and field stars, deep-sky catalogs, OpenNGC outlines,
transients, comets, asteroids, detections, the coordinate grid, and field center.
The viewer keeps solve labels at a consistent size and gives prominent objects
priority when the field is crowded. Zoom in to reveal more labels, or hide a
catalog to make room for others. Exported overlays use the image scale.
Export a solved image's linear or SIP solution as a standard header-only FITS
`.wcs` sidecar.

[Explore the solving and overlay controls.](docs/USING-SEIZA.md#solve-only-when-you-ask)

## Star and tilt measurement

Measure stars directly from a linear image without a solve or catalog. Seiza
reports HFR, FWHM, SNR, background, and PSF eccentricity per star, with a 3-by-3
sensor grid, corner tilt and field-curvature verdicts, and a triangle sector
analysis. Verdicts are withheld until every required region contains at least
three stars.

Show measured stars and the tilt grid in the viewport or composited exports.
Optional parallelogram and triangle tilt diagrams start off. These measurements
help compare captures before deciding which frames to stack.

[Read the star and sensor-tilt guide.](docs/USING-SEIZA.md#measure-stars-and-sensor-tilt)

## Catalogs and distance data

Previewing images does not require catalog data. Solving starts when you press
Solve, or when preparing a video or generating a tour without sky coordinates.
Blind solving any supported FITS, XISF, or raster image requires
a complete Seiza catalog directory containing a star catalog and blind index.

Open **Seiza Desktop > Settings** (`Command-,`), select **Gaia DR4 (recommended)**,
and click **Download and Install Catalogs**. The G≤13 set covers plate solving,
color calibration, offline stellar distances, and sky annotations. Deeper DR4
sets and the previous DR3 sets are also available. Use Seiza's default location
or choose a separate writable folder for each set. Setup continues after the
Settings pane closes.

![Seiza catalog download and verification controls in Settings](docs/images/seiza-catalog-setup.jpg)

Downloads are SHA-256 verified into Seiza's immutable cache. Setup then hard
links those verified files into the selected catalog directory when possible,
avoiding the previous second copy and full hash pass. Cross-filesystem installs
fall back to a verified copy. Setup is safe to retry and reuses cached data.

The equivalent command-line setup is:

```sh
seiza setup
```

or:

```sh
seiza download-data prebuilt --output /path/to/catalogs
```

If you created a catalog directory on the command line, choose that directory
in Seiza's Settings. Seiza remembers it across launches. The main object catalog supplies named-star and deep-sky overlays,
`transients.bin` supplies dated transient overlays, and `minor-bodies.bin`
supplies comet and asteroid positions at the image acquisition time. Solving and
catalogue loading begin only when requested by Solve or a video operation. If
the required star catalog or blind index is missing, Solve explains the problem
and links back to Catalog Settings.
Satellite overlays are not yet available.

For parallax video, Settings also offers **Offline parallax**. The same
download is available in the video's Source inspector and installs stellar
distances, object distances and the object catalogue. Solving catalogues are a
separate package. Online distance lookup is optional and off by default.

## Image export and Finder integration

Export full-size PNG, JPEG, or TIFF files, with optional sky or measurement
overlays. PNG and TIFF support 16 bits per channel. Full-size clipboard copy
also keeps visible overlays.

Seiza registers `.fits`, `.fit`, `.fts`, and `.xisf` files with a document icon
and two Quick Look extensions. Finder shows stretched thumbnails in icon,
list, column, and Gallery views. Select a file and press Space for a larger
preview without opening Seiza. Quick Look preserves the image's aspect ratio
and refits the whole frame as its window changes size.

[Export images](docs/USING-SEIZA.md#export-the-result) or
[use Finder Quick Look](docs/USING-SEIZA.md#finder-quick-look).

## Download

[**Download Seiza Desktop for Mac 0.11.7**](https://github.com/theatrus/seiza-mac/releases/download/v0.11.7/Seiza-0.11.7-universal.dmg), open it, and drag `Seiza.app` to Applications.

Or install with [Homebrew](https://brew.sh) from the
[theatrus/homebrew-seiza tap](https://github.com/theatrus/homebrew-seiza):

```sh
brew install --cask theatrus/seiza/seiza-mac
```

Seiza requires macOS 15 or newer. The same download runs natively on Apple
silicon and Intel Macs. Release builds are signed with Developer ID and
notarized by Apple.

Signed in-app updates use Sparkle to verify and install releases. Check on
demand or enable a schedule you control.

## Open FITS and XISF in Photoshop

The separate [FITS and XISF Photoshop plugins](https://github.com/theatrus/xisf-photoshop)
let you open and save astronomy images directly in Photoshop using Seiza's codecs.
Import as Float32 or rescaled 16-bit integer, optionally debayer Bayer mosaics to
RGB, and save at the document's 16- or 32-bit depth by default.

Download the **universal macOS plugin DMG** from the
[latest release](https://github.com/theatrus/xisf-photoshop/releases/latest).
Close Photoshop, open the DMG, and drag both `.plugin` bundles onto the
**Photoshop Plug-ins** shortcut. Approve any administrator prompt, eject the
DMG, and restart Photoshop. The shortcut targets Adobe's shared folder at
`/Library/Application Support/Adobe/Plug-Ins/CC`. Remove older copies from
Photoshop application or custom folders when switching to this location.
If the shared folder is missing, see the
[installation guide](https://github.com/theatrus/xisf-photoshop#macos-installation-dmg).
A ZIP remains available as an alternative. The DMG and bundles support Apple
silicon and Intel and are Developer ID signed, notarized, and stapled.
Configure import defaults under
**Photoshop → About Plug-In → FITS/XISF**.

Starting with plugin 0.5.0, same-format saves retain source headers and metadata;
switching formats copies compatible FITS keywords on a best-effort basis.
Keep your original FITS/XISF files: 16-bit import rescales the image and loses
absolute scale and precision. Re-solve astrometry after geometric edits, and use
PSD/PSB to retain Photoshop layers. See the
[metadata retention limits](https://github.com/theatrus/xisf-photoshop#metadata-retention).

## Development

Seiza is built with SwiftUI, AppKit, and the
[Seiza](https://github.com/theatrus/seiza) Rust core. Image processing and video
encoding run natively on the Mac.

### Build

Requirements: macOS 15 or newer, Xcode 26 or newer, Rust 1.99.1, and the Rust
target matching the Mac being built.

```sh
cargo test --workspace
xcodebuild \
  -project Seiza.xcodeproj \
  -scheme Seiza \
  -configuration Debug \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build
```

The unsigned development app is written to:

```text
DerivedData/Build/Products/Debug/Seiza.app
```

Open `Seiza.xcodeproj` to run and sign it with a local development team.

The app pins Seiza Core and its C ABI to the published
[0.75.0 release](https://github.com/theatrus/seiza/releases/tag/v0.75.0).
The checked-in C header matches the one in the `seiza-cabi` crate.
The shared file coordinator introduced by [Seiza #406](https://github.com/theatrus/seiza/pull/406)
is upstream. Swift calls its C ABI directly; the Mac calibration coordinator has
moved upstream.
The app uses native dust maps, depth planes and
image reading and writing through `seiza-image-io`. Library and bridge header
must be updated together. About reports the linked release version and source
commit. [Graded calibration setup](docs/STACKING-CALIBRATION.md) uses the shared library
policy and master builders. Live acquisition retains its existing optional
[flat-quality review](docs/CALIBRATION-QUALITY.md).
Cargo.lock records the exact upstream commit used by this build.
Shared header I/O now replaces the Mac-only FITS/XISF transfer-marker dispatcher; see
[the image I/O boundary](docs/IMAGE-IO.md).

**File → Color Tools…** opens preview-first narrowband, continuum subtraction,
and RGB star extraction/restoration workflows. See [Color Tools](docs/COLOR-TOOLS.md)
for linear/display declarations, stellar fit review, and exact-source plans.

### App icons

The app and astronomy document icons are generated from the checked-in colorful
Seiza website mark. Regenerate them on macOS with:

```sh
swift scripts/generate-app-icons.swift
swift scripts/generate-document-icon.swift
```

### Tests and continuous integration

[![CI](https://github.com/theatrus/seiza-mac/actions/workflows/ci.yml/badge.svg)](https://github.com/theatrus/seiza-mac/actions/workflows/ci.yml)

The repository exercises the Rust rendering/C ABI with unit tests and the
native application with XCTest. Every pull request checks Rust formatting and
Clippy warnings, runs both test suites, validates all app and extension property
lists, builds a universal Release application, and verifies an unsigned
development DMG. Pull-request jobs have read-only repository access and never
receive signing secrets.

A push to the official `main` branch runs the same unsigned checks. Only final
release tags enter the protected signing environment and produce signed,
notarized downloads through GitHub Releases.

```sh
cargo test --workspace --locked
xcodebuild test \
  -project Seiza.xcodeproj \
  -scheme Seiza \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO
```

Tags matching `vMAJOR.MINOR.PATCH` enter the protected `signing` environment,
Developer ID sign and notarize the app and DMG, sign the update ZIP, and
publish the appcast, universal DMG, and zipped app to GitHub Releases. See
[RELEASE.md](RELEASE.md) for the complete release runbook and
[docs/RELEASING.md](docs/RELEASING.md) for credential and environment setup.

See the [usage guide](docs/USING-SEIZA.md),
[architecture](docs/ARCHITECTURE.md), and [roadmap](docs/ROADMAP.md).
