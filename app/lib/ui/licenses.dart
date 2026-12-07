import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../l10n/l10n.dart';


/// Debe coincidir con `version:` de pubspec.yaml (lo comprueba el script de
/// compilación para Play).
const String kAppVersion = '1.0.21 (24)';

/// Dirección pública del código fuente de Dovexa (obligatoria por la GPL-3.0).
const String kSourceUrl = 'https://github.com/plegasense/dovexa';
const String kPrivacyUrl = '$kSourceUrl/blob/main/store/politica_privacidad.md';

/// Registra las licencias de los componentes nativos, que Flutter no detecta
/// por sí solo. Los paquetes de Dart y Flutter se añaden automáticamente.
void registerNativeLicenses() {
  LicenseRegistry.addLicense(() async* {
    Future<String> t(String f) => rootBundle.loadString('assets/licenses/$f');
    yield LicenseEntryWithLineBreaks(
      const ['Dovexa'],
      '${tr('Dovexa se distribuye bajo la GNU General Public License v3.0.')}\n'
      '${tr('Código fuente')}: $kSourceUrl\n\n${await t('DOVEXA_GPL3.txt')}',
    );
    yield LicenseEntryWithLineBreaks(
      const ['Open CASCADE Technology'],
      '${await t('OCCT_LGPL_21.txt')}\n\n${await t('OCCT_LGPL_EXCEPTION.txt')}',
    );
    yield LicenseEntryWithLineBreaks(
        const ['Draco'], await t('DRACO_LICENSE.txt'));
    yield LicenseEntryWithLineBreaks(
        const ['LASzip'], await t('LASZIP_COPYING.txt'));
    yield LicenseEntryWithLineBreaks(
        [tr('LASzip (codificador aritmético)')],
        await t('LASZIP_ARITHMETIC_BSD.txt'));
    yield LicenseEntryWithLineBreaks(
        const ['GNU LibreDWG'], await t('LIBREDWG_COPYING.txt'));
    yield LicenseEntryWithLineBreaks(
        const ['Dovexa Simplex', 'Dovexa Osifont'], await t('FONTS.txt'));
    // Bibliotecas de la parte Android: texto estándar de la Apache-2.0.
    yield LicenseEntryWithLineBreaks(const [
      'AndroidX',
      'Guava listenablefuture',
      'JSpecify',
      'Kotlin',
      'kotlinx.coroutines',
      'kotlinx.serialization',
      'JetBrains annotations',
      'ReLinker (KeepSafe)',
    ], await t('APACHE_2.0.txt'));
  });
}

void showDovexaLicenses(BuildContext context) {
  showLicensePage(
    context: context,
    applicationName: 'Dovexa',
    applicationLegalese: '© 2026 Plegasense · GPL-3.0\n$kSourceUrl\n\n'
        '${tr('Software libre sin ninguna garantía. Puedes redistribuirlo y modificarlo según la GPL-3.0; su texto está en la entrada «Dovexa» de esta lista.')}\n\n'
        '${tr('DWG es el formato de archivo nativo del software AutoCAD, de Autodesk.')} '
        '${tr('Autodesk, AutoCAD y DWG son marcas de Autodesk, Inc. Dovexa no está afiliada a Autodesk ni a los demás titulares de las marcas que menciona, ni cuenta con su patrocinio.')}',
  );
}
