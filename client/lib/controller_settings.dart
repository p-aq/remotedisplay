import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// The controller's own settings (decision 0046), kept as the engine's local options so the
/// engine reads the same values: the network scan (`lan.rs`) and how a session starts with
/// the clipboard (`client.rs`). Each is on unless set to `N`; turning one back on removes
/// the value, so a missing value always means today's behaviour.
class ControllerSettings {
  /// Find computers on this network (the engine's broadcast and subnet scan).
  static const lanScanKey = 'rdmc-lan-scan';

  /// Share the clipboard in sessions (how every session starts).
  static const shareClipboardKey = 'rdmc-share-clipboard';

  /// Open rdmc:// links (each one is still confirmed in the app).
  static const linksKey = 'rdmc-open-links';

  /// Check for updates (one request to GitHub per launch).
  static const updateCheckKey = 'rdmc-update-check';

  /// Bumped on every change, for the views that show a setting's effect.
  static final changes = ValueNotifier<int>(0);

  static bool isOn(String value) => value.trim() != 'N';

  static bool get(String key) {
    try {
      return isOn(bind.mainGetLocalOption(key: key));
    } catch (_) {
      return true;
    }
  }

  static Future<void> set(String key, bool on) async {
    await bind.mainSetLocalOption(key: key, value: on ? '' : 'N');
    changes.value++;
  }

  static bool get lanScan => get(lanScanKey);
  static bool get shareClipboard => get(shareClipboardKey);
  static bool get links => get(linksKey);
  static bool get updateCheck => get(updateCheckKey);
}
