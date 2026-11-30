# Archivos de prueba

- `step/`: `linkrods.step` y `screw.step` son ejemplos de Open CASCADE (LGPL-2.1 con excepción); los demás se generaron para Dovexa (ver `step/README.md`).
- `formatos/tornillo.stpz` es `step/screw.step` comprimido, con la misma licencia.

Capturas automáticas en el simulador de iPhone: `tools/shot_ios.sh <archivo> <salida.png>`.

## Modelos de muestra de las capturas (no están en el repositorio)

| Archivo | Origen | Licencia |
|---|---|---|
| `3dbenchy_3DBenchy.stl` y los G-code `*_3dbenchy.gcode` (laminados con PrusaSlicer/OrcaSlicer a partir de ese modelo) | 3DBenchy, CreativeTools (3dbenchy.com) | CC0 |
| `autzen-classified.laz` (nube de puntos) | Hobu/PDAL, [PDAL/data](https://github.com/PDAL/data) (CC BY 4.0 declarado por Hobu en la lista PDAL, ago. 2021) | CC BY 4.0 |

Los créditos de estos dos figuran en la ficha de Play. Los modelos propios (`reductor.step`, `testdata/gcode/fresado_ejemplo.nc`) se usan en las capturas de STEP y CNC.
