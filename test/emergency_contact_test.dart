// The emergency contact can be called from the page: the phone's own dialler
// opens with the saved number. The number itself stays masked on the page.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rakta_bandhan/screens/emergency_contact_screen.dart';
import 'package:rakta_bandhan/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final dialler in [true, false]) {
    testWidgets(dialler ? 'Call opens the dialler with the saved number' : 'a phone that can’t call says so', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'rb_ec_name': 'Meera Sharma', 'rb_ec_relationship': 'Sister', 'rb_ec_phone': '9876543211'});
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final opened = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'launch') opened.add((call.arguments as Map)['url']);
        return dialler;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(MaterialApp(theme: AppTheme.lightTheme, home: const EmergencyContactScreen()));
      await tester.pumpAndSettle();
      expect(find.textContaining('9876543211'), findsNothing);
      await tester.ensureVisible(find.text('Call Meera'));
      await tester.tap(find.text('Call Meera'));
      await tester.pumpAndSettle();
      expect(opened, ['tel:+919876543211']);
      expect(find.textContaining('Couldn’t open that'), dialler ? findsNothing : findsOneWidget);
    });
  }
}
