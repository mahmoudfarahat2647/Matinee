import 'package:downloader/domain/i_recent_sites.dart';
import 'package:downloader/infrastructure/webview_browser_data.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeRecentSites implements IRecentSites {
  int clearCalls = 0;
  bool fail = false;

  @override
  Future<List<RecentSite>> list({
    int limit = IRecentSites.defaultLimit,
  }) async => const <RecentSite>[];

  @override
  Future<void> record(RecentSite site) async {}

  @override
  Future<void> remove(String host) async {}

  @override
  Future<bool> setSaved(String host, bool saved) async => true;

  @override
  Future<void> clear() async {
    clearCalls++;
    if (fail) throw StateError('failed');
  }
}

void main() {
  test('clears recent sites, cookies and stored site data', () async {
    final _FakeRecentSites sites = _FakeRecentSites();
    int cookies = 0;
    int siteData = 0;
    final WebViewBrowserData data = WebViewBrowserData(
      recentSites: sites,
      deleteCookies: () async => cookies++,
      deleteSiteData: () async => siteData++,
    );

    await data.clear();

    expect(sites.clearCalls, 1);
    expect(cookies, 1);
    expect(siteData, 1);
  });

  test('clears the rest when one step fails, and then says so', () async {
    final _FakeRecentSites sites = _FakeRecentSites()..fail = true;
    int cookies = 0;
    int siteData = 0;
    final WebViewBrowserData data = WebViewBrowserData(
      recentSites: sites,
      deleteCookies: () async {
        cookies++;
        throw StateError('cookies failed');
      },
      deleteSiteData: () async => siteData++,
    );

    await expectLater(data.clear(), throwsStateError);

    expect(sites.clearCalls, 1);
    expect(cookies, 1);
    expect(siteData, 1);
  });
}
