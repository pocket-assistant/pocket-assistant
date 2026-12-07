import 'package:flutter/material.dart';

void main() => runApp(const PocketAssistantApp());

class PocketAssistantApp extends StatelessWidget {
  const PocketAssistantApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pocket Assistant',
      home: Scaffold(body: Center(child: Text('Pocket Assistant'))),
    );
  }
}
