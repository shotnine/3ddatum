#pragma once
#include "dkernel.h"
#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepGProp.hxx>
#include <BRepTools.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <Bnd_Box.hxx>
#include <GProp_GProps.hxx>
#include <NCollection_DataMap.hxx>
#include <NCollection_IndexedDataMap.hxx>
#include <NCollection_IndexedMap.hxx>
#include <NCollection_List.hxx>
#include <NCollection_Map.hxx>
#include <Precision.hxx>
#include <Message.hxx>
#include <Message_Messenger.hxx>
#include <Standard_Failure.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Shape.hxx>
#include <TopoDS_Solid.hxx>
#include <TopoDS_Vertex.hxx>
#include <TopoDS_Wire.hxx>
#include <gp_Ax2.hxx>
#include <gp_Ax3.hxx>
#include <gp_Pln.hxx>
#include <string>
#include <vector>

using Shapes = NCollection_List<TopoDS_Shape>;
using ShapeIndex = NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher>;
using ShapeSet = NCollection_Map<TopoDS_Shape, TopTools_ShapeMapHasher>;
using NameMap = NCollection_DataMap<TopoDS_Shape, std::string, TopTools_ShapeMapHasher>;
using IdMap = NCollection_DataMap<TopoDS_Shape, int, TopTools_ShapeMapHasher>;
using Parents = NCollection_IndexedDataMap<TopoDS_Shape, Shapes, TopTools_ShapeMapHasher>;

struct DKBody {
  TopoDS_Shape shape;
  ShapeIndex faces, edges, vertices;
  std::vector<std::string> faceNames, edgeNames;
};

struct DKRegions {
  gp_Ax3 frame;
  std::vector<TopoDS_Face> faces;
  IdMap ids;                        // edge → sketch curve
  std::vector<std::string> extra;   // names for edges that came from a body
};

void setError(const std::string &s);
std::string shorten(const std::string &s);
DKBody *finish(const TopoDS_Shape &s, const NameMap &names, const std::string &tag);
gp_Ax3 frameOf(const DKPlane &p);
std::vector<TopoDS_Edge> edgesOf(const DKPlane &p, const DKCurve *c, int n, IdMap *ids);
TopoDS_Shape solidsOnly(const TopoDS_Shape &s);
double sizeOf(const TopoDS_Shape &s);

struct Problem { std::string text; };

template <class F> auto guard(const char *what, F f) -> decltype(f()) {
  // The kernel otherwise prints progress to the console.
  static const bool quiet = [] { return Message::DefaultMessenger()->ChangePrinters().Clear(), true; }();
  (void)quiet;
  try {
    setError("");
    return f();
  } catch (const Problem &p) {
    setError(p.text);
  } catch (const Standard_Failure &e) {
    const char *m = e.what();
    setError(std::string(what) + " failed" + (m && *m ? std::string(": ") + m : ""));
  } catch (const std::exception &e) {
    setError(std::string(what) + " failed: " + e.what());
  } catch (...) {
    setError(std::string(what) + " failed");
  }
  return {};
}

/// Copies the face names of `src` on to what an operation made of them.
template <class A> void carry(A &a, const DKBody &src, NameMap &out) {
  for (int i = 1; i <= src.faces.Extent(); i++) {
    const TopoDS_Shape &f = src.faces(i);
    const std::string &name = src.faceNames[i - 1];
    const Shapes mods = a.Modified(f);
    if (!mods.IsEmpty()) {
      for (const TopoDS_Shape &m : mods)
        if (m.ShapeType() == TopAbs_FACE && !out.IsBound(m)) out.Bind(m, name);
    } else if (!a.IsDeleted(f) && !out.IsBound(f)) {
      out.Bind(f, name);
    }
  }
}
