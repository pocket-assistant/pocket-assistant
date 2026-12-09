import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../screens/settings_screen.dart';
import '../settings/app_settings.dart';

/// The hamburger every tab carries in its top-left corner. It opens Settings;
/// the rest of the drawer's future lives behind the same control.
///
/// [center] lets a screen put its own identity in the middle without moving the
/// hamburger: the trailing gap matches the button so the centre is true.
class ScreenMenu extends StatelessWidget {
  const ScreenMenu({
    required this.settings,
    this.padding = const EdgeInsets.fromLTRB(8, 8, 8, 0),
    this.center,
    super.key,
  });

  final AppSettings settings;
  final EdgeInsetsGeometry padding;
  final Widget? center;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          IconButton(
            tooltip: 'Settings',
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => SettingsScreen(settings: settings),
            )),
            icon: SvgPicture.asset('assets/figma/menu.svg', width: 24, height: 24),
          ),
          Expanded(
            child: center == null ? const SizedBox.shrink() : Center(child: center),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }
}
