import 'package:duanju_app/py_source/py_contract.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PY 分类字段兼容', () {
    test('vod_class 优先于 vod_category', () {
      final drama = PyContract.dramaFromVod('py:demo', {
        'vod_id': '1',
        'vod_name': '示例剧',
        'vod_class': '都市',
        'vod_category': '励志',
      }, '1867023386582896641');
      expect(drama.category, '都市');
    });

    test('只有 vod_category 时列表和详情都不退回分类 ID', () {
      final page = PyContract.pageFromResult('py:demo', {
        'page': 1,
        'pagecount': 1,
        'list': [
          {'vod_id': '1', 'vod_name': '示例剧', 'vod_category': '励志,寻亲'},
        ],
      }, '1867023386582896641');
      expect(page.items.single.category, '励志,寻亲');

      final detail = PyContract.detailFromResult(page.items.single, {
        'list': [
          {
            'vod_id': '1',
            'vod_name': '示例剧',
            'vod_category': '古装',
            'vod_play_from': '麦萌线路',
            'vod_play_url': '第1集\$1__e1',
          },
        ],
      });
      expect(detail.drama.category, '古装');
    });

    test('两种分类字段都为空时退回传入分类', () {
      final drama = PyContract.dramaFromVod('py:demo', {
        'vod_id': '1',
        'vod_name': '示例剧',
      }, '短剧');
      expect(drama.category, '短剧');
    });
  });
}
