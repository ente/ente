enum WatchPhase {
  unavailable,
  setup,
  approval,
  pending,
  synced,
  retiring,
  disabled,
  failed,
  replacement,
  ambiguous,
}

enum WatchDevice { unsupported, none, missing, ready }

class WatchState {
  const WatchState({
    this.phase = WatchPhase.unavailable,
    this.device = WatchDevice.none,
    this.enrollmentID,
    this.requestID,
    this.vaultEpoch,
  });

  final WatchPhase phase;
  final WatchDevice device;
  final String? enrollmentID;
  final String? requestID;
  final String? vaultEpoch;

  bool get canPublish =>
      enrollmentID != null &&
      enrollmentID == requestID &&
      (phase == WatchPhase.pending || phase == WatchPhase.synced);

  bool get canDisable =>
      enrollmentID != null &&
      phase != WatchPhase.retiring &&
      phase != WatchPhase.disabled;
}

typedef OmittedAccount = ({String label, bool isHotp});
