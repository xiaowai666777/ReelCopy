using System.Buffers;
using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace ReelCopy.Core;

public enum Outcome { Copied, Skipped, Failed, Stopped }
public sealed record Receipt(string Source, string Destination, long Bytes, Outcome Outcome,
    string? Sha256 = null, string? Message = null, long Resumed = 0);
public sealed record Report(DateTimeOffset Started, DateTimeOffset Finished, string Source,
    string[] Targets, int Expected, List<Receipt> Files, bool Cancelled)
{
    public int Copied => Files.Count(r => r.Outcome == Outcome.Copied);
    public int Skipped => Files.Count(r => r.Outcome == Outcome.Skipped);
    public int Failed => Files.Count(r => r.Outcome == Outcome.Failed);
    public bool Complete => !Cancelled && Failed == 0 && Copied + Skipped == Expected;
    public string Summary => $"新拷贝 {Copied}  ·  跳过 {Skipped}  ·  失败 {Failed}";
}
public sealed record Update(string Phase, string File, string Target, int Index, int Count,
    long Done, long Total, double Speed, double Fraction);

public sealed class Control : IDisposable
{
    private readonly ManualResetEventSlim gate = new(true);
    private readonly CancellationTokenSource stop = new();
    public bool Paused => !gate.IsSet;
    public bool Cancelled => stop.IsCancellationRequested;
    public void Pause() => gate.Reset();
    public void Resume() => gate.Set();
    public void Cancel() { stop.Cancel(); gate.Set(); }
    public void Check()
    {
        stop.Token.ThrowIfCancellationRequested();
        gate.Wait(stop.Token);
    }
    public void Dispose() { gate.Dispose(); stop.Dispose(); }
}

// A checkpoint is private to this installation. Only the randomly named partial referenced by it
// can be reopened. Prefix bytes are compared against the source before writing any additional data.
internal sealed class Checkpoint
{
    public string Ledger { get; }
    public string Path { get; private set; } = "";
    private readonly string directory;
    public Checkpoint(string store, Asset a, string planned)
    {
        string identity = $"{a.Path}\0{a.ModifiedUtc.Ticks}\0{a.Size}\0{planned}";
        string key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity)));
        directory = System.IO.Path.GetDirectoryName(planned)!;
        Directory.CreateDirectory(store);
        Ledger = System.IO.Path.Combine(store, key + ".resume");
    }
    private string Staging(Guid id) => System.IO.Path.Combine(directory, $".reelcopy-{id:N}.partial");
    public FileStream Open()
    {
        if (File.Exists(Ledger) && Guid.TryParse(File.ReadAllText(Ledger), out var id))
        {
            var previous = new FileInfo(Staging(id));
            if (previous.Exists && !previous.Attributes.HasFlag(FileAttributes.ReparsePoint) &&
                previous.LinkTarget == null && FileIdentity.HasOneLink(previous.FullName))
            {
                Path = previous.FullName;
                return new(Path, FileMode.Open, FileAccess.ReadWrite, FileShare.None, 65536);
            }
        }
        return Create();
    }
    public FileStream Create()
    {
        Guid id = Guid.NewGuid();
        Path = Staging(id);
        var stream = new FileStream(Path, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None, 65536);
        try
        {
            var temp = Ledger + "." + id.ToString("N");
            File.WriteAllText(temp, id.ToString("N"));
            File.Move(temp, Ledger, true);
            return stream;
        }
        catch { stream.Dispose(); throw; }
    }
    public void Clear()
    {
        try { File.Delete(Ledger); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}

public sealed class Transfer(string stateDirectory, int blockSize = 4 * 1024 * 1024)
{
    private readonly int block = Math.Clamp(blockSize, 64 * 1024, 16 * 1024 * 1024);

    // Intended to run on a worker. Throttling keeps long queues responsive on the UI thread.
    public Report Run(Job job, Control control, Action<Update>? onProgress = null, Action<Receipt>? onFile = null)
    {
        Paths.ValidateRoots(job.Root, job.Targets);
        if (job.TargetVolumes != null && job.TargetVolumes.Length != job.Targets.Length)
            throw new IOException("需要重新选择目标位置");
        Paths.RequireVolume(job.Root,job.SourceVolume);
        for (int i=0;i<job.Targets.Length;i++) Paths.RequireVolume(job.Targets[i],job.TargetVolumes?[i]);
        if (job.Items.Length == 0) throw new IOException("请先选择素材");
        var started = DateTimeOffset.Now;
        long done = 0, total = job.Size;
        int index = 0, count = job.Count;
        List<Receipt> files = [];
        byte[] buffer = ArrayPool<byte>.Shared.Rent(block);
        byte[] compare = ArrayPool<byte>.Shared.Rent(block);
        try
        {
            foreach (var item in job.Items.TakeWhile(_ => !control.Cancelled))
            foreach (string target in job.Targets)
            {
                if (control.Cancelled) break;
                index++;
                string intended = target;
                var timer = Stopwatch.StartNew();
                long last = -100, baseBytes = 0, baseTime = 0;
                string phase = "";
                void Tick(string stage, long n, double fraction)
                {
                    long now = timer.ElapsedMilliseconds;
                    if (phase != stage) { baseTime = now; baseBytes = n; phase = stage; last = -100; }
                    if (now - last < 90 && n != item.Asset.Size) return;
                    double speed = (n - baseBytes) * 1000d / Math.Max(now - baseTime, 1);
                    if (now - baseTime > 2400) { baseTime = now; baseBytes = n; }
                    last = now;
                    onProgress?.Invoke(new(stage, item.Asset.Name, target, index, count, done + n,
                        total, Math.Max(0,speed), Math.Clamp((done + item.Asset.Size * fraction) / Math.Max(total,1), 0, 1)));
                }
                Receipt? result = null;
                try
                {
                    control.Check();
                    Paths.RequireVolume(job.Root, job.SourceVolume);
                    Paths.RequireVolume(target, job.TargetVolumes?[(index-1) % job.Targets.Length]);
                    if (!Paths.Contains(job.Root, item.Asset.Path)) throw new IOException("素材不在所选来源中");
                    intended = Paths.Inside(target, item.Relative);
                    for (int attempt = 0; ; attempt++)
                    {
                        try
                        {
                            result = Copy(item.Asset, intended, target, job.Options, control, buffer, compare, Tick);
                            break;
                        }
                        catch (IOException) when (attempt < Math.Clamp(job.Options.Retries,0,5))
                        {
                            control.Check();
                            Tick($"重试 {attempt + 1}", 0, 0);
                            Thread.Sleep(150);
                        }
                    }
                }
                catch (OperationCanceledException)
                { result = new(item.Asset.Path, intended, item.Asset.Size, Outcome.Stopped, Message:"再次选择相同来源和目标可续拷"); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
                { result = new(item.Asset.Path, intended, item.Asset.Size, Outcome.Failed, Message:e.Message); }
                files.Add(result);
                onFile?.Invoke(result);
                if (result.Outcome == Outcome.Stopped) break;
                done += item.Asset.Size;
            }
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(buffer);
            ArrayPool<byte>.Shared.Return(compare);
        }
        return new(started, DateTimeOffset.Now, job.Root, job.Targets, count, files, control.Cancelled);
    }

    private static void Validate(Asset asset)
    {
        var src = new FileInfo(asset.Path);
        if (!src.Exists || src.Attributes.HasFlag(FileAttributes.ReparsePoint) || src.LinkTarget != null)
            throw new IOException("来源已断开，或文件不可读");
        if (src.Length != asset.Size || src.LastWriteTimeUtc != asset.ModifiedUtc)
            throw new IOException("源文件在扫描后发生变化，请重新扫描");
    }

    private Receipt Copy(Asset a, string intended, string root, Options options, Control control,
        byte[] buffer, byte[] compare, Action<string,long,double> tick)
    {
        string dir = Path.GetDirectoryName(intended)!;
        if (!Directory.Exists(root)) throw new IOException("目标磁盘已断开");
        Paths.CheckAncestors(dir);
        Paths.CheckAncestors(Path.GetDirectoryName(a.Path)!);
        Validate(a);
        Directory.CreateDirectory(dir);
        Paths.CheckAncestors(dir);
        using var input = Read(a.Path);
        string? expected = null;
        int suffix = 1;
        string final = intended;
        void Next() => final = Path.Combine(dir, Paths.Numbered(Path.GetFileName(intended), ++suffix));
        bool Exists() => File.Exists(final) || Directory.Exists(final) || new FileInfo(final).LinkTarget != null;
        while (Exists())
        {
            control.Check();
            var info = new FileInfo(final);
            if (options.Dedup && info.Exists && !info.Attributes.HasFlag(FileAttributes.ReparsePoint) &&
                info.Length == a.Size)
            {
                expected ??= Hash(input, buffer, control, n => tick("检查重复", n, 0));
                using var old = Read(final);
                var hash = Hash(old, buffer, control, n => tick("比对已有副本", n, 0));
                if (hash == expected)
                {
                    Validate(a);
                    control.Check();
                    return new(a.Path, final, a.Size, Outcome.Skipped, hash, "已有同名且内容相同的文件");
                }
            }
            Next();
        }
        var checkpoint = new Checkpoint(Path.Combine(stateDirectory,"checkpoints"), a, intended);
        using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        input.Position = 0;
        long resumed = 0;
        FileStream output = checkpoint.Open();
        try
        {
            bool resume = output.Length <= a.Size;
            while (resume && resumed < output.Length)
            {
                control.Check();
                int count = (int)Math.Min(block, output.Length - resumed);
                input.ReadExactly(buffer,0,count);
                output.ReadExactly(compare,0,count);
                resume = buffer.AsSpan(0,count).SequenceEqual(compare.AsSpan(0,count));
                if (resume) digest.AppendData(buffer,0,count);
                resumed += count;
                tick("核对续拷位置", resumed, 0);
            }
            if (!resume)
            {
                // A mismatched prefix is never trusted or appended to.
                output.Dispose();
                output = checkpoint.Create();
                resumed = 0;
                input.Position = 0;
                digest.GetHashAndReset();
            }
            if (OperatingSystem.IsWindows() && Path.GetPathRoot(final) is { Length:3 } drive)
            {
                var disk = new DriveInfo(drive);
                if (disk.AvailableFreeSpace < a.Size - resumed) throw new IOException("目标磁盘空间不足");
                if (disk.DriveFormat == "FAT32" && a.Size >= 1L << 32) throw new IOException("FAT32 无法保存 4 GB 及以上的文件");
            }
            long written = resumed;
            while (written < a.Size)
            {
                control.Check();
                int n = input.Read(buffer, 0, (int)Math.Min(block, a.Size - written));
                if (n == 0) throw new EndOfStreamException("读到不完整的源文件");
                output.Write(buffer,0,n);
                digest.AppendData(buffer,0,n);
                written += n;
                tick("拷贝中", written, .68 * written / a.Size);
            }
            output.Flush(true);
            if (output.Length != a.Size || input.Length != a.Size) throw new IOException("文件长度不一致");
        }
        finally { output.Dispose(); }
        string sourceHash = Convert.ToHexStringLower(digest.GetHashAndReset());
        control.Check();
        using (var verify = Read(checkpoint.Path))
        {
            string hash = Hash(verify,buffer,control,n => tick("校验副本",n,.68 + (options.Strict ? .16 : .32) * n / a.Size));
            if (sourceHash != hash || verify.Length != a.Size)
                throw new IOException("SHA-256 校验失败，未生成正式副本");
        }
        if (options.Strict && Hash(input,buffer,control,n => tick("复核来源",n,.84 + .16 * n / a.Size)) != sourceHash)
            throw new IOException("源文件两次读取结果不一致");
        control.Check();
        Validate(a);
        Paths.CheckAncestors(dir);
        File.SetLastWriteTimeUtc(checkpoint.Path, a.ModifiedUtc);
        while (true)
        {
            control.Check();
            try { File.Move(checkpoint.Path, final, false); break; }
            catch (IOException) when (Exists()) { Next(); }
        }
        checkpoint.Clear();
        return new(a.Path, final, a.Size, Outcome.Copied, sourceHash, Resumed:resumed);
    }

    private static FileStream Read(string path) => new(path, FileMode.Open, FileAccess.Read,
        FileShare.Read, 65536, FileOptions.SequentialScan);
    private string Hash(FileStream stream, byte[] buffer, Control control, Action<long> progress)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        stream.Position = 0;
        while (true)
        {
            control.Check();
            int n = stream.Read(buffer, 0, block);
            if (n == 0) break;
            hash.AppendData(buffer, 0, n);
            progress(stream.Position);
        }
        return Convert.ToHexStringLower(hash.GetHashAndReset());
    }
}

public static class History
{
    private static readonly JsonSerializerOptions Json = new() {
        WriteIndented = true,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Converters = { new System.Text.Json.Serialization.JsonStringEnumConverter() }
    };
    public static string Save(Report report, string directory)
    {
        Directory.CreateDirectory(directory);
        string path = Path.Combine(directory,$"{report.Started:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}.json");
        string temp = path + ".tmp";
        using (var file = File.Open(temp,FileMode.CreateNew,FileAccess.Write))
            JsonSerializer.Serialize(file,report,Json);
        File.Move(temp,path);
        return path;
    }
    public static Report? Load(string path)
    {
        using var file = File.OpenRead(path);
        return JsonSerializer.Deserialize<Report>(file,Json);
    }
}
