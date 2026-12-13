import 'package:flutter/material.dart';

import 'app.dart';
import 'background/background_proactive.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Registered before the UI exists: a WorkManager wake can land with no Shell.
  BackgroundProactive.register();
  debugPrint('startup: main');
  runApp(const PocketAssistantApp());
}
