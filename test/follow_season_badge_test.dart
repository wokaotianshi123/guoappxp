import 'package:duanju_app/follow_state.dart';
import 'package:flutter_test/flutter_test.dart';

SeriesSeasonNotice notice(int season, {bool read = false}) =>
    SeriesSeasonNotice(
      id: 'hongguo:s$season',
      title: '第 $season 季',
      season: season,
      unit: '季',
      read: read,
    );

void main() {
  group('系列聚合季数徽章', () {
    test('单季不显示徽章', () {
      const state = FollowState();
      expect(state.seasonBadge, isNull);
    });

    test('没有后续季时不显示', () {
      final state = FollowState(seriesSeasons: {});
      expect(state.seasonBadge, isNull);
    });

    test('在看第 1 季，共 3 季', () {
      final state = FollowState(
        seriesSeasons: {
          'hongguo:s2': notice(2),
          'hongguo:s3': notice(3),
        },
      );
      expect(state.seasonBadge, '在看第 1 季 / 共 3 季');
    });

    test('看完第 1 季后推进到第 2 季', () {
      final state = FollowState(
        seriesSeasons: {
          'hongguo:s2': notice(2, read: true),
          'hongguo:s3': notice(3),
        },
      );
      expect(state.seasonBadge, '在看第 2 季 / 共 3 季');
    });

    test('全部看完时停在最后一季，不越界', () {
      final state = FollowState(
        seriesSeasons: {
          'hongguo:s2': notice(2, read: true),
          'hongguo:s3': notice(3, read: true),
        },
      );
      expect(state.seasonBadge, '在看第 3 季 / 共 3 季');
    });
  });

  group('未读季与更新徽章', () {
    test('有未读后续季时 hasUpdates 为真', () {
      final state = FollowState(
        knownEpisodes: 10,
        readEpisodes: 10,
        seriesSeasons: {'hongguo:s2': notice(2)},
      );
      expect(state.newEpisodes, 0);
      expect(state.unreadSeasons.length, 1);
      expect(state.hasUpdates, isTrue);
    });

    test('markRead 会一并清掉后续季未读', () {
      final state = FollowState(
        knownEpisodes: 10,
        readEpisodes: 10,
        seriesSeasons: {'hongguo:s2': notice(2)},
      ).markRead();
      expect(state.unreadSeasons, isEmpty);
      expect(state.hasUpdates, isFalse);
    });

    test('unreadSeasons 按季号升序', () {
      final state = FollowState(
        seriesSeasons: {
          'hongguo:s3': notice(3),
          'hongguo:s2': notice(2),
        },
      );
      expect(
        state.unreadSeasons.map((item) => item.season).toList(),
        [2, 3],
      );
    });
  });
}
