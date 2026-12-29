import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/recording_control.dart';
import 'package:rv1126_monitor/recordings/recordings_client.dart';

void main() {
  test('wrist start and select preserve existing framing and STOP contract', () {
    final id = List<int>.generate(8, (i) => i + 1);
    expect(encodeControlCommand('start', id, profile: 'ego_glove_wrist'),
        [2, 1, ...id, 7]);
    expect(encodeControlCommand('select', id, profile: 'ego_glove_wrist'),
        [2, 4, ...id, 7]);
    expect(isValidControlPacket([2, 1, ...id, 7]), isTrue);
    expect(isValidControlPacket([2, 4, ...id, 7]), isTrue);
    expect(encodeControlCommand('stop', id), [1, 2, ...id]);
  });
  test('recordings preserve the original numeric capture directory', () {
    final entry = RecordingEntry.fromJson({
      'directory': '004', 'index': 4, 'duration_ms': 3608,
      'profile': 'ego_glove_wrist', 'path': '/mnt/sdcard/rv_collect/004',
      'active': false, 'partial': false, 'completion': 'complete',
    });
    expect(entry.directory, '004');
    expect(entry.profileText, 'ego＋手套＋腕部');
    expect(() => RecordingEntry.fromJson({
      'directory': '004', 'index': 5, 'duration_ms': 3608,
      'profile': 'ego_glove_wrist', 'path': '/mnt/sdcard/rv_collect/004',
      'active': false, 'partial': false, 'completion': 'complete',
    }), throwsFormatException);
  });
}
