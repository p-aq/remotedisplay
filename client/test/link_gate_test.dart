import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show handleUriLink, uriLinkHook;
import 'package:flutter_test/flutter_test.dart';
import 'package:remotedisplay_client/controller_settings.dart';
import 'package:remotedisplay_client/link_gate.dart';

void main() {
  group('parseLinkArgs', () {
    test('a screen session, with the password dropped for a link', () {
      final r = parseLinkArgs(['--connect', '192.168.1.5', '--password', 'hunter2'],
          fromLink: true)!;
      expect(r.kind, LinkKind.screen);
      expect(r.target, '192.168.1.5');
      expect(r.fromLink, isTrue);
      expect(r.carriedPassword, isTrue);
      expect(r.password, isNull);
    });

    test('a launch argument keeps its password for the session', () {
      final r = parseLinkArgs(['--connect', '10.0.0.2:21118', '--password', 'pw'],
          fromLink: false)!;
      expect(r.password, 'pw');
      expect(r.source, 'A program on this computer');
    });

    test('every kind is read, the last one wins, extras are dropped', () {
      LinkKind? k(List<String> a) => parseLinkArgs(a, fromLink: true)?.kind;
      expect(k(['--play', '1.2.3.4']), LinkKind.screen);
      expect(k(['--file-transfer', '1.2.3.4']), LinkKind.fileTransfer);
      expect(k(['--view-camera', '1.2.3.4']), LinkKind.camera);
      expect(k(['--port-forward', '1.2.3.4']), LinkKind.tunnel);
      expect(k(['--rdp', '1.2.3.4']), LinkKind.rdp);
      expect(k(['--terminal', '1.2.3.4']), LinkKind.terminal);
      expect(k(['--terminal-admin', '1.2.3.4']), LinkKind.terminal);
      expect(k(['--connect', '1.2.3.4', '--terminal', '1.2.3.4']),
          LinkKind.terminal);
      final r = parseLinkArgs([
        '--connect', '1.2.3.4', '--relay', '--switch_uuid', 'u', //
        '--request-approval',
      ], fromLink: true)!;
      expect(r.target, '1.2.3.4');
      expect(r.carriedPassword, isFalse);
    });

    test('no kind, no target or an empty password: nothing or no password', () {
      expect(parseLinkArgs(['-NSDocumentRevisionsDebugMode', 'YES'], fromLink: false),
          isNull);
      expect(parseLinkArgs(['--connect'], fromLink: true), isNull);
      expect(parseLinkArgs(['--connect', '  '], fromLink: true), isNull);
      final r = parseLinkArgs(['--connect', '1.2.3.4', '--password', ''],
          fromLink: false)!;
      expect(r.password, isNull);
      expect(r.carriedPassword, isFalse);
      expect(parseLinkArgs(['--connect', '1.2.3.4', '--password'], fromLink: false)!
          .password, isNull);
    });
  });

  group('mobileLinkArgs', () {
    List<String>? m(String s) => mobileLinkArgs(Uri.parse(s));

    test('the engine\'s forms', () {
      expect(m('rdmc://connection/new/192.168.1.5?password=x'),
          ['--connect', '192.168.1.5', '--password', 'x']);
      expect(m('rdmc://connect/192.168.1.5'), ['--connect', '192.168.1.5']);
      expect(m('rdmc://terminal/192.168.1.5'), ['--terminal', '192.168.1.5']);
      expect(m('rdmc://192.168.1.5:21118'), ['--connect', '192.168.1.5:21118']);
      expect(m('rdmc://[fe80::1]:21118'), ['--connect', '[fe80::1]:21118']);
      // everything before an @ stays, so the address check refuses it
      expect(m('rdmc://me@evil.example.com:21118'),
          ['--connect', 'me@evil.example.com:21118']);
    });

    test('anything else is nothing', () {
      expect(m('rdmc://'), isNull);
      expect(m('rdmc://config/abc/def'), isNull);
      expect(m('rdmc://connection/old/1.2.3.4'), isNull);
    });
  });

  group('isDirectAddress', () {
    test('addresses the engine connects to directly', () {
      for (final a in [
        '192.168.1.5',
        '192.168.1.5:21118',
        '100.101.102.103',
        '10.0.0.0:21118',
        'fe80::1',
        '2001:db8::5',
        '[2001:db8::5]:21118',
        'mac.example.com:21118',
        'MAC.Example.COM:1',
      ]) {
        expect(isDirectAddress(a), isTrue, reason: a);
      }
    });

    test('ids, other servers, keys, odd ports and junk', () {
      for (final a in [
        '',
        '123456789',
        '123456789@evil.example.com',
        '192.168.1.5@evil.example.com',
        '192.168.1.5?key=abc',
        '192.168.1.5/r',
        'mac.example.com',
        'localhost:21118',
        'mac:21118',
        '192.168.1.5:0',
        '192.168.1.5:70000',
        '[2001:db8::5]:0',
        '256.1.1.1',
        '010.0.0.5',
        '192.168.001.5:21118',
        '10.1:21118',
        '0x7f000001:21118',
        '0x7f.0.0.1:21118',
        '1.2.3.4 --password x',
        'mac\u202eexample.com:21118',
        'm\u0430c.example.com:21118', // Cyrillic a
        'a' * 300,
      ]) {
        expect(isDirectAddress(a), isFalse, reason: a);
      }
    });
  });

  group('decideLink', () {
    LinkRequest req(LinkKind kind, String target, {bool fromLink = true}) =>
        LinkRequest(kind: kind, target: target, fromLink: fromLink);

    test('a screen session to an address is asked about', () {
      expect(decideLink(req(LinkKind.screen, '192.168.1.5'), linksOn: true).ask,
          isTrue);
      // the links switch is about links, not about launch arguments
      expect(
          decideLink(req(LinkKind.screen, '192.168.1.5', fromLink: false),
                  linksOn: false)
              .ask,
          isTrue);
    });

    test('links off, other kinds and non-addresses are refused', () {
      final off = decideLink(req(LinkKind.screen, '192.168.1.5'), linksOn: false);
      expect(off.ask, isFalse);
      expect(off.refusal, contains('Open rdmc:// links'));
      final t = decideLink(req(LinkKind.terminal, '192.168.1.5'), linksOn: true);
      expect(t.refusal, contains('a terminal on 192.168.1.5'));
      final f = decideLink(req(LinkKind.fileTransfer, '192.168.1.5', fromLink: false),
          linksOn: true);
      expect(f.refusal, startsWith('A program on this computer asked to open a file transfer'));
      final id = decideLink(req(LinkKind.screen, '123456789@evil.example.com'),
          linksOn: true);
      expect(id.refusal, contains('"123456789@evil.example.com", which is not an address'));
    });

    test('what a refusal shows of a bad target is cleaned and cut', () {
      final r = decideLink(
          req(LinkKind.screen, 'evil\u202e\u0007${'x' * 200}'), linksOn: true);
      expect(r.refusal, isNot(contains('\u202e')));
      expect(r.refusal, isNot(contains('\u0007')));
      expect(r.refusal, contains('…'));
    });
  });

  group('LinkGate', () {
    setUp(LinkGate.reset);
    tearDown(LinkGate.reset);

    test('a request before the home is up waits, the first one only', () async {
      LinkGate.onEngineRequest(['--connect', '1.1.1.1'], fromLink: true);
      LinkGate.onEngineRequest(['--connect', '2.2.2.2'], fromLink: true);
      LinkGate.onEngineRequest(['-psn_0_1'], fromLink: false); // nothing at all
      final seen = <String>[];
      LinkGate.attach((r) async => seen.add(r.target));
      await Future<void>.delayed(Duration.zero);
      expect(seen, ['1.1.1.1']);
    });

    test('one at a time: what comes while one is asked about is dropped', () async {
      final seen = <String>[];
      final hold = Completer<void>();
      Future<void> handler(LinkRequest r) async {
        seen.add(r.target);
        if (seen.length == 1) await hold.future;
      }

      LinkGate.attach(handler);
      LinkGate.submit(parseLinkArgs(['--connect', '1.1.1.1'], fromLink: true));
      LinkGate.submit(parseLinkArgs(['--connect', '2.2.2.2'], fromLink: true));
      hold.complete();
      await Future<void>.delayed(Duration.zero);
      LinkGate.submit(parseLinkArgs(['--connect', '3.3.3.3'], fromLink: true));
      await Future<void>.delayed(Duration.zero);
      expect(seen, ['1.1.1.1', '3.3.3.3']);
      LinkGate.detach(handler);
      LinkGate.submit(parseLinkArgs(['--connect', '4.4.4.4'], fromLink: true));
      expect(seen, ['1.1.1.1', '3.3.3.3']);
    });
  });

  group('the engine hook', () {
    tearDown(() => uriLinkHook = null);

    test('handleUriLink hands a link to the hook and opens nothing', () async {
      final got = <(List<String>, bool)>[];
      uriLinkHook = (args, {required fromLink}) => got.add((args, fromLink));
      expect(
          handleUriLink(
              uri: Uri.parse('rdmc://terminal/192.168.1.5?password=x&relay=1')),
          isTrue);
      expect(handleUriLink(uriString: 'rdmc://connection/new/10.0.0.2'), isTrue);
      expect(got.map((e) => e.$1).toList(), [
        ['--terminal', '192.168.1.5', '--password', 'x', '--relay'],
        ['--connect', '10.0.0.2'],
      ]);
      expect(got.every((e) => e.$2), isTrue);
      // a window would have been opened on the next turn of the event loop
      await Future<void>.delayed(Duration.zero);
    });
  });

  group('LinkConfirmDialog', () {
    const link = LinkRequest(
        kind: LinkKind.screen,
        target: '192.168.1.5',
        fromLink: true,
        carriedPassword: true);

    test('what it says', () {
      final unknown = LinkConfirmDialog.lines(link, const LinkTargetInfo());
      expect(unknown[0], startsWith('No key is remembered for this address'));
      expect(unknown[1], startsWith('It logs in with a password saved for another address'));
      expect(unknown[2], contains('It is not used'));
      expect(unknown.last, contains('what you type and copy goes to that computer'));
      final known = LinkConfirmDialog.lines(
          const LinkRequest(kind: LinkKind.screen, target: '192.168.1.5', fromLink: true),
          const LinkTargetInfo(name: 'Studio', savedPassword: true, keyPinned: true));
      expect(known[0], startsWith('"Studio": its key is remembered'));
      expect(known[1], 'It logs in with the password saved for this address.');
      expect(known.where((l) => l.contains('contained a password')), isEmpty);
      final cli = LinkConfirmDialog.lines(
          const LinkRequest(
              kind: LinkKind.screen,
              target: '192.168.1.5',
              fromLink: false,
              carriedPassword: true,
              password: 'pw'),
          const LinkTargetInfo(savedPassword: true));
      expect(cli[1], contains('given on the command line, which is not saved'));
      final noClipboard =
          LinkConfirmDialog.lines(link, const LinkTargetInfo(shareClipboard: false));
      expect(noClipboard.last, contains('clipboard sharing is off'));
    });

    Future<bool?> open(WidgetTester tester) async {
      bool? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                result = await confirmLink(context, link, const LinkTargetInfo()),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('192.168.1.5'), findsOneWidget);
      return result;
    }

    testWidgets('Enter answers Cancel, the default', (tester) async {
      bool? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                result = await confirmLink(context, link, const LinkTargetInfo()),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Open a session?'), findsNothing);
      expect(result, isFalse);
    });

    testWidgets('Escape cancels, Connect connects', (tester) async {
      bool? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                result = await confirmLink(context, link, const LinkTargetInfo()),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(result, isFalse);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('shows the address', (tester) async {
      await open(tester);
    });
  });

  test('settings are on unless set to N', () {
    expect(ControllerSettings.isOn(''), isTrue);
    expect(ControllerSettings.isOn('Y'), isTrue);
    expect(ControllerSettings.isOn('N'), isFalse);
    expect(ControllerSettings.isOn(' N'), isFalse);
  });
}
