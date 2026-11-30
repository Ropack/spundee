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
      readFile: (path) => File(path).readAsString(),
      readStdin: () => utf8.decodeStream(stdin),
      prompt: (q) => _ask(q, secret: false),
      promptSecret: (q) => _ask(q, secret: true),
    ),
    out: stdout.writeln,
  );
  try {
    exitCode = await cli.run(arguments);
  } finally {
    client.close();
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
