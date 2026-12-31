import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Under a place search that came back empty. The address service answers the
/// same way for a wrong spelling and for no internet, so this names both.
class NoPlaceFound extends StatelessWidget {
  const NoPlaceFound({super.key});

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Text('No place found. Check the spelling and your internet.', style: TextStyle(fontSize: 13, color: AppColors.ink2, height: 1.4)),
      );
}
