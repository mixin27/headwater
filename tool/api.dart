import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

/// Writes the public API of each package to `docs/api`, so that a change of it
/// is seen in a review. With `--check`, it only says what is different.
///
/// It also fails if a type is used in the API but no library exports it.
Future<void> main(List<String> arguments) async {
  final root = p.dirname(p.dirname(p.absolute(Platform.script.toFilePath())));
  final libraries = [
    for (final package in Directory(p.join(root, 'packages')).listSync())
      for (final file in Directory(p.join(package.path, 'lib')).listSync())
        if (file is File) p.normalize(file.path),
  ]..sort();
  final collection = AnalysisContextCollection(
    includedPaths: libraries,
    // Compiled programs have no SDK next to them, but this runs from source.
    sdkPath: p.dirname(p.dirname(Platform.resolvedExecutable)),
  );
  final texts = <String, StringBuffer>{};
  final apis = <_Api>[];
  final problems = <String>{};
  for (final path in libraries) {
    final session = collection.contextFor(path).currentSession;
    final result = await session.getResolvedLibrary(path);
    if (result is! ResolvedLibraryResult) throw StateError('$path: $result');
    final package = p.split(p.relative(path, from: root))[1];
    final api = _Api(result.element, package);
    texts.putIfAbsent(package, StringBuffer.new)
      ..writeln('# package:$package/${p.basename(path)}')
      ..writeln(api.describe());
    apis.add(api);
  }
  final exported = {for (final api in apis) ...api.exported};
  for (final api in apis) {
    for (final MapEntry(key: element, value: where) in api.used.entries) {
      if (!exported.contains(element)) {
        problems.add('$where uses ${element.name}, which is not exported.');
      }
    }
  }
  await collection.dispose();

  final target = Directory(p.join(root, 'docs', 'api'));
  for (final MapEntry(key: package, value: text) in texts.entries) {
    final file = File(p.join(target.path, '$package.txt'));
    if (!arguments.contains('--check')) {
      file
        ..createSync(recursive: true)
        ..writeAsStringSync('$text');
    } else if (!file.existsSync() ||
        file.readAsStringSync().replaceAll('\r\n', '\n') != '$text') {
      problems.add(
        'The API of $package changed. If that is right, run: dart run '
        'tool/api.dart',
      );
    }
  }
  problems.forEach(stderr.writeln);
  if (problems.isNotEmpty) exitCode = 1;
}

final class _Api {
  _Api(this._library, this._package);

  final LibraryElement _library;
  final String _package;

  /// The types of this repository in the API, with one place for each.
  final Map<Element, String> used = {};
  late final Map<String, Element> _names =
      _library.exportNamespace.definedNames2;
  late final Set<Element> exported = _names.values.toSet();

  String describe() {
    final text = StringBuffer();
    for (final name in _names.keys.toList()..sort()) {
      final element = _names[name]!;
      // Described where it is declared.
      final home = element.library?.uri.pathSegments.first;
      if (home != _package) {
        text.writeln('export $name from $home');
        continue;
      }
      text.writeln(_line(element));
      if (element is TypeAliasElement) _look(element.aliasedType, name);
      if (element is FunctionTypedElement) _lookAt(element, name);
      if (element is! InstanceElement) continue;
      if (element is InterfaceElement) {
        for (final type in [
          ?element.supertype,
          ...element.interfaces,
          ...element.mixins,
        ]) {
          _look(type, name);
        }
      }
      final members = <ExecutableElement>[
        if (element is InterfaceElement) ...element.constructors,
        // A field has a getter, and a setter unless it is final.
        ...element.getters,
        ...element.setters,
        ...element.methods,
      ].where((member) => member.isPublic);
      final lines = <String>{};
      for (final member in members) {
        lines.add('  ${member.isStatic ? 'static ' : ''}${_line(member)}');
        _lookAt(member, '$name.${member.name}');
      }
      (lines.toList()..sort()).forEach(text.writeln);
    }
    return '$text';
  }

  static String _line(Element element) =>
      element.displayString().replaceAll(RegExp(r'\s+'), ' ');

  void _lookAt(FunctionTypedElement element, String where) {
    _look(element.returnType, where);
    for (final parameter in element.formalParameters) {
      _look(parameter.type, where);
    }
  }

  /// Notes the types in [type] that a user could not name.
  void _look(DartType type, String where) {
    if (type.alias case final alias?) {
      _need(alias.element, where);
      for (final each in alias.typeArguments) {
        _look(each, where);
      }
      return;
    }
    switch (type) {
      case InterfaceType():
        _need(type.element, where);
        for (final each in type.typeArguments) {
          _look(each, where);
        }
      case FunctionType():
        _look(type.returnType, where);
        for (final parameter in type.formalParameters) {
          _look(parameter.type, where);
        }
      case RecordType():
        for (final field in [...type.positionalFields, ...type.namedFields]) {
          _look(field.type, where);
        }
    }
  }

  void _need(Element element, String where) {
    final uri = element.library?.uri;
    if (uri == null || !uri.isScheme('package')) return;
    if (!uri.pathSegments.first.startsWith('headwater')) return;
    used.putIfAbsent(element, () => '${_library.uri}: $where');
  }
}
