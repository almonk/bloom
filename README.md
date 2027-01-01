<p align="center"><img src="docs/images/icon.png" width="128" alt="Bloom's icon"></p>
<h1 align="center">Bloom</h1>
<p align="center">Bring photos over from a Ricoh GR, Fujifilm X-T5 or X-T50, develop them on simulated film, and keep them in order.<br>A Mac app in the spirit of Aperture, written in <a href="https://blood-lang.org">Blood</a>.</p>

<img src="docs/images/film.jpg" alt="A mountain lake developed on Portra 400, with the film picker beside it">

## The look of real film

Twenty-five stocks, from Portra to Tri-X. These aren't filters: each pixel goes through the photographic process at 41 wavelengths,
from the light on the film to the print, with grain, halation and all. Push it, cross-process it, bleach bypass it, or change the
paper it is printed on. [How the Film Lab works](docs/film-lab.md)

<img src="docs/images/adjust.jpg" alt="Two old cameras, with the exposure, film and print controls beside them">

## Look closer

The Loupe shows real pixels wherever you point: in the viewer, in Compare, on a light table or over the smallest thumbnail.

<img src="docs/images/loupe.jpg" alt="The Loupe over a lioness's eye at 100%">

## A place for every photo

Projects, folders, albums and smart albums, with stars, keywords, captions, stacks and search. Sorting and editing never move or change a photo file.

<img src="docs/images/library.jpg" alt="The library grid with an open tree of projects and albums">

**Places** puts photos on a map, as Aperture did: drag them from the filmstrip onto it, or find a place by name. Photos that carry a position
appear by themselves. The map comes from Apple; the photos stay on your Mac.

<img src="docs/images/places.jpg" alt="Photos of Iceland as pins on a map, with the trip's photos below">

<table>
<tr><td width="50%"><img src="docs/images/projects.jpg" alt="Projects, each with its cover"></td><td width="50%"><img src="docs/images/compare.jpg" alt="The same castle in colour and in black and white"></td></tr>
<tr><td><b>Projects.</b> Every trip has a cover; move across it to leaf through.</td><td><b>Compare.</b> Hold your pick on the left and step through the rest.</td></tr>
<tr><td><img src="docs/images/table.jpg" alt="Seven photos of Iceland laid out on a light table"></td><td><img src="docs/images/crop.jpg" alt="A plane wreck being straightened and cropped to 16:9"></td></tr>
<tr><td><b>Light tables.</b> Lay a set out freely, then export it as one picture.</td><td><b>Crop.</b> Straighten, and crop to anything from square to XPan.</td></tr>
<tr><td><img src="docs/images/export.jpg" alt="Export sizes for one photo"></td><td><img src="docs/images/light.jpg" alt="The window at its lightest"></td></tr>
<tr><td><b>Export.</b> Full size in Display P3, and every Instagram shape, in one go.</td><td><b>Light or dark.</b> One slider, from black to Aperture's light metal.</td></tr>
<tr><td><img src="docs/images/cine.jpg" alt="A New York street on motion picture film"></td><td><img src="docs/images/mono.jpg" alt="A Highland road on Tri-X, with the black and white films beside it"></td></tr>
<tr><td><b>Cinema film.</b> Motion picture stocks, and the red glow around lights.</td><td><b>Black and white.</b> Tri-X, HP5, T-Max, Delta and more, with their grain.</td></tr>
<tr><td><img src="docs/images/navigator.jpg" alt="Coloured houses at 100%, with a small map of the photo in the corner"></td><td><img src="docs/images/glass.jpg" alt="The Loupe over one of two photos being compared"></td></tr>
<tr><td><b>Zoom.</b> Down to the pixel, with a small map of the photo to steer by.</td><td><b>Loupe in Compare.</b> Check the detail without leaving the pair.</td></tr>
</table>

## Bring photos in from anywhere

Plug in the camera and its photos are there to choose from. New ones are checked already, and the ones you have are left alone.
Everything goes straight into a project, with a caption and keywords if you like.

<img src="docs/images/import-camera.jpg" alt="Photos on a GR IV HDF, the new ones checked and the ones already in the library faded">

<table>
<tr><td width="50%"><img src="docs/images/import-photos.jpg" alt="An album from the Photos app, ready to import"></td><td width="50%"><img src="docs/images/import-card.jpg" alt="The photos on a memory card"></td></tr>
<tr><td><b>The Photos app.</b> Pick an album or a few photos. Bloom copies the originals and never changes your Photos library.</td><td><b>Memory cards.</b> Everything on the card in one list, with a project for each day.</td></tr>
<tr><td><img src="docs/images/import.jpg" alt="A folder of photos, with the folders of this Mac in columns below"></td><td><img src="docs/images/import-large.jpg" alt="One photo shown large before it is imported"></td></tr>
<tr><td><b>Any folder.</b> Find it in the columns, then copy its photos into Bloom or leave them where they are.</td><td><b>A closer look.</b> Double-click a photo to see it large before you decide.</td></tr>
</table>

## Getting started

Needs macOS 15 or later, and [Blood](https://blood-lang.org) to build it.

    ./build.sh --install     # builds "Bloom.app" and copies it to /Applications

Plug the camera in over USB-C and Import opens by itself. Import also takes photos from the Photos app, memory
cards and folders, or drag them in from the Finder. Press `?` for every
keyboard shortcut.

## Cameras

Bloom supports Ricoh GR, Fujifilm X-T5 and Fujifilm X-T50 cameras.

| | Over USB-C |
|---|---|
| GR IV HDF | Tested |
| Other GR IV, GR III and GR IIIx | Should work, not tested yet |
| Fujifilm X-T5 | USB JPEG and RAF import and display tested |
| Fujifilm X-T50 | USB JPEG and RAF import and display tested |

On either Fujifilm, select **USB CARD READER** connection mode. On the X-T50, also select **UNCOMPRESSED** RAW recording; the X-T5 can
use **LOSSLESS COMPRESSED** too.
Bloom develops RAF files using Apple’s RAW decoder and preserves the originals.

JPEG, HEIC, PNG, TIFF, DNG and RAF files can be dragged in and developed too.

## More

- [Using Bloom](docs/guide.md)
- [How the Film Lab works](docs/film-lab.md), and where its data comes from
- [Building and testing](docs/developing.md)

## Credits

Colour film profiles: copyright (c) 2026 Andrea Volpato, [spektrafilm](https://github.com/andreavolpato/spektrafilm), CC BY-SA 4.0
([licence](resources/FILM_DATA_LICENSE.txt)), resampled to 10 nm here. Sample photos: [Unsplash photographers](docs/photo-credits.md).

An independent project, not connected with Ricoh, Apple, Kodak, Fujifilm, Ilford or Instagram. Film names say which stock a simulation is modelled on.
