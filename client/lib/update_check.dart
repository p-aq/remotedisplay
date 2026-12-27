import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'controller_settings.dart';

/// Tells the home screen when a newer release is published on GitHub. One
/// request per launch (the GitHub API allows 60/h unauthenticated) to
/// api.github.com, which sees this network's internet address and, in the
/// User-Agent, the app's name and version; nothing else about this device is
/// sent. The update itself stays manual: the link opens the releases page. It
/// asks this fork's releases: the original project's don't have the camera and
/// microphone (Paolo, 2026-11-21). Settings has an off switch, on by default
/// like the server app's (decisions 0045, 0046).
class UpdateCheck {
  static const releasesApi =
      'https://api.github.com/repos/p-aq/remotedisplay/releases/latest';
  static const releasesPage =
      'https://github.com/p-aq/remotedisplay/releases/latest';

  /// Newer version available (e.g. "1.0.3"), or null.
  static final ValueNotifier<String?> available = ValueNotifier(null);
  static bool _ran = false;

  /// The check, once per launch, unless it is switched off; switching it on
  /// later runs it then.
  static Future<void> run() async {
    if (_ran || !ControllerSettings.updateCheck) return;
    _ran = true;
    try {
      final info = await PackageInfo.fromPlatform();
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 8);
      final req = await client.getUrl(Uri.parse(releasesApi));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'RemoteDisplayMC/${info.version}');
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode == 200) {
        final body = await res.transform(utf8.decoder).join();
        var tag = ((jsonDecode(body) as Map)['tag_name'] ?? '').toString();
        if (tag.startsWith('v')) tag = tag.substring(1);
        if (isNewer(tag, info.version) && ControllerSettings.updateCheck) {
          available.value = tag;
        }
      }
      client.close();
    } catch (e) {
      debugPrint('[update check] $e');
    }
  }

  /// "1.0.3" is newer than "1.0.2"; non-numeric parts count as 0. The fourth
  /// number is the fork's release (decision 0035): 1.0.16 < 1.0.16-paq.1 <
  /// 1.0.16-paq.2 < 1.0.17. Apple's form of 1.0.16-paq.1, "1.0.16.1", counts the same.
  static bool isNewer(String candidate, String current) {
    List<int> parts(String v) => v
        .split('+')
        .first
        .split('.')
        .map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
    final a = parts(candidate), b = parts(current);
    for (var i = 0; i < 4; i++) {
      final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }
}
