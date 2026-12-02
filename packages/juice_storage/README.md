# juice_storage

[![pub package](https://img.shields.io/pub/v/juice_storage.svg)](https://pub.dev/packages/juice_storage)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Local storage, caching, and secure storage for the [Juice](https://pub.dev/packages/juice) framework.

`juice_storage` is designed for lifecycle-aware app architectures where persistence, TTL cache cleanup, and secure token storage need to fit the same bloc ownership model as the rest of the app.

## Features

- **Multiple Backends**: Unified API for Hive, SharedPreferences, SQLite, and flutter_secure_storage
- **TTL Caching**: Automatic cache expiration with configurable TTL
- **Background Cleanup**: Optional background task for proactive cache eviction
- **Secure Storage**: Encrypted storage for sensitive data (tokens, credentials)
- **Event-Driven**: Full BLoC pattern integration with helper methods for convenience
- **Ordered Mutations**: Writes/deletes/cleanup preserve order while reads remain concurrent
- **Lazy Loading**: Support for lazy Hive box initialization

## Platform Support

| Backend | iOS | Android | macOS | Windows | Linux | Web |
|---------|-----|---------|-------|---------|-------|-----|
| **Hive** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| **SharedPreferences** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| **SQLite** | ✅ | ✅ | ✅ | ✅ | ✅ | ❌ |
| **Secure Storage** | ✅ | ✅ | ✅ | ✅ | ✅ | ⚠️ |

**Notes:**
- **SQLite**: Web is not supported by `sqflite`. For web, consider using Hive or SharedPreferences.
- **Secure Storage**: Web support is limited and uses `sessionStorage`/`localStorage` which is not truly secure. For sensitive data on web, consider server-side storage.

## Installation

```yaml
dependencies:
  juice: ^2.0.0
  juice_storage: ^3.1.0
```

### Platform setup — secure storage

`flutter_secure_storage` backs the secure backend and needs platform
configuration:

- **macOS** — add a Keychain entitlement to *both*
  `macos/Runner/DebugProfile.entitlements` and
  `macos/Runner/Release.entitlements`, or the secure backend reports
  `notInitialized` and every `secure*` call (including `juice_auth`'s session
  restore) fails loudly:

  ```xml
  <key>keychain-access-groups</key>
  <array/>
  ```

- **iOS** — works by default; Keychain Sharing is only needed to share items
  across apps.

## Usage

### Basic Setup

```dart
import 'package:juice/juice.dart';
import 'package:juice_storage/juice_storage.dart';

// Register the bloc (typically in main.dart)
BlocScope.register<StorageBloc>(
  () => StorageBloc(
    config: StorageConfig(
      prefsKeyPrefix: 'myapp_',
      hiveBoxesToOpen: ['cache', 'settings'],
      sqliteDatabaseName: 'myapp.db',
      enableBackgroundCleanup: true,
    ),
  ),
  lifecycle: BlocLifecycle.permanent,
);

// Initialize storage
final storage = BlocScope.get<StorageBloc>();
await storage.initialize();
```

### One bloc holds storage

The backends are process-wide: one SQLite database, one preferences store,
one secure store, one set of Hive boxes. Exactly one `StorageBloc` holds
them at a time, so register it once and take it from `BlocScope` wherever
storage is needed.

- `initialize()` makes a bloc the holder. While another `StorageBloc` holds
  storage, open or still closing, it throws a `StorageException` that names
  the holder, and touches no backend.
- `close()` releases what the holder opened: the SQLite database and the
  Hive boxes storage opened are closed, and the next bloc opens with its own
  configuration (its migration runs).
- An operation on a bloc that is not the holder fails by name. That includes
  a bloc that was never initialized.

### Initialization and backend failures

Backends initialize independently and in order (Hive, SharedPreferences,
SQLite, secure). A backend that fails does **not** fail `initialize()`: the
call completes, `state.isInitialized` becomes true, and the failed backend is
reported as `BackendState.error` in `state.backendStatus` with the cause in
`state.lastError`. Operations on a failed backend then fail loudly, so check
status before relying on one:

```dart
await storage.initialize();
if (storage.state.backendStatus.hive != BackendState.ready) {
  // storage.state.lastError carries the cause
}
```

Hive gets one automatic retry (after 300ms) before it is declared failed — a
process killed mid-write can leave a stale box lock that fails exactly one
cold boot. Both outcomes are logged through `JuiceLoggerConfig`:
`storage: hive init failed (attempt 1) — retrying once` (healed) or
`storage: hive init failed after retry` (the backend stays in `error` until
you call `initialize()` again). The other backends are single-attempt, and
each one that fails is logged as an error too (`storage: sqlite init failed`,
`storage: prefs init failed`, `storage: secure storage is not available on
this platform`).

### Hive Storage

```dart
// Write with TTL
await storage.hiveWrite('cache', 'user_data', userData, ttl: Duration(hours: 1));

// Read
final data = await storage.hiveRead<UserData>('cache', 'user_data');

// Delete
await storage.hiveDelete('cache', 'user_data');
```

### SharedPreferences

```dart
// Write with optional TTL
await storage.prefsWrite('theme', 'dark', ttl: Duration(days: 30));

// Read
final theme = await storage.prefsRead<String>('theme');

// Delete
await storage.prefsDelete('theme');
```

### SQLite

```dart
// Raw SQL
await storage.sqliteRaw('CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT)');

// Insert
final rowId = await storage.sqliteInsert('users', {'name': 'Alice'});

// Query
final rows = await storage.sqliteQuery('SELECT * FROM users WHERE id = ?', [1]);

// Update
final affected = await storage.sqliteUpdate('users', {'name': 'Bob'}, where: 'id = ?', whereArgs: [1]);

// Delete
await storage.sqliteDelete('users', where: 'id = ?', whereArgs: [1]);
```

### Secure Storage

```dart
// Store sensitive data (no TTL - secure storage is permanent)
await storage.secureWrite('auth_token', token);

// Read sensitive data
final token = await storage.secureRead('auth_token');

// Delete
await storage.secureDelete('auth_token');
```

### Cache Cleanup

```dart
// Manual cleanup of expired entries
final removedCount = await storage.cleanupExpiredCache();

// Or enable automatic background cleanup in config:
StorageConfig(
  enableBackgroundCleanup: true,
  cacheCleanupInterval: Duration(minutes: 5),
)
```

## Rebuild Groups

Use these groups for targeted widget rebuilds:

| Group | Description |
|-------|-------------|
| `storage:init` | Initialization status |
| `storage:hive:{boxName}` | Per-box changes |
| `storage:prefs` | SharedPreferences changes |
| `storage:sqlite:{tableName}` | Per-table changes |
| `storage:secure` | Secure storage changes |
| `storage:cache` | Cache metadata changes |

```dart
class MyWidget extends StatelessJuiceWidget<StorageBloc> {
  MyWidget() : super(groups: const {'storage:prefs'});

  @override
  Widget onBuild(BuildContext context, StreamStatus status) {
    // Rebuilds only when prefs change
  }
}
```

## Documentation

See the [full documentation](https://kehmka.github.io/juice/) for more details.

## License

MIT License - see [LICENSE](LICENSE) for details.
