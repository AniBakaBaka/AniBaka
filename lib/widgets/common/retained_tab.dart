import 'package:flutter/widgets.dart';

/// TabBarView lazily mounts each page; retain it after the first visit.
class RetainedTab extends StatefulWidget {
  const RetainedTab({required this.child, this.keepAlive = true, super.key});

  final Widget child;
  final bool keepAlive;

  @override
  State<RetainedTab> createState() => _RetainedTabState();
}

class _RetainedTabState extends State<RetainedTab>
    with AutomaticKeepAliveClientMixin<RetainedTab> {
  @override
  bool get wantKeepAlive => widget.keepAlive;

  @override
  void didUpdateWidget(RetainedTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keepAlive != widget.keepAlive) updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
