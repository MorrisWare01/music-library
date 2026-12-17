'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(process.env.TYPESCRIPT_PATH ||
  '/Applications/DevEco-Studio.app/Contents/tools/hvigor/hvigor/node_modules/typescript');
const source = fs.readFileSync(path.join(__dirname,
  '../ohos/entry/src/main/ets/downloads/MusicDownloadPlugin.ets'), 'utf8');
const compiled = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 },
  reportDiagnostics: true,
});
assert.deepEqual(compiled.diagnostics, []);

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'harmony-public-download-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const privateRoot = path.join(root, 'private');
  const downloadRoot = path.join(root, 'Download', 'com.morrisware.music');
  fs.mkdirSync(privateRoot, { recursive: true });
  fs.mkdirSync(downloadRoot, { recursive: true });
  const state = { failCopy: false, denyUri: false, denyPicker: false, copying: null, uris: [] };
  const local = value => typeof value === 'string' && value.startsWith('file://')
    ? decodeURIComponent(new URL(value).pathname) : value;
  const io = {
    // Deliberately only expose API 17's documented open flags (no EXCL).
    OpenMode: { READ_ONLY: 0, READ_WRITE: 2 },
    accessSync: value => fs.existsSync(local(value)),
    mkdirSync: (value, recursive) => fs.mkdirSync(local(value), { recursive }),
    openSync: (value, mode) => {
      if (typeof value === 'string' && value.startsWith('file://')) {
        state.uris.push(value);
        if (state.denyUri) throw Error('URI permission denied');
      }
      return { fd: fs.openSync(local(value), mode) };
    },
    closeSync: file => fs.closeSync(file.fd),
    statSync: value => typeof value === 'number' ? fs.fstatSync(value) : fs.statSync(local(value)),
    fsyncSync: fd => fs.fsyncSync(fd),
    unlinkSync: value => fs.unlinkSync(local(value)),
    copyFile: async (from, to) => {
      if (state.copying) await state.copying(from, to);
      if (state.failCopy) {
        fs.writeFileSync(to, 'incomplete');
        throw Error('disk full');
      }
      await fs.promises.copyFile(from, to);
    },
    moveFileSync: (from, to, mode) => {
      assert.equal(mode, 1, 'publication must reject collisions');
      // Emulate the SDK's no-overwrite move contract on the host filesystem.
      fs.linkSync(from, to);
      fs.unlinkSync(from);
    },
    listFileSync: (base, options) => {
      assert.equal(options.recursion, true);
      const out = [];
      function walk(dir) {
        for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
          const full = path.join(dir, entry.name);
          out.push('/' + path.relative(base, full));
          if (entry.isDirectory()) walk(full);
        }
      }
      walk(base);
      return out;
    },
  };
  const kit = {
    fileIo: io,
    fileUri: { FileUri: class { constructor(uri) { this.path = local(uri); } } },
    picker: {
      DocumentSaveOptions: class {},
      DocumentPickerMode: { DOWNLOAD: 1 },
      DocumentViewPicker: class {
        constructor(context) { assert.equal(context.filesDir, privateRoot); }
        async save(options) {
          assert.deepEqual(Object.keys(options), ['pickerMode']);
          assert.equal(options.pickerMode, 1);
          if (state.denyPicker) throw Error('picker denied');
          return ['file://docs' + downloadRoot.split('/').map(encodeURIComponent).join('/')];
        }
      },
    },
  };
  const dependencies = {
    '@kit.CoreFileKit': kit,
    '@ohos.bundle.bundleManager': { default: { getBundleInfoForSelfSync: () => ({ name: 'com.morrisware.music' }) } },
    '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodChannel': { default: class {} },
  };
  const module = { exports: {} };
  vm.runInNewContext(compiled.outputText, {
    exports: module.exports,
    require: name => {
      assert.ok(dependencies[name], 'Unexpected native dependency: ' + name);
      return dependencies[name];
    },
    Map, Promise, Error, console,
  });
  const Plugin = module.exports.default;
  const createPlugin = () => new Plugin({ filesDir: privateRoot });
  let plugin = createPlugin();
  const send = (method, args = {}) => new Promise((resolve, reject) => {
    plugin.onMethodCall({ method, argument: key => args[key] }, {
      success: value => resolve(Array.isArray(value)
        ? Array.from(value, entry => Object.fromEntries(entry))
        : value instanceof Map ? Object.fromEntries(value) : value),
      error: (code, message) => reject(Error(code + ': ' + message)),
      notImplemented: () => reject(Error('not implemented')),
    });
  });
  const partial = path.join(privateRoot, '.download-partial', 'song.flac');
  fs.mkdirSync(path.dirname(partial), { recursive: true });
  fs.writeFileSync(partial, Buffer.from([0, 1, 2, 3, 255]));
  return {
    state, partial, send,
    publicPath: key => path.join(downloadRoot, '音乐库', key),
    restart: () => { plugin = createPlugin(); },
    publish: key => send('publish', { relativePath: key, tempPath: partial }),
  };
}

test('publishes bytes to public Download with original Unicode and reserved characters; persistent URI opens', async t => {
  const f = fixture(t);
  const key = '专辑 #1/歌 100%.flac';
  const entry = await f.publish(key);
  assert.equal(entry.relativePath, key);
  assert.equal(entry.path, f.publicPath(key));
  assert.match(entry.uri, /%23/);
  assert.match(entry.uri, /%25/);
  assert.deepEqual(fs.readFileSync(entry.path), fs.readFileSync(f.partial));
  assert.match(entry.location, /下载 \/ com.morrisware.music\/音乐库\/专辑 #1\/歌 100%.flac/);
  assert.ok(f.state.uris.includes(entry.uri));
  assert.equal(fs.existsSync(entry.path + '.music-download-pending'), false);
});

test('copy failure never publishes or scans as success and leaves private partial', async t => {
  const f = fixture(t);
  f.state.failCopy = true;
  await assert.rejects(f.publish('song.flac'), /public_download/);
  assert.equal(fs.existsSync(f.publicPath('song.flac')), false);
  assert.equal(fs.existsSync(f.partial), true);
  assert.deepEqual(await f.send('scan'), []);
  f.state.failCopy = false;
  await f.publish('song.flac');
  assert.equal((await f.send('scan')).length, 1);
});

test('restart scans public files but ignores interrupted publication; offline URI is reopened', async t => {
  const f = fixture(t);
  await f.publish('album/song.flac');
  fs.writeFileSync(f.publicPath('album/unfinished.flac.music-download-pending'), 'partial');
  f.restart();
  const entries = await f.send('scan');
  assert.deepEqual(entries.map(entry => entry.relativePath), ['album/song.flac']);
  assert.deepEqual(fs.readFileSync(entries[0].path), fs.readFileSync(f.partial));
  assert.ok(f.state.uris.length >= 2);
});

test('server namespaces and equal basenames remain separate', async t => {
  const f = fixture(t);
  await f.publish('song.flac');
  await f.publish('servers/server-a/song.flac');
  await f.publish('servers/server-b/song.flac');
  assert.equal((await f.send('scan')).length, 3);
});

test('existing name and a collision during copy are preserved', async t => {
  const f = fixture(t);
  const original = await f.publish('song.flac');
  fs.writeFileSync(original.path, 'existing user file');
  await assert.rejects(f.publish('song.flac'), /public_download/);
  assert.equal(fs.readFileSync(original.path, 'utf8'), 'existing user file');
  f.state.copying = async (_from, to) => fs.writeFileSync(to.replace(/\.music-download-pending$/, ''), 'racing user file');
  await assert.rejects(f.publish('racing.flac'), /public_download/);
  assert.equal(fs.readFileSync(f.publicPath('racing.flac'), 'utf8'), 'racing user file');
});

test('revoked URI permission prevents success and restart does not advertise unreadable files', async t => {
  const f = fixture(t);
  f.state.denyUri = true;
  await assert.rejects(f.publish('denied.flac'), /public_download/);
  assert.equal(fs.existsSync(f.publicPath('denied.flac')), false);
  f.state.denyUri = false;
  await f.publish('song.flac');
  f.restart();
  f.state.denyUri = true;
  assert.deepEqual(await f.send('scan'), []);
});

test('picker failure is reported and can retry without private fallback', async t => {
  const f = fixture(t);
  f.state.denyPicker = true;
  await assert.rejects(f.publish('song.flac'), /public_download/);
  f.state.denyPicker = false;
  await f.publish('song.flac');
});

test('delete removes only selected public file and interrupted staging', async t => {
  const f = fixture(t);
  await f.publish('song.flac');
  await f.publish('servers/other/song.flac');
  fs.writeFileSync(f.publicPath('song.flac.music-download-pending'), 'partial');
  await f.send('delete', { relativePath: 'song.flac' });
  assert.equal(fs.existsSync(f.publicPath('song.flac')), false);
  assert.equal(fs.existsSync(f.publicPath('song.flac.music-download-pending')), false);
  assert.equal((await f.send('scan')).length, 1);
});

test('rejects traversal and files outside private staging', async t => {
  const f = fixture(t);
  for (const key of ['../song.flac', '/song.flac', 'a//song.flac', 'a\\song.flac']) {
    await assert.rejects(f.publish(key), /public_download/);
  }
  await assert.rejects(f.send('publish', { relativePath: 'song.flac', tempPath: '/etc/hosts' }), /public_download/);
});
