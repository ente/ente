import "package:photos/models/memories/smart_memory.dart";
import "package:photos/models/memories/special_memory.dart";

const _maxHomeMemoryItems = 20;

List<T> sampleHomeMemoryItems<T>(List<T> items) {
  if (items.length <= _maxHomeMemoryItems) return items;

  final step = (items.length - 1) / (_maxHomeMemoryItems - 1);
  return [
    for (var index = 0; index < _maxHomeMemoryItems; index++)
      items[(index * step).round()],
  ];
}

void capCachedHomeMemoryItems(SmartMemory memory) {
  final items = memory.memories;
  if (items.length <= _maxHomeMemoryItems) return;

  if (memory is YearInAFlashMemory) {
    items.replaceRange(0, items.length, sampleHomeMemoryItems(items));
  } else {
    items.removeRange(_maxHomeMemoryItems, items.length);
  }
}
