import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import 'reader_repository.dart';

/// Keep the switch unavailable until this profile's saved choice is known.
class ReaderSyncSetting extends StatelessWidget {
  const ReaderSyncSetting({
    super.key,
    required this.store,
    required this.builder,
  });

  final ReaderRepository store;
  final Widget Function(bool enabled) builder;

  @override
  Widget build(BuildContext context) => StreamBuilder<bool>(
    key: ObjectKey(store),
    stream: store.consentChanges,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.done) {
        return const SizedBox.shrink();
      }
      if (snapshot.hasData) return builder(snapshot.requireData);
      return ListTile(
        title: Text(context.t('Sync reading position and settings')),
        subtitle: snapshot.hasError ? Text(context.t('Sync failed')) : null,
        trailing: snapshot.hasError
            ? const Icon(Icons.error_outline)
            : const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
      );
    },
  );
}
