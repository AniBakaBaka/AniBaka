import 'dart:async';
import 'dart:io';

import 'package:baka/core/network_service.dart';
import 'package:flutter/widgets.dart';

/// Triggers iOS's Local Network permission prompt using a short-lived outbound
/// LAN probe via `dart:io` so no custom native Swift code is required.
Future<void> triggerLocalNetworkPrompt() async {
  if (!Platform.isIOS) return;
  try {
    final lanIp = await NetworkService.findLanIpv4(privateOnly: true);
    if (lanIp == null) return;
    final raw = lanIp.rawAddress;
    // Probe a peer address on the same /24 subnet (.1 gateway, or .254 if this
    // device is .1) so the packet leaves the Wi-Fi interface instead of loopback.
    final probeHost = '${raw[0]}.${raw[1]}.${raw[2]}.${raw[3] == 1 ? 254 : 1}';
    try {
      final socket = await Socket.connect(
        probeHost,
        80,
        timeout: const Duration(milliseconds: 250),
      );
      socket.destroy();
    } catch (_) {
      // Connection refusal or timeout is expected; only the outbound route
      // attempt is needed to surface the system permission dialog.
    }
  } catch (_) {}
}

/// Runs [action] and, on iOS, if the first local-network request fails right as
/// the system Local Network permission alert appears (sending the app to
/// [AppLifecycleState.inactive]), waits for the app to resume and retries once.
Future<T> runWithLocalNetworkRetry<T>(
  Future<T> Function() action, {
  bool Function(Object error)? shouldRetry,
}) async {
  if (!Platform.isIOS) return action();
  final observer = _LifecyclePromptObserver();
  final binding = WidgetsBinding.instance;
  binding.addObserver(observer);
  try {
    return await action();
  } catch (error) {
    if (shouldRetry != null && !shouldRetry(error)) rethrow;
    final resumed = await observer.waitForPromptDismissal();
    if (!resumed) rethrow;
    return await action();
  } finally {
    binding.removeObserver(observer);
  }
}

class _LifecyclePromptObserver with WidgetsBindingObserver {
  bool _sawInactive =
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.inactive;
  Completer<bool>? _resumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) {
      _sawInactive = true;
    } else if (state == AppLifecycleState.resumed && _sawInactive) {
      if (_resumed != null && !_resumed!.isCompleted) {
        _resumed!.complete(true);
      }
    }
  }

  /// Waits briefly to see if a permission alert put the app into `inactive`;
  /// if so, waits until the user dismisses the alert and the app resumes.
  Future<bool> waitForPromptDismissal() async {
    if (!_sawInactive) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (!_sawInactive) return false;
    }
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return true;
    }
    final completer = _resumed ??= Completer<bool>();
    return completer.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () => false,
    );
  }
}
