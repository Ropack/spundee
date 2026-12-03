import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'attachments.dart';
import 'record_store.dart';
import 'records_location.dart';

/// The attachment folder on disk (ADR-0011):
/// `<home>\records\attachments\<first 2 hex>\<sha256>.<ext>`.
class DirectoryAttachmentFiles implements AttachmentFiles {
  DirectoryAttachmentFiles(this.location);

  final RecordsLocation location;

  static final _random = Random.secure();

  @override
  Future<AttachmentFile> inspect(String sourcePath) async {
    final (file, _) = await _read(sourcePath);
    return file;
  }

  @override
  Future<CopiedAttachmentFile> copyIn(String sourcePath) async {
    final (file, bytes) = await _read(sourcePath);
    final path = pathOf(file.sha256, file.type.mediaType);
    final target = File(path);
    var alreadyStored = false;
    try {
      alreadyStored = await _holdsContent(target, file);
      if (!alreadyStored) {
        await target.parent.create(recursive: true);
        final suffix = _random.nextInt(1 << 32).toRadixString(16);
        final temp = File('$path.$suffix.tmp');
        try {
          await temp.writeAsBytes(bytes, flush: true);
          await temp.rename(path);
        } finally {
          if (temp.existsSync()) await temp.delete();
        }
      }
    } on FileSystemException catch (e) {
      throw RecordStoreException(
        AttachmentErrors.writeFailed,
        'Cannot store the attachment in "${location.attachmentsDirectory}": '
        '${e.message}',
      );
    }
    return CopiedAttachmentFile(
      sha256: file.sha256,
      type: file.type,
      sizeBytes: file.sizeBytes,
      originalName: file.originalName,
      path: path,
      alreadyStored: alreadyStored,
    );
  }

  @override
  String pathOf(String sha256, String mediaType) {
    final type = AttachmentType.byMediaType(mediaType);
    if (type == null) {
      throw ArgumentError.value(mediaType, 'mediaType', 'not an accepted type');
    }
    return location.attachmentPath(sha256, type.extension);
  }

  /// Whether [target] already holds exactly the content of [file]. The name
  /// is the hash, but a stored file can be damaged or truncated, so its
  /// hash is checked; a mismatch means the copy is replaced.
  static Future<bool> _holdsContent(File target, AttachmentFile file) async {
    if (!target.existsSync()) return false;
    // Cheap check first: a different size is never the same content.
    if (await target.length() != file.sizeBytes) return false;
    final stored = await sha256.bind(target.openRead()).first;
    return stored.toString() == file.sha256;
  }

  /// Reads and checks the source once: the checks and the hash describe the
  /// bytes that are copied.
  Future<(AttachmentFile, List<int>)> _read(String sourcePath) async {
    final source = File(sourcePath);
    if (!source.existsSync()) {
      throw RecordStoreException(
        AttachmentErrors.fileNotFound,
        'Attachment file "$sourcePath" not found.',
      );
    }
    final List<int> bytes;
    try {
      // Check the size before reading, so a huge file is never loaded.
      _checkSize(await source.length(), sourcePath);
      bytes = await source.readAsBytes();
    } on FileSystemException catch (e) {
      throw RecordStoreException(
        AttachmentErrors.readFailed,
        'Cannot read "$sourcePath": ${e.message}',
      );
    }
    _checkSize(bytes.length, sourcePath);
    final head = bytes.length > AttachmentType.headerLength
        ? bytes.sublist(0, AttachmentType.headerLength)
        : bytes;
    final type = AttachmentType.detect(head);
    if (type == null) {
      throw RecordStoreException(
        AttachmentErrors.unsupportedType,
        'Attachment "$sourcePath" is not a JPEG, PNG, HEIC, WebP or PDF file.',
      );
    }
    return (
      AttachmentFile(
        sha256: sha256.convert(bytes).toString(),
        type: type,
        sizeBytes: bytes.length,
        originalName: _baseName(sourcePath),
      ),
      bytes,
    );
  }

  static void _checkSize(int size, String sourcePath) {
    if (size > maxAttachmentBytes) {
      throw RecordStoreException(
        AttachmentErrors.tooLarge,
        'Attachment "$sourcePath" has $size bytes; at most '
        '$maxAttachmentBytes bytes (20 MB) are accepted.',
      );
    }
  }

  static String _baseName(String path) {
    final i = path.lastIndexOf(RegExp(r'[\\/]'));
    return i < 0 ? path : path.substring(i + 1);
  }
}
