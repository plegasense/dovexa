// Origen de orden.dwg: tres líneas (en x = 1, 2 y 3) cuyo orden de dibujo se ha cambiado: la
// primera pasa al final. LibreDWG no tiene función para añadir esa tabla: se monta a mano. Se
// compila contra LibreDWG con escritura.
#include <dwg.h>
#include <dwg_api.h>
#include <stdlib.h>

// Exportadas por la biblioteca, sin cabecera pública.
void dwg_resolve_objectrefs_silent(Dwg_Data *dwg);
void dwg_set_next_objhandle(Dwg_Object *obj);

int main(void) {
  Dwg_Data *dwg = dwg_new_Document(R_2000, 0, 0);
  Dwg_Object *model = dwg_model_space_object(dwg);
  BITCODE_RLL line[3];
  for (int i = 0; i < 3; i++) {
    const dwg_point_3d a = {i + 1, 0, 0}, b = {i + 1, 10, 0};
    Dwg_Entity_LINE *l = dwg_add_LINE(model->tio.object->tio.BLOCK_HEADER, &a, &b);
    int error;
    line[i] = dwg_obj_generic_to_object(l, &error)->handle.value;
    model = dwg_model_space_object(dwg);
  }
  const int type = dwg_add_class(dwg, "SORTENTSTABLE", "AcDbSortentsTable", "ObjectDBX Classes", false);
  const BITCODE_BL at = dwg->num_objects;
  if (type < 0) return 1;
  if (dwg_add_object(dwg) < 0) dwg_resolve_objectrefs_silent(dwg);
  model = dwg_model_space_object(dwg);
  Dwg_Object *o = &dwg->object[at];
  o->supertype = DWG_SUPERTYPE_OBJECT;
  o->fixedtype = DWG_TYPE_SORTENTSTABLE;
  o->type = type;
  o->name = o->dxfname = (char *)"SORTENTSTABLE";
  o->tio.object = calloc(1, sizeof *o->tio.object);
  o->tio.object->dwg = dwg;
  o->tio.object->objid = at;
  o->tio.object->is_xdic_missing = 1;
  dwg_set_next_objhandle(o);
  o->tio.object->ownerhandle = dwg_add_handleref(dwg, 4, model->handle.value, o);
  Dwg_Object_SORTENTSTABLE *t = calloc(1, sizeof *t);
  o->tio.object->tio.SORTENTSTABLE = t;
  t->parent = o->tio.object;
  t->block_owner = dwg_add_handleref(dwg, 4, model->handle.value, o);
  t->num_ents = 1;
  t->ents = calloc(1, sizeof *t->ents);
  t->sort_ents = calloc(1, sizeof *t->sort_ents);
  t->ents[0] = dwg_add_handleref(dwg, 4, line[0], o);
  t->sort_ents[0] = dwg_add_handleref(dwg, 0, line[2] + 1, NULL);
  return dwg_write_file("orden.dwg", dwg) >= 128; // 128: DWG_ERR_CRITICAL
}
