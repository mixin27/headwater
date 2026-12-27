import 'dart:math';

import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/model.dart';
import 'package:material_ui/material_ui.dart';

import 'inspector.dart';
import 'tables.dart';
import 'words.dart';

/// Requests and writes, newest first. One can be opened to see its events.
class RequestList extends StatefulWidget {
  const RequestList(this.inspector, {required this.filter, super.key});

  final Inspector inspector;
  final String filter;

  @override
  State<RequestList> createState() => _RequestListState();
}

class _RequestListState extends State<RequestList> {
  int? _open;

  @override
  Widget build(BuildContext context) {
    final all = DataTrace.group(widget.inspector.events);
    final byId = {for (final trace in all) trace.id: trace};
    final shown = all.reversed.where((trace) {
      final cause = trace.cause;
      return [
        nameOf(trace),
        if (cause != null) causeText(cause),
        resultOf(trace).text,
        trace.reason ?? '',
      ].any((text) => text.toLowerCase().contains(widget.filter));
    }).toList();
    if (shown.isEmpty) return const Nothing('No requests yet.');
    final open = byId[_open];
    return Row(
      children: [
        Expanded(
          flex: 3,
          child: Column(
            children: [
              const _Row.header(),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: shown.length,
                  itemExtent: 28,
                  itemBuilder: (context, index) {
                    final trace = shown[index];
                    return _Row(
                      trace,
                      isOpen: trace.id == _open,
                      longest: _longest(shown),
                      onTap: () => setState(
                        () => _open = trace.id == _open ? null : trace.id,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        if (open != null) ...[
          const VerticalDivider(width: 1),
          Expanded(
            flex: 2,
            child: _Details(
              open,
              parent: byId[open.parent],
              children: [
                for (final trace in all)
                  if (trace.parent == open.id) trace,
              ],
              onOpen: (id) => setState(() => _open = id),
            ),
          ),
        ],
      ],
    );
  }

  static Duration _longest(List<DataTrace> traces) =>
      traces.fold(const Duration(milliseconds: 1), (longest, trace) {
        final took = trace.end?.duration;
        return took != null && took > longest ? took : longest;
      });
}

class _Row extends StatelessWidget {
  const _Row(
    DataTrace this.trace, {
    required this.isOpen,
    required this.longest,
    required this.onTap,
  });

  const _Row.header()
    : trace = null,
      isOpen = false,
      longest = Duration.zero,
      onTap = null;

  final DataTrace? trace;
  final bool isOpen;
  final Duration longest;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final trace = this.trace;
    Widget cell(int flex, String text, {Color? color}) => Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: trace == null
              ? theme.textTheme.labelMedium
              : theme.textTheme.bodyMedium?.copyWith(color: color),
        ),
      ),
    );
    if (trace == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            cell(4, 'Request'),
            cell(5, 'Why it was needed'),
            cell(4, 'Result'),
            cell(2, 'Sent'),
            cell(2, 'Shared'),
            cell(2, 'Took'),
            cell(4, 'Waiting and running'),
          ],
        ),
      );
    }
    final result = resultOf(trace);
    final cause = trace.cause;
    final isWrite = trace.events.any(
      (recorded) =>
          recorded.event.kind.name.startsWith(RegExp('mutation|sync')),
    );
    final reason = result == Result.done ? null : trace.reason;
    return InkWell(
      onTap: onTap,
      child: ColoredBox(
        color: isOpen
            ? theme.colorScheme.secondaryContainer
            : Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              cell(4, nameOf(trace)),
              cell(
                5,
                cause != null
                    ? causeText(cause)
                    : isWrite
                    ? 'write'
                    : 'started before the recording',
              ),
              cell(
                4,
                '${result.text}${reason == null ? '' : ': ${words(reason)}'}',
                color: result == Result.failed || result == Result.unknown
                    ? theme.colorScheme.error
                    : null,
              ),
              cell(2, trace.sent > 1 ? '${trace.sent}×' : '${trace.sent}'),
              cell(2, trace.joined == 0 ? '' : '${trace.joined}'),
              cell(2, durationText(trace.end?.duration)),
              Expanded(flex: 4, child: _Bar(trace, longest)),
            ],
          ),
        ),
      ),
    );
  }
}

/// How long the request waited and ran, compared to the longest one.
class _Bar extends StatelessWidget {
  const _Bar(this.trace, this.longest);

  final DataTrace trace;
  final Duration longest;

  @override
  Widget build(BuildContext context) {
    final took = trace.end?.duration;
    if (took == null) return const SizedBox();
    final colors = Theme.of(context).colorScheme;
    final waited = trace.waited > took ? took : trace.waited;
    final share = took.inMicroseconds / longest.inMicroseconds;
    final waitedShare = took == Duration.zero
        ? 0.0
        : waited.inMicroseconds / took.inMicroseconds;
    return Tooltip(
      message:
          'Waited ${durationText(waited)}, ran ${durationText(took - waited)}',
      child: LayoutBuilder(
        builder: (context, limits) {
          final width = max(3.0, limits.maxWidth * share);
          return Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: width,
              height: 10,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: width * waitedShare,
                    color: colors.outlineVariant,
                  ),
                  Expanded(child: ColoredBox(color: colors.primary)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Details extends StatelessWidget {
  const _Details(
    this.trace, {
    required this.parent,
    required this.children,
    required this.onOpen,
  });

  final DataTrace trace;
  final DataTrace? parent;
  final List<DataTrace> children;
  final ValueChanged<int> onOpen;

  @override
  Widget build(BuildContext context) {
    final cause = trace.cause;
    final parent = this.parent;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(nameOf(trace), style: theme.textTheme.titleMedium),
          if (cause != null) Text('Needed because: ${causeText(cause)}'),
          if (parent != null)
            TextButton(
              onPressed: () => onOpen(parent.id),
              child: Text('Needed by ${nameOf(parent)}'),
            ),
          for (final child in children)
            TextButton(
              onPressed: () => onOpen(child.id),
              child: Text('Needed ${nameOf(child)}'),
            ),
          const SizedBox(height: 8),
          for (final RecordedEvent(:event) in trace.events)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 72,
                    child: Text(
                      '+${durationText(event.timestamp - trace.startedAt)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  Expanded(child: Text(eventText(event))),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// What happened, with everything that is known about it.
String eventText(DataEvent event) => [
  words(event.kind.name),
  if (event.attempt case final attempt? when attempt > 1) 'try $attempt',
  if (event.cause case final cause?) causeText(cause),
  if (event.reason case final reason?) words(reason).toLowerCase(),
  if (event.count case final count?) '$count',
  if (event.duration case final duration?)
    event.kind == DataEventKind.fetchSent ||
            event.kind == DataEventKind.mutationSent
        ? 'waited ${durationText(duration)}'
        : durationText(duration),
].join(' · ');
