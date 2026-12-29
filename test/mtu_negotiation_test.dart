import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rv1126_monitor/mtu_negotiation.dart';

void main() {
  late MtuNegotiationPolicy policy;
  setUp(() {
    policy = MtuNegotiationPolicy(
      requestTimeout: const Duration(milliseconds: 20),
      probeTimeout: const Duration(milliseconds: 20),
    );
  });
  Future<MtuSetupResult> negotiate({
    Future<int> Function()? request,
    Future<void> Function()? probe,
    bool Function()? current,
  }) => policy.negotiate(
    request: request ?? () async => 517,
    probe: probe ?? () async {},
    isCurrent: current ?? () => true,
  );

  test(
    'normalization trusts only actual ATT range, not request or clamping',
    () {
      for (final value in [-1, 0, 20, 22, 518, 65535]) {
        expect(MtuNegotiationPolicy.normalize(value), 23);
      }
      for (final value in [23, 64, 185, 247, 512, 517]) {
        expect(MtuNegotiationPolicy.normalize(value), value);
      }
    },
  );
  test(
    'actual negotiated smaller MTU retained after ignored INFO read',
    () async {
      var probes = 0;
      final result = await negotiate(
        request: () async => 185,
        probe: () async {
          probes++;
        },
      );
      expect(result.status, MtuSetupStatus.negotiated);
      expect(result.actualMtu, 185);
      expect(policy.safeMtu, 185);
      expect(policy.actualMtu, 185);
      expect(probes, 1);
    },
  );
  test(
    'invalid result and sync/async request errors fall back without probe',
    () async {
      var probes = 0;
      for (final request in <Future<int> Function()>[
        () async => 518,
        () => throw StateError('unsupported'),
        () async => throw StateError('ATT failed'),
      ]) {
        final result = await negotiate(
          request: request,
          probe: () async {
            probes++;
          },
        );
        expect(result.status, MtuSetupStatus.fallback);
        expect(policy.safeMtu, 23);
        expect(policy.actualMtu, null);
      }
      expect(probes, 0);
    },
  );
  test('settled INFO error compatible; actual retained but safe23', () async {
    final result = await negotiate(
      probe: () async => throw StateError('old INFO'),
    );
    expect(result.status, MtuSetupStatus.fallback);
    expect(result.detail, contains('INFO probe failed'));
    expect(policy.safeMtu, 23);
    expect(policy.actualMtu, 517);
  });
  test(
    'request timeout requires native reset; late completion cannot upgrade',
    () async {
      final gate = Completer<int>();
      var probes = 0;
      final result = await negotiate(
        request: () => gate.future,
        probe: () async {
          probes++;
        },
      );
      expect(result.status, MtuSetupStatus.resetRequired);
      expect(policy.safeMtu, 23);
      expect(probes, 0);
      gate.complete(517);
      await Future<void>.delayed(Duration.zero);
      expect(policy.safeMtu, 23);
      expect(policy.actualMtu, null);
    },
  );
  test(
    'INFO timeout also requires reset; late native error is observed',
    () async {
      final gate = Completer<void>();
      final result = await negotiate(probe: () => gate.future);
      expect(result.status, MtuSetupStatus.resetRequired);
      expect(policy.safeMtu, 23);
      expect(policy.actualMtu, 517);
      gate.completeError(StateError('late read failure'));
      await Future<void>.delayed(Duration.zero);
      expect(policy.safeMtu, 23);
    },
  );
  test(
    'disconnect wakes request immediately and stale success cannot mutate successor',
    () async {
      final gate = Completer<int>();
      final old = negotiate(request: () => gate.future);
      policy.reset();
      expect((await old).status, MtuSetupStatus.stale);
      expect(policy.actualMtu, null);
      expect(policy.safeMtu, 23);
      await negotiate(request: () async => 247);
      gate.complete(517);
      await Future<void>.delayed(Duration.zero);
      expect(policy.actualMtu, 247);
      expect(policy.safeMtu, 247);
    },
  );
  test(
    'disconnect during INFO and stale native failure cannot publish result',
    () async {
      final gate = Completer<void>(), entered = Completer<void>();
      final old = negotiate(
        probe: () {
          entered.complete();
          return gate.future;
        },
      );
      await entered.future;
      policy.reset();
      expect((await old).status, MtuSetupStatus.stale);
      gate.completeError(StateError('disconnected'));
      await Future<void>.delayed(Duration.zero);
      expect(policy.actualMtu, null);
      expect(policy.safeMtu, 23);
    },
  );
  test(
    'externally stale epoch and stale-before-start issue no probe/request',
    () async {
      var current = true, requests = 0;
      final gate = Completer<int>();
      final old = negotiate(request: () => gate.future, current: () => current);
      current = false;
      gate.complete(517);
      expect((await old).status, MtuSetupStatus.stale);
      expect(
        (await negotiate(
          current: () => false,
          request: () async {
            requests++;
            return 517;
          },
        )).status,
        MtuSetupStatus.stale,
      );
      expect(requests, 0);
      expect(policy.safeMtu, 23);
    },
  );
}
