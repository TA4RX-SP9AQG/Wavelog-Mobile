import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/constants/band_mode_data.dart';
import '../../../core/rig/cat_protocol.dart';
import '../../../core/utils/error_l10n.dart';
import '../../../core/utils/keyboard_shortcuts.dart';
import '../../../core/utils/l10n_extension.dart';
import '../../../core/utils/responsive.dart';
import '../../../core/utils/validators.dart';
import '../../../core/utils/pota_activity.dart';
import '../../../core/utils/worked_before.dart';
import '../../../data/models/callsign_lookup_model.dart';
import '../../../data/models/qso_model.dart';
import '../../../data/models/station_model.dart';
import '../../../data/datasources/remote/pota_datasource.dart';
import '../../../providers/auto_spot_provider.dart';
import '../../../services/auto_spot_service.dart';
import '../../../providers/connectivity_provider.dart';
import '../../../providers/lookup_provider.dart';
import '../../../providers/qso_provider.dart';
import '../../../providers/remote_datasource_provider.dart';
import '../../../providers/rig_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../providers/station_provider.dart';
import '../../../providers/worked_before_provider.dart';
import '../../widgets/keep_screen_on.dart';
import '../../widgets/pota/pota_park_autocomplete.dart';
import '../../widgets/rig/rig_link_button.dart';

class AddQsoScreen extends ConsumerStatefulWidget {
  final String? prefillCallsign;
  final QsoModel? editQso;

  /// Spot-tap prefill — frequency in MHz (e.g. "14.285"). When set, the
  /// screen skips restoring the last-used band/frequency so the spot's own
  /// frequency wins.
  final String? prefillFrequencyMhz;

  /// Spot-tap prefill — only applied when it matches a known [kCommonModes]
  /// entry. Many spots (SOTA especially) don't report a mode at all, in
  /// which case this stays null and the user picks it manually.
  final String? prefillMode;

  /// Spot-tap prefill — the activator's POTA park, SOTA summit or WWFF
  /// area, logged as the QSO's POTA_REF / SOTA_REF / WWFF_REF.
  final String? prefillPotaRef;
  final String? prefillSotaRef;
  final String? prefillWwffRef;

  const AddQsoScreen({
    super.key,
    this.prefillCallsign,
    this.editQso,
    this.prefillFrequencyMhz,
    this.prefillMode,
    this.prefillPotaRef,
    this.prefillSotaRef,
    this.prefillWwffRef,
  });

  @override
  ConsumerState<AddQsoScreen> createState() => _AddQsoScreenState();
}

class _AddQsoScreenState extends ConsumerState<AddQsoScreen> {
  // Remembered across QSOs within the same session
  static String? _memBand;
  static String? _memMode;
  static String? _memSubmode;

  final _formKey = GlobalKey<FormState>();

  bool _isLive = true;

  late TextEditingController _callsignCtrl;
  late TextEditingController _freqCtrl;
  late TextEditingController _rstSentCtrl;
  late TextEditingController _rstRcvdCtrl;
  late TextEditingController _nameCtrl;
  late TextEditingController _qthCtrl;
  late TextEditingController _gridCtrl;
  late TextEditingController _commentCtrl;
  late TextEditingController _potaInputCtrl;
  late TextEditingController _sotaRefCtrl;
  late TextEditingController _wwffRefCtrl;

  final _pota = PotaDatasource();
  final Map<String, String?> _potaNameCache = {};
  List<String> _potaRefs = [];
  late FocusNode _callsignFocus;
  // Hardware-keyboard Space-in-Callsign jump target (issue #48): RST Rcvd is
  // the first field that's never pre-filled with a meaningful value and that
  // the operator actually has to type per contact, the closest equivalent
  // this screen has to a contest logger's "exchange" field.
  late FocusNode _rstRcvdFocus;
  final _freqFocus = FocusNode();
  final _rstSentFocus = FocusNode();
  final _potaInputFocus = FocusNode();
  final _sotaRefFocus = FocusNode();
  final _wwffRefFocus = FocusNode();
  // When the last hardware Enter went down: tells a hardware-keyboard Enter
  // on the callsign (save, issue #48) from an on-screen keyboard one (walk
  // to the report), see _onCallsignSubmitted.
  DateTime? _hardwareEnterAt;

  DateTime _dateTimeOn = DateTime.now().toUtc();
  String _band = '20m';
  String _mode = 'SSB';
  String? _submode;
  StationModel? _selectedStation;

  bool _isSaving = false;
  bool _lookupLoading = false;
  bool _lookupDone = false;
  bool _lookupSuccess = false;

  String? _dxccCountry;
  String? _dxccFlag;
  String? _dxccId; // DXCC entity id from the lookup, for _WorkedBeforeBadges

  // Auto-spot banner
  AutoSpotStatus? _autoSpotStatus;
  Timer? _statusTimer;

  // Tablet right-panel callsign — debounced to avoid per-keystroke API calls
  String _currentCallsign = '';
  Timer? _callsignPanelTimer;
  // Bumped by every lookup; a reply for an older one is dropped, since
  // lookups now start while the callsign is still being typed.
  int _lookupSeq = 0;
  Timer? _freqSaveDebounce;

  final _screenOn = KeepScreenOn();

  @override
  void initState() {
    super.initState();
    _screenOn.start(ref);
    HardwareKeyboard.instance.addHandler(_noteHardwareEnter);
    final settings = ref.read(settingsProvider);
    _band = '20m';
    _mode = settings.defaultMode;

    final edit = widget.editQso;
    if (edit != null) {
      // Edit mode — prefill everything from the existing QSO
      _isLive = false;
      _band = edit.band;
      _mode = edit.mode;
      _submode = edit.submode;
      _dateTimeOn = edit.dateTimeOn;
      _currentCallsign = edit.callsign;
      _lookupDone = true;
      _lookupSuccess = true;

      _callsignCtrl = TextEditingController(text: edit.callsign);
      _freqCtrl = TextEditingController(
          text: edit.freqMhz?.toStringAsFixed(3) ??
              kBandCenterFreqMhz[_band]?.toString() ?? '');
      _rstSentCtrl = TextEditingController(text: edit.rstSent);
      _rstRcvdCtrl = TextEditingController(text: edit.rstRcvd);
      _nameCtrl = TextEditingController(text: edit.name ?? '');
      _qthCtrl = TextEditingController(text: edit.qth ?? '');
      _gridCtrl = TextEditingController(text: edit.gridSquare ?? '');
      _commentCtrl = TextEditingController(text: edit.comment ?? '');
      _potaRefs = (edit.rawAdif?['POTA_REF'] ?? '')
          .split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      _potaInputCtrl = TextEditingController();
      _sotaRefCtrl = TextEditingController(text: edit.rawAdif?['SOTA_REF'] ?? '');
      _wwffRefCtrl = TextEditingController(text: edit.rawAdif?['WWFF_REF'] ?? '');
      _dxccCountry = edit.country ?? edit.rawAdif?['COUNTRY'] ?? edit.dxcc;
      _dxccFlag = edit.rawAdif?['APP_WAVELOG_FLAG'];
    } else {
      // Spot-tap prefill: apply mode first (only if recognised) and derive
      // the band from the spot's frequency, so both are in place before the
      // submode default below is computed.
      final prefillMode = widget.prefillMode;
      if (prefillMode != null && kCommonModes.contains(prefillMode)) {
        _mode = prefillMode;
      }
      final prefillFreq = widget.prefillFrequencyMhz;
      final prefillFreqValue =
          prefillFreq != null ? double.tryParse(prefillFreq) : null;
      if (prefillFreqValue != null) {
        _band = getBandFromFreq(prefillFreqValue) ?? _band;
      }

      // Start with the band-convention default; user's saved preference (loaded
      // asynchronously below) will override this if one exists for this band+mode.
      _submode = (_memBand == _band && _memMode == _mode)
          ? _memSubmode
          : defaultSubmodeFor(_band, _mode);

      _callsignCtrl = TextEditingController(
          text: widget.prefillCallsign?.toUpperCase() ?? '');
      _freqCtrl = TextEditingController(
          text: prefillFreqValue != null
              ? prefillFreqValue.toStringAsFixed(3)
              : kBandCenterFreqMhz[_band]?.toString() ?? '');
      _rstSentCtrl = TextEditingController(text: getDefaultRst(_mode));
      _rstRcvdCtrl = TextEditingController(text: getDefaultRst(_mode));
      _nameCtrl = TextEditingController();
      _qthCtrl = TextEditingController();
      _gridCtrl = TextEditingController();
      _commentCtrl = TextEditingController();
      _potaInputCtrl = TextEditingController();
      _sotaRefCtrl = TextEditingController(text: widget.prefillSotaRef ?? '');
      _wwffRefCtrl = TextEditingController(text: widget.prefillWwffRef ?? '');
      final potaRef = widget.prefillPotaRef?.trim();
      if (potaRef != null && potaRef.isNotEmpty) _potaRefs = [potaRef];
    }

    _callsignFocus = FocusNode();
    _callsignFocus.addListener(_onCallsignFocusChange);
    _rstRcvdFocus = FocusNode();
    _freqCtrl.addListener(_updateAutoSpotStatus);
    if (widget.editQso == null) _freqCtrl.addListener(_saveFreqDebounced);
    _potaInputCtrl.addListener(_onPotaInputChanged);
    _potaInputFocus.addListener(_onPotaInputFocusChanged);
    if (edit == null) {
      // Follow the radio's dial while a CAT link is up; _saveFreqDebounced
      // then picks the matching band.
      ref.listenManual<int?>(rigProvider.select((s) => s.frequencyHz),
          (_, hz) {
        if (hz != null) _freqCtrl.text = formatRigFreqMhz(hz);
      });
      ref.listenManual<RigMode?>(rigProvider.select((s) => s.mode), (_, m) {
        if (m != null) _applyRigMode(m);
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (edit == null &&
          widget.prefillCallsign != null &&
          widget.prefillCallsign!.isNotEmpty) {
        _currentCallsign = widget.prefillCallsign!.toUpperCase();
        _doLookup();
      }
      _updateAutoSpotStatus();
      _startStatusTimer();
      if (edit == null) {
        // A spot-tap prefill already set band/frequency — don't let the
        // last-used-session restore clobber it.
        if (widget.prefillFrequencyMhz == null) {
          final rigHz = ref.read(rigProvider).frequencyHz;
          if (rigHz != null) {
            _freqCtrl.text = formatRigFreqMhz(rigHz);
          } else {
            _loadLastBand();
            _loadLastFreq();
          }
        }
        final rigMode = ref.read(rigProvider).mode;
        if (widget.prefillMode == null && rigMode != null) {
          _applyRigMode(rigMode);
        }
        // Spot tap: tune the radio to the spot, so the radio and the form
        // agree (the rig listeners above then just confirm it).
        final spotHz = widget.prefillFrequencyMhz == null
            ? null
            : double.tryParse(widget.prefillFrequencyMhz!);
        if (spotHz != null) {
          final hz = (spotHz * 1e6).round();
          ref.read(rigProvider.notifier).tune(hz,
              mode: RigMode.forLogMode(widget.prefillMode ?? '', hz));
        }
        _loadLastSubmode(_band, _mode);
      }
      if (_potaRefs.isNotEmpty) _lookupPotaRefs();
    });
  }

  void _saveFreqDebounced() {
    _freqSaveDebounce?.cancel();
    _freqSaveDebounce = Timer(const Duration(milliseconds: 800), () {
      if (!mounted) return;
      final rawText = _freqCtrl.text.trim();
      if (rawText.isEmpty) return;

      // kHz → MHz: nokta yoksa otomatik dönüştür (÷1000 veya ÷10000)
      final freqText = autoFormatFreqInput(rawText);
      if (freqText != rawText) {
        _freqCtrl.value = TextEditingValue(
          text: freqText,
          selection: TextSelection.collapsed(offset: freqText.length),
        );
        return; // listener yeniden tetiklenir, bant tespiti orada yapılır
      }

      final ds = ref.read(settingsLocalDatasourceProvider);
      ds.saveLastFreq(freqText);
      final parsed = double.tryParse(freqText);
      if (parsed != null) {
        final detectedBand = getBandFromFreq(parsed);
        if (detectedBand != null && detectedBand != _band) {
          setState(() {
            _band = detectedBand;
            _submode = defaultSubmodeFor(detectedBand, _mode);
          });
          ds.saveLastBand(detectedBand);
          _loadLastSubmode(detectedBand, _mode);
        }
      }
    });
  }

  @override
  void dispose() {
    _screenOn.stop();
    _callsignPanelTimer?.cancel();
    _statusTimer?.cancel();
    _freqSaveDebounce?.cancel();
    _freqCtrl.removeListener(_updateAutoSpotStatus);
    if (widget.editQso == null) _freqCtrl.removeListener(_saveFreqDebounced);
    _potaInputCtrl.removeListener(_onPotaInputChanged);
    _potaInputFocus.removeListener(_onPotaInputFocusChanged);
    _callsignFocus.removeListener(_onCallsignFocusChange);
    _callsignFocus.dispose();
    _rstRcvdFocus.dispose();
    _freqFocus.dispose();
    _rstSentFocus.dispose();
    _potaInputFocus.dispose();
    _sotaRefFocus.dispose();
    _wwffRefFocus.dispose();
    HardwareKeyboard.instance.removeHandler(_noteHardwareEnter);
    _callsignCtrl.dispose();
    _freqCtrl.dispose();
    _rstSentCtrl.dispose();
    _rstRcvdCtrl.dispose();
    _nameCtrl.dispose();
    _qthCtrl.dispose();
    _gridCtrl.dispose();
    _commentCtrl.dispose();
    _potaInputCtrl.dispose();
    _sotaRefCtrl.dispose();
    _wwffRefCtrl.dispose();
    super.dispose();
  }

  List<String> get _potaRefsWithPending {
    final pending = _potaInputCtrl.text.trim().toUpperCase();
    return [
      ..._potaRefs,
      if (potaRefPattern.hasMatch(pending) && !_potaRefs.contains(pending))
        pending,
    ];
  }

  /// Leaving the POTA field confirms a typed park as Enter would, so it is
  /// looked up (name shown, an unknown one flagged) rather than left as
  /// unchecked text.
  void _onPotaInputFocusChanged() {
    if (_potaInputFocus.hasFocus) return;
    final r = _potaInputCtrl.text.trim().toUpperCase();
    // Only a reference: text typed to search by name ("biebrz") is not one.
    if (!potaRefPattern.hasMatch(r)) return;
    _potaInputCtrl.clear();
    _addPotaRef(r);
  }

  /// A park picked from the pota.app suggestions: its name is known already.
  void _onPotaParkSelected(PotaPark park) {
    _potaInputCtrl.clear();
    _potaNameCache[park.reference] = park.name;
    _addPotaRef(park.reference);
  }

  void _onPotaInputChanged() {
    final text = _potaInputCtrl.text;
    if (text.endsWith(',')) {
      final ref = text.replaceAll(',', '').trim().toUpperCase();
      _potaInputCtrl.clear();
      if (ref.isNotEmpty) _addPotaRef(ref);
    }
  }

  void _addPotaRef(String ref) {
    if (_potaRefs.contains(ref)) return;
    setState(() => _potaRefs.add(ref));
    _lookupPotaRef(ref);
  }

  void _removePotaRef(String ref) {
    setState(() {
      _potaRefs.remove(ref);
      _potaNameCache.remove(ref);
    });
  }

  Future<void> _lookupPotaRef(String ref) async {
    if (!ref.contains('-')) return;
    if (_potaNameCache.containsKey(ref)) return;
    if (mounted) setState(() => _potaNameCache[ref] = null);
    try {
      final info = await _pota.getPark(ref);
      if (mounted) setState(() => _potaNameCache[ref] = info?.name ?? '');
    } catch (_) {
      if (mounted) setState(() => _potaNameCache.remove(ref));
    }
  }

  Future<void> _lookupPotaRefs() async {
    for (final ref in List.of(_potaRefs)) {
      await _lookupPotaRef(ref);
    }
  }

  void _onCallsignFocusChange() {
    if (!_callsignFocus.hasFocus &&
        _callsignCtrl.text.trim().isNotEmpty &&
        !_lookupDone) {
      _doLookup();
    }
  }

  Future<void> _doLookup() async {
    final callsign = _callsignCtrl.text.trim().toUpperCase();
    if (callsign.isEmpty) return;

    // Update the tablet info panel immediately
    _callsignPanelTimer?.cancel();
    if (mounted && callsign != _currentCallsign) {
      setState(() => _currentCallsign = callsign);
    }

    final seq = ++_lookupSeq;
    setState(() {
      _lookupLoading = true;
      _lookupSuccess = false;
    });

    try {
      final remote = ref.read(wavelogRemoteDatasourceProvider);
      final result = await remote.lookupCallsign(
          callsign: callsign, band: _band, mode: _mode);
      if (!mounted || seq != _lookupSeq) return;
      setState(() {
        _lookupLoading = false;
        _lookupDone = true;
        _lookupSuccess = true;
        if (result.name != null) _nameCtrl.text = result.name!;
        if (result.qth != null) _qthCtrl.text = result.qth!;
        if (result.gridSquare != null) _gridCtrl.text = result.gridSquare!;
        _dxccCountry = result.country;
        _dxccFlag = result.flag;
        _dxccId = result.dxcc;
      });
    } catch (_) {
      if (mounted && seq == _lookupSeq) {
        setState(() {
          _lookupLoading = false;
          _lookupDone = true;
          _lookupSuccess = false;
        });
      }
    }
  }

  Future<void> _loadLastFreq() async {
    final ds = ref.read(settingsLocalDatasourceProvider);
    final lastFreq = await ds.getLastFreq();
    if (lastFreq == null || !mounted) return;
    final parsed = double.tryParse(lastFreq);
    if (parsed == null) return;
    // Yalnızca kayıtlı frekans mevcut bantla uyuşuyorsa geri yükle
    if (getBandFromFreq(parsed) == _band) {
      _freqCtrl.text = lastFreq;
    }
  }

  Future<void> _loadLastBand() async {
    final ds = ref.read(settingsLocalDatasourceProvider);
    final last = await ds.getLastBand();
    if (!mounted || last == null) return;
    setState(() {
      _band = last;
      _submode = defaultSubmodeFor(last, _mode);
      final freq = kBandCenterFreqMhz[last];
      if (freq != null) _freqCtrl.text = freq.toStringAsFixed(3);
    });
    _loadLastSubmode(last, _mode);
  }

  Future<void> _loadLastSubmode(String band, String mode) async {
    final ds = ref.read(settingsLocalDatasourceProvider);
    final saved = await ds.getLastSubmode(band, mode);
    if (!mounted) return;
    // The sideband the radio is actually on beats any remembered one.
    final rigMode = widget.editQso == null ? ref.read(rigProvider).mode : null;
    if (rigMode != null && rigMode.appMode == mode && rigMode.appSubmode != null) {
      setState(() => _submode = rigMode.appSubmode);
      return;
    }
    final resolved = (saved != null && (kSubmodes[mode]?.contains(saved) ?? false))
        ? saved
        : defaultSubmodeFor(band, mode);
    if (resolved != null) setState(() => _submode = resolved);
  }

  /// Follows the radio's mode (CAT link, see rig_provider.dart) unless the
  /// log is on a digital mode the radio runs in USB/LSB.
  void _applyRigMode(RigMode m) {
    if (!m.appliesTo(_mode)) return;
    if (m.appMode != _mode) {
      _onModeChanged(m.appMode);
    } else if (m.appSubmode != null && m.appSubmode != _submode) {
      setState(() => _submode = m.appSubmode);
    }
  }

  void _onModeChanged(String mode) {
    setState(() {
      _mode = mode;
      _submode = defaultSubmodeFor(_band, mode);
    });
    _rstSentCtrl.text = getDefaultRst(mode);
    _rstRcvdCtrl.text = getDefaultRst(mode);
    _updateAutoSpotStatus();
    _loadLastSubmode(_band, mode);
  }

  // ── Auto-spot status ──────────────────────────────────────────────────────

  void _startStatusTimer() {
    _statusTimer?.cancel();
    _statusTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) _updateAutoSpotStatus();
    });
  }

  void _updateAutoSpotStatus() {
    if (!mounted) return;
    if (widget.editQso != null) return;

    final settings = ref.read(settingsProvider);
    if (!settings.potaAutoSpotEnabled) {
      if (_autoSpotStatus != null) setState(() => _autoSpotStatus = null);
      return;
    }

    final stationId = _selectedStation?.id ?? settings.activeStationProfileId;
    if (stationId == null) {
      if (_autoSpotStatus != null) setState(() => _autoSpotStatus = null);
      return;
    }

    StationModel? station = _selectedStation;
    if (station == null) {
      final stations = ref.read(stationProvider).valueOrNull;
      if (stations != null) {
        for (final s in stations) {
          if (s.id == stationId) { station = s; break; }
        }
      }
    }

    final potaRef = station?.pota?.trim() ?? '';
    final sotaRef = station?.sota?.trim() ?? '';

    if (potaRef.isEmpty && sotaRef.isEmpty) {
      if (_autoSpotStatus != null) setState(() => _autoSpotStatus = null);
      return;
    }

    final freqMhz = double.tryParse(_freqCtrl.text.replaceAll(',', '.'));
    final freqKhz = freqMhz != null ? (freqMhz * 1000).round().toString() : '';

    // Combined display label e.g. "US-1234 + W4G/CE-001"
    final displayRef = [
      if (potaRef.isNotEmpty) potaRef,
      if (sotaRef.isNotEmpty) sotaRef,
    ].join(' + ');

    // Use POTA service for cooldown logic if POTA ref exists, else SOTA
    final primaryRef = potaRef.isNotEmpty ? potaRef : sotaRef;
    final service = potaRef.isNotEmpty
        ? ref.read(autoSpotServiceProvider)
        : ref.read(sotaAutoSpotServiceProvider);

    final status = service
        .queryStatus(freqKhz: freqKhz, mode: _mode,
            reference: primaryRef, stationId: stationId)
        .withReference(displayRef);

    setState(() => _autoSpotStatus = status);
  }

  void _onBandChanged(String band) {
    setState(() {
      _band = band;
      _submode = defaultSubmodeFor(band, _mode);
      final freq = kBandCenterFreqMhz[band];
      if (freq != null) _freqCtrl.text = freq.toStringAsFixed(3);
    });
    ref.read(settingsLocalDatasourceProvider).saveLastBand(band);
    // Load user's saved preference for this band+mode (overrides auto-default).
    _loadLastSubmode(band, _mode);
  }

  Future<void> _pickDateTime() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _dateTimeOn,
      firstDate: DateTime(1990),
      lastDate: DateTime.now().add(const Duration(hours: 1)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_dateTimeOn),
    );
    if (time == null) return;
    setState(() {
      _dateTimeOn =
          DateTime.utc(date.year, date.month, date.day, time.hour, time.minute);
    });
  }

  void _resetForm() {
    _callsignPanelTimer?.cancel();
    _callsignCtrl.clear();
    _nameCtrl.clear();
    _qthCtrl.clear();
    _gridCtrl.clear();
    _commentCtrl.clear();
    _potaInputCtrl.clear();
    _sotaRefCtrl.clear();
    _wwffRefCtrl.clear();
    _potaRefs = [];
    _potaNameCache.clear();
    _rstSentCtrl.text = getDefaultRst(_mode);
    _rstRcvdCtrl.text = getDefaultRst(_mode);
    setState(() {
      // Restore submode from memory if band+mode unchanged, else use band default.
      _submode = (_memBand == _band && _memMode == _mode)
          ? _memSubmode
          : defaultSubmodeFor(_band, _mode);
      _currentCallsign = '';
      _lookupDone = false;
      _lookupSuccess = false;
      _dxccCountry = null;
      _dxccFlag = null;
      _dxccId = null;
      if (_isLive) _dateTimeOn = DateTime.now().toUtc();
    });
    // Rapid re-entry for pile-ups / hardware keyboard use (issue #48): snap
    // focus back to Callsign so the next contact can be typed immediately
    // without reaching for the touchscreen.
    _callsignFocus.requestFocus();
  }

  // Hardware-keyboard "quick edit last QSO" shortcut (Ctrl+E / Up, issue
  // #48). Uses scopedQsoProvider (not the raw qsoProvider) so "most recent"
  // matches what's already shown elsewhere on screen (same station/logbook
  // scope as the recent-QSOs list), not a QSO from an unrelated station.
  void _openMostRecentQsoForEdit() {
    if (widget.editQso != null) return; // already editing, don't recurse
    final recent = ref.read(scopedQsoProvider).valueOrNull?.firstOrNull;
    if (recent == null) return; // nothing logged yet
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => AddQsoScreen(editQso: recent)),
    );
  }

  // Hardware-keyboard Enter-to-save (issue #48), scoped to only fire while
  // Callsign has focus so Enter keeps its normal (no-op) behavior in every
  // other field, this screen has 13+ fields including several conditional
  // ones, chaining onFieldSubmitted across all of them (the way
  // contest_log_screen.dart does) would be disproportionate here.
  void _submitIfCallsignFocused() {
    if (_callsignFocus.hasFocus) _submit();
  }

  /// Moves to the next field of the on-screen keyboard Enter chain with its
  /// text selected, so typing replaces a default like "59" and Enter
  /// accepts it as it is.
  ///
  /// The selection waits for the next frame: set together with
  /// requestFocus() it can reach the native input connection before the
  /// keyboard has moved to the field, which then loses focus altogether on
  /// some devices and keyboards.
  void _focusAndSelect(FocusNode node, TextEditingController ctrl) {
    node.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !node.hasFocus) return;
      ctrl.selection =
          TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _noteHardwareEnter(KeyEvent event) {
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      _hardwareEnterAt = DateTime.now();
    }
    return false; // only noting it, the key goes on as usual
  }

  /// Enter on the callsign. A hardware-keyboard Enter saves the QSO (issue
  /// #48); one from the on-screen keyboard walks on to the report (the
  /// frequency first while it is empty), and Enter there onward to saving.
  ///
  /// The submit action and the hardware key event arrive in an order that
  /// differs between devices and keyboards, so the choice waits a moment
  /// for both: moving focus at once would take it from the callsign before
  /// the Enter-to-save shortcut, which only acts there, sees the key.
  void _onCallsignSubmitted() {
    Timer(const Duration(milliseconds: 100), () {
      if (!mounted || _isSaving || !_callsignFocus.hasFocus) return;
      if (_callsignCtrl.text.trim().isEmpty) return; // saved meanwhile
      final at = _hardwareEnterAt;
      if (at != null &&
          DateTime.now().difference(at) < const Duration(milliseconds: 500)) {
        _submit();
      } else if (_freqCtrl.text.trim().isEmpty) {
        _focusAndSelect(_freqFocus, _freqCtrl);
      } else {
        _focusAndSelect(_rstSentFocus, _rstSentCtrl);
      }
    });
  }

  /// The station the QSO is logged for: explicit selection → settings ID →
  /// first active station in the loaded list (handles a stale or null
  /// activeStationProfileId).
  StationModel? get _effectiveStation {
    final stationList = ref.read(stationProvider).valueOrNull ?? [];
    final settingStationId = ref.read(settingsProvider).activeStationProfileId;
    return _selectedStation
        ?? stationList.where((s) => s.id == settingStationId).firstOrNull
        ?? stationList.where((s) => s.isActive).firstOrNull
        ?? stationList.firstOrNull;
  }

  /// Enter on RST rcvd. Logging from a park, summit or WWFF area, the chain
  /// stops at that kind of reference field first, so a park-to-park contact
  /// isn't saved before its reference is typed (Enter there on an empty
  /// field saves); everywhere else, or with the reference already filled
  /// in, it saves straight away.
  void _afterReport() {
    final s = _effectiveStation;
    bool has(String? r) => r?.trim().isNotEmpty == true;
    if (has(s?.pota) && _potaRefs.isEmpty) {
      _focusAndSelect(_potaInputFocus, _potaInputCtrl);
    } else if (has(s?.sota) && _sotaRefCtrl.text.trim().isEmpty) {
      _focusAndSelect(_sotaRefFocus, _sotaRefCtrl);
    } else if (has(s?.wwff) && _wwffRefCtrl.text.trim().isEmpty) {
      _focusAndSelect(_wwffRefFocus, _wwffRefCtrl);
    } else {
      _submit();
    }
  }

  bool _confirmingParks = false;

  /// Parks pota.app answered "no such park" for (an unchecked or still
  /// loading one doesn't count): asks before logging them anyway, e.g. a
  /// park added to pota.app only just now.
  Future<bool> _confirmUnknownParks() async {
    final unknown =
        _potaRefs.where((r) => _potaNameCache[r] == '').toList();
    if (unknown.isEmpty) return true;
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.potaUnknownParkTitle),
        content: Text(l10n.potaUnknownParkBody(unknown.join(', '))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.save)),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _submit() async {
    // Enter can reach here twice for one press (the hardware shortcut and
    // the field's submit action), never save the QSO twice.
    if (_isSaving || _confirmingParks) return;
    if (!_formKey.currentState!.validate()) return;
    _confirmingParks = true;
    final parksOk = await _confirmUnknownParks();
    _confirmingParks = false;
    if (!parksOk || !mounted) return;

    final effectiveStation = _effectiveStation;
    final stationId = effectiveStation?.id;
    if (stationId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.noActiveStation)),
      );
      return;
    }

    final qsoTime = _isLive ? DateTime.now().toUtc() : _dateTimeOn;
    setState(() => _isSaving = true);

    final isOnline = ref.read(isOnlineProvider);
    final offlineMode = ref.read(settingsProvider).offlineModeEnabled;

    final rawAdifMap = <String, String>{
      ...?widget.editQso?.rawAdif,
      if (_dxccFlag != null) 'APP_WAVELOG_FLAG': _dxccFlag!,
      // A park typed but not yet confirmed with Enter or a comma counts too.
      if (_potaRefsWithPending.isNotEmpty)
        'POTA_REF': _potaRefsWithPending.join(','),
      if (_sotaRefCtrl.text.trim().isNotEmpty)
        'SOTA_REF': _sotaRefCtrl.text.trim().toUpperCase(),
      if (_wwffRefCtrl.text.trim().isNotEmpty)
        'WWFF_REF': _wwffRefCtrl.text
            .split(',')
            .map((e) => e.trim().toUpperCase())
            .where((e) => e.isNotEmpty)
            .join(','),
    };

    final qso = QsoModel(
      callsign: _callsignCtrl.text.trim().toUpperCase(),
      dateTimeOn: qsoTime,
      band: _band,
      freqMhz: double.tryParse(_freqCtrl.text.replaceAll(',', '.')),
      mode: _mode,
      submode: _submode,
      rstSent: _rstSentCtrl.text.trim(),
      rstRcvd: _rstRcvdCtrl.text.trim(),
      name: _nameCtrl.text.trim().isEmpty ? null : _nameCtrl.text.trim(),
      qth: _qthCtrl.text.trim().isEmpty ? null : _qthCtrl.text.trim(),
      gridSquare: _gridCtrl.text.trim().isEmpty
          ? null
          : _gridCtrl.text.trim().toUpperCase(),
      comment:
          _commentCtrl.text.trim().isEmpty ? null : _commentCtrl.text.trim(),
      stationProfileId: stationId,
      rawAdif: rawAdifMap.isEmpty ? null : rawAdifMap,
      country: _dxccCountry,
      dxcc: widget.editQso?.dxcc,
      continent: widget.editQso?.continent,
    );

    try {
      final forceLocal = offlineMode || !isOnline;
      final l10n = context.l10n;
      final editQso = widget.editQso;

      if (editQso != null) {
        // Edit mode: update existing QSO
        final savedOnline = await ref
            .read(qsoProvider.notifier)
            .updateQso(editQso, qso, forceLocal: forceLocal);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(savedOnline
                  ? l10n.qsoUpdated
                  : l10n.qsoUpdatedLocal),
              backgroundColor: Colors.green,
              duration: const Duration(seconds: 2),
            ),
          );
          Navigator.of(context).pop();
        }
      } else {
        // Add mode: create new QSO
        final savedOnline = await ref.read(qsoProvider.notifier).addQso(
              qso,
              forceLocal: forceLocal,
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(savedOnline
                  ? l10n.qsoSaved(qso.callsign)
                  : l10n.qsoSavedLocal(qso.callsign)),
              backgroundColor: Colors.green,
              duration: const Duration(seconds: 2),
            ),
          );
          ref.read(settingsLocalDatasourceProvider).saveLastFreq(_freqCtrl.text);
          _resetForm();
          _maybeAutoSpot(qso, stationId);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(
                  '${context.l10n.error}: ${localizeError(context, e)}'),
              backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ── Auto-spot ─────────────────────────────────────────────────────────────

  void _maybeAutoSpot(QsoModel qso, int stationId) {
    if (!ref.read(settingsProvider).potaAutoSpotEnabled) return;

    StationModel? station = _selectedStation;
    if (station == null) {
      final stations = ref.read(stationProvider).valueOrNull;
      if (stations != null) {
        for (final s in stations) {
          if (s.id == stationId) { station = s; break; }
        }
      }
    }
    if (station == null) return;

    final freqKhz = qso.freqMhz != null
        ? (qso.freqMhz! * 1000).round().toString()
        : '';
    if (freqKhz.isEmpty) return;

    // POTA: prefer QSO's MY_POTA_REF, fallback to station field
    final potaRef = (qso.myPota?.trim().isNotEmpty == true)
        ? qso.myPota!.trim()
        : station.pota?.trim() ?? '';

    // SOTA: prefer QSO's MY_SOTA_REF, fallback to station field
    final sotaRef = (qso.mySota?.trim().isNotEmpty == true)
        ? qso.mySota!.trim()
        : station.sota?.trim() ?? '';

    if (potaRef.isEmpty && sotaRef.isEmpty) return;

    final futures = <Future<bool>>[];
    final sentRefs = <String>[];

    if (potaRef.isNotEmpty) {
      futures.add(
        ref.read(autoSpotServiceProvider).maybeAutoSpot(
          callsign: station.callsign,
          freqKhz: freqKhz,
          mode: qso.mode,
          reference: potaRef,
          stationId: stationId,
        ).then((sent) { if (sent) sentRefs.add(potaRef); return sent; }),
      );
    }

    if (sotaRef.isNotEmpty) {
      futures.add(
        ref.read(sotaAutoSpotServiceProvider).maybeAutoSpot(
          callsign: station.callsign,
          freqKhz: freqKhz,
          mode: qso.mode,
          reference: sotaRef,
          stationId: stationId,
        ).then((sent) { if (sent) sentRefs.add(sotaRef); return sent; }),
      );
    }

    Future.wait(futures).then((_) {
      if (!mounted) return;
      if (sentRefs.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.autoSpotSent(sentRefs.join(' + '))),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      _updateAutoSpotStatus();
    }).catchError((_) {});
  }

  // ── Auto-spot banner widget ───────────────────────────────────────────────

  Widget _buildAutoSpotBanner(BuildContext context) {
    final status = _autoSpotStatus;
    if (status == null) return const SizedBox.shrink();

    final l10n = context.l10n;
    final theme = Theme.of(context);

    Color bgColor;
    Color iconColor;
    IconData icon;
    String message;

    switch (status.kind) {
      case AutoSpotStatusKind.willSpot:
        bgColor = theme.colorScheme.primaryContainer;
        iconColor = theme.colorScheme.primary;
        icon = Icons.wifi_tethering;
        message = l10n.autoSpotWillFire;
      case AutoSpotStatusKind.inCooldown:
        bgColor = theme.colorScheme.surfaceContainerHighest;
        iconColor = theme.colorScheme.onSurfaceVariant;
        icon = Icons.check_circle_outline;
        message = status.remaining.inMinutes >= 1
            ? l10n.autoSpotCooldown(status.remaining.inMinutes)
            : l10n.autoSpotCooldownSoon;
      case AutoSpotStatusKind.keyChanged:
        bgColor = theme.colorScheme.tertiaryContainer;
        iconColor = theme.colorScheme.tertiary;
        icon = Icons.bolt;
        final fieldNames = status.changedFields.map((f) => switch (f) {
              'freq' => l10n.autoSpotFieldFreq,
              'mode' => l10n.autoSpotFieldMode,
              'ref'  => l10n.autoSpotFieldRef,
              _      => f,
            }).join(', ');
        message = l10n.autoSpotKeyChanged(fieldNames);
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: iconColor),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '📡 Auto-Spot · ${status.reference}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isTablet = Responsive.useTabletLayout(context);

    final form = Form(
      key: _formKey,
      child: ListView(
        // Keep the Save button above the system navigation bar: Android 15+
        // draws apps edge-to-edge, and a ListView with its own padding does
        // not add the bottom inset by itself.
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: _buildFormContent(context),
      ),
    );

    final Widget body = isTablet
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 5, child: form),
              const VerticalDivider(width: 1, thickness: 1),
              Expanded(
                flex: 4,
                child: _TabletInfoPanel(callsign: _currentCallsign),
              ),
            ],
          )
        : form;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.editQso != null ? l10n.editQsoTitle : l10n.addQsoTitle),
        actions: [
          if (_isSaving)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            TextButton(onPressed: _submit, child: Text(l10n.save)),
        ],
      ),
      // Hardware-keyboard shortcuts that must work regardless of which
      // field currently has focus (issue #48). Space-in-Callsign is handled
      // separately, scoped to just that one field (see the Focus wrapper
      // around the Callsign TextFormField above), CallbackShortcuts has no
      // way to express "only when field X is focused" for a key that must
      // stay a normal character everywhere else.
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): _resetForm,
          const SingleActivator(LogicalKeyboardKey.enter):
              _submitIfCallsignFocused,
          const SingleActivator(LogicalKeyboardKey.numpadEnter):
              _submitIfCallsignFocused,
          const SingleActivator(LogicalKeyboardKey.keyE, control: true):
              _openMostRecentQsoForEdit,
          // Best-effort: plain Up Arrow is claimed by Flutter's own
          // text-editing shortcuts whenever a text field has focus (true
          // for Callsign immediately after Enter-saves-and-refocuses, the
          // common case), so this only actually fires when focus happens to
          // be elsewhere (e.g. a dropdown). Ctrl+E above is the reliable
          // binding, this is the issue's offered secondary one.
          const SingleActivator(LogicalKeyboardKey.arrowUp):
              _openMostRecentQsoForEdit,
          const SingleActivator(LogicalKeyboardKey.arrowUp, control: true):
              () => _onBandChanged(
                  cycleListValue(kCommonBands, _band, forward: true)),
          const SingleActivator(LogicalKeyboardKey.arrowDown, control: true):
              () => _onBandChanged(
                  cycleListValue(kCommonBands, _band, forward: false)),
          const SingleActivator(LogicalKeyboardKey.keyM, control: true): () =>
              _onModeChanged(
                  cycleListValue(kCommonModes, _mode, forward: true)),
        },
        child: body,
      ),
    );
  }

  List<Widget> _buildFormContent(BuildContext context) {
    final l10n = context.l10n;
    final stations = ref.watch(stationProvider);
    final cs = Theme.of(context).colorScheme;

    return [
      _ModeToggle(
        isLive: _isLive,
        liveLabel: l10n.liveQso,
        historicalLabel: l10n.historicalQso,
        onChanged: (live) {
          setState(() {
            _isLive = live;
            // Tarihsel moda geçişte kalıcı bir başlangıç değeri bırak
            if (!live) _dateTimeOn = DateTime.now().toUtc();
          });
        },
      ),
      const SizedBox(height: 16),

      // ── Callsign ────────────────────────────────────────────────────
      // Space jumps to RST Rcvd here, and only here (issue #48): callsigns
      // never legitimately contain a space, so treating one as a field-jump
      // is safe in this one field, it must stay a normal character
      // everywhere else (Name, QTH, Comment, ...).
      //
      // Reacting to the committed text (onChanged below) rather than
      // intercepting the raw key event: a Focus.onKeyEvent handler that
      // calls requestFocus() on a *different* field, from inside the key
      // event a focused TextField is still processing, reliably suppresses
      // the character but does not actually move Android's IME/
      // InputConnection to the new field (confirmed live on a real Android
      // 17 emulator — Flutter focus and the native input connection end up
      // out of sync). Letting the space commit normally and then stripping
      // it from the controller sidesteps that race entirely, and works the
      // same for the software keyboard too.
      TextFormField(
        controller: _callsignCtrl,
        focusNode: _callsignFocus,
        decoration: InputDecoration(
          labelText: l10n.callsignField,
          prefixIcon: const Icon(Icons.radio),
          suffixIcon: _lookupLoading
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                )
              : _lookupDone
                  ? Icon(
                      _lookupSuccess
                          ? Icons.check_circle_outline
                          : Icons.help_outline,
                      color: _lookupSuccess ? Colors.green : Colors.grey,
                      size: 20,
                    )
                  : IconButton(
                      icon: const Icon(Icons.search, size: 20),
                      tooltip: l10n.lookupSearch,
                      onPressed: () {
                        _lookupDone = false;
                        _doLookup();
                      },
                    ),
        ),
        textCapitalization: TextCapitalization.characters,
        textInputAction: TextInputAction.next,
        // The Enter chain moves focus itself (no default traversal).
        onEditingComplete: () {},
        validator: validateCallsign,
        onChanged: (v) {
          if (v.endsWith(' ')) {
            final trimmed = v.substring(0, v.length - 1);
            _callsignCtrl.value = TextEditingValue(
              text: trimmed,
              selection: TextSelection.collapsed(offset: trimmed.length),
            );
            _rstRcvdFocus.requestFocus();
            return;
          }
          if (_lookupDone) {
            setState(() {
              _lookupDone = false;
              if (_lookupSuccess) {
                // Önceki lookup'tan gelen alanları temizle
                _nameCtrl.clear();
                _qthCtrl.clear();
                _gridCtrl.clear();
                _dxccCountry = null;
                _dxccFlag = null;
                _dxccId = null;
                _lookupSuccess = false;
              }
            });
          }
          // Debounced tablet panel refresh and automatic lookup once the
          // operator pauses on a complete-looking callsign.
          _callsignPanelTimer?.cancel();
          _callsignPanelTimer = Timer(const Duration(milliseconds: 600), () {
            if (!mounted) return;
            final cs2 = v.trim().toUpperCase();
            if (cs2 != _currentCallsign) {
              setState(() => _currentCallsign = cs2);
            }
            if (!_lookupDone && isAutoLookupCallsign(cs2)) _doLookup();
          });
        },
        onFieldSubmitted: (v) {
          // Hardware-keyboard band/mode quick command (issue #48): typing
          // e.g. "20m" or "SSB" and pressing Enter changes the active
          // band/mode instead of creating a QSO, handy on compact Bluetooth
          // keyboards with no function keys. Checked before the normal
          // lookup so it can never misfire on a real callsign, every
          // callsign contains a digit, no band/mode token does.
          final band = matchBandCommand(v, kCommonBands);
          if (band != null) {
            _onBandChanged(band);
            _callsignCtrl.clear();
            return;
          }
          final mode = matchModeCommand(v, kAllModes);
          if (mode != null) {
            _onModeChanged(mode);
            _callsignCtrl.clear();
            return;
          }
          if (v.trim().isEmpty) return;
          if (!_lookupDone) _doLookup();
          _onCallsignSubmitted();
        },
      ),

      // ── /P /M hızlı suffix butonları ────────────────────────────────
      Wrap(
        spacing: 6,
        children: ['/P', '/M', '/MM', '/QRP'].map((suffix) {
          return ActionChip(
            label: Text(suffix, style: const TextStyle(fontSize: 11)),
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 0),
            visualDensity: VisualDensity.compact,
            onPressed: () {
              final current = _callsignCtrl.text.toUpperCase().trim();
              if (current.isEmpty) return;
              // Mevcut suffix varsa önce kaldır, sonra yenisini ekle
              final base = current.contains('/')
                  ? current.split('/').first
                  : current;
              final newVal = '$base$suffix';
              _callsignCtrl.text = newVal;
              _callsignCtrl.selection =
                  TextSelection.collapsed(offset: newVal.length);
              setState(() => _lookupDone = false);
            },
          );
        }).toList(),
      ),
      const SizedBox(height: 8),

      // ── POTA activation progress, logging from a park ──────────────
      if (widget.editQso == null &&
          _effectiveStation?.pota?.trim().isNotEmpty == true)
        _PotaActivationBadge(station: _effectiveStation!),

      // ── New country / band / mode, dupe ─────────────────────────────
      if (widget.editQso == null && _currentCallsign.length >= 3)
        _WorkedBeforeBadges(
          callsign: _currentCallsign,
          band: _band,
          mode: _mode,
          day: _dateTimeOn,
          dxccId: _dxccId,
        ),

      // ── Logbook özeti: bugün sayacı + son 5 QSO ────────────────────
      if (!Responsive.useTabletLayout(context))
        const _LogbookSummaryCard(),

      // ── Previous QSOs inline (phone only — tablet uses right panel) ──
      if (!Responsive.useTabletLayout(context) && _currentCallsign.length >= 3)
        _InlinePreviousQsos(callsign: _currentCallsign),

      // ── Date / Time ─────────────────────────────────────────────────
      _isLive
          ? _LiveClockTile(label: l10n.liveDateTimeLabel)
          : ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.schedule),
              title: Text(l10n.dateTimeLabel),
              subtitle:
                  Text(DateFormat('dd.MM.yyyy  HH:mm').format(_dateTimeOn)),
              trailing: const Icon(Icons.edit_outlined),
              onTap: _pickDateTime,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(4),
                side: BorderSide(color: cs.outlineVariant),
              ),
            ),
      const SizedBox(height: 12),

      // ── Band / Mode ─────────────────────────────────────────────────
      Row(children: [
        Expanded(
          child: DropdownButtonFormField<String>(
            initialValue: _band,
            decoration: InputDecoration(labelText: l10n.bandField),
            items: kCommonBands
                .map((b) => DropdownMenuItem(value: b, child: Text(b)))
                .toList(),
            onChanged: (v) => v != null ? _onBandChanged(v) : null,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: DropdownButtonFormField<String>(
            initialValue: _mode,
            decoration: InputDecoration(labelText: l10n.modeField),
            isExpanded: true,
            menuMaxHeight: 420,
            items: modesWith(_mode)
                .map((m) => DropdownMenuItem(value: m, child: Text(m)))
                .toList(),
            onChanged: (v) => v != null ? _onModeChanged(v) : null,
          ),
        ),
        if ((kSubmodes[_mode]?.isNotEmpty ?? false)) ...[
          const SizedBox(width: 12),
          Expanded(
            child: DropdownButtonFormField<String>(
              key: ValueKey('submode_$_mode'),
              initialValue: _submode,
              // Names like "OLIVIA 16/1000" are long: shorten, never overflow
              isExpanded: true,
              menuMaxHeight: 420,
              decoration: InputDecoration(labelText: context.l10n.submodeLabel),
              items: [
                const DropdownMenuItem<String>(
                    value: null, child: Text('—')),
                // A submode the QSO already has, even if the list lacks it
                if (_submode != null && !kSubmodes[_mode]!.contains(_submode))
                  DropdownMenuItem(
                      value: _submode,
                      child: Text(_submode!, overflow: TextOverflow.ellipsis)),
                ...kSubmodes[_mode]!.map(
                    (s) => DropdownMenuItem(
                        value: s,
                        child: Text(s, overflow: TextOverflow.ellipsis))),
              ],
              onChanged: (v) {
                setState(() => _submode = v);
                _memBand = _band;
                _memMode = _mode;
                _memSubmode = v;
                if (v != null) {
                  ref.read(settingsLocalDatasourceProvider).saveLastSubmode(_band, _mode, v);
                }
              },
            ),
          ),
        ],
      ]),
      const SizedBox(height: 12),

      // ── Frequency ───────────────────────────────────────────────────
      TextFormField(
        controller: _freqCtrl,
        decoration: InputDecoration(
          labelText: l10n.frequencyField,
          prefixIcon: const Icon(Icons.waves),
          suffixIcon: const RigLinkButton(),
        ),
        focusNode: _freqFocus,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textInputAction: TextInputAction.next,
        // The Enter chain moves focus itself (no default traversal).
        onEditingComplete: () {},
        onFieldSubmitted: (_) => _focusAndSelect(_rstSentFocus, _rstSentCtrl),
        validator: validateFrequency,
      ),
      const SizedBox(height: 12),

      // ── RST ─────────────────────────────────────────────────────────
      Row(children: [
        Expanded(
          child: TextFormField(
            controller: _rstSentCtrl,
            focusNode: _rstSentFocus,
            decoration: InputDecoration(labelText: l10n.rstSentField),
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.next,
            // The Enter chain moves focus itself (no default traversal).
            onEditingComplete: () {},
            onFieldSubmitted: (_) =>
                _focusAndSelect(_rstRcvdFocus, _rstRcvdCtrl),
            validator: (v) => validateRst(v, _mode),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: TextFormField(
            controller: _rstRcvdCtrl,
            focusNode: _rstRcvdFocus,
            decoration: InputDecoration(labelText: l10n.rstRcvdField),
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _afterReport(),
            validator: (v) => validateRst(v, _mode),
          ),
        ),
      ]),
      const SizedBox(height: 12),

      // ── Name / QTH ──────────────────────────────────────────────────
      Row(children: [
        Expanded(
          child: TextFormField(
            controller: _nameCtrl,
            decoration: InputDecoration(labelText: l10n.nameField),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: TextFormField(
            controller: _qthCtrl,
            decoration: InputDecoration(labelText: l10n.qthField),
          ),
        ),
      ]),
      const SizedBox(height: 12),

      // ── Grid + DXCC country ─────────────────────────────────────────
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Grid — narrower
          SizedBox(
            width: 110,
            child: TextFormField(
              controller: _gridCtrl,
              decoration: InputDecoration(
                labelText: l10n.gridField,
                hintText: 'KN41',
              ),
              textCapitalization: TextCapitalization.characters,
              validator: validateGridSquare,
            ),
          ),
          const SizedBox(width: 12),
          // DXCC country — fills remaining width
          Expanded(
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'DXCC',
                isDense: true,
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              ),
              child: _dxccCountry != null
                  ? Row(
                      children: [
                        if (_dxccFlag != null &&
                            _dxccFlag!.length <= 8)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Text(_dxccFlag!,
                                style: const TextStyle(fontSize: 16)),
                          ),
                        Expanded(
                          child: Text(
                            _dxccCountry!,
                            style: Theme.of(context).textTheme.bodyMedium,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    )
                  : Text(
                      '—',
                      style: TextStyle(
                          color: Theme.of(context)
                              .colorScheme
                              .onSurfaceVariant),
                    ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),

      // ── Comment ─────────────────────────────────────────────────────
      TextFormField(
        controller: _commentCtrl,
        decoration: InputDecoration(labelText: l10n.commentField),
        maxLines: 2,
      ),

      // ── POTA / SOTA / WWFF references of the other station ──────────
      // Always available (hunting a park from home as much as park-to-park),
      // folded away unless the active station is itself in a park, summit
      // or WWFF area, or a reference is already filled in (e.g. from a spot).
      Builder(builder: (context) {
        final effectiveStation = _effectiveStation;
        final stationHasRef = [
          effectiveStation?.pota,
          effectiveStation?.sota,
          effectiveStation?.wwff,
        ].any((r) => r?.trim().isNotEmpty == true);
        final hasRef = _potaRefs.isNotEmpty ||
            _sotaRefCtrl.text.trim().isNotEmpty ||
            _wwffRefCtrl.text.trim().isNotEmpty;
        return ExpansionTile(
          // A new key when the station gains or loses a reference of its own,
          // so switching to a park location unfolds it (initiallyExpanded is
          // only read when the tile is first built).
          key: ValueKey(stationHasRef),
          title: Text(context.l10n.qsoReferencesSection),
          leading: const Icon(Icons.park_outlined),
          initiallyExpanded: stationHasRef || hasRef,
          maintainState: true,
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 4),
          shape: const Border(),
          collapsedShape: const Border(),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ...[
              if (_potaRefs.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 48, bottom: 4),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final potaRef in _potaRefs)
                        Builder(builder: (ctx) {
                          final cs = Theme.of(ctx).colorScheme;
                          return InputChip(
                            label: Text(potaRef,
                                style: TextStyle(
                                    fontSize: 13, color: cs.onInverseSurface)),
                            onDeleted: () => _removePotaRef(potaRef),
                            deleteIconColor: cs.onInverseSurface,
                            backgroundColor: cs.inverseSurface,
                            side: BorderSide.none,
                            visualDensity: VisualDensity.compact,
                          );
                        }),
                    ],
                  ),
                ),
              PotaParkAutocomplete(
                controller: _potaInputCtrl,
                focusNode: _potaInputFocus,
                onSelected: _onPotaParkSelected,
                fieldBuilder: (context, selectHighlighted) => TextFormField(
                  controller: _potaInputCtrl,
                  focusNode: _potaInputFocus,
                  textInputAction: TextInputAction.done,
                  // Enter adds the park and stays here for another one.
                  onEditingComplete: () {},
                  decoration: InputDecoration(
                    labelText: 'POTA',
                    hintText: context.l10n.potaRefHint,
                    prefixIcon: const Icon(Icons.park_outlined, size: 20),
                  ),
                  textCapitalization: TextCapitalization.characters,
                  onFieldSubmitted: (value) {
                    final r = value.trim().toUpperCase();
                    // Enter on an empty field ends the Enter chain: save.
                    if (r.isEmpty) {
                      _submit();
                      return;
                    }
                    if (!potaRefPattern.hasMatch(r)) {
                      // A name being searched: take the top suggestion.
                      selectHighlighted();
                      return;
                    }
                    _potaInputCtrl.clear();
                    _addPotaRef(r);
                  },
                ),
              ),
              if (_potaRefs.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 48, top: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (int i = 0; i < _potaRefs.length; i++)
                        Builder(builder: (ctx) {
                          final potaRef = _potaRefs[i];
                          final cs = Theme.of(ctx).colorScheme;
                          final labelStyle = TextStyle(
                              fontSize: 12, color: cs.onSurfaceVariant);
                          if (!_potaNameCache.containsKey(potaRef)) {
                            return Row(children: [
                              Text('${i + 1}. ', style: labelStyle),
                              SizedBox(
                                width: 10,
                                height: 10,
                                child: CircularProgressIndicator(
                                    strokeWidth: 1.5,
                                    color: cs.onSurfaceVariant),
                              ),
                            ]);
                          }
                          final name = _potaNameCache[potaRef];
                          if (name == null) {
                            return Row(children: [
                              Text('${i + 1}. ', style: labelStyle),
                              SizedBox(
                                width: 10,
                                height: 10,
                                child: CircularProgressIndicator(
                                    strokeWidth: 1.5,
                                    color: cs.onSurfaceVariant),
                              ),
                            ]);
                          }
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 1),
                            child: Text(
                              '${i + 1}. ${name.isEmpty ? potaRef : name}',
                              style: TextStyle(
                                fontSize: 12,
                                color:
                                    name.isEmpty ? cs.error : cs.primary,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          );
                        }),
                    ],
                  ),
                ),
            ],
            ...[
              const SizedBox(height: 12),
              TextFormField(
                controller: _sotaRefCtrl,
                focusNode: _sotaRefFocus,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  labelText: 'SOTA',
                  hintText: 'SP/KR-001',
                  prefixIcon: Icon(Icons.terrain_outlined, size: 20),
                ),
                textCapitalization: TextCapitalization.characters,
              ),
            ],
            ...[
              const SizedBox(height: 12),
              TextFormField(
                controller: _wwffRefCtrl,
                focusNode: _wwffRefFocus,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  labelText: 'WWFF',
                  hintText: 'SPFF-0001, TAFF-0001',
                  prefixIcon: Icon(Icons.forest_outlined, size: 20),
                ),
                textCapitalization: TextCapitalization.characters,
              ),
            ],
          ],
        );
      }),
      const SizedBox(height: 12),

      // ── Station profile ─────────────────────────────────────────────
      stations.when(
        data: (list) {
          if (list.isEmpty) return const SizedBox.shrink();
          final editStationId = widget.editQso?.stationProfileId;
          final initial = _selectedStation ??
              (editStationId != null && editStationId != 0
                  ? list.where((s) => s.id == editStationId).firstOrNull
                  : null) ??
              list
                  .where((s) =>
                      s.id ==
                      ref.read(settingsProvider).activeStationProfileId)
                  .firstOrNull ??
              list.where((s) => s.isActive).firstOrNull;
          return DropdownButtonFormField<StationModel>(
            isExpanded: true,
            decoration:
                InputDecoration(labelText: l10n.stationProfileField),
            initialValue: initial,
            items: list
                .map((s) => DropdownMenuItem(
                    value: s,
                    child: Text(
                      '${s.callsign} — ${s.profileName}',
                      overflow: TextOverflow.ellipsis,
                    )))
                .toList(),
            // For this QSO only: the active station stays as it is (the
            // station chip on Home changes that, also on the server). The
            // form opens on the active station again next time.
            onChanged: (v) {
              setState(() => _selectedStation = v);
              _updateAutoSpotStatus();
            },
          );
        },
        loading: () => const SizedBox.shrink(),
        error: (_, __) => const SizedBox.shrink(),
      ),

      const SizedBox(height: 24),

      // ── Auto-spot status banner ──────────────────────────────────────
      _buildAutoSpotBanner(context),

      FilledButton.icon(
        onPressed: _isSaving ? null : _submit,
        icon: _isSaving
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.save),
        label: Text(l10n.saveQsoBtn),
      ),
      const SizedBox(height: 16),
    ];
  }
}

// ── Mode toggle ───────────────────────────────────────────────────────────────

class _ModeToggle extends StatelessWidget {
  final bool isLive;
  final String liveLabel;
  final String historicalLabel;
  final ValueChanged<bool> onChanged;

  const _ModeToggle({
    required this.isLive,
    required this.liveLabel,
    required this.historicalLabel,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: _ToggleBtn(
            label: liveLabel,
            icon: Icons.radio_button_checked,
            active: isLive,
            activeColor: Colors.green,
            onTap: () => onChanged(true),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _ToggleBtn(
            label: historicalLabel,
            icon: Icons.history,
            active: !isLive,
            activeColor: cs.primary,
            onTap: () => onChanged(false),
          ),
        ),
      ],
    );
  }
}

class _ToggleBtn extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool active;
  final Color activeColor;
  final VoidCallback onTap;

  const _ToggleBtn({
    required this.label,
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: active
              ? activeColor.withValues(alpha: 0.15)
              : cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: active
                ? activeColor.withValues(alpha: 0.7)
                : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon,
                size: 16, color: active ? activeColor : cs.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontWeight: active ? FontWeight.bold : FontWeight.normal,
                color: active ? activeColor : cs.onSurfaceVariant,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Live UTC clock tile ───────────────────────────────────────────────────────
// Kendi timer'ıyla tik atar — saati form state'inde tutmak tüm formu
// saniyede bir yeniden çiziyordu.

class _LiveClockTile extends StatefulWidget {
  final String label;

  const _LiveClockTile({required this.label});

  @override
  State<_LiveClockTile> createState() => _LiveClockTileState();
}

class _LiveClockTileState extends State<_LiveClockTile> {
  Timer? _timer;
  DateTime _now = DateTime.now().toUtc();

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now().toUtc());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.green.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.green.withValues(alpha: 0.4)),
      ),
      child: Row(children: [
        const Icon(Icons.circle, color: Colors.green, size: 10),
        const SizedBox(width: 10),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.label,
                style: TextStyle(fontSize: 11, color: cs.secondary)),
            Text(
              DateFormat('dd.MM.yyyy   HH:mm:ss').format(_now),
              style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                  fontFeatures: [FontFeature.tabularFigures()]),
            ),
          ],
        ),
      ]),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// TABLET INFO PANEL
// ═══════════════════════════════════════════════════════════════════════════════

class _TabletInfoPanel extends ConsumerWidget {
  final String callsign;
  const _TabletInfoPanel({required this.callsign});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final theme = Theme.of(context);

    if (callsign.length < 3) {
      return ListView(
        padding: EdgeInsets.fromLTRB(
            12, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: [
          // ── Placeholder ──────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.only(top: 24, bottom: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.person_search_outlined,
                    size: 72, color: cs.outlineVariant),
                const SizedBox(height: 20),
                Text(context.l10n.counterStation,
                    style: theme.textTheme.titleMedium
                        ?.copyWith(color: cs.onSurfaceVariant)),
                const SizedBox(height: 8),
                Text(
                  context.l10n.counterStationHint,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),

          // ── Son QSO'lar ──────────────────────────────────────────
          const _LogbookSummaryCard(),
        ],
      );
    }

    final lookupAsync = ref.watch(callsignInfoProvider(callsign));
    final previousAsync = ref.watch(previousQsosByCallsignProvider(callsign));

    return ListView(
      padding: EdgeInsets.fromLTRB(
          12, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
      children: [
        // ── Callsign header ──────────────────────────────────────────
        Row(children: [
          Icon(Icons.radio, size: 16, color: cs.primary),
          const SizedBox(width: 6),
          Text(
            callsign,
            style: theme.textTheme.titleLarge?.copyWith(
              fontFamily: 'monospace',
              fontWeight: FontWeight.bold,
              color: cs.primary,
              letterSpacing: 1.5,
            ),
          ),
        ]),
        const SizedBox(height: 12),

        // ── QRZ info ────────────────────────────────────────────────
        lookupAsync.when(
          loading: () => const LinearProgressIndicator(minHeight: 2),
          error: (_, __) => const SizedBox.shrink(),
          data: (info) => Column(
            children: [
              _QrzInfoCard(info: info),
              const SizedBox(height: 12),
              _QsoMapCard(info: info),
            ],
          ),
        ),

        const SizedBox(height: 12),

        // ── Son QSO'lar ──────────────────────────────────────────────
        const _LogbookSummaryCard(),

        const SizedBox(height: 12),

        // ── Previous QSOs with this callsign ────────────────────────
        previousAsync.when(
          loading: () => const SizedBox.shrink(),
          error: (_, __) => const SizedBox.shrink(),
          data: (qsos) =>
              qsos.isEmpty ? const SizedBox.shrink() : _PreviousQsosCard(qsos: qsos),
        ),
      ],
    );
  }
}

// ── QSO map card (tablet) ────────────────────────────────────────────────────

LatLng? _maidenheadToLatLng(String grid) {
  try {
    final g = grid.toUpperCase();
    if (g.length < 4) return null;
    double lon = (g.codeUnitAt(0) - 65) * 20.0 - 180.0
               + (g.codeUnitAt(2) - 48) * 2.0;
    double lat = (g.codeUnitAt(1) - 65) * 10.0 - 90.0
               + (g.codeUnitAt(3) - 48) * 1.0;
    if (g.length >= 6) {
      lon += (g.codeUnitAt(4) - 65) / 12.0 + 1.0 / 24.0;
      lat += (g.codeUnitAt(5) - 65) / 24.0 + 1.0 / 48.0;
    } else {
      lon += 1.0;
      lat += 0.5;
    }
    if (lat < -90 || lat > 90 || lon < -180 || lon > 180) return null;
    return LatLng(lat, lon);
  } catch (_) {
    return null;
  }
}


class _QsoMapCard extends ConsumerWidget {
  final CallsignLookupModel info;
  const _QsoMapCard({required this.info});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final settings = ref.watch(settingsProvider);
    final stations = ref.watch(stationProvider).valueOrNull ?? [];

    StationModel? myStation;
    try {
      myStation = stations.firstWhere(
          (s) => s.id == settings.activeStationProfileId);
    } catch (_) {
      myStation = stations.isNotEmpty ? stations.first : null;
    }
    final myGrid = myStation?.gridSquare;
    final remoteGrid = info.gridSquare;

    if (myGrid == null || myGrid.length < 4) return const SizedBox.shrink();
    if (remoteGrid == null || remoteGrid.length < 4) return const SizedBox.shrink();

    final myPos     = _maidenheadToLatLng(myGrid);
    final remotePos = _maidenheadToLatLng(remoteGrid);
    if (myPos == null || remotePos == null) return const SizedBox.shrink();

    final distKm = const Distance().as(LengthUnit.Kilometer, myPos, remotePos);
    final bounds = LatLngBounds.fromPoints([myPos, remotePos]);

    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          SizedBox(
            height: 240,
            child: FlutterMap(
              options: MapOptions(
                initialCameraFit: CameraFit.bounds(
                  bounds: bounds,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 20, vertical: 24),
                ),
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.none,
                ),
              ),
              children: [
                TileLayer(
                  urlTemplate:
                      'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.wavelog_mobile',
                ),
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: [myPos, remotePos],
                      color: Colors.red.withValues(alpha: 0.85),
                      strokeWidth: 2.0,
                    ),
                  ],
                ),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: myPos,
                      width: 22,
                      height: 22,
                      child: const Icon(Icons.star,
                          color: Colors.amber, size: 22),
                    ),
                    Marker(
                      point: remotePos,
                      width: 14,
                      height: 14,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.red,
                          shape: BoxShape.circle,
                          border:
                              Border.all(color: Colors.white, width: 2),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(children: [
              Icon(Icons.straighten, size: 14, color: cs.primary),
              const SizedBox(width: 4),
              Text(
                '${distKm.round()} km',
                style: TextStyle(
                    fontWeight: FontWeight.bold, color: cs.primary),
              ),
              const SizedBox(width: 12),
              Icon(Icons.grid_on, size: 13, color: cs.onSurfaceVariant),
              const SizedBox(width: 4),
              Text(remoteGrid,
                  style: TextStyle(
                      fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
        ],
      ),
    );
  }
}

// ── QRZ compact info card ─────────────────────────────────────────────────────

class _QrzInfoCard extends StatelessWidget {
  final CallsignLookupModel info;
  const _QrzInfoCard({required this.info});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final theme = Theme.of(context);

    final hasPhoto = info.imageUrl != null && info.imageUrl!.isNotEmpty;
    final hasBasicInfo = info.name != null || info.country != null;
    final hasChips = info.dxcc != null ||
        info.gridSquare != null ||
        info.cqZone != null ||
        info.ituZone != null ||
        info.continent != null;
    final hasQsl = info.lotwMember || info.eqslMember || info.buqslMember;

    if (!hasBasicInfo && !hasPhoto && !hasChips && !hasQsl) {
      return const SizedBox.shrink();
    }

    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header row: photo + name/country ──────────────────────
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasPhoto) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: CachedNetworkImage(
                      imageUrl: info.imageUrl!,
                      width: 64,
                      height: 64,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => _photoPlaceholder(cs),
                      errorWidget: (_, __, ___) => _photoPlaceholder(cs),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (info.name != null)
                        Text(
                          info.name!,
                          style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600),
                        ),
                      if (info.qth != null || info.country != null) ...[
                        const SizedBox(height: 2),
                        Row(children: [
                          if (info.flag != null && info.flag!.isNotEmpty) ...[
                            Text(info.flag!,
                                style: const TextStyle(fontSize: 14)),
                            const SizedBox(width: 4),
                          ],
                          Expanded(
                            child: Text(
                              [info.qth, info.country]
                                  .whereType<String>()
                                  .join(', '),
                              style: TextStyle(
                                  fontSize: 12, color: cs.onSurfaceVariant),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ]),
                      ],
                      if (info.workedBefore) ...[
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.green.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: Colors.green.withValues(alpha: 0.4)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.check_circle_outline,
                                  size: 12, color: Colors.green),
                              const SizedBox(width: 4),
                              Text(context.l10n.workedBefore,
                                  style: const TextStyle(
                                      fontSize: 11,
                                      color: Colors.green,
                                      fontWeight: FontWeight.w600)),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),

            // ── Info chips ─────────────────────────────────────────────
            if (hasChips) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (info.dxcc != null)
                    _InfoChip('DXCC', info.dxcc!, cs),
                  if (info.gridSquare != null)
                    _InfoChip('Grid', info.gridSquare!, cs),
                  if (info.cqZone != null)
                    _InfoChip('CQ', info.cqZone!, cs),
                  if (info.ituZone != null)
                    _InfoChip('ITU', info.ituZone!, cs),
                  if (info.continent != null)
                    _InfoChip(context.l10n.continent, info.continent!, cs),
                ],
              ),
            ],

            // ── QSL badges ─────────────────────────────────────────────
            if (hasQsl) ...[
              const SizedBox(height: 10),
              const Divider(height: 1),
              const SizedBox(height: 8),
              Row(children: [
                Icon(Icons.mail_outline, size: 13, color: cs.secondary),
                const SizedBox(width: 4),
                Text('QSL',
                    style: TextStyle(
                        fontSize: 12,
                        color: cs.secondary,
                        fontWeight: FontWeight.w500)),
                const SizedBox(width: 8),
                if (info.lotwMember) const _QslBadge('LoTW', Colors.blue),
                if (info.lotwMember) const SizedBox(width: 4),
                if (info.eqslMember) const _QslBadge('eQSL', Colors.orange),
                if (info.eqslMember) const SizedBox(width: 4),
                if (info.buqslMember) _QslBadge(context.l10n.bureau, Colors.purple),
              ]),
            ],

            // ── Address ────────────────────────────────────────────────
            if (info.addr1 != null) ...[
              const SizedBox(height: 6),
              Text(
                info.addr1!,
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                overflow: TextOverflow.ellipsis,
              ),
            ],

            // ── Email ──────────────────────────────────────────────────
            if (info.email != null) ...[
              const SizedBox(height: 4),
              Row(children: [
                Icon(Icons.email_outlined, size: 12, color: cs.primary),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    info.email!,
                    style: TextStyle(
                        fontSize: 11,
                        color: cs.primary,
                        decoration: TextDecoration.underline),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _photoPlaceholder(ColorScheme cs) => Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(Icons.person, size: 32, color: cs.onSurfaceVariant),
      );
}

class _InfoChip extends StatelessWidget {
  final String label;
  final String value;
  final ColorScheme cs;
  const _InfoChip(this.label, this.value, this.cs);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: RichText(
        text: TextSpan(children: [
          TextSpan(
              text: '$label ',
              style: TextStyle(
                  fontSize: 10,
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w400)),
          TextSpan(
              text: value,
              style: TextStyle(
                  fontSize: 11,
                  color: cs.onSurface,
                  fontWeight: FontWeight.bold)),
        ]),
      ),
    );
  }
}

class _QslBadge extends StatelessWidget {
  final String label;
  final Color color;
  const _QslBadge(this.label, this.color);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 10, color: color, fontWeight: FontWeight.w700)),
    );
  }
}

// ── Previous QSOs card ────────────────────────────────────────────────────────

class _PreviousQsosCard extends StatelessWidget {
  final List<QsoModel> qsos;
  const _PreviousQsosCard({required this.qsos});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final displayed = qsos.take(15).toList();

    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.history, size: 15, color: cs.primary),
              const SizedBox(width: 6),
              Text(
                context.l10n.previousQsosCount(qsos.length),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                  color: cs.primary,
                ),
              ),
            ]),
            const Divider(height: 14),
            ...displayed.map((q) => _QsoHistoryRow(qso: q, cs: cs)),
            if (qsos.length > 15)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  context.l10n.morePreviousQsos(qsos.length - 15),
                  style:
                      TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _QsoHistoryRow extends StatelessWidget {
  final QsoModel qso;
  final ColorScheme cs;
  const _QsoHistoryRow({required this.qso, required this.cs});

  @override
  Widget build(BuildContext context) {
    final date = DateFormat('dd.MM.yyyy').format(qso.dateTimeOn.toLocal());
    final time = DateFormat('HH:mm').format(qso.dateTimeOn.toUtc());

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(Icons.radio_button_unchecked, size: 8, color: cs.primary),
          const SizedBox(width: 8),
          // Date + time
          SizedBox(
            width: 90,
            child: Text(
              '$date\n$time UTC',
              style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
            ),
          ),
          const SizedBox(width: 6),
          // Band badge
          _HistoryBadge(
              qso.band, cs.primaryContainer, cs.onPrimaryContainer),
          const SizedBox(width: 4),
          // Mode badge
          _HistoryBadge(
              qso.mode, cs.tertiaryContainer, cs.onTertiaryContainer),
          const SizedBox(width: 6),
          // RST
          if (qso.rstSent.isNotEmpty)
            Text(
              qso.rstSent,
              style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
            ),
          // Sync indicator
          const Spacer(),
          if (!qso.synced)
            Icon(Icons.cloud_off, size: 12, color: Colors.orange.shade300),
        ],
      ),
    );
  }
}

class _HistoryBadge extends StatelessWidget {
  final String label;
  final Color bg;
  final Color fg;
  const _HistoryBadge(this.label, this.bg, this.fg);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: fg),
      ),
    );
  }
}

// ── Inline previous QSOs (phone layout only) ──────────────────────────────────

/// Logging from a park: how many QSOs it has today (UTC) toward the
/// [kPotaActivationQsos] a valid activation needs, one chip per park.
class _PotaActivationBadge extends ConsumerWidget {
  final StationModel station;
  const _PotaActivationBadge({required this.station});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final log = ref.watch(qsoProvider).valueOrNull;
    if (log == null) return const SizedBox.shrink();
    final stationPotaRefs = <int, String>{
      for (final s in ref.watch(stationProvider).valueOrNull ?? <StationModel>[])
        if (s.pota?.trim().isNotEmpty == true) s.id: s.pota!,
      station.id: station.pota!,
    };
    final now = DateTime.now().toUtc();
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        for (final park in potaRefsOf(station.pota))
          Builder(builder: (context) {
            final n = potaActivationCount(
                log: log,
                park: park,
                stationPotaRefs: stationPotaRefs,
                day: now);
            final done = n >= kPotaActivationQsos;
            final cs = Theme.of(context).colorScheme;
            final fg = done ? Colors.white : cs.onSecondaryContainer;
            return Chip(
              avatar: Icon(done ? Icons.check_circle : Icons.park,
                  size: 16, color: fg),
              label: Text(
                  done
                      ? l10n.potaActivationDone(park, n)
                      : l10n.potaActivationProgress(
                          park, n, kPotaActivationQsos),
                  style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
              backgroundColor:
                  done ? Colors.green.shade700 : cs.secondaryContainer,
              side: BorderSide.none,
              visualDensity: VisualDensity.compact,
            );
          }),
      ]),
    );
  }
}

/// Chips under the callsign: a new DXCC entity, a new band or mode for it,
/// or a dupe (same call, band and mode already logged today), checked
/// against the QSOs in scope (see worked_before.dart).
class _WorkedBeforeBadges extends ConsumerWidget {
  final String callsign;
  final String band;
  final String mode;
  final DateTime day;
  final String? dxccId;

  const _WorkedBeforeBadges({
    required this.callsign,
    required this.band,
    required this.mode,
    required this.day,
    this.dxccId,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final log = ref.watch(scopedQsoProvider).valueOrNull;
    if (log == null) return const SizedBox.shrink();
    final matcher = ref.watch(dxccMatcherProvider).valueOrNull;
    final s = workedStatus(
      log: log,
      index: ref.watch(workedIndexProvider).valueOrNull,
      callsign: callsign,
      entity: dxccEntityOf(callsign, dxccId, matcher),
      band: band,
      mode: mode,
      day: day,
    );
    if (s.isEmpty) return const SizedBox.shrink();

    final l10n = context.l10n;
    final cs = Theme.of(context).colorScheme;
    Widget chip(IconData icon, String label, Color bg, Color fg) => Chip(
          avatar: Icon(icon, size: 16, color: fg),
          label: Text(label,
              style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
          backgroundColor: bg,
          side: BorderSide.none,
          visualDensity: VisualDensity.compact,
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        if (s.dupe)
          chip(Icons.warning_amber_rounded, l10n.workedDupe(band, mode),
              Colors.orange.shade700, Colors.white),
        if (s.newCountry)
          chip(Icons.public, l10n.workedNewCountry, Colors.green.shade700,
              Colors.white),
        if (s.newBand)
          chip(Icons.waves, l10n.workedNewBand(band), cs.primaryContainer,
              cs.onPrimaryContainer),
        if (s.newMode)
          chip(Icons.tune, l10n.workedNewMode(mode), cs.primaryContainer,
              cs.onPrimaryContainer),
      ]),
    );
  }
}

class _InlinePreviousQsos extends ConsumerWidget {
  final String callsign;
  const _InlinePreviousQsos({required this.callsign});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(previousQsosByCallsignProvider(callsign));
    return async.when(
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
      data: (qsos) {
        if (qsos.isEmpty) return const SizedBox.shrink();
        final displayed = qsos.take(5).toList();
        final cs = Theme.of(context).colorScheme;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Card(
            margin: EdgeInsets.zero,
            color: cs.surfaceContainerLow,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10)),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(Icons.history, size: 14, color: cs.primary),
                    const SizedBox(width: 6),
                    Text(
                      context.l10n.previousQsosWithCallsign(callsign),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: cs.primary,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      context.l10n.totalQsos(qsos.length),
                      style:
                          TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                    ),
                  ]),
                  const Divider(height: 10),
                  ...displayed.map((q) => _InlineQsoRow(qso: q, cs: cs)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _InlineQsoRow extends StatelessWidget {
  final QsoModel qso;
  final ColorScheme cs;
  const _InlineQsoRow({required this.qso, required this.cs});

  @override
  Widget build(BuildContext context) {
    final dateStr =
        DateFormat('dd.MM.yy HH:mm').format(qso.dateTimeOn.toUtc());
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(Icons.radio_button_unchecked, size: 7, color: cs.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$dateStr UTC',
              style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
            ),
          ),
          _HistoryBadge(qso.band, cs.primaryContainer, cs.onPrimaryContainer),
          const SizedBox(width: 4),
          _HistoryBadge(
              qso.mode, cs.tertiaryContainer, cs.onTertiaryContainer),
          if (qso.freqMhz != null) ...[
            const SizedBox(width: 6),
            Text(
              qso.freqMhz!.toStringAsFixed(3),
              style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
            ),
          ],
          if (qso.rstSent.isNotEmpty) ...[
            const SizedBox(width: 6),
            Text(
              qso.rstSent,
              style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

// ── Logbook özeti kartı (telefon düzeni) ──────────────────────────────────────
// Bugünün yerel QSO sayısını ve son 5 QSO'yu gösterir (çağrı işaretinden bağımsız).

class _LogbookSummaryCard extends ConsumerWidget {
  const _LogbookSummaryCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final async = ref.watch(logbookSummaryProvider);
    return async.when(
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
      data: (summary) {
        final todayCount = summary.todayCount;
        final last5 = summary.last5;
        if (last5.isEmpty && todayCount == 0) return const SizedBox.shrink();
        final cs = Theme.of(context).colorScheme;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Card(
            margin: EdgeInsets.zero,
            color: cs.surfaceContainerLow,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Başlık satırı ──────────────────────────────────────
                  Row(children: [
                    Icon(Icons.list_alt, size: 14, color: cs.primary),
                    const SizedBox(width: 6),
                    Text(
                      l.logbookSummaryTitle,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: cs.primary),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: cs.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        l.todayQsoCount(todayCount),
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: cs.onPrimaryContainer),
                      ),
                    ),
                  ]),
                  if (last5.isNotEmpty) ...[
                    const Divider(height: 8),
                    // ── Sütun başlıkları ──────────────────────────────────
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(children: [
                        Expanded(
                          flex: 24,
                          child: Text(l.colDateTime,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 10,
                                  color: cs.onSurfaceVariant)),
                        ),
                        Expanded(
                          flex: 28,
                          child: Text('QSO',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 10,
                                  color: cs.onSurfaceVariant)),
                        ),
                        Expanded(
                          flex: 12,
                          child: Text('Mod',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 10,
                                  color: cs.onSurfaceVariant)),
                        ),
                        Expanded(
                          flex: 12,
                          child: Text(l.colRstSent,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 10,
                                  color: cs.onSurfaceVariant)),
                        ),
                        Expanded(
                          flex: 12,
                          child: Text(l.colRstRcvd,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 10,
                                  color: cs.onSurfaceVariant)),
                        ),
                        Expanded(
                          flex: 12,
                          child: Text('Band',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                  fontSize: 10,
                                  color: cs.onSurfaceVariant)),
                        ),
                      ]),
                    ),
                    ...last5.map((q) => _LogbookRow(qso: q, cs: cs)),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _LogbookRow extends StatelessWidget {
  final QsoModel qso;
  final ColorScheme cs;
  const _LogbookRow({required this.qso, required this.cs});

  @override
  Widget build(BuildContext context) {
    final dt = qso.dateTimeOn.toUtc();
    final dateStr = DateFormat('dd/MM/yy HH:mm').format(dt);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          // Tarih/Saat
          Expanded(
            flex: 24,
            child: Text(
              dateStr,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 10,
                  fontFamily: 'monospace',
                  color: cs.onSurfaceVariant),
            ),
          ),
          // QSO (çağrı işareti)
          Expanded(
            flex: 28,
            child: Text(
              qso.callsign,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                  color: cs.primary),
            ),
          ),
          // Mod
          Expanded(
            flex: 12,
            child: Text(
              qso.mode,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: cs.onSurface),
            ),
          ),
          // RST (G) — gönderilen
          Expanded(
            flex: 12,
            child: Text(
              qso.rstSent,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 10,
                  fontFamily: 'monospace',
                  color: cs.onSurface),
            ),
          ),
          // RST (A) — alınan
          Expanded(
            flex: 12,
            child: Text(
              qso.rstRcvd,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 10,
                  fontFamily: 'monospace',
                  color: cs.onSurface),
            ),
          ),
          // Band
          Expanded(
            flex: 12,
            child: Text(
              qso.band,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                  fontSize: 10,
                  color: cs.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
