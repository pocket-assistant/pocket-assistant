import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/agent_harness.dart';
import 'package:pocketassistant/agent/pi_worker.dart';
import 'package:pocketassistant/agent/worker_pool.dart';

class _FakeWorker implements AgentWorker {
  _FakeWorker(this.taskFile);

  @override
  final String taskFile;
  bool disposed = false;

  @override
  Stream<AgentEvent> run(String text, {required String origin}) async* {
    yield const AgentSettled();
  }

  @override
  Future<void> abort() async {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  test('builds up to capacity, then queues the next run', () async {
    final built = <int>[];
    final pool = WorkerPool(
      capacity: 2,
      build: (slot) async {
        built.add(slot);
        return _FakeWorker('task-$slot');
      },
    );
    addTearDown(pool.dispose);

    final first = await pool.acquire();
    final second = await pool.acquire();
    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(built, [0, 1]);
    expect(pool.built, 2);
    expect(pool.active, 2);

    WorkerLease? third;
    final waiting = pool.acquire().then((lease) => third = lease);
    await Future<void>.delayed(Duration.zero);
    expect(third, isNull, reason: 'the third run must wait for a worker');

    await first!.release();
    await waiting;
    expect(third, isNotNull);
    expect(third!.worker.taskFile, 'task-0');

    await second!.release();
    await third!.release();
    expect(pool.active, 0);
  });

  test('release hands the same worker to the waiter exactly once', () async {
    var builds = 0;
    final pool = WorkerPool(
      capacity: 2,
      build: (_) async {
        builds++;
        return _FakeWorker('w');
      },
    );
    addTearDown(pool.dispose);

    final held = await pool.acquire();
    final waiting = pool.acquire();
    await held!.release();
    final handed = await waiting;
    expect(handed, isNotNull);

    // A second release of the already-returned lease must not hand out a copy.
    await held.release();
    final next = await pool.acquire();
    expect(next, isNotNull);
    expect(builds, 2, reason: 'the pool builds a second worker, not a clone');
    await handed!.release();
    await next!.release();
  });

  test('a builder failure fails the run instead of hanging', () async {
    final pool = WorkerPool(capacity: 1, build: (_) async => null);
    addTearDown(pool.dispose);
    expect(await pool.acquire(), isNull);
    expect(pool.built, 0);
  });

  test('dispose stops the workers and wakes a queued run', () async {
    final workers = <_FakeWorker>[];
    final pool = WorkerPool(
      capacity: 1,
      build: (_) async {
        final worker = _FakeWorker('w');
        workers.add(worker);
        return worker;
      },
    );
    final held = await pool.acquire();
    final waiting = pool.acquire();
    await Future<void>.delayed(Duration.zero);

    await pool.dispose();

    expect(await waiting, isNull);
    expect(workers.single.disposed, isTrue);
    await held!.release();
  });
}
