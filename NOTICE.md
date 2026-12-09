# Dovexa — licencia y avisos de terceros

Dovexa se publica bajo la **GNU General Public License v3.0** (ver `LICENSE`).

## Componentes de terceros incluidos o enlazados
| Componente | Uso | Licencia |
|---|---|---|
| Open CASCADE Technology 8.0.1 | Lectura de STEP, IGES y BREP (enlazado estático, sin modificar; fuente: https://github.com/Open-Cascade-SAS/OCCT/tree/V8_0_1) | LGPL-2.1 con excepción de OCCT |
| GNU LibreDWG 0.14.9365 | Lectura de DWG (código fuente en `third_party/libredwg`, solo las partes de lectura; modificado el 28-11-2026 en `include/dwg.h` y `src/insert.spec` para leer en qué ventana gráfica se ve cada vista de Inventor) | GPL-3.0-or-later |
| Draco (Google) | Descompresión de mallas glTF | Apache-2.0 (`third_party/draco`) |
| LASzip (Rapidlasso) | Lectura de LAZ | Apache-2.0 (`third_party/laszip`) |
| Dovexa Simplex, derivada de Roman Simplex de LibreCAD (Dr. A. V. Hershey; Rallaz) | Textos de planos escritos con `romans` o `txt` (`tools/fonts`, convertida a TrueType y completada el 29-11-2026) | Dominio público + GPL-2.0-or-later |
| Dovexa Osifont, modificada de osifont (Zefram Cochrane; fuentes FontForge del original en `tools/fonts/src/osifont.sfd`, copiadas de https://github.com/hikikomori82/osifont, commit `2e9aa86`) | Textos de planos escritos con `isocp` o `cs_gost2304` (`tools/fonts`; modificada el 29-11-2026: nombre, medidas verticales y cuatro letras cirílicas) | LGPL-3.0 con excepción de fuente; se distribuye bajo GPL-3.0 |
| Roboto (Google) | Tipografía del nombre en el logotipo (`branding/fonts`) | Apache-2.0 |
| Noto Sans (Thai, Devanagari, CJK) | Generación de gráficos de tienda y avisos (`branding/fonts/noto`) | SIL OFL 1.1 (`branding/fonts/noto/OFL.txt`) |
| Codificador aritmético de LASzip (Amir Said, William A. Pearlman, 2019) | Parte de LASzip, con su propio aviso BSD de 3 cláusulas en `third_party/laszip/src/arithmeticdecoder.cpp` | BSD-3-Clause |
| AndroidX (Android Open Source Project), `listenablefuture` (Google Guava), JSpecify y ReLinker (KeepSafe) | Parte Android de la app (sin modificar) | Apache-2.0 |
| Biblioteca estándar de Kotlin, kotlinx.coroutines, kotlinx.serialization y anotaciones de JetBrains | Parte Android de la app (sin modificar) | Apache-2.0 |
| Biblioteca de reseñas de Google Play (`com.google.android.play:review`) y Google Play Services base, con el paquete `in_app_review` (Britannio Jarrett, MIT) | Panel de valoración de Google Play, que solo se muestra al instalar desde Play; no añade permisos ni envía nada desde la app | Condiciones del SDK de Google Play y MIT |
| Paquetes de Dart y Flutter | Interfaz, XML, archivos | Ver la página de licencias dentro de la app |

Reconocimientos que exige la licencia de las letras Hershey: *The Hershey Fonts were originally created by Dr. A. V. Hershey while working at the U. S. National Bureau of Standards. The format of the Font data in this distribution was originally created by James Hurt, Cognition, Inc., 900 Technology Park Drive, Billerica, MA 01821 (mit-eddie!ci-dandelion!hurt).*

Open CASCADE se puede recibir también bajo la GPL-3.0 (sección 3 de la LGPL-2.1), que es la licencia del conjunto de Dovexa.

## Marcas
DWG es el formato de archivo nativo del software AutoCAD, de Autodesk, y es una marca de Autodesk, Inc. Autodesk, AutoCAD y DWG son marcas registradas o marcas de Autodesk, Inc. o de sus filiales en Estados Unidos y otros países. Bambu Lab, Prusa y los demás nombres de productos y empresas citados pertenecen a sus titulares. Dovexa los menciona solo para indicar con qué archivos y equipos es compatible: no está afiliada a ellos ni cuenta con su patrocinio o aprobación.

Los archivos de prueba descargados (`testdata/_externos/`) no forman parte del programa: pertenecen a sus autores y mantienen sus licencias (LGPL de J. Burkardt, MIT de three.js, BSD de PDAL, etc.) y no se redistribuyen.

Modelos de muestra citados en las capturas de la ficha de Play (no incluidos en el programa): nube de puntos Autzen (Hobu/PDAL, CC BY 4.0, https://creativecommons.org/licenses/by/4.0/, https://github.com/PDAL/data) y 3DBenchy (CreativeTools, CC0).

Ejemplos incluidos en el programa (`app/assets/samples/`): archivos propios, generados por `tools/make_samples.py` y `core/tools/make_samples_step.cpp`, sin contenido de terceros; GPL-3.0, como el resto de Dovexa.
