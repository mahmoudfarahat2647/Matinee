import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'bundled_licenses.dart';

/// Shows the source code link and the third-party licenses.
class LicensesPage extends StatelessWidget {
  /// Creates the page; [openUrl] opens the link instead of the in-app browser.
  const LicensesPage({super.key, this.openUrl});

  /// Replaces opening the link in the in-app browser for tests.
  final Future<void> Function(String url)? openUrl;

  /// Where Matinee's source code lives.
  static const String sourceUrl =
      'https://github.com/mahmoudfarahat2647/downloader';

  Future<void> _openSource() async {
    final Future<void> Function(String url)? opener = openUrl;
    if (opener != null) {
      await opener(sourceUrl);
      return;
    }
    try {
      final InAppBrowser browser = InAppBrowser();
      await browser.openUrlRequest(
        urlRequest: URLRequest(url: WebUri(sourceUrl)),
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Licenses and source code'),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(
        children: <Widget>[
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: const Text('Source code'),
            subtitle: const Text(sourceUrl),
            trailing: const Icon(Icons.open_in_new),
            onTap: () => unawaited(_openSource()),
          ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: const Text('Third-party licenses'),
            subtitle: const Text('Matinee is free software under GPL-3.0.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              registerBundledLicenses();
              showLicensePage(
                context: context,
                applicationName: 'Matinee',
                applicationLegalese: 'Matinee is free software under GPL-3.0.',
                applicationVersion: 'Source: $sourceUrl',
              );
            },
          ),
        ],
      ),
    );
  }
}
