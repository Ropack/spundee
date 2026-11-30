import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:spundee_ledger/cli.dart';
import 'package:spundee_ledger/spundee_ledger.dart';

/// Entry point of the `ledger` CLI. See the package README for the command
/// contract.
Future<void> main(List<String> arguments) async {
  final client = http.Client();
  final home = FileTokenStore.defaultHome(Platform.environment);
  final cli = LedgerCli(
    backend: SpendeeBackend(client, FileTokenStore.defaultLocation()),
    journal: FileBatchJournal(
      Directory('$home${Platform.pathSeparator}batches'),
    ),
    io: CliIo(
      environment: Platform.environment,
      readFile: _readFile,
      readStdin: () => utf8.decodeStream(stdin),
      prompt: (q) => _ask(q, secret: false),
      promptSecret: (q) => _ask(q, secret: true),
    ),
    out: stdout.writeln,
  );
  try {
    exitCode = await cli.run(arguments);
  } on Object catch (e) {
    // LedgerCli.run already maps every error; this is the last resort so
    // stdout always carries one JSON line.
    stdout.writeln(
      asciiJson(
        jsonEncode({
          'ok': false,
          'error': {'code': 'internal', 'message': 'Unexpected error: $e'},
        }),
      ),
    );
    exitCode = 1;
  } finally {
    client.close();
  }
}

Future<String> _readFile(String path) async {
  final file = File(path);
  if (!file.existsSync()) {
    throw LedgerException('file_not_found', 'Input file "$path" not found.');
  }
  try {
    return await file.readAsString();
  } on FileSystemException catch (e) {
    throw LedgerException(
      'file_read_failed',
      'Cannot read "$path": ${e.message}',
    );
  } on FormatException {
    throw LedgerException(
      'file_read_failed',
      'Input file "$path" is not valid UTF-8.',
    );
  }
}

String? _ask(String question, {required bool secret}) {
  if (!stdin.hasTerminal) return null;
  stderr.write(question);
  if (secret) stdin.echoMode = false;
  try {
    return stdin.readLineSync(encoding: utf8)?.trim();
  } finally {
    if (secret) {
      stdin.echoMode = true;
      stderr.writeln();
    }
  }
}
