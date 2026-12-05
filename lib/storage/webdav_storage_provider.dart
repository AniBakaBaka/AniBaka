import 'dart:convert';

import 'package:baka/core/network_service.dart';
import 'package:baka/storage/storage_config.dart';
import 'package:baka/storage/storage_provider.dart';
import 'package:dio/dio.dart';
import 'package:http_parser/http_parser.dart';
import 'package:xml/xml_events.dart';

class WebDavStorageProvider extends StorageProvider {
  WebDavStorageProvider(StorageConfig config)
    : displayName = config.name,
      httpHeaders = config.username.isEmpty && config.password.isEmpty
          ? null
          : {
              'Authorization':
                  'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}',
            } {
    final base = Uri.parse(config.path.trim());
    // A configured root may already contain URL escapes. Keep those escapes
    // while letting Uri encode spaces, '#' and '?' entered as path characters.
    final path = [base.path, config.rootPath]
        .expand((part) => part.split('/'))
        .where((part) => part.isNotEmpty)
        .join('/');
    rootPath = base
        .replace(userInfo: '', path: path.isEmpty ? '/' : '/$path/')
        .toString();
  }

  static const _ns = 'DAV:';
  static final _success = RegExp(r'^HTTP/\S+ 2\d\d\b');
  static const _properties =
      '<propfind xmlns="DAV:"><prop><displayname/>'
      '<getcontentlength/><getlastmodified/><resourcetype/></prop></propfind>';

  @override
  final String displayName;
  @override
  late final String rootPath;
  @override
  final Map<String, String>? httpHeaders;
  CancelToken? _request;

  late final _dio = NetworkService.createDio(
    BaseOptions(
      headers: httpHeaders,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      validateStatus: (status) => status == 207,
      receiveDataWhenStatusError: false,
    ),
  );

  Future<void> testConnection() async {
    await _readDirectory(rootPath, depth: '0');
  }

  @override
  Future<StorageDirectory> listDirectory(String path) =>
      _readDirectory(path, depth: '1');

  Future<StorageDirectory> _readDirectory(
    String path, {
    required String depth,
  }) async {
    final uri = Uri.parse(path);
    final directory = uri.path.endsWith('/')
        ? uri
        : uri.replace(path: '${uri.path}/');
    _request?.cancel();
    final request = _request = CancelToken();
    try {
      final response = await _dio.requestUri<ResponseBody>(
        directory,
        cancelToken: request,
        data: _properties,
        options: Options(
          method: 'PROPFIND',
          headers: {'Depth': depth},
          contentType: 'application/xml; charset=utf-8',
          responseType: ResponseType.stream,
        ),
      );
      final items = <StorageItem>[];
      var hasOtherFiles = false;
      var foundDirectory = false;
      await _readResponses(response.data!.stream, (fields) {
        final href = directory.resolve(fields['href']!);
        final self =
            href.path == directory.path || '${href.path}/' == directory.path;
        if (!self && !href.path.startsWith(directory.path)) return;
        final status = fields['status'];
        if (status != null && !_success.hasMatch(status)) {
          if (self) throw FormatException('无法读取目录：$status');
          return;
        }
        final isDirectory = fields['resourcetype'] == 'collection';
        if (self) {
          foundDirectory = isDirectory;
          return;
        }

        final label = fields['displayname'];
        final size = fields['getcontentlength'];
        final modified = fields['getlastmodified'];
        final filename = href.pathSegments.lastWhere((part) => part.isNotEmpty);
        final name = label == null || label.isEmpty ? filename : label;
        if (name.startsWith('.')) return;
        if (!isDirectory &&
            !StorageItem.isVideoName(filename) &&
            (name == filename || !StorageItem.isVideoName(name))) {
          hasOtherFiles = true;
          return;
        }
        DateTime? lastModified;
        if (modified != null && modified.isNotEmpty) {
          try {
            lastModified = parseHttpDate(modified);
          } on FormatException {
            lastModified = DateTime.tryParse(modified);
          }
        }
        // Keep the escaped href and the configured origin for listing and playback.
        items.add(
          StorageItem(
            name: name,
            path: directory
                .replace(
                  path: href.path,
                  query: href.hasQuery ? href.query : null,
                )
                .toString(),
            isDirectory: isDirectory,
            size: size == null ? null : int.tryParse(size),
            modified: lastModified,
          ),
        );
      });
      if (!foundDirectory) throw const FormatException('服务器未返回请求的目录');
      return StorageDirectory(items, hasOtherFiles: hasOtherFiles);
    } finally {
      if (_request == request) _request = null;
    }
  }

  static Future<void> _readResponses(
    Stream<List<int>> body,
    void Function(Map<String, String>) onResponse,
  ) async {
    final batches = utf8.decoder
        .bind(body)
        .toXmlEvents(
          validateNesting: true,
          validateDocument: true,
          withParent: true,
        )
        .normalizeEvents();
    const children = {
      '/': {'multistatus'},
      'multistatus': {'response'},
      'response': {'href', 'status', 'propstat'},
      'propstat': {'prop', 'status'},
      'prop': {
        'displayname',
        'getcontentlength',
        'getlastmodified',
        'resourcetype',
      },
      'resourcetype': {'collection'},
    };
    final path = <String>[];
    final response = <String, String>{};
    final group = <String, String>{};
    final text = StringBuffer();
    var textDepth = 0;
    await for (final batch in batches) {
      for (final event in batch) {
        if (event is XmlStartElementEvent) {
          final name = event.localName;
          final parent = path.lastOrNull ?? '/';
          // An unknown parent or namespace excludes its subtree.
          final tag =
              children[parent]?.contains(name) == true &&
                  event.namespaceUri == _ns
              ? name
              : '';
          path.add(tag);
          if (tag == 'resourcetype') {
            group[tag] = '';
          } else if (tag == 'collection') {
            group['resourcetype'] = tag;
          } else if (tag == 'href' ||
              tag == 'status' ||
              (parent == 'prop' && tag.isNotEmpty)) {
            textDepth = path.length;
          }
          if (!event.isSelfClosing) continue;
        } else if (event is! XmlEndElementEvent) {
          if (textDepth != 0) {
            if (event is XmlTextEvent) text.write(event.value);
            if (event is XmlCDATAEvent) text.write(event.value);
          }
          continue;
        }
        final tag = path.removeLast();
        if (textDepth == path.length + 1) {
          final target = path.last == 'response' ? response : group;
          target[tag] = text.toString().trim();
          text.clear();
          textDepth = 0;
        } else if (tag == 'propstat') {
          // A propstat's status can follow its properties.
          final status = group.remove('status');
          if (status == null || _success.hasMatch(status)) {
            response.addAll(group);
          }
          group.clear();
        } else if (tag == 'response') {
          onResponse(response);
          response.clear();
        }
      }
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    _dio.close(force: true);
  }
}
