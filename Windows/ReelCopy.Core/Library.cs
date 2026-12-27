using System.Globalization;
using System.Text;

namespace ReelCopy.Core;

public enum Kind { Photo, Raw, Video, Sidecar }
public record Asset(string Path, long Size, DateTime ModifiedUtc, DateTime Shot, Kind Kind, bool FromMetadata, bool Paired = false)
{
    public string Name => System.IO.Path.GetFileName(Path);
    public string Format => System.IO.Path.GetExtension(Name).TrimStart('.').ToUpperInvariant();
}

public sealed record ScanResult(string Root, Asset[] Assets, string[] Warnings, uint? SourceVolume = null);
public sealed record Session(DateTime Day, int Number, Asset[] Assets)
{
    public string Name { get; set; } = $"场次 {Number:00}";
    public string Range => $"{Assets[0].Shot:HH:mm} – {Assets[^1].Shot:HH:mm}";
    public long Size => Assets.Sum(a => a.Size);
}
public enum Layout { Sessions, Original, Flat }
public sealed record Options(string Project = "", Layout Layout = Layout.Sessions,
    bool SplitFormat = true, bool Dedup = true, bool Strict = false, int Retries = 2,
    bool PrefixDate = false);
public sealed record PlannedItem(Asset Asset, string Relative);
public sealed record Job(string Root, string[] Targets, PlannedItem[] Items, Options Options,
    uint? SourceVolume = null, uint?[]? TargetVolumes = null)
{
    public long Size => checked(Items.Sum(x => x.Asset.Size) * Targets.Length);
    public int Count => Items.Length * Targets.Length;
}

public static class Library
{
    private static readonly Dictionary<string, Kind> Formats = BuildFormats();
    private static Dictionary<string, Kind> BuildFormats()
    {
        Dictionary<string, Kind> formats = new(StringComparer.OrdinalIgnoreCase);
        void Add(Kind kind, string extensions)
        {
            foreach (string ext in extensions.Split(' ')) formats["." + ext] = kind;
        }
        Add(Kind.Photo, "jpg jpeg heic heif png tif tiff webp bmp gif avif jxl hif");
        Add(Kind.Raw, "arw cr3 cr2 dng nef raf orf rw2 pef srw sr2 3fr erf kdc mrw nrw x3f rwl iiq mos dcr crw raw");
        Add(Kind.Video, "mp4 mov mxf avi mts m2ts m4v mpg mpeg mkv webm wmv braw r3d insv lrv m2t ts");
        Add(Kind.Sidecar, "xmp srt thm aae dop xml wav bmn");
        return formats;
    }

    // Directory enumeration and metadata decoding are run by the caller on a worker thread.
    public static ScanResult Scan(string directory, CancellationToken cancel = default,
        Action<int>? report = null, Func<string, Kind, DateTime?>? dateReader = null)
    {
        string root = Paths.DirectoryPath(directory);
        if (!Directory.Exists(root)) throw new DirectoryNotFoundException($"无法访问来源文件夹 {root}");
        Paths.CheckAncestors(root);
        uint? serial = Paths.Volume(root);
        Stack<string> pending = new();
        pending.Push(root);
        List<Asset> items = [];
        List<string> warnings = [];
        while (pending.TryPop(out string? path))
        {
            cancel.ThrowIfCancellationRequested();
            try
            {
                foreach (var info in new DirectoryInfo(path).EnumerateFileSystemInfos())
                {
                    cancel.ThrowIfCancellationRequested();
                    try
                    {
                        if ((info.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Hidden |
                            FileAttributes.System)) != 0 || info.Name.StartsWith('.')) continue;
                        if (info is DirectoryInfo sub)
                        {
                            pending.Push(sub.FullName);
                            continue;
                        }
                        if (info is not FileInfo file || !Formats.TryGetValue(info.Extension, out var kind)) continue;
                        if (file.Length == 0) { warnings.Add($"空文件未导入 · {file.FullName}"); continue; }
                        DateTime? date = dateReader?.Invoke(file.FullName, kind);
                        items.Add(new(file.FullName, file.Length, file.LastWriteTimeUtc,
                            date ?? file.LastWriteTime, kind, date.HasValue));
                        if (items.Count % 64 == 0) report?.Invoke(items.Count);
                    }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                    { warnings.Add($"{info.FullName} · {e.Message}"); }
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                if (path == root) throw;
                warnings.Add($"{path} · {e.Message}");
            }
        }
        if (items.Any(a => a.Kind == Kind.Sidecar))
        {
            Dictionary<string, Asset> primary = new(StringComparer.OrdinalIgnoreCase);
            foreach (var a in items.Where(x => x.Kind != Kind.Sidecar))
            {
                string key = Path.ChangeExtension(a.Path, null);
                if (!primary.TryGetValue(key,out var current) || current.Kind < a.Kind) primary[key]=a;
            }
            for (int i = 0; i < items.Count; i++)
            {
                var side = items[i];
                if (side.Kind != Kind.Sidecar || side.Format=="WAV") continue;
                string key = Path.ChangeExtension(side.Path, null);
                if (!primary.TryGetValue(key,out var match) && Formats.ContainsKey(Path.GetExtension(key)))
                    primary.TryGetValue(Path.ChangeExtension(key, null),out match);
                if (match != null) items[i] = side with { Shot = match.Shot, Paired = true };
            }
        }
        Paths.RequireVolume(root,serial);
        report?.Invoke(items.Count);
        return new(root, [.. items.OrderBy(x => x.Shot).ThenBy(x => x.Path, StringComparer.OrdinalIgnoreCase)], [.. warnings],serial);
    }

    public static Session[] Group(IEnumerable<Asset> assets, TimeSpan gap)
    {
        List<Session> sessions = [];
        var batch = new List<Asset>();
        int number = 1;
        void Finish() => sessions.Add(new(batch[0].Shot.Date, number++, [.. batch]));
        foreach (var a in assets.OrderBy(a => a.Shot).ThenBy(a => a.Path, StringComparer.OrdinalIgnoreCase))
        {
            if (batch.Count > 0 && (batch[^1].Shot.Date != a.Shot.Date || a.Shot - batch[^1].Shot >= gap))
            {
                bool newDay = batch[^1].Shot.Date != a.Shot.Date;
                Finish();
                if (newDay) number = 1;
                batch.Clear();
            }
            batch.Add(a);
        }
        if (batch.Count > 0) Finish();
        return [.. sessions];
    }

    public static IEnumerable<PlannedItem> Plan(string source, IEnumerable<Session> sessions,
        IReadOnlySet<string> selection, Options options)
    {
        string project = Paths.Part(options.Project);
        HashSet<string> planned = new(StringComparer.OrdinalIgnoreCase);
        foreach (Session session in sessions)
        {
            string folder = Paths.Part(session.Name);
            if (folder.Length == 0) folder = $"场次 {session.Number:00}";
            foreach (var a in session.Assets)
            {
                if (!selection.Contains(a.Path)) continue;
                string directory = options.Layout switch
                {
                    Layout.Sessions => Path.Combine(project, session.Day.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), folder),
                    Layout.Original => Path.Combine(project, Path.GetDirectoryName(Path.GetRelativePath(source, a.Path)) ?? ""),
                    _ => project
                };
                if (options.SplitFormat) directory = Path.Combine(directory, a.Format);
                string name = options.PrefixDate ? $"{a.Shot:yyyyMMdd_HHmmss}_{a.Name}" : a.Name;
                string relative = Path.Combine(directory, name);
                int sequence = 1;
                while (!planned.Add(relative)) relative = Path.Combine(directory, Paths.Numbered(name, ++sequence));
                yield return new(a, relative);
            }
        }
    }

    public static string Bytes(long bytes)
    {
        string[] units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"];
        double value = bytes;
        int index = 0;
        while (value >= 1024 && index < units.Length - 1) { value /= 1024; index++; }
        return $"{value:0.#} {units[index]}";
    }
}

public static class Paths
{
    private static readonly HashSet<string> Reserved = new(
        "CON PRN AUX NUL COM1 COM2 COM3 COM4 COM5 COM6 COM7 COM8 COM9 LPT1 LPT2 LPT3 LPT4 LPT5 LPT6 LPT7 LPT8 LPT9".Split(' '),
        StringComparer.OrdinalIgnoreCase);

    public static string Part(string value)
    {
        var output = new StringBuilder();
        foreach (var c in value.Trim().Normalize())
        {
            if (output.Length >= 80 && !char.IsLowSurrogate(c)) break;
            output.Append(char.IsControl(c) || "<>:\"/\\|?*".Contains(c) ? '_' : c);
        }
        string result = output.ToString().Trim(' ', '.');
        return Reserved.Contains(result.Split('.')[0].Trim()) ? "_" + result : result;
    }

    public static string Numbered(string name, int index) =>
        $"{Path.GetFileNameWithoutExtension(name)}_{index}{Path.GetExtension(name)}";
    public static string DirectoryPath(string path)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(path);
        return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
    }

    public static bool Contains(string directory, string path)
    {
        string root = DirectoryPath(directory);
        string full = DirectoryPath(path);
        if (root.Equals(full, StringComparison.OrdinalIgnoreCase)) return true;
        string prefix = Path.EndsInDirectorySeparator(root) ? root : root + Path.DirectorySeparatorChar;
        return full.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
    }

    public static uint? Volume(string folder) => FileIdentity.Serial(folder);
    public static void RequireVolume(string folder, uint? serial)
    {
        if (serial!=null && Volume(folder)!=serial)
            throw new IOException($"盘符对应的设备已更换或断开，请重新选择 {folder}");
    }
    public static bool Overlap(string a, string b) => Contains(a,b) || Contains(b,a);
    public static void CheckAncestors(string folder)
    {
        for (DirectoryInfo? d = new(folder); d != null; d = d.Parent)
        {
            if (d.LinkTarget != null || (d.Exists && d.Attributes.HasFlag(FileAttributes.ReparsePoint)))
                throw new IOException($"请使用真实目录，跳过连接或云占位目录 {d.FullName}");
        }
    }

    public static string Inside(string root, string relative)
    {
        if (string.IsNullOrWhiteSpace(relative) || Path.IsPathRooted(relative) ||
            relative.Split('/', '\\').Any(x => x is "" or "." or ".." || x.Contains(':') ||
                x.EndsWith('.') || x.EndsWith(' ') || Reserved.Contains(x.Split('.')[0].Trim())))
            throw new IOException("目标路径包含无效文件名");
        string path = Path.GetFullPath(Path.Combine(root, relative));
        if (!Contains(root, path)) throw new IOException("文件在指定目录之外");
        return path;
    }

    public static void ValidateRoots(string source, IReadOnlyList<string> targets)
    {
        if (targets.Count == 0) throw new IOException("请选择目标文件夹");
        if (!Directory.Exists(source)) throw new DirectoryNotFoundException("来源已断开，请重新连接");
        CheckAncestors(source);
        for (int i = 0; i < targets.Count; i++)
        {
            var dst = targets[i];
            if (Overlap(source, dst)) throw new IOException("来源和目标必须分开，不能是相同或上下级文件夹");
            for (int j = 0; j < i; j++)
                if (Overlap(targets[j], dst)) throw new IOException("两个目标不能相同或互相包含");
            if (!Directory.Exists(dst)) throw new DirectoryNotFoundException($"目标已断开，请重新选择 {dst}");
            CheckAncestors(dst);
        }
    }
}
