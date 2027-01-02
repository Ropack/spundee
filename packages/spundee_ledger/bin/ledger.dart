import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:spundee_ledger/cli.dart';
import 'package:spundee_ledger/spundee_ledger.dart';
import 'package:spundee_records/sqlite.dart';

/// Entry point of the `ledger` CLI. See the package README for the command
/// contract.
Future<void> main(List<String> arguments) async {
  final client = http.Client();
  final home = FileTokenStore.defaultHome(Platform.environment);
  final records = RecordsLocation(home);
  // Opened only by the `record` commands, closed below.
  SqliteRecordStore? recordStore;
  final cli = LedgerCli(
    backend: SpendeeBackend(client, FileTokenStore.defaultLocation()),
    journal: FileBatchJournal(
      Directory('$home${Platform.pathSeparator}batches'),
    ),
    confirmedAccount: FileConfirmedAccountStore(
      File('$home${Platform.pathSeparator}confirmed-account.json'),
    ),
    io: CliIo(
      environment: Platform.environment,
      readFile: _readFile,
      readStdin: () => utf8.decodeStream(stdin),
      prompt: (q) => _ask(q, secret: false),
      promptSecret: (q) => _ask(q, secret: true),
    ),
    out: stdout.writeln,
    openRecords: () =>
        recordStore ??= SqliteRecordStore.open(records.databasePath),
    recordsLocation: records.databasePath,
    attachments: DirectoryAttachmentFiles(records),
    backup: FileLedgerBackup(home: home, environment: Platform.environment),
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
    await recordStore?.close();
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
  if (!secret) return stdin.readLineSync(encoding: utf8)?.trim();
  return _readSecret();
}

/// Reads one line without echo, byte by byte with line mode off. The
/// Windows console's line input stops at 254 characters when echo is off,
/// which cuts a pasted refresh token (about 440 characters); raw reading
/// has no such limit.
String? _readSecret() {
  stdin.echoMode = false;
  stdin.lineMode = false;
  final bytes = <int>[];
  try {
    while (true) {
      final byte = stdin.readByteSync();
      if (byte == -1) {
        if (bytes.isEmpty) return null;
        break;
      }
      if (byte == 13 || byte == 10) break; // Enter
      if (byte == 3) return null; // Ctrl+C when not handled as a signal
      if (byte == 8 || byte == 127) {
        // Remove one character: UTF-8 continuation bytes, then its lead.
        while (bytes.isNotEmpty && bytes.last & 0xC0 == 0x80) {
          bytes.removeLast();
        }
        if (bytes.isNotEmpty) bytes.removeLast();
        continue;
      }
      bytes.add(byte);
    }
  } finally {
    stdin.lineMode = true;
    stdin.echoMode = true;
    stderr.writeln();
  }
  return utf8.decode(bytes, allowMalformed: true).trim();
}
