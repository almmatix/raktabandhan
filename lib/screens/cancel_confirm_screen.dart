import 'package:flutter/material.dart';
import '../theme/app_colors.dart';
import '../widgets/brand_glyph.dart';
import '../widgets/rb_icon.dart';

class CancelConfirmScreen extends StatelessWidget {
  /// Why, when it wasn't the person's own choice (requestOutcomeNote).
  final String? note;

  const CancelConfirmScreen({super.key, this.note});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.warmPageBackground,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 30),
            child: Column(
              children: [
                const BrandGlyph(icon: RbGlyph.close, tone: GlyphTone.neutral, size: 56),
                const SizedBox(height: 16),
                const Text(
                  'Request cancelled',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w500, color: AppColors.textPrimaryWarm),
                ),
                const SizedBox(height: 8),
                Text(
                  note ?? 'Donors no longer see it. If you still need blood later, raise a new request.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13.5, color: AppColors.textSecondary, height: 1.5),
                ),
                const SizedBox(height: 22),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).popUntil((route) => route.isFirst),
                    child: const Text('Back to home'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
