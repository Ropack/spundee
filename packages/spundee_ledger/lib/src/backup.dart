/// Backup and restore of the local state (ADR-0011, ADR-0030): the entry
/// record store, its attachments and the batch journal.
library;

/// The operations behind the `backup` commands. Failures are
/// `LedgerException`s.
abstract interface class LedgerBackup {
  /// Writes a new snapshot into the backup folder [target] and rotates old
  /// snapshots out.
  Future<Map<String, Object?>> run(String target);

  /// Checks the backup [from] (a backup folder, meaning its newest snapshot,
  /// or one snapshot folder) and restores it into the home folder [into].
  /// With [dryRun] nothing is written.
  Future<Map<String, Object?>> restore({
    required String from,
    required String into,
    bool dryRun = false,
  });
}
