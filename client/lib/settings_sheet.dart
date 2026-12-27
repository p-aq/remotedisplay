import 'package:flutter/material.dart';

import 'controller_settings.dart';
import 'home_ui.dart';

/// The controller's Settings (decision 0046): what it sends on the network, to the Macs and
/// to GitHub, each with a switch and the words for what it does. All four are on by
/// default, as before.
class SettingsSheet extends StatefulWidget {
  final HomeUi ui;

  /// Called after a switch changed, with its key.
  final void Function(String key, bool on) onChanged;

  const SettingsSheet({super.key, required this.ui, required this.onChanged});

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  Future<void> _set(String key, bool on) async {
    await ControllerSettings.set(key, on);
    if (mounted) setState(() {});
    widget.onChanged(key, on);
  }

  @override
  Widget build(BuildContext context) {
    final ui = widget.ui;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Settings',
              style: TextStyle(
                  color: ui.fg, fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 14),
          _row(
            ui,
            ControllerSettings.lanScanKey,
            'Find computers on this network',
            'When the app starts, when you come back to it after a minute and on '
                'Refresh, it broadcasts a discovery ping and asks addresses of each network '
                'this computer is on (Wi-Fi, Ethernet, a VPN) whether they run Remote '
                'Display MC Server (a ping to UDP port 21119 and a connection to port '
                '21118): every address of a network of up to 256, the 256 around this '
                'computer on one of up to 1,024, none on a larger one. Off: only computers '
                'you added by address, the ones you connected to and your Tailscale '
                'devices are checked.',
          ),
          _row(
            ui,
            ControllerSettings.shareClipboardKey,
            'Share the clipboard in sessions',
            'While a session is open, text, formatted text and pictures you copy go to '
                'the Mac, and what you copy on the Mac comes here. Every session starts '
                'this way; change it for the session you are in from its Input menu. '
                'Files go only with "Enable file copy and paste", which also needs file '
                'transfer turned on in the Mac\'s server.',
          ),
          _row(
            ui,
            ControllerSettings.linksKey,
            'Open rdmc:// links',
            'A link from a web page, a message or another app can ask this app to open a '
                'screen session. You are asked first, every time, with the address; a '
                'password in a link is never used. Off: links are refused.',
          ),
          _row(
            ui,
            ControllerSettings.updateCheckKey,
            'Check for updates',
            'Once each time the app starts, it asks GitHub (api.github.com) for the '
                'latest release of Remote Display MC. GitHub sees this network\'s internet '
                'address and the app\'s version; nothing is downloaded or installed.',
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(),
              style: TextButton.styleFrom(foregroundColor: ui.fgSoft),
              child: const Text('Done'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(HomeUi ui, String key, String title, String detail) {
    final on = ControllerSettings.get(key);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        color: ui.fg,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(detail,
                    style: TextStyle(
                        color: ui.muted, fontSize: 12, height: 1.35)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Switch(
            value: on,
            activeColor: ui.accent,
            onChanged: (v) => _set(key, v),
          ),
        ],
      ),
    );
  }
}
