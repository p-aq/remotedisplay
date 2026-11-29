import 'package:flutter_test/flutter_test.dart';
import 'package:remotedisplay_client/app_version.dart';
import 'package:remotedisplay_client/update_check.dart';

// Decision 0035: the fork's versions are X.Y.Z-paq.N, and X.Y.Z.N where only
// numbers fit (Flutter's form for the macOS and iOS bundles).
void main() {
  group('AppVersion.display', () {
    test("shows Apple's numbers-only form as the fork's version", () {
      expect(AppVersion.display('1.0.16.1'), '1.0.16-paq.1');
      expect(AppVersion.display('1.0.17.12'), '1.0.17-paq.12');
    });

    test('leaves other versions as they are', () {
      expect(AppVersion.display('1.0.16-paq.1'), '1.0.16-paq.1');
      expect(AppVersion.display('1.0.16'), '1.0.16');
      expect(AppVersion.display('1.1.0'), '1.1.0');
      expect(AppVersion.display(''), '');
      expect(AppVersion.display('1.0.16.1.2'), '1.0.16.1.2');
    });
  });

  group('UpdateCheck.isNewer', () {
    test("counts the fork's release as a fourth number", () {
      expect(UpdateCheck.isNewer('1.0.16-paq.2', '1.0.16-paq.1'), isTrue);
      expect(UpdateCheck.isNewer('1.0.16-paq.1', '1.0.16-paq.2'), isFalse);
      expect(UpdateCheck.isNewer('1.0.16-paq.1', '1.0.16-paq.1'), isFalse);
      expect(UpdateCheck.isNewer('1.0.16-paq.1', '1.0.16'), isTrue);
      expect(UpdateCheck.isNewer('1.0.16', '1.0.16-paq.1'), isFalse);
    });

    test("reads Apple's form the same as the tag's", () {
      expect(UpdateCheck.isNewer('1.0.16-paq.2', '1.0.16.1'), isTrue);
      expect(UpdateCheck.isNewer('1.0.16-paq.1', '1.0.16.1'), isFalse);
    });

    test('a newer original release or minor version wins', () {
      expect(UpdateCheck.isNewer('1.0.17', '1.0.16-paq.3'), isTrue);
      expect(UpdateCheck.isNewer('1.0.17-paq.1', '1.0.16-paq.9'), isTrue);
      expect(UpdateCheck.isNewer('1.1.0', '1.0.16-paq.1'), isTrue);
      expect(UpdateCheck.isNewer('1.0.16-paq.9', '1.0.17'), isFalse);
    });

    test('ignores the build number', () {
      expect(
          UpdateCheck.isNewer('1.0.16-paq.1+19', '1.0.16-paq.1+18'), isFalse);
    });
  });
}
