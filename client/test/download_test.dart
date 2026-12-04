import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/download.dart';

void main() {
  test('download progress uses byte totals', () {
    expect(
      downloadProgress(const DownloadRunning(50, 100)),
      closeTo(0.5, 0.001),
    );
    expect(downloadProgress(const DownloadPaused(25, 100)), closeTo(0.25, 0.001));
    expect(downloadProgress(const DownloadDone()), 1);
    expect(downloadProgress(const DownloadFailed()), isNull);
  });

  test('status labels include percent when known', () {
    expect(downloadStatusLabel(const DownloadRunning(40, 200)), '下载中 20%');
    expect(downloadStatusLabel(const DownloadPaused(75, 300)), '已暂停 25%');
  });
}