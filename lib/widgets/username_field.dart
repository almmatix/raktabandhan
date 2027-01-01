import 'dart:async';

import 'package:flutter/material.dart';

import '../services/backend.dart';
import '../services/usernames.dart';
import 'rb_ui.dart';

class UsernameField extends StatefulWidget {
  final TextEditingController controller;
  final String? currentUsername;
  const UsernameField({super.key, required this.controller, this.currentUsername});

  @override
  State<UsernameField> createState() => _UsernameFieldState();
}

class _UsernameFieldState extends State<UsernameField> {
  Timer? _timer;
  String? _status;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  void _changed() {
    _timer?.cancel();
    final value = widget.controller.text.trim();
    final invalid = validateUsername(value);
    setState(() {
      _status = value.isEmpty ? null : invalid ?? 'Checking availability…';
      _error = invalid != null;
    });
    if (invalid != null) return;
    _timer = Timer(const Duration(milliseconds: 400), () => _check(value));
  }

  Future<void> _check(String value) async {
    try {
      final available = value == widget.currentUsername || await Backend.instance.usernameAvailable(value);
      if (!mounted || widget.controller.text.trim() != value) return;
      setState(() {
        _status = available ? 'Available' : 'Already taken. Choose another.';
        _error = !available;
      });
    } catch (_) {
      if (mounted && widget.controller.text.trim() == value) {
        setState(() {
          _status = 'Couldn’t check this name. Trying again…';
          _error = true;
        });
        _timer = Timer(const Duration(seconds: 4), () => _check(value)); // by itself, once the phone is online
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RbField(
    'Username',
    TextField(
      controller: widget.controller,
      autocorrect: false,
      textCapitalization: TextCapitalization.none,
      maxLength: 20,
      decoration: InputDecoration(
        hintText: 'Choose a username',
        prefixText: '@',
        helperText: _error ? null : _status ?? '3–20 lowercase letters, numbers or _. Start with a letter.',
        helperMaxLines: 2,
        errorText: _error ? _status : null,
        errorMaxLines: 2,
      ),
    ),
  );
}
