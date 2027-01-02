using System.Security.Cryptography;
using System.Text;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Quartz;
using Spundee.Server.Backups;
using Spundee.Server.Blobs;
using Spundee.Server.Configuration;
using Spundee.Server.Secrets;

namespace Spundee.Server.Tests;

/// <summary>
/// Backup and restore (ADR-0024): the CI restore test (snapshot while the server writes, restore,
/// compare counts and hashes, read a secret back), rotation on disk, and the target rules.
/// </summary>
public sealed class BackupTests : IDisposable
{
    private readonly string root = Path.Combine(Path.GetTempPath(), "spundee-backup-tests", Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        SqliteConnection.ClearAllPools();
        if (Directory.Exists(root))
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Snapshot_while_writing_restores_with_matching_counts_hashes_and_secrets(bool encrypted)
    {
        var ct = TestContext.Current.CancellationToken;
        var target = Path.Combine(root, "target");
        var restored = Path.Combine(root, "restored");
        using var key = RSA.Create(2048);
        var publicKey = encrypted ? key : null;

        Dictionary<string, long> sourceCounts;
        List<BlobInfo> sourceBlobs = [];
        BackupResult result;
        await using (var source = new SpundeeServerFactory(dataDirectory: Path.Combine(root, "source"), keepData: true))
        {
            using var client = source.CreateClient(); // starts the host: migrations, key ring
            await using (var scope = source.Services.CreateAsyncScope())
            {
                await scope.ServiceProvider.GetRequiredService<ISecretStore>()
                    .SetAsync("test.token", "s3cret-value"u8.ToArray(), ct);
            }

            var blobs = source.Services.GetRequiredService<IBlobStore>();
            foreach (var size in new[] { 0, 10, 200_000 })
            {
                sourceBlobs.Add(await blobs.PutAsync(new MemoryStream(RandomNumberGenerator.GetBytes(size)), ct));
            }

            var database = new ServerPaths(source.DataDirectory).DatabaseFile;
            await ExecuteAsync(database, "CREATE TABLE probe (id INTEGER PRIMARY KEY, pair INTEGER NOT NULL)", ct);

            // A writer commits two rows per transaction while the snapshot is taken.
            using var stopWriter = CancellationTokenSource.CreateLinkedTokenSource(ct);
            var writes = Task.Run(() => WritePairsAsync(database, stopWriter.Token), ct);
            await Task.Delay(100, ct);
            var writer = source.Services.GetRequiredService<BackupWriter>();
            result = await writer.CreateAsync(target, publicKey, new BackupSettings(), force: true, ct);
            await stopWriter.CancelAsync();
            var pairsWritten = await writes;
            Assert.True(pairsWritten > 0);

            sourceCounts = await BackupWriter.CountRowsAsync(database, ct);
        }

        Assert.False(result.Skipped);
        var manifest = result.Manifest!;
        Assert.Equal(encrypted, manifest.Encrypted);
        Assert.Equal(3, manifest.Blobs.Count);
        Assert.NotEmpty(manifest.KeyRingFiles);
        var snapshotProbe = manifest.TableRowCounts["probe"];
        Assert.True(snapshotProbe % 2 == 0, $"Torn snapshot: {snapshotProbe} probe rows.");

        // Nothing in the target is readable plaintext when encrypted.
        if (encrypted)
        {
            Assert.All(
                Directory.EnumerateFiles(Path.Combine(target, BackupLayout.SnapshotsFolder), "*", SearchOption.AllDirectories),
                file => Assert.True(
                    file.EndsWith(BackupLayout.EncryptedSuffix, StringComparison.Ordinal)
                    || Path.GetFileName(file) == BackupLayout.ObjectsFile,
                    file));
            var objects = await File.ReadAllTextAsync(Path.Combine(result.SnapshotDirectory!, BackupLayout.ObjectsFile), ct);
            Assert.All(sourceBlobs, blob => Assert.DoesNotContain(blob.Sha256, objects, StringComparison.Ordinal));
        }

        var restore = await BackupRestorer.RestoreAsync(
            BackupRestorer.ResolveSnapshot(target), restored, encrypted ? key : null, ct);

        // Every table but the probe (still written after the snapshot) matches the source.
        Assert.Equal(sourceCounts.Keys.Order(), restore.TableRowCounts.Keys.Order());
        foreach (var (table, count) in sourceCounts.Where(c => c.Key is not "probe" && !c.Key.StartsWith("qrtz_", StringComparison.Ordinal)))
        {
            Assert.Equal(count, restore.TableRowCounts[table]);
        }

        Assert.Equal(snapshotProbe, restore.TableRowCounts["probe"]);
        var restoredStore = new FolderBlobStore(Path.Combine(restored, "blobs"));
        foreach (var blob in sourceBlobs)
        {
            await using var stream = await restoredStore.OpenReadAsync(blob.Sha256, ct);
            Assert.NotNull(stream);
            Assert.Equal(blob.Sha256, Convert.ToHexStringLower(await SHA256.HashDataAsync(stream, ct)));
        }

        // The restored server reads the secret with the same certificate.
        await using var again = new SpundeeServerFactory(dataDirectory: restored, keepData: true);
        using var againClient = again.CreateClient();
        await using var againScope = again.Services.CreateAsyncScope();
        Assert.Equal("s3cret-value", await againScope.ServiceProvider.GetRequiredService<ISecretStore>().GetAsync("test.token", ct));
    }

    [Fact]
    public async Task Rotation_deletes_old_snapshots_and_unreferenced_attachments()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        var target = Path.Combine(root, "target");
        var time = new ManualTime(new DateTimeOffset(2026, 1, 1, 1, 30, 0, TimeSpan.Zero));
        var writer = new BackupWriter(paths, time, NullLogger<BackupWriter>.Instance);
        var settings = new BackupSettings { KeepDaily = 3, KeepWeekly = 2, KeepMonthly = 2 };
        var blobs = new FolderBlobStore(paths.BlobDirectory);
        var early = await blobs.PutAsync(new MemoryStream("early"u8.ToArray()), ct);

        for (var day = 0; day < 70; day++)
        {
            if (day == 1)
            {
                await blobs.DeleteAsync(early.Sha256, ct);
            }

            if (day == 60)
            {
                await blobs.PutAsync(new MemoryStream("late"u8.ToArray()), ct);
            }

            var result = await writer.CreateAsync(target, null, settings, force: false, ct);
            Assert.False(result.Skipped);
            time.Advance(TimeSpan.FromDays(1));
        }

        var snapshots = BackupWriter.ListSnapshots(Path.Combine(target, BackupLayout.SnapshotsFolder));
        var expected = BackupRotation.SelectToKeep(
            Enumerable.Range(0, 70).Select(d => new DateTime(2026, 1, 1, 1, 30, 0, DateTimeKind.Utc).AddDays(d)), 3, 2, 2);
        Assert.Equal(expected.Order(), snapshots.Keys);
        // "early" was only in the first snapshot, which rotated out; "late" is in the kept ones.
        var stored = Directory.EnumerateFiles(Path.Combine(target, BackupLayout.BlobsFolder), "*", SearchOption.AllDirectories)
            .Select(Path.GetFileName)
            .ToList();
        Assert.Equal([Convert.ToHexStringLower(SHA256.HashData("late"u8))], stored);
        Assert.Empty(Directory.EnumerateDirectories(Path.Combine(target, BackupLayout.SnapshotsFolder), ".partial-*"));
    }

    [Fact]
    public async Task A_recent_snapshot_skips_the_scheduled_run()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        var target = Path.Combine(root, "target");
        var time = new ManualTime(new DateTimeOffset(2026, 3, 1, 2, 30, 0, TimeSpan.Zero));
        var writer = new BackupWriter(paths, time, NullLogger<BackupWriter>.Instance);

        Assert.False((await writer.CreateAsync(target, null, new BackupSettings(), force: false, ct)).Skipped);
        time.Advance(TimeSpan.FromHours(6)); // the catch-up run after a restart
        Assert.True((await writer.CreateAsync(target, null, new BackupSettings(), force: false, ct)).Skipped);
        Assert.False((await writer.CreateAsync(target, null, new BackupSettings(), force: true, ct)).Skipped);
        time.Advance(TimeSpan.FromHours(18));
        Assert.False((await writer.CreateAsync(target, null, new BackupSettings(), force: false, ct)).Skipped);
    }

    [Fact]
    public async Task An_encrypted_target_never_gets_a_plain_backup()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        var target = Path.Combine(root, "target");
        var writer = new BackupWriter(paths, TimeProvider.System, NullLogger<BackupWriter>.Instance);
        using var key = RSA.Create(2048);

        await writer.CreateAsync(target, key, new BackupSettings(), force: true, ct);
        var error = await Assert.ThrowsAsync<InvalidOperationException>(
            () => writer.CreateAsync(target, null, new BackupSettings(), force: true, ct));
        Assert.Contains("encrypted", error.Message, StringComparison.Ordinal);
        Assert.Single(BackupWriter.ListSnapshots(Path.Combine(target, BackupLayout.SnapshotsFolder)));
    }

    [Fact]
    public async Task Target_inside_the_data_folder_is_refused_except_its_backups_folder()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        var writer = new BackupWriter(paths, TimeProvider.System, NullLogger<BackupWriter>.Instance);

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => writer.CreateAsync(paths.BlobDirectory, null, new BackupSettings(), force: true, ct));
        var defaultTarget = new BackupSettings().ResolveTarget(paths, root);
        Assert.Equal(Path.Combine(paths.DataDirectory, "backups"), defaultTarget);
        Assert.False((await writer.CreateAsync(defaultTarget, null, new BackupSettings(), force: true, ct)).Skipped);
    }

    [Fact]
    public async Task Restore_refuses_a_data_folder_with_a_database()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        var target = Path.Combine(root, "target");
        var writer = new BackupWriter(paths, TimeProvider.System, NullLogger<BackupWriter>.Instance);
        var snapshot = (await writer.CreateAsync(target, null, new BackupSettings(), force: true, ct)).SnapshotDirectory!;

        await Assert.ThrowsAsync<InvalidOperationException>(
            () => BackupRestorer.RestoreAsync(snapshot, paths.DataDirectory, null, ct));
    }

    [Fact]
    public async Task Restore_detects_a_changed_attachment()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        var target = Path.Combine(root, "target");
        var blob = await new FolderBlobStore(paths.BlobDirectory).PutAsync(new MemoryStream("receipt"u8.ToArray()), ct);
        var writer = new BackupWriter(paths, TimeProvider.System, NullLogger<BackupWriter>.Instance);
        var snapshot = (await writer.CreateAsync(target, null, new BackupSettings(), force: true, ct)).SnapshotDirectory!;
        await File.WriteAllTextAsync(Path.Combine(target, "blobs", blob.Sha256[..2], blob.Sha256), "tampered", ct);

        await Assert.ThrowsAsync<InvalidDataException>(
            () => BackupRestorer.RestoreAsync(snapshot, Path.Combine(root, "restored"), null, ct));
    }

    [Fact]
    public async Task Restore_with_a_key_refuses_a_plain_snapshot()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        var writer = new BackupWriter(paths, TimeProvider.System, NullLogger<BackupWriter>.Instance);
        using var key = RSA.Create(2048);
        // A plain snapshot dropped into the folder by someone without the key.
        var plain = (await writer.CreateAsync(Path.Combine(root, "planted"), null, new BackupSettings(), force: true, ct)).SnapshotDirectory!;

        await Assert.ThrowsAsync<InvalidDataException>(
            () => BackupRestorer.RestoreAsync(plain, Path.Combine(root, "restored"), key, ct));
        Assert.False(File.Exists(Path.Combine(root, "restored", "spundee.db")));
    }

    [Fact]
    public async Task Restore_detects_a_changed_key_ring_file_and_cleans_up_for_a_retry()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        Directory.CreateDirectory(paths.KeyRingDirectory);
        await File.WriteAllTextAsync(Path.Combine(paths.KeyRingDirectory, "key-1.xml"), "<key/>", ct);
        await new FolderBlobStore(paths.BlobDirectory).PutAsync(new MemoryStream("receipt"u8.ToArray()), ct);
        var writer = new BackupWriter(paths, TimeProvider.System, NullLogger<BackupWriter>.Instance);
        var snapshot = (await writer.CreateAsync(Path.Combine(root, "target"), null, new BackupSettings(), force: true, ct)).SnapshotDirectory!;
        var copy = Path.Combine(snapshot, BackupLayout.KeysFolder, "key-1.xml");
        await File.WriteAllTextAsync(copy, "<key evil=\"1\"/>", ct);
        var restored = Path.Combine(root, "restored");

        await Assert.ThrowsAsync<InvalidDataException>(() => BackupRestorer.RestoreAsync(snapshot, restored, null, ct));
        Assert.Empty(Directory.EnumerateFileSystemEntries(restored));

        await File.WriteAllTextAsync(copy, "<key/>", ct);
        var result = await BackupRestorer.RestoreAsync(snapshot, restored, null, ct);
        Assert.Equal(1, result.Blobs);
        Assert.Equal("<key/>", await File.ReadAllTextAsync(Path.Combine(restored, "keys", "key-1.xml"), ct));
    }

    [Fact]
    public async Task Restarting_the_server_keeps_one_set_of_backup_triggers()
    {
        var ct = TestContext.Current.CancellationToken;
        var data = Path.Combine(root, "server");
        for (var start = 0; start < 2; start++)
        {
            await using var factory = new SpundeeServerFactory(dataDirectory: data, keepData: true);
            using var client = factory.CreateClient();
            var scheduler = await factory.Services.GetRequiredService<ISchedulerFactory>().GetScheduler(ct);
            var triggers = await scheduler.GetTriggersOfJob(BackupJob.Key, ct);
            Assert.Equal(2, triggers.Count);
            Assert.Single(triggers, t => t is ICronTrigger);
        }
    }

    [Fact]
    public async Task Switching_backups_off_stops_the_job_an_earlier_start_stored()
    {
        var ct = TestContext.Current.CancellationToken;
        var data = Path.Combine(root, "server");
        var target = Path.Combine(root, "target");
        var settings = new Dictionary<string, string>
        {
            ["Spundee:Backup:TargetPath"] = target,
            ["Spundee:Backup:Schedule"] = "0/1 * * * * ?", // every second
            ["Spundee:Backup:SkipIfNewerThan"] = "00:00:00",
            ["Spundee:Backup:CatchUpDelay"] = "01:00:00",
        };
        await using (var on = new SpundeeServerFactory(dataDirectory: data, keepData: true, settings: settings))
        {
            using var client = on.CreateClient();
            await WaitForAsync(() => Task.FromResult(Directory.Exists(Path.Combine(target, BackupLayout.SnapshotsFolder))), ct);
        }

        // Disposing waited for a running backup, so nothing writes into the target any more.
        Directory.Delete(target, recursive: true);
        settings["Spundee:Backup:Enabled"] = "false";
        await using (var off = new SpundeeServerFactory(dataDirectory: data, keepData: true, settings: settings))
        {
            var started = DateTimeOffset.UtcNow;
            using var client = off.CreateClient();
            var scheduler = await off.Services.GetRequiredService<ISchedulerFactory>().GetScheduler(ct);
            // The stored trigger still fires; without this the test could pass because nothing ran at all.
            await WaitForAsync(
                async () => (await scheduler.GetTriggersOfJob(BackupJob.Key, ct))
                    .Any(trigger => trigger.PreviousFireTimeUtc > started),
                ct);
        }

        Assert.False(Directory.Exists(target), "A backup ran although backups are switched off.");
    }

    [Fact]
    public async Task Commands_create_a_key_back_up_and_restore()
    {
        var ct = TestContext.Current.CancellationToken;
        var paths = await NewDataAsync();
        await new FolderBlobStore(paths.BlobDirectory).PutAsync(new MemoryStream("photo"u8.ToArray()), ct);
        var keys = Path.Combine(root, "keys");
        var target = Path.Combine(root, "target");
        var configuration = new ConfigurationBuilder().Build();
        var output = new StringWriter();
        var error = new StringWriter();

        Assert.Equal(0, await BackupCommand.RunAsync(
            ["backup", "keygen", "--out", keys], output, error, new TypedKeys("long enough pass\r", "long enough pass\r"),
            inputRedirected: false, configuration, ct));
        var publicKey = Path.Combine(keys, BackupCommand.PublicKeyFileName);
        var privateKey = Path.Combine(keys, BackupCommand.PrivateKeyFileName);
        Assert.DoesNotContain("long enough pass", output.ToString(), StringComparison.Ordinal);

        Assert.Equal(0, await BackupCommand.RunAsync(
            ["backup", "run", "--data", paths.DataDirectory, "--target", target, "--public-key", publicKey],
            output, error, new TypedKeys(), inputRedirected: false, configuration, ct));

        // Wrong password, then the right one.
        Assert.Equal(1, await BackupCommand.RunAsync(
            ["backup", "restore", target, "--data", Path.Combine(root, "restored"), "--private-key", privateKey],
            output, error, new TypedKeys("wrong password\r"), inputRedirected: false, configuration, ct));
        Assert.Equal(0, await BackupCommand.RunAsync(
            ["backup", "restore", target, "--data", Path.Combine(root, "restored"), "--private-key", privateKey],
            output, error, new TypedKeys("long enough pass\r"), inputRedirected: false, configuration, ct));
        Assert.Contains("1 attachments", output.ToString(), StringComparison.Ordinal);
        // This database has no OAuth tables, like a backup from before sign-in (TREK-26).
        Assert.Contains("Revoked 0 OAuth tokens and 0 authorizations", output.ToString(), StringComparison.Ordinal);
        Assert.True(File.Exists(Path.Combine(root, "restored", "spundee.db")));

        Assert.Equal(2, await BackupCommand.RunAsync(
            ["backup", "restore", target], output, error, new TypedKeys(), inputRedirected: false, configuration, ct));
        Assert.Equal(2, await BackupCommand.RunAsync(
            ["backup", "restore", target, "--data", Path.Combine(root, "x")], output, error, new TypedKeys(),
            inputRedirected: false, configuration, ct));
        Assert.Equal(1, await BackupCommand.RunAsync(
            ["backup", "keygen", "--out", Path.Combine(root, "keys2")], output, error, new TypedKeys(), inputRedirected: true, configuration, ct));
    }

    [Fact]
    public async Task Server_schedules_the_nightly_and_catch_up_triggers()
    {
        await using var factory = new SpundeeServerFactory();
        using var client = factory.CreateClient();
        var ct = TestContext.Current.CancellationToken;
        var scheduler = await factory.Services.GetRequiredService<ISchedulerFactory>().GetScheduler(ct);

        var triggers = await scheduler.GetTriggersOfJob(BackupJob.Key, ct);
        Assert.Contains(triggers, t => t is ICronTrigger { CronExpressionString: "0 30 2 * * ?" });
        Assert.Contains(triggers, t => t.Key.Name == "backup-catch-up");
        Assert.True((await scheduler.GetMetadata(ct)).JobStorePersistent);
    }

    private static async Task WaitForAsync(Func<Task<bool>> condition, CancellationToken ct)
    {
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(30);
        while (!await condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "The condition was not met within 30 seconds.");
            await Task.Delay(100, ct);
        }
    }

    private async Task<ServerPaths> NewDataAsync()
    {
        var paths = new ServerPaths(Path.Combine(root, "data"));
        Directory.CreateDirectory(paths.DataDirectory);
        await ExecuteAsync(paths.DatabaseFile, "PRAGMA journal_mode=WAL; CREATE TABLE t (x INTEGER); INSERT INTO t VALUES (1), (2);", TestContext.Current.CancellationToken);
        return paths;
    }

    private static async Task ExecuteAsync(string database, string sql, CancellationToken ct)
    {
        await using var connection = new SqliteConnection($"Data Source={database};Pooling=False");
        await connection.OpenAsync(ct);
        await using var command = connection.CreateCommand();
        command.CommandText = sql;
        await command.ExecuteNonQueryAsync(ct);
    }

    private static async Task<int> WritePairsAsync(string database, CancellationToken stop)
    {
        await using var connection = new SqliteConnection($"Data Source={database};Pooling=False;Default Timeout=30");
        await connection.OpenAsync(CancellationToken.None);
        var pairs = 0;
        while (!stop.IsCancellationRequested)
        {
            await using var transaction = await connection.BeginTransactionAsync(CancellationToken.None);
            await using var command = connection.CreateCommand();
            command.Transaction = (SqliteTransaction)transaction;
            command.CommandText = "INSERT INTO probe (pair) VALUES ($p); INSERT INTO probe (pair) VALUES ($p);";
            command.Parameters.AddWithValue("$p", pairs);
            await command.ExecuteNonQueryAsync(CancellationToken.None);
            await transaction.CommitAsync(CancellationToken.None);
            pairs++;
        }

        return pairs;
    }

    private sealed class ManualTime(DateTimeOffset start) : TimeProvider
    {
        private DateTimeOffset now = start;

        public override DateTimeOffset GetUtcNow() => now;

        public void Advance(TimeSpan by) => now += by;
    }

    /// <summary>Console keys that deliver the given lines, one per prompt.</summary>
    private sealed class TypedKeys(params string[] lines) : IConsoleKeys
    {
        private readonly Queue<char> keys = new(string.Concat(lines));

        public bool KeyAvailable => false; // nothing left over after a line

        public ConsoleKeyInfo ReadKey()
        {
            var c = keys.Dequeue();
            return new ConsoleKeyInfo(c, c == '\r' ? ConsoleKey.Enter : ConsoleKey.A, false, false, false);
        }

        public void Pause()
        {
        }
    }
}
