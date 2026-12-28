import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

final _planning = [
  RegExp(r'\bM(?:10|\d)\b'),
  RegExp(r'\bT\d{2}\b'),
  RegExp(r'\bI(?:10|[1-9])\b'),
  RegExp(r'\b(?:milestone|roadmap|planned)s?\b', caseSensitive: false),
  RegExp(r'\bcoming (?:soon|later|in)\b', caseSensitive: false),
  RegExp(
    r'\b(?:later|future|upcoming|next) (?:phase|release|version|update)s?\b',
    caseSensitive: false,
  ),
  RegExp(r'\bnot (?:yet )?implemented\b', caseSensitive: false),
  RegExp(r'\b(?:spec|specification) section\b', caseSensitive: false),
  RegExp(r'docs/(?:adr|archive|roadmap)'),
  RegExp(r'\bTODO\b'),
];

/// Returns the planning phrases in [text], or an empty list.
List<String> findPlanningText(String text) => [
  for (final pattern in _planning)
    for (final match in pattern.allMatches(text)) match.group(0)!,
];

/// Checks READMEs, changelogs, package descriptions, the pages of the site, and
/// the comments and text of library and example code.
List<String> checkPublicText(Directory root) {
  final problems = <String>[];
  void check(String path, String text) {
    for (final phrase in findPlanningText(text)) {
      problems.add('${p.relative(path, from: root.path)}: "$phrase"');
    }
  }

  for (final file in _files(root)) {
    final parts = p.split(p.relative(file.path, from: root.path));
    final name = parts.last;
    if (parts.first == 'docs') continue;
    if (RegExp(r'^(README|CHANGELOG|COMPATIBILITY).*\.md$').hasMatch(name) ||
        {'site', 'protocol'}.contains(parts.first) &&
            RegExp(r'\.mdx?$').hasMatch(name)) {
      check(file.path, file.readAsStringSync());
    } else if (name == 'package.json') {
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      check(file.path, '${json['description']}');
    } else if (name == 'pubspec.yaml') {
      final yaml = loadYaml(file.readAsStringSync()) as YamlMap;
      check(file.path, '${yaml['description']}');
    } else if ((name.endsWith('.dart') || name.endsWith('.ts')) &&
        (parts.contains('lib') ||
            parts.contains('src') && parts.first == 'server' ||
            parts.contains('example') ||
            parts.first == 'examples')) {
      check(file.path, file.readAsStringSync());
    }
  }
  return problems;
}

const _ignored = {'build', 'dist', 'node_modules'};

Iterable<File> _files(Directory directory) sync* {
  for (final entity in directory.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    if (entity is File) yield entity;
    if (entity is Directory &&
        !name.startsWith('.') &&
        !_ignored.contains(name)) {
      yield* _files(entity);
    }
  }
}
