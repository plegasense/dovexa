// Origen de muros.dwg: un muro de dos caras en ángulo, con remates, inglete y un hueco en la
// primera cara. dwgadd no sabe escribir esos parámetros. Se compila contra LibreDWG con escritura.
#include <dwg.h>
#include <dwg_api.h>
#include <math.h>
#include <stdlib.h>

int main(void) {
  Dwg_Data *dwg = dwg_new_Document(R_2000, 0, 0);
  Dwg_Object_BLOCK_HEADER *model = dwg_model_space_object(dwg)->tio.object->tio.BLOCK_HEADER;
  const dwg_point_3d at[3] = {{0, 0, 0}, {100, 0, 0}, {100, 100, 0}};
  Dwg_Entity_MLINE *wall = dwg_add_MLINE(model, 3, at);
  Dwg_Object_MLINESTYLE *style = dwg_ref_object(dwg, wall->mlinestyle)->tio.object->tio.MLINESTYLE;
  style->flag = 2 | 16 | 256; // ingletes y remates rectos
  wall->flags = 1;            // abierta
  const double miter[3][2] = {{0, 1}, {-M_SQRT1_2, M_SQRT1_2}, {-1, 0}};
  const double dir[3][2] = {{1, 0}, {0, 1}, {0, 1}};
  for (int i = 0; i < 3; i++) {
    Dwg_MLINE_vertex *v = &wall->verts[i];
    v->miter_direction = (BITCODE_3BD){miter[i][0], miter[i][1], 0};
    v->vertex_direction = (BITCODE_3BD){dir[i][0], dir[i][1], 0};
    for (int j = 0; j < wall->num_lines; j++) {
      const int gap = i == 0 && j == 0;
      v->lines[j].num_segparms = gap ? 4 : 2;
      v->lines[j].segparms = calloc(4, sizeof(double));
      v->lines[j].segparms[0] = (j ? -5 : 5) * (i == 1 ? M_SQRT2 : 1);
      if (gap) v->lines[j].segparms[2] = 30, v->lines[j].segparms[3] = 50;
    }
  }
  return dwg_write_file("muros.dwg", dwg) >= 128; // 128: DWG_ERR_CRITICAL
}
