import 'package:flutter/material.dart';

import 'screens/chat_screen.dart';
import 'screens/home_screen.dart';
import 'screens/tasks_screen.dart';
import 'theme/tokens.dart';
import 'widgets/bottom_bar.dart';

class PocketAssistantApp extends StatelessWidget {
  const PocketAssistantApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pocket Assistant',
      theme: buildTheme(),
      debugShowCheckedModeBanner: false,
      home: const Shell(),
    );
  }
}

/// Three tabs, one session, one agent-built surface.
class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Expanded(
            child: IndexedStack(
              index: _index,
              children: const [HomeScreen(), ChatScreen(), TasksScreen()],
            ),
          ),
          BottomBar(index: _index, onChanged: (i) => setState(() => _index = i)),
        ],
      ),
    );
  }
}
