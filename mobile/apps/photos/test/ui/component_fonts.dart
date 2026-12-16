import "package:flutter/services.dart";

Future<void> loadComponentFont(String family, List<String> weights) {
  final loader = FontLoader("packages/ente_components/$family");
  for (final weight in weights) {
    loader.addFont(
      rootBundle.load("packages/ente_components/fonts/$family-$weight.ttf"),
    );
  }
  return loader.load();
}
