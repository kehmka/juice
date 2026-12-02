import 'package:juice/juice.dart';

import '../adapters/adapters.dart';
import '../storage_bloc.dart';
import '../storage_events.dart';
import '../storage_exceptions.dart';
import '../storage_holder.dart';
import '../storage_state.dart';
import 'serialized_storage_mutation_use_case.dart';

/// Use case for reading from secure storage.
///
/// Note: Secure storage does NOT support TTL. Secrets require explicit deletion.
class SecureReadUseCase extends BlocUseCase<StorageBloc, SecureReadEvent>
    with HeldStorage<SecureReadEvent> {
  @override
  Future<void> execute(SecureReadEvent event) async {
    if (!holdsStorage(event)) return;
    try {
      final adapter = SecureAdapterFactory.instance;
      if (adapter == null) {
        throw StorageException(
          'Secure storage not initialized',
          type: StorageErrorType.notInitialized,
        );
      }

      final value = await adapter.read(event.key);

      // Emit status for sendAndWaitResult (no rebuild groups for reads)
      emitUpdate();
      event.succeed(value);
    } catch (e, st) {
      emitFailure(error: e, errorStackTrace: st);
      if (e is StorageException) {
        event.fail(e, st);
      } else {
        event.fail(
          StorageException(
            'Failed to read from secure storage: ${event.key}',
            type: StorageErrorType.encryptionError,
            cause: e,
          ),
          st,
        );
      }
    }
  }
}

/// Use case for writing to secure storage.
class SecureWriteUseCase
    extends SerializedStorageMutationUseCase<SecureWriteEvent> {
  @override
  Future<void> executeMutation(SecureWriteEvent event) async {
    try {
      final adapter = SecureAdapterFactory.instance;
      if (adapter == null) {
        throw StorageException(
          'Secure storage not initialized',
          type: StorageErrorType.notInitialized,
        );
      }

      await adapter.write(event.key, event.value);

      emitUpdate(
        groupsToRebuild: {StorageBloc.groupSecure},
      );

      event.succeed(null);
    } catch (e, st) {
      emitFailure(error: e, errorStackTrace: st);
      if (e is StorageException) {
        event.fail(e, st);
      } else {
        event.fail(
          StorageException(
            'Failed to write to secure storage: ${event.key}',
            type: StorageErrorType.encryptionError,
            cause: e,
          ),
          st,
        );
      }
    }
  }
}

/// Use case for deleting from secure storage.
class SecureDeleteUseCase
    extends SerializedStorageMutationUseCase<SecureDeleteEvent> {
  @override
  Future<void> executeMutation(SecureDeleteEvent event) async {
    try {
      final adapter = SecureAdapterFactory.instance;
      if (adapter == null) {
        throw StorageException(
          'Secure storage not initialized',
          type: StorageErrorType.notInitialized,
        );
      }

      await adapter.delete(event.key);

      emitUpdate(
        groupsToRebuild: {StorageBloc.groupSecure},
      );

      event.succeed(null);
    } catch (e, st) {
      emitFailure(error: e, errorStackTrace: st);
      if (e is StorageException) {
        event.fail(e, st);
      } else {
        event.fail(
          StorageException(
            'Failed to delete from secure storage: ${event.key}',
            type: StorageErrorType.encryptionError,
            cause: e,
          ),
          st,
        );
      }
    }
  }
}

/// Use case for deleting all secure storage.
class SecureDeleteAllUseCase
    extends SerializedStorageMutationUseCase<SecureDeleteAllEvent> {
  @override
  Future<void> executeMutation(SecureDeleteAllEvent event) async {
    try {
      final adapter = SecureAdapterFactory.instance;
      if (adapter == null) {
        throw StorageException(
          'Secure storage not initialized',
          type: StorageErrorType.notInitialized,
        );
      }

      await adapter.clear();

      emitUpdate(
        groupsToRebuild: {StorageBloc.groupSecure},
      );

      event.succeed(null);
    } catch (e, st) {
      emitFailure(error: e, errorStackTrace: st);
      if (e is StorageException) {
        event.fail(e, st);
      } else {
        event.fail(
          StorageException(
            'Failed to clear secure storage',
            type: StorageErrorType.encryptionError,
            cause: e,
          ),
          st,
        );
      }
    }
  }
}
