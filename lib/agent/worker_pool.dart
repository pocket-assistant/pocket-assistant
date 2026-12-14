import 'dart:async';

import 'pi_worker.dart';

/// Read-only workers for background runs. Two fit the phone, and the pool size
/// is the only limit on how many tasks, reviews and proactive runs overlap.
const readOnlyWorkerCount = 2;

/// Builds one worker for [slot], or null when no real Pi can start.
typedef WorkerBuilder = Future<AgentWorker?> Function(int slot);

/// One worker held for the duration of a run. [release] always returns it.
class WorkerLease {
  WorkerLease._(this.worker, this._pool);

  final AgentWorker worker;
  final WorkerPool _pool;
  bool _released = false;

  Future<void> release() async {
    if (_released) return;
    _released = true;
    await _pool._release(worker);
  }
}

/// Warm read-only workers with a wait queue.
///
/// Chat has its own single turn and never touches this pool, so a task cannot
/// block the user and a user turn cannot block the pool. Workers are built
/// lazily, up to [capacity]; a run that finds them all busy waits for one.
class WorkerPool {
  WorkerPool({required this.build, this.capacity = readOnlyWorkerCount});

  final WorkerBuilder build;
  final int capacity;

  final List<AgentWorker> _all = [];
  final List<AgentWorker> _idle = [];
  final List<Completer<WorkerLease?>> _waiting = [];
  int _building = 0;
  int _nextSlot = 0;
  bool _disposed = false;
  // Building writes the shared provider route and guest context files; one at
  // a time keeps two cold starts from racing each other.
  Future<void> _buildLock = Future.value();

  /// Workers built so far, busy or idle.
  int get built => _all.length;

  /// Workers a run is holding right now.
  int get active => _all.length - _idle.length;

  Future<WorkerLease?> acquire() async {
    if (_disposed) return null;
    if (_idle.isNotEmpty) return WorkerLease._(_idle.removeLast(), this);
    if (_all.length + _building < capacity) {
      _building++;
      AgentWorker? worker;
      final next = _buildLock.then((_) => build(_nextSlot++));
      _buildLock = next.then((_) {}, onError: (Object _) {});
      try {
        worker = await next;
      } catch (_) {
        worker = null;
      }
      _building--;
      if (_disposed) {
        await worker?.dispose();
        return null;
      }
      if (worker == null) {
        _failWaiting();
        return null;
      }
      _all.add(worker);
      return WorkerLease._(worker, this);
    }
    final waiter = Completer<WorkerLease?>();
    _waiting.add(waiter);
    return waiter.future;
  }

  Future<void> _release(AgentWorker worker) async {
    if (_disposed) {
      await worker.dispose();
      return;
    }
    while (_waiting.isNotEmpty) {
      final waiter = _waiting.removeAt(0);
      if (!waiter.isCompleted) {
        waiter.complete(WorkerLease._(worker, this));
        return;
      }
    }
    _idle.add(worker);
  }

  void _failWaiting() {
    for (final waiter in _waiting) {
      if (!waiter.isCompleted) waiter.complete(null);
    }
    _waiting.clear();
  }

  /// Stops every worker and fails a queued run. A lease still out disposes its
  /// worker on release; calling twice is safe.
  Future<void> dispose() async {
    _disposed = true;
    _failWaiting();
    final workers = List<AgentWorker>.of(_all);
    _all.clear();
    _idle.clear();
    for (final worker in workers) {
      await worker.dispose();
    }
  }
}
