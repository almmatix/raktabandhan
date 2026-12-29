import 'package:flutter/material.dart';
import '../services/backend.dart';
import 'consent_screen.dart';
import 'login_screen.dart';
import 'main_navigation_screen.dart';
import 'turn_on_alerts_screen.dart';
import 'username_screen.dart';

/// Where a signed-in account goes next: consent and registration, then the
/// username choice, then the app. Shared by the launch screen and every
/// sign-in screen. (Consent comes first, so nothing about the person is
/// saved before they agree; registration goes on to "Turn on alerts".) A
/// phone that never showed "Turn on alerts" and has notifications off sees
/// it once first, since the app no longer asks right after sign-in.
Future<Widget> signedInDestination() async {
  try {
    final profile = await Backend.instance.myDonorDoc();
    if (!profile.exists) return await Backend.instance.signInGone() ? const LoginScreen() : const ConsentScreen();
    if (profile.data()?['username'] == null) return const UsernameScreen(requiredChoice: true);
    if (await TurnOnAlertsScreen.shouldOffer()) return const TurnOnAlertsScreen(next: MainNavigationScreen());
    return const MainNavigationScreen();
  } catch (_) {
    // Offline at launch: Firestore's cache usually answers; if it can't,
    // open the app rather than strand the user on the splash.
    return const MainNavigationScreen();
  }
}
