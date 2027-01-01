# How the Film Lab works

Each pixel goes through the photographic process at 41 wavelengths: light exposes three layers, they develop along
the stock's characteristic curves while holding each other back, the negative is printed onto paper by a balanced
enlarger, and the print is viewed. Halation, dye-cloud grain and development edge effects happen inside the film.

| Part | Where it comes from |
|---|---|
| Colour stocks and papers: sensitivity, dyes, curves | spektrafilm profiles by Andrea Volpato |
| Tri-X, T-Max, HP5, FP4, Delta curves; Multigrade grades | digitised from Kodak and Ilford datasheets (`data/bw.json`) |
| Grain | published RMS, Kodak Vision3 granularity curves, Print Grain Index ratios; each stock's basis is in `data/grain.json data/process.json` |
| Halation distance and strength, inhibitor strengths, Ilford grain | not published anywhere: estimates or conventions |

## Dynamic Range on a Fujifilm

With Dynamic Range at 200% or 400% the camera exposes the sensor one or two stops less and brightens only its own JPEG. On the X-T5
and X-T50 Bloom reads how much was held back from the RAF and gives it back before the film is exposed, highlights included.

## Film processes

Film exposure, push and pull, scene light, lens filters, bleach bypass, cross-processing, split grade, diffusion, edge burning
and dodge and burn spots all act on the simulated film, chemistry or enlarger, not on the finished picture.
Figures and sources are in `data/process.json`. These parts are estimates because nobody publishes them: slide push contrast,
extra grain per stop of push, diffusion spread, the grain of Verita 200D and Vision3 200T, push for colour films other than
Portra 800 (they borrow its measured change), and cross-processing for films other than Elite II.

`tools/calibrate.py` compares the model with real pictures: `camera FILE.DNG FILE.JPG` measures the camera's own tone curve, and
`film RENDER.jpg SCAN.jpg --chart-render ... --chart-scan ...` compares a render with a scan of real film.

## Film data

`resources/films.json` is built by `tools/build_films.py`.

Colour film profiles: copyright (c) 2026 Andrea Volpato, <https://github.com/andreavolpato/spektrafilm>, CC BY-SA 4.0
(`resources/FILM_DATA_LICENSE.txt`). `films.json` is a modified form (resampled to 10 nm) under the same licence.
