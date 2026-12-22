import 'package:flutter_test/flutter_test.dart';

import 'package:nhasixapp/core/services/tag_blacklist_service.dart';
import 'package:nhasixapp/domain/entities/user_preferences.dart';
import 'package:nhasixapp/presentation/pages/settings/settings_privacy_widgets.dart';

void main() {
  const rules = [
    OnlineBlacklistRule(
      token: 'tag:alpha',
      type: 'tag',
      name: 'alpha',
      id: '101',
    ),
    OnlineBlacklistRule(
      token: 'artist:beta',
      type: 'artist',
      name: 'beta',
      id: '202',
    ),
    OnlineBlacklistRule(token: '303', id: '303'),
  ];

  test('buildOnlineRuleIndex keys rules by id once', () {
    final index = buildOnlineRuleIndex(rules);

    expect(index.length, 3);
    expect(index['101']?.displayLabel, 'tag:alpha');
    expect(index['303']?.displayLabel, '#303');
    expect(index['missing'], isNull);
  });

  test('indexed label resolves numeric ids, id: prefixes and fallback', () {
    final index = buildOnlineRuleIndex(rules);
    const metadata = <String, BlacklistedTagMetadata>{};

    expect(
      buildLocalBlacklistLabelIndexed('101', index, metadata),
      'tag:alpha (#101)',
    );
    expect(
      buildLocalBlacklistLabelIndexed('tag: 202', index, metadata),
      'artist:beta (#202)',
    );
    expect(buildLocalBlacklistLabelIndexed('999', index, metadata), '#999');
    expect(
      buildLocalBlacklistLabelIndexed('plain-entry', index, metadata),
      'plain-entry',
    );
  });

  test('local metadata takes precedence over the online index', () {
    final index = buildOnlineRuleIndex(rules);
    const metadata = {
      '101': BlacklistedTagMetadata(id: '101', type: 'tag', name: 'local-name'),
    };

    expect(
      buildLocalBlacklistLabelIndexed('101', index, metadata),
      'tag:local-name (#101)',
    );
  });

  test('indexed lookup stays correct on a large rule list', () {
    final large = List<OnlineBlacklistRule>.generate(
      5000,
      (i) => OnlineBlacklistRule(
        token: 'tag:rule$i',
        type: 'tag',
        name: 'rule$i',
        id: '${100000 + i}',
      ),
    );
    final index = buildOnlineRuleIndex(large);

    expect(index.length, 5000);
    expect(
      buildLocalBlacklistLabelIndexed('104999', index, const {}),
      'tag:rule4999 (#104999)',
    );
    expect(
      buildLocalBlacklistLabelIndexed('100000', index, const {}),
      'tag:rule0 (#100000)',
    );
  });

  test('legacy list-based label keeps identical output', () {
    expect(
      buildLocalBlacklistLabel('101', rules, const {}),
      'tag:alpha (#101)',
    );
    expect(buildLocalBlacklistLabel('999', rules, const {}), '#999');
    expect(buildLocalBlacklistLabel('plain', rules, const {}), 'plain');
  });
}
