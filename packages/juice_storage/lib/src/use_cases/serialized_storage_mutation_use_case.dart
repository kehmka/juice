import 'package:juice/juice.dart';

import '../storage_bloc.dart';
import '../storage_holder.dart';

/// Base class for storage mutations that share the bloc-wide mutation FIFO.
///
/// Storage backends and the TTL index are shared across event types. Serializing
/// only same-type events would still allow, for example, a write and delete for
/// the same key to overtake one another. Read-only queries do not use this base
/// class and remain genuinely concurrent.
///
/// A mutation runs only on the bloc that holds storage: on any other bloc the
/// event is failed by name (see [StorageHolder]). The check is made inside the
/// FIFO, so a mutation queued behind a close finds the bloc closed.
abstract class SerializedStorageMutationUseCase<
        TEvent extends ResultEvent<dynamic>>
    extends BlocUseCase<StorageBloc, TEvent> with HeldStorage<TEvent> {
  /// False only for initialization, which is what makes a bloc the holder.
  @protected
  bool get requiresHolder => true;

  @override
  Future<void> execute(TEvent event) {
    return bloc.runStorageMutation(() async {
      if (requiresHolder && !holdsStorage(event)) return;
      await executeMutation(event);
    });
  }

  /// Execute this mutation after all earlier storage mutations have completed.
  Future<void> executeMutation(TEvent event);
}
