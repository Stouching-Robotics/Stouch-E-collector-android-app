import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:rv1126_monitor/protocol.dart';

void main() {
  final epoch = DateTime.utc(2026, 10, 12, 9);

  group('BLE identifiers and encoder', () {
    test('uses the board service and EVENT notification characteristic', () {
      expect(boardName, 'rv1126_test');
      expect(serviceUuid, '12345678-1234-5678-1234-56789abcdef0');
      expect(eventUuid, '12345678-1234-5678-1234-56789abcdef2');
      expect(statusUuid, '12345678-1234-5678-1234-56789abcdef1');
      expect(infoUuid, '12345678-1234-5678-1234-56789abcdef3');
    });

    test('20-byte notifications have 16-byte payloads and exact flags', () {
      final frames = encodeFrames({'value': 'a' * 40}, 258);
      expect(frames.length, greaterThan(2));
      for (var i = 0; i < frames.length; i++) {
        expect(
          frames[i][0],
          (i == 0 ? 1 : 0) | (i == frames.length - 1 ? 2 : 0),
        );
        expect(frames[i].sublist(1, 4), [2, i, frames.length]);
        expect(frames[i].length, lessThanOrEqualTo(20));
        if (i != frames.length - 1) expect(frames[i].length, 20);
      }
      expect(
        jsonDecode(utf8.decode(frames.expand((f) => f.skip(4)).toList())),
        {'value': 'a' * 40},
      );
    });

    test('one-frame JSON sets both first and last; ID wraps', () {
      expect(encodeFrames({}, 255), [
        [3, 255, 0, 1, 123, 125],
      ]);
      expect(encodeFrames({}, 256).single[1], 0);
      expect(encodeFrames({}, -1).single[1], 255);
    });

    test('rejects unusable chunk sizes and more than 255 fragments', () {
      for (final size in [-1, 0, 4, 513]) {
        expect(() => encodeFrames({}, 1, chunkSize: size), throwsArgumentError);
      }
      expect(
        () => encodeFrames({'large': 'x' * 300}, 1, chunkSize: 5),
        throwsArgumentError,
      );
      expect(encodeFrames({}, 1, chunkSize: 5).length, 2);
      expect(encodeFrames({}, 1, chunkSize: 512).length, 1);
    });
  });

  group('FrameReassembler', () {
    test('completes single and multi-frame JSON', () {
      final r = FrameReassembler();
      expect(
        utf8.decode(r.feed(encodeFrames({}, 1).single, now: epoch)!),
        '{}',
      );
      final json = sampleStatus(5);
      List<int>? result;
      final fragments = encodeFrames(json, 2);
      for (var i = 0; i < fragments.length; i++) {
        result = r.feed(fragments[i], now: epoch);
        if (i < fragments.length - 1) expect(result, isNull);
      }
      expect(jsonDecode(utf8.decode(result!)), json);
      expect(r.frames, fragments.length + 1);
      expect(r.bad, 0);
      expect(r.dropped, 0);
    });

    test(
      'index zero seeds; subsequent fragments can arrive in reverse order',
      () {
        final r = FrameReassembler();
        final fragments = encodeFrames(sampleStatus(1), 4);
        expect(r.feed(fragments.first, now: epoch), isNull);
        List<int>? result;
        for (final fragment in fragments.skip(1).toList().reversed) {
          result = r.feed(fragment, now: epoch);
        }
        expect(jsonDecode(utf8.decode(result!)), sampleStatus(1));
        expect(r.bad, 0);
      },
    );

    test('unseeded fragments are rejected rather than retained', () {
      final r = FrameReassembler();
      expect(r.feed([2, 9, 1, 2, 66], now: epoch), isNull);
      expect(r.bad, 1);
      expect(r.dropped, 0);
      expect(r.feed([1, 9, 0, 2, 65], now: epoch), isNull);
      expect(r.feed([2, 9, 1, 2, 66], now: epoch), [65, 66]);
    });

    test('identical first and middle duplicates are ignored', () {
      final r = FrameReassembler();
      for (final fragment in <List<int>>[
        [1, 7, 0, 3, 65],
        [1, 7, 0, 3, 65],
        [0, 7, 1, 3, 66],
        [0, 7, 1, 3, 66],
      ]) {
        expect(r.feed(fragment, now: epoch), isNull);
      }
      expect(r.feed([2, 7, 2, 3, 67], now: epoch), [65, 66, 67]);
      expect(r.frames, 5);
      expect(r.bad, 0);
      expect(r.dropped, 0);
    });

    test('a last fragment duplicate before completion is also harmless', () {
      final r = FrameReassembler();
      r.feed([1, 7, 0, 3, 65], now: epoch);
      r.feed([2, 7, 2, 3, 67], now: epoch);
      r.feed([2, 7, 2, 3, 67], now: epoch);
      expect(r.feed([0, 7, 1, 3, 66], now: epoch), [65, 66, 67]);
      expect(r.bad, 0);
    });

    test(
      'conflicting duplicates, including index zero, invalidate assembly',
      () {
        for (final index in [0, 1]) {
          final r = FrameReassembler();
          r.feed([1, 7, 0, 3, 65], now: epoch);
          if (index == 1) r.feed([0, 7, 1, 3, 66], now: epoch);
          expect(
            r.feed([index == 0 ? 1 : 0, 7, index, 3, 90], now: epoch),
            isNull,
          );
          expect(r.bad, 1);
          expect(r.dropped, 1);
          expect(r.feed([2, 7, 2, 3, 67], now: epoch), isNull);
          expect(r.bad, 2);
          expect(r.feed([3, 7, 0, 1, 88], now: epoch), [88]);
        }
      },
    );

    test('a conflicting duplicate length also invalidates assembly', () {
      final r = FrameReassembler();
      r.feed([1, 7, 0, 2, 65], now: epoch);
      expect(r.feed([1, 7, 0, 2, 65, 66], now: epoch), isNull);
      expect(r.bad, 1);
      expect(r.dropped, 1);
    });

    test('valid but inconsistent counts discard the active message', () {
      for (final conflict in <List<int>>[
        [1, 1, 0, 3, 66],
        [0, 1, 1, 3, 66],
      ]) {
        final r = FrameReassembler();
        r.feed([1, 1, 0, 2, 65], now: epoch);
        expect(r.feed(conflict, now: epoch), isNull);
        expect(r.bad, 1);
        expect(r.dropped, 1);
        expect(r.feed([2, 1, 1, 2, 67], now: epoch), isNull);
      }
    });

    test('new ID index zero supersedes one partial message exactly once', () {
      final r = FrameReassembler();
      r.feed([1, 10, 0, 2, 65], now: epoch);
      r.feed([1, 11, 0, 2, 66], now: epoch);
      expect(r.dropped, 1);
      expect(r.feed([2, 10, 1, 2, 90], now: epoch), isNull);
      expect(r.feed([2, 11, 1, 2, 67], now: epoch), [66, 67]);
      expect(r.bad, 1);
      expect(r.dropped, 1);
    });

    test('id wraps 255 to 0 and is reusable after completion', () {
      final r = FrameReassembler();
      for (final id in [254, 255, 0, 1, 1, 255, 0]) {
        expect(r.feed([1, id, 0, 2, id], now: epoch), isNull);
        expect(r.feed([2, id, 1, 2, 42], now: epoch), [id, 42]);
      }
      expect(r.bad, 0);
      expect(r.dropped, 0);
    });

    test('a new wrapped ID does not inherit an incomplete old ID', () {
      final r = FrameReassembler();
      r.feed([1, 255, 0, 2, 65], now: epoch);
      expect(r.feed([1, 0, 0, 2, 66], now: epoch), isNull);
      expect(r.feed([2, 0, 1, 2, 67], now: epoch), [66, 67]);
      expect(r.dropped, 1);
    });

    test('rejects truncated, non-byte, empty, and malformed headers', () {
      final malformed = <List<int>>[
        [],
        [0],
        [1, 2],
        [1, 2, 0],
        [3, 2, 0, 1],
        [3, 2, 0, 1, -1],
        [3, 2, 0, 1, 256],
        [-1, 2, 0, 1, 65],
        [3, 256, 0, 1, 65],
        [1, 2, 0, 0, 65],
        [0, 2, 2, 2, 65],
        [1, 2, 0, 256, 65],
        [7, 2, 0, 1, 65],
        [4, 2, 0, 2, 65],
        [0, 2, 0, 2, 65],
        [2, 2, 0, 2, 65],
        [1, 2, 1, 2, 65],
        [0, 2, 1, 2, 65],
        [1, 2, 0, 1, 65],
        [2, 2, 0, 1, 65],
        [3, 2, 1, 3, 65],
      ];
      final r = FrameReassembler();
      for (final frame in malformed) {
        expect(r.feed(frame, now: epoch), isNull, reason: '$frame');
      }
      expect(r.frames, malformed.length);
      expect(r.bad, malformed.length);
      expect(r.dropped, 0);
      expect(r.feed([3, 2, 0, 1, 65], now: epoch), [65]);
    });

    test('malformed frame cannot destroy a valid in-flight message', () {
      final r = FrameReassembler();
      r.feed([1, 2, 0, 2, 65], now: epoch);
      r.feed([3, 2, 1, 2, 90], now: epoch); // Extra first flag.
      expect(r.feed([2, 2, 1, 2, 66], now: epoch), [65, 66]);
      expect(r.bad, 1);
      expect(r.dropped, 0);
    });

    test('maximum byte budget is enforced and recoverable', () {
      final r = FrameReassembler(maxMessageBytes: 3);
      r.feed([1, 2, 0, 2, 65, 66], now: epoch);
      expect(r.feed([2, 2, 1, 2, 67, 68], now: epoch), isNull);
      expect(r.bad, 1);
      expect(r.dropped, 1);
      expect(r.feed([3, 3, 0, 1, 65, 66, 67], now: epoch), [65, 66, 67]);
      expect(r.feed([3, 4, 0, 1, 65, 66, 67, 68], now: epoch), isNull);
      expect(r.dropped, 2);
    });

    test('identical duplicates do not consume byte budget', () {
      final r = FrameReassembler(maxMessageBytes: 2);
      r.feed([1, 2, 0, 2, 65], now: epoch);
      r.feed([1, 2, 0, 2, 65], now: epoch);
      expect(r.feed([2, 2, 1, 2, 66], now: epoch), [65, 66]);
    });

    test('frame size and configured frame count limits are enforced', () {
      final r = FrameReassembler(maxFrameSize: 5, maxFrameCount: 2);
      expect(r.feed([3, 1, 0, 1, 65, 66], now: epoch), isNull);
      expect(r.feed([1, 1, 0, 3, 65], now: epoch), isNull);
      expect(r.bad, 2);
      expect(r.feed([3, 1, 0, 1, 65], now: epoch), [65]);
    });

    test('supports the full uint8 count and index range', () {
      final r = FrameReassembler();
      List<int>? result;
      for (var index = 0; index < 255; index++) {
        result = r.feed([
          (index == 0 ? 1 : 0) | (index == 254 ? 2 : 0),
          255,
          index,
          255,
          index,
        ], now: epoch);
      }
      expect(result, List<int>.generate(255, (i) => i));
      expect(r.bad, 0);
    });

    test('expires at the exact timeout, once, even without new frames', () {
      final r = FrameReassembler(timeout: const Duration(seconds: 2));
      r.feed([1, 1, 0, 2, 65], now: epoch);
      r.expire(now: epoch.add(const Duration(milliseconds: 1999)));
      expect(r.dropped, 0);
      r.expire(now: epoch.add(const Duration(seconds: 2)));
      r.expire(now: epoch.add(const Duration(seconds: 20)));
      expect(r.dropped, 1);
      expect(r.bad, 0);
      expect(r.frames, 1);
      expect(
        r.feed([2, 1, 1, 2, 66], now: epoch.add(const Duration(seconds: 3))),
        isNull,
      );
      expect(r.bad, 1);
    });

    test('feed expires automatically before accepting a fresh seed', () {
      final r = FrameReassembler(timeout: const Duration(seconds: 1));
      r.feed([1, 1, 0, 2, 65], now: epoch);
      final later = epoch.add(const Duration(seconds: 1));
      expect(r.feed([3, 1, 0, 1, 66], now: later), [66]);
      expect(r.dropped, 1);
      expect(r.bad, 0);
    });

    test('duplicate fragments do not extend absolute timeout', () {
      final r = FrameReassembler(timeout: const Duration(seconds: 2));
      r.feed([1, 1, 0, 2, 65], now: epoch);
      r.feed([1, 1, 0, 2, 65], now: epoch.add(const Duration(seconds: 1)));
      expect(
        r.feed([2, 1, 1, 2, 66], now: epoch.add(const Duration(seconds: 2))),
        isNull,
      );
      expect(r.dropped, 1);
      expect(r.bad, 1);
    });

    test('backwards time does not prematurely expire', () {
      final r = FrameReassembler();
      r.feed([1, 1, 0, 2, 65], now: epoch);
      r.expire(now: epoch.subtract(const Duration(days: 1)));
      expect(r.dropped, 0);
      expect(r.feed([2, 1, 1, 2, 66], now: epoch), [65, 66]);
    });

    test(
      'reset clears partial bytes but preserves all diagnostic counters',
      () {
        final r = FrameReassembler();
        r.feed([], now: epoch);
        r.feed([1, 1, 0, 2, 65], now: epoch);
        r.expire(now: epoch.add(const Duration(seconds: 5)));
        r.feed([1, 2, 0, 2, 66], now: epoch);
        r.reset();
        expect([r.frames, r.bad, r.dropped], [3, 1, 1]);
        expect(r.feed([2, 2, 1, 2, 67], now: epoch), isNull);
        expect(r.feed([3, 2, 0, 1, 88], now: epoch), [88]);
        expect(r.dropped, 1);
      },
    );

    test('copies payloads so mutating notification buffers is safe', () {
      final r = FrameReassembler();
      final first = [1, 1, 0, 2, 65];
      r.feed(first, now: epoch);
      first[4] = 90;
      expect(r.feed([2, 1, 1, 2, 66], now: epoch), [65, 66]);
    });

    test('split non-ASCII UTF-8 is decoded only after full assembly', () {
      final json = <String, dynamic>{'label': '设备🙂手套é', 'seq': 3};
      final fragments = encodeFrames(json, 1, chunkSize: 5);
      // At one payload byte per fragment every multibyte character splits.
      final r = FrameReassembler();
      List<int>? result;
      for (final fragment in fragments) {
        result = r.feed(fragment, now: epoch);
      }
      expect(jsonDecode(utf8.decode(result!)), json);
      expect(r.bad, 0);
    });

    test('transport does not decode or reject non-UTF8 payloads', () {
      final r = FrameReassembler();
      final result = r.feed([3, 1, 0, 1, 255, 254], now: epoch);
      expect(result, [255, 254]);
      expect(() => utf8.decode(result!), throwsFormatException);
      expect(r.bad, 0);
    });

    test(
      'variable EVENT values 20..512 bytes retain exact four-byte header',
      () {
        for (final size in [20, 64, 182, 244, 508, 512]) {
          final json = <String, dynamic>{'text': '设备🙂é' * 190};
          final frames = encodeFrames(json, 255, chunkSize: size);
          expect(frames.first.length, size);
          expect(frames.last.length, lessThanOrEqualTo(size));
          final r = FrameReassembler();
          expect(r.feed(frames.first, now: epoch), isNull);
          List<int>? result;
          for (final frame in frames.skip(1).toList().reversed) {
            result = r.feed(frame, now: epoch);
          }
          expect(jsonDecode(utf8.decode(result!)), json);
          expect(r.bad, 0);
          expect(r.dropped, 0);
        }
      },
    );

    test(
      'mixed lengths within message require no negotiated-size assumption',
      () {
        final json = <String, dynamic>{'text': '设备🙂é' * 130};
        final bytes = utf8.encode(jsonEncode(json));
        final payloads = <List<int>>[];
        var offset = 0, index = 0;
        const sizes = [16, 508, 1, 240, 71];
        while (offset < bytes.length) {
          final length = sizes[index++ % sizes.length];
          final end = (offset + length).clamp(0, bytes.length);
          payloads.add(bytes.sublist(offset, end));
          offset = end;
        }
        final r = FrameReassembler();
        List<int>? result;
        for (var i = 0; i < payloads.length; i++) {
          result = r.feed([
            (i == 0 ? 1 : 0) | (i == payloads.length - 1 ? 2 : 0),
            42,
            i,
            payloads.length,
            ...payloads[i],
          ], now: epoch);
        }
        expect(jsonDecode(utf8.decode(result!)), json);
        expect(r.bad, 0);
      },
    );

    test(
      '512-byte EVENT accepted; 513-byte rejected without dropping valid message',
      () {
        final r = FrameReassembler();
        final payload = List<int>.filled(508, 65);
        expect(r.feed([1, 7, 0, 2, ...payload], now: epoch), isNull);
        expect(r.feed([2, 7, 1, 2, ...payload, 66], now: epoch), isNull);
        expect(r.feed([2, 7, 1, 2, 66], now: epoch), [...payload, 66]);
        expect(r.bad, 1);
        expect(r.dropped, 0);
      },
    );

    test('invalid bounds fail at construction', () {
      expect(
        () => FrameReassembler(timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => FrameReassembler(timeout: const Duration(seconds: -1)),
        throwsArgumentError,
      );
      expect(() => FrameReassembler(maxMessageBytes: 0), throwsArgumentError);
      expect(() => FrameReassembler(maxFrameSize: 4), throwsArgumentError);
      expect(() => FrameReassembler(maxFrameSize: 513), throwsArgumentError);
      expect(() => FrameReassembler(maxFrameCount: 0), throwsArgumentError);
      expect(() => FrameReassembler(maxFrameCount: 256), throwsArgumentError);
    });
  });

  group('BoardStatus', () {
    test('reads realistic board fields without substituting USB serial', () {
      final status = BoardStatus.fromJson(sampleStatus(7));
      expect(status.seq, 7);
      expect(status.state, 'IDLE');
      expect(status.sdMounted, isTrue);
      expect(status.cameraConnected, isTrue);
      expect(status.leftConnected, isTrue);
      expect(status.rightConnected, isTrue);
      expect(status.camera['serial'], 'ZXCZ-3346-202609220001');
      expect(status.camera['usb_serial'], '0152312181647');
      expect(status.gloves['connected'], 2);
      expect(status.recordings['latest'], '000012');
    });

    test('empty status has safe missing defaults', () {
      final status = BoardStatus.fromJson({});
      expect(status.raw, isEmpty);
      expect(status.seq, isNull);
      expect(status.state, 'unknown');
      for (final section in [
        status.sd,
        status.camera,
        status.gloves,
        status.left,
        status.right,
        status.recordings,
      ]) {
        expect(section, isEmpty);
      }
      expect(status.sdMounted, isFalse);
      expect(status.cameraConnected, isFalse);
      expect(status.leftConnected, isFalse);
      expect(status.rightConnected, isFalse);
    });

    test('null and wrong-type sections and scalar values do not crash', () {
      final status = BoardStatus.fromJson({
        'seq': '12',
        'state': 4,
        'sd': [],
        'camera': null,
        'gloves': {'left': false, 'right': 'invalid'},
        'recordings': 1,
      });
      expect(status.seq, isNull);
      expect(status.state, 'unknown');
      expect(status.sd, isEmpty);
      expect(status.camera, isEmpty);
      expect(status.left, isEmpty);
      expect(status.right, isEmpty);
      expect(status.recordings, isEmpty);
      expect(BoardStatus.fromJson({'seq': 1.5, 'state': '  '}).seq, isNull);
      expect(BoardStatus.fromJson({'state': ''}).state, 'unknown');
    });

    test('boolean flags are strict, not string or numeric truthiness', () {
      final status = BoardStatus.fromJson({
        'sd': {'mounted': 'true', 'free_gb': 99},
        'camera': {'connected': 'false'},
        'gloves': {
          'left': {'connected': 1},
          'right': {'connected': true},
        },
      });
      expect(status.sdMounted, isFalse);
      expect(status.cameraConnected, isFalse);
      expect(status.leftConnected, isFalse);
      expect(status.rightConnected, isTrue);
      expect(status.sd.containsKey('free_gb'), isFalse);
    });

    test(
      'SD display masks stale root filesystem capacity but raw keeps facts',
      () {
        final status = BoardStatus.fromJson({
          'sd': {
            'mounted': false,
            'device': '/dev/mmcblk1p1',
            'free_gb': 37.72,
            'total_gb': 64,
            'free_pct': 58.9,
          },
        });
        expect(status.sd['device'], '/dev/mmcblk1p1');
        for (final key in ['free_gb', 'total_gb', 'free_pct']) {
          expect(status.sd.containsKey(key), isFalse);
          expect(text(status.sd, key), '—');
          expect((status.raw['sd'] as Map).containsKey(key), isTrue);
        }
      },
    );

    test('snapshots isolate mutations and exposed maps are immutable', () {
      final source = sampleStatus(1, scenario: 'unassigned');
      final status = BoardStatus.fromJson(source);
      (source['camera'] as Map)['serial'] = 'changed';
      ((source['gloves'] as Map)['unassigned'] as List).clear();
      source['seq'] = 99;
      expect(status.seq, 1);
      expect(status.camera['serial'], 'ZXCZ-3346-202609220001');
      expect(status.gloves['unassigned'], hasLength(1));
      expect(() => status.raw['seq'] = 2, throwsUnsupportedError);
      expect(() => status.camera['serial'] = 'changed', throwsUnsupportedError);
      expect(
        () => (status.gloves['unassigned'] as List).clear(),
        throwsUnsupportedError,
      );
    });

    test('text helper preserves false and zero while marking missing', () {
      final map = <String, dynamic>{
        'null': null,
        'empty': '',
        'spaces': '  ',
        'zero': 0,
        'false': false,
        'value': '相机',
      };
      for (final key in ['absent', 'null', 'empty', 'spaces']) {
        expect(text(map, key), '—');
      }
      expect(text(map, 'zero'), '0');
      expect(text(map, 'false'), 'false');
      expect(text(map, 'value'), '相机');
    });
  });

  group('flattenStatus and CSV', () {
    const exactFields = <String>[
      'host_time',
      'board_ts',
      'seq',
      'uptime_s',
      'state',
      'soc_temp_c',
      'sd_mounted',
      'sd_device',
      'sd_free_gb',
      'sd_total_gb',
      'sd_free_pct',
      'camera_connected',
      'camera_serial',
      'camera_usb_serial',
      'camera_product',
      'camera_calibrated_at',
      'camera_baseline_m',
      'gloves_connected',
      'left_connected',
      'left_serial',
      'left_firmware',
      'left_tty',
      'right_connected',
      'right_serial',
      'right_firmware',
      'right_tty',
      'recordings_count',
      'recordings_latest',
      'bt_name',
    ];

    test('exact Python schema, order, and typed values are retained', () {
      final row = flattenStatus(BoardStatus.fromJson(sampleStatus(8)), epoch);
      expect(csvFields, exactFields);
      expect(csvFields, hasLength(29));
      expect(row.keys.toList(), exactFields);
      expect(row['host_time'], '2026-10-12T09:00:00.000Z');
      expect(row['board_ts'], '2026-10-12T09:00:08Z');
      expect(row['seq'], 8);
      expect(row['uptime_s'], 3608.0);
      expect(row['sd_mounted'], true);
      expect(row['sd_free_gb'], 93.6);
      expect(row['camera_serial'], 'ZXCZ-3346-202609220001');
      expect(row['camera_usb_serial'], '0152312181647');
      expect(row['camera_calibrated_at'], '2026-10-12T08:59:50Z');
      expect(row['camera_baseline_m'], 0.06);
      expect(row['gloves_connected'], 2);
      expect(row['left_serial'], 'STOUCH-L-001');
      expect(row['right_serial'], 'STOUCH-R-002');
      expect(row['recordings_latest'], '000012');
      expect(row['bt_name'], boardName);
    });

    test(
      'host time is UTC at millisecond precision independent of timezone',
      () {
        final now = DateTime.parse('2026-10-12T17:04:05.123987+08:00');
        final row = flattenStatus(BoardStatus.fromJson({}), now);
        expect(row['host_time'], '2026-10-12T09:04:05.123Z');
      },
    );

    test('missing/null fields export empty strings, never UI em dashes', () {
      final row = flattenStatus(
        BoardStatus.fromJson({
          'ts': null,
          'seq': null,
          'soc_temp_c': null,
          'recordings': {'latest': null},
          'bluetooth': null,
        }),
        epoch,
      );
      expect(row.keys.toList(), exactFields);
      for (final field in csvFields.skip(1)) {
        expect(row[field], '', reason: field);
      }
      expect(
        csvLine(csvFields.map((field) => row[field]).toList()).split(','),
        hasLength(29),
      );
    });

    test('SD capacities are blank if mounted is false or missing', () {
      for (final mounted in [false, null, 'true', 1]) {
        final row = flattenStatus(
          BoardStatus.fromJson({
            'sd': {
              'mounted': mounted,
              'device': '/dev/mmcblk1p1',
              'free_gb': 37.72,
              'total_gb': 64,
              'free_pct': 58.9,
            },
          }),
          epoch,
        );
        expect(row['sd_device'], '/dev/mmcblk1p1');
        expect(row['sd_free_gb'], '');
        expect(row['sd_total_gb'], '');
        expect(row['sd_free_pct'], '');
      }
    });

    test('zero capacity and false connections are not lost', () {
      final row = flattenStatus(
        BoardStatus.fromJson({
          'seq': 0,
          'sd': {'mounted': true, 'free_gb': 0, 'free_pct': 0},
          'camera': {'connected': false},
          'recordings': {'count': 0},
        }),
        epoch,
      );
      expect(row['seq'], 0);
      expect(row['sd_free_gb'], 0);
      expect(row['sd_free_pct'], 0);
      expect(row['camera_connected'], false);
      expect(row['recordings_count'], 0);
    });

    test(
      'camera USB serial is never used as fallback for missing YCTC serial',
      () {
        final row = flattenStatus(
          BoardStatus.fromJson({
            'camera': {'connected': true, 'usb_serial': '0152312181647'},
          }),
          epoch,
        );
        expect(row['camera_serial'], '');
        expect(row['camera_usb_serial'], '0152312181647');
      },
    );

    test('standard quoting handles comma, quote, CR, LF, Unicode, null', () {
      expect(csvLine(['simple', null, 0, false, '相机']), 'simple,,0,false,相机');
      expect(
        csvLine(['a,b', 'a"b', 'a\nb', 'a\rb', 'a\r\nb']),
        '"a,b","a""b","a\nb","a\rb","a\r\nb"',
      );
      expect(csvLine(['"', '', ' trailing ']), '"""",, trailing ');
      expect(csvLine([]), '');
      expect(csvLine(['']), '');
    });

    test('CSV rows can be round-tripped by an independent RFC 4180 parser', () {
      final values = <Object?>[
        'one',
        'two,three',
        '"quoted"',
        'lines\r\nnext',
        '中文🙂',
        '',
        null,
        0,
      ];
      expect(
        _parseCsvRecord(csvLine(values)),
        values.map((value) => value?.toString() ?? '').toList(),
      );
      final json = sampleStatus(42);
      (json['camera'] as Map)['product'] = 'Stereo, "相机"\nUSB';
      final row = flattenStatus(BoardStatus.fromJson(json), epoch);
      expect(
        _parseCsvRecord(csvLine(csvFields.map((f) => row[f]).toList())),
        csvFields.map((f) => row[f].toString()).toList(),
      );
    });
  });

  group('sampleStatus', () {
    test('normal fixture is deterministic and fresh on every call', () {
      final a = sampleStatus(17);
      final b = sampleStatus(17);
      expect(a, b);
      (a['sd'] as Map)['mounted'] = false;
      expect((b['sd'] as Map)['mounted'], true);
      expect(sampleStatus(18)['ts'], '2026-10-12T09:00:18Z');
    });

    test('missing scenario disconnects peripherals and omits capacities', () {
      final status = BoardStatus.fromJson(sampleStatus(1, scenario: 'missing'));
      expect(status.sdMounted, false);
      expect(status.cameraConnected, false);
      expect(status.leftConnected, false);
      expect(status.rightConnected, false);
      expect(status.gloves['connected'], 0);
      expect(status.recordings['count'], 0);
      expect(status.recordings['latest'], isNull);
      expect(status.sd.containsKey('free_gb'), false);
    });

    test('recording scenario reports recording with mounted peripherals', () {
      final status = BoardStatus.fromJson(
        sampleStatus(1, scenario: 'recording'),
      );
      expect(status.state, 'RECORDING');
      expect(status.sdMounted, true);
      expect(status.cameraConnected, true);
      expect(status.recordings['latest'], '000013');
    });

    test('unassigned glove never invents a left or right association', () {
      final status = BoardStatus.fromJson(
        sampleStatus(1, scenario: 'unassigned'),
      );
      expect(status.gloves['connected'], 1);
      expect(status.leftConnected, false);
      expect(status.rightConnected, false);
      expect(status.gloves['unassigned'], hasLength(1));
      final row = flattenStatus(status, epoch);
      expect(row['gloves_connected'], 1);
      expect(row['left_serial'], '');
      expect(row['right_serial'], '');
    });

    test('all scenarios survive actual encode/reassemble/JSON decode', () {
      for (final scenario in ['normal', 'missing', 'recording', 'unassigned']) {
        final json = sampleStatus(99, scenario: scenario);
        final r = FrameReassembler();
        List<int>? bytes;
        for (final frame in encodeFrames(json, 255)) {
          bytes = r.feed(frame, now: epoch);
        }
        final decoded = jsonDecode(utf8.decode(bytes!)) as Map<String, dynamic>;
        expect(decoded, json);
        expect(BoardStatus.fromJson(decoded).seq, 99);
        expect(r.bad, 0);
        expect(r.dropped, 0);
      }
    });

    test('unknown scenario fails rather than silently simulating normal', () {
      expect(() => sampleStatus(1, scenario: 'typo'), throwsArgumentError);
    });
  });
}

// Independent small parser validates escaping rather than mirroring the writer.
List<String> _parseCsvRecord(String record) {
  final result = <String>[];
  final field = StringBuffer();
  var quoted = false;
  for (var i = 0; i < record.length; i++) {
    final char = record[i];
    if (char == '"') {
      if (quoted && i + 1 < record.length && record[i + 1] == '"') {
        field.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (char == ',' && !quoted) {
      result.add(field.toString());
      field.clear();
    } else {
      field.write(char);
    }
  }
  if (quoted) throw const FormatException('Unterminated quoted field');
  result.add(field.toString());
  return result;
}
