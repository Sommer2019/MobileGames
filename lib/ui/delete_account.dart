import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/account_erase.dart';
import '../core/background.dart';
import '../core/device_identity.dart';
import '../core/nostr/keys.dart';
import '../core/nostr/relay_pool.dart';
import '../core/services.dart';

/// Asks, deletes the account and ends the app.
Future<void> deleteAccount(
  BuildContext context, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.delete_forever, size: 40),
      title: const Text('Konto löschen?'),
      content: const SingleChildScrollView(
        child: Text(
          'Gelöscht werden Schlüssel, Name, Freunde, Chats, Spielstände und '
          'Bestwerte auf diesem Gerät. Die Relays bekommen den Auftrag, '
          'deine Einträge und Nachrichten zu löschen.\n\n'
          'Erzwingen lässt sich das dort nicht, weil die Relays anderen '
          'gehören. Nachrichten bleiben auf den Geräten deiner Freunde.\n\n'
          'Das lässt sich nicht rückgängig machen.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Abbrechen'),
        ),
        FilledButton(
          key: const ValueKey('deleteConfirm'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(c).colorScheme.error,
            foregroundColor: Theme.of(c).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Endgültig löschen'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;

  final services = Services.I;
  final client = services.client;
  if (client is RelayPool && client.connectedCount == 0) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Keine Verbindung zu den Relays. Dein Konto wurde nicht gelöscht, '
          'versuch es mit Internet noch einmal.',
        ),
      ),
    );
    return;
  }

  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text('Konto wird gelöscht …'),
        content: LinearProgressIndicator(),
      ),
    ),
  );
  // Nothing may be published again while deleting.
  services.profileBackup.stop();
  await services.presence.setHidden(true);
  await BackgroundService.I.setEnabled(false);

  final keys = services.account.keys;
  var left = await AccountErase.eraseRemote(client, keys, timeout: timeout);
  // A phone that took over an account left a pointer to it (see
  // AccountTransfer), signed with the key of the device.
  final device = await DeviceIdentity.androidKey();
  if (device != null && device != keys.privateKey) {
    left += await AccountErase.eraseRemote(
      client,
      KeyPair(device),
      timeout: timeout,
    );
  }
  await AccountErase.eraseLocal();
  if (!context.mounted) return;
  Navigator.pop(context);

  final canExit = !kIsWeb && !Platform.isIOS;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (c) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Konto gelöscht'),
        content: Text(
          [
            if (left > 0)
              '$left Einträge waren danach noch auf mindestens einem Relay '
                  'lesbar.',
            if (canExit)
              'Die App wird jetzt beendet. Beim nächsten Start beginnst du '
                  'mit einem neuen Konto.'
            else if (kIsWeb)
              'Bitte lade die Seite neu. Du beginnst dann mit einem neuen '
                  'Konto.'
            else
              'Bitte schließe die App jetzt ganz (in der App-Übersicht nach '
                  'oben wischen). Beim nächsten Start beginnst du mit einem '
                  'neuen Konto.',
          ].join('\n\n'),
        ),
        actions: [
          if (canExit)
            FilledButton(
              onPressed: () =>
                  Platform.isAndroid ? SystemNavigator.pop() : exit(0),
              child: const Text('App beenden'),
            ),
        ],
      ),
    ),
  );
}
