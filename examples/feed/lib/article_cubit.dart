import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:headwater_flutter/headwater_flutter.dart';

import 'feed.dart';
import 'feed_api.dart';

class ArticleState {
  const ArticleState({this.article, this.isSaving = false, this.message});

  final Article? article;
  final bool isSaving;

  /// Says that a change was not saved.
  final String? message;
}

/// One article and its changes. It holds no copy of its own: the state follows
/// what the client has, so it always agrees with the list.
class ArticleCubit extends Cubit<ArticleState> {
  ArticleCubit(this._feed, this.id)
    // The list already loaded most of it.
    : super(ArticleState(article: _feed.records.get(articles, id))) {
    _subscription = _feed.client.watch(_feed.article(id)).listen((snapshot) {
      emit(
        ArticleState(
          article: snapshot.valueOrNull ?? state.article,
          isSaving: snapshot.pendingWrites > 0,
          message: state.message,
        ),
      );
    });
  }

  final Feed _feed;
  final int id;
  late final StreamSubscription<DataSnapshot<Article>> _subscription;

  Future<void> rename(String title) => _report(_feed.rename(id, title));

  Future<void> renameAuthor(String name) =>
      _report(_feed.renameAuthor(state.article!.author.id, name));

  Future<void> _report(Future<MutationOutcome<Object?>> outcome) async {
    final message = switch (await outcome) {
      MutationConfirmed() || MutationCancelled() => null,
      MutationRejected() => 'The change was not saved',
      MutationUncertain() => 'The change may not be saved',
    };
    if (isClosed) return;
    emit(
      ArticleState(
        article: state.article,
        isSaving: state.isSaving,
        message: message,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    return super.close();
  }
}
