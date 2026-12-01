import "package:ente_strings/ente_strings.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/memories/smart_memory.dart";

enum PeopleMemoryType {
  youAndThem,
  doingSomethingTogether,
  spotlight,
  lastTimeYouSawThem,
}

const peopleRotationTypes = [
  PeopleMemoryType.youAndThem,
  PeopleMemoryType.doingSomethingTogether,
  PeopleMemoryType.spotlight,
];

PeopleMemoryType peopleMemoryTypeFromString(String type) {
  switch (type) {
    case "youAndThem":
      return PeopleMemoryType.youAndThem;
    case "doingSomethingTogether":
      return PeopleMemoryType.doingSomethingTogether;
    case "spotlight":
      return PeopleMemoryType.spotlight;
    case "lastTimeYouSawThem":
      return PeopleMemoryType.lastTimeYouSawThem;
    default:
      throw ArgumentError("Invalid people memory type: $type");
  }
}

enum PeopleActivity {
  admiring,
  embracing,
  party,
  hiking,
  feast,
  selfies,
  posing,
  background,
  sports,
  roadtrip,
}

String activityTitle(
  StringsLocalizations locals,
  PeopleActivity activity,
  String personName,
) {
  switch (activity) {
    case PeopleActivity.admiring:
      return locals.admiringThem(name: personName);
    case PeopleActivity.embracing:
      return locals.embracingThem(name: personName);
    case PeopleActivity.party:
      return locals.partyWithThem(name: personName);
    case PeopleActivity.hiking:
      return locals.hikingWithThem(name: personName);
    case PeopleActivity.feast:
      return locals.feastingWithThem(name: personName);
    case PeopleActivity.selfies:
      return locals.selfiesWithThem(name: personName);
    case PeopleActivity.posing:
      return locals.posingWithThem(name: personName);
    case PeopleActivity.background:
      return locals.backgroundWithThem(name: personName);
    case PeopleActivity.sports:
      return locals.sportsWithThem(name: personName);
    case PeopleActivity.roadtrip:
      return locals.roadtripWithThem(name: personName);
  }
}

class PeopleMemory extends SmartMemory {
  final String personID;
  final PeopleMemoryType peopleMemoryType;
  final PeopleActivity? activity;
  final String? personName;
  final bool isUnnamedCluster;
  final bool? isBirthday;
  final int? newAge;

  PeopleMemory(
    List<Memory> memories,
    int firstDateToShow,
    int lastDateToShow,
    this.peopleMemoryType,
    this.personID,
    this.personName, {
    String? title,
    super.id,
    this.activity,
    this.isUnnamedCluster = false,
    this.isBirthday,
    this.newAge,
  }) : super(
         memories,
         MemoryType.people,
         title ?? '',
         firstDateToShow,
         lastDateToShow,
       );

  @override
  String createTitle(StringsLocalizations locals, String languageCode) {
    if (isUnnamedCluster) {
      switch (peopleMemoryType) {
        case PeopleMemoryType.youAndThem:
          return locals.unnamedPeopleYouAndThem;
        case PeopleMemoryType.doingSomethingTogether:
          return locals.unnamedPeopleDoingSomethingTogether;
        case PeopleMemoryType.spotlight:
          return locals.unnamedPeopleSpotlight;
        case PeopleMemoryType.lastTimeYouSawThem:
          return locals.unnamedPeopleThrowbackTogether;
      }
    }
    switch (peopleMemoryType) {
      case PeopleMemoryType.youAndThem:
        assert(personName != null);
        return locals.youAndThem(name: personName!);
      case PeopleMemoryType.doingSomethingTogether:
        assert(activity != null);
        assert(personName != null);
        return activityTitle(locals, activity!, personName!);
      case PeopleMemoryType.spotlight:
        if (personName == null) {
          return locals.spotlightOnYourself;
        } else if (newAge == null) {
          return locals.spotlightOnThem(name: personName!);
        } else {
          if (isBirthday!) {
            return locals.personIsAge(name: personName!, age: newAge!);
          } else {
            return locals.personTurningAge(name: personName!, age: newAge!);
          }
        }
      case PeopleMemoryType.lastTimeYouSawThem:
        return locals.throwbackWithThem(name: personName!);
    }
  }
}
