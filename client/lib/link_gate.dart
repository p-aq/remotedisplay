import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// rdmc:// links and command-line requests (decision 0046).
///
/// Nothing from outside the app opens a session by itself. The engine's `handleUriLink`
/// hands every request it parsed to [LinkGate] (`uriLinkHook`, HOOKS.md #12); on mobile the
/// home hands its links over too. Only screen sessions to an address the engine connects to
/// directly can be asked for, and each one is confirmed inside the app, naming the address,
/// with Cancel as the default. A password in a link is never used; a password given on the
/// command line (a program on this computer) is used after the confirmation, never saved.

/// What a request asks to open.
enum LinkKind { screen, fileTransfer, camera, tunnel, rdp, terminal }

extension LinkKindWords on LinkKind {
  /// "a screen session", "a terminal"… for the dialogs.
  String get words => switch (this) {
        LinkKind.screen => 'a screen session',
        LinkKind.fileTransfer => 'a file transfer',
        LinkKind.camera => 'a camera view',
        LinkKind.tunnel => 'a TCP tunnel',
        LinkKind.rdp => 'an RDP tunnel',
        LinkKind.terminal => 'a terminal',
      };
}

/// One request, as the engine's arguments put it (`--connect <address> --password …`).
class LinkRequest {
  final LinkKind kind;

  /// The address, exactly as the request named it.
  final String target;

  /// From a link (the system, a browser, another app, or what another copy of this app
  /// forwarded); false only for the arguments this process was launched with.
  final bool fromLink;

  /// The request carried a password (`password=` or `--password`), used or not.
  final bool carriedPassword;

  /// The password to use: only a command-line one, never a link's.
  final String? password;

  const LinkRequest({
    required this.kind,
    required this.target,
    required this.fromLink,
    this.carriedPassword = false,
    this.password,
  });

  /// "A link" or "A program on this computer", for the dialogs.
  String get source => fromLink ? 'A link' : 'A program on this computer';

  @override
  String toString() =>
      'LinkRequest(${kind.name} $target, fromLink: $fromLink, password: $carriedPassword)';
}

/// Reads the engine's arguments. Null when they ask for no session at all (a launch with
/// unrelated arguments, an empty target), so nothing is shown. The last kind given wins, as
/// in the engine; `--relay`, `--switch_uuid` and `--request-approval` are dropped (no relay
/// or rendezvous server, no switching sides, no approval on a headless Mac).
LinkRequest? parseLinkArgs(List<String> args, {required bool fromLink}) {
  const kinds = {
    '--connect': LinkKind.screen,
    '--play': LinkKind.screen,
    '--file-transfer': LinkKind.fileTransfer,
    '--view-camera': LinkKind.camera,
    '--port-forward': LinkKind.tunnel,
    '--rdp': LinkKind.rdp,
    '--terminal': LinkKind.terminal,
    '--terminal-admin': LinkKind.terminal,
  };
  LinkKind? kind;
  String? target;
  String? password;
  var carriedPassword = false;
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    final next = i + 1 < args.length ? args[i + 1] : null;
    if (kinds.containsKey(a)) {
      kind = kinds[a];
      target = next;
      i++;
    } else if (a == '--password') {
      carriedPassword = true;
      password = next;
      i++;
    } else if (a == '--switch_uuid') {
      i++;
    }
  }
  if (kind == null || target == null || target.trim().isEmpty) return null;
  final pw = (password == null || password.isEmpty) ? null : password;
  return LinkRequest(
    kind: kind,
    target: target.trim(),
    fromLink: fromLink,
    carriedPassword: carriedPassword && pw != null,
    password: fromLink ? null : pw,
  );
}

/// A mobile link (rdmc://connection/new/<address>, rdmc://connect/<address>,
/// rdmc://<address>) as the engine's arguments, the same forms the desktop parser takes;
/// null for anything else. Upstream's mobile parser connects as it parses, so the home
/// doesn't use it.
List<String>? mobileLinkArgs(Uri uri) {
  final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  String? command;
  String? target;
  const commands = {
    'connect', 'play', 'file-transfer', 'view-camera', 'port-forward', 'rdp',
    'terminal', 'terminal-admin', //
  };
  if (uri.host == 'connection' && segs.length >= 2 && segs.first == 'new') {
    command = 'connect';
    target = segs[1];
  } else if (commands.contains(uri.host) && segs.isNotEmpty) {
    command = uri.host;
    target = segs.first;
  } else if (uri.authority.length > 2 && segs.isEmpty) {
    // as the engine reads it: the whole authority (a port, brackets, anything before an @)
    command = 'connect';
    target = uri.authority;
  }
  if (command == null || target == null) return null;
  final q = uri.queryParameters.map((k, v) => MapEntry(k.toLowerCase(), v));
  return [
    '--$command',
    target,
    if (q['password'] != null) ...['--password', q['password']!],
  ];
}

final _ipv4 = RegExp(
    r'^(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)(:\d+)?$');
final _ipv6 = RegExp(
    r'^((([a-fA-F0-9]{1,4}:{1,2})+[a-fA-F0-9]{1,4})|(\[([a-fA-F0-9]{1,4}:{1,2})+[a-fA-F0-9]{1,4}\]:\d+))$');
final _domainPort = RegExp(
    r'^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z-]{0,61}[a-z]:\d{1,5}$',
    caseSensitive: false);

/// An address the engine connects to directly, with no id and no rendezvous or relay
/// server: the same patterns as hbb_common's `is_ip_str` / `is_domain_port_str`, plus a
/// port of 1-65535 and a length cap. Everything such an address can contain is plain
/// ASCII, so what the dialog shows is what the engine connects to.
final _numericLabel = RegExp(r'^(0x[0-9a-f]*|[0-9]+)$', caseSensitive: false);
final _plainOctet = RegExp(r'^(0|[1-9][0-9]{0,2})$');

bool isDirectAddress(String s) {
  if (s.isEmpty || s.length > 260) return false;
  if (!(_ipv4.hasMatch(s) || _ipv6.hasMatch(s) || _domainPort.hasMatch(s))) {
    return false;
  }
  // An address made of numbers must be a plain dotted quad: resolvers can read a leading
  // zero as octal (010.0.0.5 as 8.0.0.5), and short or hex forms (10.1, 0x0a000001) as
  // other addresses than they look like.
  if (':'.allMatches(s).length <= 1) {
    final labels = s.split(':').first.split('.');
    if (labels.every(_numericLabel.hasMatch) &&
        (labels.length != 4 ||
            !labels.every((l) => _plainOctet.hasMatch(l) && int.parse(l) <= 255))) {
      return false;
    }
  }
  final port = RegExp(r'\]:(\d+)$|^[^:]*:(\d+)$').firstMatch(s);
  if (port != null) {
    final p = int.tryParse(port.group(1) ?? port.group(2) ?? '');
    if (p == null || p < 1 || p > 65535) return false;
  }
  return true;
}

/// Ask, or refuse with this text.
class LinkVerdict {
  final String? refusal;
  const LinkVerdict.ask() : refusal = null;
  const LinkVerdict.refuse(String this.refusal);
  bool get ask => refusal == null;
}

LinkVerdict decideLink(LinkRequest r, {required bool linksOn}) {
  if (r.fromLink && !linksOn) {
    return const LinkVerdict.refuse(
        'Links are turned off in Remote Display MC\'s Settings ("Open rdmc:// links"), '
        'so this one was not opened.');
  }
  if (r.kind != LinkKind.screen) {
    return LinkVerdict.refuse('${r.source} asked to open ${r.kind.words} on '
        '${_shown(r.target)}. Remote Display MC opens only screen sessions this way, '
        'so nothing was opened.');
  }
  if (!isDirectAddress(r.target)) {
    return LinkVerdict.refuse('${r.source} asked to connect to '
        '"${_shown(r.target)}", which is not an address. Remote Display MC connects '
        'only to an IP address, or to a name with a port (mac.example.com:21118), so '
        'nothing was opened.');
  }
  return const LinkVerdict.ask();
}

/// A target that failed the checks, cut and stripped of control and direction characters
/// before it is shown.
String _shown(String s) {
  final clean = s.replaceAll(
      RegExp(r'[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069]'),
      '');
  return clean.length > 80 ? '${clean.substring(0, 80)}…' : clean;
}

/// What the home knows about a target, for the confirmation.
class LinkTargetInfo {
  /// The name on the computer's card, given only when [keyPinned]: a computer the app has
  /// not checked can call itself anything.
  final String? name;

  /// A password is saved for this address.
  final bool savedPassword;

  /// A host key is pinned for this address (decision 0041): the engine stops at any other.
  final bool keyPinned;

  /// Sessions start with the clipboard shared (the controller's setting).
  final bool shareClipboard;

  const LinkTargetInfo({
    this.name,
    this.savedPassword = false,
    this.keyPinned = false,
    this.shareClipboard = true,
  });
}

typedef LinkHandler = Future<void> Function(LinkRequest request);

/// Holds the requests until the home is up, and shows one at a time: a request that
/// arrives while one is being asked about is dropped, so a page cannot stack dialogs.
class LinkGate {
  static LinkHandler? _handler;
  static LinkRequest? _waiting;
  static bool _busy = false;

  /// The engine's hook: every request [handleUriLink] parsed comes here.
  static void onEngineRequest(List<String> args, {required bool fromLink}) =>
      submit(parseLinkArgs(args, fromLink: fromLink));

  static void submit(LinkRequest? r) {
    if (r == null) return;
    final h = _handler;
    if (h == null) {
      // Before the home is up (a cold start by link): keep the first one.
      _waiting ??= r;
      return;
    }
    _run(h, r);
  }

  /// The home takes over; a request that came before it is handled now.
  static void attach(LinkHandler handler) {
    _handler = handler;
    final w = _waiting;
    _waiting = null;
    if (w != null) _run(handler, w);
  }

  static void detach(LinkHandler handler) {
    if (_handler == handler) _handler = null;
  }

  static Future<void> _run(LinkHandler h, LinkRequest r) async {
    if (_busy) {
      debugPrint('[links] dropped while another is open: $r');
      return;
    }
    _busy = true;
    try {
      await h(r);
    } catch (e) {
      debugPrint('[links] $e');
    } finally {
      _busy = false;
    }
  }

  @visibleForTesting
  static void reset() {
    _handler = null;
    _waiting = null;
    _busy = false;
  }
}

/// The confirmation. True only for Connect; Cancel is focused, and Escape, a click
/// outside and closing the dialog all cancel.
Future<bool> confirmLink(
    BuildContext context, LinkRequest r, LinkTargetInfo info) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => LinkConfirmDialog(request: r, info: info),
  );
  return ok == true;
}

Future<void> showLinkRefusal(BuildContext context, String text) =>
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Not opened'),
        content: Text(text),
        actions: [
          TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK')),
        ],
      ),
    );

class LinkConfirmDialog extends StatelessWidget {
  final LinkRequest request;
  final LinkTargetInfo info;

  const LinkConfirmDialog(
      {super.key, required this.request, required this.info});

  /// The lines under the address, in order (also what the tests read).
  /// What happens after Connect, as the engine does it (decision 0041): a pinned key is
  /// checked; with none pinned here, a key pinned under another address means that Mac
  /// (and its saved password may be used), any other key is shown first.
  static List<String> lines(LinkRequest r, LinkTargetInfo info) => [
        if (info.keyPinned)
          '${info.name == null ? 'This address' : '"${info.name}"'}: its key is remembered '
              'from an earlier session, and the connection stops if the computer there '
              'shows another one.'
        else
          'No key is remembered for this address. If the computer there shows the key of '
              'a Mac you connected to at another address, it is that Mac and connects as '
              'it; any other key is shown to you before it logs in: compare it with the one '
              'Remote Display MC Server shows on your Mac, and disconnect if they differ.',
        if (!r.fromLink && r.password != null)
          'It logs in with the password given on the command line, which is not saved.'
        else if (info.savedPassword)
          'It logs in with the password saved for this address.'
        else
          'It logs in with a password saved for another address of the same Mac (the same '
              'key), if there is one; otherwise you are asked for the password.',
        if (r.fromLink && r.carriedPassword)
          'The link also contained a password. It is not used: a link never logs in by itself.',
        if (info.shareClipboard)
          'In the session, what you type and copy goes to that computer, and it can put text '
              'and pictures on your clipboard. Cancel if you did not just ask for this.'
        else
          'In the session, what you type goes to that computer (clipboard sharing is off). '
              'Cancel if you did not just ask for this.',
      ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.color;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.pop(context, false),
      },
      child: AlertDialog(
        scrollable: true,
        title: const Text('Open a session?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${request.source} asks Remote Display MC to open a screen '
                  'session with:'),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(request.target,
                    style: const TextStyle(
                        fontFamily: 'Menlo',
                        fontFamilyFallback: ['Courier New', 'monospace'],
                        fontSize: 15,
                        fontWeight: FontWeight.w600)),
              ),
              const SizedBox(height: 12),
              for (final l in lines(request, info))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(l,
                      style: l.startsWith('The link also contained')
                          ? const TextStyle(color: Color(0xFFE5484D))
                          : TextStyle(color: muted)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Connect')),
        ],
      ),
    );
  }
}
