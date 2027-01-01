import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

/// The phone's camera or gallery. Null when they chose nothing, or when it
/// couldn't be opened (no camera app, or switched off): that is then said here.
Future<XFile?> pickPhoto(BuildContext context, ImageSource source, {double? maxWidth, double? maxHeight, int? imageQuality}) async {
  try {
    return await ImagePicker().pickImage(source: source, maxWidth: maxWidth, maxHeight: maxHeight, imageQuality: imageQuality);
  } catch (_) {
    if (!context.mounted) return null;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(source == ImageSource.camera ? 'Couldn’t open the camera. Choose a photo from the gallery instead.' : 'Couldn’t open your photos. Please try again.'),
    ));
    return null;
  }
}
