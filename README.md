# Dovexa

Visor CAD/CAM para Android (el código de iOS y macOS se mantiene para uso propio). Gratuito, sin anuncios, sin cuenta, offline.
Abre STEP, IGES, DXF, DWG, STL, 3MF, OBJ, glTF, PLY, G-code (FDM y CNC), SVG, HPGL, VRML/X3D y nubes de puntos; ensamblajes con árbol de piezas, medición, secciones y varios modos de vista.

- Licencia: GPL-3.0 (`LICENSE`, avisos de terceros en `NOTICE.md`). Autor: Plegasense.
- Google Play: paquete `app.datum.datum` (no se puede cambiar).
- Interfaz en 21 idiomas.

## Carpetas
| Carpeta | Contenido |
|---|---|
| `app/` | App Flutter: `lib/` (código), `lib/l10n/` (idiomas), `assets/licenses/` (licencias que muestra la app), `test/` (pruebas), `tool/` (bancos de prueba y sondas por formato), `hook/` (compila Draco, LASzip y LibreDWG). |
| `core/` | Núcleo C++ que envuelve Open CASCADE (lectura de STEP/IGES/BREP). |
| `third_party/` | Draco, LASzip y LibreDWG (código incluido). Open CASCADE compilado queda en `third_party/_install/` (fuera de git). |
| `tools/` | Scripts: entorno (`env.sh`), compilar el AAB, compilar Open CASCADE, capturas, comprobación de idiomas. |
| `store/` | Ficha de Google Play: textos, capturas, gráficos y política de privacidad. Ver `store/ficha_play.md`. |
| `branding/` | Logo, icono y tipografías. `build_logo.py` regenera todo. |
| `testdata/` | Archivos de prueba pequeños y con licencia. Ver `testdata/README.md`. |

## Tareas habituales
```bash
source tools/env.sh                      # entorno (Flutter del proyecto, Java, Android SDK)
python3 tools/l10n_check.py              # idiomas: debe decir «0 problemas»
cd app && flutter test                   # pruebas
./tools/build_release_android.command    # AAB firmado en releases/android/
```

## Código fuente de terceros
- **Open CASCADE Technology 8.0.1** (LGPL-2.1 con la excepción de OCCT), sin modificar. Código fuente: https://github.com/Open-Cascade-SAS/OCCT/tree/V8_0_1. Se compila con `tools/build_occt_android.sh` (y `_ios`, `_macos`); el mismo código va adjunto a cada publicación de este repositorio (`OCCT-V8_0_1.tar.gz`): para compilar, descomprimirlo en `third_party/occt`. Dovexa lo enlaza de forma estática y el código completo de Dovexa está en este repositorio, por lo que se puede volver a enlazar con otra versión de la librería.
- **Draco** y **LASzip** (Apache-2.0): código incluido en `third_party/`.
- **GNU LibreDWG 0.14.9365** (GPL-3.0-or-later): las fuentes que se compilan están en `third_party/libredwg`, con una modificación del 28-11-2026 en `include/dwg.h` y `src/insert.spec` (en qué ventana gráfica se ve cada vista de Inventor); el adaptador de Dovexa es `core/src/dovexa_dwg.c`.
- Cada versión publicada en Google Play corresponde a una etiqueta de este repositorio (p. ej. `v1.0.10`).
- Los paquetes de Dart y sus versiones exactas están en `app/pubspec.lock` (se descargan de https://pub.dev).

## Versiones con las que se compila
| Herramienta | Versión |
|---|---|
| Flutter, sin modificar | 3.47.8 (`737ba8f885`; motor `cf636b1dfb`; Dart 3.13.7), https://github.com/flutter/flutter/tree/3.47.8 |
| Android NDK / compileSdk / targetSdk | 28.2.13676358 / 36 / 36 |
| Android Gradle Plugin / Kotlin / Gradle | 9.1.0 / 2.4.0 / 9.3.1 |
| JDK | OpenJDK 21.0.9 |
| CMake / Ninja (Open CASCADE) | 4.4.4 / 1.13.2 |

## Marcas
DWG es el formato de archivo nativo del software AutoCAD, de Autodesk, y una marca de Autodesk, Inc. Dovexa es un programa independiente: no está afiliado a Autodesk, Bambu Lab, Prusa ni a ningún otro titular de las marcas citadas, ni cuenta con su patrocinio. Ver `NOTICE.md`.
