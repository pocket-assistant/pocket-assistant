import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The hamburger every tab carries in its top-left corner. It opens the app
/// drawer; the trailing gap matches the button so [center] is truly centred.
class ScreenMenu extends StatelessWidget {
  const ScreenMenu({
    this.padding = const EdgeInsets.fromLTRB(8, 8, 8, 0),
    this.center,
    super.key,
  });

  final EdgeInsetsGeometry padding;
  final Widget? center;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          IconButton(
            tooltip: 'Menu',
            onPressed: () => Scaffold.of(context).openDrawer(),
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
