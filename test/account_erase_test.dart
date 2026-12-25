import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_games/core/account.dart';
import 'package:mobile_games/core/account_erase.dart';
import 'package:mobile_games/core/chat.dart';
import 'package:mobile_games/core/friend_codes.dart';
import 'package:mobile_games/core/nostr/keys.dart';
import 'package:mobile_games/core/profile_backup.dart';
import 'package:mobile_games/core/services.dart';
import 'package:mobile_games/ui/friends_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_nostr.dart';

const _short = Duration(milliseconds: 20);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// An account with friend code, backup and a sent message.
  Future<Account> populate(
    FakeRelayBus bus, {
    String prefix = 'account',
  }) async {
    final a = await Account.load(prefix: prefix, recover: () async => null);
    await FriendCodes(bus.client(), a.keys).publish('Robin');
    await ProfileBackup(bus.client(), a).publish();
    final chat = ChatService(bus.client(), a.keys);
    await chat.sendSignal(
      KeyPair.generate().publicKey,
      'friend-request',
      myName: 'Robin',
    );
    return a;
  }

  test('everything of the account disappears, others keep theirs', () async {
    final bus = FakeRelayBus();
    final me = await populate(bus);
    final other = await populate(bus, prefix: 'other');

    final left = await AccountErase.eraseRemote(
      bus.client(),
      me.keys,
      timeout: _short,
    );
    expect(left, 0);
    bool has(Account a, int kind) =>
        bus.stored.any((e) => e.pubkey == a.keys.publicKey && e.kind == kind);
    expect(has(me, 4), isFalse);
    expect(has(me, 30078), isFalse);
    expect(has(other, 4), isTrue);
    expect(has(other, 30078), isTrue);
    // The relays are also asked to forget the key itself.
    expect(bus.published.last.kind, 62);
  });

  test(
    'a relay that ignores deletions is reported, entries are emptied',
    () async {
      final bus = FakeRelayBus()..obeysDeletions = false;
      final me = await populate(bus);
      final left = await AccountErase.eraseRemote(
        bus.client(),
        me.keys,
        timeout: _short,
      );
      expect(left, greaterThan(0));
      for (final d in ['mobilegames-code', 'mobilegames-profile']) {
        final latest = bus.stored
            .where((e) => e.pubkey == me.keys.publicKey && e.tag('d') == d)
            .reduce((a, b) => a.createdAt > b.createdAt ? a : b);
        expect(latest.content, isEmpty, reason: d);
      }
    },
  );

  test(
    'the next start has a new key, even if the device has the old',
    () async {
      final old = await Account.load(recover: () async => null);
      await old.addFriend(KeyPair.generate().publicKey, name: 'Alt');
      await AccountErase.eraseLocal();
      // A service that is still running writes once more.
      await old.addFriend(KeyPair.generate().publicKey, name: 'Nachzügler');

      await AccountErase.finish();
      final now = await Account.load(recover: () async => old.keys.privateKey);
      expect(now.keys.privateKey, isNot(old.keys.privateKey));
      expect(now.friends, isEmpty);

      // Later starts keep the new account.
      await AccountErase.finish();
      final again = await Account.load(recover: () async => null);
      expect(again.keys.privateKey, now.keys.privateKey);
    },
  );

  testWidgets('deleting needs a confirmation', (tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final bus = FakeRelayBus();
    late Account account;
    await tester.runAsync(() async => account = await populate(bus));
    Services.instance = Services(account: account, client: bus.client());
    await Services.I.chat.start();
    await tester.pumpWidget(const MaterialApp(home: FriendsScreen()));
    final prefs = await SharedPreferences.getInstance();

    await tester.tap(find.byKey(const ValueKey('deleteTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();
    expect(prefs.getString('account.privateKey'), account.keys.privateKey);

    await tester.tap(find.byKey(const ValueKey('deleteTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('deleteConfirm')));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(seconds: 1));
      // Cancelling a subscription only completes in real time.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    expect(find.text('Konto gelöscht'), findsOneWidget);
    expect(prefs.getString('account.privateKey'), isNull);
    expect(
      bus.stored.where(
        (e) => e.pubkey == account.keys.publicKey && e.kind == 4,
      ),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
    Services.I.presence.dispose();
    Services.I.chat.dispose();
    await tester.pump(const Duration(minutes: 1));
  });
}
