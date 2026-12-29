import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/call_service.dart';
import '../services/native_call.dart';
import '../services/push_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import 'rb_icon.dart';
import 'settings_snack_bar.dart';

/// What would stop this phone from ringing, or the other person from hearing
/// you, most serious first.
enum CallProblem { notifications, microphone, fullScreen, background, autostart }

/// Phone makers known to close apps to save battery whatever Android says.
/// Their own switches can't be read, so the advice is shown once.
const _closesApps = {'xiaomi', 'redmi', 'poco', 'oppo', 'realme', 'vivo', 'iqoo', 'oneplus', 'huawei', 'honor', 'tecno', 'infinix', 'itel'};

CallProblem? firstCallProblem({
  required bool? notifications,
  required ({bool mic, bool restricted, String maker})? health,
  required bool fullScreen,
  required bool tipSeen,
}) {
  if (notifications == false) return CallProblem.notifications;
  if (health == null) return null; // iPhone and web can't tell
  if (!health.mic) return CallProblem.microphone;
  if (!fullScreen) return CallProblem.fullScreen;
  if (health.restricted) return CallProblem.background;
  if (!tipSeen && _closesApps.contains(health.maker)) return CallProblem.autostart;
  return null;
}

/// Shown next to the call buttons until this phone is ready for calls: one
/// problem at a time, with the button that fixes it. Checks again when the
/// app comes back from the phone's settings.
class CallReadyNotice extends StatefulWidget {
  /// The matched person's first name.
  final String name;
  final EdgeInsets margin;

  const CallReadyNotice({super.key, required this.name, this.margin = const EdgeInsets.only(bottom: 12)});

  @override
  State<CallReadyNotice> createState() => _CallReadyNoticeState();
}

class _CallReadyNoticeState extends State<CallReadyNotice> with WidgetsBindingObserver {
  static const _tipKey = 'rb_autostart_tip_seen';
  CallProblem? _problem;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    final problem = firstCallProblem(
      notifications: await PushService.instance.notificationsAllowed(),
      health: await NativeCall.health(),
      fullScreen: await NativeCall.fullScreenAllowed(),
      tipSeen: (await SharedPreferences.getInstance()).getBool(_tipKey) ?? false,
    );
    if (mounted) setState(() => _problem = problem);
  }

  Future<void> _fix(CallProblem problem) async {
    final messenger = ScaffoldMessenger.of(context);
    switch (problem) {
      case CallProblem.notifications:
        if (await PushService.instance.refusedBefore()) {
          await Geolocator.openAppSettings();
        } else if (!await PushService.instance.requestPermission()) {
          messenger.showSnackBar(openSettingsSnackBar('Notifications are still off. Allow them in your phone’s settings.'));
        }
      case CallProblem.microphone:
        if (!await askForMicrophone()) {
          messenger.showSnackBar(openSettingsSnackBar('The microphone is still off. Allow it in your phone’s settings.'));
        }
      case CallProblem.fullScreen:
        await NativeCall.askFullScreen();
      case CallProblem.background || CallProblem.autostart:
        await Geolocator.openAppSettings();
    }
    await _check();
  }

  Future<void> _hideTip() async {
    await (await SharedPreferences.getInstance()).setBool(_tipKey, true);
    await _check();
  }

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    if (problem == null) return const SizedBox.shrink();
    final (text, action) = switch (problem) {
      CallProblem.notifications => ('Notifications are off, so this phone can’t ring when ${widget.name} calls.', 'Turn on'),
      CallProblem.microphone => ('Calls need the microphone, so ${widget.name} can hear you.', 'Allow microphone'),
      CallProblem.fullScreen => ('While this phone is locked, a call shows only as a small banner. Let it fill the screen so you don’t miss it.', 'Allow'),
      CallProblem.background => ('This phone stops the app in the background, so calls may not ring. Set its battery use to Unrestricted.', 'Open settings'),
      CallProblem.autostart => ('This phone may close apps to save battery, and then calls don’t ring. In settings, turn on Autostart and set battery use to No restrictions.', 'Open settings'),
    };
    final button = TextButton.styleFrom(foregroundColor: AppColors.goldDeepest, padding: const EdgeInsets.symmetric(horizontal: 8));
    const label = TextStyle(fontSize: 13, fontWeight: FontWeight.w600);
    return Container(
      margin: widget.margin,
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 2),
      decoration: BoxDecoration(color: AppColors.goldTint, borderRadius: BorderRadius.circular(AppTheme.controlRadius)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const RbIcon(RbGlyph.alertCircle, size: 16, color: AppColors.goldDeep),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(fontSize: 12.5, color: AppColors.goldDeepest, height: 1.4)),
                Wrap(
                  children: [
                    TextButton(style: button, onPressed: () => _fix(problem), child: Text(action, style: label)),
                    if (problem == CallProblem.autostart) TextButton(style: button, onPressed: _hideTip, child: const Text('Got it', style: label)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
