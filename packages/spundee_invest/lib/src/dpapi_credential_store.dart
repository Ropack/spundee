/// Windows DPAPI storage of the Trading 212 credentials (ADR-0020).
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'credentials.dart';
import 'errors.dart';

/// Keeps the credentials in a file encrypted with Windows DPAPI
/// (`CryptProtectData`, current user scope). Only the same Windows user on
/// the same machine can decrypt it; a copy of the file elsewhere is useless.
///
/// The file holds only the DPAPI blob of a small JSON document
/// (`{"key": ..., "secret": ...}`). An application-specific entropy is
/// added, so another program of the same user that calls
/// `CryptUnprotectData` on the file without it gets nothing.
class DpapiCredentialStore implements CredentialStore {
  DpapiCredentialStore(this.file);

  final File file;

  static final _entropy = utf8.encode('spundee-trading212-credentials-v1');

  @override
  String get location => file.path;

  @override
  Future<bool> exists() async => file.existsSync();

  @override
  Future<T212Credentials?> read() async {
    _requireWindows();
    if (!file.existsSync()) return null;
    final Uint8List blob;
    try {
      blob = file.readAsBytesSync();
    } on FileSystemException catch (e) {
      throw InvestException(
        'key_store_unreadable',
        'Cannot read ${file.path}: ${e.message}',
      );
    }
    final plain = _unprotect(blob);
    try {
      final data = jsonDecode(utf8.decode(plain));
      if (data is Map && data['key'] is String && data['secret'] is String) {
        return T212Credentials(data['key'] as String, data['secret'] as String);
      }
    } on FormatException {
      // Reported below; the content is never shown.
    } on ArgumentError {
      // Empty values; reported below.
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
    throw InvestException(
      'key_store_corrupt',
      'The stored key in ${file.path} cannot be read. The owner runs '
          '`invest key set` again.',
    );
  }

  @override
  Future<void> write(T212Credentials credentials) async {
    _requireWindows();
    final plain = utf8.encode(
      jsonEncode({'key': credentials.key, 'secret': credentials.secret}),
    );
    final Uint8List blob;
    try {
      blob = _protect(plain);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
    final tmp = File('${file.path}.tmp');
    try {
      file.parent.createSync(recursive: true);
      tmp.writeAsBytesSync(blob, flush: true);
      tmp.renameSync(file.path);
    } on FileSystemException catch (e) {
      if (tmp.existsSync()) tmp.deleteSync();
      throw InvestException(
        'key_store_write_failed',
        'Could not store the key in ${file.path}: ${e.message}',
      );
    }
  }

  @override
  Future<void> delete() async {
    if (file.existsSync()) file.deleteSync();
  }

  static void _requireWindows() {
    if (!Platform.isWindows) {
      throw InvestException(
        'unsupported_platform',
        'The key store uses Windows DPAPI and runs only on Windows.',
      );
    }
  }

  static Uint8List _protect(List<int> plain) =>
      _crypt(plain, protect: true, failure: 'key_store_write_failed');

  static Uint8List _unprotect(List<int> blob) =>
      _crypt(blob, protect: false, failure: 'key_store_corrupt');

  static Uint8List _crypt(
    List<int> input, {
    required bool protect,
    required String failure,
  }) {
    final inBlob = calloc<_DataBlob>();
    final entropyBlob = calloc<_DataBlob>();
    final outBlob = calloc<_DataBlob>();
    final inBytes = calloc<Uint8>(input.isEmpty ? 1 : input.length);
    final entropyBytes = calloc<Uint8>(_entropy.length);
    try {
      inBytes.asTypedList(input.length).setAll(0, input);
      entropyBytes.asTypedList(_entropy.length).setAll(0, _entropy);
      inBlob.ref
        ..cbData = input.length
        ..pbData = inBytes;
      entropyBlob.ref
        ..cbData = _entropy.length
        ..pbData = entropyBytes;
      final ok = protect
          ? _cryptProtectData(
              inBlob,
              nullptr,
              entropyBlob,
              nullptr,
              nullptr,
              _cryptprotectUiForbidden,
              outBlob,
            )
          : _cryptUnprotectData(
              inBlob,
              nullptr,
              entropyBlob,
              nullptr,
              nullptr,
              _cryptprotectUiForbidden,
              outBlob,
            );
      if (ok == 0) {
        throw InvestException(
          failure,
          protect
              ? 'Windows could not encrypt the key (DPAPI).'
              : 'Windows could not decrypt the stored key (DPAPI). It was '
                    'stored by another Windows user or machine, or the file '
                    'is damaged. The owner runs `invest key set` again.',
        );
      }
      final out = outBlob.ref;
      try {
        return Uint8List.fromList(out.pbData.asTypedList(out.cbData));
      } finally {
        // Clear decrypted bytes before handing the buffer back to Windows.
        out.pbData.asTypedList(out.cbData).fillRange(0, out.cbData, 0);
        _localFree(out.pbData.cast());
      }
    } finally {
      inBytes.asTypedList(input.length).fillRange(0, input.length, 0);
      calloc
        ..free(inBytes)
        ..free(entropyBytes)
        ..free(inBlob)
        ..free(entropyBlob)
        ..free(outBlob);
    }
  }
}

const _cryptprotectUiForbidden = 0x1;

/// `DATA_BLOB` (`CRYPT_INTEGER_BLOB`).
final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

typedef _CryptNative = Int32 Function(
  Pointer<_DataBlob> dataIn,
  Pointer<Void> description,
  Pointer<_DataBlob> entropy,
  Pointer<Void> reserved,
  Pointer<Void> prompt,
  Uint32 flags,
  Pointer<_DataBlob> dataOut,
);
typedef _CryptDart = int Function(
  Pointer<_DataBlob> dataIn,
  Pointer<Void> description,
  Pointer<_DataBlob> entropy,
  Pointer<Void> reserved,
  Pointer<Void> prompt,
  int flags,
  Pointer<_DataBlob> dataOut,
);

final _crypt32 = DynamicLibrary.open('crypt32.dll');
final _kernel32 = DynamicLibrary.open('kernel32.dll');

final _cryptProtectData = _crypt32.lookupFunction<_CryptNative, _CryptDart>(
  'CryptProtectData',
);
final _cryptUnprotectData = _crypt32.lookupFunction<_CryptNative, _CryptDart>(
  'CryptUnprotectData',
);
final _localFree = _kernel32
    .lookupFunction<
      Pointer<Void> Function(Pointer<Void>),
      Pointer<Void> Function(Pointer<Void>)
    >('LocalFree');
