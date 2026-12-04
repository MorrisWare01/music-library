/// Callers pass structured measurements only, never URLs, tokens or raw errors.
typedef DiagnosticEvent = void Function(
  String event,
  Map<String, Object?> values,
);
