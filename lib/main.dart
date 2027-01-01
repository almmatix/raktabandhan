import 'dart:async';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart' show LicenseEntry, LicenseEntryWithLineBreaks, LicenseRegistry, defaultTargetPlatform, kIsWeb, kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'services/backend.dart';
import 'services/call_service.dart';
import 'services/native_call.dart';
import 'services/push_service.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'screens/call_screen.dart';
import 'screens/splash_screen.dart';
import 'widgets/tap_guard.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Both fonts ship in assets/google_fonts/: no download on a weak hospital
  // network, and no request (with the phone's IP) to Google's font servers.
  GoogleFonts.config.allowRuntimeFetching = false;
  LicenseRegistry.addLicense(_fontLicenses);
  await initFirebase();
  _reportCrashes();
  _softErrorWidget();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  // As Android 15 does by itself; older ones left a white strip under dark pages.
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  // Background messages and notification taps; then the phone's own ringing
  // page. Answer on it opens the app straight into the call.
  await PushService.instance.init();
  final answered = await NativeCall.init();
  runApp(MyApp(call: answered == null ? null : CallService.instance.answer(answered)));
}

Stream<LicenseEntry> _fontLicenses() async* {
  for (final family in ['Barlow', 'Newsreader']) {
    yield LicenseEntryWithLineBreaks([family], await rootBundle.loadString('assets/google_fonts/OFL-$family.txt'));
  }
}

/// A picture that couldn't load (Flutter calls that silent) is no crash, and
/// its address would say which map somebody looked at, or whose photo.
bool isCrash(FlutterErrorDetails details) => !details.silent;

String withoutAddresses(String error) => error.replaceAll(RegExp(r'\w+://\S+'), '(address)');

/// Release phone builds send crashes to Crashlytics; debug builds collect
/// nothing. Only the error, its stack trace and the device details travel:
/// no user id and no custom keys are ever set.
void _reportCrashes() {
  final phone = !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);
  if (!phone) return;
  unawaited(FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(kReleaseMode).catchError((_) {}));
  if (!kReleaseMode) return;
  FlutterError.onError = (details) {
    if (isCrash(details)) FirebaseCrashlytics.instance.recordFlutterFatalError(details);
  };
  WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
    FirebaseCrashlytics.instance.recordError(withoutAddresses('$error'), stack, fatal: true);
    return true;
  };
}

/// A widget that throws must not paint the framework's full-screen grey box
/// in release builds. `--dart-define=SHOW_ERRORS=true` adds the exception
/// text, for test builds only.
void _softErrorWidget() {
  if (!kReleaseMode) return;
  const showDetails = bool.fromEnvironment('SHOW_ERRORS');
  ErrorWidget.builder = (details) => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              showDetails ? 'Something went wrong here:\n${details.exceptionAsString()}' : 'Something went wrong on this screen. Please go back and try again.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12.5, color: AppColors.ink2, height: 1.4),
            ),
          ),
        ),
      );
}

final _tapGuard = TapGuard();

class MyApp extends StatelessWidget {
  /// The call whose Answer button opened the app: it is the first screen, and
  /// the usual start follows when it ends.
  final ActiveCall? call;

  const MyApp({super.key, this.call});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorObservers: [_tapGuard],
      title: 'Rakta Bandhan',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      // The final artifact's shell is a fixed ~430px mobile composition,
      // centred on wide viewports rather than stretched full-width. This
      // must live in MaterialApp.builder (wrapping the Navigator's output),
      // not inside a single screen — a screen-local wrap only covers that
      // screen's own route; every screen reached via Navigator.push renders
      // as its own top-level route and would bypass a wrap placed anywhere
      // lower in the tree.
      builder: (context, child) {
        // Dark status/nav-bar icons wherever a screen sets none (AppBars and
        // the ember screens set their own), so white icons never linger.
        final page = AnnotatedRegion<SystemUiOverlayStyle>(
          value: AppTheme.systemBarsOnLight,
          child: _tapGuard.around(child ?? const SizedBox.shrink()),
        );
        if (!kIsWeb) return page;
        return ColoredBox(
          color: AppColors.warmPageBackground,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: page,
            ),
          ),
        );
      },
      home: call == null ? const SplashScreen() : CallScreen(call: call!),
    );
  }
}
