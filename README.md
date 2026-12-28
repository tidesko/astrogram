# Astro Workflow

Turns a stacked telescope photo into a finished image, following the PixInsight
order of work. Everything runs on your device.

## Easy mode

1. **Open photo.** The app removes gradients, balances colour, reduces noise,
   stretches linear data and separates the stars.
   Photos above 12 megapixels are halved here; the step-by-step mode keeps
   full size.
2. **Choose colours.** Galaxies start with natural colours, nebulae with the
   Hubble palette. Every palette is shown on your own photo: Hubble SHO,
   Dynamic SHO, HOO and more. Six come first, the rest are under More palettes. Sliders adjust brightness, contrast, highlights,
   whites, blacks, colour, detail and stars.
3. **Save photo.** JPEG, PNG, 16-bit TIFF or 32-bit FITS.

**Adjust steps myself** opens the full workflow with settings, live preview,
before/after view, history and undo.

## Run it

Needs Flutter 3.41 or newer.

    flutter create . --project-name astro_workflow --platforms=android,windows,web
    flutter run

The first line adds the platform folders and keeps the existing code. On macOS,
also add the `com.apple.security.files.user-selected.read-write` entitlement.

**Without installing Flutter:** put this folder in a GitHub repository. The
included workflow builds an Android APK, a Windows app and a web version. They
appear under Actions > latest run > Artifacts.

## Steps

| Step | PixInsight counterpart |
|---|---|
| Crop | DynamicCrop |
| Background extraction | ABE / DBE |
| Colour calibration | BackgroundNeutralization, ColorCalibration |
| Sharpen (linear data) | Deconvolution |
| Noise reduction | NoiseXTerminator idea (AI), or non-local means, MultiscaleLinearTransform |
| Stretch (linear data) | HistogramTransformation, GHS, ArcsinhStretch |
| Separate / tune stars | StarXTerminator idea (AI), or classic masks, MorphologicalTransformation |
| Colour palette | PixelMath, LinearFit, SCNR, LRGBCombination (LSHO) |
| Nebula detail | LocalHistogramEqualization, HDRMultiscaleTransform |
| Nebula curves | CurvesTransformation |
| Recombine stars | PixelMath screen blend |
| Final colour | CurvesTransformation, ColorSaturation |

## Files it opens

FITS (including single Bayer frames), XISF (uncompressed or zlib), TIFF (8, 16
and 32 bit, strips), PNG and JPEG. JPEG and 8-bit PNG are treated as already
stretched, so sharpening and stretching are left out.

## Limits

- The built-in networks are small, so they run on a phone. They do not reach
  the level of the XTerminator plugins.
- The web version uses the classic methods, because browsers are too slow for
  the networks.
- Colour calibration uses the stars in the image, not a star catalogue (SPCC).
- A colour camera cannot record SII separately. The app imitates it from Ha, so
  a Hubble palette from such a photo is an artistic rendering.
- Dust spots and vignetting are best removed with flat frames before stacking.
- Files are not stacked or aligned.

## AI models

`assets/models` holds two networks of about 380 000 weights (0.8 MB each): one
removes stars, one removes noise. They were trained from scratch for this app on
computer-generated nebulae and stars. No third-party models or photos were used.
Everything runs on the device in plain Dart.

To train them again or longer, with PyTorch installed:

    cd tool/training
    python gen.py 800
    python train.py stars 60
    python train.py denoise 50
    python export.py

## Code

`lib/engine` is plain Dart without dependencies. `lib/app_state.dart` holds the
session, `lib/ui` the screens. To process a file from the command line:

    dart run tool/process.dart image.fit output_folder easy
