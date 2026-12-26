# 3D Datum

Parametric CAD and 3D scanning for iPhone and iPad. Free, open source, and it works offline.

Draw a sketch, give it sizes, turn it into a solid, and change any earlier step later: everything after it follows. Or scan a real object, clean the scan up, and build on it.

> **Early version.** Files may change between versions, so keep a STEP export of anything important.

## What it does

**Sketch.** Lines, arcs, circles, rectangles, polygons, slots, splines, ellipses and text. Trim, extend, fillet, offset and mirror. Constraints and dimensions, solved live. Import DXF.

**Draw in the 3D view.** Sketch right on the model from any side, or tap Flat to look straight at it. Hold **Axis** to keep lines level or upright, or **Angle** for steps of 15°, counted from the line you start on. A quick tap keeps the lock on. Both also work for moving points and make rectangles square.

**Model.** Extrude, revolve, sweep, loft, holes, real threads, coils, fillet, chamfer, shell, draft, patterns, mirror, combine, split, move, scale, offset face, delete face and construction planes. The timeline can be edited, turned off step by step, or rolled back. Named parameters and formulas work in every size.

**Scan.**

| Way | Needs | Good for |
| --- | --- | --- |
| Object capture | iPhone or iPad Pro with LiDAR | Detailed, colored models of objects |
| LiDAR | iPhone or iPad Pro with LiDAR | Quick shape and size of objects and rooms |
| Front camera | Face ID | Faces and small objects |

Then remove the table, close holes, smooth, simplify, set the true size, and make a solid body.

**Size at a glance.** The outer size is always on screen in mm and inches, and under each design on the home screen. Copy it with one tap for a print request.

**Check.** Measure, weigh, cut the view open, find overlapping bodies, and estimate stress on a part.

**Make.** Dimensioned drawings (PDF, DXF, SVG), 3-axis G-code, AR preview.

| | Import | Export |
| --- | --- | --- |
| Solids | STEP, IGES, BREP | STEP, IGES |
| Meshes | STL, OBJ, PLY, USDZ | 3MF, STL, OBJ, PLY, USDZ |
| 2D | DXF | DXF, SVG, PDF |

## What it doesn't do

3D Datum covers the everyday core of a program like Fusion, not all of it. There are no assemblies with moving joints, sculpted (T-spline) forms, sheet metal, generative design, electronics, rendering, 4 or 5-axis machining, or shared cloud projects. It can't open Fusion's own `.f3d` files; export STEP from there instead.

Stress results are estimates for comparing ideas. G-code knows nothing about your clamps or tool holder: simulate it first.

## Install

Add this source in AltStore or SideStore:

```
https://raw.githubusercontent.com/shotnine/3ddatum/main/altstore/source.json
```

Or take the IPA from [Releases](https://github.com/shotnine/3ddatum/releases). Needs iOS 17.

**Coming from Datum 0.1.0?** The app has a new name and installs next to the old one. In Files › On My iPhone, copy the designs from `Datum/Designs` to `3D Datum/Designs`, then delete the old app.

## Mouse and keyboard

| | |
| --- | --- |
| Drag | Draw in a sketch, turn the view elsewhere |
| Right drag | Turn the view |
| Middle drag | Move the view (or Shift and drag outside a sketch) |
| Wheel | Zoom at the pointer |
| Shift / Option while drawing | Axis lock / Angle lock |
| Sketching | L line, R rectangle, ⇧R center rectangle, C circle, A arc, S spline, T trim, E extend, F fillet, O offset, M mirror, P project, D dimension, X construction, G grid, Delete, Esc |
| Modelling | S sketch, E extrude, R revolve, H hole, F fillet, C chamfer, M move, I measure, D size, Return to finish a step, Esc to cancel it |
| View | ⌘0 fit, ⌘1 top, ⌘2 front, ⌘3 right, ⌘4 corner, ⌘5 flat or 3D sketch, ⌘\ hide tools |

On an iPad, hold ⌘ to see the list.

## Build

On Linux or macOS with Swift 6, [xtool](https://github.com/xtool-org/xtool), CMake and Ninja:

```sh
kernel/build.sh ios      # once; fetches and compiles Open CASCADE (about an hour)
./build.sh --same        # makes xtool/3DDatum-<version>.ipa
```

Tests run on Linux: `kernel/build.sh linux`, then `./check.sh`. `./typecheck.sh` checks the app code without the kernel.

| Folder | |
| --- | --- |
| `Sources/CKernel` | C interface to Open CASCADE |
| `Sources/DatumCore` | Sketch solver, timeline, meshes, scan fusion, drawings, G-code, stress. No Apple frameworks |
| `Sources/Datum` | The app |
| `Dev` | Tests |

## License

[LGPL 2.1](LICENSE). The modelling kernel is [Open CASCADE Technology](https://github.com/Open-Cascade-SAS/OCCT) 8.0.2, unmodified, © OPEN CASCADE SAS, under the LGPL 2.1 with the [Open CASCADE exception](kernel/OCCT_LGPL_EXCEPTION.txt). To use a changed copy, edit `kernel/occt` and build as above.

3D Datum is not connected with Autodesk. Fusion is a trademark of Autodesk, Inc.
