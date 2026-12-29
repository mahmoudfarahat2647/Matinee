/// Outcome of [IEngineUpdater.update].
enum EngineUpdate {
  /// A newer version was installed.
  updated,

  /// The installed version is already the newest one.
  alreadyLatest,
}

/// Thrown by [IEngineUpdater.update] while the engine is in use.
class EngineBusyException implements Exception {
  /// Creates the exception.
  const EngineBusyException();
}

/// Contract for keeping the video extraction engine current.
abstract class IEngineUpdater {
  /// Returns the installed version; throws when the engine cannot run.
  Future<String> version();

  /// Installs the newest official version, if it is newer.
  ///
  /// Throws [EngineBusyException] while the engine is in use, and other
  /// exceptions when the update could not be fetched or verified.
  Future<EngineUpdate> update();
}
