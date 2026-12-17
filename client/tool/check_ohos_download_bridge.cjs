'use strict';

// Compile only the download bridge against a real OpenHarmony SDK and Flutter
// embedding. This does not link a HAP or certify SDK 17 declarations/devices.
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const [sdkArgument, embeddingArgument, outputArgument] = process.argv.slice(2);
if (!sdkArgument || !embeddingArgument || !outputArgument) {
  console.error('Usage: node check_ohos_download_bridge.cjs <SDK ets directory> <extracted Flutter embedding package> <temporary output directory>');
  process.exit(2);
}
const sdk = path.resolve(sdkArgument);
const embedding = path.resolve(embeddingArgument);
const output = path.resolve(outputArgument);
const loader = path.join(sdk, 'build-tools/ets-loader');
// Intentionally use the SDK's ArkTS-aware compiler and restriction checker,
// rather than a generic npm TypeScript transpiler or handwritten declarations.
const ts = require(path.join(loader, 'node_modules/typescript'));
const metadata = JSON.parse(fs.readFileSync(path.join(sdk, 'oh-uni-package.json'), 'utf8'));
const framework = JSON.parse(fs.readFileSync(path.join(embedding, 'oh-package.json5'), 'utf8'));
if (framework.name !== '@ohos/flutter_ohos') throw Error('Expected the real Flutter embedding package');
const file = path.resolve(__dirname, '../ohos/entry/src/main/ets/downloads/MusicDownloadPlugin.ets');
fs.mkdirSync(output, { recursive: true });
const options = {
  target: ts.ScriptTarget.ES2021,
  module: ts.ModuleKind.ES2020,
  moduleResolution: ts.ModuleResolutionKind.NodeJs,
  allowSyntheticDefaultImports: true,
  esModuleInterop: true,
  strict: true,
  experimentalDecorators: true,
  allowNonTsExtensions: true,
  skipLibCheck: true,
  needDoArkTsLinter: true,
  isCompatibleVersion: false,
  incremental: true,
  tsBuildInfoFile: path.join(output, 'bridge.tsbuildinfo'),
  etsLoaderPath: loader,
  compatibleSdkVersion: 17,
  compatibleSdkVersionStage: 'release',
  outDir: output,
};
const host = ts.createIncrementalCompilerHost(options);
host.resolveModuleNames = (names, containing) => names.map(name => {
  const candidates = [];
  const flutterPrefix = '@ohos/flutter_ohos/';
  if (name.startsWith(flutterPrefix)) candidates.push(path.join(embedding, name.slice(flutterPrefix.length)));
  if (name.startsWith('.')) candidates.push(path.resolve(path.dirname(containing), name));
  candidates.push(path.join(sdk, 'api', name), path.join(sdk, 'kits', name));
  for (const candidate of candidates) {
    for (const suffix of ['.d.ets', '.d.ts', '.ets', '.ts', '/index.ets', '/index.ts', '']) {
      const resolved = candidate + suffix;
      if (!fs.existsSync(resolved) || !fs.statSync(resolved).isFile()) continue;
      return {
        resolvedFileName: resolved,
        isExternalLibraryImport: !resolved.startsWith(path.dirname(file)),
        extension: resolved.endsWith('.d.ts') ? ts.Extension.Dts
          : resolved.endsWith('.d.ets') ? '.d.ets'
            : resolved.endsWith('.ets') ? '.ets' : ts.Extension.Ts,
      };
    }
  }
  return ts.resolveModuleName(name, containing, options, host).resolvedModule;
});
const declarationRoot = path.join(loader, 'declarations');
const declarations = fs.readdirSync(declarationRoot)
  .filter(name => name.endsWith('.d.ts')).map(name => path.join(declarationRoot, name));
const builder = ts.createIncrementalProgram({ rootNames: [file, ...declarations], options, host });
const program = builder.getProgram();
const source = program.getSourceFile(file);
const format = diagnostics => ts.formatDiagnosticsWithColorAndContext(diagnostics, {
  getCanonicalFileName: name => name,
  getCurrentDirectory: () => process.cwd(),
  getNewLine: () => '\n',
});
// Scope the result to this bridge. The imported embedding's complete source
// graph and UI transformations belong to the full Flutter/Hvigor HAP build.
const restrictions = ts.ArkTSLinter_1_1.runArkTSLinter(builder, source, undefined, 'ArkTS_1_1')
  .filter(diagnostic => diagnostic.file && diagnostic.file.fileName === file);
const types = [...program.getSyntacticDiagnostics(source), ...program.getSemanticDiagnostics(source)];
console.log(`SDK ${metadata.version}; declarations API ${metadata.apiVersion}; compatible target API 17; ArkTS 1.1`);
console.log(`Real Flutter embedding: ${embedding}`);
console.log(`Bridge ArkTS restriction diagnostics: ${restrictions.length}`);
console.log(format(restrictions));
console.log(`Bridge SDK/framework type diagnostics: ${types.length}`);
console.log(format(types));
if (restrictions.length || types.length) process.exit(1);
let emitted;
const result = program.emit(source, (name, text) => {
  if (name.endsWith('.js')) {
    emitted = path.join(output, 'MusicDownloadPlugin.js');
    fs.writeFileSync(emitted, text);
  }
});
if (result.emitSkipped || !emitted) throw Error('SDK compiler did not emit bridge JavaScript');
const compiler = path.join(loader, 'bin/ark/build/bin', process.platform === 'win32' ? 'es2abc.exe' : 'es2abc');
const artifact = path.join(output, 'MusicDownloadPlugin.abc');
const native = spawnSync(compiler, ['--module', '--target-api-version=17', `--output=${artifact}`, emitted], { encoding: 'utf8' });
if (native.error) throw native.error;
console.log(native.stdout, native.stderr);
console.log(`Native es2abc target API 17 exit: ${native.status}`);
if (native.status !== 0) process.exit(native.status || 1);
console.log(`Standalone bytecode: ${artifact} (${fs.statSync(artifact).size} bytes); not a HAP`);
