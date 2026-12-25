import 'package:shared_preferences/shared_preferences.dart';

import 'device_identity.dart';
import 'nostr/event.dart';
import 'nostr/keys.dart';
import 'nostr/relay_pool.dart';

/// Deleting the account (Art. 17 GDPR), without a server.
///
/// On the relays everything signed by this account is looked up. Entries
/// that can be replaced (friend code, best values, backup) are overwritten
/// with empty ones, then a signed deletion request follows (NIP-09), and at
/// the end a request to forget the whole key (NIP-62). The relays belong to
/// others: they should obey, but nobody can force them.
///
/// On the device all data is cleared twice: right away and once more at the
/// next start, because running services may still write in between.
class AccountErase {
  AccountErase._();

  static const _pendingKey = 'account.erased';
  static const _deletion = 5;
  static const _vanish = 62;

  /// Kinds the relays keep: messages and app data.
  static const _storedKinds = [4, 30078];

  /// Asks the relays to delete everything [keys] published. Returns how
  /// many entries could still be read afterwards.
  static Future<int> eraseRemote(
    NostrClient client,
    KeyPair keys, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final asked = <String>{};
    var left = await _own(client, keys, timeout);
    // Relays limit how much they return at once, so look again until
    // nothing new turns up.
    for (var round = 0; round < 10; round++) {
      final fresh = left.where((e) => !asked.contains(e.id)).toList();
      if (fresh.isEmpty) break;
      asked.addAll(fresh.map((e) => e.id));
      await _delete(client, keys, fresh);
      left = await _own(client, keys, timeout);
    }
    await client.publish(
      NostrEvent.create(
        keys: keys,
        kind: _vanish,
        content: '',
        tags: const [
          ['relay', 'ALL_RELAYS'],
        ],
      ),
    );
    return left.length;
  }

  /// Everything of [keys] on the relays that still has a content.
  static Future<List<NostrEvent>> _own(
    NostrClient client,
    KeyPair keys,
    Duration timeout,
  ) async {
    final found = <String, NostrEvent>{};
    final sub = client
        .subscribe({
          'kinds': _storedKinds,
          'authors': [keys.publicKey],
          'limit': 500,
        })
        .listen((e) {
          if (e.pubkey == keys.publicKey && e.content.isNotEmpty) {
            found[e.id] = e;
          }
        });
    await Future<void>.delayed(timeout);
    await sub.cancel();
    return found.values.toList();
  }

  static Future<void> _delete(
    NostrClient client,
    KeyPair keys,
    List<NostrEvent> events,
  ) async {
    var at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final replaceable = <String>{};
    for (final e in events) {
      // Only a newer entry replaces an older one.
      if (e.createdAt >= at) at = e.createdAt + 1;
      if (e.tag('d') case final d? when e.kind == 30078) replaceable.add(d);
    }
    final time = DateTime.fromMillisecondsSinceEpoch(at * 1000);
    for (final d in replaceable) {
      await client.publish(
        NostrEvent.create(
          keys: keys,
          kind: 30078,
          content: '',
          createdAt: time,
          tags: [
            ['d', d],
          ],
        ),
      );
    }
    final tags = [
      for (final e in events) ['e', e.id],
      for (final d in replaceable) ['a', '30078:${keys.publicKey}:$d'],
    ];
    for (var i = 0; i < tags.length; i += 100) {
      await client.publish(
        NostrEvent.create(
          keys: keys,
          kind: _deletion,
          content: '',
          createdAt: time,
          tags: tags.skip(i).take(100).toList(),
        ),
      );
    }
  }

  /// Clears this device. The rest happens at the next start, see [finish].
  static Future<void> eraseLocal() async {
    await DeviceIdentity.forget();
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await prefs.setBool(_pendingKey, true);
  }

  /// Call at the start, before anything is loaded: ends a deletion begun
  /// earlier and creates a new random key. Without it Android would derive
  /// the deleted account's key from the device id again.
  static Future<void> finish({String prefix = 'account'}) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_pendingKey) != true) return;
    await prefs.clear();
    await prefs.setString('$prefix.privateKey', KeyPair.generate().privateKey);
  }
}
