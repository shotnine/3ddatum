#include "common.hpp"
#include <BRepAlgoAPI_Section.hxx>
#include <BRepBuilderAPI_MakeShapeOnMesh.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <TopLoc_Location.hxx>
#include <BRepCheck_Analyzer.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepExtrema_DistShapeShape.hxx>
#include <BRepLib.hxx>
#include <BRepLib_ToolTriangulatedShape.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRepTools_WireExplorer.hxx>
#include <GCPnts_AbscissaPoint.hxx>
#include <GCPnts_TangentialDeflection.hxx>
#include <HLRAlgo_Projector.hxx>
#include <HLRBRep_Algo.hxx>
#include <HLRBRep_HLRToShape.hxx>
#include <IGESControl_Controller.hxx>
#include <IGESControl_Reader.hxx>
#include <IGESControl_Writer.hxx>
#include <Interface_Static.hxx>
#include <NCollection_HSequence.hxx>
#include <Poly_PolygonOnTriangulation.hxx>
#include <Poly_Triangulation.hxx>
#include <Quantity_Color.hxx>
#include <STEPCAFControl_Writer.hxx>
#include <STEPControl_Reader.hxx>
#include <ShapeAnalysis_FreeBounds.hxx>
#include <ShapeFix_Shape.hxx>
#include <ShapeUpgrade_UnifySameDomain.hxx>
#include <TCollection_ExtendedString.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_ColorTool.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>

static void put(double *o, const gp_XYZ &p) { o[0] = p.X(); o[1] = p.Y(); o[2] = p.Z(); }

int dk_face_count(const DKBody *b) { return b->faces.Extent(); }
int dk_edge_count(const DKBody *b) { return b->edges.Extent(); }
int dk_vertex_count(const DKBody *b) { return b->vertices.Extent(); }
const char *dk_face_name(const DKBody *b, int i) { return b->faceNames[i].c_str(); }
const char *dk_edge_name(const DKBody *b, int i) { return b->edgeNames[i].c_str(); }

bool dk_face_info(const DKBody *b, int i, DKFaceInfo *o) {
  return guard("Measuring the face", [&]() -> bool {
    if (i < 0 || i >= b->faces.Extent()) return false;
    memset(o, 0, sizeof *o);
    const TopoDS_Face f = TopoDS::Face(b->faces(i + 1));
    GProp_GProps g;
    BRepGProp::SurfaceProperties(f, g);
    o->area = std::abs(g.Mass());
    put(o->center, g.CentreOfMass().XYZ());
    BRepAdaptor_Surface s(f);
    const double u = (s.FirstUParameter() + s.LastUParameter()) / 2, v = (s.FirstVParameter() + s.LastVParameter()) / 2;
    gp_Pnt p;
    gp_Vec du, dv;
    s.D1(std::isfinite(u) && std::abs(u) < 1e50 ? u : 0, std::isfinite(v) && std::abs(v) < 1e50 ? v : 0, p, du, dv);
    gp_Vec n = du.Crossed(dv);
    if (n.Magnitude() > 1e-12) { n.Normalize(); if (f.Orientation() == TopAbs_REVERSED) n.Reverse(); put(o->normal, n.XYZ()); }
    auto axis = [&](const gp_Ax1 &a, double r) { put(o->axisO, a.Location().XYZ()); put(o->axisD, a.Direction().XYZ()); o->radius = r; };
    switch (s.GetType()) {
    case GeomAbs_Plane: o->type = DK_PLANE; put(o->axisO, s.Plane().Location().XYZ()); put(o->axisD, n.XYZ()); break;
    case GeomAbs_Cylinder: o->type = DK_CYLINDER; axis(s.Cylinder().Axis(), s.Cylinder().Radius()); break;
    case GeomAbs_Cone: o->type = DK_CONE; axis(s.Cone().Axis(), s.Cone().RefRadius()); break;
    case GeomAbs_Sphere: o->type = DK_SPHERE; axis(s.Sphere().Position().Axis(), s.Sphere().Radius()); break;
    case GeomAbs_Torus: o->type = DK_TORUS; axis(s.Torus().Axis(), s.Torus().MajorRadius()); break;
    default: o->type = DK_OTHER;
    }
    return true;
  });
}

bool dk_edge_info(const DKBody *b, int i, DKEdgeInfo *o) {
  return guard("Measuring the edge", [&]() -> bool {
    if (i < 0 || i >= b->edges.Extent()) return false;
    memset(o, 0, sizeof *o);
    const TopoDS_Edge e = TopoDS::Edge(b->edges(i + 1));
    if (BRep_Tool::Degenerated(e)) return false;
    BRepAdaptor_Curve c(e);
    const double a = c.FirstParameter(), z = c.LastParameter();
    o->length = GCPnts_AbscissaPoint::Length(c);
    put(o->start, c.Value(a).XYZ());
    put(o->end, c.Value(z).XYZ());
    gp_Pnt m;
    gp_Vec d;
    c.D1((a + z) / 2, m, d);
    put(o->mid, m.XYZ());
    put(o->center, m.XYZ());
    if (d.Magnitude() > 1e-12) put(o->dir, d.Normalized().XYZ());
    o->closed = c.Value(a).Distance(c.Value(z)) < 1e-6;
    switch (c.GetType()) {
    case GeomAbs_Line: o->type = DK_LINE; break;
    case GeomAbs_Circle:
      o->type = o->closed ? DK_CIRCLE : DK_ARC;
      o->radius = c.Circle().Radius();
      put(o->center, c.Circle().Location().XYZ());
      put(o->dir, c.Circle().Axis().Direction().XYZ());
      break;
    default: o->type = DK_SPLINE;
    }
    return true;
  });
}

bool dk_vertex(const DKBody *b, int i, double *o) {
  if (i < 0 || i >= b->vertices.Extent()) return false;
  put(o, BRep_Tool::Pnt(TopoDS::Vertex(b->vertices(i + 1))).XYZ());
  return true;
}

int dk_tangent_edges(const DKBody *b, int edge, int *out, int cap) {
  return guard("Following edges", [&]() -> int {
    int n = 0;
    if (cap < 1) return 0;
    out[n++] = edge;
    Parents up;
    TopExp::MapShapesAndAncestors(b->shape, TopAbs_VERTEX, TopAbs_EDGE, up);
    auto tangentAt = [&](const TopoDS_Edge &e, const TopoDS_Vertex &v) {
      BRepAdaptor_Curve c(e);
      gp_Pnt p;
      gp_Vec d;
      c.D1(BRep_Tool::Parameter(v, e), p, d);
      return d;
    };
    for (int k = 0; k < n; k++) {
      const TopoDS_Edge e = TopoDS::Edge(b->edges(out[k] + 1));
      if (BRep_Tool::Degenerated(e)) continue;
      for (TopExp_Explorer x(e, TopAbs_VERTEX); x.More(); x.Next()) {
        const TopoDS_Vertex v = TopoDS::Vertex(x.Current());
        const Shapes *l = up.Seek(v);
        if (!l) continue;
        const gp_Vec d = tangentAt(e, v);
        for (const TopoDS_Shape &q : *l) {
          const int id = b->edges.FindIndex(q) - 1;
          if (std::find(out, out + n, id) != out + n || BRep_Tool::Degenerated(TopoDS::Edge(q))) continue;
          const gp_Vec g = tangentAt(TopoDS::Edge(q), v);
          if (d.Magnitude() < 1e-9 || g.Magnitude() < 1e-9 || !d.IsParallel(g, 0.01)) continue;
          if (n < cap) out[n++] = id;
        }
      }
    }
    return n;
  });
}

int dk_face_edges(const DKBody *b, int face, int *out, int cap) {
  int n = 0;
  for (TopExp_Explorer x(b->faces(face + 1), TopAbs_EDGE); x.More() && n < cap; x.Next()) {
    const int id = b->edges.FindIndex(x.Current()) - 1;
    if (std::find(out, out + n, id) == out + n) out[n++] = id;
  }
  return n;
}

bool dk_mass(const DKBody *b, DKMass *o) {
  return guard("Measuring", [&]() -> bool {
    GProp_GProps v, s;
    BRepGProp::VolumeProperties(b->shape, v);
    BRepGProp::SurfaceProperties(b->shape, s);
    o->volume = v.Mass();
    o->area = s.Mass();
    put(o->center, v.CentreOfMass().XYZ());
    const gp_Mat m = v.MatrixOfInertia();
    for (int i = 0; i < 9; i++) o->inertia[i] = m.Value(i / 3 + 1, i % 3 + 1);
    Bnd_Box x;
    BRepBndLib::AddOptimal(b->shape, x, false, false);
    x.Get(o->lo[0], o->lo[1], o->lo[2], o->hi[0], o->hi[1], o->hi[2]);
    return true;
  });
}

static TopoDS_Shape part(const DKBody *b, int kind, int i) {
  const ShapeIndex *m = kind == 1 ? &b->faces : kind == 2 ? &b->edges : kind == 3 ? &b->vertices : nullptr;
  if (!m) return b->shape;
  if (i < 0 || i >= m->Extent()) throw Problem{"That part no longer exists"};
  return (*m)(i + 1);
}
double dk_distance(const DKBody *a, int ka, int ia, const DKBody *b, int kb, int ib, double *pa, double *pb) {
  double r = -1;
  guard("Measuring", [&]() -> bool {
    BRepExtrema_DistShapeShape d(part(a, ka, ia), part(b, kb, ib));
    if (!d.IsDone() || d.NbSolution() < 1) throw Problem{"No distance found"};
    put(pa, d.PointOnShape1(1).XYZ());
    put(pb, d.PointOnShape2(1).XYZ());
    r = d.Value();
    return true;
  });
  return r;
}

// MARK: Triangles for display

template <class T> static T *copyOut(const std::vector<T> &v) {
  T *p = (T *)malloc(std::max<size_t>(1, v.size()) * sizeof(T));
  if (!v.empty()) memcpy(p, v.data(), v.size() * sizeof(T));
  return p;
}

template <class C> static void sample(const C &c, double lin, double ang, std::vector<gp_Pnt> &out) {
  GCPnts_TangentialDeflection d(c, ang, lin, 2);
  for (int i = 1; i <= d.NbPoints(); i++) out.push_back(d.Value(i));
}

DKMesh *dk_mesh(const DKBody *b, double lin, double ang) {
  return guard("Drawing the body", [&]() -> DKMesh * {
    BRepMesh_IncrementalMesh(b->shape, lin, false, ang, true);
    std::vector<float> pos, nrm, ep;
    std::vector<int> tri, tf, es{0};
    for (int i = 1; i <= b->faces.Extent(); i++) {
      const TopoDS_Face f = TopoDS::Face(b->faces(i));
      TopLoc_Location loc;
      occ::handle<Poly_Triangulation> t = BRep_Tool::Triangulation(f, loc);
      if (t.IsNull()) continue;
      if (!t->HasNormals()) BRepLib_ToolTriangulatedShape::ComputeNormals(f, t);
      const gp_Trsf m = loc.Transformation();
      const bool rev = f.Orientation() == TopAbs_REVERSED, mirrored = m.IsNegative();
      const int base = (int)pos.size() / 3;
      for (int k = 1; k <= t->NbNodes(); k++) {
        const gp_Pnt p = t->Node(k).Transformed(m);
        gp_Dir n = t->HasNormals() ? t->Normal(k).Transformed(m) : gp_Dir(0, 0, 1);
        if (rev) n.Reverse();
        for (double v : {p.X(), p.Y(), p.Z()}) pos.push_back((float)v);
        for (double v : {n.X(), n.Y(), n.Z()}) nrm.push_back((float)v);
      }
      for (int k = 1; k <= t->NbTriangles(); k++) {
        int a, c, d;
        t->Triangle(k).Get(a, c, d);
        if (rev != mirrored) std::swap(c, d);
        for (int v : {a, c, d}) tri.push_back(base + v - 1);
        tf.push_back(i - 1);
      }
    }
    Parents up;
    TopExp::MapShapesAndAncestors(b->shape, TopAbs_EDGE, TopAbs_FACE, up);
    for (int i = 1; i <= b->edges.Extent(); i++) {
      const TopoDS_Edge e = TopoDS::Edge(b->edges(i));
      const Shapes *fs = up.Seek(e);
      bool hide = BRep_Tool::Degenerated(e);
      if (!hide && fs) for (const TopoDS_Shape &f : *fs) if (BRep_Tool::IsClosed(e, TopoDS::Face(f))) hide = true;
      if (!hide) {
        bool done = false;
        if (fs && !fs->IsEmpty()) {
          TopLoc_Location loc;
          occ::handle<Poly_Triangulation> t = BRep_Tool::Triangulation(TopoDS::Face(fs->First()), loc);
          if (!t.IsNull()) {
            occ::handle<Poly_PolygonOnTriangulation> pg = BRep_Tool::PolygonOnTriangulation(e, t, loc);
            if (!pg.IsNull()) {
              for (int k = 1; k <= pg->NbNodes(); k++) {
                const gp_Pnt p = t->Node(pg->Node(k)).Transformed(loc.Transformation());
                for (double v : {p.X(), p.Y(), p.Z()}) ep.push_back((float)v);
              }
              done = true;
            }
          }
        }
        if (!done) {
          std::vector<gp_Pnt> pts;
          sample(BRepAdaptor_Curve(e), lin, ang, pts);
          for (auto &p : pts) for (double v : {p.X(), p.Y(), p.Z()}) ep.push_back((float)v);
        }
      }
      es.push_back((int)ep.size() / 3);
    }
    auto *o = new DKMesh;
    o->nv = (int)pos.size() / 3; o->pos = copyOut(pos); o->nrm = copyOut(nrm);
    o->nt = (int)tf.size(); o->tri = copyOut(tri); o->triFace = copyOut(tf);
    o->ne = b->edges.Extent(); o->edgeStart = copyOut(es); o->edgePts = copyOut(ep);
    return o;
  });
}
void dk_mesh_free(DKMesh *m) {
  if (!m) return;
  free(m->pos); free(m->nrm); free(m->tri); free(m->triFace); free(m->edgeStart); free(m->edgePts);
  delete m;
}

// MARK: Lines

struct LineBuilder {
  std::vector<int> start{0}, kind;
  std::vector<double> pts;
  void add(const std::vector<gp_Pnt> &p, int k) {
    if (p.size() < 2) return;
    for (auto &q : p) for (double v : {q.X(), q.Y(), q.Z()}) pts.push_back(v);
    start.push_back((int)pts.size() / 3);
    kind.push_back(k);
  }
  DKLines *done() { return new DKLines{(int)kind.size(), copyOut(start), copyOut(kind), copyOut(pts)}; }
};
void dk_lines_free(DKLines *l) {
  if (!l) return;
  free(l->start); free(l->kind); free(l->pts);
  delete l;
}

DKLines *dk_hidden_lines(const DKBody *const *b, int n, const DKPlane *view, double tol) {
  return guard("Drawing the view", [&]() -> DKLines * {
    occ::handle<HLRBRep_Algo> h = new HLRBRep_Algo;
    for (int i = 0; i < n; i++) h->Add(b[i]->shape);
    h->Projector(HLRAlgo_Projector(frameOf(*view).Ax2()));
    h->Update();
    h->Hide();
    HLRBRep_HLRToShape s(h);
    LineBuilder out;
    auto add = [&](TopoDS_Shape c, int kind) {
      if (c.IsNull()) return;
      BRepLib::BuildCurves3d(c);
      for (TopExp_Explorer x(c, TopAbs_EDGE); x.More(); x.Next()) {
        std::vector<gp_Pnt> p;
        sample(BRepAdaptor_Curve(TopoDS::Edge(x.Current())), tol, 0.15, p);
        out.add(p, kind);
      }
    };
    add(s.VCompound(), 0);
    add(s.Rg1LineVCompound(), 1);
    add(s.OutLineVCompound(), 2);
    add(s.HCompound(), 3);
    add(s.OutLineHCompound(), 3);
    return out.done();
  });
}

DKLines *dk_section(const DKBody *b, const DKPlane *p, double tol) {
  return guard("Cutting a section", [&]() -> DKLines * {
    const gp_Ax3 f = frameOf(*p);
    BRepAlgoAPI_Section s(b->shape, gp_Pln(f), false);
    s.Approximation(true);
    s.Build();
    if (!s.IsDone()) throw Problem{"The plane could not cut the body"};
    occ::handle<NCollection_HSequence<TopoDS_Shape>> es = new NCollection_HSequence<TopoDS_Shape>;
    for (TopExp_Explorer x(s.Shape(), TopAbs_EDGE); x.More(); x.Next()) es->Append(x.Current());
    LineBuilder out;
    if (es->IsEmpty()) return out.done();
    const auto wires = ShapeAnalysis_FreeBounds::ConnectEdgesToWires(es, 1e-4, false);
    gp_Trsf t;
    t.SetTransformation(f);
    for (int i = 1; i <= wires->Length(); i++) {
      std::vector<gp_Pnt> line;
      // Edges come back in order but may point either way, so each is turned to continue the line.
      std::vector<std::vector<gp_Pnt>> runs;
      for (TopoDS_Iterator e(wires->Value(i)); e.More(); e.Next()) {
        std::vector<gp_Pnt> r;
        sample(BRepAdaptor_Curve(TopoDS::Edge(e.Value())), tol, 0.1, r);
        if (r.size() > 1) runs.push_back(r);
      }
      for (size_t k = 0; k < runs.size(); k++) {
        auto &r = runs[k];
        if (k == 0 && runs.size() > 1) {
          const double toNext = std::min(r.back().Distance(runs[1].front()), r.back().Distance(runs[1].back()));
          const double fromNext = std::min(r.front().Distance(runs[1].front()), r.front().Distance(runs[1].back()));
          if (fromNext < toNext) std::reverse(r.begin(), r.end());
        } else if (k > 0 && line.back().Distance(r.back()) < line.back().Distance(r.front())) {
          std::reverse(r.begin(), r.end());
        }
        for (size_t j = line.empty() ? 0 : 1; j < r.size(); j++) line.push_back(r[j]);
      }
      for (auto &q : line) q.Transform(t);
      out.add(line, line.size() > 2 && line.front().Distance(line.back()) < 1e-3 ? 1 : 0);
    }
    return out.done();
  });
}

bool dk_project_edge(const DKBody *b, int edge, const DKPlane *p, DKCurve *o, DKLines **pts) {
  *pts = nullptr;
  return guard("Projecting the edge", [&]() -> bool {
    if (edge < 0 || edge >= b->edges.Extent()) throw Problem{"That edge no longer exists"};
    const TopoDS_Edge e = TopoDS::Edge(b->edges(edge + 1));
    if (BRep_Tool::Degenerated(e)) return false;
    const gp_Ax3 f = frameOf(*p);
    auto flat = [&](const gp_Pnt &q) {
      const gp_Vec d(f.Location(), q);
      return gp_Pnt(d.Dot(gp_Vec(f.XDirection())), d.Dot(gp_Vec(f.YDirection())), 0);
    };
    memset(o, 0, sizeof *o);
    BRepAdaptor_Curve c(e);
    const gp_Pnt a = flat(c.Value(c.FirstParameter())), z = flat(c.Value(c.LastParameter()));
    if (c.GetType() == GeomAbs_Line) {
      if (a.Distance(z) < 1e-6) return false;
      o->kind = DK_LINE;
      o->v[0] = a.X(); o->v[1] = a.Y(); o->v[2] = z.X(); o->v[3] = z.Y();
      return true;
    }
    if (c.GetType() == GeomAbs_Circle && c.Circle().Axis().Direction().IsParallel(f.Direction(), 1e-6)) {
      const gp_Pnt m = flat(c.Circle().Location());
      const bool closed = a.Distance(z) < 1e-6;
      o->kind = closed ? DK_CIRCLE : DK_ARC;
      o->v[0] = m.X(); o->v[1] = m.Y(); o->v[2] = c.Circle().Radius();
      if (!closed) {
        const bool same = c.Circle().Axis().Direction().Dot(f.Direction()) > 0;
        const gp_Pnt &s = same ? a : z, &t = same ? z : a;
        o->v[3] = std::atan2(s.Y() - m.Y(), s.X() - m.X());
        o->v[4] = std::atan2(t.Y() - m.Y(), t.X() - m.X());
      }
      return true;
    }
    std::vector<gp_Pnt> line;
    const int n = 12;
    const bool closed = a.Distance(z) < 1e-6;
    for (int i = 0; i <= n; i++) line.push_back(flat(c.Value(c.FirstParameter() + (c.LastParameter() - c.FirstParameter()) * i / n)));
    double span = 0;
    for (auto &q : line) span = std::max(span, q.Distance(line[0]));
    if (span < 1e-5) return false;
    LineBuilder lb;
    lb.add(line, 0);
    *pts = lb.done();
    o->kind = DK_SPLINE;
    o->v[0] = closed ? 1 : 0;
    o->npts = n + 1;
    return true;
  });
}

// MARK: Files

static TopoDS_Shape bestShape(const TopoDS_Shape &s) {
  const TopoDS_Shape solids = solidsOnly(s);
  if (!solids.IsNull()) return solids;
  // Closed shells are solids whose file forgot to say so.
  BRep_Builder b;
  TopoDS_Compound c;
  b.MakeCompound(c);
  int n = 0;
  for (TopExp_Explorer x(s, TopAbs_SHELL); x.More(); x.Next()) {
    TopoDS_Shell sh = TopoDS::Shell(x.Current());
    if (!BRep_Tool::IsClosed(sh)) continue;
    TopoDS_Solid q;
    b.MakeSolid(q);
    b.Add(q, sh);
    BRepLib::OrientClosedSolid(q);
    b.Add(c, q);
    n++;
  }
  return n ? TopoDS_Shape(c) : s;
}

DKBody *dk_read(const char *path, const char *tag) {
  return guard("Opening the file", [&]() -> DKBody * {
    std::string p = path, ext = p.substr(p.find_last_of('.') + 1);
    std::transform(ext.begin(), ext.end(), ext.begin(), ::tolower);
    TopoDS_Shape s;
    if (ext == "step" || ext == "stp") {
      STEPControl_Reader r;
      if (r.ReadFile(path) != IFSelect_RetDone) throw Problem{"This isn't a readable STEP file"};
      r.TransferRoots();
      s = r.OneShape();
    } else if (ext == "iges" || ext == "igs") {
      IGESControl_Reader r;
      if (r.ReadFile(path) != IFSelect_RetDone) throw Problem{"This isn't a readable IGES file"};
      r.TransferRoots();
      s = r.OneShape();
      BRepBuilderAPI_Sewing sew(1e-2);
      sew.Add(s);
      sew.Perform();
      s = sew.SewedShape();
    } else if (ext == "brep") {
      BRep_Builder b;
      if (!BRepTools::Read(s, path, b)) throw Problem{"This isn't a readable BREP file"};
    } else {
      throw Problem{"Unknown kind of file: " + ext};
    }
    if (s.IsNull()) throw Problem{"There is nothing in this file"};
    return finish(bestShape(s), NameMap(), tag);
  });
}

bool dk_write_step(const DKBody *const *b, const char *const *names, const float *rgb, int n, const char *path) {
  return guard("Writing STEP", [&]() -> bool {
    occ::handle<TDocStd_Document> doc;
    XCAFApp_Application::GetApplication()->NewDocument("BinXCAF", doc);
    occ::handle<XCAFDoc_ShapeTool> st = XCAFDoc_DocumentTool::ShapeTool(doc->Main());
    occ::handle<XCAFDoc_ColorTool> ct = XCAFDoc_DocumentTool::ColorTool(doc->Main());
    for (int i = 0; i < n; i++) {
      // Copies of one body share their shape and differ only in position. The document would merge them,
      // so each body gets a shape of its own with the position worked in.
      const gp_Trsf at = b[i]->shape.Location().Transformation();
      const TopoDS_Shape own = BRepBuilderAPI_Transform(b[i]->shape.Located(TopLoc_Location()), at, true).Shape();
      const TDF_Label l = st->AddShape(own, false);
      TDataStd_Name::Set(l, TCollection_ExtendedString(names[i], true));
      ct->SetColor(l, Quantity_Color(rgb[3 * i], rgb[3 * i + 1], rgb[3 * i + 2], Quantity_TOC_sRGB), XCAFDoc_ColorSurf);
    }
    STEPCAFControl_Writer w;
    w.SetNameMode(true);
    w.SetColorMode(true);
    const bool ok = w.Transfer(doc, STEPControl_AsIs) && w.Write(path) == IFSelect_RetDone;
    XCAFApp_Application::GetApplication()->Close(doc);
    if (!ok) throw Problem{"The STEP file could not be written"};
    return true;
  });
}

bool dk_write_iges(const DKBody *const *b, int n, const char *path) {
  return guard("Writing IGES", [&]() -> bool {
    IGESControl_Controller::Init();
    IGESControl_Writer w("MM", 1);
    for (int i = 0; i < n; i++) w.AddShape(b[i]->shape);
    w.ComputeModel();
    if (!w.Write(path)) throw Problem{"The IGES file could not be written"};
    return true;
  });
}

DKBody *dk_from_triangles(const float *pos, int nv, const int *tri, int nt, const char *tag) {
  return guard("Converting the mesh", [&]() -> DKBody * {
    occ::handle<Poly_Triangulation> t = new Poly_Triangulation(nv, nt, false);
    for (int i = 0; i < nv; i++) t->SetNode(i + 1, gp_Pnt(pos[3 * i], pos[3 * i + 1], pos[3 * i + 2]));
    for (int i = 0; i < nt; i++) t->SetTriangle(i + 1, Poly_Triangle(tri[3 * i] + 1, tri[3 * i + 1] + 1, tri[3 * i + 2] + 1));
    BRepBuilderAPI_MakeShapeOnMesh m(t);
    m.Build();
    if (!m.IsDone()) throw Problem{"The mesh could not be converted"};
    BRep_Builder b;
    TopoDS_Shell sh;
    b.MakeShell(sh);
    for (TopExp_Explorer x(m.Shape(), TopAbs_FACE); x.More(); x.Next()) b.Add(sh, x.Current());
    sh.Closed(BRep_Tool::IsClosed(sh));
    if (!sh.Closed()) throw Problem{"The mesh has holes. Use Repair on it first"};
    TopoDS_Solid s;
    b.MakeSolid(s);
    b.Add(s, sh);
    BRepLib::OrientClosedSolid(s);
    ShapeUpgrade_UnifySameDomain u(s, true, true, false);
    // Only join facets that are truly flat together. Joining nearly flat ones gives broken solids,
    // which later cuts leave untouched without an error.
    u.SetAngularTolerance(1e-4);
    u.SetLinearTolerance(1e-4);
    u.Build();
    const TopoDS_Shape r = solidsOnly(u.Shape());
    return finish(r.IsNull() || !BRepCheck_Analyzer(r).IsValid() ? TopoDS_Shape(s) : r, NameMap(), tag);
  });
}
