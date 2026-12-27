import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:headwater/headwater.dart';

/// A scrolling list that loads more pages when the user gets near its end or
/// its start.
///
/// It keeps its place: when pages are added before the visible items, or removed
/// from memory, the visible items do not move.
class PagedListView<T, C extends Object> extends StatelessWidget {
  /// Creates a list of the items in [snapshot].
  const PagedListView({
    required this.pager,
    required this.snapshot,
    required this.itemBuilder,
    this.edgeBuilder,
    this.controller,
    this.padding = EdgeInsets.zero,
    this.physics,
    super.key,
  });

  /// Loads more pages. It must be the one that [snapshot] is from.
  final Pager<T, C> pager;

  /// What to show.
  final PagedSnapshot<T> snapshot;

  /// Builds one item.
  ///
  /// If this is the same function as before, such as a method of your `State`,
  /// only items that changed are built again. Such a function must depend on
  /// nothing but the item and the context. A function that is created in `build`
  /// builds every visible item again.
  final Widget Function(BuildContext context, T item) itemBuilder;

  /// Builds what is shown beyond the last item, and beyond the first one if
  /// there are pages before it. For example a progress indicator, or a button
  /// that calls [Pager.loadNext] after a failure.
  final Widget Function(
    BuildContext context,
    PageEdge edge, {
    required bool isStart,
  })?
  edgeBuilder;

  /// Controls the scroll position. Positions are relative to an item that can
  /// change, so do not save them.
  final ScrollController? controller;

  /// The space around the list.
  final EdgeInsets padding;

  /// How the list scrolls.
  final ScrollPhysics? physics;

  // Another list starts at its top, even if both have the same items.
  @override
  Widget build(BuildContext context) =>
      _PagedList<T, C>(this, key: ObjectKey(pager));
}

class _PagedList<T, C extends Object> extends StatefulWidget {
  const _PagedList(this.view, {super.key});

  final PagedListView<T, C> view;

  @override
  State<_PagedList<T, C>> createState() => _PagedListState<T, C>();
}

class _PagedListState<T, C extends Object> extends State<_PagedList<T, C>> {
  final GlobalKey _center = GlobalKey();
  late final ScrollController _ownController = ScrollController(
    keepScrollOffset: false,
  );

  /// The items that are built, to find out which ones are visible.
  final Map<Object, BuildContext> _built = {};

  /// Finished widgets, so that unchanged items are not built again.
  Map<Object, (T, Widget)> _rows = {};

  /// The item at scroll position zero.
  Object? _anchor;
  int _anchorIndex = 0;
  Map<Object, int> _places = {};
  bool _isChecking = false;

  /// The scroll position that the visible items were laid out for.
  double _laidOutAt = 0;

  /// Whether the user last scrolled towards the start.
  bool _isGoingBack = false;

  PagedListView<T, C> get _view => widget.view;
  ScrollController get _controller => _view.controller ?? _ownController;
  List<T> get _items => _view.snapshot.items;
  Object _idAt(int index) => _view.pager.query.idOf(_items[index]);

  @override
  void initState() {
    super.initState();
    _place();
    _checkSoon();
  }

  @override
  void didUpdateWidget(_PagedList<T, C> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_view.itemBuilder != oldWidget.view.itemBuilder) _rows = {};
    if (!identical(_items, oldWidget.view.snapshot.items)) {
      _place();
    }
    _checkSoon();
  }

  @override
  void dispose() {
    _ownController.dispose();
    super.dispose();
  }

  /// Finds the anchor in the new items, or chooses another one.
  void _place() {
    _places = {for (var i = 0; i < _items.length; i++) _idAt(i): i};
    _rows.removeWhere((id, _) => !_places.containsKey(id));
    final index = _places[_anchor];
    if (index != null) {
      _anchorIndex = index;
      return;
    }
    final (visible, top) = _findVisible();
    _anchorIndex = _places[visible] ?? 0;
    _anchor = _items.isEmpty ? null : _idAt(_anchorIndex);
    if (!_controller.hasClients) return;
    // The next layout puts the new anchor at zero, so zero has to be where the
    // item is now. A fling continues from there, because the layout restarts it.
    // It can already have moved in this frame, which the items do not show yet.
    final position = _controller.position;
    final moved = visible == null ? 0.0 : position.pixels - _laidOutAt;
    position.correctPixels(moved - top);
  }

  /// Returns the first visible item that is still there, and how far its top is
  /// from the top of the list.
  (Object?, double) _findVisible() {
    final view = _center.currentContext?.findRenderObject();
    if (view == null || !view.attached) return (null, 0);
    final viewport = RenderAbstractViewport.of(view) as RenderBox;
    Object? first;
    var best = double.infinity;
    for (final MapEntry(key: id, value: context) in _built.entries) {
      if (!_places.containsKey(id)) continue;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (top + box.size.height <= 0 || top >= viewport.size.height) continue;
      if (top < best) (first, best) = (id, top);
    }
    return first == null ? (null, 0) : (first, best);
  }

  /// Looks after the next layout whether more pages are needed.
  void _checkSoon() {
    if (_isChecking) return;
    _isChecking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _isChecking = false;
      if (mounted) _check();
    });
  }

  void _check() {
    if (!_controller.hasClients) return;
    final position = _controller.position;
    if (!position.hasContentDimensions) return;
    _laidOutAt = position.pixels;
    final snapshot = _view.snapshot;
    if (_isNeeded(position.extentAfter, position.extentBefore, isBack: false) &&
        snapshot.next.status == PageEdgeStatus.ready) {
      _view.pager.loadNext();
    } else if (_isNeeded(
          position.extentBefore,
          position.extentAfter,
          isBack: true,
        ) &&
        snapshot.previous.status == PageEdgeStatus.ready) {
      _view.pager.loadPrevious();
    }
  }

  /// Whether the edge that is [distance] away needs another page.
  bool _isNeeded(double distance, double behind, {required bool isBack}) {
    final screen = _controller.position.viewportDimension;
    if (distance >= screen) return false;
    final pages = _view.pager.pageCount;
    if (pages < _view.pager.query.maxPages) return true;
    // This removes a page at the other end. Do it only in the direction the
    // user is going, or both ends could replace each other's pages forever. And
    // wait until that page is off screen, unless there is nothing left to see.
    if (isBack != _isGoingBack) return false;
    return distance <= 0 || behind >= (distance + screen + behind) / pages;
  }

  Widget _buildItem(BuildContext context, int index) {
    final item = _items[index];
    final id = _idAt(index);
    final known = _rows[id];
    if (known != null && identical(known.$1, item)) return known.$2;
    final row = _Item(
      key: ValueKey(id),
      id: id,
      built: _built,
      builder: (context) => _view.itemBuilder(context, item),
    );
    _rows[id] = (item, row);
    return row;
  }

  @override
  Widget build(BuildContext context) {
    final padding = _view.padding;
    final edge = _view.edgeBuilder;
    final before = _anchorIndex;
    final after = _items.length - before;
    final sides = EdgeInsets.only(left: padding.left, right: padding.right);
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth != 0) return false;
        if (notification case ScrollUpdateNotification(
          :final scrollDelta?,
        ) when scrollDelta != 0) {
          _isGoingBack = scrollDelta < 0;
        }
        _checkSoon();
        return false;
      },
      child: CustomScrollView(
        controller: _controller,
        physics: _view.physics,
        center: _center,
        slivers: [
          if (edge != null &&
              _view.snapshot.previous.status != PageEdgeStatus.end)
            SliverToBoxAdapter(
              child: edge(context, _view.snapshot.previous, isStart: true),
            ),
          SliverPadding(
            padding: sides.copyWith(top: padding.top),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                // This part grows upwards, away from the anchor.
                (context, index) => _buildItem(context, before - 1 - index),
                childCount: before,
                findChildIndexCallback: (key) {
                  final place = _places[(key as ValueKey<Object>).value];
                  return place == null || place >= before
                      ? null
                      : before - 1 - place;
                },
              ),
            ),
          ),
          SliverPadding(
            key: _center,
            padding: sides,
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) => _buildItem(context, before + index),
                childCount: after,
                findChildIndexCallback: (key) {
                  final place = _places[(key as ValueKey<Object>).value];
                  return place == null || place < before
                      ? null
                      : place - before;
                },
              ),
            ),
          ),
          if (edge != null)
            SliverToBoxAdapter(
              child: edge(context, _view.snapshot.next, isStart: false),
            ),
          SliverPadding(padding: EdgeInsets.only(bottom: padding.bottom)),
        ],
      ),
    );
  }
}

/// Keeps track of which items exist on screen.
class _Item extends StatefulWidget {
  const _Item({
    required this.id,
    required this.built,
    required this.builder,
    super.key,
  });

  final Object id;
  final Map<Object, BuildContext> built;
  final WidgetBuilder builder;

  @override
  State<_Item> createState() => _ItemState();
}

class _ItemState extends State<_Item> {
  @override
  void initState() {
    super.initState();
    widget.built[widget.id] = context;
  }

  @override
  void dispose() {
    if (identical(widget.built[widget.id], context)) {
      widget.built.remove(widget.id);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
