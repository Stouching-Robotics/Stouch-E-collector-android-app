// 文件职责（阅读导航）
// 构建页面与操作按钮，展示板端状态和组件缺失，不负责采集设备驱动。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_localizations.dart';
import 'app_preferences.dart';
import 'auxiliary/board_tools_controller.dart';
import 'controller.dart';
import 'multi_board_manager.dart';
import 'protocol.dart';
import 'status_presentation.dart';
import 'baseline_control.dart';
import 'recording/device_selector_panel.dart';
import 'recordings/recordings_page.dart';
import 'preview/preview_view.dart';
import 'camera_status_panel.dart';

const _ink = Color(0xFF252A2D);
const _muted = Color(0xFF737A7E);
const _line = Color(0xFFE6E9E7);
const _green = Color(0xFF267552);
const _warning = Color(0xFF99621C);

/// The caller owns the controller/manager and any injected preferences.
class MonitorApp extends StatefulWidget {
  const MonitorApp({
    super.key,
    this.controller,
    this.manager,
    this.prefs,
    this.appVersion = '—',
  })
    : assert(
        controller != null || manager != null,
        'MonitorApp requires either controller or manager',
      );

  final MonitorController? controller;
  final MultiBoardManager? manager;
  final AppPreferences? prefs;
  final String appVersion;

  @override
  State<MonitorApp> createState() => _MonitorAppState();
}

class _MonitorAppState extends State<MonitorApp> {
  late AppPreferences _prefs;
  late bool _ownsPrefs;
  MonitorController? get controller => widget.controller;
  MultiBoardManager? get manager => widget.manager;
  AppPreferences get prefs => _prefs;

  @override
  void initState() {
    super.initState();
    _initPreferences();
  }

  void _initPreferences() {
    _ownsPrefs = widget.prefs == null;
    _prefs = widget.prefs ?? AppPreferences();
    if (_ownsPrefs) unawaited(_prefs.load().catchError((Object _) {}));
  }

  @override
  void didUpdateWidget(covariant MonitorApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.prefs != widget.prefs) {
      if (_ownsPrefs) _prefs.dispose();
      _initPreferences();
    }
  }

  @override
  void dispose() {
    if (_ownsPrefs) _prefs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _prefs,
    builder: (context, _) => _app(context),
  );

  Widget _app(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _green,
      brightness: Brightness.light,
      surface: Colors.white,
    ).copyWith(primary: _green, onSurface: _ink, outlineVariant: _line);
    return MaterialApp(
      title: 'stouch-conllect',
      locale: Locale(_prefs.language == AppLanguage.chinese ? 'zh' : 'en'),
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: const [
        AppStrings.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: Colors.white,
        dividerColor: _line,
        textTheme: ThemeData.light().textTheme.apply(
          bodyColor: _ink,
          displayColor: _ink,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          titleTextStyle: TextStyle(
            color: _ink,
            fontSize: 18,
            fontWeight: FontWeight.w600,
          ),
        ),
        navigationBarTheme: const NavigationBarThemeData(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          indicatorColor: Color(0xFFEAF3EE),
          height: 64,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 44),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: _ink,
            minimumSize: const Size(0, 44),
            side: const BorderSide(color: _line),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      ),
      home: Dashboard(
        controller: controller,
        manager: manager,
        prefs: prefs,
        appVersion: widget.appVersion,
      ),
    );
  }
}

class Dashboard extends StatefulWidget {
  const Dashboard({
    super.key,
    this.controller,
    this.manager,
    this.prefs,
    this.appVersion = '—',
  })
    : assert(
        controller != null || manager != null,
        'Dashboard requires either controller or manager',
      );

  final MonitorController? controller;
  final MultiBoardManager? manager;
  final AppPreferences? prefs;
  final String appVersion;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  int _page = 0;
  bool _logBusy = false;
  bool _exportBusy = false;
  late AppPreferences _prefs;
  late bool _ownsPrefs;

  MultiBoardManager? get m => widget.manager;
  MonitorController get c => m?.activeController ?? widget.controller!;
  bool get _details => _prefs.detailedInformation;
  bool get _fixture =>
      c.status?.raw['_test_sender'] is Map &&
      (c.status!.raw['_test_sender'] as Map)['payload'] == 'fixture';
  bool get _testData => c.simulated || _fixture;
  bool get _permissionIssue => RegExp(
    'permission|denied|unauthorized|权限|拒绝',
    caseSensitive: false,
  ).hasMatch('${c.phase} ${c.message}');
  bool get _linkError =>
      _permissionIssue ||
      RegExp(
        '失败|异常|不可用|没有收到|超过|error',
        caseSensitive: false,
      ).hasMatch('${c.phase} ${c.message}');

  @override
  void initState() {
    super.initState();
    _initPreferences();
  }

  void _initPreferences() {
    _ownsPrefs = widget.prefs == null;
    _prefs = widget.prefs ?? AppPreferences();
    if (_ownsPrefs) {
      unawaited(_prefs.load().catchError((Object _) {}));
    }
  }

  @override
  void didUpdateWidget(covariant Dashboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.prefs != widget.prefs) {
      if (_ownsPrefs) _prefs.dispose();
      _initPreferences();
    }
  }

  @override
  void dispose() {
    if (_ownsPrefs) _prefs.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: TrText(_details ? '操作未完成：$error' : '操作未完成，请查看日志')),
        );
    }
  }

  Future<void> _changeLogging(bool value) async {
    setState(() => _logBusy = true);
    await _run(() => c.setLogging(value));
    if (mounted) setState(() => _logBusy = false);
  }

  Future<void> _export() async {
    setState(() => _exportBusy = true);
    await _run(c.exportLogs);
    if (mounted) setState(() => _exportBusy = false);
  }

  Future<void> _settings() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Colors.white,
    builder: (context) => AnimatedBuilder(
      animation: Listenable.merge([c, c.tools, _prefs]),
      builder: (context, _) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: TrText(
                    '设置',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  key: const ValueKey('settings_close_button'),
                  tooltip: AppStrings.of(context).text('关闭设置'),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const TrText('语言'),
              trailing: DropdownButton<AppLanguage>(
                key: const ValueKey('language_selector'),
                value: _prefs.language,
                items: const [
                  DropdownMenuItem(
                    value: AppLanguage.english,
                    child: TrText('英语'),
                  ),
                  DropdownMenuItem(
                    value: AppLanguage.chinese,
                    child: TrText('中文'),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) _run(() => _prefs.setLanguage(value));
                },
              ),
            ),
            const Divider(height: 1),
            _switchRow(
              title: '详细信息',
              switchKey: 'details_switch',
              value: _details,
              onChanged: (value) =>
                  _run(() => _prefs.setDetailedInformation(value)),
            ),
            const Divider(height: 1),
            _switchRow(
              title: '自动重连',
              switchKey: 'reconnect_switch',
              value: c.autoReconnect,
              onChanged: c.setAutoReconnect,
            ),
            const Divider(height: 1),
            const SizedBox(height: 10),
            Container(
              key: const ValueKey('settings_version_info'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFF6F7F9),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: TrText(
                          'App 版本',
                          style: TextStyle(fontSize: 12.5, color: _muted),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          widget.appVersion,
                          key: const ValueKey('settings_app_version'),
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Expanded(
                        child: TrText(
                          '采集盒版本',
                          style: TextStyle(fontSize: 12.5, color: _muted),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: TrText(
                          c.connected && c.status != null
                              ? (c.status!.boardVersionSummary.isNotEmpty
                                    ? c.status!.boardVersionSummary
                                    : '—')
                              : '未连接',
                          key: const ValueKey('settings_board_version'),
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: _ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const TrText(
              '公开录制控制：附近任何连接到此板的设备均可开始或停止录制，请仅在可信环境使用。',
              key: ValueKey('record_public_control_notice'),
              style: TextStyle(color: _muted, fontSize: 12),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final outer = m;
    if (outer != null) {
      return AnimatedBuilder(
        animation: outer,
        builder: (context, _) => _buildWithActiveController(context),
      );
    }
    return _buildWithActiveController(context);
  }

  Widget _buildWithActiveController(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([c, c.tools, _prefs]),
    builder: (context, _) {
      final modernCanvas = m != null || c.customSelectionSupported;
      final bg = modernCanvas ? const Color(0xFFF6F7F9) : Colors.white;
      return Scaffold(
        backgroundColor: bg,
        appBar: AppBar(
          backgroundColor: bg,
          title: TrText(const ['采集', '设备', '数据', '日志'][_page]),
          actions: [
            _connectionIndicator(),
            IconButton(
              key: const ValueKey('settings_button'),
              tooltip: AppStrings.of(context).text('设置'),
              onPressed: _settings,
              icon: const Icon(Icons.settings_outlined, size: 21),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: SingleChildScrollView(
                key: ValueKey('page_$_page'),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (m != null && m!.hasBoards) ...[
                      BoardSwitcherBar(
                        manager: m!,
                        onAddBoard: () => setState(() => _page = 1),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (_testData) ...[
                      _notice(
                        c.simulated
                            ? '模拟数据 · 非真实设备，录制控制已禁用'
                            : '测试载荷 · 非真实外设状态，录制控制已禁用',
                        key: const ValueKey('fixture_warning'),
                      ),
                      const SizedBox(height: 12),
                    ],
                    ...switch (_page) {
                      1 => _devicesPage(),
                      2 => [RecordingsPanel(tools: c.tools)],
                      3 => _logsPage(),
                      _ => _recordingPage(),
                    },
                  ],
                ),
              ),
            ),
          ),
        ),
        bottomNavigationBar: DecoratedBox(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: _line)),
          ),
          child: NavigationBar(
            selectedIndex: _page,
            onDestinationSelected: (value) {
              setState(() => _page = value);
              if (value == 2 &&
                  c.tools.refreshedAt == null &&
                  c.tools.canOperate) {
                unawaited(c.tools.loadCatalog());
              }
            },
            destinations: [
              NavigationDestination(
                key: ValueKey('nav_status'),
                icon: Icon(Icons.radio_button_checked_outlined),
                label: AppStrings.of(context).text('采集'),
              ),
              NavigationDestination(
                key: ValueKey('nav_devices'),
                icon: Icon(Icons.bluetooth_outlined),
                label: AppStrings.of(context).text('设备'),
              ),
              NavigationDestination(
                key: ValueKey('nav_data'),
                icon: Icon(Icons.folder_outlined),
                label: AppStrings.of(context).text('数据'),
              ),
              NavigationDestination(
                key: ValueKey('nav_logs'),
                icon: Icon(Icons.article_outlined),
                label: AppStrings.of(context).text('日志'),
              ),
            ],
          ),
        ),
      );
    },
  );

  // 手机只允许输入 SD 卡（/mnt/sdcard）内的子目录；实际可写性、SD范围、持久化和下个编号由采集盒核验。
  Future<void> _editOutputDirectory() async {
    final input = TextEditingController(
      text: sdSubdirFromPath(c.tools.outputRoot),
    );
    final path = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final errorText = validateSdSubdir(input.text);
          final previewPath = errorText == null
              ? buildSdOutputPath(input.text)
              : null;
          return AlertDialog(
            title: const TrText('SD 卡保存目录'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('sd_output_subdir_input'),
                  controller: input,
                  autofocus: true,
                  onChanged: (_) => setDialogState(() {}),
                  decoration: InputDecoration(
                    prefixText: '$sdCardMountRoot/',
                    prefixStyle: const TextStyle(
                      color: Color(0xFF4B5563),
                      fontWeight: FontWeight.w500,
                    ),
                    hintText: defaultSdRecordSubdir,
                    errorText: errorText,
                  ),
                ),
                const SizedBox(height: 8),
                TrText(
                  previewPath != null
                      ? '实际路径：$previewPath（仅限 SD 卡内，重启后生效）'
                      : '仅允许保存在 SD 卡 $sdCardMountRoot 目录内，留空表示 SD 卡根目录',
                  style: const TextStyle(fontSize: 12, color: _muted),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const TrText('取消'),
              ),
              FilledButton(
                key: const ValueKey('confirm_output_directory'),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF3E6B5C),
                  foregroundColor: Colors.white,
                ),
                onPressed: errorText == null
                    ? () => Navigator.pop(context, buildSdOutputPath(input.text))
                    : null,
                child: const TrText('保存目录'),
              ),
            ],
          );
        },
      ),
    );
    // 对话框退出动画仍可能使用控制器，稍后再释放。
    Future<void>.delayed(const Duration(milliseconds: 350), input.dispose);
    if (path != null && path.isNotEmpty && mounted) {
      await c.tools.saveOutput(path);
    }
  }

  Widget _connectionIndicator() {
    final manager = m;
    final connectedCount = manager == null
        ? (c.connected ? 1 : 0)
        : manager.boards.where((b) => b.controller.connected).length;
    final label = connectedCount > 1
        ? '已连接 ($connectedCount)'
        : (c.connected ? '已连接' : (c.connecting ? '连接中' : '未连接'));
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.connected && c.statusFresh && !_testData
                    ? _green
                    : _muted,
              ),
            ),
            const SizedBox(width: 6),
            TrText(
              label,
              style: const TextStyle(color: _muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _recordingPage() {
    final status = c.status;
    final report = c.sessionReport;
    final active =
        const ['ARMING', 'RECORDING', 'FLUSHING'].contains(status?.state) ||
        c.commandPending &&
            const ['start', 'stop'].contains(c.pendingCommand?.action);

    if (m != null && (!m!.hasBoards || status == null)) {
      return _emptyBoardCapturePage();
    }

    if (c.customSelectionSupported) {
      return _customSelectionRecordingPage(status, report, active: active);
    }

    // 多板模式下若连接的是未升级的老固件板端，且当前没有任何实际传感器接入，
    // 绝不把老固件的占位套餐（ego/手套/手套+腕部）误渲染成已接入设备。
    if (m != null && !active && c.connectedRecordingCategories.isEmpty) {
      return _legacyNoSensorsCapturePage(status);
    }

    return [
      if (status != null && (!c.connected || !c.statusFresh)) ...[
        _notice(!c.connected ? '连接已断开 · 以下为缓存状态' : '状态已过期 · 以下为缓存状态'),
        const SizedBox(height: 12),
      ],
      if (!active)
        _recordingModeSelector(status)
      else
        _section(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TrText(
                '当前组合：${c.recordingOptions.where((o) => o['id'] == c.selectedProfile).firstOrNull?['title'] ?? c.selectedProfile}',
                key: const ValueKey('active_recording_profile'),
              ),
              const SizedBox(height: 12),
              ..._recordingActionControls(status, active: true),
            ],
          ),
        ),
      const SizedBox(height: 12),
      _section(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TrText(
              recordingStatusLabel(status),
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                color:
                    c.connected &&
                        c.statusFresh &&
                        !_testData &&
                        status?.state == 'RECORDING'
                    ? _green
                    : _ink,
              ),
            ),
            const SizedBox(height: 8),
            _facts([
              _Datum('采集编号', c.displayedTake),
              _Datum('本次录制时长', c.recordingDuration),
              _Datum('SD 可用', _sdSummary(status)),
              _Datum('录制目录', _shortPath(c.displayedDirectory)),
            ]),
            if (!active)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('edit_output_directory'),
                  onPressed: c.tools.canOperate ? _editOutputDirectory : null,
                  child: const TrText('修改 SD 卡保存目录'),
                ),
              ),
            if (c.tools.activity == '保存目录设置' && c.tools.error != null)
              TrText(c.tools.error!, style: const TextStyle(color: _warning)),
            if (c.tools.activity == '保存目录设置' && c.tools.message != null)
              TrText(c.tools.message!),
            if (status?.sdRecordingBlocked == true) ...[
              const SizedBox(height: 8),
              Container(
                key: const ValueKey('sd_format_block_notice'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFBF0EF),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: TrText(
                  status!.sdBlockReason,
                  style: const TextStyle(color: _warning, fontSize: 12),
                ),
              ),
            ],
            if (status?.sdSpaceNotice.isNotEmpty == true) ...[
              const SizedBox(height: 8),
              TrText(
                status!.sdSpaceNotice,
                key: const ValueKey('storage_space_notice'),
                style: const TextStyle(color: _warning),
              ),
            ],
            if (report['last_error'] != null &&
                '${report['last_error']}'.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              TrText(
                recordingErrorLabel('${report['last_error']}'),
                style: const TextStyle(color: _warning),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),
      if (CameraStatusPanel.supported(status)) ...[
        _section(
          child: CameraStatusPanel(
            status: status!,
            fresh: c.connected && c.statusFresh,
            showGloves:
                c.selectedProfileCategory != 'ego_wrist' ||
                c.gloveInit.left.present == true ||
                c.gloveInit.right.present == true,
          ),
        ),
        const SizedBox(height: 12),
      ],
      if (!active) ..._selectedModePanel(status),
      if (!active &&
          (c.connected ||
              c.baselineSupported ||
              c.commandResult?.action == 'baseline')) ...[
        const SizedBox(height: 12),
        _baselineControls(),
      ],
      if (_details) ...[const SizedBox(height: 20), _technicalDetails(status)],
    ];
  }

  /// 未连接任何板端时的极简引导页，不展示旧版占位卡片。
  List<Widget> _emptyBoardCapturePage() => [
    const SizedBox(height: 12),
    _cleanCard(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: const Color(0xFFEEF4F1),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(
                Icons.bluetooth_searching_rounded,
                size: 25,
                color: Color(0xFF3E6B5C),
              ),
            ),
          ),
          const SizedBox(height: 14),
          const TrText(
            '未连接采集盒',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFF2C333A),
            ),
          ),
          const SizedBox(height: 6),
          const TrText(
            '连接一台或多台 stouch-conllect 采集盒后即可自由勾选设备',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: _muted),
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 44,
            child: FilledButton.icon(
              key: const ValueKey('go_connect_board_button'),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF3E6B5C),
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
              onPressed: () => setState(() => _page = 1),
              icon: const Icon(Icons.bluetooth, size: 17),
              label: const TrText(
                '选择采集盒',
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    ),
  ];

  /// 连接了旧版固件且当前无任何实际外设时的清爽空态（屏蔽老固件占位套餐）。
  List<Widget> _legacyNoSensorsCapturePage(BoardStatus? status) => [
    if (status != null && (!c.connected || !c.statusFresh)) ...[
      _notice(!c.connected ? '连接已断开 · 以下为缓存状态' : '状态已过期 · 以下为缓存状态'),
      const SizedBox(height: 12),
    ],
    _cleanCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.connected && c.statusFresh ? _green : _muted,
                ),
              ),
              const SizedBox(width: 8),
              TrText(
                recordingStatusLabel(status),
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1C2126),
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F5F7),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: TrText(
                  '#${c.displayedTake} · ${_sdSummary(status)}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: _muted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const TrText(
            '未识别到传感器，请检查 USB 连接',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: _muted),
          ),
          const SizedBox(height: 8),
          const TrText(
            '提示：当前采集盒为旧版固件，升级至 v0.3.1 后支持自由勾选设备',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: _muted),
          ),
        ],
      ),
    ),
  ];

  /// 极简现代版采集页：顶部主操作卡（通栏单主按钮）+ 紧凑单列设备清单 + 底部双快捷工具卡（预览/基线抽屉）。
  List<Widget> _customSelectionRecordingPage(
    BoardStatus? status,
    Map<String, dynamic> report, {
    required bool active,
  }) {
    final locked =
        c.commandPending ||
        const [
          'ARMING',
          'RECORDING',
          'FLUSHING',
          'BASELINE',
          'CLEANING',
        ].contains(status?.state);
    final previewGroups = c.availablePreviewGroups;
    final recordingNow =
        c.connected &&
        c.statusFresh &&
        !_testData &&
        status?.state == 'RECORDING';
    final selectedCount = c.customSelectionValidation.selectedCount;
    final showPreview = c.tools.previewSupported;
    final hasPreviewCamera = previewGroups.isNotEmpty;
    final showBaseline =
        c.connected ||
        c.baselineSupported ||
        c.commandResult?.action == 'baseline';
    final result = c.commandResult?.action == 'baseline'
        ? null
        : c.commandResult;
    final outcomeUnknown =
        result != null &&
        (result.ok == null ||
            const ['timeout', 'write_failed', 'cancelled'].contains(
              result.code,
            ));

    return [
      if (status != null && (!c.connected || !c.statusFresh)) ...[
        _notice(!c.connected ? '连接已断开 · 以下为缓存状态' : '状态已过期 · 以下为缓存状态'),
        const SizedBox(height: 12),
      ],
      _cleanCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (active) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color:
                          recordingNow && c.pendingCommand?.action != 'stop'
                          ? const Color(0xFFB85450)
                          : const Color(0xFF9E7037),
                    ),
                  ),
                  const SizedBox(width: 7),
                  TrText(
                    c.pendingCommand?.action == 'stop'
                        ? '正在停止…'
                        : recordingStatusLabel(status),
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color:
                          recordingNow && c.pendingCommand?.action != 'stop'
                          ? const Color(0xFFB85450)
                          : const Color(0xFF9E7037),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                c.recordingDuration,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 36,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.0,
                  fontFeatures: [FontFeature.tabularFigures()],
                  color: Color(0xFF2C333A),
                ),
              ),
              if (c.activeRecordingSummary.isNotEmpty) ...[
                const SizedBox(height: 6),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF4F6F8),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: TrText(
                      c.activeRecordingSummary,
                      key: const ValueKey('active_recording_profile'),
                      style: const TextStyle(fontSize: 12, color: _muted),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              TrText(
                '#${c.displayedTake}  ·  SD 卡 ${_sdSummary(status)}',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 46,
                child: FilledButton.icon(
                  key: const ValueKey('record_stop_button'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFB85450),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  onPressed: !_testData && c.canStopRecording
                      ? () => _run(c.stopRecording)
                      : null,
                  icon: const Icon(Icons.stop_rounded, size: 20),
                  label: TrText(
                    c.pendingCommand?.action == 'stop' ? '正在停止…' : '停止录制',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ] else ...[
              Row(
                children: [
                  Container(
                    width: 7.5,
                    height: 7.5,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: c.connected && c.statusFresh
                          ? const Color(0xFF558B73)
                          : _muted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TrText(
                      recordingStatusLabel(status),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF2C333A),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color: status?.sdRecordingBlocked == true
                            ? const Color(0xFFFBF0EF)
                            : const Color(0xFFF4F6F8),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: TrText(
                        '#${c.displayedTake} · ${_sdSummary(status)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: status?.sdRecordingBlocked == true
                              ? const Color(0xFFB85450)
                              : _muted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                key: const ValueKey('version_summary_strip'),
                children: [
                  const Icon(
                    Icons.memory_outlined,
                    size: 13.5,
                    color: _muted,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: TrText(
                      status != null && status.boardVersionSummary.isNotEmpty
                          ? '采集盒 ${status.boardVersionSummary} · App 版本 ${widget.appVersion}'
                          : 'App 版本 ${widget.appVersion}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5, color: _muted),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const Icon(
                    Icons.folder_outlined,
                    size: 14,
                    color: _muted,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      _shortPath(c.displayedDirectory),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: _muted),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('edit_output_directory'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 26),
                      foregroundColor: const Color(0xFF3E6B5C),
                    ),
                    onPressed: c.tools.canOperate ? _editOutputDirectory : null,
                    child: const TrText(
                      '改目录',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 46,
                child: FilledButton.icon(
                  key: const ValueKey('record_start_button'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF3E6B5C),
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: const Color(0xFFE6EAE8),
                    disabledForegroundColor: const Color(0xFF939E99),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  onPressed: !_testData && c.canStartRecording
                      ? () => _run(c.startRecording)
                      : null,
                  icon: const Icon(Icons.fiber_manual_record, size: 13),
                  label: TrText(
                    selectedCount > 0 ? '开始录制 · $selectedCount 项' : '开始录制',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
            if (c.commandPending && c.pendingCommand?.action != 'baseline') ...[
              const SizedBox(height: 10),
              const LinearProgressIndicator(
                key: ValueKey('record_command_indicator'),
                minHeight: 2,
              ),
            ],
            if (result != null && result.ok != true) ...[
              const SizedBox(height: 10),
              TrText(
                outcomeUnknown
                    ? '执行结果未知，请检查实际状态'
                    : result.code == 'devices_not_ready'
                    ? '设备未就绪，无法开始录制'
                    : '录制指令失败，请查看日志',
                key: const ValueKey('record_command_result'),
                style: const TextStyle(color: _warning, fontSize: 12),
              ),
            ],
            if (c.tools.activity == '保存目录设置' && c.tools.error != null) ...[
              const SizedBox(height: 6),
              TrText(
                c.tools.error!,
                style: const TextStyle(color: _warning, fontSize: 12),
              ),
            ],
            if (c.tools.activity == '保存目录设置' && c.tools.message != null) ...[
              const SizedBox(height: 6),
              TrText(
                c.tools.message!,
                style: const TextStyle(color: _green, fontSize: 12),
              ),
            ],
            if (status?.sdRecordingBlocked == true) ...[
              const SizedBox(height: 8),
              Container(
                key: const ValueKey('sd_format_block_notice'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFBF0EF),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.sd_card_alert_outlined,
                        size: 16,
                        color: Color(0xFFB85450),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: TrText(
                        status!.sdBlockReason,
                        style: const TextStyle(
                          color: Color(0xFFB85450),
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (status?.sdSpaceNotice.isNotEmpty == true) ...[
              const SizedBox(height: 8),
              TrText(
                status!.sdSpaceNotice,
                key: const ValueKey('storage_space_notice'),
                style: const TextStyle(color: _warning, fontSize: 12),
              ),
            ],
            if (report['last_error'] != null &&
                '${report['last_error']}'.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              TrText(
                recordingErrorLabel('${report['last_error']}'),
                style: const TextStyle(color: _warning, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      if (!active) ...[
        const SizedBox(height: 12),
        FreeDeviceSelectorCard(
          controller: c,
          locked: locked,
          showSerials: _details,
        ),
      ],
      if (!active && (showPreview || showBaseline)) ...[
        const SizedBox(height: 12),
        Row(
          children: [
            if (showPreview)
              Expanded(
                child: _quickToolCard(
                  cardKey: const ValueKey('quick_preview_card'),
                  icon: Icons.photo_camera_outlined,
                  title: '设备预览',
                  subtitle: hasPreviewCamera
                      ? '${previewGroups.length} 路可用'
                      : '暂无相机',
                  dotColor: hasPreviewCamera
                      ? const Color(0xFF558B73)
                      : const Color(0xFFB5BDC5),
                  onTap: hasPreviewCamera
                      ? () => _openPreviewSheet(previewGroups)
                      : null,
                ),
              ),
            if (showPreview && showBaseline) const SizedBox(width: 10),
            if (showBaseline)
              Expanded(
                child: _quickToolCard(
                  cardKey: const ValueKey('quick_baseline_card'),
                  icon: Icons.tune_rounded,
                  title: '设备基线',
                  subtitle: _baselineShortLabel(),
                  dotColor: _baselineDotColor(),
                  onTap: _openBaselineSheet,
                ),
              ),
          ],
        ),
      ],
      if (_details) ...[const SizedBox(height: 20), _technicalDetails(status)],
    ];
  }

  Widget _cleanCard({
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(14),
  }) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: const Color(0xFFEAECEF)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x06000000),
          blurRadius: 10,
          offset: Offset(0, 2),
        ),
      ],
    ),
    child: child,
  );

  String _baselineShortLabel() {
    final native = c.status?.raw['runtime_version'] == 1;
    if (c.pendingCommand?.action == 'baseline' || c.adcBaseline.reportedBusy) {
      return '采集中…';
    }
    if (!c.baselineSupported) return '未接入';
    final saved = native
        ? c.status?.raw['baseline_valid'] == true
        : c.adcBaseline.anySaved;
    return saved ? '已保存' : '待采集';
  }

  Color _baselineDotColor() {
    final native = c.status?.raw['runtime_version'] == 1;
    if (!c.baselineSupported) return const Color(0xFFB5BDC5);
    if (c.pendingCommand?.action == 'baseline' || c.adcBaseline.reportedBusy) {
      return const Color(0xFF9E7037);
    }
    final saved = native
        ? c.status?.raw['baseline_valid'] == true
        : c.adcBaseline.anySaved;
    return saved ? const Color(0xFF558B73) : const Color(0xFF9E7037);
  }

  Widget _quickToolCard({
    required Key cardKey,
    required IconData icon,
    required String title,
    required String subtitle,
    required Color dotColor,
    required VoidCallback? onTap,
  }) => Container(
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: const Color(0xFFEAECEF)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x06000000),
          blurRadius: 10,
          offset: Offset(0, 2),
        ),
      ],
    ),
    clipBehavior: Clip.antiAlias,
    child: Material(
      color: Colors.white,
      child: InkWell(
        key: cardKey,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: const Color(0xFFF4F6F8),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  icon,
                  size: 18,
                  color: onTap == null ? _muted : const Color(0xFF2C333A),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TrText(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: onTap == null
                            ? _muted
                            : const Color(0xFF2C333A),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: dotColor,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: TrText(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: _muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (onTap != null)
                const Icon(Icons.chevron_right, size: 17, color: _muted),
            ],
          ),
        ),
      ),
    ),
  );

  Future<void> _openPreviewSheet(List<String> initialGroups) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (context) => AnimatedBuilder(
          animation: Listenable.merge([?m, c, c.tools, _prefs]),
          builder: (context, _) {
            final groups = c.availablePreviewGroups;
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                20,
                0,
                20,
                24 + MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: TrText(
                          '设备预览',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close, size: 20),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  PreviewPanel(
                    tools: c.tools,
                    status: c.status?.raw ?? const {},
                    allowedGroups: groups.isNotEmpty ? groups : initialGroups,
                    selectedEgoLabel: c.activePreviewEgoLabel,
                    compact: true,
                  ),
                ],
              ),
            );
          },
        ),
      );

  Future<void> _openBaselineSheet() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => AnimatedBuilder(
      animation: Listenable.merge([?m, c, c.tools, _prefs]),
      builder: (context, _) {
        final native = c.status?.raw['runtime_version'] == 1;
        final result = c.commandResult?.action == 'baseline'
            ? c.commandResult
            : null;
        final pending = c.pendingCommand?.action == 'baseline';
        final saved = native
            ? c.status?.raw['baseline_valid'] == true
            : c.adcBaseline.anySaved;
        final title = result?.ok == null && result != null
            ? '执行结果未知 · 请检查板端状态'
            : result?.ok == false
            ? baselineResultExplanation(result?.code ?? '')
            : saved
            ? '基线已保存'
            : c.baselineExplanation;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            0,
            20,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: TrText(
                      '设备基线',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              TrText(
                title,
                key: const ValueKey('baseline_status'),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: saved ? _green : _ink,
                ),
              ),
              if (!native && c.adcBaseline.supported) ...[
                const SizedBox(height: 12),
                for (final pair in [
                  ('左手', c.adcBaseline.left),
                  ('右手', c.adcBaseline.right),
                ])
                  if (pair.$2.present == true)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF6F8FA),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          TrText(
                            pair.$1,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              pair.$2.serial,
                              style: const TextStyle(
                                fontSize: 12,
                                color: _muted,
                              ),
                            ),
                          ),
                          TrText(
                            c.adcBaseline.reportedBusy
                                ? '${pair.$2.frames}/10 帧'
                                : pair.$2.label,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: pair.$2.saved == true ? _green : _warning,
                            ),
                          ),
                        ],
                      ),
                    ),
              ],
              if (pending || c.adcBaseline.reportedBusy) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(
                  key: ValueKey('baseline_indicator'),
                  minHeight: 3,
                ),
              ],
              const SizedBox(height: 14),
              const TrText(
                '采集时请保持手套/指套处于无接触、无按压状态。',
                style: TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 46,
                child: FilledButton(
                  key: const ValueKey('baseline_collect_button'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF3E6B5C),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  onPressed: c.canCollectBaseline
                      ? () => _run(c.collectBaseline)
                      : null,
                  child: TrText(
                    saved ? '重新采集基线' : '采集设备基线',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  Widget _recordingModeSelector(BoardStatus? status) {
    final selected = c.selectedProfileCategory;
    final locked =
        c.commandPending ||
        [
          'ARMING',
          'RECORDING',
          'FLUSHING',
          'BASELINE',
          'CLEANING',
        ].contains(status?.state);
    final categories = m != null
        ? c.connectedRecordingCategories
        : c.recordingCategories;
    final modes = <Widget>[
      for (final category in categories)
        Expanded(
          child: _recordingModeCard(
            category: category,
            title: switch (category) {
              'grippers' => '夹爪录制',
              'fingers' => '指套录制',
              'gloves' => '手套录制',
              'wrist' => '手套＋腕部',
              'ego_wrist' => 'ego＋腕部',
              _ => 'ego 录制',
            },
            icon: switch (category) {
              'grippers' => Icons.precision_manufacturing_outlined,
              'fingers' || 'gloves' || 'wrist' => Icons.back_hand_outlined,
              'ego_wrist' => Icons.cameraswitch_outlined,
              _ => Icons.videocam_outlined,
            },
            statusText: switch (category) {
              'grippers' => _gripperModeSummary(status),
              'fingers' || 'gloves' || 'wrist' => _gloveModeSummary(status),
              'ego_wrist' => _wristOnlyModeSummary(status),
              _ => deviceRoleStatusLabel(status?.ego),
            },
            selected: selected == category,
            enabled: !locked,
          ),
        ),
    ];
    return _section(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('录制类型'),
          if (modes.isEmpty) const TrText('等待板端识别设备'),
          if (modes.isNotEmpty)
            Row(
              children: [
                for (var i = 0; i < modes.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  modes[i],
                ],
              ],
            ),
          const SizedBox(height: 12),
          ..._recordingActionControls(status),
        ],
      ),
    );
  }

  List<Widget> _recordingActionControls(
    BoardStatus? status, {
    bool active = false,
    String startLabel = '开始录制',
  }) {
    final result = c.commandResult?.action == 'baseline'
        ? null
        : c.commandResult;
    final outcomeUnknown =
        result != null &&
        (result.ok == null ||
            const [
              'timeout',
              'write_failed',
              'cancelled',
            ].contains(result.code));
    return [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (!active)
            FilledButton.icon(
              key: const ValueKey('record_start_button'),
              onPressed: !_testData && c.canStartRecording
                  ? () => _run(c.startRecording)
                  : null,
              icon: const Icon(Icons.fiber_manual_record, size: 16),
              label: TrText(startLabel),
            ),
          OutlinedButton.icon(
            key: const ValueKey('record_stop_button'),
            onPressed: !_testData && c.canStopRecording
                ? () => _run(c.stopRecording)
                : null,
            icon: const Icon(Icons.stop, size: 18),
            label: const TrText('停止录制'),
          ),
        ],
      ),
      if (_controlHint != null) ...[
        const SizedBox(height: 8),
        TrText(
          _controlHint!,
          style: const TextStyle(color: _muted, fontSize: 12),
        ),
      ],
      if (c.commandPending && c.pendingCommand?.action != 'baseline') ...[
        const SizedBox(height: 12),
        const LinearProgressIndicator(
          key: ValueKey('record_command_indicator'),
          minHeight: 2,
        ),
        const SizedBox(height: 8),
        const TrText('等待板端确认…', style: TextStyle(color: _muted)),
      ],
      if (result != null) ...[
        const SizedBox(height: 12),
        TrText(
          outcomeUnknown
              ? '执行结果未知 · 请检查实际状态，不自动重发'
              : result.ok == true
              ? result.code == 'accepted'
                    ? '${result.action == 'start' ? '开始' : '停止'}请求已受理，请查看实际录制状态'
                    : '${result.action == 'start' ? '开始' : '停止'}录制已确认'
              : result.code == 'devices_not_ready'
              ? '板端拒绝开始：当前所选组合的设备未就绪'
              : '录制指令失败，请查看详细信息',
          key: const ValueKey('record_command_result'),
          style: TextStyle(color: result.ok == true ? _green : _warning),
        ),
      ],
    ];
  }

  Widget _recordingModeCard({
    required String category,
    required String title,
    required IconData icon,
    required String statusText,
    required bool selected,
    required bool enabled,
  }) {
    final foreground = selected ? _green : _ink;
    return Material(
      color: selected ? const Color(0xFFF1F8F4) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? _green : _line,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        key: ValueKey('record_mode_$category'),
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? () => c.chooseRecordingCategory(category) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 13, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 26, color: foreground),
              const SizedBox(height: 8),
              TrText(
                title,
                style: TextStyle(
                  color: foreground,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              TrText(
                statusText,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _muted, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _gloveModeSummary(BoardStatus? status) {
    if (status == null) return '等待设备状态';
    final components = status.gloves['components'];
    if (components is Map) {
      final hands = [
        'left_hand',
        'right_hand',
      ].map((key) => components[key]).whereType<Map>().toList();
      final present = hands.where((v) => v['connected'] == true).length;
      final ready = hands.where((v) => v['ready'] == true).length;
      if (present == 0) return '未连接';
      if (present == 2 && ready == 2) return '双手已就绪';
      return '$present/2 已接入 · $ready/2 就绪';
    }
    final hands = [c.gloveInit.left, c.gloveInit.right];
    final present = hands.where((hand) => hand.present == true).length;
    final ready = hands.where((hand) => hand.readyAt(c.statusElapsed)).length;
    return present == 0 ? '未连接' : '$present/2 已接入 · $ready/2 就绪';
  }

  String _gripperModeSummary(BoardStatus? status) {
    if (status == null) return '等待设备状态';
    final roles = [status.gripper1, status.gripper2];
    final present = roles.where((v) => v['connected'] == true).length;
    final ready = roles.where((v) => v['ready'] == true).length;
    if (present == 0) return '未连接';
    if (present == 2 && ready == 2) return '两套夹爪已就绪';
    return '$present/2 已接入 · $ready/2 就绪';
  }

  String _wristOnlyModeSummary(BoardStatus? status) {
    if (status == null) return '等待设备状态';
    final raw = status.raw['components'];
    if (raw is Map) {
      final wrists = [
        'hand_rgb1/rgb',
        'hand_rgb2/rgb',
      ].map((key) => raw[key]).whereType<Map>().toList();
      final present = wrists.where((v) => v['connected'] == true).length;
      final ready = wrists.where((v) => v['ready'] == true).length;
      if (present == 0) return '未连接';
      if (present == 2 && ready == 2) return '双腕部已就绪';
      return '$present/2 已接入 · $ready/2 就绪';
    }
    return deviceRoleStatusLabel(status.ego);
  }

  List<Widget> _selectedModePanel(BoardStatus? status) {
    final category = c.selectedProfileCategory;
    if (category.isEmpty) {
      return [
        _section(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (status == null) const TrText('尚未收到状态'),
              TrText(
                status == null ? '连接后会在这里显示所选类型的设备。' : '等待板端识别设备。',
                style: const TextStyle(color: _muted),
              ),
            ],
          ),
        ),
      ];
    }

    final runtime =
        status?.raw['runtime_version'] == 1 || status?.raw['components'] is Map;
    if (category == 'ego') {
      return [
        _egoModeCard(status, category),
        if (c.tools.previewSupported) ...[
          const SizedBox(height: 12),
          _previewCard(status, const ['ego']),
        ],
      ];
    }
    if (category == 'ego_wrist') {
      return [
        _egoModeCard(status, category),
        if (c.tools.previewSupported) ...[
          const SizedBox(height: 12),
          _previewCard(status, const ['ego', 'hand_rgb1', 'hand_rgb2']),
        ],
      ];
    }
    if (category == 'gloves' || category == 'fingers' || category == 'wrist') {
      return [
        if (category == 'fingers')
          _fingerInitialization()
        else if (status != null &&
            runtime &&
            status.gloves['components'] is Map)
          _runtimeGloveInitialization(status)
        else
          _legacyGloveInitialization(),
        if (c.tools.previewSupported) ...[
          const SizedBox(height: 12),
          _previewCard(
            status,
            category == 'wrist'
                ? const ['ego', 'hand_rgb1', 'hand_rgb2']
                : const ['ego'],
          ),
        ],
      ];
    }

    return [
      _gripperModeCard(status, 'gripper1', '夹爪1'),
      const SizedBox(height: 12),
      _gripperModeCard(status, 'gripper2', '夹爪2'),
      const SizedBox(height: 12),
      _egoModeCard(status, category),
      if (c.tools.previewSupported) ...[
        const SizedBox(height: 12),
        _previewCard(status, const ['gripper1', 'gripper2', 'ego']),
      ],
    ];
  }

  Widget _gripperModeCard(BoardStatus? status, String role, String title) {
    final value = role == 'gripper1'
        ? status?.gripper1 ?? const <String, dynamic>{}
        : status?.gripper2 ?? const <String, dynamic>{};
    final components = _roleComponents(status, role);
    final readyCount = components
        .where((entry) => entry.value['ready'] == true)
        .length;
    final reason = value['reason']?.toString().trim() ?? '';
    return _section(
      child: Column(
        key: ValueKey('${role}_status_card'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TrText(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Flexible(
                child: TrText(
                  deviceRoleStatusLabel(
                    value,
                    sourceUnavailable: status?.deviceStatusUnavailable == true,
                  ),
                  textAlign: TextAlign.right,
                  softWrap: true,
                  style: TextStyle(
                    color: value['ready'] == true ? _green : _warning,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          TrText(
            components.isEmpty
                ? '尚未检测到组件'
                : '组件就绪 $readyCount / ${components.length}',
            style: const TextStyle(color: _muted, fontSize: 12),
          ),
          if (reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            TrText(
              reason,
              style: const TextStyle(color: _warning, fontSize: 12),
            ),
          ],
          if (components.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                key: ValueKey('${role}_component_details'),
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final entry in components)
                    _componentStatusPill(
                      _componentLabel(entry.key.split('/').last),
                      entry.value,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  List<MapEntry<String, Map<String, dynamic>>> _roleComponents(
    BoardStatus? status,
    String role,
  ) {
    final raw = status?.raw['components'];
    if (raw is! Map) return const [];
    return raw.entries
        .where(
          (entry) =>
              entry.key is String &&
              (entry.key as String).startsWith('$role/') &&
              entry.value is Map,
        )
        .map(
          (entry) => MapEntry(
            entry.key as String,
            Map<String, dynamic>.from(entry.value as Map),
          ),
        )
        .toList();
  }

  Widget _egoModeCard(BoardStatus? status, String category) {
    Map<String, dynamic>? selectedOption;
    Map<String, dynamic>? availableWithEgo;
    for (final option in c.recordingOptions) {
      if (option['id'] == c.selectedProfile) selectedOption = option;
      if (option['id'] == '${category}_ego') availableWithEgo = option;
    }
    final included = _selectedOptionIncludesEgo();
    final source = selectedOption?['ego_source']?.toString() ?? '';
    final sourceLabel = source.isEmpty || source == 'ego/yctc'
        ? '专用 ego'
        : source.startsWith('gripper1/')
        ? '夹爪1双目'
        : source.startsWith('gripper2/')
        ? '夹爪2双目'
        : source;
    final reason = availableWithEgo?['reason']?.toString().trim() ?? '';
    final withEgoReady = availableWithEgo?['ready'] == true;
    final text = category == 'ego'
        ? (c.profileSupported || status?.raw['runtime_version'] == 1
              ? deviceRoleStatusLabel(status?.ego)
              : c.gloveInitExplanation)
        : included
        ? '本次录制包含 ego · $sourceLabel'
        : withEgoReady
        ? '已就绪 · 开始录制时自动随录'
        : reason.isNotEmpty
        ? '本次未随录 · $reason'
        : '本次未随录 · 当前没有可用 ego';
    return _section(
      child: Row(
        children: [
          Icon(
            included ? Icons.check_circle_outline : Icons.info_outline,
            size: 20,
            color: included ? _green : _muted,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const TrText(
                  'ego',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                TrText(
                  text,
                  style: const TextStyle(color: _muted, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _selectedOptionIncludesEgo() {
    final selected = c.selectedProfile;
    return selected == 'ego' ||
        selected.endsWith('_ego') ||
        selected.startsWith('ego_');
  }

  Widget _previewCard(BoardStatus? status, List<String> groups) {
    return _section(
      child: ExpansionTile(
        key: const ValueKey('preview_expansion'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(top: 8),
        title: const TrText(
          '设备预览',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: const TrText(
          '展开后选择当前类型中的设备；不会读取触觉基线',
          style: TextStyle(color: _muted, fontSize: 12),
        ),
        children: [
          PreviewPanel(
            tools: c.tools,
            status: status?.raw ?? const {},
            allowedGroups: groups,
            selectedEgoLabel: c.activePreviewEgoLabel,
          ),
        ],
      ),
    );
  }

  Widget _fingerInitialization() => _section(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('指套状态'),
        TrText(c.gloveInitExplanation),
        TrText(
          '左指套 · ${c.gloveInit.left.label}',
          key: const ValueKey('glove_init_left'),
        ),
        TrText(
          '右指套 · ${c.gloveInit.right.label}',
          key: const ValueKey('glove_init_right'),
        ),
      ],
    ),
  );

  // 旧参考固件的手套能力只显示在它实际声明的协议下，绝不映射为夹爪。
  Widget _legacyGloveInitialization() => _section(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('手套磁力计初始化'),
        TrText(c.gloveInitExplanation),
        const TrText('左手套'),
        TrText(
          '${c.gloveInit.left.label} · 就绪通道 ${c.gloveInit.left.readyCount ?? 0} / 有效通道 ${c.gloveInit.left.freshCount ?? 0}',
          key: const ValueKey('glove_init_left'),
        ),
        const TrText('右手套'),
        TrText(
          '${c.gloveInit.right.label} · 就绪通道 ${c.gloveInit.right.readyCount ?? 0} / 有效通道 ${c.gloveInit.right.freshCount ?? 0}',
          key: const ValueKey('glove_init_right'),
        ),
        const TrText(
          'SDK 阈值 ≥75%，按当前有效通道计数，不固定为 16',
          key: ValueKey('glove_init_policy'),
        ),
        if (c.status?.gloves['unassigned'] is List)
          for (final entry
              in (c.status!.gloves['unassigned'] as List).whereType<Map>())
            if (entry['serial']?.toString().isNotEmpty == true)
              TrText(
                '未分配手套：${entry['serial']}'
                '${entry['firmware']?.toString().isNotEmpty == true ? ' · 固件 ${entry['firmware']}' : ''}',
                style: const TextStyle(color: _warning, fontSize: 12),
              ),
        if (c.commandResult?.code == 'glove_not_ready')
          const TrText('板端拒绝开始：手套磁力计未就绪，请初始化后等待最新状态'),
      ],
    ),
  );

  // 新运行时把左右手状态放在 devices.gloves.components。
  // 这里直接展示源码事实，不能只在可折叠的“手套组件”里显示状态字符串。
  Widget _runtimeGloveInitialization(BoardStatus status) {
    final components = Map<String, dynamic>.from(
      status.gloves['components'] as Map,
    );
    Map<String, dynamic> hand(String key) {
      final value = components[key];
      return value is Map ? Map<String, dynamic>.from(value) : const {};
    }

    final left = hand('left_hand');
    final right = hand('right_hand');
    final leftPresent = left['connected'] == true || left['state'] == 'ready';
    final rightPresent =
        right['connected'] == true || right['state'] == 'ready';
    final bothReady = left['ready'] == true && right['ready'] == true;
    final reason = status.gloves['reason'] is String
        ? status.gloves['reason'] as String
        : '';
    final explanation = !leftPresent || !rightPresent
        ? '手套未齐套：左手套和右手套都连接并初始化就绪后才能录制'
        : bothReady
        ? '左右手套初始化就绪'
        : switch (reason) {
            'no_gloves' => '未接入手套',
            'initializing' => '手套初始化中，请等待左右手完成自检',
            'stale' => '手套状态陈旧，请检查连接与供电',
            'unresolved' => '存在未识别或未分配的手套',
            _ => '手套初始化状态待确认',
          };

    String handText(String name, Map<String, dynamic> value) {
      final state = value['state']?.toString() ?? 'unknown';
      final label = switch (state) {
        'absent' => '未接入',
        'initializing' => '初始化中',
        'ready' => '初始化就绪',
        'stale' => '状态陈旧',
        _ => '状态未知',
      };
      final ready = value['ready_count'];
      final fresh = value['fresh_count'];
      final age = value['age_ms'];
      final ageText = age is int && age >= 0 ? ' · 状态年龄 ${age}ms' : '';
      return '$name · $label · 就绪通道 ${ready ?? 0} / 有效通道 ${fresh ?? 0}$ageText';
    }

    return _section(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('手套初始化'),
          TrText(explanation),
          const SizedBox(height: 6),
          TrText(
            handText('左手套', left),
            key: const ValueKey('runtime_glove_left'),
          ),
          const SizedBox(height: 4),
          TrText(
            handText('右手套', right),
            key: const ValueKey('runtime_glove_right'),
          ),
          if (left['serial']?.toString().isNotEmpty == true ||
              left['firmware']?.toString().isNotEmpty == true) ...[
            const SizedBox(height: 3),
            TrText(
              '左手套身份：${left['serial'] ?? '未知'}'
              ' · 固件 ${left['firmware'] ?? '未知'}',
              style: const TextStyle(color: _muted, fontSize: 11),
            ),
          ],
          if (right['serial']?.toString().isNotEmpty == true ||
              right['firmware']?.toString().isNotEmpty == true) ...[
            const SizedBox(height: 3),
            TrText(
              '右手套身份：${right['serial'] ?? '未知'}'
              ' · 固件 ${right['firmware'] ?? '未知'}',
              style: const TextStyle(color: _muted, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }

  Widget _baselineControls() {
    final native = c.status?.raw['runtime_version'] == 1;
    final result = c.commandResult?.action == 'baseline'
        ? c.commandResult
        : null;
    final pending = c.pendingCommand?.action == 'baseline';
    final title = result?.ok == null && result != null
        ? '执行结果未知 · 不自动重发，请检查板端'
        : result?.ok == false
        ? baselineResultExplanation(result?.code ?? '')
        : (native
              ? c.status?.raw['baseline_valid'] == true
              : c.adcBaseline.anySaved)
        ? '基线已保存'
        : c.baselineExplanation;
    return _section(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('设备基线'),
          TrText(title, key: const ValueKey('baseline_status')),
          if (!native && c.adcBaseline.supported) ...[
            for (final hand in [c.adcBaseline.left, c.adcBaseline.right])
              Wrap(
                spacing: 8,
                children: [
                  TrText(hand.serial),
                  TrText(hand.label),
                  if (c.adcBaseline.reportedBusy) TrText('${hand.frames}/10 帧'),
                ],
              ),
          ],
          if (pending || c.adcBaseline.reportedBusy)
            const LinearProgressIndicator(key: ValueKey('baseline_indicator')),
          OutlinedButton(
            key: const ValueKey('baseline_collect_button'),
            onPressed: c.canCollectBaseline
                ? () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        backgroundColor: Colors.white,
                        title: const TrText('重新采集设备基线'),
                        content: const TrText('保持触觉表面或手套不接触或按压，等待板端采集并保存。'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const TrText('取消'),
                          ),
                          FilledButton(
                            key: const ValueKey('baseline_confirm_button'),
                            onPressed: () => Navigator.pop(context, true),
                            child: const TrText('开始采集'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed == true) await _run(c.collectBaseline);
                  }
                : null,
            child: TrText(
              (native
                      ? c.status?.raw['baseline_valid'] == true
                      : c.adcBaseline.anySaved)
                  ? '重新采集基线'
                  : '采集设备基线',
            ),
          ),
        ],
      ),
    );
  }

  String? get _controlHint {
    if (_testData || c.commandPending) return null;
    if (!c.connected) return '连接设备后可录制';
    if (!c.statusFresh) return '等待最新状态';
    final runtimeHint = c.selectedProfileHint ?? runtimeStatusHint(c.status);
    if (runtimeHint != null) return runtimeHint;
    if (!c.controlSupported) return '板端录制控制尚未就绪';
    if (c.status?.state == 'BOOT_CALIB') return '标定完成后可录制';
    if (c.status?.cleaningFailedStart == true) return '开录未成功，正在清理';
    if (c.status?.state == 'FLUSHING') return '正在保存，请等待';
    if (c.status?.state == 'IDLE' && c.status?.sdMounted != true) {
      return 'SD 卡未挂载，开始录制已禁用';
    }
    if (c.status?.sdRecordingBlocked == true) {
      return c.status!.sdBlockReason;
    }
    return null;
  }

  String _sdSummary(BoardStatus? status) {
    final sd = status?.sd ?? const <String, dynamic>{};
    if (sd['mounted'] == false) return '未挂载';
    if (sd['mounted'] != true) return '尚未检测';
    if (status?.sdIsFat32 == true) return 'FAT32（不支持）';
    final bytes = status?.sdFreeBytes;
    if (bytes != null) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    final gb = _number(sd, 'free_gb');
    return gb == null ? '尚未检测' : '${gb.toStringAsFixed(2)} GB';
  }

  String _componentLabel(String id) =>
      const {
        'rgb': 'RGB相机',
        'tactile_left': '左触觉相机',
        'tactile_right': '右触觉相机',
        'yctc': 'YCTC双目',
        'grip': '夹爪状态串口',
      }[id] ??
      id;

  List<Widget> _devicesPage() {
    final manager = m;
    if (manager != null) {
      return _multiBoardDevicesPage(manager);
    }
    final devices = c.simulated
        ? <NearbyDevice>[]
        : c.devices.where((device) => device.target).toList();
    return [
      _facts([_Datum('蓝牙', _adapterLabel(c.adapterState))]),
      const SizedBox(height: 12),
      if (_linkError) ...[
        _notice(_permissionIssue ? '请在系统设置中允许附近设备 / 蓝牙权限后重试' : '连接异常，请重试或查看日志'),
        const SizedBox(height: 12),
      ],
      if (_details && _linkError) ...[
        SelectableText(
          AppStrings.of(context).text(c.message),
          style: const TextStyle(fontSize: 12, color: _muted),
        ),
        const SizedBox(height: 12),
      ],
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            key: const ValueKey('scan_button'),
            onPressed: c.simulated || c.connected
                ? null
                : () => _run(c.scanning ? c.stopScan : c.scan),
            icon: Icon(c.scanning ? Icons.stop : Icons.search, size: 18),
            label: TrText(
              c.scanning
                  ? '停止扫描'
                  : _linkError
                  ? '重试扫描'
                  : '扫描设备',
            ),
          ),
          if (c.connected || c.connecting)
            OutlinedButton.icon(
              key: const ValueKey('disconnect_button'),
              onPressed: () => _run(c.disconnect),
              icon: const Icon(Icons.link_off, size: 18),
              label: const TrText('断开连接'),
            ),
        ],
      ),
      if (c.scanning || c.connecting) ...[
        const SizedBox(height: 12),
        const LinearProgressIndicator(minHeight: 2),
      ],
      const SizedBox(height: 20),
      _title('可连接设备 · ${devices.length}'),
      if (devices.isEmpty && c.selected == null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: TrText(
            c.scanning ? '正在搜索 RV1126…' : '未发现 RV1126 设备',
            style: const TextStyle(color: _muted),
          ),
        ),
      if (c.selected != null &&
          c.selected!.target &&
          !c.simulated &&
          !devices.any((d) => d.id == c.selected!.id))
        _deviceRow(c.selected!),
      ...devices.map(_deviceRow),
    ];
  }

  List<Widget> _multiBoardDevicesPage(MultiBoardManager manager) {
    final scanner = manager.scanner;
    final boards = manager.boards;
    final discovered = manager.discoveredDevices
        .where((d) => !manager.isManaged(d.id))
        .toList();
    final scanError = RegExp(
      'permission|denied|unauthorized|权限|拒绝|失败|异常|不可用|error',
      caseSensitive: false,
    ).hasMatch('${scanner.phase} ${scanner.message}');

    return [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: manager.adapterState == 'ready'
                    ? const Color(0xFF558B73)
                    : _muted,
              ),
            ),
            const SizedBox(width: 7),
            TrText(
              '蓝牙${_adapterLabel(manager.adapterState)}',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: _muted,
              ),
            ),
            const Spacer(),
            if (boards.length >= 2)
              TextButton(
                key: const ValueKey('disconnect_all_button'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: _muted,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () => _run(manager.disconnectAll),
                child: const TrText('全部断开', style: TextStyle(fontSize: 12.5)),
              ),
            const SizedBox(width: 4),
            FilledButton.tonalIcon(
              key: const ValueKey('scan_button'),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: manager.scanning
                    ? const Color(0xFFFBF0EF)
                    : const Color(0xFFEEF4F1),
                foregroundColor: manager.scanning
                    ? const Color(0xFFB85450)
                    : const Color(0xFF3E6B5C),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () =>
                  _run(manager.scanning ? manager.stopScan : manager.scan),
              icon: Icon(
                manager.scanning ? Icons.stop_rounded : Icons.refresh_rounded,
                size: 16,
              ),
              label: TrText(
                manager.scanning ? '停止' : '扫描',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
      if (manager.scanning) ...[
        const SizedBox(height: 8),
        const LinearProgressIndicator(
          minHeight: 2,
          color: Color(0xFF3E6B5C),
          backgroundColor: Color(0xFFE6ECE9),
        ),
      ],
      if (scanError) ...[
        const SizedBox(height: 10),
        _notice(
          RegExp('permission|denied|unauthorized|权限|拒绝', caseSensitive: false)
                  .hasMatch('${scanner.phase} ${scanner.message}')
              ? '请在系统设置中允许附近设备 / 蓝牙权限后重试'
              : '扫描异常，请重试或查看日志',
        ),
      ],
      if (boards.isNotEmpty) ...[
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: TrText(
            '已连接采集盒 · ${boards.length}',
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: _muted,
            ),
          ),
        ),
        _cleanCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Column(
            children: [
              for (var i = 0; i < boards.length; i++) ...[
                if (i > 0) const Divider(height: 1, color: Color(0xFFF0F2F5)),
                _connectedBoardRow(manager, boards[i]),
              ],
            ],
          ),
        ),
      ],
      const SizedBox(height: 16),
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 6),
        child: TrText(
          '附近采集盒 · ${discovered.length}',
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: _muted,
          ),
        ),
      ),
      _cleanCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: discovered.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: TrText(
                  manager.scanning
                      ? '正在搜索附近的 stouch-conllect 采集盒…'
                      : '点击右上角“扫描”查找附近采集盒',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _muted, fontSize: 13),
                ),
              )
            : Column(
                children: [
                  for (var i = 0; i < discovered.length; i++) ...[
                    if (i > 0)
                      const Divider(height: 1, color: Color(0xFFF0F2F5)),
                    _nearbyBoardRow(manager, discovered[i]),
                  ],
                ],
              ),
      ),
    ];
  }

  Widget _connectedBoardRow(MultiBoardManager manager, BoardSlot slot) {
    final active = slot.id == manager.activeBoardId;
    final recording = slot.isRecording;
    final ctrl = slot.controller;
    return InkWell(
      key: ValueKey('managed_board_${slot.id}'),
      borderRadius: BorderRadius.circular(10),
      onTap: () {
        manager.selectBoard(slot.id);
        setState(() => _page = 0);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 2),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: !ctrl.connected
                    ? const Color(0xFF9E7037)
                    : recording
                    ? const Color(0xFFB85450)
                    : const Color(0xFF558B73),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          slot.displayName,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                            color: Color(0xFF2C333A),
                          ),
                        ),
                      ),
                      if (active) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFEEF4F1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const TrText(
                            '当前',
                            style: TextStyle(
                              color: Color(0xFF3E6B5C),
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  TrText(
                    recording
                        ? '${slot.shortStatus} · ${ctrl.recordingDuration}'
                        : slot.shortStatus,
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                  if (!ctrl.connected && ctrl.message.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: TrText(
                        ctrl.message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF9E7037),
                          fontSize: 11,
                        ),
                      ),
                    ),
                  if (_details)
                    Text(
                      slot.id,
                      style: const TextStyle(color: _muted, fontSize: 11),
                    ),
                ],
              ),
            ),
            if (!active)
              TextButton(
                key: ValueKey('activate_board_${slot.id}'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: const Color(0xFF3E6B5C),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () {
                  manager.selectBoard(slot.id);
                  setState(() => _page = 0);
                },
                child: const TrText('切换', style: TextStyle(fontSize: 12.5)),
              ),
            IconButton(
              key: ValueKey('disconnect_board_${slot.id}'),
              visualDensity: VisualDensity.compact,
              tooltip: AppStrings.of(context).text('断开连接'),
              onPressed: () => _run(() => manager.disconnectBoard(slot.id)),
              icon: const Icon(
                Icons.link_off_rounded,
                size: 18,
                color: _muted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _nearbyBoardRow(MultiBoardManager manager, NearbyDevice device) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: const Color(0xFFF4F6F8),
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Icon(
                Icons.developer_board_outlined,
                size: 17,
                color: _muted,
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device.name.isEmpty ? 'stouch-conllect' : device.name,
                    style: const TextStyle(
                      fontWeight: FontWeight.w500,
                      fontSize: 14,
                      color: Color(0xFF2C333A),
                    ),
                  ),
                  if (_details)
                    Text(
                      '${device.id} · ${device.rssi} dBm',
                      style: const TextStyle(fontSize: 11.5, color: _muted),
                    ),
                ],
              ),
            ),
            OutlinedButton(
              key: ValueKey('connect_${device.id}'),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                foregroundColor: const Color(0xFF3E6B5C),
                side: const BorderSide(color: Color(0xFFC2D4CC)),
                backgroundColor: const Color(0xFFEEF4F1),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () => _run(() => manager.connectBoard(device)),
              child: const TrText(
                '连接',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );

  Widget _deviceRow(NearbyDevice device) {
    final selected = c.selected?.id == device.id;
    final active = selected && c.connected;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: _line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TrText(
            device.name.isEmpty ? 'RV1126' : device.name,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if (_details) ...[
            const SizedBox(height: 4),
            SelectableText(
              '${device.id}\n${AppStrings.of(context).text('信号')} ${device.rssi} dBm',
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: ValueKey('connect_${device.id}'),
              onPressed: active || c.connecting || c.connected || c.simulated
                  ? null
                  : () => _run(() => c.connect(device)),
              child: TrText(
                active
                    ? '已连接'
                    : selected && c.connecting
                    ? '连接中…'
                    : '连接',
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _logsPage() => [
    _switchRow(
      title: '本机状态日志',
      switchKey: 'logging_switch',
      value: c.logging,
      onChanged: _logBusy ? null : _changeLogging,
    ),
    _facts([
      _Datum('接收条数', '${c.records}'),
      if (c.logPath != null)
        _Datum('日志目录', _details ? c.logPath! : _shortPath(c.logPath!)),
    ]),
    const SizedBox(height: 12),
    Align(
      alignment: Alignment.centerLeft,
      child: FilledButton.icon(
        key: const ValueKey('export_button'),
        onPressed: _exportBusy ? null : _export,
        icon: const Icon(Icons.ios_share, size: 18),
        label: TrText(_exportBusy ? '正在导出…' : '导出 CSV + JSONL'),
      ),
    ),
    const SizedBox(height: 20),
    _title('最近事件'),
    if (c.events.isEmpty)
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: TrText('暂无事件', style: TextStyle(color: _muted)),
      ),
    ...c.events
        .take(100)
        .map(
          (event) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: SelectableText(
              AppStrings.of(context).text(event),
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
          ),
        ),
    if (c.sessionReport['last_error'] != null &&
        '${c.sessionReport['last_error']}'.trim().isNotEmpty)
      SelectableText(
        AppStrings.of(context).text('采集错误：${c.sessionReport['last_error']}'),
      ),
    if (c.commandResult != null)
      SelectableText(
        AppStrings.of(context).text(
          '指令结果：${c.commandResult!.message}\n指令 ID：${c.commandResult!.id}',
        ),
      ),
  ];

  Widget _technicalDetails(BoardStatus? status) {
    // 新版板端以 components 为准；不能只依赖 runtime_version，
    // 否则字段版本稍有差异时，在线设备会被旧顶层字段渲染成一排横线。
    final runtime =
        status?.raw['runtime_version'] == 1 || status?.raw['components'] is Map;
    final category = c.selectedProfileCategory;
    final includesEgo = c.selectedProfile.endsWith('_ego');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('详细信息'),
        _facts([
          _Datum('接收序列', '${status?.seq ?? '—'}'),
          _Datum('接收条数', '${c.records}'),
          _Datum('状态消息缺口', '${c.missing}'),
          _Datum('接收帧数', '${c.frames}'),
          _Datum('异常帧', '${c.badFrames}'),
          _Datum('丢弃消息', '${c.droppedMessages}'),
          _Datum('重连次数', '${c.reconnects}'),
          _Datum('最近接收', c.lastReceived?.toLocal().toString() ?? '—'),
          _Datum('原始采集状态', status?.state ?? '—'),
          _Datum('完整录制路径', text(c.sessionReport, 'path')),
          _Datum('采集错误', text(c.sessionReport, 'last_error')),
          if (c.adcBaseline.supported) ...[
            _Datum(
              '左手基线序列号',
              c.adcBaseline.left.serial.isEmpty
                  ? '—'
                  : c.adcBaseline.left.serial,
            ),
            _Datum(
              '右手基线序列号',
              c.adcBaseline.right.serial.isEmpty
                  ? '—'
                  : c.adcBaseline.right.serial,
            ),
            _Datum('左手基线帧数', '${c.adcBaseline.left.frames}/10'),
            _Datum('右手基线帧数', '${c.adcBaseline.right.frames}/10'),
          ],
          if (c.commandResult?.action == 'baseline')
            _Datum('最近基线指令 ID', c.commandResult!.id),
          if (c.pendingCommand != null)
            _Datum('待确认指令 ID', c.pendingCommand!.id),
          if (c.commandResult != null) ...[
            _Datum('指令 ID', c.commandResult!.id),
            _Datum('指令结果', c.commandResult!.message),
            _Datum('确认采集编号', text(c.commandResult!.report, 'current_take')),
            _Datum('确认完整路径', text(c.commandResult!.report, 'path')),
            _Datum('确认错误', text(c.commandResult!.report, 'last_error')),
          ],
        ]),
        if (status != null) ...[
          const SizedBox(height: 16),
          _title('SD 存储'),
          _facts([
            _Datum(
              '挂载状态',
              status.sd['mounted'] == true
                  ? '已挂载'
                  : status.sd['mounted'] == false
                  ? '未挂载'
                  : '尚未检测',
              warning: status.sd['mounted'] == false,
            ),
            _Datum(
              '写入状态',
              status.sd['writable'] == true
                  ? '可写'
                  : status.sd['writable'] == false
                  ? '只读/不可写'
                  : '尚未检测',
            ),
            _Datum(
              '文件系统',
              status.sd['filesystem']?.toString() ??
                  status.sd['fstype']?.toString() ??
                  '—',
            ),
            _Datum('可用空间', _bytesLabel(status.sdFreeBytes)),
            _Datum(
              '录制允许',
              status.sd['recording_allowed'] == true
                  ? '是'
                  : status.sd['recording_allowed'] == false
                  ? '否'
                  : '尚未检测',
            ),
            if (status.sd['device'] != null)
              _Datum('SD 设备', text(status.sd, 'device')),
            if (status.sd['mount'] != null)
              _Datum('挂载点', text(status.sd, 'mount')),
          ]),
          if (runtime && includesEgo)
            ..._runtimeRoleDetails(status, 'ego', 'ego', status.ego)
          else if (!runtime && (category == 'grippers' || includesEgo)) ...[
            const SizedBox(height: 16),
            _title('双目相机'),
            _facts([
              _Datum('相机序列号', text(status.camera, 'serial')),
              _Datum('USB 序列号', text(status.camera, 'usb_serial')),
              _Datum('相机型号', text(status.camera, 'product')),
              if ((status.camera['firmware']?.toString().isNotEmpty ?? false) ||
                  (status.ego['firmware']?.toString().isNotEmpty ?? false))
                _Datum(
                  '固件版本',
                  status.camera['firmware']?.toString().isNotEmpty == true
                      ? status.camera['firmware'].toString()
                      : status.ego['firmware'].toString(),
                ),
              if (status.camera['supported_versions']?.toString().isNotEmpty ==
                  true)
                _Datum(
                  '支持版本',
                  status.camera['supported_versions'].toString(),
                ),
              _Datum('制造商', text(status.camera, 'manufacturer')),
              _Datum('标定时间', text(status.camera, 'acquired_at')),
              _Datum('双目基线', _capacity(status.camera, 'baseline_m', 'm')),
            ]),
          ],
          // 详细信息只展开当前录制类型。手套初始化与身份信息已经放在
          // 上方“手套录制”区域，不再在这里重复铺一遍。
          if (runtime && category == 'grippers') ...[
            ..._runtimeRoleDetails(status, 'gripper1', '夹爪1', status.gripper1),
            ..._runtimeRoleDetails(status, 'gripper2', '夹爪2', status.gripper2),
          ],
          const SizedBox(height: 16),
          _title('开发板'),
          _facts([
            _Datum('设备名称', text(status.raw, 'device')),
            _Datum('App 版本', widget.appVersion),
            if (status.serviceVersion.isNotEmpty)
              _Datum('采集盒版本', status.serviceVersion),
            if (status.sdkVersion.isNotEmpty)
              _Datum('SDK 版本', status.sdkVersion),
            if (runtime) _Datum('运行模式', text(status.raw, 'acquisition_mode')),
            if (runtime) _Datum('运行时版本', text(status.raw, 'runtime_version')),
            if (runtime) _Datum('下一录制编号', text(status.raw, 'next_take')),
            if (status.raw['soc_temp_c'] != null)
              _Datum('温度', _capacity(status.raw, 'soc_temp_c', '°C')),
            if (status.raw['uptime_s'] != null)
              _Datum('运行秒数', text(status.raw, 'uptime_s')),
            if (status.recordings['count'] != null)
              _Datum('录制数量', text(status.recordings, 'count')),
            if (status.recordings['latest'] != null)
              _Datum('最近录制', text(status.recordings, 'latest')),
          ]),
        ],
      ],
    );
  }

  List<Widget> _runtimeRoleDetails(
    BoardStatus status,
    String role,
    String title,
    Map<String, dynamic> value,
  ) {
    final rawComponents = status.raw['components'];
    final components = rawComponents is Map
        ? rawComponents.entries
              .where(
                (entry) =>
                    entry.key is String &&
                    (entry.key as String).startsWith('$role/') &&
                    entry.value is Map,
              )
              .toList()
        : const <MapEntry<dynamic, dynamic>>[];
    final readyCount = components
        .where((entry) => (entry.value as Map)['ready'] == true)
        .length;
    final connected =
        value['connected'] == true ||
        components.any((entry) => (entry.value as Map)['connected'] == true);
    final ready =
        value['ready'] == true ||
        (components.isNotEmpty &&
            components.every((entry) => (entry.value as Map)['ready'] == true));
    final boardState = value['state']?.toString().trim() ?? '';
    final state = boardState.isNotEmpty
        ? boardState
        : ready
        ? 'ready'
        : connected
        ? 'initializing'
        : components.isNotEmpty
        ? 'missing'
        : 'unknown';
    final suppliedReason = value['reason']?.toString().trim() ?? '';
    var missingCount = 0, faultCount = 0, initializingCount = 0;
    var waitingCount = 0;
    for (final entry in components) {
      final component = Map<String, dynamic>.from(entry.value as Map);
      final state = _componentShortStateText(component);
      if (state == '未连接') {
        missingCount++;
      } else if (state == '故障') {
        faultCount++;
      } else if (state == '初始化中') {
        initializingCount++;
      } else if (state == '待初始化') {
        waitingCount++;
      }
    }
    final summaryParts = <String>[
      if (missingCount > 0) '$missingCount项未连接',
      if (faultCount > 0) '$faultCount项故障',
      if (initializingCount > 0) '$initializingCount项初始化中',
      if (waitingCount > 0) '$waitingCount项待初始化',
    ];
    final derivedReason = summaryParts.join(' · ');
    final reason = suppliedReason.isNotEmpty ? suppliedReason : derivedReason;
    return [
      const SizedBox(height: 16),
      _title('$title信息'),
      _facts([
        _Datum(
          '连接状态',
          connected ? '已连接' : '未连接',
          good: connected,
          warning: !connected,
        ),
        _Datum(
          '初始化状态',
          ready
              ? '已就绪'
              : connected
              ? '未就绪'
              : '未连接',
          good: ready,
          warning: !connected,
        ),
        _Datum('设备状态', state),
        if (components.isNotEmpty)
          _Datum('组件就绪', '$readyCount / ${components.length}'),
        if (reason.isNotEmpty) _Datum('原因', reason),
        if (value['serial']?.toString().isNotEmpty == true)
          _Datum('设备序列号', value['serial'].toString()),
        if (value['firmware']?.toString().isNotEmpty == true)
          _Datum('固件版本', value['firmware'].toString()),
        if (value['tty']?.toString().isNotEmpty == true)
          _Datum('串口', value['tty'].toString()),
        for (final entry in components) ...[
          _Datum(
            _componentLabel((entry.key as String).split('/').last),
            _componentShortStateText(
              Map<String, dynamic>.from(entry.value as Map),
            ),
          ),
          if ((entry.value as Map)['error']?.toString().trim().isNotEmpty ??
              false)
            _Datum(
              '${_componentLabel((entry.key as String).split('/').last)}错误',
              entry.value['error'].toString(),
            ),
        ],
      ]),
    ];
  }

  // 主卡片只显示短状态。组件具体错误在“详细信息”里完整展示，
  // 避免多个组件同时故障时，长错误文本把一行挤爆。
  String _componentShortStateText(Map<String, dynamic> value) {
    if (value['ready'] == true) return '就绪';
    if (value['connected'] == false || value['state'] == 'missing') {
      return '未连接';
    }
    if ((value['error']?.toString().trim().isNotEmpty ?? false) ||
        value['state'] == 'fault') {
      return '故障';
    }
    return switch (value['state']?.toString()) {
      'initializing' => '初始化中',
      'waiting_initialization' => '待初始化',
      'ready' => '确认中',
      _ => '未检测',
    };
  }

  Color _componentShortStateColor(Map<String, dynamic> value) =>
      value['ready'] == true ? _green : _warning;

  Widget _componentStatusPill(String name, Map<String, dynamic> value) {
    final color = _componentShortStateColor(value);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withAlpha(18),
        border: Border.all(color: color.withAlpha(72)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: TrText(
        '$name · ${_componentShortStateText(value)}',
        maxLines: 2,
        softWrap: true,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: color, fontSize: 12, height: 1.2),
      ),
    );
  }

  String _bytesLabel(int? bytes) {
    if (bytes == null) return '尚未检测';
    final gib = bytes / (1024 * 1024 * 1024);
    return '${gib.toStringAsFixed(2)} GB';
  }

  Widget _title(String label) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: TrText(
      label,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
  );

  Widget _section({required Widget child}) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      border: Border.all(color: _line),
      borderRadius: BorderRadius.circular(12),
    ),
    child: child,
  );

  Widget _facts(List<_Datum> data, {bool bordered = false}) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final columns = constraints.maxWidth >= 560 && scale <= 1.5 ? 2 : 1;
      final width = (constraints.maxWidth - (columns - 1) * 20) / columns;
      return Wrap(
        spacing: 20,
        runSpacing: 0,
        children: data
            .map(
              (datum) => Container(
                width: width,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: bordered
                    ? const BoxDecoration(
                        border: Border(bottom: BorderSide(color: _line)),
                      )
                    : null,
                child: scale > 1.5
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TrText(
                            datum.label,
                            style: const TextStyle(color: _muted, fontSize: 12),
                          ),
                          const SizedBox(height: 3),
                          _datumValue(datum),
                        ],
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 96,
                            child: TrText(
                              datum.label,
                              style: const TextStyle(
                                color: _muted,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: _datumValue(datum)),
                        ],
                      ),
              ),
            )
            .toList(),
      );
    },
  );

  Widget _datumValue(_Datum datum) => TrText(
    datum.value,
    style: TextStyle(
      fontSize: 14,
      color: datum.warning
          ? _warning
          : datum.good && !_testData && c.connected && c.statusFresh
          ? _green
          : _ink,
    ),
  );

  Widget _notice(String message, {Key? key}) => Container(
    key: key,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: const Color(0xFFFFF8ED),
      borderRadius: BorderRadius.circular(8),
    ),
    child: TrText(
      message,
      style: const TextStyle(color: _warning, fontSize: 12),
    ),
  );

  Widget _switchRow({
    required String title,
    required String switchKey,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(child: TrText(title, style: const TextStyle(fontSize: 14))),
        const SizedBox(width: 8),
        Semantics(
          label: AppStrings.of(context).text(title),
          child: Switch(
            key: ValueKey(switchKey),
            value: value,
            onChanged: onChanged,
          ),
        ),
      ],
    ),
  );

  double? _number(Map<String, dynamic> map, String key) {
    final value = map[key];
    final number = value is num ? value.toDouble() : double.tryParse('$value');
    return number != null && number.isFinite && number >= 0 ? number : null;
  }

  String _capacity(Map<String, dynamic> map, String key, String unit) {
    final value = _number(map, key);
    return value == null ? '—' : '${value.toStringAsFixed(2)} $unit';
  }

  String _shortPath(String path) {
    if (path == '—') return path;
    final parts = path
        .replaceAll('\\', '/')
        .split('/')
        .where((part) => part.isNotEmpty);
    if (parts.isEmpty) return '—';
    final name = parts.last;
    return name.length <= 32
        ? name
        : '${name.substring(0, 14)}…${name.substring(name.length - 14)}';
  }

  String _adapterLabel(String value) =>
      const {
        'ready': '已就绪',
        'on': '已开启',
        'off': '已关闭',
        'unavailable': '不可用',
        'unauthorized': '未授权',
        'turningOn': '开启中',
        'turningOff': '关闭中',
      }[value] ??
      '未知';
}

class _Datum {
  const _Datum(
    this.label,
    this.value, {
    this.warning = false,
    this.good = false,
  });
  final String label;
  final String value;
  final bool warning;
  final bool good;
}
