import "dart:ui";

class ChangeLogStrings {
  final List<ChangeLogEntryStrings> entries;

  const ChangeLogStrings({required this.entries});

  static ChangeLogStrings forLocale(Locale locale) {
    final key = locale.countryCode != null && locale.countryCode!.isNotEmpty
        ? "${locale.languageCode}_${locale.countryCode}"
        : locale.languageCode;

    return _translations[key] ??
        _translations[locale.languageCode] ??
        _translations["en"]!;
  }

  static const Map<String, ChangeLogStrings> _translations = {
    "en": ChangeLogStrings(
      entries: [
        ChangeLogEntryStrings(
          title: "Copy text from images and PDFs",
          description: "Press and hold a word to select and copy text.",
        ),
        ChangeLogEntryStrings(
          title: "Find items more easily",
          description:
              "Search now looks through your notes, usernames, locations, and contact details.",
        ),
        ChangeLogEntryStrings(
          title: "Now in Catalan",
          description: "You can now use Locker in Catalan.",
        ),
      ],
    ),
  };
}

class ChangeLogEntryStrings {
  final String title;
  final String description;

  const ChangeLogEntryStrings({required this.title, required this.description});
}
