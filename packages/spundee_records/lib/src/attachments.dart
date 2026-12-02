/// Receipt attachments (ADR-0011, section Receipt photos): accepted file
/// types, the size limit, type detection from file content, the
/// [AttachmentFiles] interface for the attachment folder and the shared
/// [importAttachment] helper.
///
/// Pure Dart: the folder on disk is implemented by `DirectoryAttachmentFiles`
/// in `package:spundee_records/sqlite.dart`.
library;

import 'ids.dart';
import 'models.dart';
import 'record_store.dart';

/// Largest accepted attachment: 20 MB.
const maxAttachmentBytes = 20 * 1024 * 1024;

/// A file type accepted as an attachment. The type is detected from the
/// file content ([detect]); the file name extension is not trusted.
enum AttachmentType {
  jpeg('image/jpeg', 'jpg'),
  png('image/png', 'png'),
  heic('image/heic', 'heic'),
  webp('image/webp', 'webp'),
  pdf('application/pdf', 'pdf');

  const AttachmentType(this.mediaType, this.extension);

  /// MIME type stored in `attachments.mediaType`.
  final String mediaType;

  /// Extension of the stored file, without the dot.
  final String extension;

  /// How many leading bytes [detect] needs at most.
  static const headerLength = 64;

  static AttachmentType? byMediaType(String mediaType) {
    for (final t in values) {
      if (t.mediaType == mediaType) return t;
    }
    return null;
  }

  /// The type of a file whose first bytes are [head], or `null` when it is
  /// not an accepted type.
  static AttachmentType? detect(List<int> head) {
    bool at(int offset, List<int> bytes) {
      if (head.length < offset + bytes.length) return false;
      for (var i = 0; i < bytes.length; i++) {
        if (head[offset + i] != bytes[i]) return false;
      }
      return true;
    }

    if (at(0, const [0xFF, 0xD8, 0xFF])) return jpeg;
    if (at(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      return png;
    }
    if (at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits)) return webp;
    if (at(0, '%PDF-'.codeUnits)) return pdf;
    if (_isHeic(head)) return heic;
    return null;
  }

  /// HEIF brands that mean HEIC (HEVC-coded) images.
  static const _heicBrands = {'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx'};

  /// An ISO-BMFF `ftyp` box whose major or a compatible brand is HEIC.
  static bool _isHeic(List<int> head) {
    if (head.length < 16) return false;
    if (String.fromCharCodes(head.sublist(4, 8)) != 'ftyp') return false;
    final boxSize =
        (head[0] << 24) | (head[1] << 16) | (head[2] << 8) | head[3];
    if (boxSize < 16) return false;
    final end = boxSize < head.length ? boxSize : head.length;
    // Major brand at 8, minor version at 12, compatible brands from 16.
    for (var offset = 8; offset + 4 <= end; offset += 4) {
      if (offset == 12) continue;
      final brand = String.fromCharCodes(head.sublist(offset, offset + 4));
      if (_heicBrands.contains(brand)) return true;
    }
    return false;
  }
}

/// Error codes of attachment files, thrown as [RecordStoreException].
abstract final class AttachmentErrors {
  /// The source file does not exist (or is not a file).
  static const fileNotFound = 'attachment_not_found';

  /// The source file is larger than [maxAttachmentBytes].
  static const tooLarge = 'attachment_too_large';

  /// The content is not JPEG, PNG, HEIC, WebP or PDF (an empty file too).
  static const unsupportedType = 'attachment_type_unsupported';

  /// The source file cannot be read.
  static const readFailed = 'attachment_read_failed';

  /// The file cannot be written to the attachment folder.
  static const writeFailed = 'attachment_write_failed';
}

/// A checked attachment file: its content hash, type and size.
class AttachmentFile {
  const AttachmentFile({
    required this.sha256,
    required this.type,
    required this.sizeBytes,
    required this.originalName,
  });

  /// Lowercase hex SHA-256 of the content.
  final String sha256;

  final AttachmentType type;

  final int sizeBytes;

  /// File name of the source (without its folder), kept as metadata only.
  final String originalName;
}

/// Result of [AttachmentFiles.copyIn].
class CopiedAttachmentFile extends AttachmentFile {
  const CopiedAttachmentFile({
    required super.sha256,
    required super.type,
    required super.sizeBytes,
    required super.originalName,
    required this.path,
    required this.alreadyStored,
  });

  /// Where the file is stored in the attachment folder.
  final String path;

  /// The folder already held a file with this content; nothing was written.
  final bool alreadyStored;
}

/// The attachment folder: files named by their SHA-256 hash
/// (`<first 2 hex>/<sha256>.<ext>`), so the same content is stored once.
///
/// Source paths are read once and never kept: Claude Code's upload paths
/// are transient (ADR-0011).
abstract interface class AttachmentFiles {
  /// Checks the file at [sourcePath] (exists, at most [maxAttachmentBytes],
  /// accepted type) and hashes it, without writing anything. Throws
  /// [RecordStoreException] with an [AttachmentErrors] code.
  Future<AttachmentFile> inspect(String sourcePath);

  /// Checks the file like [inspect] and copies it into the folder. The
  /// metadata describes the bytes that were copied.
  Future<CopiedAttachmentFile> copyIn(String sourcePath);

  /// Path of the stored file for this hash and media type.
  String pathOf(String sha256, String mediaType);
}

/// An attachment record for a copied file, see [importAttachment].
class ImportedAttachment {
  const ImportedAttachment({
    required this.attachment,
    required this.file,
    required this.created,
  });

  /// The attachment record (new or the existing one with the same hash).
  final Attachment attachment;

  final CopiedAttachmentFile file;

  /// Whether a new attachment record was added.
  final bool created;
}

/// Copies the file at [sourcePath] into [files] and returns the attachment
/// record for its content: the existing one when the same content was
/// attached before (a receipt split into several transactions), otherwise
/// a new one. Does not link it to an entry; use
/// [RecordStore.linkAttachment]. Shared by `record attach` and `create`.
Future<ImportedAttachment> importAttachment(
  RecordStore store,
  AttachmentFiles files,
  String sourcePath, {
  DateTime Function() clock = utcNow,
}) async {
  final file = await files.copyIn(sourcePath);
  final existing = await store.attachmentBySha256(file.sha256);
  if (existing != null) {
    return ImportedAttachment(attachment: existing, file: file, created: false);
  }
  final now = clock();
  final attachment = Attachment(
    id: newRecordId(),
    createdAt: now,
    updatedAt: now,
    sha256: file.sha256,
    mediaType: file.type.mediaType,
    sizeBytes: file.sizeBytes,
    originalName: file.originalName,
  );
  try {
    await store.addAttachment(attachment);
  } on RecordStoreException catch (e) {
    // Another process added the same content in the meantime.
    if (e.code != RecordStoreErrors.duplicateAttachment &&
        e.code != RecordStoreErrors.constraintFailed) {
      rethrow;
    }
    final raced = await store.attachmentBySha256(file.sha256);
    if (raced == null) rethrow;
    return ImportedAttachment(attachment: raced, file: file, created: false);
  }
  return ImportedAttachment(attachment: attachment, file: file, created: true);
}
