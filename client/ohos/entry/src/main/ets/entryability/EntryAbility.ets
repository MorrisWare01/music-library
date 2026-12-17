
import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import MusicSessionPlugin from '../session/MusicSessionPlugin';
import MusicDownloadPlugin from '../downloads/MusicDownloadPlugin';

export default class EntryAbility extends FlutterAbility {
  configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    GeneratedPluginRegistrant.registerWith(flutterEngine)
    flutterEngine.getPlugins()?.add(new MusicSessionPlugin(this.context))
    flutterEngine.getPlugins()?.add(new MusicDownloadPlugin(this.context))
  }
}
