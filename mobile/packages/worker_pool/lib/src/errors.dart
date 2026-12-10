class WorkerPoolException implements Exception {
  final String message;

  WorkerPoolException(this.message);

  @override
  String toString() => message;
}

class WorkerException extends WorkerPoolException {
  final String? errorType;
  final String? taskName;

  WorkerException(super.message, {this.errorType, this.taskName});

  @override
  String toString() {
    if (errorType == null || message.startsWith(errorType!)) {
      return message;
    }
    return '$errorType: $message';
  }
}

class WorkerCancelledException extends WorkerPoolException {
  WorkerCancelledException(super.message);
}
