# Using Bloom

## Bringing photos in

Import (Command-I, or by itself when a camera is plugged in) takes the place of the photos. Choose where from at the top left: folders
on this Mac, the Photos app, a memory card or the camera. Folders and albums open in the columns under the pictures.

- Everything new is checked; click the box under a photo, or hold Shift to check a run. In All photos nothing is checked to begin with.
- On the right, choose a new project, one for each day, or an existing one. Clicking a project or album on the left does the same, and
  clicking a folder puts the new project in it.
- Photos already in the library have a green mark and are left out. Turn off Skip duplicates to bring them in again.
- Photos on this Mac can stay where they are: choose Current location under Store files. If they move, Bloom loses sight of them.
- Import settings adds a caption and keywords for every photo.
- Double-click a photo to see it large. Space checks it, and the arrow keys move along.
- macOS asks before Bloom may look in Photos. It copies the originals, without edits made in Photos, and never changes that library.

Import closes once everything is copied and shows what came in; put away earlier, it goes on copying.

Drag photos or folders in from the Finder, or pictures from Photos, onto the window or onto a project, album or light table. They are
copied to Bloom/Added in Pictures and the originals stay put; one that is already in the library isn't copied twice.

## The window

The window (after Apple's Aperture): one toolbar of pictures, whose names appear under the pointer. Coloured icons on the left make
projects, albums and light tables (from the selected photos, if there are several) and file or rate what is selected. The joined strip
holds the tools for the photo, or for arranging a light table. The icons on the right choose Browser (small pictures), Split View (the
photo over its filmstrip) or Viewer (the photo alone), and show or hide labels and the inspector, whose tabs are Library, Films, Adjust
and Info. The bar above the small pictures sorts, filters, searches and sizes them. While a photo is dragged, the Library tab comes
forward by itself. Pull the panel's right edge, or the top of the bar over the filmstrip, to resize them; a double-click on either edge
brings back the usual size. The Rotate buttons, or [ and ], turn the selected photos a quarter, crop and all; the files stay as they are.

Opening a photo from the grid, and going back, flies it between the two places (flight.blood); GR_LABTEST=flight films it. With Reduce
Motion on in macOS it switches at once.

Settings (Command-comma): one slider makes the whole window anything from black to Aperture's light metal. Colours are written for
the middle, the standard dark look, and turned by tone.blood, which keeps every label readable on the way.

## Library

- Projects, folders, albums and smart albums. A photo is in one project and any number of albums. Drag photos onto them, or
  right-click. "Projects for each day" files everything by date, and imports can go straight into a project.
- The Projects view shows a cover for each project; move the pointer across one to leaf through it.
- Ratings of 1 to 5 stars, and rejects, which hide everywhere but Rejected.
- Stacks, by hand or by the seconds between shots, with a pick on top.
- Light tables: a free surface for planning a set or a layout. Drag photos up from the filmstrip, move them, resize them by
  a corner and overlap them. They line up with their neighbours; hold Command to place them freely. Arrange tidies, aligns
  and spaces them, Command-scroll zooms, and Export saves the table as one picture in "Light tables".
- Select several photos and the viewer shows them side by side, up to twelve. Click one to make it current, double-click to see it
  alone, and press S to go back to one at a time. Films and adjustments show on all of them as you change them.
- Info: the camera, lens and settings of the photo on one display, with its stars; caption, keywords and the rest in a form below.
- Compare: one photo stays on the left while the arrows change the other.
- Keywords and captions. Exports carry them, and the stars, as standard IPTC data.
- Search covers names, captions, keywords, projects, albums, films and cameras. Any filter can be kept as a smart album.
- Removed photos stay on disk until you move them to the Trash from Removed.

Nothing here moves or changes a photo file. It all lives in `~/Library/Application Support/Bloom/lab.json`.

## Places

Press P, or choose Places in the toolbar or the library, and the photos stand as pins on a map above the filmstrip. Click a pin to
select its photos; the label over the current photo's pin says where it is and how many are there, and its arrow zooms in to a group.
Choose a project or album to see only its places. The Places menu lists them by country.

Ricoh GR cameras don't record where they are, so most photos have to be put on the map. Drag them up from the filmstrip, or find a place
by name and click Assign location. Move pins lets pins be dragged, and Take off the map forgets a place. All of it can be undone. Photos
that carry a position, such as a phone's, appear by themselves. Search finds photos by the name of their place too.

Double-click or scroll to zoom, or hold Command and drag a box; the red rectangle in the corner shows where you are and can be dragged.

The map, the search and the names of places come from Apple, which is sent the positions and the words you look for, never the photos.
Places are kept in Bloom's library. Exports only carry a position that the photo file already had.

## Zoom and the Loupe

Zoom: press Z or click a photo. A navigation box at the top right maps the whole photo; it grows under the pointer. Drag its
rectangle to look elsewhere, and click the arrows or drag the number to zoom from 20% to 400%.

Loupe: press the backtick key (or click Loupe) and a lens follows the pointer over the viewer, Compare, light tables, filmstrip and browser, showing
real pixels with the photo's film, crop and straightening. Scroll or `+` and `-` for 50 to 400%, `[` and `]` for the lens size,
Esc to close. Move to a slider and the lens stays on its spot, so you can watch the grain while you adjust it.

## Cropping, exporting and contact sheets

Cropping and straightening happen before the film stage, so a tight crop enlarges the grain as it would on a real negative.
Exports: full size in Display P3, and Instagram shapes at 1080 px wide in sRGB, cropped to fill or with a border.
The Film border lays the whole photo, full size too, on its own film: perforated 35mm for 35mm and half frame, 120 for 6x7,
with the film's name and a frame number (the camera's count within a 36-exposure roll) in the edge print.

Contact sheets put the selected photos, earliest first, on strips of six, up to six strips to a sheet of about A3 at 300 dpi.
Each format gets its own strips. They are saved in "Contact sheets" inside the export folder. A photo that can't be opened
leaves its frame black and is counted in the status bar.

## Shortcuts

Press `?` for a panel of every keyboard shortcut; `?`, Esc or a click closes it.

Double-click a control's name to reset it.

## Where photos are kept

Imports are copied into `Pictures/Bloom`, and photos from a camera go into a folder named after it. If you have a `Pictures/Ricoh GR`
library from an earlier version and no `Pictures/Bloom`, Bloom keeps using it.
