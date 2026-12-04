import avSession from '@ohos.multimedia.avsession';
import wantAgent, { WantAgent } from '@ohos.app.ability.wantAgent';
import systemDateTime from '@ohos.systemDateTime';
import bundleManager from '@ohos.bundle.bundleManager';
import backgroundTaskManager from '@ohos.resourceschedule.backgroundTaskManager';
import { FlutterPlugin, FlutterPluginBinding } from '@ohos/flutter_ohos/src/main/ets/embedding/engine/plugins/FlutterPlugin';
import MethodChannel, { MethodCallHandler, MethodResult } from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodChannel';
import MethodCall from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodCall';

// This bridge publishes engine snapshots only. All transport commands return to
// the Dart coordinator and its serialized engine queue; it never plays audio.
export default class MusicSessionPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: Context | null = null;
  private session: avSession.AVSession | null = null;
  private pending: Promise<void> = Promise.resolve();
  private closed: boolean = false;
  private launchAgent: WantAgent | null = null;
  private backgroundRunning: boolean = false;

  constructor(context: Context) {
    this.context = context;
  }

  getUniqueClassName(): string {
    return 'MusicSessionPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.closed = false;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'app.music/session');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.closed = true;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.pending = this.pending.then(() => this.clear()).catch((error: Error) => {
      console.error(`MusicSession cleanup failed: ${error.message}`);
    }).then(() => {
      // Keep the ability context until the serialized task cleanup completes.
      this.context = null;
    });
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'requestPermission') {
      // Creating an ordinary local AVSession needs no notification permission.
      result.success(true);
      return;
    }
    if (call.method !== 'publish' && call.method !== 'clear') {
      result.notImplemented();
      return;
    }
    this.pending = this.pending.then(async () => {
      if (this.closed) {
        result.success(null);
        return;
      }
      if (call.method === 'clear') {
        await this.clear();
      } else {
        await this.publish(call);
      }
      result.success(null);
    }).catch((error: Error) => {
      console.error(`MusicSession ${call.method} failed: ${error.message}`);
      result.error('av_session', error.message, null);
    });
  }

  private command(kind: string, positionMs?: number): void {
    if (this.closed) return;
    const args = new Map<string, string | number>();
    args.set('kind', kind);
    if (positionMs !== undefined) args.set('positionMs', positionMs);
    this.channel?.invokeMethod('command', args);
  }

  private async ensureSession(): Promise<avSession.AVSession> {
    if (this.session !== null) return this.session;
    if (this.context === null) throw new Error('No application context');
    const session = await avSession.createAVSession(this.context, 'MusicLibrary', 'audio');
    // Store immediately so detach/failed setup can always release the session.
    this.session = session;
    try {
      session.on('play', () => this.command('play'));
      session.on('pause', () => this.command('pause'));
      session.on('stop', () => this.command('pause'));
      session.on('playNext', () => this.command('next'));
      session.on('playPrevious', () => this.command('previous'));
      session.on('seek', (time: number) => this.command('seek', Math.max(0, time)));
      const bundle = bundleManager.getBundleInfoForSelfSync(0);
      const launch = await wantAgent.getWantAgent({
        wants: [{ bundleName: bundle.name, abilityName: 'EntryAbility' }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      await session.setLaunchAbility(launch);
      this.launchAgent = launch;
      await session.activate();
      return session;
    } catch (error) {
      await this.clear();
      throw new Error(`AVSession setup failed: ${(error as Error).message}`);
    }
  }

  private async publish(call: MethodCall): Promise<void> {
    const session = await this.ensureSession();
    if (this.closed) {
      await this.clear();
      return;
    }
    const playing = call.argument('playing') === true;
    const loading = call.argument('loading') === true;
    // Use the engine's intent-aware flag, not a raw playing callback: buffering
    // and the short completed -> next-track hand-off must retain the task.
    const keepAlive = call.argument('keepAlive') === true;
    // Release immediately on explicit pause, even if the metadata update fails.
    if (!keepAlive) await this.updateBackground(false);
    const metadata: avSession.AVMetadata = {
      assetId: (call.argument('id') as string) ?? '',
      title: (call.argument('title') as string) ?? '音乐库',
      duration: Math.max(0, (call.argument('durationMs') as number) ?? 0)
    };
    await session.setAVMetadata(metadata);
    await session.setAVPlaybackState({
      state: loading ? avSession.PlaybackState.PLAYBACK_STATE_BUFFERING :
        (playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE),
      speed: playing && !loading ? 1 : 0,
      position: {
        elapsedTime: Math.max(0, (call.argument('positionMs') as number) ?? 0),
        updateTime: systemDateTime.getUptime(systemDateTime.TimeType.STARTUP, false)
      }
    });
    // Publish/activate AVSession before requesting audio background execution.
    // A failed start remains false and is returned as a platform error so the
    // Dart session can retry on the next snapshot instead of caching success.
    await this.updateBackground(keepAlive);
  }

  private async updateBackground(required: boolean): Promise<void> {
    if (required === this.backgroundRunning) return;
    const context = this.context;
    if (context === null) throw new Error('No ability context for background task');
    if (required) {
      if (this.closed) return;
      const agent = this.launchAgent;
      if (agent === null) throw new Error('No launch agent for background task');
      await backgroundTaskManager.startBackgroundRunning(
        context, backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
      this.backgroundRunning = true;
      console.info('MusicSession audio background task started');
    } else {
      // Do not mark it stopped until the OS confirms; a failed stop must remain
      // eligible for retry during the next pause/clear/detach.
      await backgroundTaskManager.stopBackgroundRunning(context);
      this.backgroundRunning = false;
      console.info('MusicSession audio background task stopped');
    }
  }

  private async clear(): Promise<void> {
    try {
      await this.updateBackground(false);
    } finally {
      const session = this.session;
      this.session = null;
      this.launchAgent = null;
      if (session !== null) {
        try {
          await session.deactivate();
        } finally {
          await session.destroy();
        }
      }
    }
  }
}
