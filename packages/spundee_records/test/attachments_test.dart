// Attachment rules and the attachment folder. Made-up file bytes only: the
// files start with a type signature followed by filler, they are not real
// images or receipts.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:spundee_records/sqlite.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

List<int> _heicHead(String major, [List<String> compatible = const []]) {
  final size = 16 + 4 * compatible.length;
  return [
    0, 0, 0, size, //
    ...'ftyp'.codeUnits,
    ...major.codeUnits,
    0, 0, 0, 0,
    for (final b in compatible) ...b.codeUnits,
  ];
}

/// Made-up file content of [type]: its signature plus [filler] text.
List<int> fakeFile(AttachmentType type, [String filler = 'made-up content']) {
  final head = switch (type) {
    AttachmentType.jpeg => [0xFF, 0xD8, 0xFF, 0xE0],
    AttachmentType.png => [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
    AttachmentType.heic => _heicHead('heic', ['mif1', 'heic']),
    AttachmentType.webp => [
      ...'RIFF'.codeUnits,
      0x20,
      0,
      0,
      0,
      ...'WEBPVP8 '.codeUnits,
    ],
    AttachmentType.pdf => '%PDF-1.7\n'.codeUnits,
  };
  return [...head, ...utf8.encode(filler)];
}

void main() {
  group('AttachmentType.detect', () {
    for (final type in AttachmentType.values) {
      test('detects ${type.name}', () {
        expect(AttachmentType.detect(fakeFile(type)), type);
      });
    }

    test('HEIC by a compatible brand', () {
      expect(
        AttachmentType.detect(_heicHead('mif1', ['msf1', 'heix'])),
        AttachmentType.heic,
      );
    });

    test('rejects other content', () {
      for (final head in [
        <int>[],
        [0xFF, 0xD8],
        'GIF89a........'.codeUnits,
        'plain text, not a receipt'.codeUnits,
        [...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVEfmt '.codeUnits],
        _heicHead('avif', ['mif1', 'avif']),
        _heicHead('mif1', ['msf1']),
      ]) {
        expect(AttachmentType.detect(head), isNull, reason: '$head');
      }
    });

    test('media types map back to types', () {
      for (final type in AttachmentType.values) {
        expect(AttachmentType.byMediaType(type.mediaType), type);
      }
      expect(AttachmentType.byMediaType('image/gif'), isNull);
    });
  });

  group('DirectoryAttachmentFiles', () {
    late Directory temp;
    late Directory uploads;
    late RecordsLocation location;
    late DirectoryAttachmentFiles files;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('spundee_attachments_test');
      uploads = Directory('${temp.path}${Platform.pathSeparator}uploads')
        ..createSync();
      location = RecordsLocation('${temp.path}${Platform.pathSeparator}home');
      files = DirectoryAttachmentFiles(location);
    });

    tearDown(() => temp.deleteSync(recursive: true));

    String upload(String name, List<int> bytes) {
      final path = '${uploads.path}${Platform.pathSeparator}$name';
      File(path).writeAsBytesSync(bytes);
      return path;
    }

    Future<String> code(Future<Object?> Function() action) async {
      try {
        await action();
      } on RecordStoreException catch (e) {
        return e.code;
      }
      fail('expected a RecordStoreException');
    }

    test('copies the file under its hash and type', () async {
      final bytes = fakeFile(AttachmentType.jpeg);
      final source = upload('a1b2c3d4-image.jpg', bytes);
      final copied = await files.copyIn(source);
      final hash = sha256.convert(bytes).toString();
      expect(copied.sha256, hash);
      expect(copied.type, AttachmentType.jpeg);
      expect(copied.sizeBytes, bytes.length);
      expect(copied.originalName, 'a1b2c3d4-image.jpg');
      expect(copied.alreadyStored, isFalse);
      expect(copied.path, location.attachmentPath(hash, 'jpg'));
      expect(copied.path, contains(hash.substring(0, 2)));
      expect(File(copied.path).readAsBytesSync(), bytes);
      // No temporary files are left behind.
      expect(File(copied.path).parent.listSync(), hasLength(1));

      // The copy does not depend on the transient source.
      File(source).deleteSync();
      expect(File(copied.path).existsSync(), isTrue);
    });

    test('the same content is stored once', () async {
      final bytes = fakeFile(AttachmentType.png);
      final first = await files.copyIn(upload('1.png', bytes));
      final second = await files.copyIn(upload('2.png', bytes));
      expect(second.alreadyStored, isTrue);
      expect(second.path, first.path);
      expect(second.originalName, '2.png');
    });

    test('a damaged stored copy is replaced', () async {
      final bytes = fakeFile(AttachmentType.pdf);
      final first = await files.copyIn(upload('a.pdf', bytes));
      File(first.path).writeAsBytesSync([1, 2, 3]);
      final again = await files.copyIn(upload('b.pdf', bytes));
      expect(again.alreadyStored, isFalse);
      expect(File(first.path).readAsBytesSync(), bytes);
    });

    test(
      'a stored copy of the same size but other content is replaced',
      () async {
        final bytes = fakeFile(AttachmentType.pdf);
        final first = await files.copyIn(upload('a.pdf', bytes));
        final damaged = [...bytes]..[bytes.length - 1] ^= 0xFF;
        File(first.path).writeAsBytesSync(damaged);
        final again = await files.copyIn(upload('b.pdf', bytes));
        expect(again.alreadyStored, isFalse);
        expect(File(first.path).readAsBytesSync(), bytes);
      },
    );

    test('the type comes from the content, not the file name', () async {
      final copied = await files.copyIn(
        upload('photo.jpg', fakeFile(AttachmentType.png)),
      );
      expect(copied.type, AttachmentType.png);
      expect(copied.path, endsWith('.png'));
      expect(
        await code(() => files.inspect(upload('fake.jpg', utf8.encode('x')))),
        AttachmentErrors.unsupportedType,
      );
    });

    test('inspect checks and hashes without writing', () async {
      final bytes = fakeFile(AttachmentType.heic);
      final file = await files.inspect(upload('IMG_0001.HEIC', bytes));
      expect(file.type, AttachmentType.heic);
      expect(file.sha256, sha256.convert(bytes).toString());
      expect(Directory(location.attachmentsDirectory).existsSync(), isFalse);
    });

    test('missing, empty and unsupported files fail with codes', () async {
      final missing = '${uploads.path}${Platform.pathSeparator}none.jpg';
      expect(await code(() => files.copyIn(missing)), 'attachment_not_found');
      expect(
        await code(() => files.copyIn(uploads.path)),
        'attachment_not_found',
      );
      expect(
        await code(() => files.copyIn(upload('empty.jpg', []))),
        'attachment_type_unsupported',
      );
      expect(
        await code(
          () => files.copyIn(upload('a.gif', 'GIF89a made-up'.codeUnits)),
        ),
        'attachment_type_unsupported',
      );
      expect(Directory(location.attachmentsDirectory).existsSync(), isFalse);
    });

    test('accepts 20 MB and rejects one byte more', () async {
      final head = fakeFile(AttachmentType.jpeg, '');
      final limit = [...head, ...List.filled(maxAttachmentBytes - 4, 0)];
      expect(limit, hasLength(maxAttachmentBytes));
      final ok = await files.inspect(upload('limit.jpg', limit));
      expect(ok.sizeBytes, maxAttachmentBytes);
      expect(
        await code(() => files.copyIn(upload('big.jpg', [...limit, 0]))),
        'attachment_too_large',
      );
      expect(Directory(location.attachmentsDirectory).existsSync(), isFalse);
    });

    test('a folder that cannot be written fails with a code', () async {
      // A file where the attachments folder should be.
      File(location.directory).parent.createSync(recursive: true);
      Directory(location.directory).createSync();
      File(location.attachmentsDirectory).writeAsStringSync('in the way');
      expect(
        await code(
          () => files.copyIn(upload('a.jpg', fakeFile(AttachmentType.jpeg))),
        ),
        'attachment_write_failed',
      );
    });

    test('pathOf needs an accepted media type', () {
      final hash = 'ab' * 32;
      expect(
        files.pathOf(hash, 'image/webp'),
        location.attachmentPath(hash, 'webp'),
      );
      expect(() => files.pathOf(hash, 'image/gif'), throwsArgumentError);
    });

    group('importAttachment', () {
      late MemoryRecordStore store;

      setUp(() async {
        store = MemoryRecordStore(clock: TickingClock().call);
        await store.addEntries([fakeEntry(1), fakeEntry(2)]);
      });

      test('a duplicate file reuses the attachment record', () async {
        final bytes = fakeFile(AttachmentType.jpeg);
        final clock = TickingClock(t0);
        final first = await importAttachment(
          store,
          files,
          upload('1.jpg', bytes),
          clock: clock.call,
        );
        expect(first.created, isTrue);
        expect(first.attachment.sha256, first.file.sha256);
        expect(first.attachment.mediaType, 'image/jpeg');
        expect(first.attachment.sizeBytes, bytes.length);
        expect(first.attachment.originalName, '1.jpg');
        expect(first.attachment.createdAt, t0);

        final second = await importAttachment(
          store,
          files,
          upload('2.jpg', bytes),
        );
        expect(second.created, isFalse);
        expect(second.file.alreadyStored, isTrue);
        expect(second.attachment, first.attachment);

        // A receipt split into two transactions shares one attachment.
        await store.linkAttachment(fakeEntry(1).id, first.attachment.id);
        await store.linkAttachment(fakeEntry(2).id, second.attachment.id);
        expect(await store.attachmentsOf(fakeEntry(1).id), [first.attachment]);
        expect(await store.attachmentsOf(fakeEntry(2).id), [first.attachment]);
      });

      test('an invalid file adds nothing', () async {
        expect(
          await code(
            () => importAttachment(store, files, upload('x.txt', [1, 2])),
          ),
          'attachment_type_unsupported',
        );
        expect(await store.attachmentBySha256('00' * 32), isNull);
      });
    });
  });
}
