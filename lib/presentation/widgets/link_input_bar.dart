import 'dart:async';

import 'package:downloader/domain/video_url_matcher.dart';
import 'package:downloader/presentation/theme/matinee_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Fixed bottom input row for typing or pasting a video link on the Videos tab.
class LinkInputBar extends StatefulWidget {
  /// Creates the link input bar.
  const LinkInputBar({
    super.key,
    required this.onSubmitted,
    this.readClipboard,
  });

  /// Called with a validated `http`/`https` link.
  final ValueChanged<String> onSubmitted;

  /// Optional clipboard reader for tests; defaults to [Clipboard.getData].
  final Future<String?> Function()? readClipboard;

  /// Error text shown when pasted or submitted text is not an `http(s)` link.
  static const String invalidLinkMessage =
      'That’s not a link. Copy a video link and try again.';

  @override
  State<LinkInputBar> createState() => _LinkInputBarState();
}

class _LinkInputBarState extends State<LinkInputBar> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  String? _error;
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final bool hasText = _controller.text.trim().isNotEmpty;
    if (hasText != _hasText || _error != null) {
      setState(() {
        _hasText = hasText;
        _error = null;
      });
    }
  }

  void _acceptOrFail(String raw) {
    final String trimmed = raw.trim();
    // Uri.parse encodes spaces, so text after a link would pass as part of it.
    final bool isWholeLink =
        !trimmed.contains(RegExp(r'\s')) && VideoUrlMatcher.isPageUrl(trimmed);
    final String? candidate = isWholeLink
        ? trimmed
        : VideoUrlMatcher.extractFirstUrl(trimmed);
    if (candidate == null || !VideoUrlMatcher.isPageUrl(candidate)) {
      setState(() => _error = LinkInputBar.invalidLinkMessage);
      return;
    }
    _controller.clear();
    _focusNode.unfocus();
    setState(() {
      _error = null;
      _hasText = false;
    });
    widget.onSubmitted(candidate);
  }

  void _onSubmit() {
    if (_controller.text.trim().isEmpty) return;
    _acceptOrFail(_controller.text);
  }

  Future<void> _onPaste() async {
    String? text;
    try {
      final Future<String?> Function()? reader = widget.readClipboard;
      if (reader != null) {
        text = await reader();
      } else {
        final ClipboardData? data = await Clipboard.getData(
          Clipboard.kTextPlain,
        );
        text = data?.text;
      }
    } catch (_) {
      text = null;
    }
    if (!mounted) return;
    _acceptOrFail(text ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme texts = Theme.of(context).textTheme;
    final String? error = _error;
    return Material(
      color: colors.surfaceContainer,
      child: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    autocorrect: false,
                    enableSuggestions: false,
                    maxLines: 1,
                    style: texts.bodyMedium?.copyWith(color: colors.onSurface),
                    decoration: InputDecoration(
                      hintText: 'Paste a link',
                      hintStyle: texts.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                      filled: true,
                      fillColor: colors.surface,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                      suffixIcon: _hasText
                          ? IconButton(
                              icon: const Icon(Icons.arrow_forward),
                              tooltip: 'Open link',
                              onPressed: _onSubmit,
                            )
                          : null,
                    ),
                    onSubmitted: (_) => _onSubmit(),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(76, MatineeTheme.minTapTarget),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: () => unawaited(_onPaste()),
                  child: const Text('Paste'),
                ),
              ],
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
                child: Text(
                  error,
                  style: texts.bodySmall?.copyWith(color: colors.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
