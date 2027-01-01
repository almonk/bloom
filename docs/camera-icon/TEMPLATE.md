# Brief for an agent: camera icons for Bloom

`tools/camera_icon.py` fills in the last section from `resources/cameras.json` and hands the whole brief to an agent that can
make pictures. You can also paste it into one yourself.

Make the icons listed at the end for Bloom, a native Mac photo app in the spirit of Apple's Aperture. They stand beside a camera's
name in the list of places to import from. The attached picture shows icons the app already has: match their manner.

**Manner.** A small solid object, painted rather than photographed. Gentle top-to-bottom gradients, light from above, a thin darker
outline of the same hue, a fine highlight along the top edge. Simple chunky shapes with few details.

**View.** Straight from the front, level, no perspective. All cameras share one drawing style and one scale: the body of a compact
fills the full width, and an SLR-shaped body the same width and more of the height.

**Size.** Shown at 22 pt (44 px on Retina) on a DARK grey panel (#272727) and sometimes on a light one (#b8b8b8). A black camera must
not sink into the dark panel, so lift "black" to a soft graphite (about #4a4a4e at the top, #2a2a2d at the bottom) and keep a pale
line of light along its top edge. It must be recognisable at 32 px.

**Never.** No lettering, logos, badges or brand marks. No baked drop shadow, background plate, reflection or floor. No hands or straps.

**How.** Use your image generation tool for the artwork, not vector code. Generate large, on one flat chroma background that appears
nowhere in the camera, preferably as one sheet so the set matches. Remove the background to real alpha without a coloured fringe,
trim, centre in a square so the longest side fills 94%, and save at exactly 256x256 as `out/<file>.png`.

**Check.** Make `out/preview.png`: each icon at 32 px, 44 px and 176 px on #272727 and on #b8b8b8. Look at it. Redo anything muddy,
fringed, cut off, off-style, lettered, or too like its neighbour. Finish by listing the files and the tool that made the artwork.

## Icons to make

{{ICONS}}
