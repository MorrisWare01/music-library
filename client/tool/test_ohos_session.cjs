// Native bridge lifecycle tests with mocked HarmonyOS APIs (not device tests).
// Run with DevEco's Node; TYPESCRIPT_PATH may override the bundled compiler.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(process.env.TYPESCRIPT_PATH ||
  '/Applications/DevEco-Studio.app/Contents/tools/hvigor/hvigor/node_modules/typescript');
const source = fs.readFileSync(path.join(__dirname,
  '../ohos/entry/src/main/ets/session/MusicSessionPlugin.ets'), 'utf8');
const compiled = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;

function fixture() {
  const events = [];
  const context = { ability: true };
  let failStart = false;
  let failStop = false;
  let failMetadata = false;
  let startGate;
  const callbacks = new Map();
  const session = {
    on: (kind, fn) => callbacks.set(kind, fn),
    setLaunchAbility: async () => {},
    activate: async () => events.push('activate'),
    setAVMetadata: async () => {
      if (failMetadata) throw new Error('metadata failed');
      events.push('metadata');
    },
    setAVPlaybackState: async () => events.push('state'),
    deactivate: async () => events.push('deactivate'),
    destroy: async () => events.push('destroy'),
  };
  class Channel {
    setMethodCallHandler() {}
    invokeMethod(kind, args) { events.push([kind, args.get('kind')]); }
  }
  const background = {
    BackgroundMode: { AUDIO_PLAYBACK: 2 },
    startBackgroundRunning: async (ctx, mode) => {
      assert.equal(ctx, context);
      assert.equal(mode, 2);
      events.push('start');
      if (startGate) await startGate;
      if (failStart) throw new Error('start denied');
    },
    stopBackgroundRunning: async (ctx) => {
      assert.equal(ctx, context);
      events.push('stop');
      if (failStop) throw new Error('stop failed');
    }
  };
  const dependencies = {
    '@ohos.multimedia.avsession': {
      createAVSession: async () => session,
      PlaybackState: { PLAYBACK_STATE_PLAY: 2, PLAYBACK_STATE_PAUSE: 3, PLAYBACK_STATE_BUFFERING: 11 }
    },
    '@ohos.app.ability.wantAgent': {
      getWantAgent: async () => ({}), OperationType: { START_ABILITY: 1 },
      WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 }
    },
    '@ohos.systemDateTime': { getUptime: () => 123, TimeType: { STARTUP: 0 } },
    '@ohos.bundle.bundleManager': { getBundleInfoForSelfSync: () => ({ name: 'test.music' }) },
    '@ohos.resourceschedule.backgroundTaskManager': background,
  };
  const exports = {};
  vm.runInNewContext(compiled, {
    exports, console: { info() {}, error() {} },
    require(name) {
      if (name.endsWith('/MethodChannel')) return { default: Channel };
      assert.ok(dependencies[name], name);
      return { default: dependencies[name] };
    }
  });
  const plugin = new exports.default(context);
  plugin.onAttachedToEngine({ getBinaryMessenger() {} });
  const send = (method, args = {}) => new Promise((resolve, reject) => {
    plugin.onMethodCall({ method, argument: key => args[key] }, {
      success: resolve, error: (_code, message) => reject(new Error(message)),
      notImplemented: () => reject(new Error('not implemented'))
    });
  });
  const publish = (keepAlive, extra = {}) => send('publish', {
    id: 'track', title: 'Song', positionMs: 0,
    playing: keepAlive, keepAlive, ...extra
  });
  return { plugin, events, callbacks, send, publish,
    failStart: value => { failStart = value; },
    failStop: value => { failStop = value; },
    failMetadata: value => { failMetadata = value; },
    gateStart: promise => { startGate = promise; }
  };
}

test('start after AVSession state; retain across buffering and next track; pause releases only task', async () => {
  const f = fixture();
  await f.publish(false);
  assert.ok(!f.events.includes('start'));
  await f.publish(true);
  assert.ok(f.events.indexOf('state') < f.events.indexOf('start'));
  await f.publish(true, { loading: true, playing: false });
  await f.publish(true, { id: 'next' });
  assert.equal(f.events.filter(e => e === 'start').length, 1);
  assert.ok(!f.events.includes('stop'));
  await f.publish(false);
  assert.equal(f.events.filter(e => e === 'stop').length, 1);
  assert.ok(!f.events.includes('destroy'));
  await f.send('clear');
  assert.equal(f.events.at(-1), 'destroy');
});

test('failed start is reported and next snapshot can retry', async () => {
  const f = fixture();
  f.failStart(true);
  await assert.rejects(f.publish(true), /start denied/);
  f.failStart(false);
  await f.publish(true);
  assert.equal(f.events.filter(e => e === 'start').length, 2);
  await f.send('clear');
  assert.deepEqual(f.events.slice(-3), ['stop', 'deactivate', 'destroy']);
});

test('failed stop remains retryable and clear still destroys session', async () => {
  const f = fixture();
  await f.publish(true);
  f.failStop(true);
  await assert.rejects(f.send('clear'), /stop failed/);
  assert.equal(f.events.at(-1), 'destroy');
  f.failStop(false);
  await f.send('clear');
  assert.equal(f.events.at(-1), 'stop');
});

test('pause releases task even if metadata fails', async () => {
  const f = fixture();
  await f.publish(true);
  f.failMetadata(true);
  await assert.rejects(f.publish(false), /metadata failed/);
  assert.equal(f.events.at(-1), 'stop');
});

test('detach during in-flight start waits then releases using original ability context', async () => {
  const f = fixture();
  let unblock;
  f.gateStart(new Promise(resolve => { unblock = resolve; }));
  const publishing = f.publish(true);
  while (!f.events.includes('start')) await new Promise(resolve => setImmediate(resolve));
  f.plugin.onDetachedFromEngine({});
  unblock();
  await publishing;
  await f.plugin.pending;
  assert.deepEqual(f.events.slice(-3), ['stop', 'deactivate', 'destroy']);
  await f.publish(true);
  assert.equal(f.events.filter(e => e === 'start').length, 1);
});

test('system commands return to Dart without controlling audio locally', async () => {
  const f = fixture();
  await f.publish(false);
  for (const kind of ['play', 'pause', 'playNext', 'playPrevious', 'stop']) f.callbacks.get(kind)();
  assert.deepEqual(f.events.filter(Array.isArray).map(e => e[1]),
    ['play', 'pause', 'next', 'previous', 'pause']);
  assert.ok(!f.events.includes('start'));
});
