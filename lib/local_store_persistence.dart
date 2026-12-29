abstract interface class LocalStorePersistence {
  Future<bool> exists();

  Future<Object?> read(String name, {void Function()? onFallback});

  Future<void> quarantine(String name);

  Future<void> write(String name, Object? value, {bool flush = true});

  Future<void> replaceAll(Map<String, Object?> files);

  Future<void> remove(String directory);

  Future<Map<String, String>> dump();
}

abstract interface class IncrementalStorePersistence {
  Future<void> patchHistory(
    String name, {
    List<Map<String, dynamic>> upsert = const [],
    Set<String> deleteIds = const {},
    bool clear = false,
    int maxEntries = 300,
    bool flush = true,
  });

  Future<void> patchFavorites(
    String name, {
    List<Map<String, dynamic>> upsertDramas = const [],
    Map<String, Map<String, dynamic>> upsertStates = const {},
    Set<String> deleteIds = const {},
    bool clear = false,
    bool flush = true,
  });
}
