import "dart:math";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/ml/face/face_with_embedding.dart";
import "package:photos/models/ml/face/person.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/face_clustering_service.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/machine_learning/ml_process_lock.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/viewer/people/face_thumbnail_squircle.dart";
import "package:photos/ui/viewer/people/file_face_widget.dart";

final _logger = Logger("ClusteringComparisonPage");

const _peopleTilePhotos = 10;
const _personMinimumFaces = 5;
const _tileMaxWidth = 130.0;
const _tileSpacing = 8.0;
const _tileCaptionSpacing = 4.0;

enum _Algorithm { today, graph }

class _Cluster {
  final List<String> faceIDs;
  final int photos;
  final Map<String, int> personCounts;

  _Cluster(this.faceIDs, this.photos, this.personCounts);

  late final int topCount = personCounts.values.fold(0, max);

  late final MapEntry<String, int>? majority = _soleTopPerson();

  MapEntry<String, int>? _soleTopPerson() {
    final top = personCounts.entries
        .where((entry) => entry.value == topCount)
        .toList();
    return top.length == 1 ? top.single : null;
  }

  bool get isTied => personCounts.isNotEmpty && majority == null;

  int get namedFaces =>
      personCounts.values.fold(0, (sum, count) => sum + count);

  bool get isMixed =>
      personCounts.values.where((count) => count >= 2).length >= 2;
}

class _Outcome {
  final List<_Cluster> clusters;
  final int elapsedMs;
  final int groupedFaces;
  final int peopleTiles;
  final int mixedClusters;
  final int misplacedNamedFaces;
  final int persons;
  final double tilesPerPerson;
  final double biggestShare;

  _Outcome({
    required this.clusters,
    required this.elapsedMs,
    required this.groupedFaces,
    required this.peopleTiles,
    required this.mixedClusters,
    required this.misplacedNamedFaces,
    required this.persons,
    required this.tilesPerPerson,
    required this.biggestShare,
  });

  factory _Outcome.of(
    rust.PreviewClusters preview,
    Map<String, String> personOfFace,
    Map<String, int> personFaces,
  ) {
    final clusters = <_Cluster>[];
    for (final faceIDs in preview.clusters) {
      if (faceIDs.length < 2) continue;
      final counts = <String, int>{};
      for (final faceID in faceIDs) {
        final personID = personOfFace[faceID];
        if (personID != null) counts[personID] = (counts[personID] ?? 0) + 1;
      }
      final photos = faceIDs.map(getFileIdFromFaceId<int>).toSet().length;
      clusters.add(_Cluster(faceIDs, photos, counts));
    }
    clusters.sort((a, b) {
      final bySize = b.faceIDs.length.compareTo(a.faceIDs.length);
      return bySize != 0 ? bySize : a.faceIDs.first.compareTo(b.faceIDs.first);
    });
    final tiles = clusters.where((c) => c.photos >= _peopleTilePhotos).toList();
    final countedPersons = personFaces.entries
        .where((entry) => entry.value >= _personMinimumFaces)
        .toList();
    var tileTotal = 0;
    var shareTotal = 0.0;
    for (final person in countedPersons) {
      tileTotal += tiles.where((c) => c.majority?.key == person.key).length;
      final biggest = clusters.fold(
        0,
        (best, c) => (c.personCounts[person.key] ?? 0) > best
            ? c.personCounts[person.key]!
            : best,
      );
      shareTotal += biggest / person.value;
    }
    return _Outcome(
      clusters: clusters,
      elapsedMs: preview.elapsedMs,
      groupedFaces: clusters.fold(0, (sum, c) => sum + c.faceIDs.length),
      peopleTiles: tiles.length,
      mixedClusters: clusters.where((c) => c.isMixed).length,
      misplacedNamedFaces: clusters.fold(
        0,
        (sum, c) => sum + c.namedFaces - c.topCount,
      ),
      persons: countedPersons.length,
      tilesPerPerson: countedPersons.isEmpty
          ? 0
          : tileTotal / countedPersons.length,
      biggestShare: countedPersons.isEmpty
          ? 0
          : shareTotal / countedPersons.length,
    );
  }
}

class _Comparison {
  final bool keptPersons;
  final int faces;
  final int graphBuildMs;
  final Map<String, String> personOfFace;
  final Map<String, PersonEntity> persons;
  final _Outcome today;
  final _Outcome graph;

  _Comparison({
    required this.keptPersons,
    required this.faces,
    required this.graphBuildMs,
    required this.personOfFace,
    required this.persons,
    required this.today,
    required this.graph,
  });

  _Outcome outcome(_Algorithm algorithm) =>
      algorithm == _Algorithm.today ? today : graph;

  String personName(String personID) {
    final person = persons[personID];
    if (person == null) return "Unknown person";
    if (person.data.isIgnored) return "Ignored";
    return person.data.name.isEmpty ? "Unnamed person" : person.data.name;
  }
}

class ClusteringComparisonPage extends StatefulWidget {
  const ClusteringComparisonPage({super.key});

  @override
  State<ClusteringComparisonPage> createState() =>
      _ClusteringComparisonPageState();
}

class _ClusteringComparisonPageState extends State<ClusteringComparisonPage> {
  bool _keepPersons = false;
  bool _running = false;
  String? _error;
  _Comparison? _comparison;
  _Algorithm _shown = _Algorithm.graph;
  Map<int, EnteFile> _files = {};

  Future<void> _run() async {
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      _Comparison? comparison;
      final attempt = await MlProcessLock.instance.tryRunExclusive(
        MlOperation.clustering,
        () async => comparison = await _compare(_keepPersons),
        background: false,
      );
      if (attempt != MlLockAttempt.ran) {
        _error = "ML is busy (${attempt.name}). Pause ML and try again.";
      } else if (comparison != null) {
        final covers = comparison!.today.clusters
            .followedBy(comparison!.graph.clusters)
            .map((c) => getFileIdFromFaceId<int>(c.faceIDs.first))
            .toSet()
            .toList();
        _files = await FilesDB.instance.getFileIDToFileFromIDs(covers);
        _comparison = comparison;
      }
    } catch (e, s) {
      _logger.severe("Clustering comparison failed", e, s);
      _error = e.toString();
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  static Future<_Comparison> _compare(bool keepPersons) async {
    final store = await MLDataDB.instance.store;
    final creationTimes = await FilesDB.instance.getFileIDToCreationTime();
    final persons = await PersonService.instance.getPersonsMap();
    final preview = await store.previewFaceClustering(
      fileCreationTimes: creationTimes,
      keepPersons: keepPersons,
      distanceThreshold: FaceClusteringService.defaultDistanceThreshold,
    );
    final previewFaces = preview.linear.clusters.expand((c) => c).toSet();
    final personFaces = <String, int>{};
    for (final entry in preview.personOfFace.entries) {
      if (previewFaces.contains(entry.key)) {
        personFaces[entry.value] = (personFaces[entry.value] ?? 0) + 1;
      }
    }
    final comparison = _Comparison(
      keptPersons: keepPersons,
      faces: preview.faces,
      graphBuildMs: preview.graphBuildMs,
      personOfFace: preview.personOfFace,
      persons: persons,
      today: _Outcome.of(preview.linear, preview.personOfFace, personFaces),
      graph: _Outcome.of(preview.graph, preview.personOfFace, personFaces),
    );
    _logger.info(
      "Compared clustering of ${preview.faces} faces (keep persons: $keepPersons): "
      "today ${comparison.today.clusters.length} clusters in ${preview.linear.elapsedMs} ms, "
      "graph ${comparison.graph.clusters.length} clusters in ${preview.graph.elapsedMs} ms "
      "after a ${preview.graphBuildMs} ms graph build",
    );
    return comparison;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    final textTheme = getEnteTextTheme(context);
    final comparison = _comparison;
    return Scaffold(
      backgroundColor: colorScheme.backgroundColour,
      appBar: AppBar(
        backgroundColor: colorScheme.backgroundColour,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text("Compare clustering", style: textTheme.largeBold),
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _controls(context)),
          if (_error != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _error!,
                  style: textTheme.small.copyWith(
                    color: colorScheme.warning500,
                  ),
                ),
              ),
            ),
          if (comparison != null) ...[
            SliverToBoxAdapter(child: _summary(context, comparison)),
            SliverToBoxAdapter(child: _algorithmPicker(context)),
            _gallery(context, comparison, comparison.outcome(_shown)),
          ],
        ],
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final textTheme = getEnteTextTheme(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            "Clusters every face in memory with today's algorithm and the new "
            "graph algorithm. No clusters are saved. The face index is built "
            "if needed and kept up to date afterwards.",
            style: textTheme.smallMuted,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text("Keep persons fixed", style: textTheme.body),
            subtitle: Text(
              "Leave faces of persons out and regroup only the rest",
              style: textTheme.miniMuted,
            ),
            value: _keepPersons,
            onChanged: _running
                ? null
                : (value) => setState(() => _keepPersons = value),
          ),
          FilledButton(
            onPressed: _running ? null : _run,
            child: _running
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text("Run comparison"),
          ),
        ],
      ),
    );
  }

  Widget _summary(BuildContext context, _Comparison comparison) {
    final textTheme = getEnteTextTheme(context);
    final colorScheme = getEnteColorScheme(context);
    final today = comparison.today;
    final graph = comparison.graph;
    final labelled = !comparison.keptPersons && today.persons > 0;
    String percent(double value) => "${(value * 100).toStringAsFixed(0)}%";
    final rows = <(String, String, String)>[
      (
        "Time",
        "${today.elapsedMs} ms",
        "${comparison.graphBuildMs} + ${graph.elapsedMs} ms",
      ),
      (
        "Clusters (2+ faces)",
        "${today.clusters.length}",
        "${graph.clusters.length}",
      ),
      (
        "People tiles (10+ photos)",
        "${today.peopleTiles}",
        "${graph.peopleTiles}",
      ),
      ("Faces in clusters", "${today.groupedFaces}", "${graph.groupedFaces}"),
      (
        "Faces left alone",
        "${comparison.faces - today.groupedFaces}",
        "${comparison.faces - graph.groupedFaces}",
      ),
      if (labelled) ...[
        (
          "Clusters mixing persons (2+ faces each)",
          "${today.mixedClusters}",
          "${graph.mixedClusters}",
        ),
        (
          "Faces of another person",
          "${today.misplacedNamedFaces}",
          "${graph.misplacedNamedFaces}",
        ),
        (
          "Tiles per person (${today.persons})",
          today.tilesPerPerson.toStringAsFixed(1),
          graph.tilesPerPerson.toStringAsFixed(1),
        ),
        (
          "Person share in biggest",
          percent(today.biggestShare),
          percent(graph.biggestShare),
        ),
      ],
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colorScheme.fillFaint,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "${comparison.faces} faces"
              "${comparison.keptPersons ? ", persons kept fixed" : ", from scratch"}",
              style: textTheme.bodyBold,
            ),
            const SizedBox(height: 8),
            Table(
              columnWidths: const {
                0: FlexColumnWidth(2.2),
                1: FlexColumnWidth(),
                2: FlexColumnWidth(),
              },
              children: [
                TableRow(
                  children: [
                    const SizedBox.shrink(),
                    Text("Today", style: textTheme.smallBold),
                    Text("New", style: textTheme.smallBold),
                  ],
                ),
                for (final (label, todayValue, graphValue) in rows)
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Text(label, style: textTheme.smallMuted),
                      ),
                      Text(todayValue, style: textTheme.small),
                      Text(graphValue, style: textTheme.small),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _algorithmPicker(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: SegmentedButton<_Algorithm>(
        segments: const [
          ButtonSegment(value: _Algorithm.today, label: Text("Today")),
          ButtonSegment(value: _Algorithm.graph, label: Text("New")),
        ],
        selected: {_shown},
        onSelectionChanged: (selection) =>
            setState(() => _shown = selection.first),
      ),
    );
  }

  Widget _gallery(
    BuildContext context,
    _Comparison comparison,
    _Outcome outcome,
  ) {
    final textTheme = getEnteTextTheme(context);
    final textScaler = MediaQuery.textScalerOf(context);
    double lineHeight(TextStyle style) =>
        textScaler.scale(style.fontSize ?? 14) * (style.height ?? 1);
    final captionHeight =
        (_tileCaptionSpacing +
                lineHeight(textTheme.smallBold) +
                lineHeight(textTheme.miniMuted))
            .ceilToDouble();
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.crossAxisExtent;
          final columns = max(
            1,
            (width / (_tileMaxWidth + _tileSpacing)).ceil(),
          );
          final tileWidth = (width - _tileSpacing * (columns - 1)) / columns;
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: _tileSpacing,
              crossAxisSpacing: _tileSpacing,
              mainAxisExtent: tileWidth + captionHeight,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) => _ClusterTile(
                key: ValueKey("${_shown.name}:$index"),
                cluster: outcome.clusters[index],
                comparison: comparison,
                file:
                    _files[getFileIdFromFaceId<int>(
                      outcome.clusters[index].faceIDs.first,
                    )],
              ),
              childCount: outcome.clusters.length,
            ),
          );
        },
      ),
    );
  }
}

class _ClusterTile extends StatelessWidget {
  final _Cluster cluster;
  final _Comparison comparison;
  final EnteFile? file;

  const _ClusterTile({
    required this.cluster,
    required this.comparison,
    required this.file,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = getEnteTextTheme(context);
    final colorScheme = getEnteColorScheme(context);
    final majority = cluster.majority;
    final title = majority == null
        ? (cluster.isTied ? "Tied" : "Unnamed")
        : "${comparison.personName(majority.key)} "
              "${(majority.value * 100 / cluster.namedFaces).round()}%";
    return GestureDetector(
      onTap: () => routeToPage(
        context,
        _ClusterFacesPage(cluster: cluster, comparison: comparison),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: _FaceCrop(
              key: ValueKey(cluster.faceIDs.first),
              faceID: cluster.faceIDs.first,
              file: file,
            ),
          ),
          const SizedBox(height: _tileCaptionSpacing),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: cluster.isMixed
                ? textTheme.smallBold.copyWith(color: colorScheme.warning500)
                : textTheme.smallBold,
          ),
          Text(
            "${cluster.faceIDs.length} faces · ${cluster.photos} photos",
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.miniMuted,
          ),
        ],
      ),
    );
  }
}

class _ClusterFacesPage extends StatefulWidget {
  final _Cluster cluster;
  final _Comparison comparison;

  const _ClusterFacesPage({required this.cluster, required this.comparison});

  @override
  State<_ClusterFacesPage> createState() => _ClusterFacesPageState();
}

class _ClusterFacesPageState extends State<_ClusterFacesPage> {
  late final Future<Map<int, EnteFile>> _files = FilesDB.instance
      .getFileIDToFileFromIDs(
        widget.cluster.faceIDs.map(getFileIdFromFaceId<int>).toSet().toList(),
      );

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    final textTheme = getEnteTextTheme(context);
    final majority = widget.cluster.majority?.key;
    final names = widget.cluster.personCounts.entries
        .map(
          (entry) =>
              "${widget.comparison.personName(entry.key)}: ${entry.value}",
        )
        .join(", ");
    return Scaffold(
      backgroundColor: colorScheme.backgroundColour,
      appBar: AppBar(
        backgroundColor: colorScheme.backgroundColour,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(
          "${widget.cluster.faceIDs.length} faces",
          style: textTheme.largeBold,
        ),
      ),
      body: FutureBuilder<Map<int, EnteFile>>(
        future: _files,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Text(
                "Could not load the photos of this cluster",
                style: textTheme.small.copyWith(color: colorScheme.warning500),
              ),
            );
          }
          final files = snapshot.data;
          if (files == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(
                    names.isEmpty ? "No faces of persons" : names,
                    style: textTheme.smallMuted,
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 90,
                    mainAxisSpacing: 6,
                    crossAxisSpacing: 6,
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final faceID = widget.cluster.faceIDs[index];
                    final person = widget.comparison.personOfFace[faceID];
                    final belongsElsewhere =
                        person != null &&
                        majority != null &&
                        person != majority;
                    return Container(
                      key: ValueKey(faceID),
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: belongsElsewhere
                            ? colorScheme.warning500
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: _FaceCrop(
                        faceID: faceID,
                        file: files[getFileIdFromFaceId<int>(faceID)],
                      ),
                    );
                  }, childCount: widget.cluster.faceIDs.length),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FaceCrop extends StatefulWidget {
  final String faceID;
  final EnteFile? file;

  const _FaceCrop({required this.faceID, required this.file, super.key});

  @override
  State<_FaceCrop> createState() => _FaceCropState();
}

class _FaceCropState extends State<_FaceCrop> {
  late final Future<FaceWithoutEmbedding?> _face = _load();

  Future<FaceWithoutEmbedding?> _load() async {
    final faces = await MLDataDB.instance.getFacesForGivenFileID(
      getFileIdFromFaceId<int>(widget.faceID),
    );
    return faces?.where((face) => face.faceID == widget.faceID).firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    final file = widget.file;
    return FaceThumbnailSquircleClip(
      child: ColoredBox(
        color: colorScheme.fillFaint,
        child: file == null
            ? const SizedBox.expand()
            : FutureBuilder<FaceWithoutEmbedding?>(
                future: _face,
                builder: (context, snapshot) {
                  final face = snapshot.data;
                  if (face == null) return const SizedBox.expand();
                  return FileFaceWidget(
                    file,
                    face: face,
                    useFullFile: false,
                    thumbnailFallback: true,
                  );
                },
              ),
      ),
    );
  }
}
