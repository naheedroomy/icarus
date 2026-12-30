import 'package:flutter_test/flutter_test.dart';
import 'package:icarus/providers/auth_provider.dart';
import 'package:icarus/services/stratdeck_publish_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

User _fakeUser({String? email, Map<String, dynamic>? metadata}) => User(
      id: 'user-1',
      appMetadata: const {},
      userMetadata: metadata,
      aud: 'authenticated',
      email: email,
      createdAt: '2026-01-01T00:00:00Z',
    );

AppAuthState _authWith(User? user) => AppAuthState(
      isLoading: false,
      isAuthenticated: user != null,
      isConvexUserReady: user != null,
      convexAuthStatus:
          user != null ? ConvexAuthStatus.ready : ConvexAuthStatus.signedOut,
      user: user,
    );

void main() {
  group('isStratdeckPublisherUser', () {
    test('returns true only for user xeno', () {
      expect(
        isStratdeckPublisherUser(_authWith(_fakeUser(email: 'xeno@example.com'))),
        isTrue,
      );
      expect(
        isStratdeckPublisherUser(
          _authWith(_fakeUser(metadata: {'user_name': 'Xeno'})),
        ),
        isTrue,
      );
      expect(
        isStratdeckPublisherUser(
          _authWith(_fakeUser(metadata: {'full_name': 'xeno'})),
        ),
        isTrue,
      );
    });

    test('returns false for signed out or other users', () {
      expect(isStratdeckPublisherUser(_authWith(null)), isFalse);
      expect(
        isStratdeckPublisherUser(
          _authWith(_fakeUser(email: 'teammate@example.com')),
        ),
        isFalse,
      );
      expect(
        isStratdeckPublisherUser(
          _authWith(_fakeUser(email: 'xenohass@example.com', metadata: {'name': 'xenohass'})),
        ),
        isFalse,
      );
    });
  });

  group('classifySideSubfolderName', () {
    test('classifies Attack and Defense subfolders case-insensitively', () {
      expect(classifySideSubfolderName('Attack'), 'attack');
      expect(classifySideSubfolderName('  att '), 'attack');
      expect(classifySideSubfolderName('Defense'), 'defense');
      expect(classifySideSubfolderName('defence'), 'defense');
      expect(classifySideSubfolderName('DEF'), 'defense');
      expect(classifySideSubfolderName('Lineups'), isNull);
      expect(classifySideSubfolderName('Random'), isNull);
    });
  });

  group('resolvePublishedFolderName', () {
    test('prefixes parent map folder name when not already present', () {
      expect(
        resolvePublishedFolderName(
          folderName: 'Jett Viper Sova Omen Killjoy',
          parentFolderName: 'Haven',
        ),
        'Haven - Jett Viper Sova Omen Killjoy',
      );
      expect(
        resolvePublishedFolderName(
          folderName: 'Haven - Jett Viper Sova Omen Killjoy',
          parentFolderName: 'Haven',
        ),
        'Haven - Jett Viper Sova Omen Killjoy',
      );
      expect(
        resolvePublishedFolderName(
          folderName: 'Ascent - Jett Sova Omen Kayo Killjoy',
        ),
        'Ascent - Jett Sova Omen Kayo Killjoy',
      );
    });
  });
}
