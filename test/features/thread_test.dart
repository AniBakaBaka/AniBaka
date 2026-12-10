import 'dart:async';

import 'package:baka/widgets/comment/comment_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sending preserves a failed or edited draft and coalesces taps', (
    tester,
  ) async {
    final sends = <Completer<bool>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentInputWidget(
            onSendComment: (_) {
              sends.add(Completer<bool>());
              return sends.last.future;
            },
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    final send = find.byTooltip('发送');
    String draft() => tester.widget<TextField>(field).controller!.text;
    await tester.enterText(field, 'first');
    await tester.pump();
    await tester.tap(send);
    await tester.tap(send);
    expect(sends, hasLength(1));
    sends.last.complete(false);
    await tester.pump();
    expect(draft(), 'first');
    await tester.tap(send);
    await tester.enterText(field, 'next draft');
    sends.last.complete(true);
    await tester.pump();
    expect(draft(), 'next draft');
    await tester.tap(send);
    sends.last.complete(true);
    await tester.pump();
    expect(draft(), isEmpty);
  });
}
