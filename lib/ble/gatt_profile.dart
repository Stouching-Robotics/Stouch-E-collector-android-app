// 文件职责（阅读导航）
// 把 Android 发现到的 GATT 服务解析成一组确定的 Characteristic 实例。
// 关键点：后续订阅、读取、写入都直接使用已选中的实例，不再让插件按 UUID 猜测。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../auxiliary/auxiliary_client.dart';
import '../protocol.dart';
import '../recording/recording_control.dart';

/// 一次 BLE 连接内解析完成的 RV1126 服务配置。
///
/// 每次重连都必须重新解析。Service/Characteristic 句柄只对当前 GATT 连接有效。
class RvcGattProfile {
  const RvcGattProfile._({
    required this.service,
    required this.info,
    required this.event,
    required this.status,
    required this.control,
    required this.auxiliaryRead,
    required this.auxiliaryWrite,
    required int order,
  }) : _order = order;

  final Service service;
  final Characteristic info;
  final Characteristic event;
  final Characteristic? status;
  final Characteristic? control;
  final Characteristic? auxiliaryRead;
  final Characteristic? auxiliaryWrite;
  final int _order;

  bool get canControl => control?.isWritableWithResponse == true;

  /// 按协议 UUID 返回本次连接已经选定的具体实例。
  ///
  /// 这里只做本地 Map 式查找，不会再调用插件的 resolveSingle。
  Characteristic? characteristic(String uuid) {
    if (uuid == statusUuid) return status;
    if (uuid == eventUuid) return event;
    if (uuid == infoUuid) return info;
    if (uuid == controlUuid) return control;
    if (uuid == auxiliaryWriteUuid) return auxiliaryWrite;
    if (uuid == auxiliaryReadUuid) return auxiliaryRead;
    return null;
  }

  /// 从插件的服务发现结果中选出可用配置。
  ///
  /// Android 偶尔会同时返回新旧两套相同 UUID 的 Service。仅比较 UUID 无法
  /// 判断哪一套属于当前连接，因此有多个候选时会读取 INFO 并校验协议字段。
  static Future<RvcGattProfile> resolve({
    required FlutterReactiveBle ble,
    required String deviceId,
    Duration probeTimeout = const Duration(seconds: 2),
    int maxProbeCandidates = 8,
  }) async {
    final services = await ble.getDiscoveredServices(deviceId);
    final candidates = candidatesForServices(services)
      ..sort((left, right) {
        final byScore = right._score.compareTo(left._score);
        return byScore != 0 ? byScore : left._order.compareTo(right._order);
      });

    if (candidates.isEmpty) {
      throw RvcGattProfileException(
        '未找到完整的 RV1126 GATT 服务：'
        'services=${services.length}, serviceUuid=$serviceUuid',
      );
    }
    if (candidates.length == 1) {
      debugPrint(
        'RV1126 BLE GATT: services=${services.length}, chosen='
        '${candidates.single.event}',
      );
      return candidates.single;
    }

    final live = <RvcGattProfile>[];
    final failures = <String>[];
    for (final candidate in candidates.take(maxProbeCandidates)) {
      try {
        final bytes = await candidate.info.read().timeout(probeTimeout);
        if (_isRvcInfo(bytes)) {
          live.add(candidate);
        } else {
          failures.add('INFO协议不匹配: ${candidate.info}');
        }
      } catch (error) {
        failures.add('INFO读取失败: ${candidate.info}: $error');
      }
    }

    if (live.isNotEmpty) {
      // 多个实例都能返回有效 INFO 时优先采用完整度最高、顺序稳定的第一个；
      // 仍保留日志，便于后续从现场日志确认 Android 是否继续制造重复实例。
      if (live.length > 1) {
        debugPrint(
          'RV1126 BLE GATT: ${live.length} 个候选均可读取 INFO，'
          '选择第一个 ${live.first.event}',
        );
      }
      debugPrint(
        'RV1126 BLE GATT: services=${services.length}, '
        'candidates=${candidates.length}, live=${live.length}, '
        'chosen=${live.first.event}',
      );
      return live.first;
    }

    // 唯一候选已在上面直接返回，旧板端兼容路径不会被这里破坏。
    // 存在多个候选却都无法验活时必须显式失败，不能再次猜一个实例。
    throw RvcGattProfileException(
      '发现 ${candidates.length} 个相同 UUID 的 GATT 服务，'
      '但均无法通过 INFO 验活；拒绝随机选择。'
      '${failures.join(' | ')}',
    );
  }

  /// 纯解析函数，便于在没有真实 BLE 硬件的单元测试中验证重复实例选择。
  @visibleForTesting
  static List<RvcGattProfile> candidatesForServices(
    Iterable<Service> services,
  ) {
    final wantedService = Uuid.parse(serviceUuid);
    final wantedStatus = Uuid.parse(statusUuid);
    final wantedEvent = Uuid.parse(eventUuid);
    final wantedInfo = Uuid.parse(infoUuid);
    final wantedControl = Uuid.parse(controlUuid);
    final wantedAuxWrite = Uuid.parse(auxiliaryWriteUuid);
    final wantedAuxRead = Uuid.parse(auxiliaryReadUuid);
    final result = <RvcGattProfile>[];
    var order = 0;

    for (final service in services.where((item) => item.id == wantedService)) {
      Characteristic? select(
        Uuid uuid,
        bool Function(Characteristic value) usable,
      ) {
        final matches = service.characteristics
            .where((item) => item.id == uuid)
            .toList(growable: false);
        for (final match in matches) {
          if (usable(match)) return match;
        }
        return null;
      }

      final event = select(wantedEvent, (item) => item.isNotifiable);
      final info = select(wantedInfo, (item) => item.isReadable);
      // EVENT 和 INFO 是监控与连接验活的最小集合。CONTROL/扩展接口允许旧板端缺失。
      if (event == null || info == null) continue;

      final status = select(wantedStatus, (item) => item.isReadable);
      final control = select(
        wantedControl,
        (item) => item.isWritableWithResponse,
      );
      final auxiliaryWrite = select(
        wantedAuxWrite,
        (item) => item.isWritableWithResponse,
      );
      final auxiliaryRead = select(wantedAuxRead, (item) => item.isReadable);

      result.add(
        RvcGattProfile._(
          service: service,
          info: info,
          event: event,
          status: status,
          control: control,
          auxiliaryRead: auxiliaryRead,
          auxiliaryWrite: auxiliaryWrite,
          order: order++,
        ),
      );
    }
    return result;
  }

  int get _score =>
      8 +
      (status != null ? 1 : 0) +
      (control != null ? 2 : 0) +
      (auxiliaryRead != null ? 1 : 0) +
      (auxiliaryWrite != null ? 1 : 0);

  static bool _isRvcInfo(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) return false;
      final protocol = decoded['protocol'];
      if (protocol is String && protocol.startsWith('rvcollect_ble/')) {
        return true;
      }
      // 兼容板端 bt_gatt_server.py 上报的 INFO 格式：{"device":"stouch-conllect-...","camera":...}
      return isBoardName(decoded['device']);
    } catch (_) {
      return false;
    }
  }
}

class RvcGattProfileException implements Exception {
  const RvcGattProfileException(this.message);

  final String message;

  @override
  String toString() => message;
}
