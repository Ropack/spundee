import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:spundee_invest/spundee_invest.dart';

/// Entry point of the `invest` CLI. See the package README for the command
/// contract.
Future<void> main(List<String> arguments) async {
  final client = http.Client();
  final location = InvestLocation.fromEnvironment(Platform.environment);
  InvestStore? store;
  final cli = InvestCli(
    credentials: DpapiCredentialStore(File(location.credentialsPath)),
    openStore: () => store ??= InvestStore.open(location.databasePath),
    httpClient: client,
    io: const InvestIo(readFile: _readFile, promptSecret: _askSecret),
    out: stdout.writeln,
    rateLoader: () => CnbRateLoader(
      httpClient: client,
      directory: location.cnbRatesDirectory,
    ),
    reportsDirectory: location.reportsDirectory,
    writeFile: (path, content) {
      final file = File(path);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    },
    readSplits: () async {
      final file = File(location.splitsFile);
      return file.existsSync() ? file.readAsString() : null;
    },
  );
  try {
    exitCode = await cli.run(arguments);
  } on Object catch (e) {
    // InvestCli.run maps every error; this is the last resort so stdout
    // always carries one JSON line.
    stdout.writeln(
      asciiJson(
        jsonEncode({
          'ok': false,
          'error': {
            'code': 'internal',
            'message': 'Unexpected error (${e.runtimeType}).',
          },
        }),
      ),
    );
    exitCode = 1;
  } finally {
    store?.close();
    client.close();
  }
}

Future<List<int>> _readFile(String path) async {
  final file = File(path);
  if (!file.existsSync()) {
    throw InvestException('file_not_found', 'File "$path" not found.');
  }
  try {
    return await file.readAsBytes();
  } on FileSystemException catch (e) {
    throw InvestException(
      'file_read_failed',
      'Cannot read "$path": ${e.message}',
    );
  }
}

/// Asks on stderr and reads one line without echo, byte by byte with line
/// mode off (the Windows console's line input is limited to 254 characters
/// with echo off). `null` without an interactive terminal, so the key can
/// never be piped in by another program.
String? _askSecret(String question) {
  if (!stdin.hasTerminal) return null;
  // Never read the secret with echo on: when echo cannot be turned off
  // (not a real console), refuse like without a terminal.
  try {
    stdin.echoMode = false;
    stdin.lineMode = false;
  } on StdinException {
    try {
      stdin.echoMode = true;
    } on StdinException {
      // Nothing to restore.
    }
    return null;
  }
  stderr.write(question);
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
  final text = utf8.decode(bytes, allowMalformed: true).trim();
  bytes.fillRange(0, bytes.length, 0);
  return text;
}
