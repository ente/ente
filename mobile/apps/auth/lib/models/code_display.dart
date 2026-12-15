import 'dart:convert';

import 'package:ente_auth/src/rust/api/autofill_api.dart' as autofill;
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

enum IconSource {
  simpleIcon('simpleIcon'),
  customIcon('customIcon'),
  website('website');

  const IconSource(this.value);
  final String value;

  static IconSource fromValue(String? value) => switch (value) {
    'simpleIcon' => IconSource.simpleIcon,
    'website' => IconSource.website,
    _ => IconSource.customIcon,
  };
}

class CodeDisplay {
  final bool pinned;
  final bool trashed;
  final int lastUsedAt;
  final int tapCount;
  String note;
  final List<String> tags;
  final List<String> websites;
  int position;
  String iconSrc;
  String iconID;

  CodeDisplay({
    this.pinned = false,
    this.trashed = false,
    this.lastUsedAt = 0,
    this.tapCount = 0,
    this.tags = const [],
    this.websites = const [],
    this.note = '',
    this.position = 0,
    this.iconSrc = '',
    this.iconID = '',
  });

  bool get isCustomIcon => (iconSrc != '' && iconID != '');

  CodeDisplay copyWith({
    bool? pinned,
    bool? trashed,
    int? lastUsedAt,
    int? tapCount,
    List<String>? tags,
    List<String>? websites,
    String? note,
    int? position,
    String? iconSrc,
    String? iconID,
  }) {
    final bool updatedPinned = pinned ?? this.pinned;
    final bool updatedTrashed = trashed ?? this.trashed;
    final int updatedLastUsedAt = lastUsedAt ?? this.lastUsedAt;
    final int updatedTapCount = tapCount ?? this.tapCount;
    final List<String> updatedTags = tags ?? this.tags;
    final String updatedNote = note ?? this.note;
    final int updatedPosition = position ?? this.position;
    final String updatedIconSrc = iconSrc ?? this.iconSrc;
    final String updatedIconID = iconID ?? this.iconID;

    return CodeDisplay(
      pinned: updatedPinned,
      trashed: updatedTrashed,
      lastUsedAt: updatedLastUsedAt,
      tapCount: updatedTapCount,
      tags: updatedTags,
      websites: websites ?? this.websites,
      note: updatedNote,
      position: updatedPosition,
      iconSrc: updatedIconSrc,
      iconID: updatedIconID,
    );
  }

  factory CodeDisplay.fromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return CodeDisplay();
    }
    final sites = json['websites'];
    final domains = sites is List
        ? sites.whereType<String>().toList()
        : const <String>[];
    return CodeDisplay(
      pinned: json['pinned'] ?? false,
      trashed: json['trashed'] ?? false,
      lastUsedAt: json['lastUsedAt'] ?? 0,
      tapCount: json['tapCount'] ?? 0,
      tags: List<String>.from(json['tags'] ?? []),
      websites: domains.isEmpty
          ? const []
          : autofill.normalizeDomains(domains: domains),
      note: json['note'] ?? '',
      position: json['position'] ?? 0,
      iconSrc: json['iconSrc'] ?? 'ente',
      iconID: json['iconID'] ?? '',
    );
  }

  static CodeDisplay? fromUri(Uri uri, {bool safeParsing = false}) {
    if (!uri.queryParameters.containsKey("codeDisplay")) return null;
    final String codeDisplay = uri.queryParameters['codeDisplay']!;
    return _parseCodeDisplayJson(codeDisplay, safeParsing);
  }

  static CodeDisplay _parseCodeDisplayJson(String json, bool safeParsing) {
    try {
      final decodedDisplay = jsonDecode(json);
      return CodeDisplay.fromJson(decodedDisplay);
    } catch (e, s) {
      Logger(
        "CodeDisplay",
      ).severe("Could not parse code display from json", e, s);
      // Ignore legacy codeDisplay JSON followed by an unescaped URL fragment.
      if (!json.endsWith("}") && json.contains("}#")) {
        Logger("CodeDisplay").warning("ignoring code display as it's invalid");
        return CodeDisplay();
      }
      if (safeParsing) {
        return CodeDisplay();
      } else {
        rethrow;
      }
    }
  }

  Map<String, dynamic> toJson() {
    return {
      'pinned': pinned,
      'trashed': trashed,
      'lastUsedAt': lastUsedAt,
      'tapCount': tapCount,
      'tags': tags,
      if (websites.isNotEmpty) 'websites': websites,
      'note': note,
      'position': position,
      'iconSrc': iconSrc,
      'iconID': iconID,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;

    return other is CodeDisplay &&
        other.pinned == pinned &&
        other.trashed == trashed &&
        other.lastUsedAt == lastUsedAt &&
        other.tapCount == tapCount &&
        other.note == note &&
        listEquals(other.tags, tags) &&
        listEquals(other.websites, websites);
  }

  @override
  int get hashCode {
    return pinned.hashCode ^
        trashed.hashCode ^
        lastUsedAt.hashCode ^
        tapCount.hashCode ^
        note.hashCode ^
        Object.hashAll(tags) ^
        Object.hashAll(websites);
  }
}
