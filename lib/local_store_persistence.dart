abstract interface class LocalStorePersistence {
  Future<bool> exists();

  Future<Object?> read(String name, {void Function()? onFallback});

  Future<void> quarantine(String name);

  Future<void> write(String name, Object? value, {bool flush = true});

  Future<void> replaceAll(Map<String, Object?> files);

  Future<void> remove(String directory);

  Future<Map<String, String>> dump();
}
