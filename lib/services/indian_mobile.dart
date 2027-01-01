import 'package:flutter/services.dart';

/// For a box that holds a ten-digit mobile number. "+91 98765 43210" and
/// "098765 43210" become those ten digits; only cutting after the tenth saved
/// them as 9198765432, and "Share my number" sent that.
class IndianMobileFormatter extends TextInputFormatter {
  const IndianMobileFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    var digits = newValue.text.replaceAll(RegExp(r'\D'), '').replaceFirst(RegExp('^0+'), '');
    final country = digits.startsWith('91'); // or a number that begins like that: the twelfth digit tells
    if (country && digits.length >= 12) digits = digits.substring(2);
    final most = country && digits.length == 11 ? 11 : 10;
    if (digits.length > most) digits = digits.substring(0, most);
    if (digits == newValue.text) return newValue;
    return TextEditingValue(text: digits, selection: TextSelection.collapsed(offset: digits.length));
  }
}
