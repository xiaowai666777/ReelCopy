using ReelCopy.Core;
using System.Security.Cryptography;

var root = Directory.CreateTempSubdirectory("ReelCopy-tests-").FullName;
int passed = 0;
void Check(bool value, string description)
{
    if (!value) throw new Exception("FAIL " + description);
    Console.WriteLine($"ok {++passed} {description}");
}
void Rejected(Action action, string description)
{
    try { action(); }
    catch (IOException) { Check(true,description); return; }
    throw new Exception("Not rejected: " + description);
}
string Make(string name) => Directory.CreateDirectory(Path.Combine(root,name)).FullName;
try
{
    var source = Make("摄影卡 一");
    var dest = Make("backup");
    var dest2 = Make("backup2");
    var data = Make("state");
    var file = Path.Combine(source,"C001.MOV");
    byte[] original = RandomNumberGenerator.GetBytes(2*1024*1024+11);
    File.WriteAllBytes(file, original);
    File.SetLastWriteTime(file,new DateTime(2026,6,23,9,0,0));
    string expected = Convert.ToHexStringLower(SHA256.HashData(original));
    foreach (var (name,time) in new[] { ("DCIM/C001.MOV",new DateTime(2026,6,23,9,5,0)),
        ("RAW.ARW",new DateTime(2026,6,23,14,1,1)), ("封面.JPG",new DateTime(2026,6,24,9,0,0)) })
    {
        var path = Path.Combine(source,name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path,[1,2,3]);
        File.SetLastWriteTime(path,time);
    }
    File.WriteAllText(Path.Combine(source,"note.md"),"ignore");
    File.WriteAllBytes(Path.Combine(source,"empty.jpg"),[]);
    var scan = Library.Scan(source);
    Check(scan.Assets.Length == 4 && scan.Warnings.Length == 1,"format filter, nested scan and empty warnings");
    var sessions = Library.Group(scan.Assets,TimeSpan.FromHours(2));
    Check(sessions.Length == 3 && sessions[2].Number == 1,"time gap and midnight");
    var companion = Path.Combine(source,"C001.mov.xmp");
    File.WriteAllText(companion,"edits");
    File.SetLastWriteTime(companion,new DateTime(2027,1,1,1,2,3));
    var pairScan = Library.Scan(source);
    Check(pairScan.Assets.Single(a=>a.Paired).Shot == new DateTime(2026,6,23,9,0,0),"group later sidecars with original by directory");
    var selected = new HashSet<string>(scan.Assets.Select(x => x.Path));
    var opt = new Options(Project:"拍摄:01",Strict:true, Retries:0);
    var items = Library.Plan(source,sessions,selected,opt).ToArray();
    Check(items[0].Relative.StartsWith("拍摄_01") && items[1].Relative.EndsWith("C001_2.MOV"), "safe naming and planned collisions");
    var originals = Library.Plan(source,sessions,selected,opt with {Project="", Layout=Layout.Original, SplitFormat=false}).ToArray();
    Check(originals[1].Relative == Path.Combine("DCIM","C001.MOV"), "original structure");
    Check(Paths.Part("..") == "" && Paths.Part("CON.txt") == "_CON.txt","reserved names");
    Rejected(()=>Paths.ValidateRoots(source,[source]),"refuse self copy");
    Rejected(()=>Paths.ValidateRoots(source,[Path.Combine(source,"DCIM")]),"refuse recursive target");
    Rejected(()=>Paths.ValidateRoots(source,[dest,dest]),"refuse repeated target");
    Rejected(()=>Paths.Inside(dest,"../oops"),"reject traversal");
    Rejected(()=>Paths.Inside(dest,"abc:stream"),"reject alternate stream");
    Rejected(()=>Paths.RequireVolume(source,(Paths.Volume(source)??0U)^1U),"detect drive replacement");
    Check(!Paths.Overlap(dest,dest2),"folder prefix is not containment");
    var engine = new Transfer(data,65536);
    var job = new Job(source,[dest,dest2],items,opt);
    using var ctl = new Control();
    var first = engine.Run(job,ctl);
    Check(first.Complete && first.Copied == 8 && first.Files[0].Sha256 == expected,"dual-target checksums");
    Check(first.Files.All(f=>File.ReadAllBytes(f.Source).SequenceEqual(File.ReadAllBytes(f.Destination))), "full byte comparison");
    Check(first.Files.All(f=>File.GetLastWriteTimeUtc(f.Source)==File.GetLastWriteTimeUtc(f.Destination)),"timestamps");
    var second = engine.Run(job,ctl);
    Check(second.Complete && second.Skipped == 8 && second.Copied == 0,"repeat is idempotent");
    var log = History.Save(first, data);
    Check(History.Load(log)?.Files[0].Sha256 == expected, "durable manifest");
    var collision = first.Files[0].Destination;
    var replacement = RandomNumberGenerator.GetBytes(original.Length);
    File.WriteAllBytes(collision,replacement);
    var single = new Job(source,[dest],[items[0]],opt);
    var changed = engine.Run(single,ctl);
    Check(changed.Complete && changed.Files[0].Destination != collision &&
        File.ReadAllBytes(collision).SequenceEqual(replacement),"same-size collision never overwrites");
    Check(engine.Run(single,ctl).Skipped == 1,"locate suffixed duplicate");
    Check(engine.Run(single with {Options=opt with {Dedup=false}},ctl).Copied == 1,"dedup off still preserves both");
    var work = Make("resume");
    var partJob = single with { Targets = [work] };
    using var stop = new Control();
    var cancelled = engine.Run(partJob,stop,u=>{ if(u.Phase=="拷贝中") stop.Cancel(); });
    string partial = Directory.GetFiles(work,"*.partial",SearchOption.AllDirectories).Single();
    Check(cancelled.Cancelled && !File.Exists(Path.Combine(work,items[0].Relative)) &&
        new FileInfo(partial).Length > 0,"cancel keeps only staged bytes");
    long length = new FileInfo(partial).Length;
    var resumed = engine.Run(partJob,ctl);
    Check(resumed.Complete && resumed.Files[0].Resumed==length && resumed.Files[0].Sha256==expected && !File.Exists(partial),"verified resume");
    var damaged = single with { Targets=[Make("damaged")] };
    using var cancel2 = new Control();
    engine.Run(damaged,cancel2,u=>{ if(u.Phase=="校验副本") cancel2.Cancel(); });
    var scratch = Directory.GetFiles(damaged.Targets[0],"*.partial",SearchOption.AllDirectories).Single();
    File.WriteAllBytes(scratch,[ (byte)(original[0] ^ 0xff) ]);
    var reset = engine.Run(damaged,ctl);
    Check(reset.Files[0].Sha256==expected && reset.Files[0].Resumed == 0,"reject damaged partial prefix");
    var race = single with { Targets=[Make("race")] };
    var exact = Path.Combine(race.Targets[0], items[0].Relative);
    var protectedCopy = engine.Run(race,ctl,u=>{if (u.Phase=="校验副本" && !File.Exists(exact)) File.WriteAllText(exact,"independent");});
    Check(protectedCopy.Complete && File.ReadAllText(exact)=="independent" && protectedCopy.Files[0].Destination!=exact,"no clobber at commit");
    using var pause = new Control();
    pause.Pause();
    var waiting = Task.Run(()=>engine.Run(single,pause));
    Thread.Sleep(90);
    Check(!waiting.IsCompleted,"paused before reads");
    pause.Resume();
    Check(waiting.GetAwaiter().GetResult().Complete, "resume paused job");
    Check(File.ReadAllBytes(file).SequenceEqual(original),"source unchanged");
    File.AppendAllText(file,"changed");
    Check(engine.Run(single,ctl).Failed==1,"changed source rejected");
    if (args.Contains("--large"))
    {
        const long length64 = (1L << 32) + 137;
        var card = Make("large-card");
        var output = Make("large-out");
        var path = Path.Combine(card,"LONG_TAKE.MOV");
        if (new DriveInfo(Path.GetPathRoot(card)!).AvailableFreeSpace < 10L << 30)
            throw new IOException("Large test requires at least 10 GiB free on the temporary drive");
        using (var video = File.Create(path))
        {
            video.SetLength(length64);
            foreach (long offset in new[] { 0L, (1L << 31) - 29, (1L << 32) - 29, length64 - 64 })
            {
                video.Position = offset;
                video.Write(RandomNumberGenerator.GetBytes(64));
            }
        }
        var large = Library.Scan(card).Assets.Single();
        var largeJob = new Job(card,[output],[new(large,large.Name)],opt);
        Check(largeJob.Size == length64,"scanned file over 4 GiB");
        var fast = new Transfer(data);
        using var interrupt = new Control();
        var stopped = fast.Run(largeJob,interrupt,u=>{ if(u.Phase=="拷贝中" && u.Done>int.MaxValue) interrupt.Cancel(); });
        var staged = new FileInfo(Directory.GetFiles(output,"*.partial").Single());
        long position = staged.Length;
        Check(stopped.Cancelled && position>int.MaxValue, "cancel beyond signed 32-bit offset");
        var finished = fast.Run(largeJob,ctl);
        var saved = finished.Files.Single();
        Check(finished.Complete && saved.Resumed==position && saved.Bytes==length64,"resume over 2 GiB and finish over 4 GiB");
        using var actual = File.OpenRead(saved.Destination);
        using var pristine = File.OpenRead(path);
        var fileHash = SHA256.HashData(actual);
        Check(actual.Length == length64 && fileHash.SequenceEqual(SHA256.HashData(pristine))
            && Convert.ToHexStringLower(fileHash)==saved.Sha256, "independent full 4 GiB + 137 byte SHA-256");
    }
    Console.WriteLine($"Passed {passed} checks");
}
finally
{
    if (Path.GetDirectoryName(Path.GetFullPath(root)) == Path.TrimEndingDirectorySeparator(Path.GetTempPath())
        && Path.GetFileName(root).StartsWith("ReelCopy-tests-"))
        Directory.Delete(root,true);
}
