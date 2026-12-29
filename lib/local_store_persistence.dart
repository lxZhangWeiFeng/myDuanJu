abstract interface class LocalStorePersistence {
  Future<bool> exists();

  Future<Object?> read(String name, {void Function()? onFallback});

  Future<void> quarantine(String name);

  Future<void> write(String name, Object? value, {bool flush = true});

  Future<void> replaceAll(Map<String, Object?> files);

  Future<void> remove(String directory);

  Future<Map<String, String>> dump();
}

typedef HistoryDelta = ({
  List<Map<String, dynamic>> upsert,
  Set<String> deleteIds,
  bool clear,
  int maxEntries,
});

typedef FavoritesDelta = ({
  List<Map<String, dynamic>> upsertDramas,
  Map<String, Map<String, dynamic>> upsertStates,
  Set<String> deleteIds,
});

abstract interface class IncrementalStorePersistence {
  Future<void> patchLibrary(
    String directory, {
    HistoryDelta? history,
    FavoritesDelta? favorites,
    Map<String, dynamic>? syncMeta,
  });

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
