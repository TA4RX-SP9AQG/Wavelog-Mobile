import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wavelog_mobile/core/constants/adif_modes.dart';
import 'package:wavelog_mobile/core/constants/band_mode_data.dart';
import 'package:wavelog_mobile/core/utils/adif_generator.dart';
import 'package:wavelog_mobile/core/utils/keyboard_shortcuts.dart';
import 'package:wavelog_mobile/core/utils/validators.dart';
import 'package:wavelog_mobile/data/datasources/remote/wavelog_remote_datasource.dart';
import 'package:wavelog_mobile/data/models/callsign_lookup_model.dart';
import 'package:wavelog_mobile/data/models/qso_model.dart';
import 'package:wavelog_mobile/l10n/app_localizations.dart';
import 'package:wavelog_mobile/presentation/screens/qso/add_qso_screen.dart';
import 'package:wavelog_mobile/providers/qso_provider.dart';
import 'package:wavelog_mobile/providers/remote_datasource_provider.dart';

class _OfflineRemote extends WavelogRemoteDatasource {
  _OfflineRemote() : super(dio: Dio());

  @override
  Future<CallsignLookupModel> lookupCallsign(
          {required String callsign, String? band, String? mode}) =>
      Future.error(Exception('offline'));
}

QsoModel qso(String mode, String? submode) => QsoModel(
      callsign: 'DL9EVO',
      dateTimeOn: DateTime.utc(2026, 12, 2, 16),
      band: '20m',
      freqMhz: 14.236,
      mode: mode,
      submode: submode,
      rstSent: '59',
      rstRcvd: '59',
      stationProfileId: 1,
    );

void main() {
  group('the mode tables', () {
    test('FreeDV is a submode of DIGITALVOICE, as ADIF has it', () {
      expect(kAllModes, contains('DIGITALVOICE'));
      expect(kSubmodes['DIGITALVOICE'], contains('FREEDV'));
      expect(kSubmodes['DIGITALVOICE'],
          containsAll(['C4FM', 'DMR', 'DSTAR', 'M17']));
    });

    test('no mode or submode is listed twice', () {
      expect(kAllModes.toSet(), hasLength(kAllModes.length));
      for (final e in kSubmodes.entries) {
        expect(e.value.toSet(), hasLength(e.value.length), reason: e.key);
      }
    });

    test('every ADIF mode, and every mode the app has long offered, can be '
        'chosen', () {
      for (final m in [...kAdifModes, ...kCommonModes]) {
        expect(kAllModes, contains(m));
      }
      // the common ones come first, in their order
      expect(kAllModes.take(kCommonModes.length), kCommonModes);
    });

    test('submodes belong to modes that exist', () {
      for (final mode in kSubmodes.keys) {
        expect(kAllModes, contains(mode), reason: mode);
      }
    });

    test('the ones the app always had are unchanged', () {
      expect(kSubmodes['SSB'], ['USB', 'LSB']);
      expect(kSubmodes['AM'], ['DSB', 'LSB', 'USB']);
      expect(kSubmodes['FM'], ['NFM', 'WFM']);
      expect(defaultSubmodeFor('20m', 'SSB'), 'USB');
      expect(defaultSubmodeFor('40m', 'SSB'), 'LSB');
    });

    test('a mode the list lacks is added, so a dropdown can show it', () {
      expect(modesWith('SSB'), same(kAllModes));
      expect(modesWith(''), same(kAllModes));
      final more = modesWith('NEWMODE');
      expect(more.last, 'NEWMODE');
      expect(more.length, kAllModes.length + 1);
    });

    test('a report is accepted for the new modes', () {
      for (final m in ['DIGITALVOICE', 'MFSK', 'PSK', 'DOMINO', 'THOR']) {
        expect(validateRst('59', m), isNull, reason: m);
      }
      expect(getDefaultRst('DIGITALVOICE'), '59');
      expect(getDefaultRst('PSK'), '599');
      expect(getDefaultRst('MFSK'), '-10');
    });

    test('typing a mode in the callsign field switches it, and is not looked '
        'up', () {
      expect(matchModeCommand('digitalvoice', kAllModes), 'DIGITALVOICE');
      expect(matchModeCommand('Olivia', kAllModes), 'OLIVIA');
      expect(isAutoLookupCallsign('T10'), isFalse);
      expect(isAutoLookupCallsign('DL9EVO'), isTrue);
      expect(isAutoLookupCallsign('SP9AQG'), isTrue);
    });
  });

  group('the ADIF the app sends', () {
    test('FreeDV: MODE DIGITALVOICE with SUBMODE FREEDV', () {
      final adif = AdifGenerator.generateSingle(qso('DIGITALVOICE', 'FREEDV'));
      expect(adif, contains('<MODE:12>DIGITALVOICE'));
      expect(adif, contains('<SUBMODE:6>FREEDV'));
    });

    test('a mode with no submode sends none', () {
      final adif = AdifGenerator.generateSingle(qso('ATV', null));
      expect(adif, contains('<MODE:3>ATV'));
      expect(adif, isNot(contains('SUBMODE')));
    });
  });

  group('in the QSO form', () {
    Future<void> pumpForm(WidgetTester tester, AddQsoScreen screen) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          wavelogRemoteDatasourceProvider.overrideWithValue(_OfflineRemote()),
          scopedQsoProvider.overrideWithValue(const AsyncValue.data([])),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: screen,
        ),
      ));
      await tester.pump();
    }

    Finder dropdown(String label) => find.ancestor(
        of: find.text(label), matching: find.byType(DropdownButtonFormField<String>));

    testWidgets('FreeDV can be picked: DIGITALVOICE, then the FREEDV submode',
        (tester) async {
      await pumpForm(tester, const AddQsoScreen());

      await tester.tap(dropdown('Mode *').first);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('DIGITALVOICE'), 200,
          scrollable: find.byType(Scrollable).last);
      await tester.tap(find.text('DIGITALVOICE').last);
      await tester.pumpAndSettle();

      // the submode dropdown appears with the digital voice submodes
      await tester.tap(dropdown('Submode').first);
      await tester.pumpAndSettle();
      expect(find.text('FREEDV'), findsWidgets);
      await tester.tap(find.text('FREEDV').last);
      await tester.pumpAndSettle();
      expect(find.text('FREEDV'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a QSO already logged as DIGITALVOICE / FREEDV shows both',
        (tester) async {
      await pumpForm(tester, AddQsoScreen(editQso: qso('DIGITALVOICE', 'FREEDV')));
      expect(find.text('DIGITALVOICE'), findsOneWidget);
      expect(find.text('FREEDV'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a QSO with a mode or submode the app does not list opens '
        'without an error', (tester) async {
      await pumpForm(tester, AddQsoScreen(editQso: qso('NEWMODE', null)));
      expect(tester.takeException(), isNull);
      expect(find.text('NEWMODE'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('and so does an unlisted submode', (tester) async {
      await pumpForm(tester, AddQsoScreen(editQso: qso('MFSK', 'FUTURESUB')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(find.text('FUTURESUB'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
