enum FaceDirection { left, right, straight }

extension FaceDirectionExtension on FaceDirection {
  String toDirectionString() {
    switch (this) {
      case FaceDirection.left:
        return 'Left';
      case FaceDirection.right:
        return 'Right';
      case FaceDirection.straight:
        return 'Straight';
    }
  }
}

abstract class Detection {
  final double score;

  Detection({required this.score});

  const Detection.empty() : score = 0;

  double get width;
  double get height;

  @override
  String toString();
}

class FaceDetectionRelative extends Detection {
  final List<double> box;
  final List<List<double>> allKeypoints;

  double get xMinBox => box[0];
  double get yMinBox => box[1];
  double get xMaxBox => box[2];
  double get yMaxBox => box[3];

  List<double> get leftEye => allKeypoints[0];
  List<double> get rightEye => allKeypoints[1];
  List<double> get nose => allKeypoints[2];
  List<double> get leftMouth => allKeypoints[3];
  List<double> get rightMouth => allKeypoints[4];

  FaceDetectionRelative({
    required super.score,
    required List<double> box,
    required List<List<double>> allKeypoints,
  }) : assert(
         box.every((e) => e >= -0.1 && e <= 1.1),
         "Bounding box values must be in the range [0, 1], with only a small margin of error allowed.",
       ),
       assert(
         allKeypoints.every(
           (sublist) => sublist.every((e) => e >= -0.1 && e <= 1.1),
         ),
         "All keypoints must be in the range [0, 1], with only a small margin of error allowed.",
       ),
       box = List<double>.from(box.map((e) => e.clamp(0.0, 1.0))),
       allKeypoints = allKeypoints
           .map(
             (sublist) =>
                 List<double>.from(sublist.map((e) => e.clamp(0.0, 1.0))),
           )
           .toList();

  @override
  String toString() {
    return 'FaceDetectionRelative( with relative coordinates: \n score: $score \n Box: xMinBox: $xMinBox, yMinBox: $yMinBox, xMaxBox: $xMaxBox, yMaxBox: $yMaxBox, \n Keypoints: leftEye: $leftEye, rightEye: $rightEye, nose: $nose, leftMouth: $leftMouth, rightMouth: $rightMouth \n )';
  }

  Map<String, dynamic> toJson() {
    return {'score': score, 'box': box, 'allKeypoints': allKeypoints};
  }

  factory FaceDetectionRelative.fromJson(Map<String, dynamic> json) {
    return FaceDetectionRelative(
      score: (json['score'] as num).toDouble(),
      box: List<double>.from(json['box']),
      allKeypoints: (json['allKeypoints'] as List)
          .map((item) => List<double>.from(item))
          .toList(),
    );
  }

  @override
  double get width => xMaxBox - xMinBox;

  @override
  double get height => yMaxBox - yMinBox;
}
