import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/tokens.dart';

/// The white "Chief" pill with the live dot. Shared by Home's header and the
/// Chat portrait.
class ChiefPill extends StatelessWidget {
  const ChiefPill({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 16, 8),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Pd.hairline),
        boxShadow: const [
          BoxShadow(color: Color(0x1A1C1712), blurRadius: 12, offset: Offset(0, 3)),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgPicture.asset('assets/figma/live.svg', width: 7, height: 7),
          const SizedBox(width: 7),
          const Text(
            'Chief',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              letterSpacing: -0.2,
              color: Pd.ink,
            ),
          ),
        ],
      ),
    );
  }
}
