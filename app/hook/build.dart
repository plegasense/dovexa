import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_gpu_shaders/build.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

import 'draco_sources.dart';
import 'laszip_sources.dart';

/// Hook de compilación de Dovexa:
///  1. compila los shaders de Flutter GPU;
///  2. compila el lector de DWG (LibreDWG, en C) como biblioteca aparte;
///  3. compila el núcleo C++ (core/) enlazado con Open CASCADE para la plataforma de destino.
void main(List<String> args) async {
  await build(args, (input, output) async {
    await buildShaderBundleJson(
      buildInput: input,
      buildOutput: output,
      manifestFileName: 'dovexa.shaderbundle.json',
    );

    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final root = input.packageRoot.resolve('../').toFilePath();
    await _buildDwg(input, output);
    final stub =
        code.targetOS == OS.iOS &&
        code.iOS.targetSdk == IOSSdk.iPhoneSimulator &&
        code.targetArchitecture == Architecture.x64;
    if (stub) {
      // El simulador de iOS en Intel no lleva Open CASCADE: API vacía para que enlace.
      await CBuilder.library(
        name: 'dovexa_core',
        assetName: 'src/dovexa_ffi.dart',
        sources: ['../core/src/dovexa_stub.cpp'],
        includes: ['../core/include'],
        language: Language.cpp,
        std: 'c++17',
      ).run(input: input, output: output, logger: Logger('dovexa_core'));
      return;
    }
    final occt = _occtInstall(root, code);
    if (!Directory(occt).existsSync()) {
      throw Exception(
        'Falta Open CASCADE para ${code.targetOS}/${code.targetArchitecture}: $occt\n'
        'Compílalo con los scripts de tools/build_occt_*.sh',
      );
    }
    final libNames =
        Directory('$occt/lib')
            .listSync()
            .whereType<File>()
            .map((f) => f.uri.pathSegments.last)
            .where((n) => n.startsWith('libTK') && n.endsWith('.a'))
            .map((n) => n.substring(3, n.length - 2))
            .toList()
          ..sort();

    final builder = CBuilder.library(
      name: 'dovexa_core',
      assetName: 'src/dovexa_ffi.dart',
      sources: [
        '../core/src/dovexa_cad.cpp',
        '../core/src/dovexa_draco.cpp',
        '../core/src/dovexa_laz.cpp',
        for (final f in laszipSources) '../third_party/laszip/src/$f',
        for (final f in dracoSources) '../third_party/draco/src/$f',
      ],
      includes: [
        '../core/include',
        '../core/include/draco_gen',
        '../third_party/draco/src',
        '../third_party/laszip/src',
        '../third_party/laszip/dll',
        '../third_party/laszip/include/laszip',
        '$occt/include/opencascade',
      ],
      language: Language.cpp,
      std: 'c++17',
      defines: {'UNORDERED': null, 'HAVE_UNORDERED_MAP': '1', 'LASZIPDLL_EXPORTS': null},
      flags: ['-Wno-deprecated-declarations', '-Wno-#pragma-messages', '-w', ..._rutasNeutras(input)],
      libraries: [...libNames, if (code.targetOS == OS.android) ...['m', 'log']],
      libraryDirectories: ['$occt/lib'],
      cppLinkStdLib: code.targetOS == OS.android ? 'c++_static' : null,
      dartBuildFiles: ['hook/build.dart'],
    );
    await builder.run(
      input: input,
      output: output,
      logger: Logger('dovexa_core')
        ..onRecord.listen((r) => stderr.writeln(r.message)),
    );
    output.dependencies.addAll([
      input.packageRoot.resolve('../core/src/dovexa_cad.cpp'),
      input.packageRoot.resolve('../core/src/dovexa_draco.cpp'),
      input.packageRoot.resolve('../core/src/dovexa_laz.cpp'),
      input.packageRoot.resolve('../core/include/dovexa.h'),
    ]);
  });
}

const _libredwgSources = [
  'acds', 'bits', 'classes', 'codepages', 'common', 'decode', 'decode2', 'decode_r11', 'decode_r2007', //
  'downconvert', 'dwg', 'dwg_api', 'dynapi', 'free', 'geom', 'hash', 'logging', 'mman', 'objects', 'print', //
  'reedsolomon', 'version',
];

Future<void> _buildDwg(BuildInput input, BuildOutputBuilder output) async {
  final android = input.config.code.targetOS == OS.android;
  final sources = [
    '../core/src/dovexa_dwg.c',
    for (final f in _libredwgSources) '../third_party/libredwg/src/$f.c',
  ];
  final exports = input.packageRoot.resolve('../core/src/dovexa_dwg.map');
  await CBuilder.library(
    name: 'dovexa_dwg',
    assetName: 'io/dwg_loader.dart',
    sources: sources,
    includes: ['../third_party/libredwg/include', '../third_party/libredwg/src'],
    language: Language.c,
    defines: {'HAVE_CONFIG_H': null},
    // Solo se exporta dovexa_dwg_to_dxf; lo que no se usa de LibreDWG no se enlaza.
    flags: [
      '-w', '-ffunction-sections', '-fdata-sections', ..._rutasNeutras(input),
      if (android) ...['-Wl,--gc-sections', '-Wl,--version-script=${exports.toFilePath()}'],
      if (!android) ...['-Wl,-dead_strip', '-Wl,-exported_symbol,_dovexa_dwg_to_dxf'],
    ],
    optimizationLevel: OptimizationLevel.oS,
    libraries: [if (android) 'm'],
    dartBuildFiles: ['hook/build.dart'],
  ).run(input: input, output: output, logger: Logger('dovexa_dwg'));
  output.dependencies.addAll([exports, for (final s in sources) input.packageRoot.resolve(s)]);
}

/// Para que dentro de los binarios no queden rutas del equipo que compila.
List<String> _rutasNeutras(BuildInput input) {
  final root = input.packageRoot.resolve('../').toFilePath();
  final cc = input.config.code.cCompiler?.compiler.toFilePath() ?? '';
  final ndk = cc.indexOf('/toolchains/');
  return [
    '-ffile-prefix-map=$root=/dovexa/',
    if (ndk > 0) '-ffile-prefix-map=${cc.substring(0, ndk)}=/ndk',
  ];
}

String _occtInstall(String root, CodeConfig code) {
  final base = '${root}third_party/_install';
  switch (code.targetOS) {
    case OS.macOS:
      return '$base/occt-macos';
    case OS.iOS:
      final sdk = code.iOS.targetSdk == IOSSdk.iPhoneSimulator
          ? 'simulator'
          : 'device';
      return '$base/occt-ios-$sdk';
    case OS.android:
      final abi = switch (code.targetArchitecture) {
        Architecture.arm64 => 'arm64-v8a',
        Architecture.x64 => 'x86_64',
        Architecture.arm => 'armeabi-v7a',
        _ => code.targetArchitecture.toString(),
      };
      return '$base/occt-android-$abi';
    default:
      throw UnsupportedError('Plataforma no soportada: ${code.targetOS}');
  }
}
