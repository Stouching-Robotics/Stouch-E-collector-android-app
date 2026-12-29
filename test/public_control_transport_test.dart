import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

/// Regression guard on the Android CONTROL path. Physical unbonded ATT writes
/// still require device testing; this deliberately does not claim an RF test.
void main() {
  test('public CONTROL transport has no native bond or pairing preflight', () {
    final source = File('lib/ble_transport.dart').readAsStringSync();
    final start = source.indexOf(
      'Future<void> writeControl(List<int> value) async',
    );
    final end = source.indexOf('Future<void> disconnect()', start);
    expect(start, greaterThanOrEqualTo(0));
    expect(end, greaterThan(start));
    final dispatch = source.substring(start, end);
    for (final forbidden in [
      'requireBond(',
      'requestPairing(',
      'recordingBondState',
      'createBond(',
      'getBondState(',
      'RecordingPairing(',
    ]) {
      expect(
        dispatch,
        isNot(contains(forbidden)),
        reason: 'Public writes must not gate on a bond',
      );
    }
    expect(dispatch, contains('control.write('));
    expect(dispatch, contains('UnsupportedControlException'));
    expect(dispatch, contains('_current(epoch)'));
    expect(dispatch, contains('_controlAttemptedOnConnection = true'));
    expect(dispatch, isNot(contains('QualifiedCharacteristic')));
    expect(dispatch, isNot(contains('getDiscoveredServices')));
  });

  test('BLE transport never falls back to UUID-only characteristic APIs', () {
    final source = File('lib/ble_transport.dart').readAsStringSync();
    for (final forbidden in [
      'QualifiedCharacteristic',
      'subscribeToCharacteristic(',
      'readCharacteristic(',
      'writeCharacteristicWithResponse(',
      'getDiscoveredServices(',
    ]) {
      expect(
        source,
        isNot(contains(forbidden)),
        reason: '所有GATT操作必须使用已经解析出的Characteristic实例',
      );
    }
    expect(source, contains('RvcGattProfile.resolve('));
    expect(source, contains('profile.event'));
    expect(source, contains('profile.info'));
  });
}
