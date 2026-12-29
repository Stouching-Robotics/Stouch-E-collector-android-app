import 'dart:async';
import 'package:rv1126_monitor/ble_transport.dart';
import 'package:rv1126_monitor/protocol.dart';

class FakeTransport implements BleTransport {
  final adapter = StreamController<String>.broadcast();
  final disconnectEvents = StreamController<void>.broadcast();
  final data = StreamController<List<int>>.broadcast();
  final scanned = StreamController<NearbyDevice>.broadcast();
  bool failPrepare = false, failConnect = false, sendOnConnect = true;
  int connects = 0, disconnectCalls = 0;
  final writes = <List<int>>[];
  Completer<void>? writeGate;
  Object? writeError;
  Map<String, dynamic>? initialControl;
  @override
  Future<void> writeControl(List<int> value) async {
    writes.add(List.of(value));
    await writeGate?.future;
    if (writeError != null) throw writeError!;
  }

  @override
  String get adapterState => 'ready';
  @override
  Stream<String> get adapterChanges => adapter.stream;
  @override
  Stream<void> get disconnects => disconnectEvents.stream;
  @override
  Stream<List<int>> get notifications => data.stream;
  @override
  Future<void> prepare() async {
    if (failPrepare) throw StateError('permission denied');
  }

  @override
  Stream<NearbyDevice> scan() => scanned.stream;
  @override
  Future<void> connect(String id) async {
    connects++;
    if (failConnect) throw StateError('connection failed');
    if (sendOnConnect) emit(connects);
  }

  void emit(int seq, {String scenario = 'normal'}) {
    final record = sampleStatus(seq, scenario: scenario);
    if (initialControl != null) record['control'] = initialControl;
    emitJson(record);
  }

  void emitJson(Map<String, dynamic> record) {
    for (final frame in encodeFrames(record, record['seq'] as int)) {
      data.add(frame);
    }
  }

  void drop() => disconnectEvents.add(null);
  @override
  Future<void> disconnect() async {
    disconnectCalls++;
  }

  @override
  Future<void> dispose() async {
    await adapter.close();
    await disconnectEvents.close();
    await data.close();
    await scanned.close();
  }
}
