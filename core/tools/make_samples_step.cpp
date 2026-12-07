// Archivos de ejemplo que van dentro de la app: la pieza de Dovexa (el logo) en tres cuerpos.
//   make_samples_step <carpeta>  ->  dovexa.step (tres piezas con nombre y color) y dovexa.stl (una sola malla)
// Compilado y ejecutado por tools/make_samples.py. Medidas en mm.
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <IFSelect_ReturnStatus.hxx>
#include <Interface_Static.hxx>
#include <Quantity_Color.hxx>
#include <STEPCAFControl_Writer.hxx>
#include <ShapeUpgrade_UnifySameDomain.hxx>
#include <StlAPI_Writer.hxx>
#include <TCollection_ExtendedString.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_ColorTool.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <gp_Ax2.hxx>
#include <iostream>
#include <string>

static TopoDS_Shape box(double z0, double z1) {
  return BRepPrimAPI_MakeBox(gp_Pnt(-62, -62, z0), gp_Pnt(62, 62, z1)).Shape();
}
static TopoDS_Shape drill(TopoDS_Shape s, double x, double y, double z, double r, double h) {
  return BRepAlgoAPI_Cut(s, BRepPrimAPI_MakeCylinder(gp_Ax2(gp_Pnt(x, y, z), gp_Dir(0, 0, 1)), r, h).Shape()).Shape();
}

int main(int argc, char** argv) {
  const std::string dir = argc > 1 ? argv[1] : ".";

  TopoDS_Shape base = box(0, 24), core = box(24, 76), cap = box(76, 100);
  base = drill(base, 0, 0, -1, 16, 26);
  core = drill(core, 0, 0, 23, 30, 54);
  cap = drill(cap, 0, 0, 75, 16, 26);
  for (double x : {-44.0, 44.0})
    for (double y : {-44.0, 44.0}) {
      base = drill(base, x, y, -1, 6, 26);
      core = drill(core, x, y, 23, 6, 54);
      cap = drill(cap, x, y, 75, 6, 26);
      cap = drill(cap, x, y, 92, 10, 9);  // avellanado cilíndrico para la cabeza del tornillo
    }

  Handle(TDocStd_Document) doc;
  XCAFApp_Application::GetApplication()->NewDocument("MDTV-XCAF", doc);
  Handle(XCAFDoc_ShapeTool) st = XCAFDoc_DocumentTool::ShapeTool(doc->Main());
  Handle(XCAFDoc_ColorTool) ct = XCAFDoc_DocumentTool::ColorTool(doc->Main());
  TDF_Label root = st->NewShape();
  TDataStd_Name::Set(root, TCollection_ExtendedString("Dovexa"));
  auto part = [&](const char* name, const TopoDS_Shape& s, int r, int g, int b) {
    TDF_Label l = st->AddShape(s, false);
    TDataStd_Name::Set(l, TCollection_ExtendedString(name));
    ct->SetColor(l, Quantity_Color(r / 255.0, g / 255.0, b / 255.0, Quantity_TOC_sRGB), XCAFDoc_ColorGen);
    TDataStd_Name::Set(st->AddComponent(root, l, TopLoc_Location()), TCollection_ExtendedString(name));
  };
  part("Base", base, 0xEA, 0xF3, 0xF4);
  part("Core", core, 0x2F, 0x8F, 0x97);
  part("Cap", cap, 0xFB, 0x92, 0x3C);
  st->UpdateAssemblies();
  Interface_Static::SetCVal("write.step.unit", "MM");
  STEPCAFControl_Writer w;
  w.SetColorMode(true);
  w.SetNameMode(true);
  w.Transfer(doc, STEPControl_AsIs);
  const bool step = w.Write((dir + "/dovexa.step").c_str()) == IFSelect_RetDone;

  ShapeUpgrade_UnifySameDomain one(BRepAlgoAPI_Fuse(BRepAlgoAPI_Fuse(base, core).Shape(), cap).Shape());
  one.Build();
  const TopoDS_Shape solid = one.Shape();
  BRepMesh_IncrementalMesh(solid, 0.15, false, 0.2);
  StlAPI_Writer stl;
  stl.ASCIIMode() = false;
  const bool mesh = stl.Write(solid, (dir + "/dovexa.stl").c_str());
  std::cout << "step " << (step ? "ok" : "ERROR") << ", stl " << (mesh ? "ok" : "ERROR") << "\n";
  return step && mesh ? 0 : 1;
}
