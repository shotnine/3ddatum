#include "common.hpp"
#include <BOPTools_AlgoTools3D.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Defeaturing.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepAlgoAPI_Splitter.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepCheck_Analyzer.hxx>
#include <BRepFilletAPI_MakeChamfer.hxx>
#include <BRepFilletAPI_MakeFillet.hxx>
#include <BRepLib.hxx>
#include <BRepOffsetAPI_DraftAngle.hxx>
#include <BRepOffsetAPI_MakeOffsetShape.hxx>
#include <BRepOffsetAPI_MakePipeShell.hxx>
#include <BRepOffsetAPI_MakeThickSolid.hxx>
#include <BRepOffsetAPI_ThruSections.hxx>
#include <BRepOffset_MakeOffset.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeCone.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <BRepPrimAPI_MakeSphere.hxx>
#include <BRepPrimAPI_MakeTorus.hxx>
#include <GC_MakeArcOfCircle.hxx>
#include <Geom2d_Line.hxx>
#include <GeomAPI_Interpolate.hxx>
#include <Geom_BezierCurve.hxx>
#include <Geom_BSplineCurve.hxx>
#include <Geom_CylindricalSurface.hxx>
#include <IntTools_Context.hxx>
#include <NCollection_HArray1.hxx>
#include <ShapeFix_Solid.hxx>
#include <ShapeUpgrade_UnifySameDomain.hxx>
#include <algorithm>
#include <cmath>
#include <cstring>

static thread_local std::string lastError;
void setError(const std::string &s) { lastError = s; }
const char *dk_error(void) { return lastError.c_str(); }
void dk_free(DKBody *b) { delete b; }

std::string shorten(const std::string &s) {
  if (s.size() <= 40) return s;
  unsigned long long h = 1469598103934665603ULL;
  for (unsigned char c : s) { h ^= c; h *= 1099511628211ULL; }
  char buf[24];
  snprintf(buf, sizeof buf, "~%016llx", h);
  return buf;
}

double sizeOf(const TopoDS_Shape &s) {
  Bnd_Box b;
  BRepBndLib::Add(s, b);
  if (b.IsVoid()) return 1;
  return std::max(1.0, std::sqrt(b.SquareExtent()));
}

TopoDS_Shape solidsOnly(const TopoDS_Shape &s) {
  ShapeIndex m;
  TopExp::MapShapes(s, TopAbs_SOLID, m);
  if (m.IsEmpty()) return {};
  if (m.Extent() == 1) return m(1);
  BRep_Builder b;
  TopoDS_Compound c;
  b.MakeCompound(c);
  for (int i = 1; i <= m.Extent(); i++) b.Add(c, m(i));
  return c;
}

DKBody *finish(const TopoDS_Shape &s, const NameMap &names, const std::string &tag) {
  if (s.IsNull()) throw Problem{"Nothing is left after this operation"};
  auto *b = new DKBody;
  b->shape = s;
  TopExp::MapShapes(s, TopAbs_FACE, b->faces);
  TopExp::MapShapes(s, TopAbs_EDGE, b->edges);
  TopExp::MapShapes(s, TopAbs_VERTEX, b->vertices);
  int fresh = 0;
  for (int i = 1; i <= b->faces.Extent(); i++) {
    const std::string *n = names.Seek(b->faces(i));
    b->faceNames.push_back(n ? *n : tag + "/x" + std::to_string(fresh++));
  }
  Parents up;
  TopExp::MapShapesAndAncestors(s, TopAbs_EDGE, TopAbs_FACE, up);
  for (int i = 1; i <= b->edges.Extent(); i++) {
    std::vector<std::string> n;
    if (const Shapes *fs = up.Seek(b->edges(i))) {
      ShapeSet seen;
      for (const TopoDS_Shape &f : *fs)
        if (seen.Add(f)) n.push_back(b->faceNames[b->faces.FindIndex(f) - 1]);
    }
    std::sort(n.begin(), n.end());
    std::string j;
    for (auto &x : n) j += (j.empty() ? "" : "|") + x;
    b->edgeNames.push_back(j);
  }
  return b;
}

gp_Ax3 frameOf(const DKPlane &p) {
  return gp_Ax3(gp_Pnt(p.o[0], p.o[1], p.o[2]), gp_Dir(p.z[0], p.z[1], p.z[2]), gp_Dir(p.x[0], p.x[1], p.x[2]));
}

// MARK: Sketch curves

std::vector<TopoDS_Edge> edgesOf(const DKPlane &p, const DKCurve *c, int n, IdMap *ids) {
  const gp_Ax3 f = frameOf(p);
  const gp_Ax2 ax = f.Ax2();
  auto at = [&](double x, double y) {
    return gp_Pnt(f.Location().XYZ() + f.XDirection().XYZ() * x + f.YDirection().XYZ() * y);
  };
  std::vector<TopoDS_Edge> out;
  for (int i = 0; i < n; i++) {
    const DKCurve &k = c[i];
    const double *v = k.v;
    TopoDS_Edge e;
    switch (k.kind) {
    case DK_LINE: {
      const gp_Pnt a = at(v[0], v[1]), b = at(v[2], v[3]);
      if (a.Distance(b) < 1e-6) continue;
      e = BRepBuilderAPI_MakeEdge(a, b);
      break;
    }
    case DK_ARC: {
      if (v[2] < 1e-6) continue;
      double a0 = v[3], a1 = v[4];
      while (a1 <= a0 + 1e-9) a1 += 2 * M_PI;
      e = BRepBuilderAPI_MakeEdge(gp_Circ(gp_Ax2(at(v[0], v[1]), ax.Direction(), ax.XDirection()), v[2]), a0, a1);
      break;
    }
    case DK_CIRCLE:
      if (v[2] < 1e-6) continue;
      e = BRepBuilderAPI_MakeEdge(gp_Circ(gp_Ax2(at(v[0], v[1]), ax.Direction(), ax.XDirection()), v[2]));
      break;
    case DK_ELLIPSE: {
      double a = v[2], b = v[3], r = v[4];
      if (a < 1e-6 || b < 1e-6) continue;
      if (b > a) { std::swap(a, b); r += M_PI / 2; }
      gp_Ax2 e2(at(v[0], v[1]), ax.Direction(), ax.XDirection());
      e2.Rotate(gp_Ax1(e2.Location(), ax.Direction()), r);
      e = BRepBuilderAPI_MakeEdge(gp_Elips(e2, a, b));
      break;
    }
    case DK_SPLINE: {
      if (k.npts < 2) continue;
      std::vector<gp_Pnt> pts;
      for (int j = 0; j < k.npts; j++) {
        gp_Pnt q = at(k.pts[2 * j], k.pts[2 * j + 1]);
        if (pts.empty() || pts.back().Distance(q) > 1e-5) pts.push_back(q);
      }
      const bool closed = v[0] != 0 && pts.size() > 2;
      if (closed && pts.front().Distance(pts.back()) < 1e-5) pts.pop_back();
      if (pts.size() < 2) continue;
      occ::handle<NCollection_HArray1<gp_Pnt>> arr = new NCollection_HArray1<gp_Pnt>(1, (int)pts.size());
      for (size_t j = 0; j < pts.size(); j++) arr->SetValue((int)j + 1, pts[j]);
      GeomAPI_Interpolate in(arr, closed, 1e-6);
      in.Perform();
      if (!in.IsDone()) throw Problem{"A spline in the sketch can't be drawn through its points"};
      e = BRepBuilderAPI_MakeEdge(in.Curve());
      break;
    }
    case DK_BEZIER: {
      if (k.npts < 2) continue;
      NCollection_Array1<gp_Pnt> poles(1, k.npts);
      double len = 0;
      for (int j = 0; j < k.npts; j++) {
        poles.SetValue(j + 1, at(k.pts[2 * j], k.pts[2 * j + 1]));
        if (j) len += poles(j).Distance(poles(j + 1));
      }
      if (len < 1e-6) continue;
      if (k.npts == 2) e = BRepBuilderAPI_MakeEdge(poles(1), poles(2));
      else e = BRepBuilderAPI_MakeEdge(occ::handle<Geom_Curve>(new Geom_BezierCurve(poles)));
      break;
    }
    }
    if (e.IsNull()) continue;
    if (ids) ids->Bind(e, k.id);
    out.push_back(e);
  }
  return out;
}

/// Loose ends of lines inside an area stay in the face as internal edges; solids must not get them.
static TopoDS_Face withoutLooseEnds(const TopoDS_Face &f) {
  bool loose = false;
  for (TopExp_Explorer x(f, TopAbs_EDGE); x.More(); x.Next())
    if (x.Current().Orientation() == TopAbs_INTERNAL || x.Current().Orientation() == TopAbs_EXTERNAL) loose = true;
  if (!loose) return f;
  BRep_Builder b;
  TopoDS_Face out = TopoDS::Face(f.EmptyCopied());
  for (TopoDS_Iterator w(f); w.More(); w.Next()) {
    if (w.Value().ShapeType() != TopAbs_WIRE) continue;
    TopoDS_Wire nw;
    b.MakeWire(nw);
    int n = 0;
    for (TopoDS_Iterator e(w.Value()); e.More(); e.Next())
      if (e.Value().Orientation() == TopAbs_FORWARD || e.Value().Orientation() == TopAbs_REVERSED) { b.Add(nw, e.Value()); n++; }
    if (n) { nw.Closed(true); b.Add(out, nw.Oriented(w.Value().Orientation())); }
  }
  return out;
}

DKRegions *dk_regions(const DKPlane *p, const DKCurve *c, int n) {
  return guard("Finding closed areas", [&]() -> DKRegions * {
    auto r = std::make_unique<DKRegions>();
    r->frame = frameOf(*p);
    IdMap ids;
    std::vector<TopoDS_Edge> edges = edgesOf(*p, c, n, &ids);
    if (edges.empty()) return r.release();
    Bnd_Box box;
    Shapes tools;
    for (auto &e : edges) { BRepBndLib::Add(e, box); tools.Append(e); }
    const double half = std::sqrt(box.SquareExtent()) * 2 + 10;
    double x0, y0, z0, x1, y1, z1;
    box.Get(x0, y0, z0, x1, y1, z1);
    const gp_Pnt mid((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2);
    const gp_Pln plane(r->frame);
    double u, v;
    { const gp_Vec d(r->frame.Location(), mid); u = d.Dot(gp_Vec(r->frame.XDirection())); v = d.Dot(gp_Vec(r->frame.YDirection())); }
    const TopoDS_Face sheet = BRepBuilderAPI_MakeFace(plane, u - half, u + half, v - half, v + half);
    ShapeIndex rim;
    TopExp::MapShapes(sheet, TopAbs_VERTEX, rim);
    Shapes args;
    args.Append(sheet);
    BRepAlgoAPI_Splitter s;
    s.SetArguments(args);
    s.SetTools(tools);
    s.SetFuzzyValue(1e-5);
    s.Build();
    if (!s.IsDone()) throw Problem{"The sketch's lines could not be turned into areas"};
    for (auto &e : edges) {
      const int id = ids.Find(e);
      const Shapes m = s.Modified(e);
      if (m.IsEmpty()) r->ids.Bind(e, id);
      for (const TopoDS_Shape &q : m) if (!r->ids.IsBound(q)) r->ids.Bind(q, id);
    }
    for (TopExp_Explorer x(s.Shape(), TopAbs_FACE); x.More(); x.Next()) {
      bool outer = false;
      for (TopExp_Explorer e(x.Current(), TopAbs_EDGE); e.More() && !outer; e.Next())
        if (!r->ids.IsBound(e.Current())) outer = true;
      if (outer) continue;
      TopoDS_Face f = withoutLooseEnds(TopoDS::Face(x.Current()));
      GProp_GProps g;
      BRepGProp::SurfaceProperties(f, g);
      if (std::abs(g.Mass()) > 1e-6) r->faces.push_back(f);
    }
    return r.release();
  });
}

static gp_Vec outwardNormal(const TopoDS_Face &f) {
  BRepAdaptor_Surface s(f);
  gp_Pnt p;
  gp_Vec u, v;
  s.D1(0, 0, p, u, v);
  gp_Vec n = u.Crossed(v);
  if (f.Orientation() == TopAbs_REVERSED) n.Reverse();
  return n;
}

DKRegions *dk_regions_of_face(const DKBody *b, int face) {
  return guard("Using the face", [&]() -> DKRegions * {
    const TopoDS_Face f = TopoDS::Face(b->faces(face + 1));
    BRepAdaptor_Surface s(f);
    if (s.GetType() != GeomAbs_Plane) throw Problem{"Only flat faces can be used as a profile"};
    auto r = std::make_unique<DKRegions>();
    r->frame = s.Plane().Position();
    if (r->frame.Direction().Dot(gp_Dir(outwardNormal(f))) < 0) r->frame.ZReverse();
    for (TopExp_Explorer x(f, TopAbs_EDGE); x.More(); x.Next()) {
      if (r->ids.IsBound(x.Current())) continue;
      const std::string &n = b->edgeNames[b->edges.FindIndex(x.Current()) - 1];
      auto it = std::find(r->extra.begin(), r->extra.end(), n);
      r->ids.Bind(x.Current(), -1 - (int)(it - r->extra.begin()));
      if (it == r->extra.end()) r->extra.push_back(n);
    }
    r->faces.push_back(f);
    return r.release();
  });
}

void dk_regions_free(DKRegions *r) { delete r; }
int dk_regions_count(const DKRegions *r) { return (int)r->faces.size(); }
double dk_region_area(const DKRegions *r, int i) {
  GProp_GProps g;
  BRepGProp::SurfaceProperties(r->faces[i], g);
  return std::abs(g.Mass());
}
void dk_region_point(const DKRegions *r, int i, double *o) {
  gp_Pnt p;
  gp_Pnt2d q;
  occ::handle<IntTools_Context> ctx = new IntTools_Context;
  bool ok = false;
  try { ok = BOPTools_AlgoTools3D::PointInFace(r->faces[i], p, q, ctx) == 0; } catch (...) {}
  if (!ok) {
    GProp_GProps g;
    BRepGProp::SurfaceProperties(r->faces[i], g);
    p = g.CentreOfMass();
  }
  o[0] = p.X(); o[1] = p.Y(); o[2] = p.Z();
}
int dk_region_curves(const DKRegions *r, int i, int *ids, int cap) {
  int n = 0;
  for (TopExp_Explorer x(r->faces[i], TopAbs_EDGE); x.More() && n < cap; x.Next())
    if (const int *id = r->ids.Seek(x.Current())) if (std::find(ids, ids + n, *id) == ids + n) ids[n++] = *id;
  return n;
}
DKBody *dk_region_body(const DKRegions *r, int i) {
  return guard("Showing the area", [&] { return finish(r->faces[i], NameMap(), "region"); });
}

// MARK: Making solids

static std::string curveName(const DKRegions &r, int id) {
  return id < 0 ? "<" + shorten(r.extra[-1 - id]) + ">" : std::to_string(id);
}

/// Joins the picked areas where they touch, and keeps track of which sketch curve each edge is.
static std::vector<TopoDS_Face> merged(const DKRegions &r, const int *idx, int n, IdMap &ids) {
  if (n < 1) throw Problem{"Pick at least one closed area"};
  for (int i = 0; i < n; i++) if (idx[i] < 0 || idx[i] >= (int)r.faces.size()) throw Problem{"A picked area no longer exists"};
  ids = r.ids;
  if (n == 1) return {r.faces[idx[0]]};
  Shapes a, t;
  a.Append(r.faces[idx[0]]);
  for (int i = 1; i < n; i++) t.Append(r.faces[idx[i]]);
  BRepAlgoAPI_Fuse f;
  f.SetArguments(a);
  f.SetTools(t);
  f.Build();
  if (!f.IsDone() || f.HasErrors()) throw Problem{"The picked areas could not be joined"};
  f.SimplifyResult(false);
  for (IdMap::Iterator it(r.ids); it.More(); it.Next())
    for (const TopoDS_Shape &m : f.Modified(it.Key())) if (!ids.IsBound(m)) ids.Bind(m, it.Value());
  std::vector<TopoDS_Face> out;
  for (TopExp_Explorer x(f.Shape(), TopAbs_FACE); x.More(); x.Next()) out.push_back(withoutLooseEnds(TopoDS::Face(x.Current())));
  return out;
}

static TopoDS_Shape gather(const std::vector<TopoDS_Shape> &v) {
  if (v.size() == 1) return v[0];
  BRep_Builder b;
  TopoDS_Compound c;
  b.MakeCompound(c);
  for (auto &s : v) b.Add(c, s);
  return c;
}

static void nameSides(BRepBuilderAPI_MakeShape &m, const TopoDS_Shape &profile, const DKRegions &r, const IdMap &ids, const std::string &tag, NameMap &names) {
  for (TopExp_Explorer x(profile, TopAbs_EDGE); x.More(); x.Next()) {
    const int *id = ids.Seek(x.Current());
    const std::string n = tag + "/s" + (id ? curveName(r, *id) : "?");
    for (const TopoDS_Shape &g : m.Generated(x.Current()))
      if (g.ShapeType() == TopAbs_FACE && !names.IsBound(g)) names.Bind(g, n);
  }
}
static void nameAll(const TopoDS_Shape &s, const std::string &n, NameMap &names) {
  if (s.IsNull()) return;
  for (TopExp_Explorer x(s, TopAbs_FACE); x.More(); x.Next()) if (!names.IsBound(x.Current())) names.Bind(x.Current(), n);
}

static TopoDS_Shape outward(TopoDS_Shape s) {
  for (TopExp_Explorer x(s, TopAbs_SOLID); x.More(); x.Next()) {
    GProp_GProps g;
    BRepGProp::VolumeProperties(x.Current(), g);
    if (g.Mass() < 0) return s.Reversed();
    break;
  }
  return s;
}

DKBody *dk_extrude(const DKRegions *r, const int *idx, int n, double from, double to, double taper, const char *tag) {
  return guard("Extrude", [&]() -> DKBody * {
    if (std::abs(to - from) < 1e-5) throw Problem{"The distance is zero"};
    IdMap ids;
    const std::vector<TopoDS_Face> faces = merged(*r, idx, n, ids);
    const gp_Vec z(r->frame.Direction());
    std::vector<TopoDS_Shape> solids;
    NameMap names;
    for (TopoDS_Face f : faces) {
      gp_Trsf move;
      move.SetTranslation(z * from);
      BRepBuilderAPI_Transform mv(f, move, false);
      IdMap here;
      for (TopExp_Explorer x(f, TopAbs_EDGE); x.More(); x.Next())
        if (const int *id = ids.Seek(x.Current())) { const TopoDS_Shape q = mv.ModifiedShape(x.Current()); if (!here.IsBound(q)) here.Bind(q, *id); }
      const TopoDS_Shape base = mv.Shape();
      BRepPrimAPI_MakePrism m(base, z * (to - from));
      if (!m.IsDone()) throw Problem{"The profile could not be extruded"};
      NameMap own;
      nameSides(m, base, *r, here, tag, own);
      nameAll(m.FirstShape(), std::string(tag) + "/start", own);
      nameAll(m.LastShape(), std::string(tag) + "/end", own);
      TopoDS_Shape s = m.Shape();
      if (std::abs(taper) > 1e-6) {
        const gp_Pln neutral(gp_Pnt(r->frame.Location().XYZ() + r->frame.Direction().XYZ() * from), r->frame.Direction());
        BRepOffsetAPI_DraftAngle d(s);
        for (TopExp_Explorer x(s, TopAbs_FACE); x.More(); x.Next()) {
          const std::string *nm = own.Seek(x.Current());
          if (!nm || *nm == std::string(tag) + "/start" || *nm == std::string(tag) + "/end") continue;
          d.Add(TopoDS::Face(x.Current()), r->frame.Direction(), to > from ? -taper : taper, neutral);
          if (!d.AddDone()) throw Problem{"This profile can't be tapered: taper works on straight and round sides"};
        }
        d.Build();
        if (!d.IsDone()) throw Problem{"The taper is too steep for this shape"};
        NameMap moved;
        for (NameMap::Iterator it(own); it.More(); it.Next()) {
          const TopoDS_Shape q = d.ModifiedShape(it.Key());
          if (!moved.IsBound(q)) moved.Bind(q, it.Value());
        }
        own = moved;
        s = d.Shape();
      }
      solids.push_back(outward(s));
      for (NameMap::Iterator it(own); it.More(); it.Next()) if (!names.IsBound(it.Key())) names.Bind(it.Key(), it.Value());
    }
    return finish(gather(solids), names, tag);
  });
}

DKBody *dk_revolve(const DKRegions *r, const int *idx, int n, const double *o, const double *d, double a0, double a1, const char *tag) {
  return guard("Revolve", [&]() -> DKBody * {
    if (std::abs(a1 - a0) < 1e-6) throw Problem{"The angle is zero"};
    IdMap ids;
    const std::vector<TopoDS_Face> faces = merged(*r, idx, n, ids);
    const gp_Ax1 ax(gp_Pnt(o[0], o[1], o[2]), gp_Dir(d[0], d[1], d[2]));
    const bool full = std::abs(a1 - a0) > 2 * M_PI - 1e-6;
    std::vector<TopoDS_Shape> solids;
    NameMap names;
    for (const TopoDS_Face &f : faces) {
      gp_Trsf t;
      t.SetRotation(ax, a0);
      BRepBuilderAPI_Transform mv(f, t, false);
      IdMap here;
      for (TopExp_Explorer x(f, TopAbs_EDGE); x.More(); x.Next())
        if (const int *id = ids.Seek(x.Current())) { const TopoDS_Shape q = mv.ModifiedShape(x.Current()); if (!here.IsBound(q)) here.Bind(q, *id); }
      const TopoDS_Shape base = mv.Shape();
      auto m = full ? BRepPrimAPI_MakeRevol(base, ax) : BRepPrimAPI_MakeRevol(base, ax, a1 - a0);
      m.Build();
      if (!m.IsDone()) throw Problem{"The profile crosses the axis"};
      nameSides(m, base, *r, here, tag, names);
      if (!full) {
        nameAll(m.FirstShape(), std::string(tag) + "/start", names);
        nameAll(m.LastShape(), std::string(tag) + "/end", names);
      }
      solids.push_back(outward(m.Shape()));
    }
    return finish(gather(solids), names, tag);
  });
}

static TopoDS_Wire chain(const std::vector<TopoDS_Edge> &edges) {
  Shapes l;
  for (auto &e : edges) l.Append(e);
  BRepBuilderAPI_MakeWire w;
  w.Add(l);
  if (!w.IsDone()) throw Problem{"The path must be one connected line"};
  return w.Wire();
}

DKBody *dk_sweep(const DKRegions *r, const int *idx, int n, const DKPlane *pp, const DKCurve *path, int npath, const char *tag) {
  return guard("Sweep", [&]() -> DKBody * {
    IdMap ids;
    const std::vector<TopoDS_Face> faces = merged(*r, idx, n, ids);
    const std::vector<TopoDS_Edge> pe = edgesOf(*pp, path, npath, nullptr);
    if (pe.empty()) throw Problem{"Pick a path"};
    const TopoDS_Wire spine = chain(pe);
    NameMap names;
    std::vector<TopoDS_Shape> solids;
    for (const TopoDS_Face &f : faces) {
      const TopoDS_Wire outer = BRepTools::OuterWire(f);
      auto pipe = [&](const TopoDS_Wire &w) {
        BRepOffsetAPI_MakePipeShell m(spine);
        m.SetMode(false);
        m.SetTransitionMode(BRepBuilderAPI_RightCorner);
        m.Add(w, false, false);
        if (!m.IsReady()) throw Problem{"The profile can't follow this path"};
        m.Build();
        if (!m.IsDone() || !m.MakeSolid()) throw Problem{"The profile can't follow this path without running into itself"};
        nameSides(m, w, *r, ids, tag, names);
        nameAll(m.FirstShape(), std::string(tag) + "/start", names);
        nameAll(m.LastShape(), std::string(tag) + "/end", names);
        return outward(m.Shape());
      };
      TopoDS_Shape s = pipe(outer);
      Shapes holes;
      for (TopExp_Explorer x(f, TopAbs_WIRE); x.More(); x.Next())
        if (!x.Current().IsSame(outer)) holes.Append(pipe(TopoDS::Wire(x.Current())));
      if (!holes.IsEmpty()) {
        BRepAlgoAPI_Cut c;
        Shapes a;
        a.Append(s);
        c.SetArguments(a);
        c.SetTools(holes);
        c.Build();
        if (!c.IsDone() || c.HasErrors()) throw Problem{"The hollow part of the profile could not be cut out"};
        NameMap moved = names;
        for (NameMap::Iterator it(names); it.More(); it.Next())
          for (const TopoDS_Shape &q : c.Modified(it.Key())) if (!moved.IsBound(q)) moved.Bind(q, it.Value());
        names = moved;
        s = c.Shape();
      }
      solids.push_back(s);
    }
    return finish(gather(solids), names, tag);
  });
}

DKBody *dk_loft(const DKRegions *const *r, const int *idx, int n, bool ruled, const char *tag) {
  return guard("Loft", [&]() -> DKBody * {
    if (n < 2) throw Problem{"A loft needs two or more profiles"};
    BRepOffsetAPI_ThruSections m(true, ruled, 1e-5);
    m.CheckCompatibility(true);
    m.SetMutableInput(false);
    TopoDS_Wire first;
    for (int i = 0; i < n; i++) {
      if (idx[i] < 0 || idx[i] >= (int)r[i]->faces.size()) throw Problem{"A picked area no longer exists"};
      const TopoDS_Wire w = BRepTools::OuterWire(r[i]->faces[idx[i]]);
      if (i == 0) first = w;
      m.AddWire(w);
    }
    m.Build();
    if (!m.IsDone()) throw Problem{"These profiles can't be blended"};
    NameMap names;
    nameSides(m, first, *r[0], r[0]->ids, tag, names);
    nameAll(m.FirstShape(), std::string(tag) + "/start", names);
    nameAll(m.LastShape(), std::string(tag) + "/end", names);
    return finish(outward(m.Shape()), names, tag);
  });
}

static DKBody *primitive(const TopoDS_Shape &s, const char *tag) { return finish(s, NameMap(), tag); }
DKBody *dk_box(double x, double y, double z, const char *tag) {
  return guard("Box", [&] { return primitive(BRepPrimAPI_MakeBox(gp_Pnt(-x / 2, -y / 2, 0), x, y, z).Shape(), tag); });
}
DKBody *dk_cylinder(double r1, double r2, double h, const char *tag) {
  return guard("Cylinder", [&] {
    return primitive(std::abs(r1 - r2) < 1e-9 ? BRepPrimAPI_MakeCylinder(r1, h).Shape() : BRepPrimAPI_MakeCone(r1, r2, h).Shape(), tag);
  });
}
DKBody *dk_sphere(double r, const char *tag) { return guard("Sphere", [&] { return primitive(BRepPrimAPI_MakeSphere(r).Shape(), tag); }); }
DKBody *dk_torus(double a, double b, const char *tag) { return guard("Torus", [&] { return primitive(BRepPrimAPI_MakeTorus(a, b).Shape(), tag); }); }

DKBody *dk_coil(double radius, double pitch, double height, double depth, double base, double tip, bool left, const char *tag) {
  return guard("Coil", [&]() -> DKBody * {
    if (radius <= 0 || pitch <= 0 || height <= 0) throw Problem{"The coil needs a radius, pitch and height"};
    if (height / pitch > 200) throw Problem{"That is more than 200 turns"};
    const double turns = height / pitch, tau = 2 * M_PI;
    occ::handle<Geom_CylindricalSurface> cyl = new Geom_CylindricalSurface(gp_Ax3(gp::XOY()), radius);
    const gp_Dir2d dir(left ? -tau : tau, pitch);
    occ::handle<Geom2d_Line> line = new Geom2d_Line(gp_Pnt2d(0, 0), dir);
    TopoDS_Edge e = BRepBuilderAPI_MakeEdge(line, cyl, 0, turns * std::sqrt(tau * tau + pitch * pitch));
    BRepLib::BuildCurves3d(e);
    const TopoDS_Wire spine = BRepBuilderAPI_MakeWire(e);
    // The root sits slightly inside the cylinder so that joining and cutting never meet it exactly.
    const double sink = (depth > 0 ? -1 : 1) * std::min(std::abs(depth) * 0.1, 0.05);
    BRepBuilderAPI_MakePolygon poly;
    poly.Add(gp_Pnt(radius + sink, 0, -base / 2));
    poly.Add(gp_Pnt(radius + depth, 0, -tip / 2));
    if (tip > 1e-6) poly.Add(gp_Pnt(radius + depth, 0, tip / 2));
    poly.Add(gp_Pnt(radius + sink, 0, base / 2));
    poly.Close();
    BRepOffsetAPI_MakePipeShell m(spine);
    m.SetMode(gp_Dir(0, 0, 1));
    m.Add(poly.Wire());
    m.Build();
    if (!m.IsDone() || !m.MakeSolid()) throw Problem{"The coil could not be made"};
    return finish(outward(m.Shape()), NameMap(), tag);
  });
}

// MARK: Changing solids

DKBody *dk_boolean(int op, const DKBody *a, const DKBody *const *b, int n) {
  return guard(op == DK_JOIN ? "Join" : op == DK_CUT ? "Cut" : "Intersect", [&]() -> DKBody * {
    Shapes args, tools;
    args.Append(a->shape);
    for (int i = 0; i < n; i++) tools.Append(b[i]->shape);
    BRepAlgoAPI_BooleanOperation m;
    m.SetOperation(op == DK_JOIN ? BOPAlgo_FUSE : op == DK_CUT ? BOPAlgo_CUT : BOPAlgo_COMMON);
    m.SetArguments(args);
    m.SetTools(tools);
    m.SetNonDestructive(true);
    m.SetRunParallel(true);
    m.SetFuzzyValue(1e-5);
    m.Build();
    if (!m.IsDone() || m.HasErrors()) throw Problem{"The bodies could not be combined"};
    m.SimplifyResult();
    NameMap names;
    carry(m, *a, names);
    for (int i = 0; i < n; i++) carry(m, *b[i], names);
    return finish(solidsOnly(m.Shape()), names, "b");
  });
}

template <class M> static DKBody *rounded(M &m, const DKBody *b, const int *edges, int n, const std::string &tag, const char *fail) {
  m.Build();
  if (!m.IsDone()) throw Problem{fail};
  NameMap names;
  for (int i = 0; i < n; i++)
    for (const TopoDS_Shape &g : m.Generated(b->edges(edges[i] + 1)))
      if (g.ShapeType() == TopAbs_FACE && !names.IsBound(g)) names.Bind(g, tag + "/r" + shorten(b->edgeNames[edges[i]]));
  carry(m, *b, names);
  const TopoDS_Shape s = solidsOnly(m.Shape());
  if (s.IsNull() || !BRepCheck_Analyzer(s).IsValid()) throw Problem{fail};
  return finish(s, names, tag);
}

static void checkEdges(const DKBody *b, const int *e, int n) {
  if (n < 1) throw Problem{"Pick one or more edges"};
  for (int i = 0; i < n; i++) if (e[i] < 0 || e[i] >= b->edges.Extent()) throw Problem{"A picked edge no longer exists"};
}
static void checkFaces(const DKBody *b, const int *f, int n) {
  if (n < 1) throw Problem{"Pick one or more faces"};
  for (int i = 0; i < n; i++) if (f[i] < 0 || f[i] >= b->faces.Extent()) throw Problem{"A picked face no longer exists"};
}

DKBody *dk_fillet(const DKBody *b, const int *edges, int n, double r, const char *tag) {
  return guard("Fillet", [&]() -> DKBody * {
    checkEdges(b, edges, n);
    if (r <= 1e-6) throw Problem{"The radius must be more than zero"};
    BRepFilletAPI_MakeFillet m(b->shape);
    for (int i = 0; i < n; i++) if (m.Contour(TopoDS::Edge(b->edges(edges[i] + 1))) == 0) m.Add(r, TopoDS::Edge(b->edges(edges[i] + 1)));
    return rounded(m, b, edges, n, tag, "The radius is too large for these edges");
  });
}
DKBody *dk_chamfer(const DKBody *b, const int *edges, int n, double d, const char *tag) {
  return guard("Chamfer", [&]() -> DKBody * {
    checkEdges(b, edges, n);
    if (d <= 1e-6) throw Problem{"The distance must be more than zero"};
    BRepFilletAPI_MakeChamfer m(b->shape);
    for (int i = 0; i < n; i++) if (m.Contour(TopoDS::Edge(b->edges(edges[i] + 1))) == 0) m.Add(d, TopoDS::Edge(b->edges(edges[i] + 1)));
    return rounded(m, b, edges, n, tag, "The distance is too large for these edges");
  });
}

DKBody *dk_shell(const DKBody *b, const int *faces, int n, double t, const char *tag) {
  return guard("Shell", [&]() -> DKBody * {
    if (std::abs(t) < 1e-6) throw Problem{"The thickness is zero"};
    NameMap names;
    const char *fail = "The walls are too thick for this shape";
    if (n == 0) {
      BRepOffsetAPI_MakeOffsetShape o;
      o.PerformByJoin(b->shape, -std::abs(t), 1e-4, BRepOffset_Skin, false, false, GeomAbs_Intersection);
      if (!o.IsDone()) throw Problem{fail};
      TopoDS_Shape in = o.Shape();
      if (in.ShapeType() == TopAbs_SHELL) { BRep_Builder bb; TopoDS_Solid s; bb.MakeSolid(s); bb.Add(s, in); in = s; }
      in = outward(in);
      for (int i = 1; i <= b->faces.Extent(); i++)
        for (const TopoDS_Shape &g : o.Generated(b->faces(i))) if (g.ShapeType() == TopAbs_FACE && !names.IsBound(g)) names.Bind(g, std::string(tag) + "/i" + shorten(b->faceNames[i - 1]));
      std::unique_ptr<DKBody> inner(finish(in, names, tag));
      const DKBody *list[1] = {inner.get()};
      DKBody *res = dk_boolean(DK_CUT, b, list, 1);
      if (!res) throw Problem{fail};
      return res;
    }
    checkFaces(b, faces, n);
    Shapes open;
    for (int i = 0; i < n; i++) open.Append(b->faces(faces[i] + 1));
    BRepOffsetAPI_MakeThickSolid m;
    m.MakeThickSolidByJoin(b->shape, open, -t, 1e-4, BRepOffset_Skin, false, false, GeomAbs_Intersection);
    if (!m.IsDone()) {
      m.MakeThickSolidByJoin(b->shape, open, -t, 1e-4, BRepOffset_Skin, false, false, GeomAbs_Arc);
      if (!m.IsDone()) throw Problem{fail};
    }
    for (int i = 1; i <= b->faces.Extent(); i++)
      for (const TopoDS_Shape &g : m.Generated(b->faces(i)))
        if (g.ShapeType() == TopAbs_FACE && !names.IsBound(g)) names.Bind(g, std::string(tag) + "/i" + shorten(b->faceNames[i - 1]));
    carry(m, *b, names);
    const TopoDS_Shape s = outward(solidsOnly(m.Shape()));
    if (s.IsNull() || !BRepCheck_Analyzer(s).IsValid()) throw Problem{fail};
    return finish(s, names, tag);
  });
}

DKBody *dk_draft(const DKBody *b, const int *faces, int n, const DKPlane *p, double angle) {
  return guard("Draft", [&]() -> DKBody * {
    checkFaces(b, faces, n);
    const gp_Ax3 f = frameOf(*p);
    BRepOffsetAPI_DraftAngle d(b->shape);
    for (int i = 0; i < n; i++) {
      d.Add(TopoDS::Face(b->faces(faces[i] + 1)), f.Direction(), angle, gp_Pln(f));
      if (!d.AddDone()) throw Problem{"One of the faces can't be drafted from this plane"};
    }
    d.Build();
    if (!d.IsDone()) throw Problem{"The draft angle is too steep"};
    NameMap names;
    for (int i = 1; i <= b->faces.Extent(); i++) {
      const TopoDS_Shape q = d.ModifiedShape(b->faces(i));
      if (!names.IsBound(q)) names.Bind(q, b->faceNames[i - 1]);
    }
    return finish(d.Shape(), names, "d");
  });
}

DKBody *dk_offset_faces(const DKBody *b, const int *faces, int n, double dist) {
  return guard("Offset face", [&]() -> DKBody * {
    checkFaces(b, faces, n);
    if (std::abs(dist) < 1e-6) throw Problem{"The distance is zero"};
    BRepOffset_MakeOffset m;
    m.Initialize(b->shape, 0, 1e-4, BRepOffset_Skin, false, false, GeomAbs_Intersection);
    for (int i = 0; i < n; i++) m.SetOffsetOnFace(TopoDS::Face(b->faces(faces[i] + 1)), dist);
    m.MakeOffsetShape();
    if (!m.IsDone()) throw Problem{"The face can't move that far"};
    NameMap names;
    for (int i = 1; i <= b->faces.Extent(); i++) {
      for (const Shapes &l : {Shapes(m.Generated(b->faces(i))), Shapes(m.Modified(b->faces(i)))})
        for (const TopoDS_Shape &g : l) if (g.ShapeType() == TopAbs_FACE && !names.IsBound(g)) names.Bind(g, b->faceNames[i - 1]);
    }
    TopoDS_Shape s = m.Shape();
    if (s.ShapeType() == TopAbs_SHELL) { BRep_Builder bb; TopoDS_Solid q; bb.MakeSolid(q); bb.Add(q, s); s = q; }
    s = outward(s);
    if (!BRepCheck_Analyzer(s).IsValid()) throw Problem{"The face can't move that far"};
    return finish(s, names, "o");
  });
}

DKBody *dk_delete_faces(const DKBody *b, const int *faces, int n) {
  return guard("Delete face", [&]() -> DKBody * {
    checkFaces(b, faces, n);
    BRepAlgoAPI_Defeaturing d;
    d.SetShape(b->shape);
    for (int i = 0; i < n; i++) d.AddFaceToRemove(b->faces(faces[i] + 1));
    d.Build();
    if (!d.IsDone() || d.HasErrors() || d.HasWarnings()) throw Problem{"The gap left by these faces can't be closed"};
    NameMap names;
    carry(d, *b, names);
    return finish(solidsOnly(d.Shape()), names, "z");
  });
}

DKBody *dk_transform(const DKBody *b, const double *m, const char *tag) {
  return guard("Move", [&]() -> DKBody * {
    gp_Trsf t;
    t.SetValues(m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], m[9], m[10], m[11]);
    BRepBuilderAPI_Transform q(b->shape, t, true);
    NameMap names;
    const std::string pre = tag;
    for (int i = 1; i <= b->faces.Extent(); i++) {
      const TopoDS_Shape s = q.ModifiedShape(b->faces(i));
      if (!names.IsBound(s)) names.Bind(s, pre.empty() ? b->faceNames[i - 1] : pre + ":" + shorten(b->faceNames[i - 1]));
    }
    return finish(outward(q.Shape()), names, "m");
  });
}

DKBody *dk_split(const DKBody *b, const DKPlane *p, const char *tag) {
  return guard("Split", [&]() -> DKBody * {
    const gp_Ax3 f = frameOf(*p);
    Bnd_Box box;
    BRepBndLib::Add(b->shape, box);
    box.Add(f.Location());
    const double h = std::sqrt(box.SquareExtent()) * 2 + 10;
    const TopoDS_Face sheet = BRepBuilderAPI_MakeFace(gp_Pln(f), -h, h, -h, h);
    Shapes a, t;
    a.Append(b->shape);
    t.Append(sheet);
    BRepAlgoAPI_Splitter s;
    s.SetArguments(a);
    s.SetTools(t);
    s.SetNonDestructive(true);
    s.Build();
    if (!s.IsDone() || s.HasErrors()) throw Problem{"The body could not be split"};
    NameMap names;
    carry(s, *b, names);
    for (const TopoDS_Shape &q : s.Modified(sheet)) if (!names.IsBound(q)) names.Bind(q, std::string(tag) + "/cut");
    const TopoDS_Shape r = solidsOnly(s.Shape());
    ShapeIndex solids;
    TopExp::MapShapes(r, TopAbs_SOLID, solids);
    if (solids.Extent() < 2) throw Problem{"The plane doesn't cross the body"};
    return finish(r, names, tag);
  });
}

int dk_solid_count(const DKBody *b) {
  ShapeIndex m;
  TopExp::MapShapes(b->shape, TopAbs_SOLID, m);
  return m.Extent();
}
DKBody *dk_solid(const DKBody *b, int i) {
  return guard("Separating bodies", [&]() -> DKBody * {
    ShapeIndex m;
    TopExp::MapShapes(b->shape, TopAbs_SOLID, m);
    NameMap names;
    for (int k = 1; k <= b->faces.Extent(); k++) names.Bind(b->faces(k), b->faceNames[k - 1]);
    return finish(m(i + 1), names, "p");
  });
}
bool dk_valid(const DKBody *b) { return guard("Check", [&] { return BRepCheck_Analyzer(b->shape).IsValid(); }); }
