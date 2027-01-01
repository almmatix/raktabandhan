import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../services/native_call.dart';

/// The phone's camera or gallery. Null when they chose nothing, or when it
/// couldn't be opened (no camera app, or switched off): that is then said here.
Future<XFile?> pickPhoto(BuildContext context, ImageSource source, {double? maxWidth, double? maxHeight, int? imageQuality}) async {
  XFile? picked;
  var opened = false;
  try {
    picked = await ImagePicker().pickImage(source: source, maxWidth: maxWidth, maxHeight: maxHeight, imageQuality: imageQuality);
    // Without a camera app Android answers "there is none" and "cancelled" in
    // the same moment, and the plugin passes on whichever it hears first.
    opened = picked != null || source != ImageSource.camera || await NativeCall.hasCamera();
    if (!opened) print('DIAG the plugin said cancelled'); // ignore: avoid_print
  } catch (_) {
    // Said below.
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(source == ImageSource.camera ? 'Couldn’t open the camera. Choose a photo from the gallery instead.' : 'Couldn’t open your photos. Please try again.'),
    ));
  }
  return picked;
}
