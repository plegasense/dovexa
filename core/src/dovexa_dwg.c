// SPDX-License-Identifier: GPL-3.0-or-later
// Lee un DWG con LibreDWG y escribe un DXF ASCII mínimo (solo lo que dibuja
// app/lib/io/dxf_loader.dart) más un informe de lo que no se verá.
//
// En Android y macOS la lectura va en un proceso hijo: un archivo dañado que haga
// caer al lector no cierra la app. iOS no permite fork(): allí va en el mismo proceso.
#include "config.h"
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
#include "bits.h"
#include "common.h"
#include "dynapi.h"
#include <dwg.h>

#define EXPORT_API __attribute__((visibility("default"))) __attribute__((used))

enum { R_OK_ = 0, R_FORMAT, R_DAMAGED, R_CRASH, R_TIMEOUT, R_PASSWORD, R_IO };

#define MAX_KINDS 128

typedef struct {
  Dwg_Data *dwg;
  FILE *f, *info;
  int bad;           // el objeto en curso trae un número imposible
  const char *space; // nombre de la presentación mientras se escribe su hoja (o NULL)
  struct {
    char name[48];
    unsigned n;
  } kinds[MAX_KINDS];
  int num_kinds;
  // Bloques que el dibujo usa de verdad: solo esos se escriben y cuentan para el informe.
  Dwg_Object **used;
  char *seen; // por índice de objeto
  BITCODE_BL num_used;
  // Orden de dibujo que fijó el autor (SORTENTSTABLE), por índice de objeto: la clave de cada
  // entidad movida y los bloques que tienen alguna. NULL si el plano no lo cambia.
  uint64_t *key;
  char *sorted;
} W;

static void count(W *w, const char *kind) {
  if (!kind || !*kind) kind = "?";
  int i = 0;
  while (i < w->num_kinds && strncmp(w->kinds[i].name, kind, 47)) i++;
  if (i == w->num_kinds) {
    if (i == MAX_KINDS) return;
    snprintf(w->kinds[i].name, 48, "%s", kind);
    w->num_kinds++;
  }
  w->kinds[i].n++;
}

static void gs(W *w, int code, const char *s) { fprintf(w->f, "%d\n%s\n", code, s); }
static void gi(W *w, int code, long v) { fprintf(w->f, "%d\n%ld\n", code, v); }
static void gd(W *w, int code, double v) {
  if (!isfinite(v) || fabs(v) >= 1e12) {
    w->bad = 1;
    v = 0;
  }
  const double a = fabs(v);
  if (a < 1 && a != 0) { // normales, escalas: todas sus cifras
    fprintf(w->f, "%d\n%.17g\n", code, v);
    return;
  }
  // Coordenadas con nueve decimales, sin pasar por printf: en planos grandes es casi todo el tiempo.
  char buf[48], *end = buf + sizeof buf, *p = end;
  uint64_t whole = (uint64_t)a;
  uint32_t frac = (uint32_t)((a - (double)whole) * 1e9 + 0.5);
  if (frac >= 1000000000u) {
    whole++;
    frac = 0;
  }
  *--p = '\n';
  if (frac) {
    int n = 9;
    for (; frac % 10 == 0; n--) frac /= 10;
    for (; n > 0; n--, frac /= 10) *--p = (char)('0' + frac % 10);
    *--p = '.';
  }
  do *--p = (char)('0' + whole % 10);
  while (whole /= 10);
  if (v < 0) *--p = '-';
  *--p = '\n';
  unsigned c = (unsigned)code;
  do *--p = (char)('0' + c % 10);
  while (c /= 10);
  fwrite(p, 1, (size_t)(end - p), w->f);
}
static void gdeg(W *w, int code, double rad) { gd(w, code, rad * (180.0 / 3.14159265358979323846)); }
#define XY(code, p) (gd(w, (code), (p).x), gd(w, (code) + 10, (p).y))

// Cadena de un campo del DWG en UTF-8 (antes de 2007 viene en la página de códigos del plano).
static char *field_utf8(W *w, void *s, const char *type, const char *field, int *isnew) {
  char *u = NULL;
  *isnew = 0;
  if (!s || !dwg_dynapi_entity_utf8text(s, type, field, &u, isnew, NULL) || !u) return NULL;
  if (w->dwg->header.from_version < R_2007) {
    char *c = bit_TV_to_utf8(u, w->dwg->header.codepage);
    if (c && c != u) {
      u = c;
      *isnew = 1;
    }
  }
  return u;
}

// Escribe en una sola línea: los saltos pasan a [nl] y las tabulaciones a espacio.
static void put_line(FILE *f, const char *s, const char *nl) {
  for (; s && *s; s++) {
    if (*s == '\n') fputs(nl, f);
    else if (*s == '\t') fputc(' ', f);
    else if (*s != '\r') fputc(*s, f);
  }
}

static void gtext(W *w, int code, void *s, const char *type, const char *field, const char *nl) {
  int isnew;
  char *u = field_utf8(w, s, type, field, &isnew);
  fprintf(w->f, "%d\n", code);
  put_line(w->f, u, nl);
  fputc('\n', w->f);
  if (isnew) free(u);
}

static void info_text(W *w, void *s, const char *type, const char *field) {
  int isnew;
  char *u = field_utf8(w, s, type, field, &isnew);
  put_line(w->info, u, " ");
  if (isnew) free(u);
}

static Dwg_Object *deref(W *w, Dwg_Object_Ref *ref) { return ref ? dwg_ref_object(w->dwg, ref) : NULL; }

// Entrada de una tabla (bloques, capas). Antes de R13 la referencia es su posición en la tabla.
static Dwg_Object *entry_of(W *w, Dwg_Object_Ref *ref, int control, int type) {
  Dwg_Object *e = deref(w, ref);
  if (e && (int)e->fixedtype == type) return e;
  if (!ref || w->dwg->header.from_version > R_12) return NULL;
  for (BITCODE_BL i = 0; i < w->dwg->num_objects; i++) {
    Dwg_Object *o = &w->dwg->object[i];
    if ((int)o->fixedtype != control || !o->tio.object) continue;
    // Todas las tablas empiezan con los mismos campos.
    const Dwg_Object_LAYER_CONTROL *c = o->tio.object->tio.LAYER_CONTROL;
    int k = ref->r11_idx;
    e = c->entries && k >= 0 && k < (int)c->num_entries ? deref(w, c->entries[k]) : NULL;
    return e && (int)e->fixedtype == type ? e : NULL;
  }
  return NULL;
}

static Dwg_Object *block_of(W *w, Dwg_Object_Ref *ref) {
  return entry_of(w, ref, DWG_TYPE_BLOCK_CONTROL, DWG_TYPE_BLOCK_HEADER);
}

static void block_name(W *w, int code, Dwg_Object *hdr) {
  if (hdr->index < w->dwg->num_objects && !w->seen[hdr->index]) {
    w->seen[hdr->index] = 1;
    w->used[w->num_used++] = hdr;
  }
  fprintf(w->f, "%d\nB%llX\n", code, (unsigned long long)hdr->handle.value);
}

static void color(W *w, const Dwg_Color *c) {
  unsigned m = (unsigned)c->rgb >> 24;
  if (m < 0xc0) m = c->method;
  int i = (short)c->index;
  if (m == 0xc2) gi(w, 420, c->rgb & 0xFFFFFF);
  else if (m == 0xc3) gi(w, 62, i > 0 && i < 256 ? i : (int)(c->rgb & 0xff));
  else if (m == 0xc1) gi(w, 62, 0);
  else if (m != 0xc0 && i >= 0 && i < 256) gi(w, 62, i);
}

static int on_layer(W *w, const Dwg_Object_Entity *e, const char *name) {
  Dwg_Object *l = entry_of(w, e->layer, DWG_TYPE_LAYER_CONTROL, DWG_TYPE_LAYER);
  int isnew = 0;
  char *u = l ? field_utf8(w, l->tio.object->tio.LAYER, "LAYER", "name", &isnew) : NULL;
  int same = u && !strcasecmp(u, name);
  if (isnew) free(u);
  return same;
}

static void ltype_ref(W *w, Dwg_Object_Ref *ref) {
  Dwg_Object *t = entry_of(w, ref, DWG_TYPE_LTYPE_CONTROL, DWG_TYPE_LTYPE);
  if (t) gtext(w, 6, t->tio.object->tio.LTYPE, "LTYPE", "name", " ");
}

// Tipo de línea del objeto y su escala; sin código 6 es «por capa».
static void linetype(W *w, const Dwg_Object_Entity *e) {
  const Dwg_Version_Type v = w->dwg->header.from_version;
  if (v >= R_2000) {
    if (e->ltype_flags == 1) gs(w, 6, "BYBLOCK");
    else if (e->ltype_flags == 2) gs(w, 6, "CONTINUOUS");
    else if (e->ltype_flags == 3) ltype_ref(w, e->ltype);
  } else if (v < R_13b1 || !e->isbylayerlt) {
    ltype_ref(w, e->ltype);
  }
  if (e->ltype_scale > 0 && e->ltype_scale < 1e9 && e->ltype_scale != 1) gd(w, 48, e->ltype_scale);
}

// Grosor guardado (r2000+), en centésimas de mm; -1 por capa, -2 por bloque, -3 el de serie.
static void lineweight(W *w, int index, int skip) {
  if (w->dwg->header.from_version >= R_2000 && index != skip) gi(w, 370, dxf_cvt_lweight(index));
}

static void begin_c(W *w, const char *type, const Dwg_Object_Entity *e, const Dwg_Color *c) {
  gs(w, 0, type);
  Dwg_Object *l = entry_of(w, e->layer, DWG_TYPE_LAYER_CONTROL, DWG_TYPE_LAYER);
  if (l) gtext(w, 8, l->tio.object->tio.LAYER, "LAYER", "name", " ");
  else gs(w, 8, "0");
  color(w, c);
  linetype(w, e);
  lineweight(w, e->linewt, 29);
  if (w->space) {
    gi(w, 67, 1);
    gs(w, 410, w->space);
  }
}

static void begin(W *w, const char *type, const Dwg_Object_Entity *e) { begin_c(w, type, e, &e->color); }

// El estilo del texto recién escrito: su nombre, y se apunta para informar de su fuente.
static void used_style(W *w, Dwg_Object_Ref *ref) {
  Dwg_Object *s = entry_of(w, ref, DWG_TYPE_STYLE_CONTROL, DWG_TYPE_STYLE);
  if (!s || !s->tio.object || s->index >= w->dwg->num_objects) return;
  w->seen[s->index] = 1;
  gtext(w, 7, s->tio.object->tio.STYLE, "STYLE", "name", " ");
}

static void extrusion(W *w, BITCODE_BE n) {
  if (n.x == 0 && n.y == 0 && (n.z == 1 || n.z == 0)) return;
  gd(w, 210, n.x);
  gd(w, 220, n.y);
  gd(w, 230, n.z);
}

// TEXT, ATTRIB y ATTDEF comparten campos.
#define TEXT_FIELDS(t, TYPE, FIELD, VERT)                         \
  do {                                                            \
    XY(10, (t)->ins_pt);                                          \
    gd(w, 40, (t)->height);                                       \
    gtext(w, 1, (t), TYPE, FIELD, " ");                           \
    gdeg(w, 50, (t)->rotation);                                   \
    if ((t)->width_factor > 0) gd(w, 41, (t)->width_factor);      \
    if ((t)->horiz_alignment || (t)->vert_alignment) {            \
      gi(w, 72, (t)->horiz_alignment);                            \
      gi(w, VERT, (t)->vert_alignment);                           \
      XY(11, (t)->alignment_pt);                                  \
    }                                                             \
    extrusion(w, (t)->extrusion);                                 \
  } while (0)

static void hatch(W *w, const Dwg_Entity_HATCH *h) {
  extrusion(w, h->extrusion);
  gtext(w, 2, (void *)h, "HATCH", "name", " ");
  gi(w, 70, h->is_solid_fill);
  gi(w, 91, h->num_paths);
  for (BITCODE_BL i = 0; h->paths && i < h->num_paths; i++) {
    const Dwg_HATCH_Path *p = &h->paths[i];
    gi(w, 92, p->flag);
    if (p->flag & 2) {
      gi(w, 72, p->bulges_present);
      gi(w, 73, p->closed);
      gi(w, 93, p->num_segs_or_paths);
      for (BITCODE_BL j = 0; p->polyline_paths && j < p->num_segs_or_paths; j++) {
        XY(10, p->polyline_paths[j].point);
        if (p->bulges_present) gd(w, 42, p->polyline_paths[j].bulge);
      }
    } else {
      gi(w, 93, p->num_segs_or_paths);
      for (BITCODE_BL j = 0; p->segs && j < p->num_segs_or_paths; j++) {
        const Dwg_HATCH_PathSeg *s = &p->segs[j];
        gi(w, 72, s->curve_type);
        if (s->curve_type == 1) {
          XY(10, s->first_endpoint);
          XY(11, s->second_endpoint);
        } else if (s->curve_type == 2) {
          XY(10, s->center);
          gd(w, 40, s->radius);
          gdeg(w, 50, s->start_angle);
          gdeg(w, 51, s->end_angle);
          gi(w, 73, s->is_ccw);
        } else if (s->curve_type == 3) {
          XY(10, s->center);
          XY(11, s->endpoint);
          gd(w, 40, s->minor_major_ratio);
          gdeg(w, 50, s->start_angle);
          gdeg(w, 51, s->end_angle);
          gi(w, 73, s->is_ccw);
        } else if (s->curve_type == 4) {
          gi(w, 94, s->degree);
          gi(w, 73, s->is_rational);
          gi(w, 74, s->is_periodic);
          gi(w, 95, s->num_knots);
          gi(w, 96, s->num_control_points);
          for (BITCODE_BL k = 0; s->knots && k < s->num_knots; k++) gd(w, 40, s->knots[k]);
          for (BITCODE_BL k = 0; s->control_points && k < s->num_control_points; k++) {
            XY(10, s->control_points[k].point);
            if (s->is_rational) gd(w, 42, s->control_points[k].weight);
          }
        }
      }
    }
    gi(w, 97, 0);
  }
  gi(w, 75, h->style);
  if (h->is_solid_fill) return;
  // Las rayas del sombreado: ángulo, base, separación y trazos, ya a escala.
  gi(w, 78, h->num_deflines);
  for (BITCODE_BL i = 0; h->deflines && i < h->num_deflines; i++) {
    const Dwg_HATCH_DefLine *l = &h->deflines[i];
    gdeg(w, 53, l->angle);
    gd(w, 43, l->pt0.x), gd(w, 44, l->pt0.y);
    gd(w, 45, l->offset.x), gd(w, 46, l->offset.y);
    gi(w, 79, l->num_dashes);
    for (BITCODE_BL j = 0; l->dashes && j < l->num_dashes; j++) gd(w, 49, l->dashes[j]);
  }
}

// Flecha de una directriz: un triángulo en la punta `a`, si el primer tramo (hasta `b`) da.
static void arrow(W *w, const Dwg_Object_Entity *e, BITCODE_3DPOINT a, BITCODE_3DPOINT b, double size) {
  const double dx = b.x - a.x, dy = b.y - a.y, d = hypot(dx, dy);
  if (!(size > 0 && d > size)) return;
  const double ux = dx / d, uy = dy / d, bx = a.x + ux * size, by = a.y + uy * size, h = size / 6;
  begin(w, "SOLID", e);
  gd(w, 10, a.x), gd(w, 20, a.y);
  gd(w, 11, bx - uy * h), gd(w, 21, by + ux * h);
  gd(w, 12, bx + uy * h), gd(w, 22, by - ux * h);
  gd(w, 13, bx + uy * h), gd(w, 23, by - ux * h);
}

static void segment(W *w, const Dwg_Object_Entity *e, const Dwg_Color *c, BITCODE_3DPOINT a, BITCODE_3DPOINT b) {
  begin_c(w, "LINE", e, c);
  XY(10, a);
  XY(11, b);
}

static BITCODE_3DPOINT along(BITCODE_3DPOINT p, BITCODE_3DPOINT dir, double d) {
  return (BITCODE_3DPOINT){p.x + dir.x * d, p.y + dir.y * d, p.z + dir.z * d};
}

// Líneas múltiples (muros): cada elemento va desplazado sobre el inglete de cada vértice; los
// parámetros siguientes son las distancias donde su trazo empieza y se corta.
static int mline(W *w, const Dwg_Object_Entity *e, const Dwg_Entity_MLINE *s) {
  Dwg_Object *o = deref(w, s->mlinestyle);
  const Dwg_Object_MLINESTYLE *st = o && o->fixedtype == DWG_TYPE_MLINESTYLE ? o->tio.object->tio.MLINESTYLE : NULL;
  const int closed = s->flags & MLINE_FLAGS_CLOSED, n = s->verts ? s->num_verts : 0;
  int drawn = 0;
  for (int i = 0; n > 1 && i < n; i++) {
    const Dwg_MLINE_vertex *a = &s->verts[i], *b = &s->verts[(i + 1) % n];
    const int first = !closed && i == 0, last = !closed && i == n - 1;
    double min = 0, max = 0;
    int any = 0;
    for (int j = 0; a->lines && j < s->num_lines; j++) {
      const Dwg_MLINE_line *p = &a->lines[j];
      if (!p->segparms || !p->num_segparms) continue;
      const double off = p->segparms[0];
      if (!any || off < min) min = off;
      if (!any || off > max) max = off;
      any = 1;
      if (last || !b->lines || !b->lines[j].segparms || !b->lines[j].num_segparms) continue;
      // El color es el del elemento en el estilo; «por capa», el del objeto.
      const Dwg_Color *c = &e->color;
      if (st && st->lines && j < st->num_lines && st->lines[j].color.index != 256 &&
          (unsigned)st->lines[j].color.rgb >> 24 != 0xc0)
        c = &st->lines[j].color;
      const BITCODE_3DPOINT from = along(a->vertex, a->miter_direction, off),
                            to = along(b->vertex, b->miter_direction, b->lines[j].segparms[0]);
      if (p->num_segparms < 2) segment(w, e, c, from, to), drawn = 1;
      for (int k = 1; k < p->num_segparms; k += 2) {
        segment(w, e, c, along(from, a->vertex_direction, p->segparms[k]),
                k + 1 < p->num_segparms ? along(from, a->vertex_direction, p->segparms[k + 1]) : to);
        drawn = 1;
      }
    }
    // Ingletes marcados y remates rectos de los extremos, según el estilo y el objeto.
    const int cap = st && ((first && st->flag & 16 && !(s->flags & MLINE_FLAGS_SUPPRESS_START_CAPS)) ||
                           (last && st->flag & 256 && !(s->flags & MLINE_FLAGS_SUPPRESS_END_CAPS)));
    if (any && max > min && (cap || (st && st->flag & 2 && !first && !last)))
      segment(w, e, &e->color, along(a->vertex, a->miter_direction, min), along(a->vertex, a->miter_direction, max));
  }
  return drawn;
}

// Directriz con texto o bloque: trazos con su flecha y el contenido.
static int multileader(W *w, const Dwg_Object_Entity *e, const Dwg_Entity_MULTILEADER *s) {
  const Dwg_MLEADER_AnnotContext *c = &s->ctx;
  int drawn = 0;
  for (BITCODE_BL i = 0; c->leaders && i < c->num_leaders; i++) {
    const Dwg_LEADER_Node *n = &c->leaders[i];
    for (BITCODE_BL j = 0; n->lines && j < n->num_lines; j++) {
      const Dwg_LEADER_Line *l = &n->lines[j];
      const unsigned num = l->points ? l->num_points : 0, total = num + (n->has_lastleaderlinepoint ? 1 : 0);
      if (total < 2 || (w->dwg->header.from_version >= R_2010 && l->type == 0)) continue; // 0: trazo invisible
      begin(w, "LWPOLYLINE", e);
      gi(w, 90, total);
      gi(w, 70, 0);
      for (unsigned k = 0; k < num; k++) XY(10, l->points[k]);
      if (n->has_lastleaderlinepoint) XY(10, n->lastleaderlinepoint);
      drawn = 1;
      arrow(w, e, l->points ? l->points[0] : n->lastleaderlinepoint, num > 1 ? l->points[1] : n->lastleaderlinepoint,
            c->arrow_size);
    }
    if (n->has_dogleg && n->has_lastleaderlinepoint && n->dogleg_length > 0) {
      begin(w, "LINE", e);
      XY(10, n->lastleaderlinepoint);
      gd(w, 11, n->lastleaderlinepoint.x + n->dogleg_vector.x * n->dogleg_length);
      gd(w, 21, n->lastleaderlinepoint.y + n->dogleg_vector.y * n->dogleg_length);
    }
  }
  if (c->has_content_txt && c->content.txt.default_text) {
    const Dwg_MLEADER_Content_MText *t = &c->content.txt;
    char *u = w->dwg->header.from_version >= R_2007 ? bit_convert_TU((BITCODE_TU)t->default_text)
                                                    : bit_TV_to_utf8(t->default_text, w->dwg->header.codepage);
    if (u) {
      begin(w, "MTEXT", e);
      XY(10, t->location);
      gd(w, 40, c->text_height);
      gd(w, 41, t->width);
      gi(w, 71, t->alignment >= 1 && t->alignment <= 3 ? t->alignment : 1);
      XY(11, t->direction);
      fputs("1\n", w->f);
      put_line(w->f, u, "\\P");
      fputc('\n', w->f);
      drawn = 1;
      if (u != t->default_text) free(u);
    }
  } else if (c->has_content_blk) {
    const Dwg_MLEADER_Content_Block *k = &c->content.blk;
    Dwg_Object *b = block_of(w, k->block_table);
    if (b) {
      begin(w, "INSERT", e);
      block_name(w, 2, b);
      XY(10, k->location);
      gd(w, 41, k->scale.x);
      gd(w, 42, k->scale.y);
      gdeg(w, 50, k->rotation);
      drawn = 1;
    }
  }
  return drawn;
}

// Hacia la sección principal la dirección es absoluta; LibreDWG le suma su inicio y no la encuentra.
static Dwg_Object *jump(const Dwg_Data *dwg, Dwg_Object *o) {
  const Dwg_Entity_JUMP *j = o->tio.entity->tio.JUMP;
  if (j->jump_entity_section == DWG_ENTITY_SECTION)
    for (BITCODE_BL i = 0; i < dwg->num_objects; i++)
      if (dwg->object[i].address == j->jump_address) return &dwg->object[i];
  return dwg_resolve_jump(o);
}

// Vértices o atributos que cuelgan de una polilínea o de una inserción.
// Antes de R13 van justo detrás de su dueño en la lista de objetos.
static Dwg_Object *sub_after(W *w, Dwg_Object *owner, Dwg_Object *cur) {
  if (w->dwg->header.version >= R_13b1)
    return cur ? get_next_owned_subentity(owner, cur) : get_first_owned_subentity(owner);
  Dwg_Object *o = dwg_next_object(cur ? cur : owner);
  // Lo editado se movió al final del archivo y queda un salto hasta allí.
  if (o && o->fixedtype == DWG_TYPE_JUMP && o->tio.entity && o->tio.entity->tio.JUMP) o = jump(w->dwg, o);
  return o && (o->fixedtype == DWG_TYPE_ATTRIB || is_attrib_vertex(o->fixedtype)) ? o : NULL;
}

#define EACH_SUB(owner, sub)                                          \
  for (Dwg_Object *sub = sub_after(w, owner, NULL);                   \
       sub && guard_ < w->dwg->num_objects; guard_++,                 \
       sub = sub_after(w, owner, sub))

// Antes de R13 lo borrado (o pasado a un bloque) sigue en el archivo, marcado en el tipo.
static int erased(W *w, const Dwg_Object *o) { return w->dwg->header.version < R_13b1 && o->type > 127; }

// ---- Gráficos que el archivo guarda con los objetos de otros programas

#define PI_ 3.14159265358979323846
#define MAX_PUSH 16

static BITCODE_3BD vec(double x, double y, double z) { return (BITCODE_3BD){x, y, z}; }
static BITCODE_3BD cross(BITCODE_3BD a, BITCODE_3BD b) {
  return vec(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}
static BITCODE_3BD unit(BITCODE_3BD a) {
  const double n = sqrt(a.x * a.x + a.y * a.y + a.z * a.z);
  return n > 0 ? vec(a.x / n, a.y / n, a.z / n) : vec(0, 0, 1);
}

// [m] es 4x4 por filas, con el desplazamiento en la última columna.
static BITCODE_3BD moved(const double *m, double x, double y, double z) {
  return vec(m[0] * x + m[1] * y + m[2] * z + m[3], m[4] * x + m[5] * y + m[6] * z + m[7],
             m[8] * x + m[9] * y + m[10] * z + m[11]);
}

// Arco (o círculo) de centro [c] desde [a] hacia [b], vectores unitarios perpendiculares.
static void proxy_arc(W *w, const Dwg_Object_Entity *e, const Dwg_Color *col, const double *m, int flat,
                      BITCODE_3BD c, double r, BITCODE_3BD a, BITCODE_3BD b, double sweep) {
  const int full = fabs(sweep) >= 2 * PI_ - 1e-9;
  // En el plano y sin transformar sigue siendo un círculo o un arco: se puede medir su radio.
  if (flat && fabs(a.z) < 1e-9 && fabs(b.z) < 1e-9) {
    begin_c(w, full ? "CIRCLE" : "ARC", e, col);
    XY(10, c);
    gd(w, 40, r);
    if (!full) {
      double from = atan2(a.y, a.x);
      double s = sweep * (a.x * b.y - a.y * b.x < 0 ? -1 : 1);
      if (s < 0) from += s, s = -s;
      gdeg(w, 50, from);
      gdeg(w, 51, from + s);
    }
    return;
  }
  const int n = full ? 72 : 2 + (int)(fabs(sweep) / (PI_ / 36));
  begin_c(w, "LWPOLYLINE", e, col);
  gi(w, 90, n + 1);
  gi(w, 70, 0);
  for (int i = 0; i <= n && i <= 1000; i++) {
    const double t = sweep * i / n, u = r * cos(t), v = r * sin(t);
    const BITCODE_3BD q = moved(m, c.x + u * a.x + v * b.x, c.y + u * a.y + v * b.y, c.z + u * a.z + v * b.z);
    XY(10, q);
  }
}

// Polilínea guardada dentro de los gráficos: longitud y la misma codificación de bits que
// una LWPOLYLINE del DWG.
static int proxy_polyline(W *w, const Dwg_Object_Entity *e, const Dwg_Color *col, const double *m,
                          const unsigned char *data, size_t size) {
  if (size < 8) return 0;
  Bit_Chain d = {0};
  d.chain = (unsigned char *)data + 4;
  d.size = (size_t)data[0] | (size_t)data[1] << 8 | (size_t)data[2] << 16 | (size_t)data[3] << 24;
  if (d.size > size - 4) return 0;
  d.version = d.from_version = w->dwg->header.from_version;
  const unsigned flag = bit_read_BS(&d);
  if (flag & 4) bit_read_BD(&d);
  if (flag & 8) bit_read_BD(&d);
  if (flag & 2) bit_read_BD(&d);
  if (flag & 1) bit_read_BD(&d), bit_read_BD(&d), bit_read_BD(&d);
  const BITCODE_BL n = bit_read_BL(&d);
  const BITCODE_BL bulges = flag & 16 ? bit_read_BL(&d) : 0;
  if (d.version >= R_2010 && flag & 1024) bit_read_BL(&d);
  if (flag & 32) bit_read_BL(&d);
  if (n < 2 || n > d.size || bulges > n) return 0; // cada punto ocupa más de un byte
  double *v = malloc(n * 3 * sizeof *v);
  if (!v) return 0;
  for (BITCODE_BL i = 0; i < n; i++) {
    const int full = !i || d.version < R_2000b;
    v[i * 3] = full ? bit_read_RD(&d) : bit_read_DD(&d, v[i * 3 - 3]);
    v[i * 3 + 1] = full ? bit_read_RD(&d) : bit_read_DD(&d, v[i * 3 - 2]);
    v[i * 3 + 2] = 0;
  }
  for (BITCODE_BL i = 0; i < bulges; i++) v[i * 3 + 2] = bit_read_BD(&d);
  const int ok = d.byte <= d.size;
  if (ok) {
    const double side = m[0] * m[5] - m[1] * m[4] < 0 ? -1 : 1; // en espejo, la curva gira al revés
    begin_c(w, "LWPOLYLINE", e, col);
    gi(w, 90, n);
    gi(w, 70, flag & 512 ? 1 : 0);
    for (BITCODE_BL i = 0; i < n; i++) {
      const BITCODE_3BD q = moved(m, v[i * 3], v[i * 3 + 1], 0);
      XY(10, q);
      if (v[i * 3 + 2] != 0) gd(w, 42, side * v[i * 3 + 2]);
    }
  }
  free(v);
  return ok;
}

static unsigned le32(const unsigned char *d) {
  return d[0] | d[1] << 8 | d[2] << 16 | (unsigned)d[3] << 24;
}

// Cáscara (puntas de flecha y rellenos): vértices y caras; se dibuja el borde de cada cara.
// Cada cara es su número de vértices (negativo si es un hueco) y sus índices.
static int proxy_shell(W *w, const Dwg_Object_Entity *e, const Dwg_Color *col, const double *m,
                       const unsigned char *d, size_t size) {
  if (size < 8) return 0;
  const size_t n = le32(d);
  if (n < 2 || n > (size - 8) / 24) return 0;
  const unsigned char *faces = d + 4 + n * 24;
  const size_t len = le32(faces), room = (size - 8 - n * 24) / 4;
  if (!len || len > room) return 0;
  int drawn = 0;
  for (size_t i = 0; i < len;) {
    const int k = abs((int)le32(faces + 4 + i++ * 4));
    if (k < 2 || (size_t)k > len - i) return 0;
    for (int j = 0; j < k; j++)
      if (le32(faces + 4 + (i + j) * 4) >= n) return 0;
    begin_c(w, "LWPOLYLINE", e, col);
    gi(w, 90, k);
    gi(w, 70, k > 2);
    for (int j = 0; j < k; j++, i++) {
      double v[3];
      memcpy(v, d + 4 + (size_t)le32(faces + 4 + i * 4) * 24, sizeof v);
      const BITCODE_3BD q = moved(m, v[0], v[1], v[2]);
      XY(10, q);
    }
    drawn = 1;
  }
  return drawn;
}

// "AeccDbPipe (AeccNetwork130)": lo que se guarda sin el complemento del programa que hizo
// el objeto es un recuadro con el nombre de su clase, no el objeto.
static int class_name(const char *s) {
  const char *db = strstr(s, "Db"), *p = strstr(s, " (");
  return db && p && db < p && !memchr(s, ' ', (size_t)(p - s)) && s[strlen(s) - 1] == ')';
}

// Dibuja los gráficos guardados con [e]. Devuelve cuántos trazos salen; en [skipped],
// los que el archivo guarda en un formato que no se lee.
static int proxy(W *w, const Dwg_Object_Entity *e, int *skipped) {
  Dwg_Proxy_Graphic *g = NULL;
  BITCODE_BL n = 0;
  *skipped = 0;
  if (dwg_proxy_graphics(e, &g, &n) || !g) return 0;
  double stack[MAX_PUSH + 1][16] = {{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}};
  int depth = 0, over = 0, drawn = 0;
  Dwg_Color col = e->color;
  for (BITCODE_BL i = 0; i < n; i++) {
    const Dwg_Proxy_Graphic *p = &g[i];
    const double *m = stack[depth];
    const int flat = depth == 0;
    switch ((int)p->type) {
    case DWG_PROXY_GFX_PUSH_MODELXFORM:
    case DWG_PROXY_GFX_PUSH_MODELXFORM2:
      if (depth == MAX_PUSH) {
        over++;
        break;
      }
      for (int r = 0; r < 4; r++)
        for (int c = 0; c < 4; c++) {
          double v = 0;
          for (int k = 0; k < 4; k++) v += m[r * 4 + k] * p->matrix[k * 4 + c];
          stack[depth + 1][r * 4 + c] = v;
        }
      depth++;
      break;
    case DWG_PROXY_GFX_POP_MODELXFORM:
      if (over) over--;
      else if (depth) depth--;
      break;
    case DWG_PROXY_GFX_SUBENT_COLOR:
      col = e->color;
      col.index = p->value;
      col.rgb = 0;
      col.method = 0;
      break;
    case DWG_PROXY_GFX_SUBENT_TRUECOLOR:
      col = e->color;
      col.rgb = p->value;
      col.method = 0;
      break;
    case DWG_PROXY_GFX_CIRCLE: {
      const BITCODE_3BD z = unit(vec(p->normal.x, p->normal.y, p->normal.z));
      const BITCODE_3BD a = fabs(z.x) < 1.0 / 64 && fabs(z.y) < 1.0 / 64 ? unit(cross(vec(0, 1, 0), z))
                                                                        : unit(cross(vec(0, 0, 1), z));
      proxy_arc(w, e, &col, m, flat, vec(p->pt1.x, p->pt1.y, p->pt1.z), p->radius, a, cross(z, a), 2 * PI_);
      drawn++;
      break;
    }
    case DWG_PROXY_GFX_CIRCULARARC: {
      const BITCODE_3BD z = unit(vec(p->normal.x, p->normal.y, p->normal.z));
      const BITCODE_3BD a = unit(vec(p->direction.x, p->direction.y, p->direction.z));
      proxy_arc(w, e, &col, m, flat, vec(p->pt1.x, p->pt1.y, p->pt1.z), p->radius, a, cross(z, a), p->sweep);
      drawn++;
      break;
    }
    case DWG_PROXY_GFX_CIRCLE3PT:
    case DWG_PROXY_GFX_CIRCULARARC3PT: {
      const BITCODE_3BD a = moved(m, p->pt1.x, p->pt1.y, p->pt1.z);
      const BITCODE_3BD b = moved(m, p->pt2.x, p->pt2.y, p->pt2.z);
      const BITCODE_3BD c = moved(m, p->pt3.x, p->pt3.y, p->pt3.z);
      const double bx = b.x - a.x, by = b.y - a.y, cx = c.x - a.x, cy = c.y - a.y;
      const double d = 2 * (bx * cy - by * cx);
      if (d == 0) break;
      const double ux = (cy * (bx * bx + by * by) - by * (cx * cx + cy * cy)) / d;
      const double uy = (bx * (cx * cx + cy * cy) - cx * (bx * bx + by * by)) / d;
      const BITCODE_3BD o = vec(a.x + ux, a.y + uy, 0);
      begin_c(w, p->type == DWG_PROXY_GFX_CIRCLE3PT ? "CIRCLE" : "ARC", e, &col);
      XY(10, o);
      gd(w, 40, hypot(ux, uy));
      if (p->type != DWG_PROXY_GFX_CIRCLE3PT) {
        const BITCODE_3BD from = d > 0 ? a : c, to = d > 0 ? c : a;
        gdeg(w, 50, atan2(from.y - o.y, from.x - o.x));
        gdeg(w, 51, atan2(to.y - o.y, to.x - o.x));
      }
      drawn++;
      break;
    }
    case DWG_PROXY_GFX_POLYLINE:
    case DWG_PROXY_GFX_POLYLINE_NORMAL:
    case DWG_PROXY_GFX_POLYGON:
      if (p->num_points < 2 || !p->points) break;
      begin_c(w, "LWPOLYLINE", e, &col);
      gi(w, 90, p->num_points);
      gi(w, 70, p->type == DWG_PROXY_GFX_POLYGON);
      for (BITCODE_RL k = 0; k < p->num_points; k++) {
        const BITCODE_3BD q = moved(m, p->points[k].x, p->points[k].y, p->points[k].z);
        XY(10, q);
      }
      drawn++;
      break;
    case DWG_PROXY_GFX_TEXT:
    case DWG_PROXY_GFX_TEXT2:
    case DWG_PROXY_GFX_UTEXT:
    case DWG_PROXY_GFX_UTEXT2: {
      if (!p->text || !*p->text) break;
      const BITCODE_3BD at = moved(m, p->pt1.x, p->pt1.y, p->pt1.z);
      const BITCODE_3RD d = p->direction;
      // La altura y la dirección siguen a la transformación.
      const double dx = m[0] * d.x + m[1] * d.y + m[2] * d.z, dy = m[4] * d.x + m[5] * d.y + m[6] * d.z;
      begin_c(w, "TEXT", e, &col);
      XY(10, at);
      gd(w, 40, p->height * hypot(m[1], m[5]));
      fputs("1\n", w->f);
      put_line(w->f, p->text, " ");
      fputc('\n', w->f);
      gdeg(w, 50, atan2(dy, dx));
      if (p->width_factor > 0) gd(w, 41, p->width_factor);
      drawn++;
      if (class_name(p->text)) {
        (*skipped)++;
        // En el origen es que el objeto ni siquiera tiene sitio: estiraría el encuadre.
        if (fabs(at.x) <= p->height && fabs(at.y) <= p->height) w->bad = 1;
      }
      break;
    }
    case DWG_PROXY_GFX_LWPOLYLINE:
      if (proxy_polyline(w, e, &col, m, p->data, p->data_size)) drawn++;
      else (*skipped)++;
      break;
    case DWG_PROXY_GFX_SHELL:
      if (proxy_shell(w, e, &col, m, p->data, p->data_size)) drawn++;
      else (*skipped)++;
      break;
    case DWG_PROXY_GFX_MESH:
      (*skipped)++;
      break;
    }
  }
  dwg_free_proxy_graphics(g, n);
  return drawn;
}

// Dónde está un objeto que no se dibuja, para poder llevar hasta allí.
static int position(W *w, const Dwg_Object *o, const Dwg_Object_Entity *e, double *x, double *y) {
  Dwg_Proxy_Graphic *g = NULL;
  BITCODE_BL n = 0;
  int found = 0;
  if (!dwg_proxy_graphics(e, &g, &n) && g) {
    for (BITCODE_BL i = 0; !found && i < n; i++)
      if (g[i].type == DWG_PROXY_GFX_EXTENTS) {
        *x = (g[i].pt1.x + g[i].pt2.x) / 2;
        *y = (g[i].pt1.y + g[i].pt2.y) / 2;
        found = 1;
      }
    dwg_free_proxy_graphics(g, n);
  }
  if (found) return 1;
#define AT(p) (*x = (p).x, *y = (p).y, 1)
  switch ((int)o->fixedtype) {
  case DWG_TYPE_POINT: *x = e->tio.POINT->x, *y = e->tio.POINT->y; return 1;
  case DWG_TYPE__3DSOLID:
  case DWG_TYPE_REGION:
  case DWG_TYPE_BODY: {
    const Dwg_Entity__3DSOLID *s = e->tio._3DSOLID;
    if (s->point_present && (s->point.x != 0 || s->point.y != 0)) return AT(s->point);
    if (s->num_wires && s->wires && s->wires[0].num_points && s->wires[0].points) return AT(s->wires[0].points[0]);
    return 0;
  }
  case DWG_TYPE_RAY:
  case DWG_TYPE_XLINE: return AT(e->tio.RAY->point);
  case DWG_TYPE_TOLERANCE: return AT(e->tio.TOLERANCE->ins_pt);
  case DWG_TYPE_MLINE: return AT(e->tio.MLINE->base_point);
  case DWG_TYPE_IMAGE: return AT(e->tio.IMAGE->pt0);
  case DWG_TYPE_WIPEOUT: return AT(e->tio.WIPEOUT->pt0);
  case DWG_TYPE_OLE2FRAME: return AT(e->tio.OLE2FRAME->pt1);
  case DWG_TYPE_PDFUNDERLAY:
  case DWG_TYPE_DGNUNDERLAY:
  case DWG_TYPE_DWFUNDERLAY: return AT(e->tio.PDFUNDERLAY->ins_pt);
  case DWG_TYPE_MESH: {
    const Dwg_Entity_MESH *s = e->tio.MESH;
    return s->num_subdiv_vertex && s->subdiv_vertex ? AT(s->subdiv_vertex[0]) : 0;
  }
  case DWG_TYPE_DIMENSION_ORDINATE:
  case DWG_TYPE_DIMENSION_LINEAR:
  case DWG_TYPE_DIMENSION_ALIGNED:
  case DWG_TYPE_DIMENSION_ANG3PT:
  case DWG_TYPE_DIMENSION_ANG2LN:
  case DWG_TYPE_DIMENSION_RADIUS:
  case DWG_TYPE_DIMENSION_DIAMETER:
  case DWG_TYPE_ARC_DIMENSION:
  case DWG_TYPE_LARGE_RADIAL_DIMENSION: return AT(e->tio.DIMENSION_common->def_pt);
  case DWG_TYPE_INSERT:
  case DWG_TYPE_ACIDBLOCKREFERENCE: return AT(e->tio.INSERT->ins_pt);
  case DWG_TYPE_MINSERT: return AT(e->tio.MINSERT->ins_pt);
  case DWG_TYPE_TABLE: return AT(e->tio.TABLE->ins_pt);
  case DWG_TYPE_LIGHT: return AT(e->tio.LIGHT->position);
  case DWG_TYPE_POLYLINE_PFACE: {
    BITCODE_BL guard_ = 0;
    EACH_SUB((Dwg_Object *)o, sub)
      if (sub->fixedtype == DWG_TYPE_VERTEX_PFACE && sub->tio.entity)
        return AT(sub->tio.entity->tio.VERTEX_PFACE->point);
    return 0;
  }
  }
#undef AT
  return 0;
}

// Ventana gráfica de una presentación: dónde está en la hoja, qué parte del modelo
// enseña y qué capas lleva congeladas.
static void viewport(W *w, const Dwg_Object_Entity *e) {
  Dwg_Entity_VIEWPORT *v = e->tio.VIEWPORT;
  begin(w, "DVXVIEWPORT", e);
  fprintf(w->f, "5\n%lX\n", (unsigned long)w->dwg->object[e->objid].handle.value);
  if (e->invisible) gi(w, 60, 1); // las de Inventor: sin marco, pero con contenido
  XY(10, v->center);
  gd(w, 40, v->width);
  gd(w, 41, v->height);
  XY(12, v->VIEWCTR);
  gd(w, 45, v->VIEWSIZE);
  XY(17, v->view_target);
  gd(w, 37, v->view_target.z);
  XY(16, v->VIEWDIR);
  gd(w, 36, v->VIEWDIR.z);
  gdeg(w, 51, v->VIEWTWIST);
  gi(w, 90, (long)v->status_flag);
  for (BITCODE_BL i = 0; v->frozen_layers && i < v->num_frozen_layers && i < w->dwg->num_objects; i++) {
    Dwg_Object *l = entry_of(w, v->frozen_layers[i], DWG_TYPE_LAYER_CONTROL, DWG_TYPE_LAYER);
    if (l && l->tio.object) gtext(w, 3, l->tio.object->tio.LAYER, "LAYER", "name", " ");
  }
}

// Cuenta lo que no se dibuja y deja en el DXF su posición (se mueve con el bloque que lo lleve).
static void missing(W *w, const Dwg_Object *o, const Dwg_Object_Entity *e) {
  const int other = o->fixedtype == DWG_TYPE_PROXY_ENTITY || o->fixedtype == DWG_TYPE_UNKNOWN_ENT;
  const char *kind = other ? "PROXY" : o->dxfname ? o->dxfname : o->name;
  count(w, kind);
  double x = 0, y = 0;
  if (!position(w, o, e, &x, &y) || !isfinite(x) || !isfinite(y) || fabs(x) >= 1e12 || fabs(y) >= 1e12) return;
  begin(w, "DVXMISSING", e);
  fputs("2\n", w->f);
  put_line(w->f, kind && *kind ? kind : "?", " ");
  fputc('\n', w->f);
  gd(w, 10, x);
  gd(w, 20, y);
}

// Tamaño de las marcas de punto: PDSIZE en unidades del dibujo o, si no es positivo, un tanto
// por ciento (5 con cero) del alto de la vista, que aquí es la del dibujo entero en una pantalla
// apaisada. 0: no se puede saber.
static double point_size(const W *w) {
  const Dwg_Header_Variables *h = &w->dwg->header_vars;
  if (h->PDSIZE > 0) return h->PDSIZE;
  const double x = w->space ? h->PEXTMAX.x - h->PEXTMIN.x : h->EXTMAX.x - h->EXTMIN.x;
  const double y = w->space ? h->PEXTMAX.y - h->PEXTMIN.y : h->EXTMAX.y - h->EXTMIN.y;
  if (!(x >= 0 && y >= 0 && x < 1e12 && y < 1e12)) return 0;
  return (h->PDSIZE < 0 ? -h->PDSIZE : 5) / 100 * fmax(y, x / 1.6);
}

static void entity(W *w, Dwg_Object *o) {
  if (o->supertype != DWG_SUPERTYPE_ENTITY || !o->tio.entity) return;
  const Dwg_Object_Entity *e = o->tio.entity;
  // Una ventana invisible puede tener contenido: decide el lector.
  if (erased(w, o) || (e->invisible && !(w->space && o->fixedtype == DWG_TYPE_VIEWPORT))) return;
  BITCODE_BL guard_ = 0;
  fflush(w->f);
  long mark = ftell(w->f);
  w->bad = 0;
  switch ((int)o->fixedtype) {
  case DWG_TYPE__3DLINE: {
    const Dwg_Entity__3DLINE *s = e->tio._3DLINE;
    begin(w, "LINE", e);
    XY(10, s->start);
    XY(11, s->end);
    break;
  }
  case DWG_TYPE_LINE: {
    const Dwg_Entity_LINE *s = e->tio.LINE;
    begin(w, "LINE", e);
    XY(10, s->start);
    XY(11, s->end);
    break;
  }
  case DWG_TYPE_CIRCLE: {
    const Dwg_Entity_CIRCLE *s = e->tio.CIRCLE;
    begin(w, "CIRCLE", e);
    XY(10, s->center);
    gd(w, 40, s->radius);
    extrusion(w, s->extrusion);
    break;
  }
  case DWG_TYPE_ARC: {
    const Dwg_Entity_ARC *s = e->tio.ARC;
    begin(w, "ARC", e);
    XY(10, s->center);
    gd(w, 40, s->radius);
    gdeg(w, 50, s->start_angle);
    gdeg(w, 51, s->end_angle);
    extrusion(w, s->extrusion);
    break;
  }
  case DWG_TYPE_ELLIPSE: {
    const Dwg_Entity_ELLIPSE *s = e->tio.ELLIPSE;
    begin(w, "ELLIPSE", e);
    XY(10, s->center);
    XY(11, s->sm_axis);
    gd(w, 40, s->axis_ratio);
    gd(w, 41, s->start_angle);
    gd(w, 42, s->end_angle);
    extrusion(w, s->extrusion);
    break;
  }
  case DWG_TYPE_LWPOLYLINE: {
    const Dwg_Entity_LWPOLYLINE *s = e->tio.LWPOLYLINE;
    begin(w, "LWPOLYLINE", e);
    gi(w, 90, s->num_points);
    // 128: los trazos discontinuos siguen por los vértices.
    gi(w, 70, (s->flag & 512 ? 1 : 0) | (s->flag & 256 ? 128 : 0));
    if ((s->flag & 4) && s->const_width != 0) gd(w, 43, s->const_width);
    for (BITCODE_BL i = 0; s->points && i < s->num_points; i++) {
      XY(10, s->points[i]);
      if (s->widths && i < s->num_widths && (s->widths[i].start != 0 || s->widths[i].end != 0)) {
        gd(w, 40, s->widths[i].start);
        gd(w, 41, s->widths[i].end);
      }
      if (s->bulges && i < s->num_bulges && s->bulges[i] != 0) gd(w, 42, s->bulges[i]);
    }
    extrusion(w, s->extrusion);
    break;
  }
  case DWG_TYPE_POLYLINE_2D: {
    const Dwg_Entity_POLYLINE_2D *s = e->tio.POLYLINE_2D;
    begin(w, "POLYLINE", e);
    gi(w, 70, s->flag & ~(8 | 16 | 64));
    if (s->start_width != 0) gd(w, 40, s->start_width);
    if (s->end_width != 0) gd(w, 41, s->end_width);
    extrusion(w, s->extrusion);
    EACH_SUB(o, v) {
      if (v->fixedtype != DWG_TYPE_VERTEX_2D || !v->tio.entity || erased(w, v)) continue;
      const Dwg_Entity_VERTEX_2D *p = v->tio.entity->tio.VERTEX_2D;
      gs(w, 0, "VERTEX");
      gi(w, 70, p->flag);
      XY(10, p->point);
      if (p->start_width != 0) gd(w, 40, p->start_width);
      if (p->end_width != 0) gd(w, 41, p->end_width);
      if (p->bulge != 0) gd(w, 42, p->bulge);
    }
    gs(w, 0, "SEQEND");
    break;
  }
  case DWG_TYPE_POLYLINE_3D: {
    const Dwg_Entity_POLYLINE_3D *s = e->tio.POLYLINE_3D;
    begin(w, "POLYLINE", e);
    gi(w, 70, 8 | (s->flag & 1));
    EACH_SUB(o, v) {
      if (v->fixedtype != DWG_TYPE_VERTEX_3D || !v->tio.entity || erased(w, v)) continue;
      const Dwg_Entity_VERTEX_3D *p = v->tio.entity->tio.VERTEX_3D;
      gs(w, 0, "VERTEX");
      gi(w, 70, p->flag);
      XY(10, p->point);
    }
    gs(w, 0, "SEQEND");
    break;
  }
  case DWG_TYPE_SPLINE: {
    const Dwg_Entity_SPLINE *s = e->tio.SPLINE;
    begin(w, "SPLINE", e);
    gi(w, 70, (s->closed_b ? 1 : 0) | (s->rational ? 4 : 0));
    gi(w, 71, s->degree);
    for (BITCODE_BL i = 0; s->knots && i < s->num_knots; i++) gd(w, 40, s->knots[i]);
    for (BITCODE_BL i = 0; s->ctrl_pts && i < s->num_ctrl_pts; i++) {
      XY(10, s->ctrl_pts[i]);
      if (s->rational) gd(w, 41, s->ctrl_pts[i].w);
    }
    for (BITCODE_BL i = 0; s->fit_pts && i < s->num_fit_pts; i++) XY(11, s->fit_pts[i]);
    if (!s->num_ctrl_pts) { // solo puntos de paso: la curva necesita las tangentes de los extremos
      XY(12, s->beg_tan_vec);
      XY(13, s->end_tan_vec);
    }
    break;
  }
  case DWG_TYPE_SOLID:
  case DWG_TYPE_TRACE: { // mismos campos
    const Dwg_Entity_SOLID *s = e->tio.SOLID;
    begin(w, "SOLID", e);
    XY(10, s->corner1);
    XY(11, s->corner2);
    XY(12, s->corner3);
    XY(13, s->corner4);
    extrusion(w, s->extrusion);
    break;
  }
  case DWG_TYPE__3DFACE: {
    const Dwg_Entity__3DFACE *s = e->tio._3DFACE;
    begin(w, "3DFACE", e);
    XY(10, s->corner1);
    XY(11, s->corner2);
    XY(12, s->corner3);
    XY(13, s->corner4);
    break;
  }
  case DWG_TYPE_WIPEOUT: { // máscara: tapa lo que se dibujó antes
    const Dwg_Entity_WIPEOUT *s = e->tio.WIPEOUT;
    // La invertida (tapa por fuera del contorno) no se sabe dibujar.
    if (s->clip_mode || !s->clip_verts || s->num_clip_verts < 2 || s->num_clip_verts > 10000) {
      missing(w, o, e);
      return;
    }
    begin(w, "WIPEOUT", e);
    XY(10, s->pt0);
    XY(11, s->uvec);
    XY(12, s->vvec);
    XY(13, s->image_size);
    for (BITCODE_BL i = 0; i < s->num_clip_verts; i++) XY(14, s->clip_verts[i]);
    break;
  }
  case DWG_TYPE_DIMENSION_ORDINATE:
  case DWG_TYPE_DIMENSION_LINEAR:
  case DWG_TYPE_DIMENSION_ALIGNED:
  case DWG_TYPE_DIMENSION_ANG3PT:
  case DWG_TYPE_DIMENSION_ANG2LN:
  case DWG_TYPE_DIMENSION_RADIUS:
  case DWG_TYPE_DIMENSION_DIAMETER:
  case DWG_TYPE_ARC_DIMENSION:
  case DWG_TYPE_LARGE_RADIAL_DIMENSION: {
    const Dwg_DIMENSION_common *s = e->tio.DIMENSION_common;
    Dwg_Object *b = block_of(w, s->block);
    if (!b) {
      // Las cotas de restricción de los bloques dinámicos no se ven nunca en el plano.
      if (!on_layer(w, e, "*ADSK_CONSTRAINTS")) missing(w, o, e);
      return;
    }
    begin(w, "DIMENSION", e);
    block_name(w, 2, b);
    XY(10, s->def_pt);
    XY(12, s->clone_ins_pt); // dónde se inserta el bloque (cotas copiadas o continuadas)
    // Para comparar lo escrito a mano con lo que mide: tipo, texto, medida y factor del estilo.
    const int type = o->fixedtype;
    gi(w, 70, type == DWG_TYPE_DIMENSION_ALIGNED ? 1
              : type == DWG_TYPE_DIMENSION_ANG2LN ? 2
              : type == DWG_TYPE_DIMENSION_DIAMETER ? 3
              : type == DWG_TYPE_DIMENSION_RADIUS || type == DWG_TYPE_LARGE_RADIAL_DIMENSION ? 4
              : type == DWG_TYPE_DIMENSION_ANG3PT ? 5
              : type == DWG_TYPE_DIMENSION_ORDINATE ? 6 : 0);
    gtext(w, 1, (void *)s, o->name, "user_text", "\\P");
    // Un valor sin sentido aquí no estropea la cota: se queda sin comparar.
    gd(w, 42, isfinite(s->act_measurement) && fabs(s->act_measurement) < 1e12 ? s->act_measurement : 0);
    Dwg_Object *st = entry_of(w, s->dimstyle, DWG_TYPE_DIMSTYLE_CONTROL, DWG_TYPE_DIMSTYLE);
    if (st && st->tio.object) {
      const double lfac = st->tio.object->tio.DIMSTYLE->DIMLFAC;
      gd(w, 144, isfinite(lfac) && fabs(lfac) < 1e12 ? lfac : 1);
    }
    break;
  }
  case DWG_TYPE_HATCH: {
    const Dwg_Entity_HATCH *s = e->tio.HATCH;
    Dwg_Color mix = e->color;
    if (s->is_gradient_fill) {
      // Un degradado se pinta de un solo tono: la media de sus colores.
      unsigned long sum[3] = {0, 0, 0}, n = 0;
      for (BITCODE_BL i = 0; s->colors && i < s->num_colors; i++) {
        const unsigned rgb = s->colors[i].color.rgb;
        if (rgb >> 24 != 0xc2) continue;
        sum[0] += rgb >> 16 & 255, sum[1] += rgb >> 8 & 255, sum[2] += rgb & 255, n++;
      }
      if (n) {
        memset(&mix, 0, sizeof mix);
        mix.rgb = 0xc2000000u | (unsigned)(sum[0] / n) << 16 | (unsigned)(sum[1] / n) << 8 | (unsigned)(sum[2] / n);
      }
    }
    begin_c(w, "HATCH", e, &mix);
    hatch(w, s);
    break;
  }
  case DWG_TYPE_TEXT: {
    Dwg_Entity_TEXT *s = e->tio.TEXT;
    begin(w, "TEXT", e);
    TEXT_FIELDS(s, "TEXT", "text_value", 73);
    used_style(w, s->style);
    break;
  }
  case DWG_TYPE_ATTDEF: {
    Dwg_Entity_ATTDEF *s = e->tio.ATTDEF;
    begin(w, "ATTDEF", e);
    TEXT_FIELDS(s, "ATTDEF", "default_value", 74);
    gtext(w, 2, s, "ATTDEF", "tag", " ");
    gi(w, 70, s->flags);
    used_style(w, s->style);
    break;
  }
  case DWG_TYPE_MTEXT: {
    Dwg_Entity_MTEXT *s = e->tio.MTEXT;
    begin(w, "MTEXT", e);
    XY(10, s->ins_pt);
    gd(w, 40, s->text_height);
    gd(w, 41, s->rect_width);
    gi(w, 71, s->attachment);
    XY(11, s->x_axis_dir);
    gtext(w, 1, s, "MTEXT", "text", "\\P");
    used_style(w, s->style);
    break;
  }
  case DWG_TYPE_ACIDBLOCKREFERENCE: // las vistas de un plano de Inventor: mismos campos que INSERT
  case DWG_TYPE_INSERT:
  case DWG_TYPE_MINSERT: {
    const int multi = o->fixedtype == DWG_TYPE_MINSERT;
    // MINSERT repite los campos de INSERT, pero no en las mismas posiciones.
    const Dwg_Entity_INSERT *s = e->tio.INSERT;
    const Dwg_Entity_MINSERT *m = e->tio.MINSERT;
    Dwg_Object *b = block_of(w, multi ? m->block_header : s->block_header);
    if (!b) {
      missing(w, o, e);
      return;
    }
    const int attribs = multi ? m->has_attribs : s->has_attribs;
    begin(w, "INSERT", e);
    block_name(w, 2, b);
    if (o->fixedtype == DWG_TYPE_ACIDBLOCKREFERENCE) { // la ventana en la que se ve esta vista
      const Dwg_Object *v = deref(w, s->viewport);
      if (v && v->fixedtype == DWG_TYPE_VIEWPORT) fprintf(w->f, "331\n%lX\n", (unsigned long)v->handle.value);
    }
    if (multi) {
      XY(10, m->ins_pt);
      gd(w, 41, m->scale.x);
      gd(w, 42, m->scale.y);
      gdeg(w, 50, m->rotation);
      gi(w, 70, m->num_cols);
      gi(w, 71, m->num_rows);
      gd(w, 44, m->col_spacing);
      gd(w, 45, m->row_spacing);
      extrusion(w, m->extrusion);
    } else {
      // Antes de R13 solo se guarda lo que no es normal: la escala que falta es 1.
      const int old = w->dwg->header.from_version >= R_2_0b && w->dwg->header.from_version < R_13b1;
      XY(10, s->ins_pt);
      gd(w, 41, old && !(e->opts_r11 & OPTS_R11_INSERT_HAS_SCALE_X) ? 1 : s->scale.x);
      gd(w, 42, old && !(e->opts_r11 & OPTS_R11_INSERT_HAS_SCALE_Y) ? 1 : s->scale.y);
      gdeg(w, 50, s->rotation);
      if (s->num_cols > 1 || s->num_rows > 1) { // antes de R13 las matrices son un INSERT más
        gi(w, 70, s->num_cols);
        gi(w, 71, s->num_rows);
        gd(w, 44, s->col_spacing);
        gd(w, 45, s->row_spacing);
      }
      extrusion(w, s->extrusion);
    }
    if (attribs) {
      gi(w, 66, 1);
      EACH_SUB(o, a) {
        if (a->fixedtype != DWG_TYPE_ATTRIB || !a->tio.entity || a->tio.entity->invisible || erased(w, a)) continue;
        Dwg_Entity_ATTRIB *t = a->tio.entity->tio.ATTRIB;
        begin(w, "ATTRIB", a->tio.entity);
        TEXT_FIELDS(t, "ATTRIB", "text_value", 74);
        gtext(w, 2, t, "ATTRIB", "tag", " ");
        gi(w, 70, t->flags);
        used_style(w, t->style);
      }
      gs(w, 0, "SEQEND");
    }
    break;
  }
  case DWG_TYPE_TABLE: { // las tablas traen su dibujo hecho en un bloque propio
    const Dwg_Entity_TABLE *s = e->tio.TABLE;
    Dwg_Object *b = block_of(w, s->block_header);
    if (!b) {
      missing(w, o, e);
      return;
    }
    begin(w, "INSERT", e);
    block_name(w, 2, b);
    XY(10, s->ins_pt);
    gd(w, 41, s->scale.x);
    gd(w, 42, s->scale.y);
    gdeg(w, 50, s->rotation);
    extrusion(w, s->extrusion);
    break;
  }
  case DWG_TYPE_LEADER: {
    const Dwg_Entity_LEADER *s = e->tio.LEADER;
    begin(w, "LWPOLYLINE", e);
    gi(w, 90, s->num_points);
    gi(w, 70, 0);
    for (BITCODE_BL i = 0; s->points && i < s->num_points; i++) XY(10, s->points[i]);
    if (s->arrowhead_on && s->points && s->num_points > 1) { // tamaño: el del estilo de cota (R14: el suyo)
      Dwg_Object *st = deref(w, s->dimstyle);
      const Dwg_Object_DIMSTYLE *ds = st && st->fixedtype == DWG_TYPE_DIMSTYLE ? st->tio.object->tio.DIMSTYLE : NULL;
      const double size = s->dimasz > 0 ? s->dimasz : ds ? ds->DIMASZ : 0;
      arrow(w, e, s->points[0], s->points[1], size * (ds && ds->DIMSCALE > 0 ? ds->DIMSCALE : 1));
    }
    break;
  }
  case DWG_TYPE_MLINE:
    if (!mline(w, e, e->tio.MLINE)) {
      missing(w, o, e);
      return;
    }
    break;
  case DWG_TYPE_MULTILEADER:
    if (!multileader(w, e, e->tio.MULTILEADER)) {
      missing(w, o, e);
      return;
    }
    if (e->tio.MULTILEADER->ctx.has_content_txt) used_style(w, e->tio.MULTILEADER->ctx.content.txt.style);
    break;
  case DWG_TYPE_POINT: {
    // Los puntos de definición de las cotas no se imprimen y con PDMODE 1 no se ve ninguno.
    const int mode = w->dwg->header_vars.PDMODE;
    if (mode == 1 || on_layer(w, e, "Defpoints")) return;
    const double size = mode ? point_size(w) : 0;
    if (mode && !(size > 0 && size < 1e12)) {
      missing(w, o, e);
      return;
    }
    begin(w, "POINT", e);
    XY(10, *e->tio.POINT);
    if (mode) { // la figura (aspa, círculo…) la dibuja el lector
      gi(w, 70, mode);
      gd(w, 40, size);
      gdeg(w, 50, e->tio.POINT->x_ang);
    }
    break;
  }
  // Piezas de otros objetos y ventanas gráficas (presentaciones): no son faltas.
  case DWG_TYPE_ATTRIB:
  case DWG_TYPE_VERTEX_2D:
  case DWG_TYPE_VERTEX_3D:
  case DWG_TYPE_VERTEX_MESH:
  case DWG_TYPE_VERTEX_PFACE:
  case DWG_TYPE_VERTEX_PFACE_FACE:
  case DWG_TYPE_SEQEND:
  case DWG_TYPE_BLOCK:
  case DWG_TYPE_ENDBLK:
  case DWG_TYPE_ENDREP: // cierra la repetición, que ya se cuenta
    return;
  case DWG_TYPE_VIEWPORT:
    if (w->space) viewport(w, e);
    break;
  default: { // lo que no se sabe dibujar, quizá con sus gráficos guardados en el archivo
    int skipped = 0;
    // El marco de una imagen o un calco no es su contenido: eso sigue faltando.
    const int t = o->fixedtype;
    const int frame = t == DWG_TYPE_IMAGE || t == DWG_TYPE_WIPEOUT || t == DWG_TYPE_PDFUNDERLAY ||
                      t == DWG_TYPE_DGNUNDERLAY || t == DWG_TYPE_DWFUNDERLAY || t == DWG_TYPE_OLE2FRAME ||
                      t == DWG_TYPE_LIGHT;
    const int drawn = frame ? 0 : proxy(w, e, &skipped);
    if (drawn && !w->bad && !skipped) return;
    if (w->bad) { // gráficos sin sentido: fuera lo escrito
      fflush(w->f);
      fseek(w->f, mark, SEEK_SET);
      w->bad = 0;
    }
    missing(w, o, e);
    return;
  }
  }
  if (w->bad) { // se descarta entero: el intérprete rechazaría el plano
    fflush(w->f);
    fseek(w->f, mark, SEEK_SET);
    count(w, "DAMAGED");
  }
}

typedef struct {
  uint64_t key;
  BITCODE_BL at;
  Dwg_Object *o;
} Drawn;

static int by_key(const void *a, const void *b) {
  const Drawn *x = a, *y = b;
  if (x->key != y->key) return x->key < y->key ? -1 : 1;
  return x->at < y->at ? -1 : 1;
}

// Sin memoria para esto el plano se abre igual, en el orden del archivo.
static void draw_order(W *w) {
  for (BITCODE_BL i = 0; i < w->dwg->num_objects; i++) {
    const Dwg_Object *o = &w->dwg->object[i];
    if (o->fixedtype != DWG_TYPE_SORTENTSTABLE || !o->tio.object) continue;
    const Dwg_Object_SORTENTSTABLE *t = o->tio.object->tio.SORTENTSTABLE;
    const Dwg_Object *hdr = t ? deref(w, t->block_owner) : NULL;
    if (!hdr || !t->ents || !t->sort_ents) continue;
    if (!w->key) {
      w->key = calloc(w->dwg->num_objects, sizeof *w->key);
      w->sorted = calloc(w->dwg->num_objects, 1);
      if (!w->key || !w->sorted) {
        free(w->key);
        w->key = NULL;
        return;
      }
    }
    for (BITCODE_BL k = 0; k < t->num_ents; k++) {
      const Dwg_Object *e = deref(w, t->ents[k]);
      if (!e || !t->sort_ents[k]) continue;
      w->key[e->index] = t->sort_ents[k]->absolute_ref;
      w->sorted[hdr->index] = 1;
    }
  }
}

static void owned(W *w, Dwg_Object *hdr) {
  const Dwg_Version_Type v = w->dwg->header.version;
  Dwg_Object *o = get_first_owned_entity(hdr);
  if (!o) return;
  // De R13 a 2000 get_next_owned_entity se salta los ATTDEF: se sigue la cadena a mano.
  const Dwg_Object_BLOCK_HEADER *b = hdr->tio.object->tio.BLOCK_HEADER;
  const Dwg_Object *last = v >= R_13b1 && v <= R_2000 && b->last_entity ? b->last_entity->obj : NULL;
  // Si el bloque tiene orden propio, primero se juntan y luego se escriben de menor a mayor clave
  // (la de las entidades no movidas es su identificador).
  Drawn *list = w->key && w->sorted[hdr->index]
                    ? malloc(((size_t)w->dwg->num_objects + 1) * sizeof *list)
                    : NULL;
  BITCODE_BL count_ = 0;
  for (BITCODE_BL n = 0; o && n <= w->dwg->num_objects; n++) {
    if (list)
      list[count_++] = (Drawn){w->key[o->index] ? w->key[o->index] : o->handle.value, n, o};
    else
      entity(w, o);
    if (!last) {
      o = get_next_owned_entity(hdr, o);
      continue;
    }
    if (o == last) break;
    o = dwg_next_entity(o);
    // Una cadena rota puede saltar a objetos de otro bloque.
    if (o && o->tio.entity && o->fixedtype != DWG_TYPE_ATTRIB && !is_attrib_vertex(o->fixedtype) &&
        o->tio.entity->ownerhandle && o->tio.entity->ownerhandle->absolute_ref &&
        o->tio.entity->ownerhandle->absolute_ref != hdr->handle.value)
      break;
  }
  if (!list) return;
  qsort(list, count_, sizeof *list, by_key);
  for (BITCODE_BL i = 0; i < count_; i++) entity(w, list[i].o);
  free(list);
}

static void layers(W *w) {
  gs(w, 0, "SECTION");
  gs(w, 2, "TABLES");
  gs(w, 0, "TABLE");
  gs(w, 2, "LTYPE");
  for (BITCODE_BL i = 0; i < w->dwg->num_objects; i++) {
    Dwg_Object *o = &w->dwg->object[i];
    if (o->fixedtype != DWG_TYPE_LTYPE || !o->tio.object) continue;
    Dwg_Object_LTYPE *t = o->tio.object->tio.LTYPE;
    const int old = w->dwg->header.from_version < R_13b1; // trazos en un vector fijo de 12
    if (!t->numdashes || (!old && !t->dashes)) continue;
    gs(w, 0, "LTYPE");
    gtext(w, 2, t, "LTYPE", "name", " ");
    for (int j = 0; j < t->numdashes && (!old || j < 12); j++) {
      gd(w, 49, old ? t->dashes_r11[j] : t->dashes[j].length);
      if (!old && (t->dashes[j].shape_flag & 6)) gi(w, 74, t->dashes[j].shape_flag); // texto o símbolo
    }
  }
  gs(w, 0, "ENDTAB");
  gs(w, 0, "TABLE");
  gs(w, 2, "STYLE");
  for (BITCODE_BL i = 0; i < w->dwg->num_objects; i++) {
    Dwg_Object *o = &w->dwg->object[i];
    if (o->fixedtype != DWG_TYPE_STYLE || !o->tio.object) continue;
    Dwg_Object_STYLE *s = o->tio.object->tio.STYLE;
    if (s->is_shape) continue;
    gs(w, 0, "STYLE");
    gtext(w, 2, s, "STYLE", "name", " ");
    gtext(w, 3, s, "STYLE", "font_file", " ");
    if (s->width_factor > 0) gd(w, 41, s->width_factor);
  }
  gs(w, 0, "ENDTAB");
  gs(w, 0, "TABLE");
  gs(w, 2, "LAYER");
  for (BITCODE_BL i = 0; i < w->dwg->num_objects; i++) {
    Dwg_Object *o = &w->dwg->object[i];
    if (o->fixedtype != DWG_TYPE_LAYER || !o->tio.object) continue;
    Dwg_Object_LAYER *l = o->tio.object->tio.LAYER;
    unsigned m = (unsigned)l->color.rgb >> 24;
    if (m < 0xc0) m = l->color.method;
    int c = abs((short)l->color.index);
    if (m == 0xc3 && (c < 1 || c > 255)) c = l->color.rgb & 0xff;
    if (c < 1 || c > 255) c = 7;
    gs(w, 0, "LAYER");
    gtext(w, 2, l, "LAYER", "name", " ");
    gi(w, 62, l->off || (short)l->color.index < 0 ? -c : c);
    if (m == 0xc2) gi(w, 420, l->color.rgb & 0xFFFFFF);
    gi(w, 70, (l->frozen ? 1 : 0) | (l->locked ? 4 : 0));
    ltype_ref(w, l->ltype);
    lineweight(w, l->linewt, -1);
  }
  gs(w, 0, "ENDTAB");
  gs(w, 0, "ENDSEC");
}

// Archivos que el plano pide y fuentes.
static void report_objects(W *w) {
  for (BITCODE_BL i = 0; i < w->dwg->num_objects; i++) {
    Dwg_Object *o = &w->dwg->object[i];
    if (o->supertype != DWG_SUPERTYPE_OBJECT || !o->tio.object) continue;
    if (o->fixedtype == DWG_TYPE_BLOCK_HEADER) {
      Dwg_Object_BLOCK_HEADER *b = o->tio.object->tio.BLOCK_HEADER;
      if (!b->blkisxref && !b->xrefoverlaid) continue;
      fputs("xref\t", w->info);
      info_text(w, b, "BLOCK_HEADER", "name");
      fputc('\t', w->info);
      info_text(w, b, "BLOCK_HEADER", "xref_pname");
      fputc('\n', w->info);
    } else if (o->fixedtype == DWG_TYPE_IMAGEDEF) {
      fputs("image\t", w->info);
      info_text(w, o->tio.object->tio.IMAGEDEF, "IMAGEDEF", "file_path");
      fputc('\n', w->info);
    } else if (o->fixedtype == DWG_TYPE_PDFDEFINITION || o->fixedtype == DWG_TYPE_DGNDEFINITION ||
               o->fixedtype == DWG_TYPE_DWFDEFINITION) {
      fputs("underlay\t", w->info);
      info_text(w, o->tio.object->tio.PDFDEFINITION, "PDFDEFINITION", "filename");
      fputc('\n', w->info);
    } else if (o->fixedtype == DWG_TYPE_STYLE) {
      if (!w->seen[o->index] || o->tio.object->tio.STYLE->is_shape) continue;
      fputs("font\t", w->info);
      info_text(w, o->tio.object->tio.STYLE, "STYLE", "font_file");
      fputc('\n', w->info);
    }
  }
}

// Una presentación de papel: su bloque y, si el DWG la declara, su pestaña.
typedef struct {
  Dwg_Object *hdr;
  Dwg_Object_LAYOUT *layout;
  long order;
} Sheet;

// Lo que el plano dice de sí mismo: sus propiedades (desde AutoCAD 2004) y cuándo se guardó,
// en días julianos.
static void about(W *w) {
  const Dwg_Data *d = w->dwg;
  if (d->header_vars.TDUPDATE.days)
    fprintf(w->info, "meta\tupdated\t%u\n", (unsigned)d->header_vars.TDUPDATE.days);
  if (d->header.from_version < R_2004) return;
  const Dwg_SummaryInfo *s = &d->summaryinfo;
  const struct { const char *key; void *text; } props[] = {
      {"title", s->TITLE},       {"subject", s->SUBJECT},   {"author", s->AUTHOR},
      {"keywords", s->KEYWORDS}, {"comments", s->COMMENTS}, {"savedby", s->LASTSAVEDBY}};
  for (size_t i = 0; i < sizeof props / sizeof *props; i++) {
    void *t = props[i].text;
    if (!t) continue;
    char *u = d->header.from_version >= R_2007 ? bit_convert_TU((BITCODE_TU)t)
                                               : bit_TV_to_utf8(t, d->header.codepage);
    if (u && *u) {
      fprintf(w->info, "meta\t%s\t", props[i].key);
      put_line(w->info, u, " ");
      fputc('\n', w->info);
    }
    if (u != t) free(u);
  }
}

static int by_tab(const void *a, const void *b) {
  const Sheet *x = a, *y = b;
  if (x->order != y->order) return x->order < y->order ? -1 : 1;
  return x->hdr->index < y->hdr->index ? -1 : x->hdr->index > y->hdr->index;
}

// Las presentaciones, en el orden de sus pestañas. [out] cabe un elemento por objeto.
static BITCODE_BL sheets(W *w, const Dwg_Object *model, Sheet *out) {
  BITCODE_BL n = 0;
  char *taken = calloc(w->dwg->num_objects, 1);
  if (!taken) return 0;
  for (BITCODE_BL i = 0; i < w->dwg->num_objects; i++) {
    Dwg_Object *o = &w->dwg->object[i];
    if (o->fixedtype != DWG_TYPE_LAYOUT || !o->tio.object) continue;
    Dwg_Object_LAYOUT *l = o->tio.object->tio.LAYOUT;
    Dwg_Object *b = deref(w, l->block_header);
    if (!b || b == model || b->fixedtype != DWG_TYPE_BLOCK_HEADER || !b->tio.object ||
        b->index >= w->dwg->num_objects || taken[b->index])
      continue;
    taken[b->index] = 1;
    out[n++] = (Sheet){b, l, l->tab_order};
  }
  // Antes de 2000 no hay objetos LAYOUT: solo el espacio papel.
  Dwg_Object *paper = dwg_paper_space_object(w->dwg);
  if (paper && paper != model && paper->tio.object && paper->index < w->dwg->num_objects && !taken[paper->index])
    out[n++] = (Sheet){paper, NULL, 0};
  free(taken);
  qsort(out, n, sizeof *out, by_tab);
  return n;
}

static void sheet_name(W *w, const Sheet *s, char *out, size_t cap) {
  snprintf(out, cap, "Layout1");
  if (!s->layout) return;
  int isnew;
  char *u = field_utf8(w, s->layout, "LAYOUT", "layout_name", &isnew);
  if (u && *u) snprintf(out, cap, "%s", u);
  for (char *p = out; *p; p++)
    if (*p == '\n' || *p == '\r') *p = ' ';
  if (isnew) free(u);
}

// [release]: devolver la memoria al terminar; el proceso hijo acaba justo después y no hace falta.
static int convert(const char *in, const char *out, int release) {
  static Dwg_Data dwg;
  memset(&dwg, 0, sizeof dwg);
  int err = dwg_read_file(in, &dwg);
  int code = R_OK_;
  if (dwg.header.security_type & 1) code = R_PASSWORD;
  else if (err & DWG_ERR_OUTOFMEM) code = R_IO;
  else if (err >= DWG_ERR_CRITICAL) code = (err & DWG_ERR_INVALIDDWG) ? R_FORMAT : R_DAMAGED;
  Dwg_Object *model = code ? NULL : dwg_model_space_object(&dwg);
  if (!code && !model) code = R_DAMAGED;
  if (code) {
    if (err < DWG_ERR_CRITICAL) dwg_free(&dwg);
    return code;
  }

  size_t len = strlen(out) + 8;
  char *part = malloc(len), *info = malloc(len);
  static W w;
  memset(&w, 0, sizeof w);
  w.dwg = &dwg;
  if (part && info) {
    snprintf(part, len, "%s.part", out);
    snprintf(info, len, "%s.info", out);
    w.f = fopen(part, "wb");
    if (w.f) setvbuf(w.f, NULL, _IOFBF, 1 << 20);
    w.info = fopen(info, "wb");
  }
  w.used = calloc(dwg.num_objects, sizeof *w.used);
  w.seen = calloc(dwg.num_objects, 1);
  Sheet *pages = calloc((size_t)dwg.num_objects + 1, sizeof *pages);
  if (!w.f || !w.info || !w.used || !w.seen || !pages) {
    code = R_IO;
  } else {
    gs(&w, 0, "SECTION");
    gs(&w, 2, "HEADER");
    gs(&w, 9, "$ACADVER");
    gs(&w, 1, "AC1021"); // UTF-8
    gs(&w, 9, "$INSUNITS");
    // Antes de 2000 el DWG no guarda la unidad.
    gi(&w, 70, dwg.header.from_version < R_2000 ? 0 : dwg.header_vars.INSUNITS);
    gs(&w, 9, "$LTSCALE");
    const double lts = dwg.header_vars.LTSCALE;
    gd(&w, 40, lts > 0 && lts < 1e9 ? lts : 1);
    gs(&w, 9, "$LWDISPLAY"); // el autor los tenía a la vista
    gi(&w, 290, dwg.header.from_version >= R_2000 && dwg.header_vars.LWDISPLAY);
    gs(&w, 0, "ENDSEC");
    layers(&w);
    draw_order(&w);

    gs(&w, 0, "SECTION");
    gs(&w, 2, "ENTITIES");
    owned(&w, model);
    const BITCODE_BL num_pages = sheets(&w, model, pages);
    for (BITCODE_BL i = 0; i < num_pages; i++) {
      static char name[256];
      sheet_name(&w, &pages[i], name, sizeof name);
      gs(&w, 0, "DVXSHEET"); // lo que sigue es de esta presentación
      gs(&w, 2, name);
      // Unidad del papel: 0 pulgadas, 1 milímetros, 2 píxeles.
      if (pages[i].layout) {
        gi(&w, 70, pages[i].layout->plotsettings.plot_paper_unit);
        // 1: los trazos discontinuos se miden en el papel, no en el modelo.
        gi(&w, 71, pages[i].layout->layout_flags & 1);
      }
      w.space = name;
      owned(&w, pages[i].hdr);
      w.space = NULL;
    }
    gs(&w, 0, "ENDSEC");
    gs(&w, 0, "SECTION");
    gs(&w, 2, "BLOCKS");
    for (BITCODE_BL i = 0; i < w.num_used; i++) { // la lista crece con los bloques anidados
      Dwg_Object *o = w.used[i];
      if (o->fixedtype != DWG_TYPE_BLOCK_HEADER || o == model || !o->tio.object) continue;
      BITCODE_BL p = 0;
      while (p < num_pages && pages[p].hdr != o) p++;
      if (p < num_pages) continue; // su contenido ya está en ENTITIES
      Dwg_Object_BLOCK_HEADER *b = o->tio.object->tio.BLOCK_HEADER;
      gs(&w, 0, "BLOCK");
      block_name(&w, 2, o);
      w.bad = 0;
      // Antes de R13 el punto base está en la entidad BLOCK y no en la cabecera.
      const Dwg_Object *first = dwg.header.version < R_13b1 ? get_first_owned_block(o) : NULL;
      if (first && first->fixedtype == DWG_TYPE_BLOCK && first->tio.entity) {
        gd(&w, 10, first->tio.entity->tio.BLOCK->base_pt.x);
        gd(&w, 20, first->tio.entity->tio.BLOCK->base_pt.y);
      } else {
        gd(&w, 10, b->base_pt.x);
        gd(&w, 20, b->base_pt.y);
      }
      if (!b->blkisxref && !b->xrefoverlaid) owned(&w, o);
      gs(&w, 0, "ENDBLK");
    }
    gs(&w, 0, "ENDSEC");
    gs(&w, 0, "EOF");

    report_objects(&w);
    about(&w);
    for (int i = 0; i < w.num_kinds; i++)
      fprintf(w.info, "missing\t%s\t%u\n", w.kinds[i].name, w.kinds[i].n);
    if (err) fprintf(w.info, "errors\t%d\n", err);

    // Lo descartado al final puede haber dejado restos más allá de la posición actual.
    int ok = fflush(w.f) == 0 && !ferror(w.f) && !ferror(w.info);
    long end = ftell(w.f);
    ok = ok && end > 0 && ftruncate(fileno(w.f), end) == 0;
    if (!ok) code = R_IO;
  }
  if (w.f && fclose(w.f) != 0) code = R_IO;
  if (w.info && fclose(w.info) != 0) code = R_IO;
  if (!code && rename(part, out) != 0) code = R_IO;
  if (code && part) remove(part);
  free(w.used);
  free(w.seen);
  free(w.key);
  free(w.sorted);
  free(pages);
  free(part);
  free(info);
  if (release) dwg_free(&dwg);
  return code;
}

// Convierte [in] en el DXF [out] (más [out].info). Devuelve 0 o el motivo (R_*).
EXPORT_API int dovexa_dwg_to_dxf(const char *in, const char *out, int timeout_s) {
  remove(out);
#if defined(__APPLE__) && TARGET_OS_IPHONE
  (void)timeout_s;
  return convert(in, out, 1);
#else
  pid_t pid = fork();
  if (pid < 0) return R_IO;
  if (pid == 0) {
    // Sin los manejadores del proceso padre: si el lector cae, que caiga solo este hijo.
    const int sigs[] = {SIGSEGV, SIGBUS, SIGABRT, SIGFPE, SIGILL, SIGTRAP, SIGALRM, SIGPIPE};
    for (size_t i = 0; i < sizeof sigs / sizeof *sigs; i++) signal(sigs[i], SIG_DFL);
    signal(SIGPROF, SIG_IGN);
    sigset_t none;
    sigemptyset(&none);
    sigprocmask(SIG_SETMASK, &none, NULL);
    alarm(timeout_s + 5); // por si el padre desaparece
    _exit(convert(in, out, 0));
  }
  const struct timespec tick = {0, 10 * 1000 * 1000};
  struct timespec t0, t;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  for (;;) {
    int status = 0;
    pid_t r = waitpid(pid, &status, WNOHANG);
    if (r == pid) return WIFEXITED(status) && WEXITSTATUS(status) <= R_IO ? WEXITSTATUS(status) : R_CRASH;
    // Si otro ya recogió al hijo, el DXF terminado es la prueba de que fue bien.
    if (r < 0 && errno != EINTR) return access(out, R_OK) == 0 ? R_OK_ : R_CRASH;
    clock_gettime(CLOCK_MONOTONIC, &t);
    if (t.tv_sec - t0.tv_sec >= timeout_s) {
      kill(pid, SIGKILL);
      waitpid(pid, &status, 0);
      return R_TIMEOUT;
    }
    nanosleep(&tick, NULL);
  }
#endif
}
