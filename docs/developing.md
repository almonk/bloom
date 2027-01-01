# Building and testing

Needs macOS 15 or later, Xcode's command line tools and [Blood](https://blood-lang.org).

    ./build.sh --install     # builds and copies "Bloom.app" to /Applications
    blood test               # model, parsing and film physics tests
    tools/fault_tests.sh     # imports from a misbehaving simulated camera and a full disk
    ./release.sh             # signed, notarised DMG (needs a Developer ID certificate)
    packaging/icon/make.sh   # redraws the icon
    GR_LABTEST=1 "build/Bloom.app/Contents/MacOS/bloom"   # walks the Film Lab over /tmp/gr-roll, saves /tmp/gr-lab-*.png
                             # GR_LABTEST=library does the same for the library, on copies in /tmp/gr-roll
                             # tools/sheet_roll.sh PHOTOS..., then GR_LABTEST=sheets, does it for film borders and contact sheets
                             # GR_LABTEST=loupe walks the Loupe over /tmp/gr-loupe-roll, saves /tmp/gr-loupe-shots and logs timings
                             # GR_LABTEST=shortcuts does the same for the ? panel, with /tmp/gr-keys-roll and /tmp/gr-keys-shots
                             # tools/shelf_roll.py PHOTOS..., then GR_LABTEST=shelf, works the library with clicks, drags and typing
                             # GR_LABTEST=window, on the same roll, turns photos, pulls the edges, opens Import and fills the screen
                             # GR_LABTEST=tone opens Settings and looks at every screen from dark to light
                             # GR_LABTEST=fold opens and shuts a section of the Adjust panel, timing each step
                             # GR_LABTEST=import imports from a folder, a card and Photos, set up by tools/vm_run.sh, for a test Mac
                             # GR_LABTEST=files drops files in, with /tmp/gr-files made by tools/drop_files.sh

The window code is Blood; `native/` holds the Objective-C for macOS services and the Metal for pixels.

## Adding a camera

Add it to `resources/cameras.json`: its name, part of what it calls itself over USB, its maker's USB number and what it looks like. Bloom
recognises any camera by a maker in that list unless the entry also has a USB `product` ID, which limits it to that model. Then give it an icon:

    tools/camera_icon.py                # prints a brief for an agent, from docs/camera-icon/TEMPLATE.md, for cameras without an icon
    tools/camera_icon.py --codex        # or has Codex draw them
    tools/camera_icon.py --take         # checks the results and puts them in resources/icons

## Pictures for this page

    tools/promo_gallery.py PHOTOS OUT   # a sample library with projects, albums, ratings and films, from a folder of photos
    GR_LABTEST=promo                    # stages each feature on it, saves /tmp/gr-promo-shots
                                        # Places waits while /tmp/gr-promo-shots/now exists: the window's own
                                        # picture leaves the map out, so take one of the screen, then remove it
    tools/promo_frames.py               # frames those with captions
    tools/promo_wall.py                 # or sets them on a wallpaper; run it beside a copy of promo_frames.py named make.py

## Wi-Fi

Pairing over Bluetooth and copying over the camera's Wi-Fi are written but not dependable, so they are hidden. `WIRELESS` in
`main.blood` brings the button back.
