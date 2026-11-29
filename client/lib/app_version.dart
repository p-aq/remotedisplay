import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// The client's own version, "1.0.16-paq.1 (18)", read once from the bundle. Shown
/// on the home screen's footer and at the end of the session's display menu, so a
/// screenshot always tells which build it is.
class AppVersion {
  static final ValueNotifier<String> label = ValueNotifier('');

  static Future<void> load() async {
    if (label.value.isNotEmpty) return;
    try {
      final info = await PackageInfo.fromPlatform();
      final version = display(info.version);
      label.value =
          info.buildNumber.isEmpty ? version : '$version (${info.buildNumber})';
    } catch (e) {
      debugPrint('[version] $e');
    }
  }

  /// The fork's version as people see it, "1.0.16-paq.1" (decision 0035). On macOS
  /// and iOS, Flutter gives the bundle Apple's numbers-only form, "1.0.16.1".
  static String display(String version) {
    final m = RegExp(r'^(\d+\.\d+\.\d+)\.(\d+)$').firstMatch(version);
    return m == null ? version : '${m[1]}-paq.${m[2]}';
  }
}
