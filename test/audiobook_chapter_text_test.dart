import 'package:duanju_app/ui/audiobook/audiobook_fanqie.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('听书网页正文可解析注释包裹的段落与 span 时间标签', () {
    final texts = fanqieChapterTexts({
      'code': 0,
      'data': {
        'chapterData': {
          'content':
              '<p>{!--PGC_VOICE--}<span start_time="1250">第一句</span><span start_time="2400">第二句</span></p>'
              '<p>{!--META--}</p>'
              '<p>{!--X--}普通&nbsp;段落</p>',
        },
      },
    });
    expect(texts, ['第一句第二句', '普通 段落']);
  });

  test('听书网页正文兼容 paragraphs 与嵌套 content 字段', () {
    expect(
      fanqieChapterTexts({
        'data': {'paragraphs': ['第一段', '第二段']},
      }),
      ['第一段', '第二段'],
    );
    expect(
      fanqieChapterTexts({
        'data': {'chapter': {'content': '<p>嵌套正文</p>'}},
      }),
      ['嵌套正文'],
    );
  });
}
