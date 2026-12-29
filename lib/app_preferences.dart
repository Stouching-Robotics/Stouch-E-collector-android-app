// 文件职责（阅读导航）
// 保存本地显示偏好，与真实设备/录制状态分开管理。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

enum AppLanguage { english, chinese }

/// Select the first-launch language when building an APK; saved choices win.
const defaultAppLanguage =
    String.fromEnvironment('APP_DEFAULT_LANGUAGE', defaultValue: 'en') == 'zh'
    ? AppLanguage.chinese
    : AppLanguage.english;

/// Local display preferences, deliberately independent of BLE/recording state.
class AppPreferences extends ChangeNotifier {
  AppPreferences({
    this.directoryProvider,
    this.persist = true,
    AppLanguage language = defaultAppLanguage,
  }) : _language = language,
       _defaultLanguage = language;

  final Future<Directory> Function()? directoryProvider;
  final bool persist;
  bool _detailedInformation = false;
  AppLanguage _language;
  final AppLanguage _defaultLanguage;
  bool _disposed = false;
  Future<void>? _loaded;
  Future<void> _tail = Future<void>.value();

  bool get detailedInformation => _detailedInformation;
  AppLanguage get language => _language;

  Future<File> _file() async {
    final directory =
        await (directoryProvider?.call() ?? getApplicationDocumentsDirectory());
    return File('${directory.path}/display_preferences.json');
  }

  Future<void> load() => _loaded ??= _read();

  Future<void> _read() async {
    if (!persist || _disposed) return;
    final file = await _file();
    if (!await file.exists()) return;
    try {
      final value = jsonDecode(await file.readAsString());
      // Unknown fields/versions and invalid values never enable detailed mode.
      final enabled =
          value is Map &&
          value['version'] == 1 &&
          value['detailedInformation'] == true;
      final savedLanguage = value is Map && value['version'] == 1
          ? value['language']
          : null;
      final language = switch (savedLanguage) {
        'zh' => AppLanguage.chinese,
        'en' => AppLanguage.english,
        _ => _defaultLanguage,
      };
      if (!_disposed &&
          (enabled != _detailedInformation || language != _language)) {
        _detailedInformation = enabled;
        _language = language;
        notifyListeners();
      }
    } on FormatException {
      // A damaged display file must not prevent scanning or recording.
    }
  }

  Future<void> setDetailedInformation(bool value) => _save(details: value);

  Future<void> setLanguage(AppLanguage value) => _save(language: value);

  Future<void> _save({bool? details, AppLanguage? language}) {
    final task = _tail.then((_) async {
      if (_disposed) return;
      await load();
      if (_disposed) return;
      final nextDetails = details ?? _detailedInformation;
      final nextLanguage = language ?? _language;
      if (nextDetails == _detailedInformation && nextLanguage == _language) {
        return;
      }
      if (persist) {
        final file = await _file();
        await file.parent.create(recursive: true);
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(
          jsonEncode({
            'version': 1,
            'detailedInformation': nextDetails,
            'language': nextLanguage == AppLanguage.chinese ? 'zh' : 'en',
          }),
          flush: true,
        );
        await temporary.rename(file.path);
      }
      if (!_disposed) {
        _detailedInformation = nextDetails;
        _language = nextLanguage;
        notifyListeners();
      }
    });
    _tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
