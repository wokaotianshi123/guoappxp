import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/lan_text_input_server.dart';
import 'package:flutter_test/flutter_test.dart';

Future<({int status, String body})> _send(
  HttpClient client,
  String method,
  Uri uri, {
  String? contentType,
  List<int>? bytes,
}) async {
  final request = await client.openUrl(method, uri);
  if (contentType != null) {
    request.headers.set(HttpHeaders.contentTypeHeader, contentType);
  }
  if (bytes != null) request.add(bytes);
  final response = await request.close();
  return (status: response.statusCode, body: await utf8.decodeStream(response));
}

void main() {
  test('局域网文本输入页能把手机填写的链接回传给电视', () async {
    final server = await LanTextInputServer.start(
      title: '输入订阅链接',
      prompt: '在手机上填写订阅地址',
      initial: 'https://example.com/old.json',
      resolveAddresses: () async => ['127.0.0.1'],
      bindAddress: InternetAddress.loopbackIPv4,
    );
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await server.close();
    });

    final base = Uri.parse(server.urls.single);
    final page = await _send(client, 'GET', base);
    expect(page.status, HttpStatus.ok);
    expect(page.body, contains('输入订阅链接'));
    expect(page.body, contains('https://example.com/old.json'));

    final empty = await _send(
      client,
      'POST',
      base.resolve('submit'),
      contentType: 'application/json; charset=utf-8',
      bytes: utf8.encode(jsonEncode({'text': '  '})),
    );
    expect(empty.status, HttpStatus.badRequest);

    final ok = await _send(
      client,
      'POST',
      base.resolve('submit'),
      contentType: 'application/json; charset=utf-8',
      bytes: utf8.encode(
        jsonEncode({'text': 'https://example.com/subscription.json'}),
      ),
    );
    expect(ok.status, HttpStatus.ok);
    expect(await server.received, 'https://example.com/subscription.json');
  });
}
