// 文件职责（阅读导航）
// 定义夹爪1、夹爪2、ego、手套角色及旧字段兼容，按身份编号而非身体左右。
// 链路：界面 → controller → BLE传输/协议 → 板端控制器；手机不直接操作相机。

/// 录制系统按身份区分夹爪1、夹爪2、ego及手套。
///
/// 夹爪按稳定设备身份编号，编号不表达身体左右侧。
/// tactile_left/tactile_right只表示同一夹爪内部的触觉相机侧别。
/// App展示板端角色，不根据USB或蓝牙枚举顺序猜测设备归属。
enum DeviceRole { ego, gripper1, gripper2, gloves }

extension DeviceRoleText on DeviceRole {
  String get key => switch (this) {
    DeviceRole.gloves => 'gloves',
    DeviceRole.ego => 'ego',
    DeviceRole.gripper1 => 'gripper1',
    DeviceRole.gripper2 => 'gripper2',
  };

  String get label => switch (this) {
    DeviceRole.gloves => '手套',
    DeviceRole.ego => 'ego',
    DeviceRole.gripper1 => '夹爪1',
    DeviceRole.gripper2 => '夹爪2',
  };
}

/// 从板端 status 中读取角色信息，兼容正在迁移的旧字段。
Map<String, dynamic> roleFromStatus(Map<String, dynamic> raw, DeviceRole role) {
  final devices = raw['devices'];
  if (devices is Map) {
    final value = devices[role.key];
    if (value is Map) {
      return _withComponentState(raw, role, Map<String, dynamic>.from(value));
    }
  }
  // 旧重构服务使用左右命名；只兼容字段名，绝不把手套映射成夹爪。
  if (devices is Map) {
    final alias = switch (role) {
      DeviceRole.gripper1 => 'left_gripper',
      DeviceRole.gripper2 => 'right_gripper',
      _ => role.key,
    };
    final old = devices[alias];
    if (old is Map) {
      return _withComponentState(raw, role, Map<String, dynamic>.from(old));
    }
  }
  if (role == DeviceRole.gloves && raw['gloves'] is Map) {
    return Map<String, dynamic>.from(raw['gloves'] as Map);
  }
  if (role == DeviceRole.ego && raw['camera'] is Map) {
    return Map<String, dynamic>.from(raw['camera'] as Map);
  }
  return <String, dynamic>{};
}

/// 组件名称在角色摘要和展开列表中保持一致，避免只报“某设备未就绪”。
String componentDisplayName(String name) =>
    const {
      'rgb': 'RGB相机',
      'tactile_left': '左触觉相机',
      'tactile_right': '右触觉相机',
      'yctc': 'YCTC双目',
      'grip': '夹爪状态串口',
    }[name] ??
    name;

/// 优先使用板端组件事实；兼容尚未发送角色state/reason的上一版板端。
/// 缺失优先于初始化，不能因为同一夹爪有其他组件在线就把整组标成待初始化。
Map<String, dynamic> _withComponentState(
  Map<String, dynamic> raw,
  DeviceRole role,
  Map<String, dynamic> value,
) {
  if (role == DeviceRole.gloves || raw['components'] is! Map) return value;
  final items = (raw['components'] as Map).entries
      .where(
        (e) =>
            e.key is String &&
            (e.key as String).startsWith('${role.key}/') &&
            e.value is Map,
      )
      .toList();
  if (items.isEmpty) return value;
  final missing = <String>[],
      faults = <String>[],
      pending = <String>[],
      working = <String>[];
  var connected = false;
  for (final e in items) {
    final c = e.value as Map,
        name = componentDisplayName((e.key as String).split('/').last);
    connected |= c['connected'] == true;
    if (c['connected'] == false || c['state'] == 'missing') {
      missing.add(name);
    } else if (c['state'] == 'fault') {
      final error = c['error']?.toString().trim() ?? '';
      faults.add(error.isEmpty ? name : '$name：$error');
    } else if (c['state'] == 'initializing') {
      working.add(name);
    } else if (c['state'] == 'waiting_initialization') {
      pending.add(name);
    }
  }
  // 主界面只显示可扫描的短摘要，具体组件名称和错误放在组件明细中。
  // 单组件异常保留设备名；多组件异常只报告数量，避免把整行文字撑爆。
  String summarize(List<String> names, String singleSuffix, String multiSuffix) {
    if (names.length == 1) return '${names.first}$singleSuffix';
    return '${names.length}个组件$multiSuffix';
  }
  if (!connected &&
      items.every((e) => (e.value as Map)['connected'] == false)) {
    return {
      ...value,
      'connected': false,
      'ready': false,
      'state': 'missing',
      'reason': '未连接',
    };
  }
  if (missing.isNotEmpty) {
    return {
      ...value,
      'ready': false,
      'state': 'incomplete',
      'reason': summarize(missing, '未连接', '未连接'),
    };
  }
  if (faults.isNotEmpty) {
    return {
      ...value,
      'ready': false,
      'state': 'fault',
      'reason': faults.length == 1 ? faults.first : '${faults.length}个组件故障',
    };
  }
  if (working.isNotEmpty) {
    return {
      ...value,
      'ready': false,
      'state': 'initializing',
      'reason': summarize(working, '初始化中', '正在初始化'),
    };
  }
  if (pending.isNotEmpty) {
    return {
      ...value,
      'ready': false,
      'state': 'waiting_initialization',
      'reason': summarize(pending, '待初始化', '待初始化'),
    };
  }
  return value;
}
