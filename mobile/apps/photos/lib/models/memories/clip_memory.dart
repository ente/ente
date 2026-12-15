import "package:ente_strings/ente_strings.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/memories/smart_memory.dart";

enum ClipMemoryType {
  sunrise,
  mountains,
  greenery,
  beach,
  city,
  moon,
  onTheRoad,
  food,
  pets,
  festivities,
  snowAdventures,
  waterfalls,
  wildlife,
  flowers,
  nightLights,
  architecture,
  autumnColors,
  desertDreams,
  stargazing,
  lakeside,
  rainyDays,
  sportsAction,
  streetArt,
  familyMoments,
  fireworks,
  historicSites,
  tropicalParadise,
  forestTrails,
  citySunsets,
  colorfulMarkets,
  cozyCafes,
  vintageVibes,
  aerialViews,
  artisticPortraits,
  streetFood,
  riverCruises,
  playfulKids,
  coastalCliffs,
  candidLaughter,
  groupSelfies,
  birthdayJoy,
  weddingMoments,
  goldenHourPortraits,
  concertNights,
  poolDays,
  picnicDays,
  campingMoments,
  babySmiles,
}

ClipMemoryType clipMemoryTypeFromString(String type) {
  switch (type) {
    case "sunrise":
      return ClipMemoryType.sunrise;
    case "mountains":
      return ClipMemoryType.mountains;
    case "greenery":
      return ClipMemoryType.greenery;
    case "beach":
      return ClipMemoryType.beach;
    case "city":
      return ClipMemoryType.city;
    case "moon":
      return ClipMemoryType.moon;
    case "onTheRoad":
      return ClipMemoryType.onTheRoad;
    case "food":
      return ClipMemoryType.food;
    case "pets":
      return ClipMemoryType.pets;
    case "festivities":
      return ClipMemoryType.festivities;
    case "snowAdventures":
      return ClipMemoryType.snowAdventures;
    case "waterfalls":
      return ClipMemoryType.waterfalls;
    case "wildlife":
      return ClipMemoryType.wildlife;
    case "flowers":
      return ClipMemoryType.flowers;
    case "nightLights":
      return ClipMemoryType.nightLights;
    case "architecture":
      return ClipMemoryType.architecture;
    case "autumnColors":
      return ClipMemoryType.autumnColors;
    case "desertDreams":
      return ClipMemoryType.desertDreams;
    case "stargazing":
      return ClipMemoryType.stargazing;
    case "lakeside":
      return ClipMemoryType.lakeside;
    case "rainyDays":
      return ClipMemoryType.rainyDays;
    case "sportsAction":
      return ClipMemoryType.sportsAction;
    case "streetArt":
      return ClipMemoryType.streetArt;
    case "familyMoments":
      return ClipMemoryType.familyMoments;
    case "fireworks":
      return ClipMemoryType.fireworks;
    case "historicSites":
      return ClipMemoryType.historicSites;
    case "tropicalParadise":
      return ClipMemoryType.tropicalParadise;
    case "forestTrails":
      return ClipMemoryType.forestTrails;
    case "citySunsets":
      return ClipMemoryType.citySunsets;
    case "colorfulMarkets":
      return ClipMemoryType.colorfulMarkets;
    case "cozyCafes":
      return ClipMemoryType.cozyCafes;
    case "vintageVibes":
      return ClipMemoryType.vintageVibes;
    case "aerialViews":
      return ClipMemoryType.aerialViews;
    case "artisticPortraits":
      return ClipMemoryType.artisticPortraits;
    case "streetFood":
      return ClipMemoryType.streetFood;
    case "riverCruises":
      return ClipMemoryType.riverCruises;
    case "playfulKids":
      return ClipMemoryType.playfulKids;
    case "coastalCliffs":
      return ClipMemoryType.coastalCliffs;
    case "candidLaughter":
      return ClipMemoryType.candidLaughter;
    case "groupSelfies":
      return ClipMemoryType.groupSelfies;
    case "birthdayJoy":
      return ClipMemoryType.birthdayJoy;
    case "weddingMoments":
      return ClipMemoryType.weddingMoments;
    case "goldenHourPortraits":
      return ClipMemoryType.goldenHourPortraits;
    case "concertNights":
      return ClipMemoryType.concertNights;
    case "poolDays":
      return ClipMemoryType.poolDays;
    case "picnicDays":
      return ClipMemoryType.picnicDays;
    case "campingMoments":
      return ClipMemoryType.campingMoments;
    case "babySmiles":
      return ClipMemoryType.babySmiles;
    default:
      throw ArgumentError("Invalid people memory type: $type");
  }
}

String clipTitle(StringsLocalizations locals, ClipMemoryType clipMemoryType) {
  switch (clipMemoryType) {
    case ClipMemoryType.sunrise:
      return locals.sunrise;
    case ClipMemoryType.mountains:
      return locals.mountains;
    case ClipMemoryType.greenery:
      return locals.greenery;
    case ClipMemoryType.beach:
      return locals.beach;
    case ClipMemoryType.city:
      return locals.city;
    case ClipMemoryType.moon:
      return locals.moon;
    case ClipMemoryType.onTheRoad:
      return locals.onTheRoad;
    case ClipMemoryType.food:
      return locals.food;
    case ClipMemoryType.pets:
      return locals.pets;
    case ClipMemoryType.festivities:
      return locals.festivities;
    case ClipMemoryType.snowAdventures:
      return locals.snowAdventures;
    case ClipMemoryType.waterfalls:
      return locals.waterfalls;
    case ClipMemoryType.wildlife:
      return locals.wildlife;
    case ClipMemoryType.flowers:
      return locals.flowers;
    case ClipMemoryType.nightLights:
      return locals.nightLights;
    case ClipMemoryType.architecture:
      return locals.architecture;
    case ClipMemoryType.autumnColors:
      return locals.autumnColors;
    case ClipMemoryType.desertDreams:
      return locals.desertDreams;
    case ClipMemoryType.stargazing:
      return locals.stargazing;
    case ClipMemoryType.lakeside:
      return locals.lakeside;
    case ClipMemoryType.rainyDays:
      return locals.rainyDays;
    case ClipMemoryType.sportsAction:
      return locals.sportsAction;
    case ClipMemoryType.streetArt:
      return locals.streetArt;
    case ClipMemoryType.familyMoments:
      return locals.familyMoments;
    case ClipMemoryType.fireworks:
      return locals.fireworks;
    case ClipMemoryType.historicSites:
      return locals.historicSites;
    case ClipMemoryType.tropicalParadise:
      return locals.tropicalParadise;
    case ClipMemoryType.forestTrails:
      return locals.forestTrails;
    case ClipMemoryType.citySunsets:
      return locals.citySunsets;
    case ClipMemoryType.colorfulMarkets:
      return locals.colorfulMarkets;
    case ClipMemoryType.cozyCafes:
      return locals.cozyCafes;
    case ClipMemoryType.vintageVibes:
      return locals.vintageVibes;
    case ClipMemoryType.aerialViews:
      return locals.aerialViews;
    case ClipMemoryType.artisticPortraits:
      return locals.artisticPortraits;
    case ClipMemoryType.streetFood:
      return locals.streetFood;
    case ClipMemoryType.riverCruises:
      return locals.riverCruises;
    case ClipMemoryType.playfulKids:
      return locals.playfulKids;
    case ClipMemoryType.coastalCliffs:
      return locals.coastalCliffs;
    case ClipMemoryType.candidLaughter:
      return locals.candidLaughter;
    case ClipMemoryType.groupSelfies:
      return locals.groupSelfies;
    case ClipMemoryType.birthdayJoy:
      return locals.birthdayJoy;
    case ClipMemoryType.weddingMoments:
      return locals.weddingMoments;
    case ClipMemoryType.goldenHourPortraits:
      return locals.goldenHourPortraits;
    case ClipMemoryType.concertNights:
      return locals.concertNights;
    case ClipMemoryType.poolDays:
      return locals.poolDays;
    case ClipMemoryType.picnicDays:
      return locals.picnicDays;
    case ClipMemoryType.campingMoments:
      return locals.campingMoments;
    case ClipMemoryType.babySmiles:
      return locals.babySmiles;
  }
}

class ClipMemory extends SmartMemory {
  final ClipMemoryType clipMemoryType;

  ClipMemory(
    List<Memory> memories,
    int firstDateToShow,
    int lastDateToShow,
    this.clipMemoryType, {
    super.id,
  }) : super(memories, MemoryType.clip, '', firstDateToShow, lastDateToShow);

  @override
  String createTitle(StringsLocalizations locals, String languageCode) {
    return clipTitle(locals, clipMemoryType);
  }
}
