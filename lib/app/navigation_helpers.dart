import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

void goBackOrGo(BuildContext context, String fallbackLocation) {
  unawaited(_goBackOrGo(context, fallbackLocation));
}

Future<void> _goBackOrGo(BuildContext context, String fallbackLocation) async {
  final NavigatorState navigator = Navigator.of(context);
  if (await navigator.maybePop()) {
    return;
  }
  if (!context.mounted) return;

  final GoRouter router = GoRouter.of(context);
  if (router.canPop()) {
    router.pop();
    return;
  }
  // A pasted URL has no in-app stack. Do not add a new visit that makes
  // browser Back reopen the page the user just dismissed.
  Router.neglect(context, () => router.go(fallbackLocation));
}

/// Update a tab on the visible page without rebuilding its navigator stack.
/// A pushed page may be several levels above the router's base URI.
void updatePageQuery(BuildContext context, Map<String, String?> changes) {
  final router = GoRouter.maybeOf(context);
  if (router == null || ModalRoute.isCurrentOf(context) == false) return;
  final state = router.state;
  final params = {...state.uri.queryParameters};
  for (final entry in changes.entries) {
    if (entry.value == null) {
      params.remove(entry.key);
    } else {
      params[entry.key] = entry.value!;
    }
  }
  final location = Uri(
    path: state.uri.path,
    queryParameters: params.isEmpty ? null : params,
  );
  if (location != state.uri) {
    unawaited(router.replace<void>(location.toString(), extra: state.extra));
  }
}
