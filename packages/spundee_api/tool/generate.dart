// Regenerates lib/src/generated from server/openapi/Spundee.Server.json.
//
//   dart run tool/generate.dart           regenerate
//   dart run tool/generate.dart --check   fail if the generated code is stale
//
// Rebuild the OpenAPI document first with `dotnet build` in server/.
import 'dart:io';

Future<void> main(List<String> args) async {
  final check = args.contains('--check');
  final parser = await Process.run('dart', [
    'run',
    'swagger_parser',
    if (check) '--check',
  ], runInShell: true);
  stdout.write(parser.stdout);
  stderr.write(parser.stderr);
  if (parser.exitCode != 0) {
    if (check) {
      stderr.writeln(
        'Generated client is stale. Run `dart run tool/generate.dart` in '
        'packages/spundee_api and commit the result.',
      );
    }
    exit(parser.exitCode);
  }
  if (!check) {
    // The repository enforces `dart format`, so keep generated files formatted.
    final format = await Process.run('dart', [
      'format',
      'lib/src/generated',
    ], runInShell: true);
    stdout.write(format.stdout);
    stderr.write(format.stderr);
    exit(format.exitCode);
  }
}
