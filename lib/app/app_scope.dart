import 'package:baka/app/app_runtime.dart';
import 'package:flutter/widgets.dart';

/// Exposes the composition root to the widget tree without registering
/// element dependencies, because [AppRuntime] is fixed for the app lifetime
/// and individual services expose their own [Listenable]s.
class AppScope extends InheritedWidget {
  const AppScope({required this.runtime, required super.child, super.key});

  final AppRuntime runtime;

  static AppRuntime of(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'No AppScope found in context');
    return scope!.runtime;
  }

  static AppRuntime? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()?.runtime;

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      !identical(oldWidget.runtime, runtime);
}
