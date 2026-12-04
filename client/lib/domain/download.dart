sealed class DownloadStatus {
  const DownloadStatus();
}

final class DownloadRunning extends DownloadStatus {
  final int received;
  final int? total;
  const DownloadRunning(this.received, this.total);
}

final class DownloadPaused extends DownloadStatus {
  final int received;
  final int? total;
  const DownloadPaused(this.received, this.total);
}

final class DownloadDone extends DownloadStatus {
  const DownloadDone();
}

final class DownloadFailed extends DownloadStatus {
  const DownloadFailed();
}

double? downloadProgress(DownloadStatus? status) {
  return switch (status) {
    DownloadRunning(:final received, :final total) => _ratio(received, total),
    DownloadPaused(:final received, :final total) => _ratio(received, total),
    DownloadDone() => 1,
    _ => null,
  };
}

double? _ratio(int received, int? total) {
  if (total == null || total <= 0) {
    return null;
  }
  return (received / total).clamp(0.0, 1.0);
}

String downloadStatusLabel(DownloadStatus? status) {
  switch (status) {
    case null:
      return '等待下载';
    case DownloadRunning(:final received, :final total):
      return _progressLabel('下载中', received, total);
    case DownloadPaused(:final received, :final total):
      return _progressLabel('已暂停', received, total);
    case DownloadDone():
      return '已完成';
    case DownloadFailed():
      return '下载失败';
  }
}

String downloadButtonLabel(DownloadStatus? status) {
  switch (status) {
    case null:
      return '下载';
    case DownloadRunning():
      return downloadStatusLabel(status);
    case DownloadPaused():
      return '继续下载';
    case DownloadDone():
      return '已下载';
    case DownloadFailed():
      return '下载失败';
  }
}

String _progressLabel(String prefix, int received, int? total) {
  if (total == null || total <= 0) {
    return prefix;
  }
  final pct = ((received * 100) / total).floor().clamp(0, 100);
  return '$prefix $pct%';
}

String formatByteCount(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}