# Single source of the English Play listing. Run to validate lengths.
TITLE = "Dovexa: CAD, STEP & 3D Viewer"
SHORT = "CAD & 3D viewer: STEP, DWG, DXF, STL, G-code & point clouds, works offline"
LONG = """STEP, DWG, DXF, STL and G-code viewer for Android: open the CAD, CNC milling and 3D printing files that land on your phone and understand them, not just look at them. Free, no ads, no account and no purchases. Works offline and has no Internet permission: your files only leave your phone if you share them.

ALL-IN-ONE CAD & 3D VIEWER
• STEP, IGES and STPZ viewer: full assemblies with colours and part names.
• DWG and DXF viewer: 2D drawings with layers, layouts and measurements. Also SVG and HPGL plotter files.
• G-code viewer: 3D printing (layers, time and filament) and CNC milling (tools, canned cycles and stock simulation), including Prusa's bgcode.
• STL, 3MF, OBJ, PLY and glTF/GLB viewer: mesh checks for printing, wall thickness and overhangs.
• Point clouds: LAS, LAZ, COPC, E57, PCD, PTS and XYZ.
• VRML and X3D scenes, ZIP packages and Open CASCADE BREP parts.
• Sizes in mm or inches.

SUPPORTED EXTENSIONS
.step .stp .stpz .iges .igs .brep · .dwg .dxf .svg .plt .hpgl .hgl .hpg · .stl .3mf .obj .ply .gltf .glb .wrl .wrz .x3d .x3dv · .gcode .gco .gc .nc .ngc .tap .cnc .bgcode · .las .laz .e57 .pcd .pts .xyz · .zip

WHAT MATTERS FOR EACH FORMAT
• STEP assemblies: part tree, search by name, parts list with counts, isolate, hide and dim, exploded view, the file's dimensions and tolerances (PMI), hole detection.
• DWG drawings (saved in R2.6 to 2018 format): layers, layouts, measurements, text search, and sharing as an image, a PDF or a DXF with lines, arcs and text.
• DXF: layers, units, measurements and cutting data (length, pierces, open contours, sheet yield). Save a DXF with only the layers you choose.
• 3D-printer G-code: layers, estimated time and filament, retractions, travel moves, real extrusion width and bed volume.
• CNC G-code: tools, feed rates, rapid plunges, work offsets and a simulation of the remaining stock.
• STL and meshes: mesh check (holes, inverted normals, duplicate faces), wall thickness, overhangs, estimated weight, self-intersections and sections.
• 3MF: plates, parts, materials and sections.
• glTF and OBJ: textures, material variants, cameras and animations stored in the file.
• Point clouds: colour by height, intensity, class or return; edge-shaded relief; coordinate system and axis clipping.

TOOLS FOR EVERYTHING
• Smooth orbit, pan and zoom; standard, front, top and isometric views.
• Shaded, edges and wireframe.
• Measure between two points and see the overall size in the file's units.
• Sections with caps.
• A dark interface that is easy on the eyes in the workshop and when inspecting parts.

PRIVATE AND HONEST
• No ads, no account, no analytics, no Internet connection.
• If a file opens with limitations or is damaged, Dovexa tells you instead of failing silently.

WHAT IT IS NOT
Dovexa is a viewer: it does not edit or model. In DWG drawings, images and underlays, 3D objects and some less common items are not drawn, and AutoCAD fonts are replaced with similar ones. It does not open the own project formats of other CAD programs; export from them to STEP, DXF or STL. Very large assemblies can take a few seconds to open the first time.

Screenshots use public sample files.

Credits: Autzen (Hobu/PDAL, CC BY 4.0, github.com/PDAL/data) · 3DBenchy (CreativeTools, CC0) · CC BY 4.0: creativecommons.org/licenses/by/4.0/.

Free software (GPL-3.0). Source code: https://github.com/plegasense/dovexa

DWG is the native file format for AutoCAD software from Autodesk. Autodesk, AutoCAD and DWG are trademarks of Autodesk, Inc. Dovexa is not affiliated with or sponsored by Autodesk or the owners of the other trademarks mentioned."""
if __name__ == "__main__":
    print(len(TITLE), len(SHORT), len(LONG))
    assert len(TITLE) <= 30 and len(SHORT) <= 80 and len(LONG) <= 4000
