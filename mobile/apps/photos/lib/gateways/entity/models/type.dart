enum EntityType {
  location,
  cgroup,
  unknown,
  smartAlbum,
  memory,
  libraryShare;

  String get name {
    switch (this) {
      case EntityType.location:
        return "location";
      case EntityType.cgroup:
        return "cgroup";
      case EntityType.smartAlbum:
        return "smart_album";
      case EntityType.memory:
        return "memory";
      case EntityType.libraryShare:
        return "library_share";
      case EntityType.unknown:
        return "unknown";
    }
  }
}

EntityType entityTypeFromString(String type) {
  return EntityType.values.firstWhere(
    (e) => e.name == type,
    orElse: () => EntityType.unknown,
  );
}
