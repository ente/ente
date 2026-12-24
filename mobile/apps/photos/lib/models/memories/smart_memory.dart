import "package:ente_strings/ente_strings.dart";
import "package:photos/models/base/id.dart";
import "package:photos/models/memories/memory.dart";

enum MemoryType { people, trips, clip, time, filler, onThisDay, special }

const int kMaxSmartMemoryItems = 100;

MemoryType memoryTypeFromString(String type) {
  switch (type) {
    case "people":
      return MemoryType.people;
    case "trips":
      return MemoryType.trips;
    case "time":
      return MemoryType.time;
    case "filler":
      return MemoryType.filler;
    case "clip":
      return MemoryType.clip;
    case "onThisDay":
      return MemoryType.onThisDay;
    case "special":
      return MemoryType.special;
    default:
      throw ArgumentError("Invalid memory type: $type");
  }
}

class SmartMemory {
  final List<Memory> memories;
  final MemoryType type;
  String title;
  int firstDateToShow;
  int lastDateToShow;
  late final String id;

  SmartMemory(
    List<Memory> memories,
    this.type,
    this.title,
    this.firstDateToShow,
    this.lastDateToShow, {
    String? id,
    bool capMemories = true,
  }) : memories = capMemories ? _capMemories(memories) : memories {
    this.id = id ?? newID(type.name);
  }

  static List<Memory> _capMemories(List<Memory> memories) {
    if (memories.length <= kMaxSmartMemoryItems) {
      return memories;
    }
    return memories.take(kMaxSmartMemoryItems).toList();
  }

  bool get notForShow => firstDateToShow == 0 && lastDateToShow == 0;

  bool get isShowable => memories.isNotEmpty;

  bool isOld() {
    return lastDateToShow < DateTime.now().microsecondsSinceEpoch;
  }

  bool shouldShowNow() {
    final int now = DateTime.now().microsecondsSinceEpoch;
    return now >= firstDateToShow && now <= lastDateToShow;
  }

  String createTitle(StringsLocalizations locals, String languageCode) {
    throw UnimplementedError("createTitle must be implemented in subclass");
  }
}
