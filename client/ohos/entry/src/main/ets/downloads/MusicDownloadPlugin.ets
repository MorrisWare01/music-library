import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import bundleManager from '@ohos.bundle.bundleManager';
import { common } from '@kit.AbilityKit';
import { FlutterPlugin, FlutterPluginBinding } from '@ohos/flutter_ohos/src/main/ets/embedding/engine/plugins/FlutterPlugin';
import MethodChannel, { MethodCallHandler, MethodResult } from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodChannel';
import MethodCall from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodCall';

interface DownloadEntry {
  relativePath: string;
  uri: string;
  path: string;
  location: string;
}

// API 12 DOWNLOAD grants persistent access to Download/<bundle> without a
// picker UI. Never use newer picker options or infer a URI by stripping file://.
export default class MusicDownloadPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private pending: Promise<void> = Promise.resolve();
  private rootUri: string = '';
  private readonly pendingSuffix: string = '.music-download-pending';
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) { this.context = context; }

  getUniqueClassName(): string { return 'MusicDownloadPlugin'; }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'app.music/harmony_downloads');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'scan' && call.method !== 'publish' && call.method !== 'delete') {
      result.notImplemented();
      return;
    }
    // Serializes scans, deletes and publication, including cleanup after errors.
    this.pending = this.pending.then(async () => {
      await this.ensureRoot();
      if (call.method === 'scan') {
        const entries = this.scan();
        // StandardMessageCodec supports Maps, not arbitrary ArkTS objects.
        result.success(entries.map((entry: DownloadEntry) => this.encode(entry)));
      } else {
        const key = call.argument('relativePath') as string;
        this.segments(key);
        if (call.method === 'publish') {
          const temp = call.argument('tempPath') as string;
          result.success(this.encode(await this.publish(key, temp)));
        } else {
          this.remove(key);
          result.success(true);
        }
      }
    }).catch((_error: Error) => {
      // Do not log URLs, user filenames or device paths.
      result.error('public_download', '无法保存或读取公共下载文件，请检查空间和文件访问权限；同名文件不会被覆盖。', null);
    });
  }

  private encode(entry: DownloadEntry): Map<string, string> {
    const encoded = new Map<string, string>();
    encoded.set('relativePath', entry.relativePath);
    encoded.set('uri', entry.uri);
    encoded.set('path', entry.path);
    encoded.set('location', entry.location);
    return encoded;
  }

  private segments(key: string): string[] {
    if (typeof key !== 'string' || key.length === 0 || key.indexOf('\\') >= 0 || key.indexOf('\0') >= 0) {
      throw new Error('Invalid download key');
    }
    const parts = key.split('/');
    if (parts.some((part: string) => part.length === 0 || part === '.' || part === '..' ||
      part.endsWith(this.pendingSuffix))) throw new Error('Invalid download key');
    return parts;
  }

  private async ensureRoot(): Promise<void> {
    if (this.rootUri.length > 0) return;
    const options = new picker.DocumentSaveOptions();
    options.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const roots = await new picker.DocumentViewPicker(this.context).save(options);
    if (roots.length !== 1 || !roots[0].startsWith('file://')) throw new Error('No download directory');
    const root = roots[0].replace(/\/$/, '') + '/' + encodeURIComponent('音乐库');
    const path = new fileUri.FileUri(root).path;
    if (!fs.accessSync(path)) fs.mkdirSync(path, true);
    this.rootUri = root;
  }

  private entry(key: string): DownloadEntry {
    const parts = this.segments(key);
    const uri = this.rootUri + '/' + parts.map((part: string) => encodeURIComponent(part)).join('/');
    return {
      relativePath: key, uri: uri, path: new fileUri.FileUri(uri).path,
      location: '文件管理 → 下载 / ' + bundleManager.getBundleInfoForSelfSync(0).name + '/音乐库/' + key
    };
  }

  private verify(entry: DownloadEntry): void {
    // Verify BOTH persistent document URI and the path handed to Dart/mpv.
    const document = fs.openSync(entry.uri, fs.OpenMode.READ_ONLY);
    try {
      if (!fs.statSync(document.fd).isFile()) throw new Error('Not a file');
    } finally { fs.closeSync(document); }
    const readable = fs.openSync(entry.path, fs.OpenMode.READ_ONLY);
    fs.closeSync(readable);
  }

  private scan(): DownloadEntry[] {
    const root = new fileUri.FileUri(this.rootUri).path;
    const entries: DownloadEntry[] = [];
    const keys = fs.listFileSync(root, { recursion: true, listNum: 0 });
    for (const listed of keys) {
      // API 11 recursive listFileSync returns relative names starting with '/'.
      const key = listed.startsWith('/') ? listed.substring(1) : listed;
      if (key.endsWith(this.pendingSuffix)) continue;
      try {
        const entry = this.entry(key);
        if (!fs.statSync(entry.path).isFile()) continue;
        this.verify(entry);
        entries.push(entry);
      } catch (_) {
        // A removed/revoked individual document must not hide other downloads.
      }
    }
    return entries;
  }

  private async publish(key: string, temp: string): Promise<DownloadEntry> {
    // A caller can only publish a file from this application's private staging.
    const stagingRoot = this.context.filesDir + '/';
    if (typeof temp !== 'string' || !temp.startsWith(stagingRoot) ||
      temp.split('/').some((part: string) => part === '..')) throw new Error('Invalid staging file');
    const entry = this.entry(key);
    const parent = entry.path.substring(0, entry.path.lastIndexOf('/'));
    if (!fs.accessSync(parent)) fs.mkdirSync(parent, true);
    const staging = entry.path + this.pendingSuffix;
    // Copy into a reserved suffix first. A crash leaves only an ignored staging
    // file; the original private partial remains available until Dart commits.
    if (fs.accessSync(staging)) fs.unlinkSync(staging);
    if (fs.accessSync(entry.path)) throw new Error('Download name already exists');
    try {
      await fs.copyFile(temp, staging);
      const output = fs.openSync(staging, fs.OpenMode.READ_WRITE);
      try {
        fs.fsyncSync(output.fd);
        if (fs.statSync(temp).size !== fs.statSync(output.fd).size) throw new Error('Incomplete publication');
      } finally { fs.closeSync(output); }
      // API 10 moveFileSync mode 1 rejects a collision, including one created
      // while copyFile was in flight. copyFile itself only supports overwrite.
      fs.moveFileSync(staging, entry.path, 1);
      try {
        this.verify(entry);
      } catch (_) {
        fs.unlinkSync(entry.path);
        throw new Error('Public download is not readable');
      }
      return entry;
    } catch (_) {
      if (fs.accessSync(staging)) fs.unlinkSync(staging);
      throw new Error('Public download publication failed');
    }
  }

  private remove(key: string): void {
    const path = this.entry(key).path;
    if (fs.accessSync(path)) fs.unlinkSync(path);
    if (fs.accessSync(path + this.pendingSuffix)) fs.unlinkSync(path + this.pendingSuffix);
  }
}
