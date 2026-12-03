import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/js_source/hgx_cover_cipher.dart';
import 'package:flutter_test/flutter_test.dart';

/// 加密封面：prelude 把 `media.imageDecrypt` 编进 `hgxpic://` 地址，Dart 侧
/// 下载后用 AES-128-CBC 解开。这里守住三件事：
/// 1. AES 解密和标准实现一致（NIST SP 800-38A 向量）；
/// 2. 端到端 unseal 能还原成图片，明文图片不被动；
/// 3. 地址编码能被自己解析回来，非法地址不会悄悄放行。
void main() {
  Uint8List hex(String value) {
    final text = value.replaceAll(RegExp(r'\s'), '');
    return Uint8List.fromList([
      for (var i = 0; i < text.length; i += 2)
        int.parse(text.substring(i, i + 2), radix: 16),
    ]);
  }

  test('AES-128-CBC 解密与 NIST SP 800-38A F.2.2 一致', () {
    final key = hex('2b7e151628aed2a6abf7158809cf4f3c');
    final iv = hex('000102030405060708090a0b0c0d0e0f');
    final ciphertext = hex(
      '7649abac8119b246cee98e9b12e9197d'
      '5086cb9b507219ee95db113a917678b2'
      '73bed6b8e3c1743b7116e69e22229516'
      '3ff1caa1681fac09120eca307586e1a7',
    );
    final plain = HgxImageCipher.decryptCbc(ciphertext, key, iv);
    expect(
      plain,
      equals(
        hex(
          '6bc1bee22e409f96e93d7e117393172a'
          'ae2d8a571e03ac9c9eb76fac45af8e51'
          '30c81c46a35ce411e5fbc1191a0a52ef'
          'f69f2445df4f9b17ad2b417be66c3710',
        ),
      ),
    );
  });

  test('真实密钥 / IV 下的加密封面能还原成图片', () {
    // 明文是一段 PNG 头 + 内容（20 字节），PKCS#7 补到 32 字节后用
    // 黄果源包声明的 key/iv 加密，等价于线上封面。
    final key = ascii.encode('f5d965df75336270');
    final iv = ascii.encode('97b60394abc2fbe1');
    final sealed = hex('47b005c93b3934e19503d5bb5494ebbb95f8716cc5c7eb4c4498fc7db2535143');
    final plain = HgxImageCipher.unseal(
      sealed,
      Uint8List.fromList(key),
      Uint8List.fromList(iv),
    );
    expect(plain, equals(hex('89504e470d0a1a0a746573742d636f7665722d31')));
  });

  test('已经是明文的封面原样返回', () {
    final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, ...List.filled(20, 7)]);
    final out = HgxImageCipher.unseal(
      jpeg,
      Uint8List(16),
      Uint8List(16),
    );
    expect(identical(out, jpeg), isTrue);
  });

  test('解密后不是图片时报可读错误', () {
    final garbage = Uint8List.fromList(List.filled(32, 0x41));
    expect(
      () => HgxImageCipher.unseal(garbage, Uint8List(16), Uint8List(16)),
      throwsA(
        isA<AppFailure>().having(
          (error) => error.message,
          'message',
          contains('封面解密失败'),
        ),
      ),
    );
  });

  test('hgxpic:// 地址能被解析回原文与密钥', () {
    final uri = HgxSealedImage.build(
      url: 'https://huangguoai.com/api/media/a.jpg?x=1',
      key: ascii.encode('f5d965df75336270'),
      iv: ascii.encode('97b60394abc2fbe1'),
      referer: 'https://huangguoai.com/',
    );
    final parsed = HgxSealedImage.tryParse(uri);
    expect(parsed, isNotNull);
    expect(parsed!.url, 'https://huangguoai.com/api/media/a.jpg?x=1');
    expect(utf8.decode(parsed.key), 'f5d965df75336270');
    expect(utf8.decode(parsed.iv), '97b60394abc2fbe1');
    expect(parsed.referer, 'https://huangguoai.com/');
  });

  test('识别不了或参数不全的地址返回 null（交回原有链路）', () {
    expect(HgxSealedImage.tryParse('https://huangguoai.com/a.jpg'), isNull);
    expect(HgxSealedImage.tryParse('hgxpic://aes128cbc.abc.def'), isNull);
    expect(
      HgxSealedImage.tryParse(
        'hgxpic://aes128cbc.${base64Url.encode(List.filled(8, 1))}'
        '.${base64Url.encode(List.filled(16, 2))}'
        '.${base64Url.encode(utf8.encode('https://a.com/a.jpg'))}',
      ),
      isNull,
    );
    expect(
      HgxSealedImage.tryParse(
        'hgxpic://aes128cbc.${base64Url.encode(List.filled(16, 1))}'
        '.${base64Url.encode(List.filled(16, 2))}'
        '.${base64Url.encode(utf8.encode('ftp://a.com/a.jpg'))}',
      ),
      isNull,
    );
  });

  test('Prelude 只在源声明了 media.imageDecrypt 时才包装封面', () {
    final prelude = File('assets/sources/hgx_prelude.js').readAsStringSync();
    expect(prelude, contains('__hgxUseCoverCipher(manifest)'));
    expect(prelude, contains("algorithm !== 'aes-128-cbc'"));
    expect(prelude, contains("'hgxpic://aes128cbc.'"));
  });

  test('引擎真实产出的地址能原样解析（黄果源包）', () {
    // 下面这串是在 flutter_js 里跑完 hg.json 后 category() 返回的原文。
    const produced =
        'hgxpic://aes128cbc.ZjVkOTY1ZGY3NTMzNjI3MA.OTdiNjAzOTRhYmMyZmJlMQ'
        '.aHR0cHM6Ly9jZG4uZXhhbXBsZS5jb20vY292ZXIuanBn'
        '.aHR0cHM6Ly9odWFuZ2d1b2FpLmNvbS8';
    final parsed = HgxSealedImage.tryParse(produced)!;
    expect(parsed.url, 'https://cdn.example.com/cover.jpg');
    expect(utf8.decode(parsed.key), 'f5d965df75336270');
    expect(utf8.decode(parsed.iv), '97b60394abc2fbe1');
    expect(parsed.referer, 'https://huangguoai.com/');
  });

  test('加密封面：下载 → 解密 → 落盘，第二次直接命中缓存', () async {
    final key = ascii.encode('f5d965df75336270');
    final iv = ascii.encode('97b60394abc2fbe1');
    final sealed = hex('47b005c93b3934e19503d5bb5494ebbb95f8716cc5c7eb4c4498fc7db2535143');
    final expectPlain = hex('89504e470d0a1a0a746573742d636f7665722d31');

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var hits = 0;
    var referer = '';
    server.listen((request) async {
      hits++;
      referer = request.headers.value(HttpHeaders.refererHeader) ?? '';
      request.response.headers.contentType = ContentType.binary;
      request.response.add(sealed);
      await request.response.close();
    });
    final directory = await Directory.systemTemp.createTemp('hgx-cover-test');
    HgxCoverCache.debugDirectory = directory;
    addTearDown(() async {
      HgxCoverCache.debugDirectory = null;
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    final image = HgxSealedImage.tryParse(
      HgxSealedImage.build(
        url: 'http://127.0.0.1:${server.port}/a.jpg',
        key: key,
        iv: iv,
        referer: 'https://huangguoai.com/',
      ),
    )!;
    final first = await HgxCoverCache.load(image);
    expect(await File(first).readAsBytes(), equals(expectPlain));
    expect(hits, 1);
    expect(referer, 'https://huangguoai.com/', reason: '防盗链要带源站 Referer');

    final second = await HgxCoverCache.load(image);
    expect(second, first);
    expect(hits, 1, reason: '缓存命中后不应该再下载');
  });
}
