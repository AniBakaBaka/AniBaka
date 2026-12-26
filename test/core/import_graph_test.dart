import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lib 内部的 import 和 export 不形成循环依赖', () {
    final root = Directory('lib').absolute;
    final directive = RegExp(
      r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );
    final visited = <Uri>{};
    final stack = <Uri>{};

    void visit(Uri file) {
      if (visited.contains(file)) return;
      if (!stack.add(file)) {
        final cycle = stack.skipWhile((uri) => uri != file).followedBy([file]);
        fail(
          cycle
              .map((uri) => uri.path.substring(root.uri.path.length))
              .join(' → '),
        );
      }
      final source = File.fromUri(file).readAsStringSync();
      for (final match in directive.allMatches(source)) {
        final path = match[1]!;
        final next = path.startsWith('package:baka/')
            ? root.uri.resolve(path.substring('package:baka/'.length))
            : file.resolve(path);
        if (next.toString().startsWith(root.uri.toString())) visit(next);
      }
      stack.remove(file);
      visited.add(file);
    }

    for (final file in root.listSync(recursive: true).whereType<File>()) {
      if (file.path.endsWith('.dart')) visit(file.uri);
    }
  });
}
