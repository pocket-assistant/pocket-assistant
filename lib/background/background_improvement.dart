import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../improvement/improvement_controller.dart';
import '../memory/memory_store.dart';
import '../settings/app_settings.dart';
import '../skills/skill_store.dart';
import '../tasks/task_store.dart';

/// The WorkManager worker asks for one improvement run; this builds the pieces
/// the Shell would build and runs the same controller. When the app is closed
/// there is no Shell, so nothing else exists in the isolate.
class BackgroundImprovement {
  BackgroundImprovement._();

  static ImprovementController? _controller;

  static Future<void> cancel() async {
    final controller = _controller;
    _controller = null;
    try {
      await controller?.cancel();
    } catch (e) {
      debugPrint('background improvement: cancel: $e');
    }
  }

  static Future<bool> runTick() async {
    ImprovementController? controller;
    try {
      final directory = await getApplicationSupportDirectory();
      final settings = AppSettings(dataDir: directory);
      await settings.load();
      if (!settings.hasKey ||
          (settings.model.isEmpty && settings.reviewModel.isEmpty)) {
        return true;
      }

      final memory = MemoryStore(dataDir: directory);
      await memory.load();
      final skills = SkillStore(dataDir: directory);
      await skills.load();
      final tasks = TaskStore(dataDir: directory);
      await tasks.load();

      controller = ImprovementController(
        settings: settings,
        memory: memory,
        skills: skills,
        tasks: tasks,
      );
      _controller = controller;
      await controller.load();
      await controller.maybeRun(trigger: 'scheduled');
      return true;
    } catch (e) {
      debugPrint('background improvement: $e');
      // A failure is not a reason for WorkManager to hammer the device.
      return true;
    } finally {
      _controller = null;
      controller?.dispose();
    }
  }
}
