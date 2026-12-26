// C interface to the solid modelling kernel (OpenCASCADE). Lengths are millimetres, angles radians.
#pragma once
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

/// A shape whose faces carry persistent names, so features can find them again after a rebuild.
typedef struct DKBody DKBody;
/// The closed areas found in a sketch.
typedef struct DKRegions DKRegions;

typedef struct { double o[3], x[3], z[3]; } DKPlane;

enum { DK_LINE = 0, DK_ARC, DK_CIRCLE, DK_ELLIPSE, DK_SPLINE, DK_BEZIER };
/// LINE x0 y0 x1 y1 · ARC cx cy r a0 a1 (counter-clockwise) · CIRCLE cx cy r · ELLIPSE cx cy rx ry rot
/// SPLINE through pts (v[0] = 1 when closed) · BEZIER one segment with pts as poles
typedef struct { int kind; int id; double v[6]; const double *_Nullable pts; int npts; } DKCurve;

const char *_Nonnull dk_error(void);
void dk_free(DKBody *_Nullable b);

// Sketch areas
DKRegions *_Nullable dk_regions(const DKPlane *_Nonnull p, const DKCurve *_Nonnull c, int n);
DKRegions *_Nullable dk_regions_of_face(const DKBody *_Nonnull b, int face);
void dk_regions_free(DKRegions *_Nullable r);
int dk_regions_count(const DKRegions *_Nonnull r);
double dk_region_area(const DKRegions *_Nonnull r, int i);
void dk_region_point(const DKRegions *_Nonnull r, int i, double *_Nonnull xyz);
int dk_region_curves(const DKRegions *_Nonnull r, int i, int *_Nonnull ids, int cap);
DKBody *_Nullable dk_region_body(const DKRegions *_Nonnull r, int i);

// Making solids. `tag` prefixes the names of the new faces.
DKBody *_Nullable dk_extrude(const DKRegions *_Nonnull r, const int *_Nonnull idx, int n, double from, double to, double taper, const char *_Nonnull tag);
DKBody *_Nullable dk_revolve(const DKRegions *_Nonnull r, const int *_Nonnull idx, int n, const double *_Nonnull o, const double *_Nonnull d, double a0, double a1, const char *_Nonnull tag);
DKBody *_Nullable dk_sweep(const DKRegions *_Nonnull r, const int *_Nonnull idx, int n, const DKPlane *_Nonnull pp, const DKCurve *_Nonnull path, int npath, const char *_Nonnull tag);
DKBody *_Nullable dk_loft(const DKRegions *_Nonnull const *_Nonnull r, const int *_Nonnull idx, int n, bool ruled, const char *_Nonnull tag);
DKBody *_Nullable dk_box(double x, double y, double z, const char *_Nonnull tag);
DKBody *_Nullable dk_cylinder(double r1, double r2, double h, const char *_Nonnull tag);
DKBody *_Nullable dk_sphere(double r, const char *_Nonnull tag);
DKBody *_Nullable dk_torus(double r1, double r2, const char *_Nonnull tag);
/// A helical ridge around +Z with a trapezoid section; `depth` < 0 points it inwards.
DKBody *_Nullable dk_coil(double radius, double pitch, double height, double depth, double baseWidth, double tipWidth, bool left, const char *_Nonnull tag);

// Changing solids
enum { DK_JOIN = 0, DK_CUT, DK_INTERSECT };
DKBody *_Nullable dk_boolean(int op, const DKBody *_Nonnull a, const DKBody *_Nonnull const *_Nonnull b, int n);
DKBody *_Nullable dk_fillet(const DKBody *_Nonnull b, const int *_Nonnull edges, int n, double r, const char *_Nonnull tag);
DKBody *_Nullable dk_chamfer(const DKBody *_Nonnull b, const int *_Nonnull edges, int n, double d, const char *_Nonnull tag);
DKBody *_Nullable dk_shell(const DKBody *_Nonnull b, const int *_Nonnull faces, int n, double thickness, const char *_Nonnull tag);
DKBody *_Nullable dk_draft(const DKBody *_Nonnull b, const int *_Nonnull faces, int n, const DKPlane *_Nonnull neutral, double angle);
DKBody *_Nullable dk_offset_faces(const DKBody *_Nonnull b, const int *_Nonnull faces, int n, double d);
DKBody *_Nullable dk_delete_faces(const DKBody *_Nonnull b, const int *_Nonnull faces, int n);
/// Row-major 3x4 matrix. `tag` may be empty, which keeps the names.
DKBody *_Nullable dk_transform(const DKBody *_Nonnull b, const double *_Nonnull m, const char *_Nonnull tag);
DKBody *_Nullable dk_split(const DKBody *_Nonnull b, const DKPlane *_Nonnull p, const char *_Nonnull tag);
int dk_solid_count(const DKBody *_Nonnull b);
DKBody *_Nullable dk_solid(const DKBody *_Nonnull b, int i);

// Looking at shapes
int dk_face_count(const DKBody *_Nonnull b);
int dk_edge_count(const DKBody *_Nonnull b);
int dk_vertex_count(const DKBody *_Nonnull b);
const char *_Nonnull dk_face_name(const DKBody *_Nonnull b, int i);
/// The names of the two faces that meet at the edge, sorted and joined with "|".
const char *_Nonnull dk_edge_name(const DKBody *_Nonnull b, int i);
enum { DK_PLANE = 0, DK_CYLINDER, DK_CONE, DK_SPHERE, DK_TORUS, DK_OTHER };
typedef struct { int type; double area, center[3], normal[3], radius, axisO[3], axisD[3]; } DKFaceInfo;
typedef struct { int type; double length, start[3], end[3], mid[3], center[3], dir[3], radius; bool closed; } DKEdgeInfo;
bool dk_face_info(const DKBody *_Nonnull b, int i, DKFaceInfo *_Nonnull out);
bool dk_edge_info(const DKBody *_Nonnull b, int i, DKEdgeInfo *_Nonnull out);
bool dk_vertex(const DKBody *_Nonnull b, int i, double *_Nonnull xyz);
/// Edges reached from `edge` through smooth joins.
int dk_tangent_edges(const DKBody *_Nonnull b, int edge, int *_Nonnull out, int cap);
int dk_face_edges(const DKBody *_Nonnull b, int face, int *_Nonnull out, int cap);
typedef struct { double volume, area, center[3], inertia[9], lo[3], hi[3]; } DKMass;
bool dk_mass(const DKBody *_Nonnull b, DKMass *_Nonnull out);
bool dk_valid(const DKBody *_Nonnull b);
/// kind: 0 whole body, 1 face, 2 edge, 3 vertex
double dk_distance(const DKBody *_Nonnull a, int ka, int ia, const DKBody *_Nonnull b, int kb, int ib, double *_Nonnull pa, double *_Nonnull pb);

typedef struct {
  int nv; float *_Nonnull pos; float *_Nonnull nrm;
  int nt; int *_Nonnull tri; int *_Nonnull triFace;
  int ne; int *_Nonnull edgeStart; float *_Nonnull edgePts;
} DKMesh;
DKMesh *_Nullable dk_mesh(const DKBody *_Nonnull b, double linear, double angular);
void dk_mesh_free(DKMesh *_Nullable m);

/// Polylines: `start` has n+1 entries, `kind` is one number per line.
typedef struct { int n; int *_Nonnull start; int *_Nonnull kind; double *_Nonnull pts; } DKLines;
void dk_lines_free(DKLines *_Nullable l);
/// Drawing view with hidden lines worked out. kind 0 visible sharp, 1 visible smooth, 2 visible outline, 3 hidden. 2D points (z = 0).
DKLines *_Nullable dk_hidden_lines(const DKBody *_Nonnull const *_Nonnull b, int n, const DKPlane *_Nonnull view, double tol);
/// Closed outlines where a plane cuts the body, in plane coordinates (z = 0).
DKLines *_Nullable dk_section(const DKBody *_Nonnull b, const DKPlane *_Nonnull p, double tol);
/// An edge projected on a plane: writes one DKCurve (pts are in *pts, freed with dk_lines_free).
bool dk_project_edge(const DKBody *_Nonnull b, int edge, const DKPlane *_Nonnull p, DKCurve *_Nonnull out, DKLines *_Nullable *_Nonnull pts);

// Files
DKBody *_Nullable dk_read(const char *_Nonnull path, const char *_Nonnull tag);
bool dk_write_step(const DKBody *_Nonnull const *_Nonnull b, const char *_Nonnull const *_Nonnull names, const float *_Nonnull rgb, int n, const char *_Nonnull path);
bool dk_write_iges(const DKBody *_Nonnull const *_Nonnull b, int n, const char *_Nonnull path);
/// Sews triangles into a solid and merges flat neighbours.
DKBody *_Nullable dk_from_triangles(const float *_Nonnull pos, int nv, const int *_Nonnull tri, int nt, const char *_Nonnull tag);

#ifdef __cplusplus
}
#endif
