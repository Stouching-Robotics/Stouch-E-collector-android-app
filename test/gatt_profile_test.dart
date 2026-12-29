import 'dart:convert';

import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/auxiliary/auxiliary_client.dart';
import 'package:rv1126_monitor/ble/gatt_profile.dart';
import 'package:rv1126_monitor/protocol.dart';
import 'package:rv1126_monitor/recording/recording_control.dart';

class _TestService extends Fake implements Service {
  _TestService(this.label, this.characteristics);

  final String label;

  @override
  final Uuid id = Uuid.parse(serviceUuid);

  @override
  final String deviceId = 'board';

  @override
  final List<Characteristic> characteristics;

  @override
  String toString() => 'Service($label)';
}

class _TestCharacteristic extends Fake implements Characteristic {
  _TestCharacteristic({
    required this.id,
    required this.label,
    required this.isReadable,
    required this.isNotifiable,
    this.isWritableWithResponse = false,
    this.infoBytes = const [],
    this.infoError,
  });

  final String label;
  final List<int> infoBytes;
  final Object? infoError;

  @override
  final Uuid id;

  @override
  late final Service service;

  @override
  final bool isReadable;

  @override
  final bool isNotifiable;

  @override
  final bool isWritableWithResponse;

  @override
  final bool isWritableWithoutResponse = false;

  @override
  final bool isIndicatable = false;

  @override
  Future<List<int>> read() async {
    if (infoError != null) throw infoError!;
    return infoBytes;
  }

  @override
  Stream<List<int>> subscribe() => const Stream.empty();

  @override
  Future<void> write(List<int> value, {bool withResponse = true}) async {}

  @override
  String toString() => 'Characteristic($label)';
}

class _TestBle extends Fake implements FlutterReactiveBle {
  _TestBle(this.services);

  final List<Service> services;

  @override
  Future<List<Service>> getDiscoveredServices(String deviceId) async =>
      services;
}

_TestService _service(
  String label, {
  required _TestCharacteristic event,
  required _TestCharacteristic info,
  _TestCharacteristic? control,
  _TestCharacteristic? auxiliaryRead,
  _TestCharacteristic? auxiliaryWrite,
}) {
  final values = <Characteristic>[
    event,
    info,
    ?control,
    ?auxiliaryRead,
    ?auxiliaryWrite,
  ];
  final service = _TestService(label, values);
  for (final value in values) {
    (value as _TestCharacteristic).service = service;
  }
  return service;
}

_TestCharacteristic _event(String label) => _TestCharacteristic(
  id: Uuid.parse(eventUuid),
  label: label,
  isReadable: false,
  isNotifiable: true,
);

_TestCharacteristic _info(String label, {Object? error, bool valid = true}) =>
    _TestCharacteristic(
      id: Uuid.parse(infoUuid),
      label: label,
      isReadable: true,
      isNotifiable: false,
      infoError: error,
      infoBytes: utf8.encode(
        jsonEncode({
          'protocol': valid ? 'rvcollect_ble/1' : 'unexpected',
          'service': serviceUuid,
        }),
      ),
    );

void main() {
  test('跳过特征不完整的重复服务', () {
    final incomplete = _TestService('incomplete', [_event('old-event')]);
    final complete = _service(
      'current',
      event: _event('current-event'),
      info: _info('current-info'),
    );

    final candidates = RvcGattProfile.candidatesForServices([
      incomplete,
      complete,
    ]);

    expect(candidates, hasLength(1));
    expect(candidates.single.service, same(complete));
  });

  test('同一服务存在重复 EVENT 时选择可通知实例', () {
    final unreadable = _TestCharacteristic(
      id: Uuid.parse(eventUuid),
      label: 'not-notifiable',
      isReadable: false,
      isNotifiable: false,
    );
    final notifiable = _event('notifiable');
    final info = _info('info');
    final service = _TestService('duplicate-event', [
      unreadable,
      notifiable,
      info,
    ]);
    unreadable.service = service;
    notifiable.service = service;
    info.service = service;

    final profile = RvcGattProfile.candidatesForServices([service]).single;

    expect(profile.event, same(notifiable));
    expect(profile.event.isNotifiable, isTrue);
  });

  test('保留 CONTROL 与扩展特征的具体实例', () {
    final control = _TestCharacteristic(
      id: Uuid.parse(controlUuid),
      label: 'control',
      isReadable: false,
      isNotifiable: false,
      isWritableWithResponse: true,
    );
    final auxiliaryWrite = _TestCharacteristic(
      id: Uuid.parse(auxiliaryWriteUuid),
      label: 'aux-write',
      isReadable: false,
      isNotifiable: false,
      isWritableWithResponse: true,
    );
    final auxiliaryRead = _TestCharacteristic(
      id: Uuid.parse(auxiliaryReadUuid),
      label: 'aux-read',
      isReadable: true,
      isNotifiable: false,
    );
    final service = _service(
      'full',
      event: _event('event'),
      info: _info('info'),
      control: control,
      auxiliaryRead: auxiliaryRead,
      auxiliaryWrite: auxiliaryWrite,
    );

    final profile = RvcGattProfile.candidatesForServices([service]).single;

    expect(profile.control, same(control));
    expect(profile.auxiliaryRead, same(auxiliaryRead));
    expect(profile.auxiliaryWrite, same(auxiliaryWrite));
    expect(profile.canControl, isTrue);
  });

  test('重复完整服务通过 INFO 验活排除失效旧实例', () async {
    final stale = _service(
      'stale',
      event: _event('stale-event'),
      info: _info('stale-info', error: StateError('stale handle')),
    );
    final current = _service(
      'current',
      event: _event('current-event'),
      info: _info('current-info'),
    );

    final profile = await RvcGattProfile.resolve(
      ble: _TestBle([stale, current]),
      deviceId: 'board',
      probeTimeout: const Duration(milliseconds: 50),
    );

    expect(profile.service, same(current));
    expect(profile.event, same(current.characteristics[0]));
  });

  test('多个候选均无法验活时拒绝随机选择', () async {
    final first = _service(
      'first',
      event: _event('first-event'),
      info: _info('first-info', error: StateError('first failed')),
    );
    final second = _service(
      'second',
      event: _event('second-event'),
      info: _info('second-info', error: StateError('second failed')),
    );

    await expectLater(
      RvcGattProfile.resolve(
        ble: _TestBle([first, second]),
        deviceId: 'board',
        probeTimeout: const Duration(milliseconds: 50),
      ),
      throwsA(
        isA<RvcGattProfileException>().having(
          (error) => error.message,
          'message',
          contains('均无法通过 INFO 验活'),
        ),
      ),
    );
  });

  test('accepts board INFO payload keyed by stouch-conllect device name', () async {
    final stale = _service(
      'stale',
      event: _event('stale-event'),
      info: _info('stale-info', error: StateError('stale handle')),
    );
    final live = _service(
      'live',
      event: _event('live-event'),
      info: _TestCharacteristic(
        id: Uuid.parse(infoUuid),
        label: 'live-info',
        isReadable: true,
        isNotifiable: false,
        infoBytes: utf8.encode(
          jsonEncode({'device': 'stouch-conllect-40eec9', 'camera': ''}),
        ),
      ),
    );
    final resolved = await RvcGattProfile.resolve(
      ble: _TestBle([stale, live]),
      deviceId: 'board',
    );
    expect(resolved.event.toString(), 'Characteristic(live-event)');
  });
}
