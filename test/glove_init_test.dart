import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/glove_init.dart';

void main() {
  test('SDK75 counts use variable valid denominator, not all 16 channels', () {
    final json = sampleGloveInit();
    for (final side in ['left', 'right']) {
      (json[side] as Map<String, dynamic>).addAll({
        'ready_count': 3,
        'fresh_count': 4,
      });
    }
    final gate = GloveInitGate.fromJson(json);
    expect(gate.valid, true);
    expect(gate.canRecordAt(Duration.zero), true);
    (json['left'] as Map<String, dynamic>)['ready_count'] = 2;
    expect(GloveInitGate.fromJson(json).canRecordAt(Duration.zero), false);
    // Parsed facts are detached from later input edits.
    expect(gate.left.readyCount, 3);
  });

  test('latest 0x05 age boundary is inclusive 5000ms and advances locally', () {
    final json = sampleGloveInit();
    (json['left'] as Map<String, dynamic>)['age_ms'] = 5000;
    final gate = GloveInitGate.fromJson(json);
    expect(gate.canRecordAt(Duration.zero), true);
    expect(gate.canRecordAt(const Duration(milliseconds: 1)), false);
    expect(gate.canRecordAt(const Duration(milliseconds: -1)), false);
    (json['left'] as Map<String, dynamic>)['age_ms'] = 5001;
    expect(GloveInitGate.fromJson(json).canRecordAt(Duration.zero), false);
  });

  test('no gloves allows camera-only, left and right must both be ready', () {
    final json = sampleGloveInit(scenario: 'missing');
    final gate = GloveInitGate.fromJson(json);
    expect(gate.valid, true);
    expect(gate.canRecordAt(Duration.zero), true);
    expect(gate.explanationAt(Duration.zero), contains('仅相机'));
    json['left'] = sampleGloveInit()['left'];
    expect(GloveInitGate.fromJson(json).canRecordAt(Duration.zero), false);
    json['reason'] = 'ready';
    expect(GloveInitGate.fromJson(json).canRecordAt(Duration.zero), false);
    json['right'] = sampleGloveInit()['right'];
    expect(GloveInitGate.fromJson(json).canRecordAt(Duration.zero), true);
  });

  for (final field in [
    'version',
    'policy',
    'can_record',
    'reason',
    'left',
    'right',
  ]) {
    test('missing required gate field $field fails closed', () {
      final json = sampleGloveInit()..remove(field);
      final gate = GloveInitGate.fromJson(json);
      expect(gate.valid, false);
      expect(gate.canRecordAt(Duration.zero), false);
    });
  }
  for (final field in [
    'present',
    'state',
    'ready',
    'ready_count',
    'fresh_count',
    'age_ms',
  ]) {
    test('missing required hand field $field fails closed', () {
      final json = sampleGloveInit();
      (json['left'] as Map<String, dynamic>).remove(field);
      final gate = GloveInitGate.fromJson(json);
      expect(gate.valid, false);
      expect(gate.canRecordAt(Duration.zero), false);
    });
  }

  final malformedHands = <String, Map<String, dynamic>>{
    'string present': {'present': 'true'},
    'numeric present': {'present': 1},
    'string ready': {'ready': 'true'},
    'numeric ready': {'ready': 1},
    'unknown state': {'state': 'future'},
    'wrong state type': {'state': true},
    'absent attached': {'state': 'absent'},
    'negative ready count': {'ready_count': -1},
    'negative fresh count': {'fresh_count': -1},
    'oversized count': {'fresh_count': 17},
    'huge ready count': {'ready_count': 1 << 60},
    'fractional count': {'ready_count': 12.0},
    'string count': {'fresh_count': '16'},
    'ready exceeds fresh': {'ready_count': 13, 'fresh_count': 12},
    'empty latest 0x05': {'ready_count': 0, 'fresh_count': 0},
    'missing latest 0x05': {'age_ms': null},
    'negative age': {'age_ms': -1},
    'huge age': {'age_ms': 1 << 60},
    'string age': {'age_ms': '0'},
    'false ready state': {'ready': false},
    'true initializing': {'state': 'initializing'},
    'absent but ready': {'present': false},
  };
  for (final entry in malformedHands.entries) {
    test('malformed hand ${entry.key} fails closed', () {
      final json = sampleGloveInit();
      (json['left'] as Map<String, dynamic>).addAll(entry.value);
      final gate = GloveInitGate.fromJson(json);
      expect(gate.valid, false);
      expect(gate.canRecordAt(Duration.zero), false);
    });
  }

  for (final mutation in [
    {'version': 2},
    {'version': '1'},
    {'version': 1.0},
    {'policy': 'all16'},
    {'can_record': 'true'},
    {'can_record': 1},
    {'reason': 'future'},
    {'reason': true},
    {'left': []},
    {'right': null},
  ]) {
    test('unsupported/malformed gate $mutation fails closed', () {
      final gate = GloveInitGate.fromJson(sampleGloveInit()..addAll(mutation));
      expect(gate.valid, false);
      expect(gate.canRecordAt(Duration.zero), false);
    });
  }
  for (final reason in ['unknown', 'unresolved', 'stale', 'initializing']) {
    test('blocking reason $reason cannot be overridden by can_record true', () {
      final gate = GloveInitGate.fromJson(
        sampleGloveInit()..['reason'] = reason,
      );
      expect(gate.canRecordAt(Duration.zero), false);
    });
  }
  test(
    'missing legacy gate explains fail-closed and malformed input never throws',
    () {
      for (final json in [null, false, 1, 'ready', [], {}]) {
        final gate = GloveInitGate.fromJson(json);
        expect(gate.canRecordAt(Duration.zero), false);
      }
      expect(
        GloveInitGate.fromJson(null).explanationAt(Duration.zero),
        '板端未提供磁力计初始化状态',
      );
      expect(
        GloveInitGate.fromJson(
          sampleGloveInit()..['can_record'] = false,
        ).canRecordAt(Duration.zero),
        false,
      );
    },
  );

  test('absent hand fields must be consistent and bounded', () {
    final json = sampleGloveInit(scenario: 'missing');
    (json['left'] as Map<String, dynamic>)['fresh_count'] = 1;
    expect(GloveInitGate.fromJson(json).valid, false);
    (json['left'] as Map<String, dynamic>).addAll({
      'fresh_count': 0,
      'age_ms': 0,
    });
    expect(GloveInitGate.fromJson(json).valid, false);
  });
}
