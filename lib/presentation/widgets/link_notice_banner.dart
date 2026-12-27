import 'package:flutter/material.dart';

/// What happened to a shared or pasted link, with at most one thing to do.
class LinkNotice {
  /// Creates a notice.
  const LinkNotice(
    this.message, {
    this.actionLabel,
    this.onAction,
    this.isBusy = false,
  });

  /// Text shown to the user.
  final String message;

  /// Label of the button; null shows none.
  final String? actionLabel;

  /// Called when the button is pressed.
  final VoidCallback? onAction;

  /// Whether something is still going on, which cannot be dismissed.
  final bool isBusy;
}

/// Banner under the address bar showing a [LinkNotice].
class LinkNoticeBanner extends StatelessWidget {
  /// Creates the banner.
  const LinkNoticeBanner({
    super.key,
    required this.notice,
    required this.onDismiss,
  });

  /// What to show.
  final LinkNotice notice;

  /// Called when the user closes the banner.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final String? actionLabel = notice.actionLabel;
    return Container(
      width: double.infinity,
      color: colors.secondaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: <Widget>[
          if (notice.isBusy) ...<Widget>[
            const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                notice.message,
                style: TextStyle(color: colors.onSecondaryContainer),
              ),
            ),
          ),
          if (actionLabel != null)
            TextButton(onPressed: notice.onAction, child: Text(actionLabel)),
          if (!notice.isBusy)
            IconButton(
              icon: const Icon(Icons.close),
              tooltip: 'Dismiss message',
              onPressed: onDismiss,
            ),
        ],
      ),
    );
  }
}
