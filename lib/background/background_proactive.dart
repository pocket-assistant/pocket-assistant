import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../a2ui/home_controller.dart';
import '../memory/memory_store.dart';
import '../proactive/proactive_controller.dart';
import '../skills/skill_store.dart';
import '../settings/app_settings.dart';
import 'background_improvement.dart';

/// The WorkManager worker asks for one proactive turn; this builds the pieces
/// the Shell would build and runs the same controller. When the app is closed
/// there is no Shell, so nothing else exists in the isolate.
class BackgroundProactive {
  BackgroundProactive._();

  static const _channel = MethodChannel('pocketassistant/background');
  static ProactiveController? _controller;

  static void register() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'runProactive':
          return runTick();
        case 'runImprovement':
          return BackgroundImprovement.runTick();
        default:
          return false;
      }
    });
  }

  /// The user is about to type: a background turn must not hold the session.
  static Future<void> cancel() async {
    final controller = _controller;
    _controller = null;
    await controller?.cancel();
  }

  static Future<bool> runTick() async {
    ProactiveController? controller;
    try {
      final directory = await getApplicationSupportDirectory();
      final settings = AppSettings(dataDir: directory);
      await settings.load();
      if (!settings.hasKey || settings.model.isEmpty) return true;

      final memory = MemoryStore(dataDir: directory);
      await memory.load();
      final skills = SkillStore(dataDir: directory);
      await skills.load();
      final home = HomeController(dataDir: directory);
      await home.load();

      controller = ProactiveController(
        settings: settings,
        home: home,
        memory: memory,
        skills: skills,
      );
      _controller = controller;
      await controller.load();
      await controller.maybeRun();
      return true;
    } catch (e) {
      debugPrint('background proactive: $e');
      // A failure is not a reason for WorkManager to hammer the device.
      return true;
    } finally {
      _controller = null;
      controller?.dispose();
    }
  }
}