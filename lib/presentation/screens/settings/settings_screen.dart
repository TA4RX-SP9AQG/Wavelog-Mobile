import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/constants/api_endpoints.dart';
import '../../../core/constants/band_mode_data.dart';
import '../../../core/utils/error_l10n.dart';
import '../../../core/utils/l10n_extension.dart';
import '../../../core/utils/validators.dart';
import '../../../data/datasources/remote/wavelog_remote_datasource.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../../providers/dio_provider.dart';
import '../../../providers/qso_provider.dart';
import '../../../providers/remote_datasource_provider.dart';
import '../../../providers/rig_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../providers/station_provider.dart';
import '../../../providers/statistics_provider.dart';
import '../rig/rig_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _urlCtrl;
  late TextEditingController _keyCtrl;
  bool _keyObscure = true;
  bool _testing = false;
  String? _testResult;
  bool _testSuccess = false;
  List<_ScopeCheck>? _scopeChecks;

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _urlCtrl = TextEditingController(text: s.serverUrl);
    _keyCtrl = TextEditingController(text: s.apiKey);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  Future<void> _save({bool navigate = true}) async {
    if (!_formKey.currentState!.validate()) return;
    // Unlike server_setup_screen (first-time setup), this save path never
    // normalized the URL before persisting it — a value pasted with a
    // trailing path (e.g. copied from the browser while on some
    // non-API Wavelog page) was stored as-is, then doubled up when
    // ApiEndpoints appended its own "/index.php/api/v2/..." on every
    // request, breaking every call made with the saved settings.
    final cleanUrl = normalizeServerUrl(_urlCtrl.text.trim());
    await ref.read(settingsProvider.notifier).updateServerUrl(cleanUrl);
    if (mounted && cleanUrl != _urlCtrl.text) {
      _urlCtrl.text = cleanUrl;
    }
    await ref.read(settingsProvider.notifier).updateApiKey(_keyCtrl.text);
    // Force data providers to reload with the new token immediately.
    ref.invalidate(stationProvider);
    ref.invalidate(qsoProvider);
    ref.invalidate(statisticsProvider);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.l10n.success),
        backgroundColor: Colors.green,
        duration: const Duration(seconds: 1),
      ),
    );
    if (navigate) {
      final settings = ref.read(settingsProvider);
      if (settings.isLoggedIn) {
        context.go('/home');
      } else {
        context.go('/login');
      }
    }
  }

  Future<void> _testConnection() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = context.l10n;
    await _save(navigate: false);

    setState(() {
      _testing = true;
      _testResult = null;
      _testSuccess = false;
      _scopeChecks = null;
    });

    final url = _urlCtrl.text.trim();
    final key = _keyCtrl.text.trim();

    final allowInsecureSsl = ref.read(settingsProvider).allowInsecureSsl;
    final repo = ref.read(settingsRepositoryProvider);
    final remote = WavelogRemoteDatasource(
      dio: buildWavelogDio(url,
          bearerToken: key, allowInsecureSsl: allowInsecureSsl),
    );

    ConnectionTestResult result;
    try {
      result = await repo.testConnection(remote);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testSuccess = false;
        _testResult = localizeError(context, e);
      });
      return;
    }

    if (!mounted) return;
    ref.invalidate(stationProvider);
    ref.invalidate(qsoProvider);
    ref.invalidate(statisticsProvider);
    try {
      final stations = await ref.read(stationProvider.future);
      if (stations.isNotEmpty && mounted) {
        final current = ref.read(settingsProvider).activeStationProfileId;
        final active = stations.where((s) => s.id == current).firstOrNull
            ?? stations.where((s) => s.isActive).firstOrNull
            ?? stations.first;
        await ref.read(settingsProvider.notifier).setActiveStation(active);
      }
    } catch (_) {}

    if (!mounted) return;

    final checks = [
      _ScopeCheck(label: l10n.scopeTestStation),
      _ScopeCheck(label: l10n.scopeTestLogbook),
      _ScopeCheck(label: l10n.scopeTestQso),
      _ScopeCheck(label: l10n.scopeTestContest),
      _ScopeCheck(label: l10n.scopeTestConfirmation),
      _ScopeCheck(label: l10n.scopeTestStatistics),
      _ScopeCheck(label: l10n.scopeTestLookup),
    ];

    setState(() {
      _testing = false;
      _testSuccess = true;
      final label = result.message ?? l10n.connectionSuccess;
      _testResult = result.totalQsos != null
          ? '$label — ${result.totalQsos} QSO'
          : label;
      _scopeChecks = checks;
    });

    final testDio = buildWavelogDio(url,
        bearerToken: key, allowInsecureSsl: allowInsecureSsl);
    final endpoints = [
      (ApiEndpoints.station, null),
      (ApiEndpoints.logbook, null),
      (ApiEndpoints.qso, <String, dynamic>{'limit': 1, 'page': 1}),
      (ApiEndpoints.contest, null),
      (ApiEndpoints.confirmation, <String, dynamic>{'limit': 1, 'page': 1}),
      (ApiEndpoints.statistics, null),
      (ApiEndpoints.lookup, <String, dynamic>{'callsign': 'CQ0TEST'}),
    ];

    for (int i = 0; i < endpoints.length; i++) {
      final (path, params) = endpoints[i];
      final ok = await _probeEndpoint(testDio, path, params);
      if (!mounted) return;
      setState(() => checks[i].ok = ok);
    }
  }

  Future<bool> _probeEndpoint(Dio dio, String path,
      [Map<String, dynamic>? params]) async {
    try {
      await dio.get(path, queryParameters: params);
      return true;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      return code != null && code < 400;
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final settings = ref.watch(settingsProvider);
    final stations = ref.watch(stationProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settingsTitle),
        actions: [
          TextButton(onPressed: _save, child: Text(l10n.save)),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // Connection section
            _sectionHeader(l10n.connectionSection),
            TextFormField(
              controller: _urlCtrl,
              decoration: InputDecoration(
                labelText: '${l10n.serverUrlLabel} *',
                hintText: l10n.serverUrlHint,
                prefixIcon: const Icon(Icons.link),
              ),
              keyboardType: TextInputType.url,
              autocorrect: false,
              validator: validateServerUrl,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _keyCtrl,
              decoration: InputDecoration(
                labelText: '${l10n.apiKeyLabel} *',
                prefixIcon: const Icon(Icons.key),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(_keyObscure
                          ? Icons.visibility_off
                          : Icons.visibility),
                      onPressed: () =>
                          setState(() => _keyObscure = !_keyObscure),
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy),
                      onPressed: () {
                        Clipboard.setData(
                            ClipboardData(text: _keyCtrl.text));
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(l10n.apiKeyCopied)),
                        );
                      },
                    ),
                  ],
                ),
              ),
              obscureText: _keyObscure,
              validator: validateApiKey,
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => context.push('/api-scope-guide'),
                icon: const Icon(Icons.help_outline, size: 16),
                label: Text(l10n.apiScopeGuideBtn,
                    style: const TextStyle(fontSize: 13)),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ),
            const SizedBox(height: 4),

            // SSL options
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: Icon(
                Icons.security,
                color: settings.allowInsecureSsl
                    ? Theme.of(context).colorScheme.error
                    : null,
              ),
              title: Text(l10n.allowInsecureSsl),
              subtitle: Text(l10n.allowInsecureSslHint),
              value: settings.allowInsecureSsl,
              onChanged: (v) =>
                  ref.read(settingsProvider.notifier).setAllowInsecureSsl(v),
            ),

            // Test connection
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _testing ? null : _testConnection,
                    icon: _testing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.wifi_find),
                    label: Text(_testing
                        ? l10n.testingConnection
                        : l10n.testConnection),
                  ),
                ),
              ],
            ),
            if (_testResult != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    Icon(
                      _testSuccess ? Icons.check_circle : Icons.error,
                      color: _testSuccess ? Colors.green : Colors.red,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _testResult!,
                        style: TextStyle(
                          color: _testSuccess ? Colors.green : Colors.red,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (_scopeChecks != null)
              _ScopeResultsGrid(checks: _scopeChecks!),

            const SizedBox(height: 24),

            // Logged-in account
            if (settings.isLoggedIn) ...[
              _sectionHeader(l10n.sessionSection),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.account_circle),
                title: Text(settings.activeStationCallsign ?? l10n.loggedIn),
                subtitle: Text(
                    settings.activeStationName ?? settings.activeProfileId ?? ''),
                trailing: TextButton.icon(
                  icon: const Icon(Icons.logout, size: 16),
                  label: Text(l10n.logoutBtn),
                  style: TextButton.styleFrom(foregroundColor: Colors.red),
                  onPressed: () async {
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (dialogCtx) => AlertDialog(
                        title: Text(l10n.logoutTitle),
                        content: Text(l10n.logoutConfirm),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialogCtx, false),
                            child: Text(l10n.cancel),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(dialogCtx, true),
                            child: Text(l10n.logoutBtn),
                          ),
                        ],
                      ),
                    );
                    if (confirm == true && context.mounted) {
                      await ref.read(settingsProvider.notifier).logout();
                      if (context.mounted) context.go('/login');
                    }
                  },
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => context.push('/login'),
                icon: const Icon(Icons.switch_account_outlined, size: 16),
                label: Text(l10n.switchAccountBtn),
              ),
              const SizedBox(height: 16),
            ],

            // Active station
            _sectionHeader(l10n.activeStationSection),
            stations.when(
              data: (list) {
                if (list.isEmpty) {
                  return OutlinedButton.icon(
                    onPressed: () async {
                      final url = Uri.parse(
                          '${ref.read(settingsProvider).serverUrl}/index.php/station');
                      if (await canLaunchUrl(url)) {
                        await launchUrl(url,
                            mode: LaunchMode.externalApplication);
                      }
                    },
                    icon: const Icon(Icons.open_in_browser),
                    label: Text(l10n.addStationWeb),
                  );
                }
                return Column(
                  children: [
                    if (settings.activeStationCallsign != null)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.cell_tower),
                        title: Text(settings.activeStationCallsign!),
                        subtitle: Text(settings.activeStationName ?? ''),
                        trailing: TextButton(
                          onPressed: () => context.push('/station-picker'),
                          child: Text(l10n.change),
                        ),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: () => context.push('/station-picker'),
                        icon: const Icon(Icons.cell_tower),
                        label: Text(l10n.selectStationBtn),
                      ),
                  ],
                );
              },
              loading: () => const LinearProgressIndicator(),
              error: (_, __) => const SizedBox.shrink(),
            ),

            const SizedBox(height: 24),

            // Defaults section
            _sectionHeader(l10n.defaultsSection),
            DropdownButtonFormField<String>(
              initialValue: settings.defaultMode,
              decoration: InputDecoration(labelText: l10n.defaultMode),
              items: modesWith(settings.defaultMode)
                  .map((m) => DropdownMenuItem(value: m, child: Text(m)))
                  .toList(),
              onChanged: (v) {
                if (v != null) {
                  ref.read(settingsProvider.notifier).setDefaultMode(v);
                }
              },
            ),

            const SizedBox(height: 24),

            // Radio CAT link
            _sectionHeader(l10n.rigSection),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.settings_input_antenna),
              title: Text(l10n.rigScreenTitle),
              subtitle: Text(
                ref.watch(rigProvider).status == RigStatus.connected
                    ? l10n.rigStatusConnected(
                        ref.watch(rigProvider).device?.name ?? '')
                    : l10n.rigTileSubtitle,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const RigScreen()),
              ),
            ),

            const SizedBox(height: 24),

            // App settings
            _sectionHeader(l10n.appSection),
            _ThemeCard(
              isDark: settings.darkTheme,
              onChanged: (v) =>
                  ref.read(settingsProvider.notifier).setDarkTheme(v),
            ),
            const SizedBox(height: 4),
            _NavStyleCard(
              useModern: settings.useModernNav,
              onChanged: (v) =>
                  ref.read(settingsProvider.notifier).setNavStyle(modern: v),
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              title: Text(l10n.offlineMode),
              subtitle: Text(l10n.offlineModeHint),
              value: settings.offlineModeEnabled,
              onChanged: (v) =>
                  ref.read(settingsProvider.notifier).setOfflineMode(v),
            ),
            SwitchListTile(
              title: Text(l10n.openAddQsoOnStart),
              subtitle: Text(l10n.openAddQsoOnStartHint),
              secondary: const Icon(Icons.add_circle_outline),
              value: settings.openAddQsoOnStart,
              onChanged: (v) =>
                  ref.read(settingsProvider.notifier).setOpenAddQsoOnStart(v),
            ),
            SwitchListTile(
              title: Text(l10n.keepScreenOnWhileLogging),
              subtitle: Text(l10n.keepScreenOnWhileLoggingHint),
              secondary: const Icon(Icons.light_mode_outlined),
              value: settings.keepScreenOnWhileLogging,
              onChanged: (v) => ref
                  .read(settingsProvider.notifier)
                  .setKeepScreenOnWhileLogging(v),
            ),
            SwitchListTile(
              title: Text(l10n.potaAutoSpot),
              subtitle: Text(l10n.potaAutoSpotHint),
              secondary: const Icon(Icons.wifi_tethering),
              value: settings.potaAutoSpotEnabled,
              onChanged: (v) =>
                  ref.read(settingsProvider.notifier).setPotaAutoSpot(v),
            ),
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: Text(l10n.spotRefreshLabel),
              subtitle: Text(l10n.spotRefreshHint),
              trailing: DropdownButton<int>(
                value: settings.spotRefreshSeconds,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('—')),
                  DropdownMenuItem(value: 30, child: Text('30s')),
                  DropdownMenuItem(value: 60, child: Text('1m')),
                  DropdownMenuItem(value: 120, child: Text('2m')),
                  DropdownMenuItem(value: 300, child: Text('5m')),
                ],
                onChanged: (v) => v != null
                    ? ref
                        .read(settingsProvider.notifier)
                        .setSpotRefreshSeconds(v)
                    : null,
              ),
            ),

            // Language picker
            DropdownButtonFormField<String?>(
              key: ValueKey(settings.locale),
              initialValue: settings.locale,
              decoration: InputDecoration(
                labelText: l10n.languageLabel,
                prefixIcon: const Icon(Icons.language),
              ),
              items: [
                DropdownMenuItem(value: null, child: Text(l10n.langSystem)),
                DropdownMenuItem(value: 'en', child: Text(l10n.langEnglish)),
                DropdownMenuItem(value: 'tr', child: Text(l10n.langTurkish)),
                DropdownMenuItem(value: 'de', child: Text(l10n.langGerman)),
                DropdownMenuItem(value: 'pl', child: Text(l10n.langPolish)),
                DropdownMenuItem(value: 'fr', child: Text(l10n.langFrench)),
                DropdownMenuItem(value: 'it', child: Text(l10n.langItalian)),
                DropdownMenuItem(value: 'ja', child: Text(l10n.langJapanese)),
                DropdownMenuItem(value: 'ko', child: Text(l10n.langKorean)),
                DropdownMenuItem(value: 'ru', child: Text(l10n.langRussian)),
                DropdownMenuItem(
                    value: 'zh_Hans', child: Text(l10n.langChinese)),
              ],
              onChanged: (v) =>
                  ref.read(settingsProvider.notifier).setLocale(v),
            ),

            const SizedBox(height: 24),

            // QSO sync
            _sectionHeader(l10n.qsoSyncSection),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.sync_outlined),
              title: Text(l10n.qsoSyncIntervalLabel),
              subtitle: Text(l10n.qsoSyncIntervalHint),
              trailing: DropdownButton<int>(
                value: settings.qsoSyncCheckIntervalMinutes,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 5, child: Text('5m')),
                  DropdownMenuItem(value: 10, child: Text('10m')),
                  DropdownMenuItem(value: 30, child: Text('30m')),
                  DropdownMenuItem(value: 60, child: Text('60m')),
                ],
                onChanged: (v) => v != null
                    ? ref
                        .read(settingsProvider.notifier)
                        .setQsoSyncCheckIntervalMinutes(v)
                    : null,
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.restart_alt),
              title: Text(l10n.qsoSyncResetBtn),
              subtitle: Text(l10n.qsoSyncResetHint),
              onTap: () async {
                await ref.read(qsoProvider.notifier).forceFullResync();
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(l10n.qsoSyncResetStarted)),
                );
              },
            ),

            const SizedBox(height: 24),

            // Danger zone
            _sectionHeader(l10n.dataSection),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.delete_outline, color: Colors.red),
              title: Text(l10n.clearCacheBtn),
              subtitle: Text(l10n.clearCacheHint),
              onTap: () async {
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(l10n.clearCacheTitle),
                    content: Text(l10n.clearCacheConfirm),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: Text(l10n.cancel)),
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: Text(l10n.clearCacheAction,
                              style: const TextStyle(color: Colors.red))),
                    ],
                  ),
                );
                if (confirm == true && context.mounted) {
                  await ref.read(qsoCacheDatasourceProvider).clearCache();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(l10n.cacheCleared)),
                  );
                }
              },
            ),

            const SizedBox(height: 24),

            // About
            _sectionHeader(l10n.infoSection),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.info_outline),
              title: Text(l10n.aboutAppBtn),
              subtitle: Text(l10n.aboutAppHint),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/about'),
            ),

            const SizedBox(height: 40),

            Center(
              child: Text(
                () {
                  final version = ref.watch(packageInfoProvider).valueOrNull?.version;
                  return version != null ? '${l10n.appTitle} v$version' : l10n.appTitle;
                }(),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.secondary,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.bold,
            ),
      ),
    );
  }
}

// ── Scope check model ─────────────────────────────────────────────────────────

class _ScopeCheck {
  final String label;
  bool? ok;
  _ScopeCheck({required this.label});
}

// ── Scope results grid ────────────────────────────────────────────────────────

class _ScopeResultsGrid extends StatelessWidget {
  final List<_ScopeCheck> checks;
  const _ScopeResultsGrid({required this.checks});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: checks.map((c) => _ScopeChip(check: c)).toList(),
      ),
    );
  }
}

class _ScopeChip extends StatelessWidget {
  final _ScopeCheck check;
  const _ScopeChip({required this.check});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ok = check.ok;

    final Color bg;
    final Color fg;
    final Widget icon;

    if (ok == null) {
      bg = cs.surfaceContainerHighest;
      fg = cs.onSurfaceVariant;
      icon = SizedBox(
        width: 13,
        height: 13,
        child: CircularProgressIndicator(strokeWidth: 1.8, color: fg),
      );
    } else if (ok) {
      bg = Colors.green.withAlpha(30);
      fg = Colors.green.shade700;
      icon = Icon(Icons.check_circle_rounded, size: 14, color: fg);
    } else {
      bg = cs.errorContainer;
      fg = cs.onErrorContainer;
      icon = Icon(Icons.cancel_rounded, size: 14, color: cs.error);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          const SizedBox(width: 5),
          Text(
            check.label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Nav style card ────────────────────────────────────────────────────────────

class _NavStyleCard extends StatelessWidget {
  final bool useModern;
  final ValueChanged<bool> onChanged;

  const _NavStyleCard({required this.useModern, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Icon(Icons.navigation_outlined, size: 20, color: cs.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.navStyleLabel,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    useModern
                        ? context.l10n.navStyleModern
                        : context.l10n.navStyleClassic,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: true,
                  icon: Icon(Icons.view_quilt_outlined, size: 18),
                ),
                ButtonSegment(
                  value: false,
                  icon: Icon(Icons.table_rows_outlined, size: 18),
                ),
              ],
              selected: {useModern},
              showSelectedIcon: false,
              onSelectionChanged: (s) => onChanged(s.first),
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Theme toggle card ─────────────────────────────────────────────────────────

class _ThemeCard extends StatelessWidget {
  final bool isDark;
  final ValueChanged<bool> onChanged;

  const _ThemeCard({required this.isDark, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            // Icon + label
            Icon(
              isDark ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
              size: 20,
              color: cs.primary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.themeLabel,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isDark ? context.l10n.darkThemeActive : context.l10n.lightThemeActive,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            // Segmented button
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(
                  value: false,
                  icon: const Icon(Icons.light_mode, size: 18),
                  label: Text(context.l10n.lightThemeLabel),
                ),
                ButtonSegment(
                  value: true,
                  icon: const Icon(Icons.dark_mode, size: 18),
                  label: Text(context.l10n.darkThemeLabel),
                ),
              ],
              selected: {isDark},
              showSelectedIcon: false,
              onSelectionChanged: (s) => onChanged(s.first),
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                textStyle: WidgetStateProperty.all(
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
