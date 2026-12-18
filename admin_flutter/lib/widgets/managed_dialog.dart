import 'package:flutter/material.dart';

/// Dialog controllers live until the route's closing animation has unmounted.
class ManagedDialog extends StatefulWidget {
  final List<TextEditingController> controllers;
  final Widget child;
  const ManagedDialog({
    super.key,
    required this.controllers,
    required this.child,
  });
  @override
  State<ManagedDialog> createState() => _ManagedDialogState();
}

class _ManagedDialogState extends State<ManagedDialog> {
  @override
  void dispose() {
    for (final c in widget.controllers) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
